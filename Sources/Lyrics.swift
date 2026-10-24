import AppKit
import Observation
import os
import SwiftUI

// MARK: - Model

/// A timed word or syllable, from enhanced LRC.
struct LyricWord: Equatable {
    var time: TimeInterval
    /// UTF-16 offsets into the line's text (what Core Text measures).
    var range: Range<Int>
    /// When the voice leaves it, only when the lyrics say so (an end stamp right after it). Without one, all that's
    /// known is that the next word starts later; the gap may be a rest, so a word is never treated as held on that.
    var end: TimeInterval? = nil

    func moved(by delta: TimeInterval) -> LyricWord {
        LyricWord(time: max(0, time + delta), range: range, end: end.map { max(0, $0 + delta) })
    }
}

struct LyricLine: Equatable {
    var time: TimeInterval
    var text: String
    /// Empty when only the line's start is known (plain LRC).
    var words: [LyricWord] = []

    /// Real word or syllable timing, not just a stamp on the whole line.
    var hasWordTiming: Bool { words.count >= 2 || words.first?.end != nil }

    /// Lines switch slightly early so they read in time with the voice.
    static let lead: TimeInterval = 0.15
    static let margin: TimeInterval = 0.005

    /// When each upcoming line starts, as dates: views update exactly then instead of polling. Each wake-up comes
    /// `margin` after the start: exactly on it, rounding put the position a hair before the line half the time, so the
    /// line stayed unshown until something else redrew the view (seconds late, or skipped when the next one lit).
    static func schedule(_ lines: [LyricLine], snapshot: PlaybackSnapshot, now: Date) -> [Date] {
        guard snapshot.isPlaying, let position = snapshot.position(at: now) else { return [now] }
        return [now] + lines.compactMap { line in
            let wait = (line.time - lead - position) / snapshot.rate + margin
            return wait > 0 ? now.addingTimeInterval(wait) : nil
        }
    }

    static func index(in lines: [LyricLine], snapshot: PlaybackSnapshot, at date: Date) -> Int? {
        index(at: (snapshot.position(at: date) ?? 0) + lead, in: lines)
    }

    /// The line being sung at `position`: the last one that has started.
    static func index(at position: TimeInterval, in lines: [LyricLine]) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].time <= position { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? nil : low - 1
    }
}

enum LyricsState: Equatable {
    case off
    case loading
    case synced([LyricLine], source: String)
    case plain(String, source: String)
    case instrumental(source: String)
    /// Looked everywhere allowed; the reason says where, and what would help.
    case unavailable(String)
    /// A lookup that failed (network); not cached, so the next song or a restart tries again.
    case failed(String)

    var source: String? {
        switch self {
        case .synced(_, let source), .plain(_, let source), .instrumental(let source): return source
        default: return nil
        }
    }

    var isSynced: Bool {
        guard case .synced = self else { return false }
        return true
    }

    var hasWordTiming: Bool {
        guard case .synced(let lines, _) = self else { return false }
        return lines.contains(where: \.hasWordTiming)
    }

    /// What the timing really is, so a line-timed sweep is never passed off as following the words.
    var timing: String? {
        guard case .synced(let lines, _) = self else { return nil }
        return lines.contains(where: \.hasWordTiming) ? "word timing" : "line timing"
    }
}

/// Lyric timing health, as numbers only (never titles, lyrics or audio): how far each new playback position landed
/// from where Auralis had extrapolated it, and how late each lyric line lit. Logged under the "LyricTiming" category
/// (`log stream --predicate 'category == "LyricTiming"'`) and summed up in Settings › Diagnostics.
@Observable
final class LyricTimingDiagnostics {
    static let shared = LyricTimingDiagnostics()
    @ObservationIgnored private let log = Logger(subsystem: "com.alemartinez.Auralis", category: "LyricTiming")

    private(set) var updates = 0
    /// Updates that moved the position by more than `tolerance`: seeks, stalls, or a stale clock.
    private(set) var corrections = 0
    private(set) var worstCorrection = 0.0
    private(set) var lines = 0
    /// Lines that lit more than `tolerance` after they started.
    private(set) var lateLines = 0
    private(set) var worstLateness = 0.0
    /// Lines passed over without lighting, outside a seek.
    private(set) var skippedLines = 0

    static let tolerance = 0.25
    @ObservationIgnored private var lastCorrection = Date.distantPast

    /// A new position from `source` for the same, playing song: `error` = reported minus extrapolated, in seconds.
    func position(error: Double, source: ProviderKind, now: Date = Date()) {
        updates += 1
        guard abs(error) > Self.tolerance else { return }
        corrections += 1
        worstCorrection = max(worstCorrection, abs(error))
        lastCorrection = now
        log.info("position correction \(error, format: .fixed(precision: 3), privacy: .public) s from \(source.rawValue, privacy: .public)")
    }

    /// The shown line moved forward by `step` lines, `lateness` seconds after the newest one started.
    func line(step: Int, lateness: Double, now: Date = Date()) {
        lines += 1
        // Right after a correction (a seek), moving several lines at once is expected.
        let seek = now.timeIntervalSince(lastCorrection) < 1
        if lateness > Self.tolerance && !seek {
            lateLines += 1
            worstLateness = max(worstLateness, lateness)
        }
        if step > 1 && !seek { skippedLines += step - 1 }
        log.debug("line \(lateness, format: .fixed(precision: 3), privacy: .public) s, step \(step, privacy: .public)")
        if lateness > Self.tolerance || step > 1 {
            log.info("line late \(lateness, format: .fixed(precision: 3), privacy: .public) s, step \(step, privacy: .public)\(seek ? " after seek" : "", privacy: .public)")
        }
    }

    var summary: String {
        "\(updates) position updates, \(corrections) corrected by more than \(Int(Self.tolerance * 1000)) ms (worst \(String(format: "%.2f", worstCorrection)) s). "
            + "\(lines) line changes, \(lateLines) late (worst \(String(format: "%.2f", worstLateness)) s), \(skippedLines) skipped."
    }
}

/// The current song's lyrics, owned by the session so every surface can read them.
@Observable
final class LyricsModel {
    var state = LyricsState.off
    /// For Apple Music playback with the cache source on: whether Music's own lyrics were used, and if not, why.
    var appleMusic: String?
    /// The latest look at Music's cache for this song (a recheck while waiting for its lyrics, or what it found).
    var check: String?
    /// Settings' lyric offset in milliseconds, kept here so every display (Lyrics Window, Edge Lyrics, Mini Player,
    /// notch) shifts by the same amount.
    var offset = 0.0

    /// Playback as lyric displays should see it: shifted by the offset (positive shows lyrics earlier). The lyrics
    /// themselves are untouched, and every display uses this one shifted position, so they stay in step.
    func playback(_ snapshot: PlaybackSnapshot) -> PlaybackSnapshot {
        guard offset != 0, let elapsed = snapshot.elapsed else { return snapshot }
        var shifted = snapshot
        shifted.elapsed = elapsed + offset / 1000
        return shifted
    }
}

// MARK: - LRC

/// Timed lyrics: `[mm:ss.xx]line`, several stamps per line allowed, `[offset:±ms]`, other tags ignored.
/// Enhanced LRC word stamps (`<mm:ss.xx>` before words or syllables, optionally one closing the line) become `words`.
enum LRC {
    static func parse(_ text: String) -> [LyricLine] {
        var offset = 0.0
        var lines: [LyricLine] = []
        for raw in text.components(separatedBy: .newlines) {
            var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
            var times: [TimeInterval] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                rest = rest[rest.index(after: close)...]
                if let time = time(tag) {
                    times.append(time)
                } else if tag.lowercased().hasPrefix("offset:") {
                    offset = (Double(tag.dropFirst(7).trimmingCharacters(in: .whitespaces)) ?? 0) / 1000
                }
            }
            guard let first = times.first else { continue }
            let (text, stamped) = words(rest)
            // Word stamps are absolute; a line repeated under several stamps reuses them relative to its first one.
            let valid = stamped.first.map { $0.time >= first - 1 && $0.time <= first + 60 } ?? false
            lines += times.map { time in
                LyricLine(time: time, text: text, words: valid ? stamped.map { $0.moved(by: time - first) } : [])
            }
        }
        // A positive offset shows lines earlier.
        return lines.map { line in
            var line = line
            line.time = max(0, line.time - offset)
            line.words = line.words.map { $0.moved(by: -offset) }
            return line
        }.sorted { $0.time < $1.time }
    }

    /// The text with word stamps removed, and each stamped piece's start and range in it. Text before the first stamp
    /// has no time of its own, so it isn't a word. A stamp followed by nothing but spaces ends the word before it.
    /// Times that run backward mean the stamps can't be trusted: none.
    static func words(_ body: Substring) -> (text: String, words: [LyricWord]) {
        let pattern = try! NSRegularExpression(pattern: "<([0-9]+:[0-9]+(?:[.:][0-9]+)?)>")
        let source = String(body)
        let ns = source as NSString
        var full = "", words: [LyricWord] = []
        var cursor = 0
        var pendingTime: TimeInterval?
        func flush(_ end: Int) {
            let piece = ns.substring(with: NSRange(location: cursor, length: end - cursor))
            let start = full.utf16.count
            full += piece
            if let pendingTime { words.append(LyricWord(time: pendingTime, range: start..<full.utf16.count)) }
        }
        for match in pattern.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            flush(match.range.location)
            pendingTime = time(Substring(ns.substring(with: match.range(at: 1))))
            cursor = match.range.location + match.range.length
        }
        flush(ns.length)
        let trimmed = full.trimmingCharacters(in: .whitespaces)
        guard zip(words, words.dropFirst()).allSatisfy({ $0.time <= $1.time }) else { return (trimmed, []) }
        let utf16 = Array(full.utf16)
        words = words.reduce(into: []) { kept, word in
            let blank = utf16[word.range].allSatisfy { $0 == 32 || $0 == 9 }
            if blank, let last = kept.indices.last { kept[last].end = kept[last].end ?? word.time } else if !blank { kept.append(word) }
        }
        guard !words.isEmpty else { return (trimmed, []) }
        // Keep ranges pointing at the same characters once leading spaces are trimmed.
        let lead = full.utf16.count - full.drop { $0 == " " || $0 == "\t" }.utf16.count
        let length = trimmed.utf16.count
        return (trimmed, words.map { word in
            LyricWord(time: word.time, range: min(max(word.range.lowerBound - lead, 0), length)..<min(max(word.range.upperBound - lead, 0), length),
                      end: word.end)
        })
    }

    private static func time(_ tag: Substring) -> TimeInterval? {
        let parts = tag.split(separator: ":")
        guard parts.count >= 2, let minutes = Int(parts[0]), var seconds = Double(parts[1]) else { return nil }
        if parts.count == 3, let hundredths = Double(parts[2]) { seconds += hundredths / 100 } // mm:ss:xx
        return Double(minutes) * 60 + seconds
    }
}

// MARK: - LRCLIB

/// lrclib.net: a free, open lyrics database with a documented public API meant for apps (no key). Lyrics there are
/// contributed by users; LRCLIB doesn't license them from publishers. Only used when the user turns on online lookup.
enum LRCLIB {
    struct Record: Decodable {
        var trackName: String?
        var artistName: String?
        var duration: Double?
        var instrumental: Bool?
        var plainLyrics: String?
        var syncedLyrics: String?
    }

    static func lookup(_ snapshot: PlaybackSnapshot) async -> LyricsState {
        guard let title = snapshot.title, let artist = snapshot.artist else {
            return .unavailable("LRCLIB needs a title and artist, and \(snapshot.appName) didn't provide both.")
        }
        do {
            // A server error on the exact match (LRCLIB's /get sometimes answers 503) shouldn't sink the lookup:
            // search may still work, and only a failure there is reported.
            if let album = snapshot.album, let duration = snapshot.duration,
               let record: Record = try? await fetch("get", ["track_name": title, "artist_name": artist, "album_name": album,
                                                             "duration": String(Int(duration.rounded()))]),
               let state = state(record) {
                return state
            }
            // Exact matching needs the same album and duration; search catches "Song" vs "Song (feat. X)" and singles.
            let results: [Record] = try await fetch("search", ["track_name": title, "artist_name": artist]) ?? []
            if let best = pick(results, duration: snapshot.duration), let state = state(best) { return state }
            return .unavailable("LRCLIB has no lyrics for this song.")
        } catch {
            return .failed("Couldn't reach LRCLIB. Check your internet connection.")
        }
    }

    /// Closest duration (within 3 s when known), preferring timed lyrics.
    static func pick(_ results: [Record], duration: TimeInterval?) -> Record? {
        let close = results.filter { record in
            guard let duration, let other = record.duration else { return true }
            return abs(other - duration) <= 3
        }
        return close.first { !($0.syncedLyrics ?? "").isEmpty } ?? close.first { !($0.plainLyrics ?? "").isEmpty || $0.instrumental == true }
    }

    static func state(_ record: Record) -> LyricsState? {
        if record.instrumental == true { return .instrumental(source: "LRCLIB") }
        if let synced = record.syncedLyrics, case let lines = LRC.parse(synced), lines.count >= 2 {
            return .synced(lines, source: "LRCLIB")
        }
        if let plain = PlaybackSnapshot.clean(record.plainLyrics) { return .plain(plain, source: "LRCLIB") }
        return nil
    }

    /// `nil` for 404 (no match); throws for network and server errors.
    private static func fetch<T: Decodable>(_ endpoint: String, _ query: [String: String]) async throws -> T? {
        var components = URLComponents(string: "https://lrclib.net/api/\(endpoint)")!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: components.url!, timeoutInterval: 10)
        // LRCLIB asks clients to identify themselves.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        request.setValue("Auralis/\(version) (macOS music companion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - Lookup

/// Finds lyrics for the current song while something shows them, and publishes them on `session.lyrics`.
/// Order: a `.lrc` file beside a local Music track, lyrics embedded in Music, then LRCLIB if allowed.
/// Spotify and Apple Music don't offer their licensed lyrics to other apps, so nothing else is used.
/// The recording lyrics were found for. Title and artist alone also match a live take, a remix or another album's
/// version, whose timing differs. Album and duration tell those apart, but only when both sides know them: a source
/// that leaves one out (or fills it in a moment later) still gets the same song's lyrics.
struct LyricsIdentity: Equatable {
    var key: String
    var album: String?
    var duration: TimeInterval?

    init(_ snapshot: PlaybackSnapshot) {
        key = LyricsService.key(snapshot)
        album = snapshot.album.map(LyricsService.fold).flatMap { $0.isEmpty ? nil : $0 }
        duration = snapshot.duration
    }

    /// Durations within 2 s are the same recording, the tolerance Music's own lyrics cache matches with.
    func sameRecording(_ other: LyricsIdentity) -> Bool {
        guard key == other.key else { return false }
        if let album, let otherAlbum = other.album, album != otherAlbum { return false }
        if let duration, let otherDuration = other.duration, abs(duration - otherDuration) > 2 { return false }
        return true
    }

    func filled(from other: LyricsIdentity) -> LyricsIdentity {
        var result = self
        result.album = album ?? other.album
        result.duration = duration ?? other.duration
        return result
    }
}

final class LyricsService {
    private let store: SettingsStore
    private let session: MusicSessionManager
    private var identity: LyricsIdentity?
    private var task: Task<Void, Never>?
    private var cache: [(identity: LyricsIdentity, state: LyricsState)] = []
    /// Music's lyrics cache, and when to look in it again (tests use a made-up cache and a quick schedule).
    private let appleMusic: AppleMusicLyricsCache
    private let rechecks: [Double]
    /// Re-reads the player every few seconds while timed lyrics are shown, so a seek the player didn't announce
    /// (and the system session didn't catch) is picked up quickly.
    private var follow: Timer?

    init(store: SettingsStore, session: MusicSessionManager, appleMusic: AppleMusicLyricsCache = .shared, rechecks: [Double] = LyricsService.rechecks) {
        self.store = store
        self.session = session
        self.appleMusic = appleMusic
        self.rechecks = rechecks
        session.lyrics.offset = store.settings.lyricsOffset
        store.observe { [weak self] old, new in
            if old.lyricsOffset != new.lyricsOffset { session.lyrics.offset = new.lyricsOffset }
            guard let self, old.lyricsWanted != new.lyricsWanted || old.lyricsOnline != new.lyricsOnline
                    || old.lyricsAppleMusicCache != new.lyricsAppleMusicCache else { return }
            if old.lyricsOnline != new.lyricsOnline || old.lyricsAppleMusicCache != new.lyricsAppleMusicCache { self.cache.removeAll() }
            self.identity = nil
            self.refresh()
        }
        trackSession()
        refresh()
        NotificationCenter.default.addObserver(forName: .retryLyrics, object: nil, queue: .main) { [weak self] _ in self?.retry() }
        follow = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, self.store.settings.lyricsWanted, case .synced = self.session.lyrics.state,
                  self.session.current?.isPlaying == true else { return }
            self.session.refreshCurrent()
        }
        follow?.tolerance = 0.5
    }

    /// Same song across a source switch or metadata refresh: same key, no new lookup.
    static func key(_ snapshot: PlaybackSnapshot) -> String {
        [snapshot.title, snapshot.artist].map { fold($0 ?? "") }.joined(separator: "|")
    }

    static func fold(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    private func trackSession() {
        withObservationTracking {
            _ = session.current?.title
            _ = session.current?.artist
            _ = session.current?.album
            _ = session.current?.duration
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.refresh(); self?.trackSession() }
        }
    }

    /// When to look in Music's cache again after a song starts without Apple's lyrics: Music saves them as the song
    /// starts, often a moment after Auralis first looks, sometimes later. Bounded; finding them ends the rechecks.
    static let rechecks: [Double] = [1.5, 3, 6, 12, 24]

    /// Looks again from scratch for the song playing (Settings › Diagnostics › Retry Lyrics).
    func retry() {
        if let identity { cache.removeAll { $0.identity.sameRecording(identity) } }
        refresh(force: true)
    }

    private static func isApple(_ state: LyricsState) -> Bool { state.source == AppleMusicLyricsCache.source }

    private func refresh(force: Bool = false) {
        let model = session.lyrics
        guard store.settings.lyricsWanted else {
            task?.cancel()
            task = nil
            identity = nil
            model.state = .off
            return
        }
        guard let snapshot = session.current, snapshot.title != nil else {
            task?.cancel()
            task = nil
            identity = nil
            model.state = .unavailable("Nothing is playing.")
            return
        }
        let identity = LyricsIdentity(snapshot)
        let appleCache = store.settings.lyricsAppleMusicCache
        // A metadata refresh that only fills in the album or duration is the same recording: keep its lyrics. But the
        // album and duration are what Music's cache is searched by, so if they've just arrived, look there now.
        if !force, let current = self.identity, current.sameRecording(identity) {
            self.identity = current.filled(from: identity)
            if task == nil, appleCache, !Self.isApple(model.state), let track = Self.appleTrack(snapshot) {
                task = Task { @MainActor [weak self] in await self?.recheck(track, identity) }
            }
            return
        }
        self.identity = identity
        task?.cancel()
        task = nil
        model.check = nil
        if let cached = cache.last(where: { $0.identity.sameRecording(identity) }) {
            model.state = cached.state
            // Lyrics from elsewhere last time: Music may have Apple's own by now.
            if appleCache, !Self.isApple(cached.state), let track = Self.appleTrack(snapshot) {
                task = Task { @MainActor [weak self] in await self?.recheck(track, identity, immediately: true) }
            }
            return
        }
        model.state = .loading
        model.appleMusic = nil
        let online = store.settings.lyricsOnline
        let music = session.provider(.appleMusic) as? ScriptableAppProvider
        task = Task { @MainActor [weak self] in
            let (state, apple) = await Self.lookup(snapshot, music: music, online: online, appleCache: appleCache, cache: self?.appleMusic ?? .shared)
            guard let self, !Task.isCancelled, self.isCurrent(identity) else { return }
            self.publish(state, apple: apple, identity: identity)
            // Not (yet) in Music's cache: whatever else was found shows meanwhile, and Apple's lyrics replace it if they
            // turn up for this same recording.
            if case .found = apple { self.task = nil; return }
            guard appleCache, let track = Self.appleTrack(snapshot) else { self.task = nil; return }
            await self.recheck(track, identity)
        }
    }

    /// Looks in Music's cache again on the `rechecks` schedule, and switches to Apple's lyrics once they're there.
    /// Stops on a song change (the task is cancelled, and every step checks it's still the same recording).
    @MainActor
    private func recheck(_ track: AppleMusicLyricsCache.Track, _ identity: LyricsIdentity, immediately: Bool = false) async {
        let schedule = (immediately ? [0] : []) + rechecks
        for (i, delay) in schedule.enumerated() {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, isCurrent(identity) else { return }
            let result = await appleMusic.lyrics(for: track)
            guard !Task.isCancelled, isCurrent(identity) else { return }
            if case .found(let found) = result {
                publish(found, apple: result, identity: identity)
                session.lyrics.check = "Found when looked again (\(i + 1) of \(schedule.count))"
                task = nil
                return
            }
            session.lyrics.check = "Not in Music's cache yet; looked again \(i + 1) of \(schedule.count) times"
        }
        session.lyrics.check = "Not in Music's cache after looking again \(schedule.count) times"
        task = nil
    }

    private func isCurrent(_ identity: LyricsIdentity) -> Bool { self.identity?.sameRecording(identity) == true }

    private func publish(_ state: LyricsState, apple: AppleMusicLyricsCache.Result?, identity: LyricsIdentity) {
        // Only lyrics are remembered, never their absence: "none" now can be Apple's lyrics a moment later.
        switch state {
        case .synced, .plain, .instrumental:
            if cache.count > 100 { cache.removeAll() }
            cache.removeAll { $0.identity == identity }
            cache.append((identity, state))
        case .off, .loading, .unavailable, .failed:
            break
        }
        session.lyrics.state = state
        session.lyrics.appleMusic = apple.map { Self.describe($0, using: state) }
    }

    static func describe(_ apple: AppleMusicLyricsCache.Result, using state: LyricsState) -> String {
        let fallback = state.source.map { "using \($0)" } ?? "no other lyrics found"
        switch apple {
        case .found: return "Used"
        case .notCached: return "Not in Music's lyrics cache for this song; \(fallback)"
        case .unavailable(let reason): return "\(reason) Unavailable; \(fallback)"
        }
    }

    /// What Music's cache is matched against: the song as Music itself reports it.
    static func appleTrack(_ snapshot: PlaybackSnapshot) -> AppleMusicLyricsCache.Track? {
        guard snapshot.appBundleID == ScriptableApp.appleMusic.bundleID, let title = snapshot.title, let artist = snapshot.artist,
              let album = snapshot.album, let duration = snapshot.duration else { return nil }
        return AppleMusicLyricsCache.Track(title: title, artist: artist, album: album, duration: duration)
    }

    /// Best lyrics for `snapshot`. For Apple Music playback: Music's own lyrics from its cache (word-timed, line-timed or
    /// untimed), then lyrics on this Mac (a `.lrc` beside the file, or embedded), then LRCLIB, synced before plain.
    /// Other sources: LRCLIB. The second value says what Music's cache had, when it was asked.
    @MainActor
    static func lookup(_ snapshot: PlaybackSnapshot, music: ScriptableAppProvider?, online: Bool, appleCache: Bool = false,
                       cache: AppleMusicLyricsCache = .shared) async -> (LyricsState, AppleMusicLyricsCache.Result?) {
        if snapshot.provider == .demo { return (.synced(DemoLyrics.lines(for: snapshot), source: "Demo"), nil) }
        let fromMusic = snapshot.appBundleID == ScriptableApp.appleMusic.bundleID
        var apple: AppleMusicLyricsCache.Result?
        if appleCache, let track = appleTrack(snapshot) {
            let result = await cache.lyrics(for: track)
            apple = result
            if case .found(let state) = result { return (state, apple) }
        }
        var local: LyricsState?
        if fromMusic, let music, let title = snapshot.title {
            let (embedded, path) = await music.localLyrics(title: title)
            if let path {
                let lrc = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("lrc")
                if let text = try? String(contentsOf: lrc, encoding: .utf8), case let lines = LRC.parse(text), lines.count >= 2 {
                    local = .synced(lines, source: "Local .lrc file")
                }
            }
            if local == nil, let embedded {
                let lines = LRC.parse(embedded)
                local = lines.count >= 2 ? .synced(lines, source: "Embedded in Music") : .plain(embedded, source: "Embedded in Music")
            }
        }
        if let local { return (local, apple) }
        if online { return (await LRCLIB.lookup(snapshot), apple) }
        switch fromMusic {
        case true:
            return (.unavailable("Music has no lyrics for this song in its cache or saved with the file. Turn on online lookup (LRCLIB) in Settings › Lyrics & Notifications."), apple)
        case false:
            return (.unavailable("\(snapshot.appName) doesn't share lyrics with other apps. Turn on online lookup (LRCLIB) in Settings › Lyrics & Notifications."), apple)
        }
    }
}

extension Notification.Name {
    /// Settings › Diagnostics › Retry Lyrics.
    static let retryLyrics = Notification.Name("AuralisRetryLyrics")
}

/// Generated timed lines for demo mode, so the synced view can be tried with nothing playing.
enum DemoLyrics {
    static func lines(for snapshot: PlaybackSnapshot) -> [LyricLine] {
        let words = ["Demo lyrics for “\(snapshot.title ?? "Demo")”", "Every line here is generated", "So the timing can be tested",
                     "Without a real song playing", "", "Lines light up as they're sung", "And scroll to stay in view",
                     "Pause, and they wait for you", "Skip, and they start again", "Ooooooh, a note held long"]
        // Word-timed with end stamps, so the word sweep and held notes can be tried in demo mode too.
        return (0..<25).map { i in
            let text = words[i % words.count]
            let line = LyricLine(time: Double(i) * 8, text: text)
            return LRC.parse(DemoLyrics.enhanced(line)).first ?? line
        }
    }

    /// `line` as enhanced LRC with an end stamp after every word: 0.4 s a word, a short breath between, and 2.4 s for
    /// a drawn-out vowel ("Ooooooh").
    static func enhanced(_ line: LyricLine) -> String {
        func stamp(_ t: TimeInterval) -> String { String(format: "%02d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }
        var t = line.time
        let timed = line.text.split(separator: " ").map { word -> String in
            let start = t
            t += word.lowercased().contains("ooo") ? 2.4 : 0.4
            defer { t += 0.05 }
            return "<\(stamp(start))>\(word)<\(stamp(t))>"
        }
        return "[\(stamp(line.time))]" + timed.joined(separator: " ")
    }
}

// MARK: - Views

/// The line being sung right now, for the Mini Player and the notch. Only with timed lyrics.
struct CurrentLyricLine: View {
    let session: MusicSessionManager
    let font: Font

    var body: some View {
        if case .synced(let lines, _) = session.lyrics.state, let current = session.current {
            FollowingLyrics(lines: lines, playback: session.lyrics.playback(current)) { i in
                LineText(text: i.map { lines[$0].text } ?? "", font: font)
            }
        }
    }

    /// Re-renders only when the line changes, not on every tick.
    private struct LineText: View, Equatable {
        let text: String
        let font: Font
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        static func == (a: Self, b: Self) -> Bool { a.text == b.text }

        var body: some View {
            Text(text.isEmpty ? "♪" : text).font(font).lineLimit(1)
                .id(text)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                .animation(.easeOut(duration: 0.25), value: text)
        }
    }
}

/// The current line as a small caption hanging just below a widget, inside its transparent margin.
struct LyricCaption: View {
    let session: MusicSessionManager
    let width: CGFloat

    var body: some View {
        if case .synced = session.lyrics.state {
            CurrentLyricLine(session: session, font: .system(size: 11, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(.regularMaterial, in: Capsule())
                .environment(\.colorScheme, .dark)
                .frame(maxWidth: width)
                .offset(y: 23)
                .allowsHitTesting(false)
        }
    }
}

struct LyricsWindowView: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let ui: WidgetUIState
    let actions: WidgetActions
    let margin: CGFloat

    var body: some View {
        let s = store.settings
        let radius = min(s.lyricsWindow.cornerRadius, 40)
        let type = Typography(s, side: 0)
        let current = session.current
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                MarqueeText(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing",
                            font: .system(size: 14, weight: type.titleWeight, design: type.design))
                MarqueeText(current.map { $0.artist ?? $0.appName } ?? "Lyrics", font: .system(size: 12, design: type.design))
                    .foregroundStyle(.secondary)
            }
            .marqueeScope(store, .lyrics)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            .allowsHitTesting(false) // The header drags the window.
            LyricsBody(session: session, settings: s)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let source = session.lyrics.state.source {
                Text("Lyrics: \(source)\(session.lyrics.state.timing.map { " · \($0)" } ?? "")").font(.caption2).foregroundStyle(.tertiary)
                    .padding(.horizontal, 16).padding(.bottom, 8).allowsHitTesting(false)
            }
        }
        .frame(width: s.lyricsWidth, height: s.lyricsHeight)
        .background {
            ZStack {
                BackdropView(style: .glass, cornerRadius: radius)
                if let color = session.artworkColor {
                    LinearGradient(colors: [Color(nsColor: color).opacity(0.25), .clear], startPoint: .top, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
                InteractionLayer(ui: ui, actions: actions)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .hairline(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if ui.hovering && !s.lyricsWindow.locked {
                ResizeGrip(actions: actions).frame(width: 16, height: 16).padding(4).transition(.opacity)
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .padding(margin)
        .animation(s.animation(), value: ui.hovering)
    }
}

struct LyricsBody: View {
    let session: MusicSessionManager
    let settings: Settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let type = Typography(settings, side: 0)
        switch session.lyrics.state {
        case .synced(let lines, _):
            if let current = session.current {
                SyncedLyrics(lines: lines, playback: session.lyrics.playback(current), settings: settings, artwork: session.artworkColor,
                             reduceMotion: reduceMotion)
            }
        case .plain(let text, _):
            ScrollView(showsIndicators: false) {
                Text(text).font(.system(size: settings.lyricsFontSize, weight: .medium, design: type.design))
                    .lineSpacing(settings.lyricsFontSize * 0.35)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .textSelection(.enabled)
            }
        case .loading:
            message("Looking for lyrics…", detail: nil, progress: true)
        case .instrumental:
            message("♪ Instrumental", detail: nil)
        case .unavailable(let reason), .failed(let reason):
            message("No lyrics available", detail: reason)
        case .off:
            message("Lyrics are off", detail: nil)
        }
    }

    private func message(_ title: String, detail: String?, progress: Bool = false) -> some View {
        VStack(spacing: 8) {
            if progress { ProgressView().controlSize(.small) } else { Image(systemName: "quote.bubble").font(.title2).foregroundStyle(.secondary) }
            Text(title).font(.headline)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

/// Timed lyrics following playback: wakes only when a line starts (`LyricCursor`); within a line, Core Animation
/// plays the highlight. Also the settings preview, with made-up playback.
struct SyncedLyrics: View {
    let lines: [LyricLine]
    let playback: PlaybackSnapshot
    let settings: Settings
    let artwork: NSColor?
    let reduceMotion: Bool
    /// Reactive effects follow `SimulatedAudio` instead of the music (the settings preview).
    var simulatedAudio = false

    var body: some View {
        let look = {
            var look = LyricLook(settings, artwork: artwork, reduceMotion: reduceMotion)
            look.reactive?.simulated = simulatedAudio
            return look
        }()
        FollowingLyrics(lines: lines, playback: playback) { current in
            SyncedLines(lines: lines, current: current, playback: playback, look: look)
        }
    }
}

/// Which line is being sung: worked out from playback now, then again exactly when the next line starts. Every
/// playback change (a seek, pause, speed change or fresh position) recomputes it and re-arms the one timer, so nothing
/// rides on a schedule made before the change.
@Observable
final class LyricCursor {
    private(set) var index: Int?
    @ObservationIgnored private var timer: Timer?

    func follow(_ lines: [LyricLine], _ playback: PlaybackSnapshot?, now: Date = Date()) {
        timer?.invalidate()
        guard let playback else { index = nil; return }
        let i = LyricLine.index(in: lines, snapshot: playback, at: now)
        if i != index { index = i }
        guard let next = LyricLine.schedule(lines, snapshot: playback, now: now).dropFirst().first else { return }
        // Common modes: keeps firing while a window is being dragged or resized.
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in self?.follow(lines, playback) }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    deinit { timer?.invalidate() }
}

/// Hands its content the line being sung, following `playback`.
struct FollowingLyrics<Content: View>: View {
    let lines: [LyricLine]
    let playback: PlaybackSnapshot
    @ViewBuilder let content: (Int?) -> Content
    @State private var cursor = LyricCursor()

    var body: some View {
        content(cursor.index)
            .onAppear { cursor.follow(lines, playback) }
            .onChange(of: playback) { cursor.follow(lines, playback) }
            .onChange(of: lines) { cursor.follow(lines, playback) }
            .onDisappear { cursor.follow(lines, nil) }
    }
}

/// The timed lines, gliding so the current one stays centered (`LyricStack`). Only the current line sees playback
/// updates, so a position update re-renders that one line and nothing else.
private struct SyncedLines: View {
    let lines: [LyricLine]
    let current: Int?
    let playback: PlaybackSnapshot
    let look: LyricLook

    var body: some View {
        LyricStack(lines: lines, current: current, playback: playback, look: look)
            .onChange(of: current) { old, line in
                if let line, let old, line > old, let position = playback.position() {
                    LyricTimingDiagnostics.shared.line(step: line - old, lateness: position + LyricLine.lead - lines[line].time)
                }
            }
    }
}

final class LyricsWidgetController: WidgetWindowController {
    init(store: SettingsStore, session: MusicSessionManager) {
        super.init(name: "Lyrics", store: store, session: session, settingsPath: \.lyricsWindow, margin: 20)
        setContent(LyricsWindowView(session: session, store: store, ui: ui, actions: actions, margin: margin))
        apply()
    }

    override func contentSize(_ settings: Settings) -> CGSize { CGSize(width: settings.lyricsWidth, height: settings.lyricsHeight) }

    override func resize(from start: Settings, delta: CGSize) {
        store.settings.lyricsWidth = min(max(start.lyricsWidth + delta.width, Settings.lyricsWidthRange.lowerBound), Settings.lyricsWidthRange.upperBound).rounded()
        store.settings.lyricsHeight = min(max(start.lyricsHeight + delta.height, Settings.lyricsHeightRange.lowerBound), Settings.lyricsHeightRange.upperBound).rounded()
    }

    override func resetLayout(_ settings: inout Settings) {
        settings.lyricsWidth = Settings().lyricsWidth
        settings.lyricsHeight = Settings().lyricsHeight
    }
}
