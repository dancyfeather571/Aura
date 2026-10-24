import Foundation
import SQLite3

/// Lyrics Music.app has already downloaded for Apple Music catalog songs, read from its own cache: word-timed TTML
/// with a start and an end for every word or syllable. Read-only (the cache database is opened read-only, files are
/// only read), no network, no account data. Only lyrics Music fetched itself are there, and macOS may evict them.
///
/// The cache's layout is private to Music and can change with any update; when it can't be read, Auralis falls back
/// to its other sources and says so.
actor AppleMusicLyricsCache {
    static let shared = AppleMusicLyricsCache()
    /// The source name lyrics from Music's cache carry.
    static let source = "Apple Music"

    enum Result: Equatable {
        case found(LyricsState)
        /// The cache is readable but has nothing for this exact recording (yet).
        case notCached
        /// The cache couldn't be read: missing, or a layout this version doesn't understand.
        case unavailable(String)
    }

    struct Track: Equatable {
        var title: String
        var artist: String
        var album: String
        var duration: TimeInterval
    }

    private struct Entry {
        let id: Int64
        let name: String
        let artist: String
        let album: String
        let duration: TimeInterval?
    }

    private let root: URL
    /// Cache entries already decoded, by row: each is read once, so a lookup only decodes what's new since the last.
    private var entries: [Int64: [Entry]] = [:]
    /// How many cache entries have been decoded in all (for tests: a repeat lookup decodes nothing).
    private(set) var decoded = 0

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.apple.Music")) {
        self.root = root
    }

    func lyrics(for track: Track) -> Result {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let path = root.appendingPathComponent("Cache.db").path
        guard FileManager.default.isReadableFile(atPath: path),
              sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            return .unavailable("Music's lyrics cache isn't there or can't be read.")
        }
        sqlite3_busy_timeout(db, 250)
        // New rows only: earlier ones are already in `entries`.
        guard let rows = query(db, """
            SELECT r.entry_ID, d.isDataOnFS, d.receiver_data FROM cfurl_cache_response r
            JOIN cfurl_cache_receiver_data d USING(entry_ID) WHERE r.request_key LIKE '%syllable-lyrics%'
            """, skip: Set(entries.keys)) else {
            return .unavailable("Music's lyrics cache has a layout this version of Auralis doesn't read.")
        }
        decoded += rows.count
        for (id, data) in rows { entries[id] = Self.songs(in: data).map { Entry(id: id, name: $0.name, artist: $0.artist, album: $0.album, duration: $0.duration) } }
        // Rows Music has since evicted.
        let live = Set(query(db, "SELECT entry_ID, 0, x'' FROM cfurl_cache_response WHERE request_key LIKE '%syllable-lyrics%'", skip: [])?.map(\.0) ?? [])
        entries = entries.filter { live.contains($0.key) }

        guard let match = entries.values.joined().first(where: { Self.matches($0, track) }),
              let data = query(db, """
                SELECT r.entry_ID, d.isDataOnFS, d.receiver_data FROM cfurl_cache_response r
                JOIN cfurl_cache_receiver_data d USING(entry_ID) WHERE r.entry_ID = \(match.id)
                """, skip: [])?.first?.1,
              let song = Self.songs(in: data).first(where: { $0.name == match.name && $0.album == match.album }) else { return .notCached }
        let lines = AppleTTML.parse(song.ttml)
        if lines.count >= 2 { return .found(.synced(lines, source: Self.source)) }
        // Lyrics Apple has without timing: still Apple's own, ahead of anything else for this song.
        if let text = AppleTTML.plainText(song.ttml) { return .found(.plain(text, source: Self.source)) }
        return .unavailable("Music's cached lyrics for this song couldn't be read.")
    }

    /// The exact recording: same title, artist and album (ignoring case, accents and punctuation) and within 2 s.
    /// Anything looser could be another version of the song (live, remix, radio edit), whose timing wouldn't fit.
    private static func matches(_ entry: Entry, _ track: Track) -> Bool {
        fold(entry.name) == fold(track.title) && fold(entry.artist) == fold(track.artist) && fold(entry.album) == fold(track.album)
            && (entry.duration.map { abs($0 - track.duration) <= 2 } ?? false)
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
    }

    /// Rows of (entry_ID, data), with on-disk bodies read from fsCachedData. `nil` if the query itself fails.
    private func query(_ db: OpaquePointer?, _ sql: String, skip: Set<Int64>) -> [(Int64, Data)]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var rows: [(Int64, Data)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = sqlite3_column_int64(statement, 0)
            guard !skip.contains(id) else { continue }
            let bytes = sqlite3_column_blob(statement, 2), count = Int(sqlite3_column_bytes(statement, 2))
            let blob = bytes.map { Data(bytes: $0, count: count) } ?? Data()
            if sqlite3_column_int(statement, 1) == 1 {
                // The blob names a file in fsCachedData; only a plain UUID-shaped name is followed.
                guard let name = String(data: blob, encoding: .utf8), name.range(of: "^[0-9A-Fa-f-]{36}$", options: .regularExpression) != nil,
                      let data = try? Data(contentsOf: root.appendingPathComponent("fsCachedData").appendingPathComponent(name)) else { continue }
                rows.append((id, data))
            } else {
                rows.append((id, blob))
            }
        }
        return rows
    }

    struct Song { let name, artist, album: String; let duration: TimeInterval?; let ttml: String }

    /// The catalog songs in one cached response that carry syllable lyrics.
    static func songs(in data: Data) -> [Song] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let items = json["data"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let a = item["attributes"] as? [String: Any], let name = a["name"] as? String,
                  let lyric = ((item["relationships"] as? [String: Any])?["syllable-lyrics"] as? [String: Any])?["data"] as? [[String: Any]],
                  let la = lyric.first?["attributes"] as? [String: Any] else { return nil }
            var ttml: String?
            if let s = la["ttmlLocalizations"] as? String {
                // Either TTML itself or a JSON object of TTML by language.
                ttml = s.hasPrefix("<") ? s : (try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: String])?.values.first
            } else if let byLanguage = la["ttmlLocalizations"] as? [String: String] {
                ttml = byLanguage.values.first
            }
            guard let ttml = ttml ?? la["ttml"] as? String else { return nil }
            return Song(name: name, artist: a["artistName"] as? String ?? "", album: a["albumName"] as? String ?? "",
                        duration: (a["durationInMillis"] as? Double).map { $0 / 1000 }, ttml: ttml)
        }
    }
}

/// Apple's lyrics TTML: `<p begin end>` per line, and with word timing a `<span begin end>` per word or syllable.
/// Background vocals (`ttm:role="x-bg"`) are left out, so the line reads as the lead vocal sings it.
enum AppleTTML {
    static func parse(_ ttml: String) -> [LyricLine] {
        delegate(ttml)?.lines.sorted { $0.time < $1.time } ?? []
    }

    /// Every line's text, timed or not, one per line: for lyrics Apple has without timing (`itunes:timing="None"`).
    static func plainText(_ ttml: String) -> String? {
        let text = delegate(ttml)?.texts.joined(separator: "\n") ?? ""
        return text.isEmpty ? nil : text
    }

    private static func delegate(_ ttml: String) -> Delegate? {
        let parser = XMLParser(data: Data(ttml.utf8))
        let delegate = Delegate()
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        return parser.parse() ? delegate : nil
    }

    static func seconds(_ raw: String?) -> TimeInterval? {
        guard var value = raw?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if value.hasSuffix("ms") { return Double(value.dropLast(2)).map { $0 / 1000 } }
        if value.hasSuffix("s") { value.removeLast() }
        var total = 0.0
        for part in value.split(separator: ":") {
            guard let n = Double(part) else { return nil }
            total = total * 60 + n
        }
        return total
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var lines: [LyricLine] = []
        /// Every line's text, including lines without a time.
        var texts: [String] = []
        private var lineBegin: TimeInterval?
        private var inLine = false
        private var text = ""
        private var words: [LyricWord] = []
        /// Open spans: their timing, where their text starts, and whether they're background vocals.
        private var spans: [(begin: TimeInterval?, end: TimeInterval?, start: Int, background: Bool)] = []

        private var background: Bool { spans.contains { $0.background } }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            switch local(name, qualifiedName) {
            case "p":
                inLine = true
                lineBegin = AppleTTML.seconds(attributes["begin"])
                text = ""
                words = []
            case "span" where inLine:
                let role = attributes.first { $0.key.hasSuffix("role") }?.value
                spans.append((AppleTTML.seconds(attributes["begin"]), AppleTTML.seconds(attributes["end"]), text.utf16.count,
                              background || role == "x-bg"))
            case "br" where inLine && !background:
                append(" ")
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard inLine, !background else { return }
            append(string)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch local(name, qualifiedName) {
            case "span" where inLine:
                guard let span = spans.popLast(), !span.background, let begin = span.begin else { return }
                // Only spans with their own letters are words; a span wrapping others (or just spaces) isn't.
                let range = span.start..<text.utf16.count
                let letters = String(text.utf16[text.utf16.index(text.utf16.startIndex, offsetBy: range.lowerBound)...]) ?? ""
                guard !letters.trimmingCharacters(in: .whitespaces).isEmpty, !words.contains(where: { $0.range.overlaps(range) }) else { return }
                words.append(LyricWord(time: begin, range: range, end: span.end))
            case "p" where inLine:
                inLine = false
                finishLine()
            default:
                break
            }
        }

        /// Collapses runs of whitespace, as rendered TTML does.
        private func append(_ string: String) {
            for character in string {
                if character.isWhitespace {
                    if !text.isEmpty && !text.hasSuffix(" ") { text.append(" ") }
                } else {
                    text.append(character)
                }
            }
        }

        private func finishLine() {
            // Trailing space off; word ranges stay valid since they only ever cover earlier text.
            while text.hasSuffix(" ") { text.removeLast() }
            let length = text.utf16.count
            let timed = words.sorted { $0.time < $1.time }.map { w in
                LyricWord(time: w.time, range: min(w.range.lowerBound, length)..<min(w.range.upperBound, length), end: w.end)
            }.filter { !$0.range.isEmpty }
            if !text.isEmpty { texts.append(text) }
            guard let time = lineBegin ?? timed.first?.time, !text.isEmpty else { return }
            lines.append(LyricLine(time: time, text: text, words: timed))
        }

        private func local(_ name: String, _ qualified: String?) -> String {
            (qualified ?? name).split(separator: ":").last.map(String.init) ?? name
        }
    }
}
