import AppKit
import Observation

protocol MusicProvider: AnyObject {
    var kind: ProviderKind { get }
    /// Called on the main thread. `nil` means the provider has no session right now.
    var onUpdate: ((PlaybackSnapshot?) -> Void)? { get set }
    var onStatus: ((ProviderStatus) -> Void)? { get set }
    func start()
    func stop()
    func refresh()
    func send(_ command: PlaybackCommand)
    func send(_ command: SecondaryCommand)
}

extension MusicProvider {
    /// Sources without secondary controls (browsers and other system Now Playing apps).
    func send(_ command: SecondaryCommand) {}
}

/// Owns the providers, picks the session to display, and routes transport commands to it.
@Observable
final class MusicSessionManager {
    private(set) var current: PlaybackSnapshot?
    private(set) var artwork: NSImage?
    private(set) var artworkColor: NSColor?
    private(set) var statuses: [ProviderKind: ProviderStatus] = [:]
    private(set) var snapshots: [ProviderKind: PlaybackSnapshot] = [:]
    /// The current song's lyrics, filled in by `LyricsService` while a surface shows them.
    let lyrics = LyricsModel()
    /// The current Apple Music album's animated cover, filled in by `MotionArtworkService` while a surface uses it.
    let motion = MotionArtworkModel()

    /// `nil` = automatic selection.
    var manualSource: ProviderKind? { didSet { reselect() } }
    var demoMode = false {
        didSet {
            guard demoMode != oldValue, let demo = providers[.demo] else { return }
            demoMode ? demo.start() : demo.stop()
        }
    }

    @ObservationIgnored private var providers: [ProviderKind: MusicProvider] = [:]
    @ObservationIgnored private var timer: Timer?
    /// Fallback refresh interval; providers are primarily event-driven.
    @ObservationIgnored let refreshInterval: TimeInterval = 10

    init(providers: [MusicProvider]) {
        for provider in providers {
            let kind = provider.kind
            self.providers[kind] = provider
            provider.onUpdate = { [weak self] snapshot in
                guard let self else { return }
                if let old = self.snapshots[kind], let new = snapshot, old.trackID == new.trackID, old.isPlaying, new.isPlaying,
                   let expected = old.position(at: new.elapsedAt), let reported = new.elapsed {
                    LyricTimingDiagnostics.shared.position(error: reported - expected, source: kind)
                }
                self.snapshots[kind] = snapshot
                if kind == .system, let snapshot { self.checkDedicatedSession(against: snapshot) }
                self.reselect()
            }
            provider.onStatus = { [weak self] status in self?.statuses[kind] = status }
        }
    }

    convenience init() {
        self.init(providers: [ScriptableAppProvider(.spotify), ScriptableAppProvider(.appleMusic), SystemNowPlayingProvider(), DemoProvider()])
    }

    func start(enableSystemProvider: Bool = true) {
        for (kind, provider) in providers where kind != .demo && (kind != .system || enableSystemProvider) {
            provider.start()
        }
        if demoMode { providers[.demo]?.start() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            self?.refreshAll()
        }
        timer?.tolerance = 2
    }

    func setSystemProviderEnabled(_ enabled: Bool) {
        guard let system = providers[.system] else { return }
        if enabled { system.start() } else { system.stop(); snapshots[.system] = nil; reselect() }
    }

    func stop() {
        timer?.invalidate()
        providers.values.forEach { $0.stop() }
    }

    func provider(_ kind: ProviderKind) -> MusicProvider? { providers[kind] }

    func refreshAll() {
        (providers[.system] as? SystemNowPlayingProvider)?.restartIfFailed()
        providers.values.forEach { $0.refresh() }
        reselect() // Also expires stale sessions.
    }

    func send(_ command: PlaybackCommand) {
        guard let current, current.commands.contains(command) else { return }
        providers[current.provider]?.send(command)
    }

    func send(_ command: SecondaryCommand) {
        guard let current, current.supports(command) else { return }
        providers[current.provider]?.send(command)
    }

    var currentPosition: TimeInterval? { current?.position() }

    /// Re-reads the current Music or Spotify session now, e.g. so timed lyrics catch a seek.
    func refreshCurrent() {
        guard let current, current.provider != .demo else { return }
        providers[current.provider]?.refresh()
    }

    /// Music and Spotify announce track changes and pauses but not seeks; the system Now Playing session for the same
    /// app does, at once. When it disagrees with what that app's own session last said, ask the app again.
    private func checkDedicatedSession(against system: PlaybackSnapshot) {
        guard let bundle = system.appBundleID, let elapsed = system.elapsed,
              let dedicated = snapshots.values.first(where: { $0.provider != .system && $0.provider != .demo && $0.appBundleID == bundle }),
              dedicated.title == system.title, let expected = dedicated.position(at: system.elapsedAt) else { return }
        if dedicated.isPlaying != system.isPlaying || abs(expected - elapsed) > 0.5 { providers[dedicated.provider]?.refresh() }
    }

    private func reselect() {
        var selected = SourceSelection.select(Array(snapshots.values), current: current?.provider, manual: manualSource)
        // Music via AppleScript has no artwork for some streamed tracks; borrow it from the identical system session.
        if var snapshot = selected, snapshot.artworkKey == nil, let system = snapshots[.system],
           system.appBundleID == snapshot.appBundleID, system.title == snapshot.title {
            snapshot.artworkKey = system.artworkKey
            selected = snapshot
        }
        guard selected != current else { return }
        let artworkChanged = selected?.artworkKey != current?.artworkKey || selected?.trackID != current?.trackID
        current = selected
        if artworkChanged { loadArtwork() }
    }

    private func loadArtwork() {
        guard let snapshot = current, let key = snapshot.artworkKey else {
            artwork = nil
            artworkColor = nil
            return
        }
        if let image = ArtworkManager.shared.cachedImage(key: key) {
            setArtwork(image, key: key)
            return
        }
        artwork = nil // Never keep the previous track's cover while the new one loads.
        artworkColor = nil
        ArtworkManager.shared.image(for: snapshot) { [weak self] image in
            guard let self, self.current?.artworkKey == key, let image else { return }
            self.setArtwork(image, key: key)
        }
    }

    private func setArtwork(_ image: NSImage, key: String) {
        artwork = image
        artworkColor = ArtworkManager.shared.averageColor(of: image, key: key)
    }
}

/// Explicit demo session for testing the UI with nothing playing. Only active when demo mode is on.
final class DemoProvider: MusicProvider {
    let kind = ProviderKind.demo
    var onUpdate: ((PlaybackSnapshot?) -> Void)?
    var onStatus: ((ProviderStatus) -> Void)?

    private let tracks: [(title: String, artist: String, album: String, colors: [NSColor])] = [
        // Long on purpose: shows truncation and scrolling text.
        ("Midnight Signal (Extended Night Drive Version) – Live at the Glass Pavilion", "Auralis Demo Ensemble, The Night Owls & Friends",
         "Demo Mode", [.systemIndigo, .systemPink]),
        ("Glass Horizon", "Auralis Demo", "Demo Mode", [.systemTeal, .systemBlue]),
        ("Amber Static", "Auralis Demo", "Demo Mode", [.systemOrange, .systemRed]),
    ]
    private var index = 0
    private var playing = true
    private var active = false
    private var elapsed: TimeInterval = 0
    private var elapsedAt = Date()
    private var shuffle = false
    private var repeatMode = RepeatMode.off
    private var favorites: Set<Int> = []
    private var volume = 70

    func start() {
        active = true
        onStatus?(ProviderStatus(state: .running, detail: "Demo mode is on. Metadata and artwork are generated.", lastUpdate: Date()))
        publish()
    }

    func stop() {
        active = false
        onStatus?(ProviderStatus(state: .inactive, detail: "Demo mode is off.", lastUpdate: nil))
        onUpdate?(nil)
    }

    func refresh() { if active { publish() } }

    func send(_ command: PlaybackCommand) {
        guard active else { return }
        if playing { elapsed += Date().timeIntervalSince(elapsedAt) }
        elapsedAt = Date()
        switch command {
        case .togglePlayPause: playing.toggle()
        case .play: playing = true
        case .pause: playing = false
        case .next: index = (index + 1) % tracks.count; elapsed = 0
        case .previous: index = (index + tracks.count - 1) % tracks.count; elapsed = 0
        }
        publish()
    }

    func send(_ command: SecondaryCommand) {
        guard active else { return }
        switch command {
        case .setShuffle(let on): shuffle = on
        case .setRepeat(let mode): repeatMode = mode
        case .setFavorite(let on): if on { favorites.insert(index) } else { favorites.remove(index) }
        case .setVolume(let value): volume = min(100, max(0, value))
        }
        publish()
    }

    private func publish() {
        let track = tracks[index]
        let key = "demo-\(index)"
        if ArtworkManager.shared.cachedImage(key: key) == nil, let data = Self.artwork(colors: track.colors) {
            ArtworkManager.shared.insert(data, key: key)
        }
        if playing { elapsed += Date().timeIntervalSince(elapsedAt) }
        elapsedAt = Date()
        elapsed = elapsed.truncatingRemainder(dividingBy: 200)
        var snapshot = PlaybackSnapshot(provider: .demo, appName: "Demo", trackID: key, title: track.title, artist: track.artist,
                                        album: track.album, artworkKey: key, isPlaying: playing, duration: 200, elapsed: elapsed,
                                        elapsedAt: elapsedAt)
        // Generated tracks have no real link, so Link stays unavailable here too.
        snapshot.shuffle = shuffle
        snapshot.repeatMode = repeatMode
        snapshot.repeatModes = RepeatMode.allCases
        snapshot.favorite = favorites.contains(index)
        snapshot.volume = volume
        onUpdate?(snapshot)
    }

    private static func artwork(colors: [NSColor]) -> Data? {
        let size = 600
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let rect = NSRect(x: 0, y: 0, width: size, height: size)
        NSGradient(colors: colors)?.draw(in: rect, angle: -45)
        let config = NSImage.SymbolConfiguration(pointSize: 180, weight: .light)
        if let note = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let tinted = NSImage(size: note.size, flipped: false) { r in
                note.draw(in: r)
                NSColor.white.withAlphaComponent(0.85).set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: (CGFloat(size) - note.size.width) / 2, y: (CGFloat(size) - note.size.height) / 2,
                                   width: note.size.width, height: note.size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
