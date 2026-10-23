import Observation
import SwiftUI

/// How long metadata moves when it doesn't fit.
enum MarqueeStyle: String, Codable, CaseIterable {
    /// Scrolls to the end, pauses, fades back to the start, pauses.
    case pauseScroll
    /// Scrolls to the end and back, pausing at each end.
    case bounce
    /// An endless ticker: the text follows itself around.
    case loop
    /// The ticker with softly faded edges.
    case fadeLoop
}

enum MarqueeDirection: String, Codable, CaseIterable { case left, right }

/// The places that show title and artist lines.
enum MarqueeSurface { case dock, miniPlayer, desktopItem, menuBar, notch, notifications, lyrics }

struct MarqueeSettings: Codable, Equatable {
    /// Off by default: long titles truncate as they always have.
    var enabled = false
    var style = MarqueeStyle.pauseScroll
    var direction = MarqueeDirection.left
    /// Title and artist start, scroll and pause together (each moving its own distance in the same time).
    var synced = true
    /// Points per second.
    var speed = 30.0
    /// Before the first scroll after a song starts.
    var startDelay = 2.0
    /// At each end, for the pausing styles.
    var pause = 1.5
    // Where scrolling applies. The first five scrolled from the start; notifications and lyrics are newer and start off.
    var dock = true
    var miniPlayer = true
    var desktopItem = true
    var menuBar = true
    var notch = true
    var notifications = false
    var lyrics = false

    func applies(to surface: MarqueeSurface) -> Bool {
        switch surface {
        case .dock: return dock
        case .miniPlayer: return miniPlayer
        case .desktopItem: return desktopItem
        case .menuBar: return menuBar
        case .notch: return notch
        case .notifications: return notifications
        case .lyrics: return lyrics
        }
    }

    static let speedRange = 10.0...80.0
    static let delayRange = 0.0...6.0
    static let pauseRange = 0.5...5.0
}

/// Title and artist on one surface share a group, so synced scrolling can use the longest line's timing and every
/// line starts its cycle at the same moment.
@Observable
final class MarqueeGroup {
    private(set) var extents: [UUID: CGFloat] = [:]
    /// Changes whenever a line starts or stops overflowing or changes length.
    private(set) var generation = 0
    /// When the current shared cycle began (Core Animation time).
    private(set) var epoch = CACurrentMediaTime()

    var longest: CGFloat { extents.values.max() ?? 0 }

    func set(_ id: UUID, _ extent: CGFloat?) {
        guard extents[id] != extent else { return }
        extents[id] = extent
        generation += 1
        epoch = CACurrentMediaTime()
    }
}

/// One full cycle of a line's motion as keyframes: offsets and opacities at relative times, repeated forever.
struct MarqueePlan: Equatable {
    var offsets: [Double]
    var opacities: [Double]
    var keyTimes: [Double]
    var duration: Double

    static let fade = 0.25

    /// `extent`: how far this line travels; `timing`: the distance that sets the pace (the longest line when synced).
    static func make(_ s: MarqueeSettings, extent: Double, timing: Double) -> MarqueePlan {
        let rest = s.direction == .left ? 0 : -extent
        let end = s.direction == .left ? -extent : 0
        let d = max(timing, extent) / s.speed, p = s.pause, f = fade
        let times: [Double], offsets: [Double], opacities: [Double]
        switch s.style {
        case .loop, .fadeLoop:
            (times, offsets, opacities) = ([0, d], [rest, end], [1, 1])
        case .bounce:
            (times, offsets, opacities) = ([0, d, d + p, 2 * d + p, 2 * d + 2 * p], [rest, end, end, rest, rest], [1, 1, 1, 1, 1])
        case .pauseScroll:
            // Scroll, hold, fade out, jump back while invisible, fade in, hold.
            let t = d + p
            (times, offsets, opacities) = ([0, d, t, t + f, t + f + 0.001, t + 2 * f, t + 2 * f + p],
                                           [rest, end, end, end, rest, rest, rest], [1, 1, 1, 0, 0, 1, 1])
        }
        let total = times.last ?? 1
        return MarqueePlan(offsets: offsets, opacities: opacities, keyTimes: times.map { $0 / total }, duration: total)
    }
}

private struct MarqueeSettingsKey: EnvironmentKey { static let defaultValue: MarqueeSettings? = nil }
private struct MarqueeGroupKey: EnvironmentKey { static let defaultValue: MarqueeGroup? = nil }

extension EnvironmentValues {
    var marquee: MarqueeSettings? {
        get { self[MarqueeSettingsKey.self] }
        set { self[MarqueeSettingsKey.self] = newValue }
    }

    var marqueeGroup: MarqueeGroup? {
        get { self[MarqueeGroupKey.self] }
        set { self[MarqueeGroupKey.self] = newValue }
    }
}

private struct MarqueeScope: ViewModifier {
    let store: SettingsStore
    let surface: MarqueeSurface?
    @State private var group = MarqueeGroup()

    func body(content: Content) -> some View {
        let settings = store.settings.marquee
        content
            .environment(\.marquee, surface.map(settings.applies) ?? true ? settings : nil)
            .environment(\.marqueeGroup, group)
    }
}

extension View {
    /// Lets the `MarqueeText` inside scroll with the current settings when scrolling applies to `surface` (`nil`: the
    /// Settings preview, always); lines inside one scope sync with each other.
    func marqueeScope(_ store: SettingsStore, _ surface: MarqueeSurface?) -> some View {
        modifier(MarqueeScope(store: store, surface: surface))
    }
}

/// One line of metadata that scrolls when it doesn't fit, and otherwise is exactly the truncated `Text` it replaces:
/// that text stays in place (invisible while scrolling) and decides the size, so layouts never move. The scrolling
/// copy is drawn once and moved by a repeating Core Animation keyframe animation run by the render server: no work
/// per frame, pauses included. With scrolling off, Reduce Motion on, or no `marqueeScope` above it, it truncates.
struct MarqueeText: View {
    private let text: Text
    /// Identifies the content, to restart when the song changes.
    private let key: String

    init(_ string: String, font: Font) {
        text = Text(string).font(font)
        key = string
    }

    init(_ text: Text, key: String) {
        self.text = text
        self.key = key
    }

    @Environment(\.marquee) private var settings
    @Environment(\.marqueeGroup) private var group
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var colorScheme
    @State private var id = UUID()
    @State private var natural = CGSize.zero
    @State private var available: CGFloat = 0
    /// When this line's own cycle began, for independent scrolling.
    @State private var epoch = CACurrentMediaTime()

    static let gap: CGFloat = 32

    private var overflow: CGFloat { natural.width - available }
    private var scrolls: Bool { settings?.enabled == true && !reduceMotion && available > 0 && overflow > 1 }
    private var loops: Bool { settings?.style == .loop || settings?.style == .fadeLoop }
    /// How far this line travels in one pass.
    private var extent: CGFloat { loops ? natural.width + Self.gap : overflow }

    var body: some View {
        text.lineLimit(1)
            .opacity(scrolls ? 0 : 1)
            .overlay {
                if scrolls, let s = settings { strip(s).accessibilityHidden(true) }
            }
            .background {
                GeometryReader { box in
                    Color.clear
                        .onAppear { available = box.size.width }
                        .onChange(of: box.size.width) { _, width in available = width }
                }
            }
            .background(alignment: .leading) {
                // The full size, measured without affecting layout.
                text.fixedSize().hidden()
                    .background(GeometryReader { full in
                        Color.clear
                            .onAppear { natural = full.size }
                            .onChange(of: full.size) { _, size in natural = size }
                    })
            }
            .onChange(of: scrolls ? extent : nil, initial: true) { _, extent in group?.set(id, extent) }
            .onChange(of: key) { epoch = CACurrentMediaTime() }
            .onDisappear { group?.set(id, nil) }
    }

    private func strip(_ s: MarqueeSettings) -> some View {
        let synced = s.synced && group != nil
        let plan = MarqueePlan.make(s, extent: extent, timing: synced ? group?.longest ?? extent : extent)
        let content = HStack(spacing: Self.gap) {
            text.fixedSize()
            if loops { text.fixedSize() }
        }
        .environment(\.self, environment)
        // A soft edge where the text is cut, instead of slicing a letter; wide for the faded ticker.
        let fade = min(s.style == .fadeLoop ? available * 0.12 : 6, available / 4)
        let size = CGSize(width: loops ? natural.width * 2 + Self.gap : natural.width, height: natural.height)
        return MarqueeLayer(content: AnyView(content), contentSize: size, plan: plan,
                            begin: (synced ? group?.epoch ?? epoch : epoch) + s.startDelay, fade: fade,
                            renderKey: "\(key)|\(size)|\(scale)|\(colorScheme)|\(loops)", scale: scale)
    }
}

/// Draws the scrolling copy once into an image on a plain layer it owns and plays the plan on that layer with a
/// repeating Core Animation animation, run by the render server.
private struct MarqueeLayer: NSViewRepresentable {
    let content: AnyView
    let contentSize: CGSize
    let plan: MarqueePlan
    let begin: CFTimeInterval
    let fade: CGFloat
    /// Changes when the drawing must be redone (text, size, appearance).
    let renderKey: String
    let scale: CGFloat

    func makeNSView(context: Context) -> MarqueeLayerView { MarqueeLayerView() }
    func updateNSView(_ view: MarqueeLayerView, context: Context) { view.update(self) }

    final class MarqueeLayerView: NSView {
        private let strip = CALayer()
        private let mask = CAGradientLayer()
        private var running: (plan: MarqueePlan, begin: CFTimeInterval)?
        private var rendered: String?
        private var contentSize = CGSize.zero
        private var fade: CGFloat = 0

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            layer?.mask = mask
            strip.anchorPoint = .zero
            strip.contentsGravity = .bottomLeft
            layer?.addSublayer(strip)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil } // Clicks reach whatever is underneath.

        func update(_ marquee: MarqueeLayer) {
            contentSize = marquee.contentSize
            fade = marquee.fade
            if rendered != marquee.renderKey {
                rendered = marquee.renderKey
                let renderer = ImageRenderer(content: marquee.content.frame(width: ceil(contentSize.width), height: ceil(contentSize.height)))
                renderer.scale = marquee.scale
                strip.contents = renderer.cgImage
                strip.contentsScale = marquee.scale
            }
            needsLayout = true
            guard running?.plan != marquee.plan || running?.begin != marquee.begin else { return }
            running = (marquee.plan, marquee.begin)
            play()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { play() } // Animations are tied to the layer's time in its window.
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            strip.frame = CGRect(x: 0, y: ((bounds.height - contentSize.height) / 2).rounded(),
                                 width: ceil(contentSize.width), height: ceil(contentSize.height))
            mask.frame = bounds
            let edge = bounds.width > 0 ? Double(fade / bounds.width) : 0
            mask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
            mask.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
            CATransaction.commit()
        }

        private func play() {
            strip.removeAllAnimations()
            guard let running, window != nil else { return }
            func keyframes(_ path: String, _ values: [Double]) -> CAKeyframeAnimation {
                let animation = CAKeyframeAnimation(keyPath: path)
                animation.values = values
                animation.keyTimes = running.plan.keyTimes.map { NSNumber(value: $0) }
                animation.calculationMode = .linear
                return animation
            }
            let group = CAAnimationGroup()
            group.animations = [keyframes("position.x", running.plan.offsets), keyframes("opacity", running.plan.opacities)]
            group.duration = running.plan.duration
            group.repeatCount = .infinity
            // Shared start (Core Animation time); before the start delay ends the first keyframe (at rest) shows.
            group.beginTime = strip.convertTime(running.begin, from: nil)
            group.fillMode = .backwards
            group.isRemovedOnCompletion = false
            strip.add(group, forKey: "marquee")
        }
    }
}
