import XCTest
@testable import Auralis

final class MarqueeTests: XCTestCase {
    func testOffByDefaultAndOldSettingsKeepTheirValues() {
        let old = try! JSONSerialization.data(withJSONObject: ["miniLayout": "vinyl", "marquee": ["enabled": true, "speed": 50]])
        let s = Settings.decode(old)
        XCTAssertFalse(Settings().marquee.enabled, "long titles truncate until scrolling is turned on")
        XCTAssertTrue(s.marquee.enabled)
        XCTAssertEqual(s.marquee.speed, 50)
        XCTAssertEqual(s.marquee.style, .pauseScroll, "missing fields keep their defaults")
        XCTAssertEqual(s.miniLayout, .vinyl)
    }

    func testGroupTracksTheLongestLineAndRestartsOnlyOnChange() {
        let group = MarqueeGroup(), title = UUID(), artist = UUID()
        group.set(title, 120)
        group.set(artist, 40)
        XCTAssertEqual(group.longest, 120)
        let generation = group.generation
        group.set(artist, 40)
        XCTAssertEqual(group.generation, generation, "an unchanged line doesn't restart the others")
        group.set(title, nil)
        XCTAssertEqual(group.longest, 40, "a line that fits again no longer sets the pace")
        XCTAssertGreaterThan(group.generation, generation)
    }

    func testPlansScrollTheRightWayAndTimeThePauses() {
        var s = MarqueeSettings()
        s.speed = 20
        s.pause = 1
        s.style = .bounce
        let bounce = MarqueePlan.make(s, extent: 40, timing: 40)
        XCTAssertEqual(bounce.offsets, [0, -40, -40, 0, 0], "left: from the start to the end and back")
        XCTAssertEqual(bounce.duration, 2 + 1 + 2 + 1, accuracy: 0.001)
        s.direction = .right
        XCTAssertEqual(MarqueePlan.make(s, extent: 40, timing: 40).offsets, [-40, 0, 0, -40, -40], "right: starts at the end")
        s.direction = .left
        s.style = .pauseScroll
        let pause = MarqueePlan.make(s, extent: 40, timing: 40)
        XCTAssertEqual(pause.opacities, [1, 1, 1, 0, 0, 1, 1], "fades out, jumps back while invisible, fades in")
        XCTAssertEqual(pause.offsets.last, 0)
        XCTAssertEqual(pause.keyTimes.first, 0)
        XCTAssertEqual(pause.keyTimes.last ?? 0, 1, accuracy: 0.0001)
        s.style = .loop
        let synced = MarqueePlan.make(s, extent: 40, timing: 100)
        XCTAssertEqual(synced.duration, 5, accuracy: 0.001, "synced lines take the longest line's time")
        XCTAssertEqual(synced.offsets, [0, -40])
    }

    func testLocationsDefaultToWhereScrollingAlreadyWorked() {
        // Saved before per-location settings existed: scrolling on, no location keys.
        let old = try! JSONSerialization.data(withJSONObject: ["marquee": ["enabled": true, "style": "bounce"]])
        let m = Settings.decode(old).marquee
        for surface in [MarqueeSurface.dock, .miniPlayer, .desktopItem, .menuBar, .notch] {
            XCTAssertTrue(m.applies(to: surface), "\(surface) already scrolled")
        }
        XCTAssertFalse(m.applies(to: .notifications), "new locations start off")
        XCTAssertFalse(m.applies(to: .lyrics))
        XCTAssertEqual(m.style, .bounce)
        var mixed = m
        mixed.miniPlayer = false
        XCTAssertTrue(mixed.applies(to: .desktopItem), "Mini Player and Desktop Widget are separate")
    }
}
