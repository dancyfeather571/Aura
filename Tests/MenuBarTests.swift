import XCTest
@testable import Auralis

final class MenuBarTests: XCTestCase {
    func testClicksMapToTheButtonUnderThePointer() {
        // size 18, spacing 2, padding 3: next spans 0–23 from the trailing edge, play/pause 23–43, previous 43–63.
        let at = { MenuBarController.command(atTrailingOffset: $0, size: 18, spacing: 2) }
        XCTAssertEqual(at(0), .next) // Edge padding belongs to the nearest button.
        XCTAssertEqual(at(12), .next)
        XCTAssertEqual(at(33), .togglePlayPause)
        XCTAssertEqual(at(60), .previous)
        XCTAssertNil(at(70), "left of the controls is the song info")
    }

    func testVisibility() {
        var s = Settings()
        XCTAssertTrue(MenuBarController.visibility(s, idle: false) == (false, false), "off by default")
        s.menuControlsEnabled = true
        s.menuPlayerEnabled = true
        XCTAssertTrue(MenuBarController.visibility(s, idle: false) == (false, true), "combined into the player item")
        s.menuBarCombined = false
        XCTAssertTrue(MenuBarController.visibility(s, idle: false) == (true, true))
        XCTAssertTrue(MenuBarController.visibility(s, idle: true) == (false, false))
        s.menuBarHideWhenIdle = false
        XCTAssertTrue(MenuBarController.visibility(s, idle: true) == (true, true))
    }

    func testOldSettingsKeepValuesAndGetMenuBarOff() {
        let old = try! JSONSerialization.data(withJSONObject: ["miniLayout": "spinningCD", "theme": "system", "showMenuBarIcon": true])
        let s = Settings.decode(old)
        XCTAssertEqual(s.miniLayout, .spinningCD)
        XCTAssertEqual(s.theme, .system)
        XCTAssertTrue(s.showMenuBarIcon)
        XCTAssertFalse(s.menuControlsEnabled)
        XCTAssertFalse(s.menuPlayerEnabled)
    }
}
