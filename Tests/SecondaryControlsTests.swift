import XCTest
@testable import Auralis

final class SecondaryControlsTests: XCTestCase {
    // MARK: Layout and editing

    func testNormalizedDropsDuplicatesAndCapsEachSide() {
        let b = SecondaryButtons(left: [.shuffle, .shuffle, .loop], right: [.loop, .favorite, .volume, .link, .shuffle])
        XCTAssertEqual(b.normalized, SecondaryButtons(left: [.shuffle, .loop], right: [.favorite, .volume, .link]))
        let many = SecondaryButtons(left: SecondaryAction.allCases + SecondaryAction.allCases, right: [])
        XCTAssertEqual(many.normalized.left.count, 5)
    }

    func testMovingCrossesTheTransportButtonsAndRespectsLimits() {
        let b = SecondaryButtons(left: [.link, .favorite], right: [.volume])
        XCTAssertEqual(b.moved(.favorite, by: 1), SecondaryButtons(left: [.link], right: [.favorite, .volume]))
        XCTAssertEqual(b.moved(.volume, by: -1), SecondaryButtons(left: [.link, .favorite, .volume], right: []))
        XCTAssertNil(b.moved(.link, by: -1), "already outermost")
        XCTAssertNil(b.moved(.volume, by: 1))
        let full = SecondaryButtons(left: [.shuffle, .loop, .favorite, .volume, .link], right: [])
        XCTAssertNotNil(full.moved(.link, by: 1), "a full side can give one away")
    }

    func testMinimalLayoutGrowsToFitSecondaryButtons() {
        var s = Settings()
        s.miniLayout = .minimal
        s.controlsMode = .always
        let base = MiniPlayerMetrics(s).size.width
        s.secondaryEnabled = true
        s.secondaryButtons = SecondaryButtons(left: [.shuffle], right: [.loop, .favorite])
        let m = MiniPlayerMetrics(s)
        XCTAssertEqual(m.size.width, (base + 3 * m.controls * 0.9).rounded(), accuracy: 1)
    }

    func testRowWidthCountsEverySecondaryButton() {
        let session = MusicSessionManager(providers: [])
        let plain = TransportControls(session: session, size: 20, spacing: 2)
        let full = TransportControls(session: session, size: 20, spacing: 2,
                                     secondary: SecondaryButtons(left: [.shuffle, .volume], right: [.loop]))
        XCTAssertEqual(full.width - plain.width, 3 * (16 + 2), accuracy: 0.001)
    }

    func testAddNeverDuplicates() {
        var b = SecondaryButtons(left: [.shuffle], right: [])
        b.add(.shuffle, left: false)
        b.add(.loop, left: true)
        b.add(.link, left: false)
        XCTAssertEqual(b, SecondaryButtons(left: [.loop, .shuffle], right: [.link]))
        b.remove(.shuffle)
        XCTAssertEqual(b.placed, [.loop, .link])
    }

    func testOffByDefaultAndOldSettingsKeepTheirValues() {
        let old = try! JSONSerialization.data(withJSONObject: ["miniLayout": "spinningCD", "dockWidth": 220])
        let s = Settings.decode(old)
        XCTAssertEqual(s.miniLayout, .spinningCD)
        XCTAssertEqual(s.dockWidth, 220)
        XCTAssertFalse(s.secondaryEnabled)
        XCTAssertTrue(s.secondary(true).isEmpty)
    }

    // MARK: Sources

    func testSpotifyLinksComeOnlyFromRealSpotifyIDs() {
        XCTAssertEqual(ScriptableApp.spotifyLink("spotify:track:4uLU6hMCjMI75M1A2tKUQC")?.absoluteString,
                       "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertEqual(ScriptableApp.spotifyLink("spotify:episode:abc123")?.absoluteString, "https://open.spotify.com/episode/abc123")
        XCTAssertNil(ScriptableApp.spotifyLink("spotify:local:Artist:Album:Song:215"), "local files have no link")
        XCTAssertNil(ScriptableApp.spotifyLink("spotify:ad:000"))
        XCTAssertNil(ScriptableApp.spotifyLink(nil))
        XCTAssertNil(ScriptableApp.appleMusic.link("182CBFF5FABCC5A5"), "Music exposes no store link")
    }

    private func list(_ items: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
        let list = NSAppleEventDescriptor.list()
        for (i, item) in items.enumerated() { list.insert(item, at: i + 1) }
        return list
    }

    private func base(_ id: String) -> [NSAppleEventDescriptor] {
        ["playing", id, "T", "A", "Al"].map { NSAppleEventDescriptor(string: $0) }
            + [NSAppleEventDescriptor(double: 200), NSAppleEventDescriptor(double: 10), NSAppleEventDescriptor(string: "")]
    }

    private func snapshot(_ id: String) -> PlaybackSnapshot {
        PlaybackSnapshot(provider: .spotify, appName: "x", trackID: id, title: "T", artist: "A", album: nil,
                         isPlaying: true, duration: nil, elapsed: nil)
    }

    func testSpotifyStateParsing() {
        var s = snapshot("spotify:track:abc")
        ScriptableAppProvider.readSecondary(list(base("spotify:track:abc") + [NSAppleEventDescriptor(boolean: true),
                                                                               NSAppleEventDescriptor(boolean: false),
                                                                               NSAppleEventDescriptor(int32: 64)]),
                                            app: .spotify, into: &s)
        XCTAssertEqual(s.shuffle, true)
        XCTAssertEqual(s.repeatMode, .off)
        XCTAssertEqual(s.volume, 64)
        XCTAssertNil(s.favorite, "Spotify can't favorite")
        XCTAssertEqual(s.link?.absoluteString, "https://open.spotify.com/track/abc")
        XCTAssertEqual(s.nextRepeatMode, .all)
        XCTAssertFalse(s.supports(.setRepeat(.one)))
        XCTAssertFalse(s.supports(.setFavorite(true)))
    }

    func testMusicStateParsingAndMissingValues() {
        var s = snapshot("182CBFF5FABCC5A5")
        ScriptableAppProvider.readSecondary(list(base("182CBFF5FABCC5A5") + [NSAppleEventDescriptor(boolean: false),
                                                                              NSAppleEventDescriptor(string: "one"),
                                                                              NSAppleEventDescriptor(int32: 100),
                                                                              NSAppleEventDescriptor(boolean: true)]),
                                            app: .appleMusic, into: &s)
        XCTAssertEqual(s.repeatMode, .one)
        XCTAssertEqual(s.nextRepeatMode, .off)
        XCTAssertEqual(s.favorite, true)
        XCTAssertNil(s.link)
        // An app that didn't answer leaves "" in each slot: everything stays unsupported, nothing reads as 0 or off.
        var missing = snapshot("x")
        ScriptableAppProvider.readSecondary(list(base("x") + Array(repeating: NSAppleEventDescriptor(string: ""), count: 4)),
                                            app: .appleMusic, into: &missing)
        XCTAssertNil(missing.shuffle)
        XCTAssertNil(missing.repeatMode)
        XCTAssertNil(missing.volume)
        XCTAssertNil(missing.favorite)
        for action in SecondaryAction.allCases { XCTAssertFalse(action.isSupported(missing)) }
    }

    func testBrowserSessionsSupportNoSecondaryActions() {
        let s = SystemNowPlayingProvider.snapshot(from: ["title": "Video", "bundle": "com.google.Chrome", "playing": true])!
        for action in SecondaryAction.allCases { XCTAssertFalse(action.isSupported(s), "\(action)") }
    }

    func testSessionOnlyRoutesSupportedCommands() {
        let provider = RecordingProvider()
        let session = MusicSessionManager(providers: [provider])
        var snap = PlaybackSnapshot(provider: .spotify, appName: "Spotify", title: "T", artist: "A", album: nil,
                                    isPlaying: true, duration: nil, elapsed: nil)
        snap.shuffle = false
        snap.repeatMode = .off
        snap.repeatModes = [.off, .all]
        provider.onUpdate?(snap)
        session.send(.setShuffle(true))
        session.send(.setRepeat(.one))
        session.send(.setFavorite(true))
        session.send(.setVolume(50))
        XCTAssertEqual(provider.sent, [.setShuffle(true)])
    }
}

private final class RecordingProvider: MusicProvider {
    let kind = ProviderKind.spotify
    var onUpdate: ((PlaybackSnapshot?) -> Void)?
    var onStatus: ((ProviderStatus) -> Void)?
    var sent: [SecondaryCommand] = []
    func start() {}
    func stop() {}
    func refresh() {}
    func send(_ command: PlaybackCommand) {}
    func send(_ command: SecondaryCommand) { sent.append(command) }
}
