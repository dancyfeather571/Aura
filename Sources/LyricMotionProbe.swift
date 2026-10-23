import AppKit
import os
import QuartzCore

/// Measures how smoothly a lyric line travels into place: with `AURALIS_MOTION_PROBE=1` in the environment, for
/// `window` seconds after a line lights it samples where the line is on screen (from the presentation layers, so
/// it sees Core Animation's motion as well as SwiftUI's) at every display frame, then logs one summary under the
/// "LyricMotion" category: `log stream --predicate 'category == "LyricMotion"'`. Off, it costs nothing.
final class LyricMotionProbe: NSObject {
    static let enabled = ProcessInfo.processInfo.environment["AURALIS_MOTION_PROBE"] == "1"
    private static let log = Logger(subsystem: "com.alemartinez.Auralis", category: "LyricMotion")
    private static var running: [ObjectIdentifier: LyricMotionProbe] = [:]
    static let window: CFTimeInterval = 1.2

    private weak var view: NSView?
    private var link: CADisplayLink?
    private var samples: [(time: CFTimeInterval, y: CGFloat)] = []
    private var period: CFTimeInterval = 1 / 60
    private let started = CACurrentMediaTime()

    static func watch(_ view: NSView) {
        guard enabled, view.window != nil, running[ObjectIdentifier(view)] == nil else { return }
        let probe = LyricMotionProbe()
        probe.view = view
        let link = view.displayLink(target: probe, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        probe.link = link
        running[ObjectIdentifier(view)] = probe
    }

    /// Where the view's layer is on screen right now, as Core Animation is showing it.
    static func presentedY(_ layer: CALayer) -> CGFloat {
        let shown = layer.presentation() ?? layer
        var root = shown
        while let parent = root.superlayer { root = parent }
        return shown.convert(CGPoint.zero, to: root).y
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let view, let layer = view.layer else { return finish() }
        period = link.duration > 0 ? link.duration : period
        samples.append((CACurrentMediaTime(), Self.presentedY(layer)))
        if CACurrentMediaTime() - started > Self.window { finish() }
    }

    private func finish() {
        link?.invalidate()
        link = nil
        if let view { Self.running[ObjectIdentifier(view)] = nil }
        guard let summary = Self.summarize(samples, period: period) else { return }
        let surface = view.flatMap { $0.window.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } } ?? "?"
        Self.log.info("motion \(surface, privacy: .public) \(summary, privacy: .public)")
    }

    /// Frames the line actually moved on, against the display frames its motion spanned.
    static func summarize(_ samples: [(time: CFTimeInterval, y: CGFloat)], period: CFTimeInterval) -> String? {
        // Only visible motion: the last quarter point of a spring settling is below a Retina pixel.
        guard let rest = samples.last?.y else { return nil }
        let moves = zip(samples, samples.dropFirst()).filter { abs($1.y - $0.y) > 0.01 && abs($0.y - rest) > 0.25 }.map { $1 }
        guard moves.count >= 2, let first = moves.first, let last = moves.last else { return nil }
        let span = last.time - first.time
        let gaps = zip(moves, moves.dropFirst()).map { ($1.time - $0.time) * 1000 }.sorted()
        func pct(_ p: Double) -> Double { gaps.isEmpty ? 0 : gaps[min(gaps.count - 1, Int(Double(gaps.count - 1) * p))] }
        let frames = max(1, Int((span / period).rounded()))
        let travel = abs(last.y - (samples.first?.y ?? last.y))
        return String(format: "travel %.0fpt span %.0fms moved %d of %d frames (%.0f fps) dropped %d gap p50 %.1f p95 %.1f p99 %.1f max %.1f ms",
                      travel, span * 1000, moves.count - 1, frames, Double(moves.count - 1) / max(span, 0.001),
                      max(0, frames - (moves.count - 1)), pct(0.5), pct(0.95), pct(0.99), gaps.last ?? 0)
    }
}
