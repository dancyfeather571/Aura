import AppKit
import SwiftUI
import XCTest
@testable import Auralis

private final class StandInMusic: MusicProvider {
    let kind = ProviderKind.appleMusic
    var onUpdate: ((PlaybackSnapshot?) -> Void)?
    var onStatus: ((ProviderStatus) -> Void)?
    func start() {}
    func stop() {}
    func refresh() {}
    func send(_ command: PlaybackCommand) {}
}

final class FullscreenTests: XCTestCase {
    // MARK: Settings

    func testSavedSettingsFromBeforeFullscreenLayoutsOpenAsClassic() throws {
        // A Unified Player configured before layouts existed keeps everything it had.
        let old: [String: Any] = ["unified": ["layout": "stacked", "artworkSize": 0.6, "lyricsWidth": 0.4, "background": "dark"]]
        let s = Settings.decode(try JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(s.unified.mode, .classic)
        XCTAssertEqual(s.unified.artworkShape, .automatic)
        XCTAssertEqual(s.unified.layout, .stacked)
        XCTAssertEqual(s.unified.artworkSize, 0.6)
        XCTAssertEqual(s.unified.background, .dark)
        XCTAssertFalse(s.motionArtworkWanted, "Automatic needs no animated-cover lookup of its own")
    }

    func testLayoutAndItsOptionsSurviveARelaunch() {
        let defaults = UserDefaults(suiteName: "FullscreenTests-\(UUID())")!
        let store = SettingsStore(defaults: defaults, key: "settings")
        store.settings.unified.mode = .type
        store.settings.unified.typeAlignment = .center
        store.settings.unified.typeSize = 1.3
        store.settings.unified.artworkShape = .portrait
        let u = SettingsStore(defaults: defaults, key: "settings").settings.unified
        XCTAssertEqual(u.mode, .type)
        XCTAssertEqual(u.typeAlignment, .center)
        XCTAssertEqual(u.typeSize, 1.3)
        XCTAssertEqual(u.artworkShape, .portrait)
        XCTAssertTrue(SettingsStore(defaults: defaults, key: "settings").settings.motionArtworkWanted,
                      "Prefer portrait looks the portrait cover up even with animation off")
    }

    // MARK: Artwork shape

    func testPortraitOnlyWhereThereIsRoomAndWhereAskedNeverStretched() {
        // Automatic is Classic's own rule: portrait only while its animated cover plays.
        XCTAssertTrue(FullscreenCover.wantsPortrait(.automatic, room: true, animated: true))
        XCTAssertFalse(FullscreenCover.wantsPortrait(.automatic, room: true, animated: false))
        XCTAssertTrue(FullscreenCover.wantsPortrait(.portrait, room: true, animated: false), "independent of the animation switch")
        XCTAssertFalse(FullscreenCover.wantsPortrait(.square, room: true, animated: true))
        XCTAssertFalse(FullscreenCover.wantsPortrait(.portrait, room: false, animated: true))
    }

    // MARK: Sizing

    func testTheArtworkLayoutKeepsTheCoverAboveTheControlsAndOnScreen() {
        var u = UnifiedPlayerSettings()
        let screen = CGSize(width: 1512, height: 982)
        let room = screen.height - FullscreenStage<EmptyView>.controlsHeight
        for share in stride(from: UnifiedPlayerSettings.coverSizeRange.lowerBound, through: UnifiedPlayerSettings.coverSizeRange.upperBound, by: 0.1) {
            for caption in [false, true] {
                u.coverSize = share
                u.coverCaption = caption
                let side = ArtworkFullscreen.coverSide(u, size: screen, titleSize: 30)
                XCTAssertLessThanOrEqual(side + (caption ? 30 * 3.1 : 0), room, "share \(share) caption \(caption)")
            }
        }
        u.coverSize = 0.5
        u.coverCaption = false
        let half = ArtworkFullscreen.coverSide(u, size: screen, titleSize: 30)
        u.coverSize = 0.4
        XCTAssertLessThan(ArtworkFullscreen.coverSide(u, size: screen, titleSize: 30), half, "the size setting scales it")
        XCTAssertLessThanOrEqual(ArtworkFullscreen.coverSide(u, size: CGSize(width: 500, height: 1400), titleSize: 30), 500 - 30 * 2, "narrow screens")
    }

    func testTypeSizeScalesTheTitleWithinItsRange() {
        var u = UnifiedPlayerSettings()
        let screen = CGSize(width: 1440, height: 900)
        let normal = TypeFullscreen.titleSize(u, size: screen)
        u.typeSize = 1.5
        XCTAssertEqual(TypeFullscreen.titleSize(u, size: screen), (normal * 1.5).rounded(), accuracy: 1.5)
        u.typeSize = 9 // Out of range: clamped.
        XCTAssertEqual(TypeFullscreen.titleSize(u, size: screen), TypeFullscreen.titleSize({ var v = u; v.typeSize = 1.6; return v }(), size: screen))
    }

    // MARK: Colors

    func testThePaletteIsTheArtworksOwnColorsMostPlentifulFirst() {
        // Three quarters red, one quarter blue.
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { _ in
            NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 64, height: 64).fill()
            NSColor(srgbRed: 0.1, green: 0.2, blue: 0.9, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 32, height: 32).fill()
            return true
        }
        let colors = ArtworkPalette.colors(of: image, key: "test-red-blue-\(UUID())", count: 4)
        XCTAssertEqual(colors.count, 4, "too few hues: shades of the first fill the rest")
        XCTAssertGreaterThan(colors[0].redComponent, 0.7, "red first: it covers more")
        XCTAssertGreaterThan(colors[1].blueComponent, 0.7)
        XCTAssertTrue(ArtworkPalette.colors(of: NSImage(), key: "test-empty-\(UUID())").isEmpty)
    }

    @MainActor
    func testTheColorFieldDriftsOnlyWhenAllowedAndPausesWhenHidden() async throws {
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 400, height: 260), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = ColorFieldView(frame: NSRect(x: 0, y: 0, width: 400, height: 260))
        window.contentView = field
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        field.update(colors: [.red, .blue, .green], moving: true)
        field.layoutSubtreeIfNeeded()
        /// macOS reports a window's visibility asynchronously; wait for the state rather than a fixed time.
        func becomes(_ moving: Bool) async -> Bool {
            for _ in 0..<60 where field.isMoving != moving { try? await Task.sleep(for: .milliseconds(50)) }
            return field.isMoving == moving
        }
        let started = await becomes(true)
        XCTAssertTrue(started)
        window.orderOut(nil)
        let paused = await becomes(false)
        XCTAssertTrue(paused, "hidden: paused, nothing composited")
        window.orderFrontRegardless()
        let resumed = await becomes(true)
        XCTAssertTrue(resumed, "shown again: moving again")
        field.update(colors: [.red, .blue, .green], moving: false)
        XCTAssertFalse(field.isMoving, "Reduce Motion: still")
    }

    // MARK: End to end

    @MainActor
    func testSwitchingLayoutsAndSongsWhilePlaying() async throws {
        let cover = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
        _ = ArtworkManager.shared.insert(NSBitmapImageRep(data: cover.tiffRepresentation!)!.representation(using: .png, properties: [:])!, key: "fullscreen-tests-cover")
        let suite = "FullscreenTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, key: "settings")
        let music = StandInMusic()
        let session = MusicSessionManager(providers: [music])
        func play(_ id: String, _ title: String) {
            music.onUpdate?(PlaybackSnapshot(provider: .appleMusic, appName: "Music", trackID: id, title: title, artist: "Artist", album: "Album",
                                             artworkKey: "fullscreen-tests-cover", isPlaying: true, duration: 200, elapsed: 30))
        }
        play("a", "First Song")
        session.lyrics.state = .synced([LyricLine(time: 0, text: "Sung right now"), LyricLine(time: 100, text: "Later")], source: "Test")
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1000, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: UnifiedPlayerView(session: session, store: store, exit: {}))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func fields(_ view: NSView) -> [ColorFieldView] { ((view as? ColorFieldView).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        func settle() async throws { try await Task.sleep(for: .milliseconds(700)) }

        for mode in FullscreenMode.allCases {
            store.settings.unified.mode = mode
            try await settle()
            XCTAssertEqual(fields(host).isEmpty, mode != .colors, "\(mode): only Colors draws the color field")
            XCTAssertEqual(store.settings.unified.mode, mode)
        }
        // A song change, and the lyric moving on, while the layout shows: what it draws follows both.
        func drawn() throws -> Data {
            let renderer = ImageRenderer(content: TypeFullscreen(session: session, store: store, size: CGSize(width: 800, height: 500), preview: true)
                .frame(width: 800, height: 500).background(Color.black).environment(\.colorScheme, .dark))
            return try XCTUnwrap(renderer.cgImage.map { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) } ?? nil)
        }
        store.settings.unified.mode = .type
        try await settle()
        let first = try drawn()
        play("b", "Second Song")
        try await settle()
        let second = try drawn()
        XCTAssertNotEqual(first, second, "the new song's title replaces the old one")
        music.onUpdate?(PlaybackSnapshot(provider: .appleMusic, appName: "Music", trackID: "b", title: "Second Song", artist: "Artist", album: "Album",
                                         artworkKey: "fullscreen-tests-cover", isPlaying: true, duration: 200, elapsed: 120))
        try await settle()
        XCTAssertNotEqual(try drawn(), second, "the next lyric line once playback reaches it")
    }

    // MARK: Lyrics in every layout

    @MainActor
    func testEveryLayoutShowsTheSharedLyricEngineOnItsOwnSwitch() async throws {
        let suite = "FullscreenTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, key: "settings")
        let music = StandInMusic()
        let session = MusicSessionManager(providers: [music])
        music.onUpdate?(PlaybackSnapshot(provider: .appleMusic, appName: "Music", trackID: "a", title: "Song", artist: "Artist", album: "Album",
                                         isPlaying: true, duration: 200, elapsed: 30))
        session.lyrics.state = .synced([LyricLine(time: 0, text: "Sung right now"), LyricLine(time: 100, text: "Later")], source: "Test")
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1000, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: UnifiedPlayerView(session: session, store: store, exit: {}))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func stacks(_ view: NSView) -> [LyricStackView] { ((view as? LyricStackView).map { [$0] } ?? []) + view.subviews.flatMap(stacks) }
        let switches: [(FullscreenMode, WritableKeyPath<UnifiedPlayerSettings, Bool>)] =
            [(.classic, \.classicShowLyrics), (.artwork, \.coverShowLyrics), (.colors, \.colorsShowLyrics), (.type, \.typeShowLyrics)]
        for (mode, path) in switches {
            store.settings.unified.mode = mode
            for on in [true, false] {
                store.settings.unified[keyPath: path] = on
                try await Task.sleep(for: .milliseconds(500))
                XCTAssertEqual(stacks(host).count, on ? 1 : 0, "\(mode) lyrics \(on ? "on" : "off")")
                if on, let stack = stacks(host).first {
                    XCTAssertEqual(stack.content.lines.map(\.text), ["Sung right now", "Later"], "\(mode): the session's lyrics, through the shared stack")
                }
            }
        }
    }

    @MainActor
    func testGlowAndSwellHaveRoomBeyondTheLyricsFrameWhileTheTextWrapsInside() async throws {
        var look = LyricLook(Settings(), artwork: nil, reduceMotion: false)
        look.size = 40
        look.sustain = true
        look.swell = 0.6
        look.reactive = nil
        let bleed = LyricStack.bleed(look)
        XCTAssertGreaterThanOrEqual(bleed, look.size * 0.32 * 2, "past the glow's blur")
        XCTAssertGreaterThan(bleed, LyricStack.bleed({ var l = look; l.swell = 0.08; return l }()), "more swell, more room")
        let playback = PlaybackSnapshot(provider: .demo, appName: "Demo", title: "T", artist: nil, album: nil, isPlaying: false, duration: 100, elapsed: 1)
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: LyricStack(lines: [LyricLine(time: 0, text: "A line")], current: 0, playback: playback, look: look)
            .frame(width: 400, height: 300).frame(width: 600, height: 400))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        func stacks(_ view: NSView) -> [LyricStackView] { ((view as? LyricStackView).map { [$0] } ?? []) + view.subviews.flatMap(stacks) }
        let stack = try XCTUnwrap(stacks(host).first)
        XCTAssertEqual(stack.frame.width, 400 + bleed * 2, accuracy: 1, "drawn wider than its slot by the bleed on each side")
        XCTAssertEqual(stack.content.inset, 16 + bleed, "so the text still wraps within the slot")
    }

    // MARK: Chrome

    /// Fullscreen times read beside large type instead of staying at the widgets' 10 points.
    func testTimeLabelsScaleWithTheTitleWithinReadableBounds() {
        XCTAssertEqual(ProgressBar.timeSize(title: 18), 11, "never below 11 fullscreen")
        XCTAssertEqual(ProgressBar.timeSize(title: 34), 15)
        XCTAssertEqual(ProgressBar.timeSize(title: 60), 16, "never shouting")
        XCTAssertEqual(ProgressBar(snapshot: PlaybackSnapshot(provider: .demo, appName: "Demo", title: "A", artist: nil, album: nil,
                                                              isPlaying: true, duration: 100, elapsed: 1), accent: .white).timeSize,
                       10, "widgets keep their size")
    }

    func testChromeIsAwakeOutsideUnifiedPlayer() {
        XCTAssertTrue(EnvironmentValues().fullscreenAwake, "a stage shown anywhere else keeps its controls")
    }
}
