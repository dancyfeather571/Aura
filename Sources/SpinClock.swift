import Observation
import QuartzCore

/// One rotation timeline for every spinning disc (Mini Player, desktop item, Dock icon), so they all show the same
/// angle at the same moment. It only changes when playback starts or stops or the animation speed changes; between
/// those moments the angle is a pure function of time, which Core Animation (and the Dock icon's frames) can compute
/// on their own: no shared timer. Songs changing doesn't touch it, so a disc keeps turning smoothly into the next song.
@Observable
final class SpinClock {
    struct Timeline: Equatable {
        /// Core Animation time (`CACurrentMediaTime`) of the last change.
        var anchor: CFTimeInterval
        /// Clockwise turns at `anchor`, in 0..<1.
        var turns: Double
        /// Seconds per turn.
        var period: CFTimeInterval
        var running: Bool

        /// Clockwise turns at time `t` (frozen while paused).
        func turns(at t: CFTimeInterval) -> Double { running ? turns + (t - anchor) / period : turns }
    }

    static let shared = SpinClock()

    static func period(speed: Double) -> CFTimeInterval { 360 / (DockTileController.degreesPerSecond * max(0.25, speed)) }

    private(set) var timeline = Timeline(anchor: CACurrentMediaTime(), turns: 0, period: SpinClock.period(speed: 1), running: false)

    /// Re-anchors at the current angle, so a pause freezes every disc at the same angle and play resumes from it.
    func set(running: Bool, speed: Double, now: CFTimeInterval = CACurrentMediaTime()) {
        let period = Self.period(speed: speed)
        guard running != timeline.running || period != timeline.period else { return }
        let turns = timeline.turns(at: now)
        timeline = Timeline(anchor: now, turns: turns - turns.rounded(.down), period: period, running: running)
    }

    /// Runs while something is playing, at the Appearance animation speed. With Reduce Motion every disc holds still
    /// at the angle it had, like a pause, and turns again from there when it's switched off.
    func follow(_ session: MusicSessionManager, _ store: SettingsStore, display: AccessibilityDisplay = .shared) {
        let update = { [weak self, weak session, weak store] in
            guard let self, let store else { return }
            self.set(running: session?.current?.isPlaying == true && !display.reduceMotion, speed: store.settings.animationSpeed)
        }
        store.observe { _, _ in update() }
        func track() {
            withObservationTracking { _ = session.current?.isPlaying; _ = display.reduceMotion } onChange: {
                DispatchQueue.main.async { update(); track() }
            }
        }
        track()
        update()
    }
}
