import AppKit
import Observation
import SwiftUI

// MARK: - Model

struct LyricLine: Equatable {
    var time: TimeInterval
    var text: String

    /// Lines switch slightly early so they read in time with the voice.
    static let lead: TimeInterval = 0.15

    /// When each upcoming line starts, as dates: views update exactly then instead of polling.
    static func schedule(_ lines: [LyricLine], snapshot: PlaybackSnapshot, now: Date) -> [Date] {
        guard snapshot.isPlaying, let position = snapshot.position(at: now) else { return [now] }
        return [now] + lines.compactMap { line in
            let wait = line.time - lead - position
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
}

/// The current song's lyrics, owned by the session so every surface can read them.
@Observable
final class LyricsModel {
    var state = LyricsState.off
}

// MARK: - LRC

/// Timed lyrics: `[mm:ss.xx]line`, several stamps per line allowed, `[offset:±ms]`, other tags ignored.
/// Enhanced LRC word stamps (`<mm:ss.xx>`) are removed.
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
            let words = rest.replacingOccurrences(of: "<[0-9:.]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            lines += times.map { LyricLine(time: $0, text: words) }
        }
        // A positive offset shows lines earlier.
        return lines.map { LyricLine(time: max(0, $0.time - offset), text: $0.text) }.sorted { $0.time < $1.time }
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
            if let album = snapshot.album, let duration = snapshot.duration,
               let record: Record = try await fetch("get", ["track_name": title, "artist_name": artist, "album_name": album,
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
final class LyricsService {
    private let store: SettingsStore
    private let session: MusicSessionManager
    private var key: String?
    private var task: Task<Void, Never>?
    private var cache: [String: LyricsState] = [:]

    init(store: SettingsStore, session: MusicSessionManager) {
        self.store = store
        self.session = session
        store.observe { [weak self] old, new in
            guard let self, old.lyricsWanted != new.lyricsWanted || old.lyricsOnline != new.lyricsOnline else { return }
            if old.lyricsOnline != new.lyricsOnline { self.cache.removeAll() }
            self.key = nil
            self.refresh()
        }
        trackSession()
        refresh()
    }

    /// Same song across a source switch or metadata refresh: same key, no new lookup.
    static func key(_ snapshot: PlaybackSnapshot) -> String {
        [snapshot.title, snapshot.artist].map { ($0 ?? "").lowercased().filter { $0.isLetter || $0.isNumber } }.joined(separator: "|")
    }

    private func trackSession() {
        withObservationTracking {
            _ = session.current?.title
            _ = session.current?.artist
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.refresh(); self?.trackSession() }
        }
    }

    private func refresh() {
        let model = session.lyrics
        guard store.settings.lyricsWanted else {
            task?.cancel()
            key = nil
            model.state = .off
            return
        }
        guard let snapshot = session.current, snapshot.title != nil else {
            task?.cancel()
            key = nil
            model.state = .unavailable("Nothing is playing.")
            return
        }
        let key = Self.key(snapshot)
        guard key != self.key else { return }
        self.key = key
        task?.cancel()
        if let cached = cache[key] { model.state = cached; return }
        model.state = .loading
        let online = store.settings.lyricsOnline
        let music = session.provider(.appleMusic) as? ScriptableAppProvider
        task = Task { @MainActor [weak self] in
            let state = await Self.lookup(snapshot, music: music, online: online)
            guard let self, !Task.isCancelled, self.key == key else { return }
            if case .failed = state {} else {
                if self.cache.count > 100 { self.cache.removeAll() }
                self.cache[key] = state
            }
            self.session.lyrics.state = state
        }
    }

    @MainActor
    static func lookup(_ snapshot: PlaybackSnapshot, music: ScriptableAppProvider?, online: Bool) async -> LyricsState {
        if snapshot.provider == .demo { return .synced(DemoLyrics.lines(for: snapshot), source: "Demo") }
        let fromMusic = snapshot.appBundleID == ScriptableApp.appleMusic.bundleID
        if fromMusic, let music, let title = snapshot.title {
            let (embedded, path) = await music.localLyrics(title: title)
            if let path {
                let lrc = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("lrc")
                if let text = try? String(contentsOf: lrc, encoding: .utf8), case let lines = LRC.parse(text), lines.count >= 2 {
                    return .synced(lines, source: "Local .lrc file")
                }
            }
            if let embedded {
                let lines = LRC.parse(embedded)
                return lines.count >= 2 ? .synced(lines, source: "Embedded in Music") : .plain(embedded, source: "Embedded in Music")
            }
        }
        if online { return await LRCLIB.lookup(snapshot) }
        switch fromMusic {
        case true:
            return .unavailable("Music only shares lyrics saved with your own files, and this song has none. Turn on online lookup (LRCLIB) in Settings › Lyrics & Notifications.")
        case false:
            return .unavailable("\(snapshot.appName) doesn't share lyrics with other apps. Turn on online lookup (LRCLIB) in Settings › Lyrics & Notifications.")
        }
    }
}

/// Generated timed lines for demo mode, so the synced view can be tried with nothing playing.
enum DemoLyrics {
    static func lines(for snapshot: PlaybackSnapshot) -> [LyricLine] {
        let words = ["Demo lyrics for “\(snapshot.title ?? "Demo")”", "Every line here is generated", "So the timing can be tested",
                     "Without a real song playing", "", "Lines light up as they're sung", "And scroll to stay in view",
                     "Pause, and they wait for you", "Skip, and they start again"]
        return (0..<25).map { LyricLine(time: Double($0) * 8, text: words[$0 % words.count]) }
    }
}

// MARK: - Views

/// The line being sung right now, for the Mini Player and the notch. Only with timed lyrics.
struct CurrentLyricLine: View {
    let session: MusicSessionManager
    let font: Font

    var body: some View {
        if case .synced(let lines, _) = session.lyrics.state, let current = session.current {
            TimelineView(.explicit(LyricLine.schedule(lines, snapshot: current, now: Date()))) { context in
                let i = LyricLine.index(in: lines, snapshot: current, at: context.date)
                LineText(text: i.map { lines[$0].text } ?? "", font: font)
            }
        }
    }

    /// Re-renders only when the line changes, not on every tick.
    private struct LineText: View, Equatable {
        let text: String
        let font: Font
        static func == (a: Self, b: Self) -> Bool { a.text == b.text }

        var body: some View {
            Text(text.isEmpty ? "♪" : text).font(font).lineLimit(1)
                .id(text)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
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
                Text("Lyrics: \(source)").font(.caption2).foregroundStyle(.tertiary)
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

private struct LyricsBody: View {
    let session: MusicSessionManager
    let settings: Settings

    var body: some View {
        let type = Typography(settings, side: 0)
        switch session.lyrics.state {
        case .synced(let lines, _):
            if let current = session.current {
                TimelineView(.explicit(LyricLine.schedule(lines, snapshot: current, now: Date()))) { context in
                    SyncedLines(lines: lines, current: LyricLine.index(in: lines, snapshot: current, at: context.date),
                                size: settings.lyricsFontSize, design: type.design, animation: settings.animation(0.4))
                        .equatable()
                }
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

/// The timed lines, scrolled so the current one stays centered. Equatable so a tick that doesn't change the line
/// doesn't re-render the list.
private struct SyncedLines: View, Equatable {
    let lines: [LyricLine]
    let current: Int?
    let size: CGFloat
    let design: Font.Design
    let animation: Animation

    static func == (a: Self, b: Self) -> Bool { a.current == b.current && a.lines == b.lines && a.size == b.size && a.design == b.design }

    var body: some View {
        GeometryReader { proxy in
            ScrollViewReader { scroller in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: size * 0.6) {
                        ForEach(lines.indices, id: \.self) { i in
                            Text(lines[i].text.isEmpty ? "♪" : lines[i].text)
                                // One weight for every line: changing it would re-lay out the text on each line change.
                                .font(.system(size: size, weight: .bold, design: design))
                                .opacity(i == current ? 1 : 0.38)
                                .scaleEffect(i == current ? 1.03 : 1, anchor: .leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(i)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, proxy.size.height / 2)
                }
                // Lines fade out at the edges instead of being cut off.
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                             .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .onChange(of: current) { _, line in withAnimation(animation) { scroller.scrollTo(line ?? 0, anchor: .center) } }
                .onAppear { scroller.scrollTo(current ?? 0, anchor: .center) }
            }
        }
        .animation(animation, value: current)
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
