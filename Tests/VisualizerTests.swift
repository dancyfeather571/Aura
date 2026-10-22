import XCTest
@testable import Auralis

final class VisualizerTests: XCTestCase {
    func testDecorativeLevelsLoopSeamlesslyAndStayInRange() {
        let source = VisualizerSource.decorative
        for t in [0.0, 1.3, 5.75] {
            let a = source.levels(count: 24, at: t), b = source.levels(count: 24, at: t + VisualizerSource.period)
            for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 1e-9) } // Baked into looping keyframes.
            XCTAssertTrue(a.allSatisfy { (0...1).contains($0) })
        }
        XCTAssertNotEqual(source.levels(count: 8, at: 0), source.levels(count: 8, at: 0.5), "it moves")
    }

    func testActivityEnergyOrdering() {
        XCTAssertGreaterThan(PlaybackActivity.playing.energy, PlaybackActivity.paused.energy)
        XCTAssertGreaterThan(PlaybackActivity.paused.energy, PlaybackActivity.stopped.energy)
        XCTAssertEqual(PlaybackActivity(nil), .stopped)
    }

    func testInlinePlacementFallsBackWhereLayoutHasNoTitleLine() {
        let v = VisualizerSettings(enabled: true, placement: .inline)
        XCTAssertEqual(v.placement(inlineSupported: MiniPlayerLayout.horizontal.supportsInlineVisualizer), .inline)
        XCTAssertEqual(v.placement(inlineSupported: MiniPlayerLayout.spinningCD.supportsInlineVisualizer), .bottom)
    }

    func testOldSettingsGetVisualizersOff() {
        let old = try! JSONSerialization.data(withJSONObject: ["miniLayout": "vertical", "dockWidth": 400])
        let s = Settings.decode(old)
        XCTAssertEqual(s.miniLayout, .vertical)
        XCTAssertFalse(s.miniVisualizer.enabled)
        XCTAssertFalse(s.dockVisualizer.enabled)
        XCTAssertEqual(s.visualizerColor, .artwork)
    }

    func testColorSourcesResolveToTwoStops() {
        var s = Settings()
        for source in VisualizerColor.allCases {
            s.visualizerColor = source
            XCTAssertEqual(s.visualizerColors(artwork: .systemTeal).count, 2)
        }
    }
}
