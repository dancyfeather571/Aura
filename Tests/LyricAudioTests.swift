import XCTest
@testable import Auralis

final class LyricAudioTests: XCTestCase {
    private let rate = 48_000.0

    /// Runs `seconds` of stereo audio through a fresh analyzer in 512-sample buffers; returns every hop's features.
    private func analyze(_ seconds: Double, _ sample: (_ t: Double) -> (Float, Float)) -> [AudioFeatures] {
        let analyzer = AudioFeatureAnalyzer(sampleRate: rate)
        var out: [AudioFeatures] = []
        let total = Int(seconds * rate), chunk = 512
        for start in stride(from: 0, to: total, by: chunk) {
            let n = min(chunk, total - start)
            var l = [Float](repeating: 0, count: n), r = l
            for i in 0..<n { (l[i], r[i]) = sample(Double(start + i) / rate) }
            let end = Double(start + n) / rate
            out += l.withUnsafeBufferPointer { lp in r.withUnsafeBufferPointer { rp in analyzer.process(left: lp, right: rp, heardEnd: end) } }
        }
        return out
    }

    private func sine(_ hz: Double, _ t: Double, _ amp: Float) -> Float { amp * Float(sin(2 * .pi * hz * t)) }

    func testSilenceDoesNothing() {
        let f = analyze(2) { _ in (0, 0) }
        XCTAssertTrue(f.allSatisfy { $0.level == 0 && $0.flux == 0 && $0.onsetRate == 0 && $0.vocal == 0 })
    }

    func testQuietPassageAfterLoudReadsLower() {
        // 2 s loud, then 2 s 18 dB quieter.
        let f = analyze(4) { t in let a: Float = t < 2 ? 0.5 : 0.063; let s = self.sine(440, t, a); return (s, s) }
        let loud = f.filter { $0.heard > 1.5 && $0.heard < 2 }.map(\.level), quiet = f.filter { $0.heard > 3.5 }.map(\.level)
        XCTAssertGreaterThan(loud.min()!, 0.9)
        XCTAssertEqual(Double(quiet.max()!), 0.25, accuracy: 0.1, "18 dB down on a 24 dB scale")
    }

    func testBandsSeparateBassFromTreble() {
        let bass = analyze(1) { t in let s = self.sine(60, t, 0.5) + self.sine(5000, t, 0.02); return (s, s) }.last!
        let treble = analyze(1) { t in let s = self.sine(60, t, 0.02) + self.sine(5000, t, 0.5); return (s, s) }.last!
        XCTAssertGreaterThan(bass.low, bass.high)
        XCTAssertGreaterThan(treble.high, treble.low)
    }

    func testTransientsAreFoundOnTheBeat() {
        // A click every 0.5 s (120 bpm) over a quiet tone.
        let f = analyze(4) { t in
            let since = t.truncatingRemainder(dividingBy: 0.5)
            let click = since < 0.01 ? Float(exp(-since * 400)) * self.sine(2000, t, 0.9) : 0
            let s = self.sine(220, t, 0.05) + click
            return (s, s)
        }
        let onsets = Array(Set(f.map(\.onsetTime).filter(\.isFinite))).sorted()
        XCTAssertGreaterThanOrEqual(onsets.count, 7)
        for (a, b) in zip(onsets, onsets.dropFirst()) { XCTAssertEqual(b - a, 0.5, accuracy: 0.03, "one onset per click, on time") }
        XCTAssertEqual(Double(f.last!.onsetRate), 2, accuracy: 0.3)
        let steady = analyze(4) { t in let s = self.sine(220, t, 0.4); return (s, s) }
        XCTAssertLessThanOrEqual(Set(steady.map(\.onsetTime).filter(\.isFinite)).count, 1, "a steady tone has no beat")
    }

    func testVocalIsCenteredVoiceBandOnly() {
        let centered = analyze(1) { t in let s = self.sine(800, t, 0.4); return (s, s) }.last!
        let wide = analyze(1) { t in let s = self.sine(800, t, 0.4); return (s, -s) }.last!
        let bassOnly = analyze(1) { t in let s = self.sine(60, t, 0.4); return (s, s) }.last!
        XCTAssertGreaterThan(centered.vocal, 0.8)
        XCTAssertLessThan(wide.vocal, 0.05, "out of phase: not centered")
        XCTAssertLessThan(bassOnly.vocal, 0.2, "bass isn't the voice band")
    }

    func testHeardTimeIncludesWhatsStillBuffered() {
        let f = analyze(0.5) { t in let s = self.sine(440, t, 0.3); return (s, s) }
        for (a, b) in zip(f, f.dropFirst()) { XCTAssertEqual(b.heard - a.heard, 512 / rate, accuracy: 1e-6) }
    }

    func testImpactDecaysAtTheRecoverySpeed() {
        var f = AudioFeatures()
        f.onsetTime = 10
        f.onsetStrength = 1
        XCTAssertEqual(f.impact(at: 9.9, recovery: 8), 0, "nothing before the hit")
        XCTAssertEqual(f.impact(at: 10, recovery: 8), 1)
        XCTAssertLessThan(f.impact(at: 10.3, recovery: 12), f.impact(at: 10.3, recovery: 4), "faster recovery settles sooner")
    }

    func testSimulatedAudioFollowsItsScript() {
        let quiet = SimulatedAudio.features(song: 3, host: 100), loud = SimulatedAudio.features(song: 14, host: 100)
        XCTAssertLessThan(quiet.level, 0.4)
        XCTAssertGreaterThan(loud.level, 0.9)
        XCTAssertEqual(quiet.onsetRate, 0)
        XCTAssertEqual(loud.onsetRate, 4)
    }
}
