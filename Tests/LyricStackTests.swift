import AppKit
import XCTest
@testable import Auralis

final class LyricStackTests: XCTestCase {
    private let lines = (0..<40).map { LyricLine(time: Double($0) * 4, text: $0 % 7 == 3 ? "A much longer line that wraps onto a second row here" : "Line \($0)") }
    private let playback = PlaybackSnapshot(provider: .appleMusic, appName: "Music", title: "T", artist: nil, album: nil, isPlaying: true, duration: 200, elapsed: 13)

    private func stack(look: LyricLook = LyricLook(Settings(), artwork: nil, reduceMotion: false), alone: Bool = false) -> (LyricStackView, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        let view = LyricStackView(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
        window.contentView = view
        view.update(content(look, alone: alone), current: 3, playback: playback)
        view.layoutSubtreeIfNeeded()
        return (view, window)
    }

    private func content(_ look: LyricLook, lines: [LyricLine]? = nil, alone: Bool = false) -> LyricStackView.Content {
        LyricStackView.Content(lines: lines ?? self.lines, look: look, inset: 16, alone: alone, fit: false)
    }

    private func glides(_ view: LyricStackView) -> [CASpringAnimation] {
        (view.layer?.animationKeys() ?? []).filter { $0.hasPrefix("glide") }.compactMap { view.layer?.animation(forKey: $0) as? CASpringAnimation }
    }

    /// Where line `i`'s middle sits in the view (y down), once the stack's glide comes to rest.
    private func restingMiddle(_ view: LyricStackView, _ i: Int) -> CGFloat {
        XCTAssertEqual(view.layer!.sublayerTransform.m42, view.offset)
        return view.views[i]!.frame.midY + view.offset
    }

    func testTheSungLineRestsInTheMiddle() {
        let (view, _) = stack()
        XCTAssertEqual(restingMiddle(view, 3), 200, accuracy: 1)
        view.update(view.content, current: 4, playback: playback)
        XCTAssertEqual(restingMiddle(view, 4), 200, accuracy: 1, "the glide ends with the new line in the middle")
    }

    func testAdvancingGlidesAndKeepsEveryLineInPlace() {
        let (view, _) = stack()
        let before = view.views[5]!, frame = before.frame
        let from = view.offset
        view.update(view.content, current: 4, playback: playback)
        let glide = glides(view)
        XCTAssertEqual(glide.count, 1)
        XCTAssertTrue(glide[0].isAdditive)
        XCTAssertEqual(glide[0].fromValue as? CGFloat, from - view.offset, "starts where the stack was: no jump")
        XCTAssertEqual(glide[0].toValue as? CGFloat, 0)
        XCTAssertLessThanOrEqual(glide[0].settlingDuration, 1.5, "settles promptly, without a long wobble")
        XCTAssertTrue(view.views[5] === before, "lines keep their views as they move")
        XCTAssertEqual(view.views[5]!.frame, frame, "lines never re-lay out when the sung line changes")
    }

    func testANewLineMidGlideCarriesOnFromWhereTheStackIs() {
        let (view, _) = stack()
        let start = view.offset
        view.update(view.content, current: 4, playback: playback)
        view.update(view.content, current: 5, playback: playback)
        let glide = glides(view)
        XCTAssertEqual(glide.count, 2, "the first glide keeps going, the second adds to it")
        let shown = view.offset + glide.compactMap { $0.fromValue as? CGFloat }.reduce(0, +)
        XCTAssertEqual(shown, start, accuracy: 0.01, "together they start exactly where the stack was")
        XCTAssertTrue(glide.allSatisfy { ($0.initialVelocity) == 0 }, "each adds no sudden speed; the one under way keeps its own")
    }

    func testSeeksAndNewLyricsGoStraightThere() {
        let (view, _) = stack()
        view.update(view.content, current: 25, playback: playback)
        XCTAssertTrue(glides(view).isEmpty, "a seek forward doesn't scroll through unrelated lines")
        XCTAssertEqual(restingMiddle(view, 25), 200, accuracy: 1)
        view.update(view.content, current: 24, playback: playback)
        XCTAssertTrue(glides(view).isEmpty, "nor does a seek back")
        let old = view.views[24]
        let other = (0..<10).map { LyricLine(time: Double($0), text: "Other \($0)") }
        view.update(content(LyricLook(Settings(), artwork: nil, reduceMotion: false), lines: other), current: 1, playback: playback)
        XCTAssertTrue(glides(view).isEmpty)
        XCTAssertFalse(view.views.values.contains { $0 === old }, "a new song's lines get new views")
    }

    func testOnlyLinesNearTheScreenHaveViews() {
        let (view, _) = stack()
        XCTAssertLessThan(view.views.count, lines.count)
        XCTAssertNotNil(view.views[3])
        view.update(view.content, current: 30, playback: playback)
        XCTAssertNotNil(view.views[30])
        XCTAssertNil(view.views[3])
    }

    func testReduceMotionFadesInsteadOfSliding() {
        let (view, _) = stack(look: LyricLook(Settings(), artwork: nil, reduceMotion: true))
        view.update(view.content, current: 4, playback: playback)
        XCTAssertTrue(glides(view).isEmpty)
        XCTAssertNotNil(view.layer?.animation(forKey: kCATransition))
        XCTAssertEqual(restingMiddle(view, 4), 200, accuracy: 1)
    }

    func testAloneShowsOnlyTheSungLine() {
        let (view, _) = stack(alone: true)
        view.update(view.content, current: 4, playback: playback)
        XCTAssertEqual(view.views[4]?.animator().alphaValue, 1)
        XCTAssertEqual(view.views[3]?.animator().alphaValue, 0)
    }

    func testResizingKeepsTheSungLineInTheMiddle() {
        let (view, window) = stack()
        window.setContentSize(NSSize(width: 200, height: 600))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(restingMiddle(view, 3), 300, accuracy: 1)
        XCTAssertTrue(glides(view).isEmpty, "resizing moves lines directly, never as a glide")
    }
}
