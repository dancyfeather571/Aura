import AppKit
import SwiftUI

extension MiniPlayerLayout {
    var disc: DockTileStyle? {
        switch self {
        case .cd, .spinningCD: return .cd
        case .vinyl, .spinningVinyl: return .vinyl
        default: return nil
        }
    }

    var spins: Bool { self == .spinningCD || self == .spinningVinyl }
    /// Layouts where title and artist can be hidden; the others are built around the text, or (Minimal) have none.
    var hasOptionalText: Bool { self == .square || self == .rounded || disc != nil }
    var hasProgress: Bool { self == .horizontal || self == .vertical || self == .simple }
    /// Square is edge-to-edge artwork with no card behind it.
    var hasBackground: Bool { self != .square }
    /// Rounded has its own concentric radius.
    var usesCornerRadius: Bool { self != .rounded }
}

extension MiniPlayerBackground {
    /// Backgrounds drawn from the artwork are dark whatever the theme, so text on them uses the dark appearance.
    /// Transparent sits on an unknown desktop: light text with a shadow, like the Square layout's overlay text.
    var isDark: Bool { self == .artwork || self == .gradientBlur || self == .transparent }
}

/// Every layout derives its geometry from `artworkSize`, so the Size slider and the resize grip work for all of them,
/// and the window controller and the view agree on the size.
struct MiniPlayerMetrics {
    static let progressHeight: CGFloat = 16

    let size: CGSize
    let pad: CGFloat
    /// Artwork (or disc) side.
    let art: CGFloat
    let type: Typography
    let controls: CGFloat
    /// Card corner radius.
    let radius: CGFloat

    init(_ st: Settings) {
        let s = st.artworkSize
        let user = st.artwork.cornerRadius
        let showsControls = st.controlsMode != .never
        let progress = st.miniShowProgress ? Self.progressHeight + 4 : 0
        switch st.miniLayout {
        case .square:
            type = Typography(st, side: s); pad = 0; art = s; controls = 0; radius = min(user, s / 2)
            size = CGSize(width: s, height: s + (st.textPlacement == .below ? type.belowHeight : 0))
        case .rounded, .cd, .spinningCD, .vinyl, .spinningVinyl:
            type = Typography(st, side: s); pad = (s * 0.06).rounded(); art = s - pad * 2
            controls = min(max(s * 0.15, 24), 60)
            radius = st.miniLayout == .rounded ? (art * 0.18 + pad).rounded() : min(user, s / 2)
            // A disc image keeps a transparent margin (icon grid), so its caption tucks up into it.
            let text = st.textPlacement == .hidden ? 0 : type.belowHeight - (st.miniLayout.disc != nil ? art * 0.08 : 0)
            size = CGSize(width: s, height: (pad * 2 + art + text).rounded())
        case .horizontal:
            let h = max(s * 0.42, 72).rounded()
            type = Typography(st, side: h * 2.3); pad = (h * 0.12).rounded(); art = h - pad * 2
            controls = min(max(h * 0.32, 22), 44); radius = min(user, h / 2)
            size = CGSize(width: (s * 1.55).rounded(), height: h)
        case .horizontalSlim:
            let h = max(s * 0.2, 36).rounded()
            type = Typography(st, side: h * 3.2); pad = (h * 0.14).rounded(); art = h - pad * 2
            controls = min(max(h * 0.62, 18), 40); radius = min(user, h / 2)
            size = CGSize(width: (s * 1.6).rounded(), height: h)
        case .vertical:
            type = Typography(st, side: s); pad = (s * 0.07).rounded(); art = s - pad * 2
            controls = min(max(s * 0.17, 26), 60); radius = min(user, s / 2)
            size = CGSize(width: s, height: (pad + art + pad * 0.8 + type.textHeight + progress
                                             + (showsControls ? 4 + controls : 0) + pad * 0.6).rounded())
        case .minimal:
            let h = max(s * 0.22, 40).rounded()
            type = Typography(st, side: s); pad = (h * 0.14).rounded(); art = h - pad * 2
            controls = min(max(h * 0.5, 18), 44); radius = min(user, h / 2)
            // Each secondary button adds its 0.8 diameter plus 0.1 spacing, so Minimal grows instead of crowding them.
            let extra = CGFloat(st.secondary(st.secondaryInMiniPlayer).placed.count) * controls * 0.9
            size = CGSize(width: showsControls ? (h + Self.controlsWidth(controls) + extra + pad).rounded() : h, height: h)
        case .simple:
            type = Typography(st, side: s); pad = (s * 0.07).rounded(); art = 0
            controls = min(max(s * 0.12, 20), 40); radius = min(user, s / 2)
            size = CGSize(width: (s * 1.25).rounded(),
                          height: (pad * 2 + type.textHeight + progress + (showsControls ? 6 + controls : 0)).rounded())
        }
    }

    /// Width of `TransportControls` at `size` with spacing `size * 0.1`.
    static func controlsWidth(_ size: CGFloat) -> CGFloat { size * (0.8 + 1.15 + 0.8 + 0.2) }
}

// MARK: - View

struct MiniPlayerView: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let ui: WidgetUIState
    let actions: WidgetActions
    let margin: CGFloat
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let s = store.settings
        Group {
            if s.miniLayout == .square {
                ArtworkWidgetView(session: session, store: store, ui: ui, actions: actions, margin: margin)
            } else {
                card(s, MiniPlayerMetrics(s))
            }
        }
        .marqueeScope(store, .miniPlayer)
    }

    private func card(_ s: Settings, _ m: MiniPlayerMetrics) -> some View {
        let shape = RoundedRectangle(cornerRadius: m.radius, style: .continuous)
        let transparent = s.miniBackground == .transparent
        let glow = s.artworkGlow ? session.artworkColor.map { Color(nsColor: $0) } : nil
        return layout(s, m)
            .shadow(color: .black.opacity(transparent ? 0.6 : 0), radius: 2)
            .frame(width: m.size.width, height: m.size.height)
            .background {
                ZStack {
                    MiniPlayerBackgroundView(style: s.miniBackground, radius: m.radius, session: session).allowsHitTesting(false)
                    VisualizerBackdrop(settings: s.miniVisualizer, placement: inlinePlacement(s), store: store, session: session,
                                       stripHeight: max(14, m.size.height * 0.16), inset: m.radius * 0.5)
                }
            }
            .clipShape(shape)
            .environment(\.colorScheme, s.miniBackground.isDark ? .dark : colorScheme)
            .overlay(alignment: .bottomTrailing) {
                if ui.hovering && !s.artwork.locked {
                    ResizeGrip(actions: actions).frame(width: 14, height: 14).padding(3).transition(.opacity)
                }
            }
            .shadow(color: transparent ? .clear : glow?.opacity(0.7) ?? .black.opacity(0.3), radius: glow == nil ? 10 : 18, y: glow == nil ? 4 : 0)
            .overlay(alignment: .bottom) { if s.lyricsInMiniPlayer { LyricCaption(session: session, width: m.size.width) } }
            .background {
                ZStack {
                    // The window server passes clicks through fully transparent pixels; this keeps Transparent draggable.
                    // Not hit-testable itself: SwiftUI would take the click and the drag layer above would never see it.
                    shape.fill(.black.opacity(0.01)).allowsHitTesting(false)
                    InteractionLayer(ui: ui, actions: actions)
                }
            }
            .padding(margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(s.animation(), value: ui.hovering)
            .animation(s.animation(0.35), value: session.current?.artworkKey)
    }

    @ViewBuilder
    private func layout(_ s: Settings, _ m: MiniPlayerMetrics) -> some View {
        switch s.miniLayout {
        case .square: EmptyView()
        case .rounded: stacked(s, m) { artwork(m.art, radius: m.art * 0.18).overlay { hoverControls(s, m, radius: m.art * 0.18) } }
        case .cd, .spinningCD, .vinyl, .spinningVinyl: stacked(s, m, tuck: m.art * 0.08) { disc(s, m) }
        case .horizontal: horizontal(s, m)
        case .horizontalSlim: slim(s, m)
        case .vertical: vertical(s, m)
        case .minimal: minimal(s, m)
        case .simple: simple(s, m)
        }
    }

    // MARK: Layouts

    /// Artwork or disc on top, centered caption below.
    private func stacked<Top: View>(_ s: Settings, _ m: MiniPlayerMetrics, tuck: CGFloat = 0, @ViewBuilder top: () -> Top) -> some View {
        VStack(spacing: 0) {
            top().frame(width: m.art, height: m.art)
            if s.textPlacement != .hidden {
                caption(m, alignment: .center)
                    .padding(.top, Typography.belowSpacing)
                    .frame(width: m.art, height: m.type.belowHeight - tuck, alignment: .top)
                    .padding(.top, -tuck)
            }
        }
        .padding(m.pad)
    }

    private func disc(_ s: Settings, _ m: MiniPlayerMetrics) -> some View {
        let art = session.artwork(side: m.art, scale: 2)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        return ZStack {
            DiscView(style: s.miniLayout.disc ?? .cd, artwork: art, artworkKey: session.current?.artworkKey, side: m.art,
                     spins: s.miniLayout.spins, timeline: SpinClock.shared.timeline,
                     label: CGFloat(s.miniVinylLabel))
                .allowsHitTesting(false)
            if showsControls(s) {
                TransportControls(session: session, size: m.controls, accent: s.miniAccentColor, spacing: m.controls * 0.1,
                                  style: s.artworkControlStyle, plain: true, secondary: s.secondary(s.secondaryInMiniPlayer),
                                  maxWidth: m.art * 0.78 - m.controls * 0.5) // Inside the visible disc.
                    .padding(.horizontal, m.controls * 0.25)
                    .background(.regularMaterial, in: Capsule())
                    .environment(\.colorScheme, .dark)
                    .transition(.opacity)
            }
        }
    }

    private func horizontal(_ s: Settings, _ m: MiniPlayerMetrics) -> some View {
        HStack(spacing: m.pad) {
            artwork(m.art, radius: max(4, m.radius - m.pad))
            VStack(alignment: .leading, spacing: 0) {
                caption(m, alignment: .leading, visualizer: s)
                Spacer(minLength: 0)
                if s.miniShowProgress, let current = session.current {
                    ProgressBar(snapshot: current, accent: s.miniAccentColor).frame(height: MiniPlayerMetrics.progressHeight)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            controls(s, m)
        }
        .padding(m.pad)
    }

    private func slim(_ s: Settings, _ m: MiniPlayerMetrics) -> some View {
        let current = session.current
        return HStack(spacing: m.pad) {
            artwork(m.art, radius: max(3, min(m.radius, m.art / 2) - m.pad / 2))
            let title = current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing"
            let artist = current.map { $0.artist ?? $0.appName } ?? "Auralis"
            MarqueeText(Text(title).font(m.type.title) + Text("  " + artist).font(m.type.artist).foregroundColor(.secondary),
                        key: title + artist)
                .frame(maxWidth: .infinity, alignment: .leading)
                .allowsHitTesting(false)
            if inlinePlacement(s) == .inline {
                InlineVisualizer(settings: s.miniVisualizer, store: store, session: session, height: m.art * 0.5)
            }
            controls(s, m)
        }
        .padding(.vertical, m.pad)
        .padding(.leading, m.pad)
        .padding(.trailing, m.pad + 2)
    }

    private func vertical(_ s: Settings, _ m: MiniPlayerMetrics) -> some View {
        VStack(spacing: 0) {
            artwork(m.art, radius: max(4, m.radius - m.pad))
            caption(m, alignment: .leading, visualizer: s)
                .frame(width: m.art, height: m.type.textHeight, alignment: .leading)
                .padding(.top, m.pad * 0.8)
                .allowsHitTesting(false)
            if s.miniShowProgress {
                Group {
                    if let current = session.current { ProgressBar(snapshot: current, accent: s.miniAccentColor) } else { Color.clear }
                }
                .frame(width: m.art, height: MiniPlayerMetrics.progressHeight)
                .padding(.top, 4)
                .allowsHitTesting(false)
            }
            if s.controlsMode != .never {
                controls(s, m).frame(height: m.controls).padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, m.pad)
    }

    private func minimal(_ s: Settings, _ m: MiniPlayerMetrics) -> some View {
        HStack(spacing: 0) {
            artwork(m.art, radius: max(3, min(m.radius, m.art / 2) - m.pad / 2)).padding(m.pad)
            if s.controlsMode != .never {
                controls(s, m).padding(.trailing, m.pad)
            }
        }
    }

    private func simple(_ s: Settings, _ m: MiniPlayerMetrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            caption(m, alignment: .leading, visualizer: s).frame(height: m.type.textHeight, alignment: .leading).allowsHitTesting(false)
            if s.miniShowProgress {
                Group {
                    if let current = session.current { ProgressBar(snapshot: current, accent: s.miniAccentColor, times: false) } else { Color.clear }
                }
                .frame(height: MiniPlayerMetrics.progressHeight)
                .padding(.top, 4)
                .allowsHitTesting(false)
            }
            if s.controlsMode != .never {
                controls(s, m).frame(height: m.controls).padding(.top, 6)
            }
        }
        .padding(m.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Parts

    private func showsControls(_ s: Settings) -> Bool {
        session.current != nil && (s.controlsMode == .always || (s.controlsMode == .hover && ui.hovering))
    }

    /// In-layout controls: always laid out (so the size doesn't jump), shown per the Playback controls setting.
    @ViewBuilder
    private func controls(_ s: Settings, _ m: MiniPlayerMetrics) -> some View {
        if s.controlsMode != .never {
            TransportControls(session: session, size: m.controls, accent: s.miniAccentColor, spacing: m.controls * 0.1,
                              style: s.artworkControlStyle, plain: true, secondary: s.secondary(s.secondaryInMiniPlayer),
                              maxWidth: controlsBudget(s, m))
                .opacity(showsControls(s) ? 1 : 0)
                .allowsHitTesting(showsControls(s))
        }
    }

    /// Beside the title (Horizontal, Slim) the controls may take a bit over half of what the artwork leaves, so
    /// the title stays readable. Stacked layouts give them the full width. Minimal is sized to fit them.
    private func controlsBudget(_ s: Settings, _ m: MiniPlayerMetrics) -> CGFloat? {
        switch s.miniLayout {
        case .horizontal, .horizontalSlim: return (m.size.width - m.art - m.pad * 3) * 0.6
        case .vertical: return m.art
        case .simple: return m.size.width - m.pad * 2
        default: return nil
        }
    }

    /// Hover controls and progress over artwork, as in the Square layout.
    @ViewBuilder
    private func hoverControls(_ s: Settings, _ m: MiniPlayerMetrics, radius: CGFloat) -> some View {
        ZStack {
            if showsControls(s) {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.black.opacity(0.18)).allowsHitTesting(false)
                TransportControls(session: session, size: m.controls, accent: s.miniAccentColor, style: s.artworkControlStyle,
                                  secondary: s.secondary(s.secondaryInMiniPlayer), maxWidth: m.art - 16)
            }
            if ui.hovering, s.controlsMode != .never, let current = session.current {
                VStack {
                    Spacer()
                    ProgressLine(snapshot: current, accent: s.miniAccentColor).padding(.horizontal, 10).padding(.bottom, 8)
                }
                .allowsHitTesting(false)
            }
        }
        .transition(.opacity)
    }

    private func inlinePlacement(_ s: Settings) -> VisualizerPlacement {
        s.miniVisualizer.placement(inlineSupported: s.miniLayout.supportsInlineVisualizer)
    }

    /// Title and artist; with `visualizer`, an inline visualizer sits at the trailing edge when that placement is chosen.
    private func caption(_ m: MiniPlayerMetrics, alignment: HorizontalAlignment, visualizer s: Settings? = nil) -> some View {
        let current = session.current
        return HStack(spacing: 6) {
            VStack(alignment: alignment, spacing: 1) {
                MarqueeText(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing", font: m.type.title)
                MarqueeText(current.map { $0.artist ?? $0.appName } ?? "Auralis", font: m.type.artist).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(alignment == .center ? .center : .leading)
            if let s, inlinePlacement(s) == .inline {
                Spacer(minLength: 0)
                InlineVisualizer(settings: s.miniVisualizer, store: store, session: session, height: m.type.titleSize * 1.4)
            }
        }
        .allowsHitTesting(false)
    }

    private func artwork(_ side: CGFloat, radius: CGFloat) -> some View {
        ZStack {
            if let image = session.artwork(side: side, scale: displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .id(session.current?.artworkKey)
                    .transition(.opacity)
            } else {
                Rectangle().fill(.primary.opacity(0.1))
                Image(systemName: "music.note").font(.system(size: side * 0.36, weight: .light)).foregroundStyle(.secondary)
            }
            if store.settings.animatedArtworkMini { MotionCover(session: session, shape: .square, pixels: side * displayScale) }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .allowsHitTesting(false)
    }
}

/// Elapsed / remaining around a thin bar. Ticks once a second while playing, not at all while paused.
struct ProgressBar: View {
    let snapshot: PlaybackSnapshot
    let accent: Color
    var times = true
    /// The elapsed and remaining times' size: 10 in widgets, larger fullscreen so they read beside large type.
    var timeSize: CGFloat = 10

    /// Time labels beside a title `title` points tall, within readable bounds.
    static func timeSize(title: CGFloat) -> CGFloat { min(max((title * 0.45).rounded(), 11), 16) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: snapshot.isPlaying ? 1 : 3600)) { context in
            let position = snapshot.position(at: context.date) ?? 0
            let duration = snapshot.duration ?? 0
            HStack(spacing: 6) {
                if times, duration > 0 { Text(Self.format(position)) }
                GeometryReader { proxy in
                    Capsule().fill(.primary.opacity(0.15))
                        .overlay(alignment: .leading) {
                            Capsule().fill(accent).frame(width: duration > 0 ? proxy.size.width * min(1, position / duration) : 0)
                        }
                }
                .frame(height: 3)
                if times, duration > 0 { Text("-" + Self.format(max(0, duration - position))) }
            }
            .font(.system(size: timeSize, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    static func format(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
}

struct MiniPlayerBackgroundView: View {
    let style: MiniPlayerBackground
    let radius: CGFloat
    let session: MusicSessionManager

    var body: some View {
        switch style {
        case .artwork:
            ZStack {
                BackdropView(style: .material, cornerRadius: radius)
                // A small copy is enough under a heavy blur, and cheap to blur.
                if let image = session.artwork(side: 64, scale: 1) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                        .blur(radius: 18).scaleEffect(1.4)
                        .id(session.current?.artworkKey)
                        .transition(.opacity)
                }
                Color.black.opacity(0.3)
            }
        case .frosted: BackdropView(style: .material, cornerRadius: radius)
        case .liquidGlass: BackdropView(style: .glass, cornerRadius: radius)
        case .gradientBlur:
            let base = session.artworkColor ?? SystemAccent.shared.color
            ZStack {
                BackdropView(style: .material, cornerRadius: radius)
                LinearGradient(colors: [Color(nsColor: base).opacity(0.85),
                                        Color(nsColor: base.blended(withFraction: 0.6, of: .black) ?? base).opacity(0.9)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        case .solid: Color(nsColor: .windowBackgroundColor).opacity(0.96)
        case .transparent: Color.clear
        }
    }
}

/// A CD or vinyl from `DockTileRenderer`, spun by Core Animation: the render server turns the printed layer, so a
/// spinning disc costs Auralis no CPU per frame. Pausing freezes the layer at its current angle.
struct DiscView: NSViewRepresentable {
    let style: DockTileStyle
    let artwork: CGImage?
    let artworkKey: String?
    let side: CGFloat
    /// The layout spins (Spinning CD / Spinning Vinyl): follow the shared clock. Otherwise the disc stands still.
    let spins: Bool
    let timeline: SpinClock.Timeline
    /// Vinyl label diameter as a fraction of the record's.
    var label = DockTileRenderer.defaultVinylLabel

    func makeNSView(context: Context) -> DiscLayerView { DiscLayerView() }
    func updateNSView(_ view: DiscLayerView, context: Context) { view.update(self) }

    final class DiscLayerView: NSView {
        private let under = CALayer(), print = CALayer(), over = CALayer()
        private var renderedKey: String?
        /// The rotation asked for, and the one currently on the layer.
        private var wanted: SpinClock.Timeline?
        private var applied: SpinClock.Timeline??

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for layer in [under, print, over] {
                layer.contentsGravity = .resize
                layer.minificationFilter = .trilinear
                self.layer?.addSublayer(layer)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil } // Clicks reach the drag layer underneath.

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Rotation is about the layer's center: set bounds and position, not frame, so it stays valid while spinning.
            for layer in [under, print, over] {
                layer.bounds = bounds
                layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            }
            CATransaction.commit()
        }

        func update(_ disc: DiscView) {
            // 2× covers Retina; Core Animation's trilinear filter scales it down on 1× displays.
            let pixels = Int((disc.side * 2).rounded())
            let key = "\(disc.style.rawValue)|\(disc.artworkKey ?? "-")|\(disc.artwork != nil)|\(pixels)|\(disc.label)"
            if key != renderedKey, let parts = DockTileRenderer.discParts(disc.style, artwork: disc.artwork, pixels: pixels, label: disc.label) {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                under.contents = parts.under
                print.contents = parts.print
                over.contents = parts.over
                CATransaction.commit()
                renderedKey = key
            }
            wanted = disc.spins ? disc.timeline : nil
            applySpin()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Shown again or moved to another display: pick the shared angle up again rather than trusting old state.
            applied = .none
            applySpin()
        }

        /// Puts the shared timeline on the printed layer: a repeating Core Animation turn whose start is placed so its
        /// angle equals the clock's at every moment (the render server keeps it going, no timer); frozen at the
        /// clock's angle while paused; upright for discs that don't spin.
        private func applySpin() {
            guard window != nil, applied != .some(wanted) else { return }
            applied = .some(wanted)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            print.removeAnimation(forKey: "spin")
            if let t = wanted {
                print.transform = CATransform3DMakeRotation(-2 * .pi * t.turns, 0, 0, 1) // Clockwise.
                if t.running {
                    print.transform = CATransform3DIdentity
                    let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                    spin.fromValue = 0
                    spin.toValue = -2 * Double.pi
                    spin.duration = t.period
                    spin.repeatCount = .infinity
                    // A turn that started `turns` of a period before the anchor is exactly at the clock's angle now.
                    spin.beginTime = print.convertTime(t.anchor - t.turns * t.period, from: nil)
                    spin.isRemovedOnCompletion = false
                    print.add(spin, forKey: "spin")
                }
            } else {
                print.transform = CATransform3DIdentity
            }
            CATransaction.commit()
        }
    }
}
