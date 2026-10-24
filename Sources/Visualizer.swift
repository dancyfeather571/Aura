import AppKit
import SwiftUI

enum PlaybackActivity: Equatable {
    case playing, paused, stopped

    init(_ snapshot: PlaybackSnapshot?) {
        guard let snapshot else { self = .stopped; return }
        self = snapshot.isPlaying ? .playing : .paused
    }

    /// How lively the visualizer is: full while playing, a low resting ripple when paused, flat when stopped.
    var energy: Double {
        switch self {
        case .playing: return 1
        case .paused: return 0.16
        case .stopped: return 0
        }
    }
}

/// Where band levels come from. Only `.decorative` exists: an animation driven by playback state, not by sound.
/// Genuine audio reaction would add a case (for example a Core Audio process tap feeding FFT band levels, behind its
/// own opt-in and the System Audio Recording permission). `VisualizerLayerView` would then set those levels on its
/// layers as they arrive instead of installing the looping keyframes below.
enum VisualizerSource {
    case decorative

    /// The decorative motion repeats seamlessly every `period` seconds, so it can be baked into looping keyframes.
    static let period = 8.0

    /// `count` levels in 0...1 at `time` seconds.
    func levels(count: Int, at time: Double) -> [Double] {
        switch self {
        case .decorative:
            let u = 2 * Double.pi * time / Self.period
            return (0..<count).map { i in
                // Whole-number harmonics of the period (about 1–5 Hz) per band: irregular-looking yet exactly periodic.
                let f = Double(i) * 1.618
                let wave = 0.55 * sin(u * Double(9 + (i * 5) % 7) + f * 2.4)
                    + 0.3 * sin(u * Double(17 + (i * 7) % 11) + f * 0.9)
                    + 0.15 * sin(u * 41 + f * 3.1)
                // Lower bands sit a little higher, like a real spectrum.
                let tilt = 1 - 0.35 * Double(i) / Double(max(1, count - 1))
                return min(1, max(0, (0.5 + 0.5 * wave) * tilt))
            }
        }
    }
}

extension MiniPlayerLayout {
    /// Layouts with a leading title line the visualizer can sit beside.
    var supportsInlineVisualizer: Bool { self == .horizontal || self == .horizontalSlim || self == .vertical || self == .simple }
}

extension VisualizerSettings {
    /// Inline falls back to the bottom strip where a layout has no title line to sit beside.
    func placement(inlineSupported: Bool) -> VisualizerPlacement {
        placement == .inline && !inlineSupported ? .bottom : placement
    }
}

extension Settings {
    /// Two-stop gradient for the visualizer. Artwork colors are lifted so bars stay visible on dark covers.
    func visualizerColors(artwork: NSColor?) -> [Color] { Self.palette(visualizerColor, hex: visualizerHex, artwork: artwork) }

    /// The menu bar items have their own color choice.
    func menuBarColors(artwork: NSColor?) -> [Color] { Self.palette(menuBarColor, hex: menuBarHex, artwork: artwork) }

    static func palette(_ source: VisualizerColor, hex: String, artwork: NSColor?) -> [Color] {
        let base: NSColor
        switch source {
        case .artwork: base = artwork ?? SystemAccent.shared.color
        case .systemAccent: base = SystemAccent.shared.color
        case .custom: base = NSColor(hex: hex) ?? SystemAccent.shared.color
        }
        let c = base.usingColorSpace(.sRGB) ?? base
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let vivid = source == .artwork ? NSColor(hue: h, saturation: max(s, 0.45), brightness: max(b, 0.75), alpha: 1) : c
        let shifted = NSColor(hue: (h + 0.07).truncatingRemainder(dividingBy: 1), saturation: max(s * 0.8, 0.3),
                              brightness: min(1, max(b, 0.75) + 0.15), alpha: 1)
        return [Color(nsColor: vivid), Color(nsColor: shifted)]
    }
}

/// The shared visualizer. Each style's loop is baked into Core Animation keyframes once (per size and style), and the
/// window server plays them back, so a playing visualizer costs Auralis no per-frame work. Pausing or stopping
/// freezes the motion and eases it to rest.
struct VisualizerView: NSViewRepresentable {
    let style: VisualizerStyle
    let colors: [Color]
    let activity: PlaybackActivity
    let speed: Double
    var source = VisualizerSource.decorative

    func makeNSView(context: Context) -> VisualizerLayerView { VisualizerLayerView() }

    func updateNSView(_ view: VisualizerLayerView, context: Context) {
        view.update(style: style, colors: colors.map { NSColor($0).cgColor }, activity: activity, speed: speed, source: source,
                    still: context.environment.accessibilityReduceMotion)
    }
}

final class VisualizerLayerView: NSView {
    private static let fps = 24.0

    /// Scaled (or faded, for dots) to show how lively playback is.
    private let energy = CALayer()
    private let gradient = CAGradientLayer()
    /// Holds the animated shapes and masks the gradient. Its speed and time offset run, freeze and resume the loop.
    private let motion = CALayer()
    private var style = VisualizerStyle.bars
    private var source = VisualizerSource.decorative
    private var activity: PlaybackActivity?
    private var speed = 1.0
    /// Reduce Motion: the levels hold still at their playing height instead of moving.
    private var still = false
    private var builtFor: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.mask = motion
        energy.addSublayer(gradient)
        layer?.addSublayer(energy)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        rebuildIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        builtFor = nil
        rebuildIfNeeded()
    }

    func update(style: VisualizerStyle, colors: [CGColor], activity: PlaybackActivity, speed: Double, source: VisualizerSource,
                still: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.colors = colors
        CATransaction.commit()
        self.style = style
        self.source = source
        rebuildIfNeeded()
        if speed != self.speed, self.activity == .playing, !self.still {
            freeze()
            self.speed = speed
            run()
        }
        self.speed = speed
        if still != self.still {
            self.still = still
            if self.activity == .playing { still ? freeze() : run() }
        }
        apply(activity, animated: self.activity != nil)
    }

    // MARK: Time control

    private func run() {
        guard motion.speed == 0 else { return }
        let local = motion.timeOffset
        motion.beginTime = CACurrentMediaTime() // A mask has no superlayer, so its parent time is global time.
        motion.timeOffset = local
        motion.speed = Float(speed)
    }

    private func freeze() {
        guard motion.speed != 0 else { return }
        let local = motion.convertTime(CACurrentMediaTime(), from: nil)
        motion.speed = 0
        motion.timeOffset = local
    }

    private func apply(_ activity: PlaybackActivity, animated: Bool) {
        guard activity != self.activity else { return }
        self.activity = activity
        activity == .playing && !still ? run() : freeze()
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.3)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        let rest = activity == .playing ? 1 : activity == .paused ? 0.22 : 0.06
        if style == .dots {
            energy.transform = CATransform3DIdentity
            energy.opacity = Float(activity == .playing ? 1 : activity == .paused ? 0.55 : 0.3)
        } else {
            energy.transform = CATransform3DMakeScale(1, rest, 1)
            energy.opacity = 1
        }
        CATransaction.commit()
    }

    // MARK: Building the loop

    private func rebuildIfNeeded() {
        let w = bounds.width, h = bounds.height
        let scale = window?.backingScaleFactor ?? 2
        let key = "\(style.rawValue)|\(Int(w))x\(Int(h))@\(scale)"
        guard w > 2, h > 2, key != builtFor else { return }
        builtFor = key
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Bars and dots rise from the bottom; waveform and lines are centered.
        let bottom = style == .bars || style == .dots
        energy.anchorPoint = CGPoint(x: 0.5, y: bottom ? 0 : 0.5)
        energy.bounds = bounds
        energy.position = CGPoint(x: w / 2, y: bottom ? 0 : h / 2)
        gradient.frame = bounds
        motion.frame = bounds
        motion.sublayers?.forEach { $0.removeFromSuperlayer() }
        switch style {
        case .bars: buildBars(w, h)
        case .waveform: buildWaveform(w, h, scale)
        case .dots: buildDots(w, h, scale)
        case .lines: buildLines(w, h, scale)
        }
        CATransaction.commit()
        let current = activity
        activity = nil // Re-apply the energy for the new anchor without animating.
        if let current { apply(current, animated: false) }
    }

    private var frameTimes: [Double] { (0..<Int(VisualizerSource.period * Self.fps)).map { Double($0) / Self.fps } }

    private func loop(_ keyPath: String, _ values: [Any], discrete: Bool = false) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values + [values[0]] // Close the loop.
        animation.duration = VisualizerSource.period
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        animation.calculationMode = discrete ? .discrete : .linear
        return animation
    }

    private func buildBars(_ w: CGFloat, _ h: CGFloat) {
        let count = min(32, max(4, Int(w / max(6, min(h * 0.3, 14)))))
        let slot = w / CGFloat(count), bar = max(1.5, slot * 0.62)
        let frames = frameTimes.map { source.levels(count: count, at: $0) }
        for i in 0..<count {
            let layer = CALayer()
            layer.backgroundColor = .black
            layer.cornerRadius = bar / 2
            layer.anchorPoint = CGPoint(x: 0.5, y: 0)
            layer.position = CGPoint(x: CGFloat(i) * slot + slot / 2, y: 0)
            let heights = frames.map { max(bar, h * (0.08 + 0.92 * $0[i])) }
            layer.bounds = CGRect(x: 0, y: 0, width: bar, height: heights[0])
            layer.add(loop("bounds.size.height", heights), forKey: "level")
            motion.addSublayer(layer)
        }
    }

    private func shape(_ scale: CGFloat, fill: CGColor? = nil, stroke: CGColor? = nil, width: CGFloat = 0) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.frame = motion.bounds
        layer.contentsScale = scale
        layer.fillColor = fill
        layer.strokeColor = stroke
        layer.lineWidth = width
        layer.lineCap = .round
        layer.lineJoin = .round
        motion.addSublayer(layer)
        return layer
    }

    private func buildWaveform(_ w: CGFloat, _ h: CGFloat, _ scale: CGFloat) {
        // A mirrored envelope through the band levels, filled softly with a crisp outline.
        let count = min(24, max(6, Int(w / max(8, h * 0.5))))
        let mid = h / 2
        let paths: [CGPath] = frameTimes.map { t in
            let points = source.levels(count: count, at: t).enumerated().map { i, level in
                CGPoint(x: w * CGFloat(i) / CGFloat(count - 1), y: mid * (0.06 + 0.94 * level))
            }
            let path = CGMutablePath()
            for sign in [-1.0, 1.0] {
                path.move(to: CGPoint(x: 0, y: mid))
                for (a, b) in zip(points, points.dropFirst()) {
                    path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: mid + sign * (a.y + b.y) / 2),
                                      control: CGPoint(x: (a.x + b.x) / 2, y: mid + sign * a.y))
                }
                path.addLine(to: CGPoint(x: w, y: mid))
            }
            return path
        }
        for layer in [shape(scale, fill: CGColor(gray: 0, alpha: 0.35)),
                      shape(scale, stroke: .black, width: max(1, h * 0.04))] {
            layer.path = paths[0]
            layer.add(loop("path", paths), forKey: "level")
        }
    }

    private func buildDots(_ w: CGFloat, _ h: CGFloat, _ scale: CGFloat) {
        // LED-style columns: a faint full grid, and a lit copy masked by a per-column height that steps by whole dots.
        let rows = max(3, min(8, Int(h / 5)))
        let d = min(h / CGFloat(rows) * 0.72, 7)
        let count = min(32, max(4, Int(w / (d * 1.7))))
        let slot = w / CGFloat(count), step = h / CGFloat(rows)
        let grid = CGMutablePath()
        for i in 0..<count {
            for r in 0..<rows {
                grid.addEllipse(in: CGRect(x: CGFloat(i) * slot + (slot - d) / 2, y: CGFloat(r) * step + (step - d) / 2, width: d, height: d))
            }
        }
        shape(scale, fill: CGColor(gray: 0, alpha: 0.18)).path = grid
        let lit = shape(scale, fill: .black)
        lit.path = grid
        let columns = CALayer()
        columns.frame = motion.bounds
        let frames = frameTimes.map { source.levels(count: count, at: $0) }
        for i in 0..<count {
            let column = CALayer()
            column.backgroundColor = .black
            column.anchorPoint = CGPoint(x: 0.5, y: 0)
            column.position = CGPoint(x: CGFloat(i) * slot + slot / 2, y: 0)
            let heights = frames.map { CGFloat(max(1, Int((0.12 + 0.88 * $0[i]) * Double(rows) + 0.5))) * step }
            column.bounds = CGRect(x: 0, y: 0, width: slot, height: heights[0])
            column.add(loop("bounds.size.height", heights, discrete: true), forKey: "level")
            columns.addSublayer(column)
        }
        lit.mask = columns
    }

    private func buildLines(_ w: CGFloat, _ h: CGFloat, _ scale: CGFloat) {
        // Three thin travelling sines that meet at the ends; their amplitude follows the overall level.
        let steps = max(16, Int(w / 3))
        for k in 0..<3 {
            let paths: [CGPath] = frameTimes.map { t in
                let level = source.levels(count: 3, at: t).reduce(0, +) / 3
                let amp = h * 0.42 * (0.08 + 0.92 * level)
                // Whole cycles per period keep the loop seamless.
                let phase = 2 * Double.pi * t / VisualizerSource.period * Double(13 + k * 4) + Double(k) * 2
                let path = CGMutablePath()
                for s in 0...steps {
                    let u = Double(s) / Double(steps)
                    let y = h / 2 + amp * CGFloat(sin(u * .pi) * sin(u * .pi * (2.2 + Double(k) * 0.9) + phase) * (1 - Double(k) * 0.25))
                    let point = CGPoint(x: w * CGFloat(u), y: y)
                    s == 0 ? path.move(to: point) : path.addLine(to: point)
                }
                return path
            }
            let layer = shape(scale, stroke: CGColor(gray: 0, alpha: 1 - CGFloat(k) * 0.28), width: max(1, h * (0.06 - CGFloat(k) * 0.012)))
            layer.path = paths[0]
            layer.add(loop("path", paths), forKey: "level")
        }
    }
}

/// Bottom-strip and background placements, layered between a widget's background and its content.
struct VisualizerBackdrop: View {
    let settings: VisualizerSettings
    let placement: VisualizerPlacement
    let store: SettingsStore
    let session: MusicSessionManager
    /// Height of the bottom strip at size 1×.
    let stripHeight: CGFloat
    var inset: CGFloat = 0

    var body: some View {
        if settings.enabled, placement != .inline {
            let s = store.settings
            let view = VisualizerView(style: settings.style, colors: s.visualizerColors(artwork: session.artworkColor),
                                      activity: PlaybackActivity(session.current), speed: s.visualizerSpeed)
            Group {
                if placement == .bottom {
                    view.frame(height: stripHeight * settings.size).opacity(0.85)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                } else {
                    view.opacity(0.3)
                }
            }
            .padding(.horizontal, inset)
            .padding(.bottom, placement == .bottom ? inset * 0.5 : 0)
            .allowsHitTesting(false)
        }
    }
}

/// The inline placement: a small block beside a title.
struct InlineVisualizer: View {
    let settings: VisualizerSettings
    let store: SettingsStore
    let session: MusicSessionManager
    /// Height at size 1×; width follows.
    let height: CGFloat
    /// Overrides the shared visualizer colors (the menu bar has its own).
    var colors: [Color]? = nil

    var body: some View {
        if settings.enabled {
            let s = store.settings
            VisualizerView(style: settings.style, colors: colors ?? s.visualizerColors(artwork: session.artworkColor),
                           activity: PlaybackActivity(session.current), speed: s.visualizerSpeed)
                .frame(width: height * settings.size * 1.6, height: height * settings.size)
                .allowsHitTesting(false)
        }
    }
}
