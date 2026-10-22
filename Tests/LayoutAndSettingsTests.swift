import XCTest
@testable import Auralis

final class LayoutTests: XCTestCase {
    // Mirrors the real setup: built-in display plus an external one to the right, offset downward.
    let main = ScreenGeometry(id: 1, frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
                              visibleFrame: CGRect(x: 0, y: 76, width: 1470, height: 847))
    let external = ScreenGeometry(id: 3, frame: CGRect(x: 1470, y: -64, width: 1920, height: 1080),
                                  visibleFrame: CGRect(x: 1470, y: -64, width: 1920, height: 1080))

    func testPlacementRoundTripsOnSecondaryScreen() {
        let frame = CGRect(x: 2000, y: 500, width: 288, height: 288)
        let placement = WidgetLayoutStore.placement(for: frame, screens: [main, external])!
        XCTAssertEqual(placement.displayID, 3)
        XCTAssertEqual(WidgetLayoutStore.frame(for: placement, size: frame.size, screens: [main, external]), frame)
    }

    func testResizeKeepsTopLeftAnchored() {
        let placement = WidgetLayoutStore.placement(for: CGRect(x: 100, y: 600, width: 200, height: 200), screens: [main])!
        let bigger = WidgetLayoutStore.frame(for: placement, size: CGSize(width: 300, height: 300), screens: [main])!
        XCTAssertEqual(bigger.minX, 100)
        XCTAssertEqual(bigger.maxY, 800)
    }

    func testDisconnectedMonitorFallsBackOntoPrimaryScreen() {
        let placement = SavedPlacement(displayID: 3, left: 1800, top: 900)
        let frame = WidgetLayoutStore.frame(for: placement, size: CGSize(width: 288, height: 288), screens: [main])!
        XCTAssertTrue(main.frame.contains(frame), "\(frame) should be fully on the remaining screen")
    }

    func testClampAllowsTransparentMarginOffscreen() {
        let placement = SavedPlacement(displayID: 1, left: -30, top: -30)
        let frame = WidgetLayoutStore.frame(for: placement, size: CGSize(width: 100, height: 100), screens: [main], allowance: 20)!
        XCTAssertEqual(frame.minX, -20)
        XCTAssertEqual(frame.maxY, 976)
    }

    func testClampKeepsTopVisibleWhenTallerThanScreen() {
        let r = WidgetLayoutStore.clamp(CGRect(x: 0, y: -500, width: 100, height: 2000), into: main.frame)
        XCTAssertEqual(r.maxY, main.frame.maxY)
    }

    func testNoScreensYieldsNil() {
        XCTAssertNil(WidgetLayoutStore.frame(for: SavedPlacement(displayID: 1, left: 0, top: 0), size: .zero, screens: []))
    }

    // MARK: Dock

    func dock(_ edge: DockEdge, length: CGFloat, screen: ScreenGeometry? = nil) -> DockInfo {
        DockInfo(edge: edge, screen: screen ?? main, thickness: 76, length: length, autohide: false)
    }

    func testBottomDockTrailingSitsBesideIconsInDockBand() {
        let r = DockPositionManager.frame(for: CGSize(width: 300, height: 56), dock: dock(.bottom, length: 600), alignment: .trailing)
        XCTAssertEqual(r.minX, 735 + 300 + 10)
        XCTAssertEqual(r.minY, 10) // (76 - 56) / 2
        XCTAssertLessThan(r.maxY, 76)
    }

    func testBottomDockLeadingIsMirrored() {
        let r = DockPositionManager.frame(for: CGSize(width: 300, height: 56), dock: dock(.bottom, length: 600), alignment: .leading)
        XCTAssertEqual(r.maxX, 735 - 300 - 10)
    }

    func testBottomDockWithoutRoomFallsBackAboveDock() {
        let r = DockPositionManager.frame(for: CGSize(width: 340, height: 56), dock: dock(.bottom, length: 794), alignment: .trailing)
        XCTAssertEqual(r.midX, 735)
        XCTAssertEqual(r.minY, 86) // Above the 76pt Dock band: icons stay uncovered.
    }

    func testSideDocks() {
        let left = DockPositionManager.frame(for: CGSize(width: 300, height: 56), dock: dock(.left, length: 400), alignment: .center)
        XCTAssertEqual(left.minX, 86)
        XCTAssertEqual(left.midY, 478)
        let right = DockPositionManager.frame(for: CGSize(width: 300, height: 56), dock: dock(.right, length: 400), alignment: .trailing)
        XCTAssertEqual(right.maxX, 1470 - 86)
        XCTAssertEqual(right.maxY, 478 - 200 - 10)
    }

    func testDockOnSecondaryScreenAndOffsetCalibration() {
        let r = DockPositionManager.frame(for: CGSize(width: 300, height: 56), dock: dock(.bottom, length: 600, screen: external),
                                          alignment: .trailing, offset: CGSize(width: 5, height: -2))
        XCTAssertEqual(r.minX, external.frame.midX + 300 + 10 + 5)
        XCTAssertEqual(r.minY, -64 + 10 - 2)
    }
}

extension LayoutTests {
    func testDockScreenFollowsTheDockWindow() {
        XCTAssertEqual(DockPositionManager.dockScreen(windows: [external.frame], screens: [main, external])?.id, 3)
        XCTAssertEqual(DockPositionManager.dockScreen(windows: [main.frame], screens: [main, external])?.id, 1)
        // The Dock's window carries no inset on a secondary display, so this is the only reliable signal.
        let dock = DockPositionManager.currentDock(screens: [main, external], dockWindows: [external.frame], bar: nil)
        XCTAssertEqual(dock?.screen.id, 3)
    }

    func testDockScreenUnknownMidMoveOrWithoutWindow() {
        XCTAssertNil(DockPositionManager.dockScreen(windows: [main.frame, external.frame], screens: [main, external]))
        XCTAssertNil(DockPositionManager.dockScreen(windows: [], screens: [main, external]))
        XCTAssertNil(DockPositionManager.dockScreen(windows: [CGRect(x: 10, y: 10, width: 200, height: 80)], screens: [main]))
        XCTAssertNil(DockPositionManager.currentDock(screens: [main, external], dockWindows: [], bar: nil))
    }

    func testMeasuredBarLengthWinsOverEstimate() {
        let dock = DockPositionManager.currentDock(screens: [main], dockWindows: [main.frame], bar: CGRect(x: 298, y: 10, width: 874, height: 70))
        XCTAssertEqual(dock?.length, 874)
    }
}

final class SettingsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "AuralisTests.\(UUID().uuidString)"

    override func setUp() { defaults = UserDefaults(suiteName: suite) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testSettingsPersistAcrossStores() {
        let store = SettingsStore(defaults: defaults)
        store.settings.artworkSize = 333
        store.settings.dock.layer = .desktop
        store.settings.artwork.placement = SavedPlacement(displayID: 3, left: 10, top: 20)
        store.settings.shortcutEnabled = false
        let reloaded = SettingsStore(defaults: defaults).settings
        XCTAssertEqual(reloaded.artworkSize, 333)
        XCTAssertEqual(reloaded.dock.layer, .desktop)
        XCTAssertEqual(reloaded.artwork.placement, SavedPlacement(displayID: 3, left: 10, top: 20))
        XCTAssertFalse(reloaded.shortcutEnabled)
    }

    func testMissingKeysKeepDefaults() {
        let partial = #"{"artworkSize": 300, "dock": {"opacity": 0.5}}"#
        let s = Settings.decode(Data(partial.utf8))
        XCTAssertEqual(s.artworkSize, 300)
        XCTAssertEqual(s.dock.opacity, 0.5)
        XCTAssertEqual(s.dock.cornerRadius, Settings().dock.cornerRadius, "nested defaults survive")
        XCTAssertEqual(s.theme, .dark)
    }

    func testCorruptDataFallsBackToDefaults() {
        XCTAssertEqual(Settings.decode(Data("nope".utf8)), Settings())
        XCTAssertEqual(Settings.decode(Data(#"{"theme": "neon"}"#.utf8)), Settings())
    }

    func testObserversSeeChangesOnlyWhenValuesChange() {
        let store = SettingsStore(defaults: defaults)
        var calls = 0
        store.observe { _, _ in calls += 1 }
        store.settings.demoMode = true
        store.settings.demoMode = true
        XCTAssertEqual(calls, 1)
    }

    func testAccentAndControlStylesDefaultAndPersist() {
        let old = Settings.decode(Data(##"{"accentHex": "#112233"}"##.utf8))
        XCTAssertFalse(old.useSystemAccent, "existing users keep their custom accent")
        XCTAssertEqual(old.artworkControlStyle, .standard)

        let store = SettingsStore(defaults: defaults)
        store.settings.useSystemAccent = true
        store.settings.dockControlStyle = .filled
        let reloaded = SettingsStore(defaults: defaults).settings
        XCTAssertTrue(reloaded.useSystemAccent)
        XCTAssertEqual(reloaded.dockControlStyle, .filled)
        XCTAssertEqual(reloaded.artworkControlStyle, .standard)
    }

    func testEveryControlStyleSymbolExists() {
        for style in ControlStyle.allCases {
            for base in ["backward", "play", "pause", "forward"] {
                XCTAssertNotNil(NSImage(systemSymbolName: style.symbol(base), accessibilityDescription: nil), style.symbol(base))
            }
        }
    }

    func testArtworkIsDownscaledToExactPixelsAndNeverUpscaled() {
        let source = NSImage(size: NSSize(width: 640, height: 640), flipped: false) { r in NSColor.red.setFill(); r.fill(); return true }
        let small = ArtworkManager.shared.image(source, key: "test-\(UUID())", pixels: 28)
        XCTAssertEqual(small.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width, 28)
        XCTAssertTrue(ArtworkManager.shared.image(source, key: "test-\(UUID())", pixels: 4000) === source)
    }

    func testHexColorRoundTrip() {
        XCTAssertEqual(NSColor(hex: "#8E7CFF")?.hexString, "#8E7CFF")
        XCTAssertNil(NSColor(hex: "zzz"))
    }
}
