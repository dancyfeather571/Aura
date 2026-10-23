import XCTest
@testable import Auralis

final class DesktopWidgetTests: XCTestCase {
    private let a = SavedPlacement(displayID: 1, left: 100, top: 50)
    private let b = SavedPlacement(displayID: 3, left: 400, top: 300)

    func testEachModeKeepsItsOwnPositionAndSize() {
        var s = Settings()
        s.artwork.placement = a
        s.artworkSize = 200
        s.setMiniMode(.desktop)
        XCTAssertEqual(s.artwork.placement, a, "a first visit starts where the Mini Player is")
        XCTAssertEqual(s.artworkSize, 200)
        s.artwork.placement = b
        s.artworkSize = 320
        s.setMiniMode(.floating)
        XCTAssertEqual(s.artwork.placement, a)
        XCTAssertEqual(s.artworkSize, 200)
        s.setMiniMode(.desktop)
        XCTAssertEqual(s.artwork.placement, b)
        XCTAssertEqual(s.artworkSize, 320)
        s.setMiniMode(.desktop)
        XCTAssertEqual(s.artwork.placement, b, "choosing the current mode changes nothing")
    }

    func testFloatingByDefaultAndOldSettingsCarryOver() {
        let old = try! JSONSerialization.data(withJSONObject: ["artworkSize": 150, "theme": "light"])
        let s = Settings.decode(old)
        XCTAssertEqual(s.miniMode, .floating)
        XCTAssertEqual(s.artworkSize, 150)
        XCTAssertFalse(s.miniUsesSystemLook)
    }

    func testDesktopWidgetSitsBetweenDesktopIconsAndAppWindows() {
        let icons = Int(CGWindowLevelForKey(.desktopIconWindow))
        XCTAssertGreaterThan(WidgetWindowController.desktopLevel.rawValue, icons)
        XCTAssertLessThan(WidgetWindowController.desktopLevel.rawValue, NSWindow.Level.normal.rawValue)
    }
}
