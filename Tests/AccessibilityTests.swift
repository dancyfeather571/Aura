import AppKit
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

final class AccessibilityTests: XCTestCase {
    /// Runs the main run loop until `condition` holds (Observation callbacks hop back to main asynchronously).
    private func wait(_ message: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) {
        for _ in 0..<100 where !condition() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), message, file: file, line: line)
    }

    /// Reduce Motion stops every disc (Mini Player, desktop item, Dock icon share this clock) at the angle it had, and
    /// they turn on from there when it's switched off, like a pause.
    func testReduceMotionHoldsTheDiscsStillWhereTheyAre() {
        let suite = "AccessibilityTests-\(UUID())"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: UserDefaults(suiteName: suite)!, key: "settings")
        let music = StandInMusic()
        let session = MusicSessionManager(providers: [music])
        let display = AccessibilityDisplay(observing: false)
        display.reduceMotion = false
        let clock = SpinClock()
        clock.follow(session, store, display: display)
        music.onUpdate?(PlaybackSnapshot(provider: .appleMusic, appName: "Music", title: "Song", artist: "Artist", album: nil,
                                         isPlaying: true, duration: 200, elapsed: 5))
        wait("playing: the discs turn") { clock.timeline.running }

        display.reduceMotion = true
        wait("Reduce Motion: still") { !clock.timeline.running }
        let held = clock.timeline.turns
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(clock.timeline.turns(at: CACurrentMediaTime()), held, accuracy: 1e-9, "the angle holds")

        display.reduceMotion = false
        wait("off again: turning from the same angle") { clock.timeline.running }
        XCTAssertEqual(clock.timeline.turns, held, accuracy: 1e-9)
    }

    func testToggleButtonsReportTheirStateToVoiceOver() {
        var music = PlaybackSnapshot(provider: .appleMusic, appName: "Music", title: "Song", artist: "Artist", album: nil,
                                     isPlaying: true, duration: 200, elapsed: 5)
        music.shuffle = true
        music.repeatModes = [.off, .all, .one]
        music.repeatMode = .one
        music.favorite = false
        music.volume = 40
        XCTAssertEqual(SecondaryAction.shuffle.accessibilityValue(music), "On")
        XCTAssertEqual(SecondaryAction.loop.accessibilityValue(music), "One")
        XCTAssertEqual(SecondaryAction.favorite.accessibilityValue(music), "Off")
        XCTAssertEqual(SecondaryAction.volume.accessibilityValue(music), "40%")
        XCTAssertTrue(SecondaryAction.shuffle.isToggle && SecondaryAction.loop.isToggle && SecondaryAction.favorite.isToggle)
        XCTAssertFalse(SecondaryAction.volume.isToggle || SecondaryAction.link.isToggle)
        // A browser offers none of these: said so rather than a stale state.
        let browser = PlaybackSnapshot(provider: .system, appName: "Safari", title: "Video", artist: nil, album: nil,
                                       isPlaying: true, duration: nil, elapsed: nil)
        XCTAssertEqual(SecondaryAction.shuffle.accessibilityValue(browser), "Not available")
    }

    /// Reduce Motion pauses an animated cover rather than removing it: its first frame still covers the static artwork.
    @MainActor func testAPausedAnimatedCoverStillShowsItsFrame() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("AccessibilityTests-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try await MotionArtworkTests.makeVideo(file)
        let view = MotionPlayerNSView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 64, height: 64), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        defer { view.stop(); window.orderOut(nil) }
        view.update(file: file, playing: false)
        for _ in 0..<120 where !view.isShowingVideo { try? await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(view.isShowingVideo, "the still frame is up")
        XCTAssertFalse(view.isPlaying, "and it doesn't move")
    }
}
