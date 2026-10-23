// AppleMusicLyricsProbe: an isolated experiment, not part of Auralis. Reads the word-timed lyrics Music.app has
// already downloaded into its own cache (read-only, no network, no account data) for the song playing now, and
// reports what timing they carry. Prints timing numbers and at most a short snippet of the first line.
//
//   swiftc -O main.swift -o probe && ./probe

import Foundation
import SQLite3

// MARK: The playing track (AppleScript; needs Automation access to Music, like Auralis has)

let script = NSAppleScript(source: """
tell application id "com.apple.Music"
    set t to current track
    return {name of t, artist of t, album of t, duration of t, player position, player state as string}
end tell
""")!
var error: NSDictionary?
let d = script.executeAndReturnError(&error)
guard error == nil, d.numberOfItems >= 6 else { print("Music isn't playing anything readable: \(error ?? [:])"); exit(1) }
let track = (title: d.atIndex(1)!.stringValue!, artist: d.atIndex(2)!.stringValue!, album: d.atIndex(3)!.stringValue!,
             duration: d.atIndex(4)!.doubleValue, position: d.atIndex(5)!.doubleValue)
print("Playing: \(track.title) / \(track.artist) / \(track.album), \(String(format: "%.1f", track.duration)) s, at \(String(format: "%.1f", track.position)) s")

// MARK: Cached lyrics responses (read-only)

let cache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.apple.Music")
var db: OpaquePointer?
let started = Date()
guard sqlite3_open_v2(cache.appendingPathComponent("Cache.db").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
    print("Can't open Music's cache read-only: \(String(cString: sqlite3_errmsg(db)))"); exit(1)
}
var statement: OpaquePointer?
let query = """
SELECT r.request_key, d.isDataOnFS, d.receiver_data FROM cfurl_cache_response r
JOIN cfurl_cache_receiver_data d USING(entry_ID) WHERE r.request_key LIKE '%syllable-lyrics%' ORDER BY r.time_stamp DESC
"""
guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { print("Query failed: \(String(cString: sqlite3_errmsg(db)))"); exit(1) }
var responses: [Data] = []
while sqlite3_step(statement) == SQLITE_ROW {
    let onDisk = sqlite3_column_int(statement, 1) == 1
    let bytes = sqlite3_column_blob(statement, 2), count = Int(sqlite3_column_bytes(statement, 2))
    guard let bytes else { continue }
    let blob = Data(bytes: bytes, count: count)
    if onDisk {
        // The blob is a file name in fsCachedData; only a plain UUID-shaped name is accepted.
        guard let name = String(data: blob, encoding: .utf8), name.range(of: "^[0-9A-Fa-f-]{36}$", options: .regularExpression) != nil,
              let data = try? Data(contentsOf: cache.appendingPathComponent("fsCachedData").appendingPathComponent(name)) else { continue }
        responses.append(data)
    } else {
        responses.append(blob)
    }
}
sqlite3_finalize(statement)
sqlite3_close(db)
print("Cache: \(responses.count) word-timed lyrics responses read in \(Int(Date().timeIntervalSince(started) * 1000)) ms")

// MARK: Match the exact recording

func fold(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
}
struct Song { let name, artist, album: String; let duration: Double?; let id: String; let isrc: String?; let ttml: String }
var songs: [Song] = []
for data in responses {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let items = json["data"] as? [[String: Any]] else { continue }
    for item in items {
        guard let a = item["attributes"] as? [String: Any],
              let lyric = ((item["relationships"] as? [String: Any])?["syllable-lyrics"] as? [String: Any])?["data"] as? [[String: Any]],
              let la = lyric.first?["attributes"] as? [String: Any] else { continue }
        var ttml: String?
        if let s = la["ttmlLocalizations"] as? String {
            ttml = s.hasPrefix("<") ? s : (try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: String])?.values.first
        } else if let dict = la["ttmlLocalizations"] as? [String: String] { ttml = dict.values.first }
        if ttml == nil { ttml = la["ttml"] as? String }
        guard let ttml else { continue }
        songs.append(Song(name: a["name"] as? String ?? "", artist: a["artistName"] as? String ?? "", album: a["albumName"] as? String ?? "",
                          duration: (a["durationInMillis"] as? Double).map { $0 / 1000 }, id: item["id"] as? String ?? "?",
                          isrc: a["isrc"] as? String, ttml: ttml))
    }
}
let matches = songs.filter { s in
    fold(s.name) == fold(track.title) && fold(s.artist) == fold(track.artist) && fold(s.album) == fold(track.album)
        && (s.duration.map { abs($0 - track.duration) <= 2 } ?? false)
}
guard let song = matches.first else {
    let titleOnly = songs.filter { fold($0.name) == fold(track.title) }
    print("No cached lyrics for this exact recording (\(titleOnly.count) with the same title). Music hasn't downloaded them, or evicted them.")
    exit(2)
}
print("Matched catalog song \(song.id) (ISRC \(song.isrc ?? "not given")): title, artist, album exact; duration \(String(format: "%.1f", song.duration!)) s vs \(String(format: "%.1f", track.duration)) s")

// MARK: Parse the TTML

func seconds(_ raw: String?) -> Double? {
    guard var v = raw?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
    if v.hasSuffix("ms") { return Double(v.dropLast(2)).map { $0 / 1000 } }
    if v.hasSuffix("s") { v.removeLast() }
    return v.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? .nan) }
}
final class TTML: NSObject, XMLParserDelegate {
    struct Word { var text: String; let begin: Double; let end: Double?; let background: Bool }
    struct Line { let begin: Double?; let end: Double?; var words: [Word]; var text: String }
    var lines: [Line] = []
    var timing = ""
    private var line: Line?
    private var spans: [(begin: Double?, end: Double?, text: String, background: Bool)] = []
    private var depthBG = 0
    func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        let local = (qualifiedName ?? name).split(separator: ":").last.map(String.init) ?? name
        if local == "tt" { timing = a["itunes:timing"] ?? a.first { $0.key.hasSuffix("timing") }?.value ?? "" }
        if local == "p" { line = Line(begin: seconds(a["begin"]), end: seconds(a["end"]), words: [], text: "") }
        if local == "span" {
            let bg = a.values.contains("x-bg")
            spans.append((seconds(a["begin"]), seconds(a["end"]), "", bg || spans.last?.background == true))
        }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) {
        if !spans.isEmpty { spans[spans.count - 1].text += s } else { line?.text += s }
    }
    func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let local = (qualifiedName ?? name).split(separator: ":").last.map(String.init) ?? name
        if local == "span", let span = spans.popLast() {
            if let begin = span.begin, !span.text.trimmingCharacters(in: .whitespaces).isEmpty {
                line?.words.append(Word(text: span.text, begin: begin, end: span.end, background: span.background))
            }
            line?.text += span.text
        }
        if local == "p", let l = line { lines.append(l); line = nil }
    }
}
let parser = XMLParser(data: Data(song.ttml.utf8))
let ttml = TTML()
parser.delegate = ttml
parser.shouldResolveExternalEntities = false
guard parser.parse() else { print("TTML didn't parse"); exit(3) }

let lead = ttml.lines.flatMap { $0.words.filter { !$0.background } }
let withEnd = lead.compactMap { w in w.end.map { (w, $0 - w.begin) } }
let held = withEnd.filter { $0.1 >= max(0.9, Double($0.0.text.filter(\.isLetter).count) * 0.15) }
var gaps: [Double] = []
for l in ttml.lines {
    let ws = l.words.filter { !$0.background }
    for (a, b) in zip(ws, ws.dropFirst()) { if let e = a.end, b.begin - e > 0.15 { gaps.append(b.begin - e) } }
}
let durations = withEnd.map(\.1).sorted()
print("Timing: \(ttml.timing.isEmpty ? "unlabeled" : ttml.timing); \(ttml.lines.count) lines, \(lead.count) lead-vocal words/syllables (+\(ttml.lines.flatMap(\.words).count - lead.count) background)")
print("  word starts: \(lead.count)/\(lead.count); word ends: \(withEnd.count)/\(lead.count)")
if !durations.isEmpty {
    print(String(format: "  word length: median %.2f s, longest %.2f s; held (≥0.9 s): %d", durations[durations.count / 2], durations.last!, held.count))
    print(String(format: "  pauses between words (>0.15 s): %d, longest %.2f s", gaps.count, gaps.max() ?? 0))
}
if let first = ttml.lines.first {
    let text = first.text.trimmingCharacters(in: .whitespacesAndNewlines)
    print("  first line at \(String(format: "%.2f", first.begin ?? first.words.first?.begin ?? -1)) s: \"\(text.prefix(24))\(text.count > 24 ? "…" : "")\"")
}
if let (w, len) = held.max(by: { $0.1 < $1.1 }) {
    print(String(format: "  longest held: \"%@\" from %.2f s for %.2f s", w.text.trimmingCharacters(in: .whitespaces), w.begin, len))
}

// Optional: `probe --words FROM TO` prints each lead word's start and end between those song times.
if let i = CommandLine.arguments.firstIndex(of: "--words"), CommandLine.arguments.count > i + 2,
   let from = Double(CommandLine.arguments[i + 1]), let to = Double(CommandLine.arguments[i + 2]) {
    for w in lead where w.begin >= from && w.begin <= to {
        print(String(format: "  %7.2f-%7.2f  %@", w.begin, w.end ?? -1, w.text.trimmingCharacters(in: .whitespaces)))
    }
}

// MARK: Cross-check against LRCLIB's independent line timing

var components = URLComponents(string: "https://lrclib.net/api/search")!
components.queryItems = [URLQueryItem(name: "track_name", value: track.title), URLQueryItem(name: "artist_name", value: track.artist)]
var request = URLRequest(url: components.url!, timeoutInterval: 10)
request.setValue("Auralis-probe/1.0", forHTTPHeaderField: "User-Agent")
let done = DispatchSemaphore(value: 0)
URLSession.shared.dataTask(with: request) { data, _, _ in
    defer { done.signal() }
    guard let data, let results = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
          let synced = results.first(where: { ($0["syncedLyrics"] as? String) != nil && abs(($0["duration"] as? Double ?? 0) - track.duration) <= 3 })?["syncedLyrics"] as? String
    else { print("LRCLIB: no synced lyrics within 3 s to compare against"); return }
    let lrc = synced.split(separator: "\n").compactMap { l -> Double? in
        guard l.hasPrefix("["), let close = l.firstIndex(of: "]") else { return nil }
        return seconds(String(l[l.index(after: l.startIndex)..<close]))
    }
    let apple = ttml.lines.compactMap { $0.begin ?? $0.words.first?.begin }
    let deltas = apple.compactMap { a in lrc.map { abs($0 - a) }.min() }.sorted()
    print(String(format: "LRCLIB cross-check: %d Apple lines vs %d LRCLIB lines; nearest-line difference median %.2f s, 90th percentile %.2f s",
                 apple.count, lrc.count, deltas[deltas.count / 2], deltas[deltas.count * 9 / 10]))
}.resume()
done.wait()
