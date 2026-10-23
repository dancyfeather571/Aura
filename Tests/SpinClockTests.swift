import XCTest
@testable import Auralis

final class SpinClockTests: XCTestCase {
    func testPauseFreezesAndResumeContinuesFromTheSameAngle() {
        let clock = SpinClock()
        let period = SpinClock.period(speed: 1)
        clock.set(running: true, speed: 1, now: 100)
        XCTAssertEqual(clock.timeline.turns(at: 100 + period / 4), 0.25, accuracy: 1e-9)
        clock.set(running: false, speed: 1, now: 100 + period / 4)
        XCTAssertEqual(clock.timeline.turns(at: 500), 0.25, accuracy: 1e-9, "paused: the angle holds")
        clock.set(running: true, speed: 1, now: 500)
        XCTAssertEqual(clock.timeline.turns(at: 500), 0.25, accuracy: 1e-9, "resumes exactly where it stopped")
        XCTAssertEqual(clock.timeline.turns(at: 500 + period / 2), 0.75, accuracy: 1e-9)
    }

    func testSpeedChangesKeepTheAngleContinuous() {
        let clock = SpinClock()
        clock.set(running: true, speed: 1, now: 0)
        let before = clock.timeline.turns(at: 3)
        clock.set(running: true, speed: 2, now: 3)
        XCTAssertEqual(clock.timeline.turns(at: 3), before - before.rounded(.down), accuracy: 1e-9)
        XCTAssertEqual(clock.timeline.period, SpinClock.period(speed: 1) / 2, accuracy: 1e-9, "follows the animation speed")
        let anchor = clock.timeline
        clock.set(running: true, speed: 2, now: 9)
        XCTAssertEqual(clock.timeline, anchor, "nothing changed: views keep their animations")
    }

    func testEveryViewDerivesTheSameAngleFromTheTimeline() {
        // The disc layer places its Core Animation turn to start `turns` of a period before the anchor; at any time its
        // angle must equal the clock's (which the Dock icon reads directly).
        let t = SpinClock.Timeline(anchor: 1000, turns: 0.3, period: 4.5, running: true)
        let begin = t.anchor - t.turns * t.period
        for time in [1000.0, 1001.7, 1033.2] {
            let layer = ((time - begin) / t.period).truncatingRemainder(dividingBy: 1)
            let clock = t.turns(at: time)
            XCTAssertEqual(layer, clock - clock.rounded(.down), accuracy: 1e-9)
        }
    }
}
