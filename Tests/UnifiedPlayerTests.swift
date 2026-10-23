import AppKit
import XCTest
@testable import Auralis

final class UnifiedPlayerTests: XCTestCase {
    func testLayoutAdaptsToTheScreen() {
        let u = UnifiedPlayerSettings()
        let wide = UnifiedMetrics(u, lyricsFontSize: 17, size: CGSize(width: 1512, height: 982))
        XCTAssertEqual(wide.arrangement, .sideBySide)
        XCTAssertEqual(wide.lyricsWidth + wide.artwork + wide.pad * 3, 1512, accuracy: 200)
        XCTAssertLessThanOrEqual(wide.artwork, 982 - wide.pad * 2 - 220, "room under the artwork for title and controls")
        XCTAssertGreaterThan(wide.fontSize, 17, "larger text than the Lyrics Window")
        let portrait = UnifiedMetrics(u, lyricsFontSize: 17, size: CGSize(width: 1080, height: 1920))
        XCTAssertEqual(portrait.arrangement, .stacked)
        XCTAssertLessThanOrEqual(portrait.artwork, 1920 * 0.28)
        let small = UnifiedMetrics(u, lyricsFontSize: 17, size: CGSize(width: 700, height: 500))
        XCTAssertEqual(small.arrangement, .stacked, "too small for two columns")
        var lyrics = u
        lyrics.layout = .lyricsOnly
        XCTAssertEqual(UnifiedMetrics(lyrics, lyricsFontSize: 17, size: CGSize(width: 1512, height: 982)).artwork, 72)
        var forced = u
        forced.layout = .sideBySide
        forced.artworkSize = 5 // Out of range from a hand-edited save: clamped.
        let m = UnifiedMetrics(forced, lyricsFontSize: 17, size: CGSize(width: 900, height: 900))
        XCTAssertEqual(m.arrangement, .sideBySide)
        XCTAssertGreaterThanOrEqual(m.artwork, 0)
        XCTAssertLessThanOrEqual(m.artwork, 900)
    }

    func testSettingsPersistAndOlderSavesGetDefaults() {
        let old = Settings.decode(try! JSONSerialization.data(withJSONObject: ["edgeLyrics": ["width": 400]]))
        XCTAssertEqual(old.unified, UnifiedPlayerSettings())
        XCTAssertTrue(old.edgeLyrics.resizable)
        var s = Settings()
        s.unified = UnifiedPlayerSettings(layout: .stacked, artworkSize: 0.4, lyricsWidth: 0.6, background: .dark)
        s.edgeLyrics.resizable = false
        let back = Settings.decode(try! JSONEncoder().encode(s))
        XCTAssertEqual(back.unified, s.unified)
        XCTAssertFalse(back.edgeLyrics.resizable)
    }

    /// Opening hands the other windows to `onPresent`; closing gives them back exactly once, and opening twice
    /// makes no second window.
    func testOpenAndCloseStandWindowsDownAndBackOnce() {
        let store = SettingsStore(defaults: UserDefaults(suiteName: "UnifiedPlayerTests.\(UUID())")!)
        let lyrics = LyricsWidgetController(store: store, session: MusicSessionManager(providers: []))
        store.settings.lyricsWindow.enabled = true
        let before = store.settings
        let frame = lyrics.panel.frame
        let player = UnifiedPlayerController(store: store, session: MusicSessionManager(providers: []))
        var events: [Bool] = []
        player.onPresent = { events.append($0); lyrics.suspended = $0 }
        player.open(on: NSScreen.screens.first)
        player.open(on: NSScreen.screens.first)
        XCTAssertEqual(NSApp.windows.filter { $0.title == "Unified Player" }.count, 1, "one window, however often it's opened")
        XCTAssertFalse(lyrics.panel.isVisible)
        // Wait out the fullscreen transition (or its refusal in a headless test run), then leave.
        RunLoop.main.run(until: Date() + 2)
        player.close()
        RunLoop.main.run(until: Date() + 2)
        if player.isOpen { player.close(); RunLoop.main.run(until: Date() + 2) }
        XCTAssertFalse(player.isOpen)
        XCTAssertEqual(events, [true, false])
        XCTAssertTrue(lyrics.panel.isVisible, "the Lyrics Window is back")
        XCTAssertEqual(lyrics.panel.frame, frame, "where it was")
        XCTAssertEqual(store.settings, before, "and no settings changed")
    }
}
