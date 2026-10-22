import XCTest
@testable import Auralis

final class NotchTests: XCTestCase {
    // This Mac: 14" built-in display (notch 179 × 32) and an external display without a menu bar.
    let builtIn = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1470, height: 956), visible: CGRect(x: 0, y: 62, width: 1470, height: 861),
                                safeTop: 32, left: CGRect(x: 0, y: 924, width: 645.5, height: 32),
                                right: CGRect(x: 824.5, y: 924, width: 645.5, height: 32))
    let external = NotchGeometry(screen: CGRect(x: 1470, y: -64, width: 1920, height: 1080),
                                 visible: CGRect(x: 1470, y: -64, width: 1920, height: 1080), safeTop: 0, left: nil, right: nil)

    func testDetectsThePhysicalNotch() {
        XCTAssertEqual(builtIn.hardware, CGRect(x: 645.5, y: 924, width: 179, height: 32))
        XCTAssertEqual(builtIn.barHeight, 32)
        XCTAssertNil(external.hardware)
        XCTAssertEqual(external.barHeight, 24, "no menu bar on that display: nominal height")
    }

    func testNotchFixesThePositionOtherwiseOffsetIsClamped() {
        XCTAssertEqual(builtIn.centerX(offset: 300), 735)
        XCTAssertEqual(external.centerX(offset: 0), 2430)
        XCTAssertEqual(external.centerX(offset: 5000), 2430 + 760, "stays on the display")
        let f = external.frame(CGSize(width: 200, height: 24), offset: 0)
        XCTAssertEqual(f.maxY, 1016, "hangs from the top edge")
        XCTAssertEqual(f.midX, 2430)
    }

    func testRestingShapeHidesInsideTheCameraHousing() {
        let s = Settings()
        let rest = builtIn.frame(NotchLayout.size(.rest, builtIn, s, hasTrack: true), offset: 0)
        XCTAssertTrue(builtIn.hardware!.contains(rest))
        XCTAssertEqual(NotchLayout.size(.rest, external, s, hasTrack: true).height, 3, "just a hover strip without a notch")
    }

    func testCompactAndExpandedSizes() {
        var s = Settings()
        s.notchWingWidth = 90
        let compact = NotchLayout.size(.compact, builtIn, s, hasTrack: true)
        XCTAssertEqual(compact, CGSize(width: 179 + 180 + 12 + 1, height: 32), "notch + both sides + shoulders, even")
        s.notchInfo = .hidden
        XCTAssertLessThan(NotchLayout.size(.compact, builtIn, s, hasTrack: true).width, compact.width, "no text: narrow sides")
        s.notchExpandedWidth = 320
        s.notchInfo = .titleAndArtist
        s.notchWingWidth = 200
        let expanded = NotchLayout.size(.expanded, builtIn, s, hasTrack: true)
        XCTAssertGreaterThanOrEqual(expanded.width, NotchLayout.size(.compact, builtIn, s, hasTrack: true).width, "never narrower than compact")
        XCTAssertEqual(expanded.height, 32 + NotchLayout.expandedContentHeight)
    }

    func testDisplayChoice() {
        var s = Settings()
        XCTAssertEqual(NotchController.targets(s, displays: [1, 3]), [1])
        s.notchDisplays = .all
        XCTAssertEqual(NotchController.targets(s, displays: [1, 3]), [1, 3])
        s.notchDisplays = .selected
        s.notchDisplayID = 3
        XCTAssertEqual(NotchController.targets(s, displays: [1, 3]), [3])
        XCTAssertEqual(NotchController.targets(s, displays: [1]), [1], "falls back to main while disconnected")
        XCTAssertEqual(NotchController.targets(s, displays: []), [])
    }

    func testOffByDefaultAndOldSettingsKeepTheirValues() {
        let old = try! JSONSerialization.data(withJSONObject: ["miniLayout": "spinningCD", "secondaryEnabled": true])
        let s = Settings.decode(old)
        XCTAssertEqual(s.miniLayout, .spinningCD)
        XCTAssertTrue(s.secondaryEnabled)
        XCTAssertFalse(s.notchEnabled)
        XCTAssertFalse(s.notchHaptics)
    }
}
