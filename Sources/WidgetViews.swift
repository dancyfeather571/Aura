import AppKit
import SwiftUI

// MARK: - Shared styling

struct Typography {
    let titleSize: CGFloat
    let artistSize: CGFloat
    let design: Font.Design
    let titleWeight: Font.Weight

    init(_ settings: Settings, side: CGFloat) {
        titleSize = min(max(side * 0.058, 12), 22)
        artistSize = (titleSize * 0.84).rounded()
        titleWeight = settings.boldTitles ? .semibold : .regular
        switch settings.fontStyle {
        case .standard: design = .default
        case .rounded: design = .rounded
        case .serif: design = .serif
        case .monospaced: design = .monospaced
        }
    }

    var title: Font { .system(size: titleSize, weight: titleWeight, design: design) }
    var artist: Font { .system(size: artistSize, weight: .regular, design: design) }
    static let belowSpacing: CGFloat = 8
    var textHeight: CGFloat { (titleSize + artistSize) * 1.3 }
    var belowHeight: CGFloat { Self.belowSpacing + textHeight + 2 }
}

extension Settings {
    var customAccentColor: Color { Color(nsColor: NSColor(hex: accentHex) ?? .systemPurple) }
    var accentColor: Color { useSystemAccent ? Color(nsColor: SystemAccent.shared.color) : customAccentColor }
    /// The Mini Player follows the macOS accent color as a desktop widget matching the system.
    var miniAccentColor: Color { miniUsesSystemLook ? Color(nsColor: SystemAccent.shared.color) : accentColor }
    func animation(_ base: Double = 0.22) -> Animation { .easeInOut(duration: base / max(0.25, animationSpeed)) }
}

/// The macOS accent color, re-read when the user changes it so widgets observing it redraw.
@Observable
final class SystemAccent {
    static let shared = SystemAccent()
    private(set) var color = SystemAccent.resolved()

    private init() {
        NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.color = SystemAccent.resolved()
        }
    }

    /// `controlAccentColor` is dynamic; resolve it so a change produces a new value.
    private static func resolved() -> NSColor { NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor }
}

extension ControlStyle {
    func symbol(_ base: String) -> String {
        switch self {
        case .standard, .bold: return "\(base).fill"
        case .minimal: return base
        case .rounded: return "\(base).circle"
        case .filled: return "\(base).circle.fill"
        }
    }

    var weight: Font.Weight {
        switch self {
        case .standard: return .semibold
        case .minimal: return .light
        case .bold: return .heavy
        case .rounded, .filled: return .regular
        }
    }

    /// Glyph size relative to the button. Circled symbols draw their own outline, so they fill the button.
    var glyphScale: CGFloat {
        switch self {
        case .standard: return 0.42
        case .minimal: return 0.4
        case .bold: return 0.48
        case .rounded, .filled: return 0.82
        }
    }
}

extension MusicSessionManager {
    /// Current artwork pre-scaled to `side` points at the window's backing `scale`. `displayScale` changes when
    /// a widget moves between Retina and non-Retina displays, which re-renders at the new pixel size.
    func artwork(side: CGFloat, scale: CGFloat) -> NSImage? {
        guard let artwork, let key = current?.artworkKey else { return artwork }
        return ArtworkManager.shared.image(artwork, key: key, pixels: Int((side * scale).rounded()))
    }
}

// MARK: - AppKit bridges

/// Sits behind widget content: drags the window, tracks hover even when Auralis is inactive, and shows the context menu.
struct InteractionLayer: NSViewRepresentable {
    let ui: WidgetUIState
    let actions: WidgetActions

    func makeNSView(context: Context) -> InteractionView { InteractionView() }

    func updateNSView(_ view: InteractionView, context: Context) {
        view.ui = ui
        view.actions = actions
    }

    final class InteractionView: NSView {
        var ui: WidgetUIState?
        var actions = WidgetActions()

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard ui?.locked == false else { return }
            window?.performDrag(with: event)
        }

        override func menu(for event: NSEvent) -> NSMenu? { actions.menu() }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { ui?.hovering = true }
        override func mouseExited(with event: NSEvent) { ui?.hovering = false }
    }
}

struct ResizeGrip: NSViewRepresentable {
    let actions: WidgetActions

    func makeNSView(context: Context) -> GripView {
        let view = GripView()
        view.setAccessibilityElement(false)
        return view
    }
    func updateNSView(_ view: GripView, context: Context) { view.actions = actions }

    final class GripView: NSView {
        var actions = WidgetActions()
        private var start = NSPoint.zero

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            start = NSEvent.mouseLocation
            actions.beginResize()
        }

        override func mouseDragged(with event: NSEvent) {
            let p = NSEvent.mouseLocation
            actions.resize(CGSize(width: p.x - start.x, height: start.y - p.y))
        }

        override func resetCursorRects() {
            if #available(macOS 15.0, *) {
                addCursorRect(bounds, cursor: .frameResize(position: .bottomRight, directions: .all))
            } else {
                addCursorRect(bounds, cursor: .crosshair)
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath()
            for inset in [4.0, 8.0] {
                path.move(to: NSPoint(x: bounds.maxX - 3, y: inset - 1))
                path.line(to: NSPoint(x: bounds.maxX - inset - 1, y: 3))
            }
            path.lineWidth = 1.5
            path.lineCapStyle = .round
            NSColor.white.withAlphaComponent(0.8).setStroke()
            path.stroke()
        }
    }
}

/// Behind-window blur. `glass` uses Liquid Glass on macOS 26+, falling back to a HUD material.
struct BackdropView: NSViewRepresentable {
    let style: BackgroundStyle
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSView { PassthroughView() }

    /// Purely visual: lets clicks reach the InteractionLayer underneath.
    final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// Reduce Transparency: an opaque window-colored surface in the view's light or dark scheme.
    final class SolidView: NSView {
        var cornerRadius: CGFloat = 0
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            layer?.cornerRadius = cornerRadius
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
        }
    }

    func updateNSView(_ container: NSView, context: Context) {
        let effect: NSView
        if context.environment.accessibilityReduceTransparency {
            let solid = (container.subviews.first as? SolidView) ?? SolidView()
            solid.wantsLayer = true
            solid.cornerRadius = cornerRadius
            solid.appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)
            solid.needsDisplay = true
            effect = solid
        } else if style == .glass, #available(macOS 26.0, *) {
            let glass = (container.subviews.first as? NSGlassEffectView) ?? NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            effect = glass
        } else {
            let visual = (container.subviews.first as? NSVisualEffectView) ?? NSVisualEffectView()
            visual.material = .hudWindow
            visual.blendingMode = .behindWindow
            visual.state = .active
            visual.wantsLayer = true
            visual.layer?.cornerRadius = cornerRadius
            visual.layer?.masksToBounds = true
            effect = visual
        }
        if container.subviews.first !== effect {
            container.subviews.forEach { $0.removeFromSuperview() }
            effect.frame = container.bounds
            effect.autoresizingMask = [.width, .height]
            container.addSubview(effect)
        }
    }
}

// MARK: - Controls

struct TransportControls: View {
    let session: MusicSessionManager
    let size: CGFloat
    var accent: Color? = nil
    var spacing: CGFloat? = nil
    var style = ControlStyle.standard
    /// Plain symbols for adaptive backgrounds (Dock companion) instead of dark circles over artwork.
    var plain = false
    /// Equal-size buttons with larger glyphs, for the menu bar.
    var compact = false

    /// Optional buttons either side.
    var secondary = SecondaryButtons()
    /// Width the row may take. A row that's wider is scaled down as a whole, so every button stays visible
    /// at any widget size instead of some disappearing.
    var maxWidth: CGFloat? = nil

    /// Every button has a fixed diameter, so the row's width is known exactly.
    var width: CGFloat {
        let n = CGFloat(secondary.placed.count)
        let transport = size * (compact ? 3 : 0.8 + 1.15 + 0.8)
        return transport + n * size * (compact ? 1 : 0.8) + (n + 2) * (spacing ?? size * 0.35)
    }

    var body: some View {
        let scale = maxWidth.map { min(1, $0 / width) } ?? 1
        let size = self.size * scale, spacing = (self.spacing ?? self.size * 0.35) * scale
        let commands = session.current?.commands ?? []
        let playing = session.current?.isPlaying ?? false
        let side = size * (compact ? 1 : 0.8)
        HStack(spacing: spacing) {
            ForEach(secondary.left) { SecondaryButton(action: $0, session: session, diameter: side, accent: accent, plain: plain, style: style) }
            button("backward", .previous, enabled: commands.contains(.previous), diameter: size * (compact ? 1 : 0.8))
            button(playing ? "pause" : "play", .togglePlayPause, enabled: commands.contains(.togglePlayPause),
                   diameter: size * (compact ? 1 : 1.15), prominent: true)
            button("forward", .next, enabled: commands.contains(.next), diameter: size * (compact ? 1 : 0.8))
            ForEach(secondary.right) { SecondaryButton(action: $0, session: session, diameter: side, accent: accent, plain: plain, style: style) }
        }
    }

    private func button(_ symbol: String, _ command: PlaybackCommand, enabled: Bool, diameter: CGFloat, prominent: Bool = false) -> some View {
        let label = command == .togglePlayPause ? (session.current?.isPlaying == true ? "Pause" : "Play") : command == .next ? "Next" : "Previous"
        return ControlButton(symbol: style.symbol(symbol), diameter: diameter, accent: prominent ? accent : nil, plain: plain, style: style,
                             glyphBoost: compact ? 1.6 : 1, label: label) {
            session.send(command)
        }
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.35)
            .help(label)
    }
}

private struct ControlButton: View {
    let symbol: String
    let diameter: CGFloat
    let accent: Color?
    var plain = false
    var style = ControlStyle.standard
    var glyphBoost: CGFloat = 1
    /// What VoiceOver says; the glyph alone would be read as its symbol name.
    let label: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: diameter * min(0.9, style.glyphScale * glyphBoost), weight: style.weight))
                .foregroundStyle(foreground)
                .contentTransition(.symbolEffect(.replace))
                // Over artwork there is no disc behind the glyph, so a soft shadow keeps it legible.
                .shadow(color: .black.opacity(plain ? 0 : 0.4), radius: 3)
                .frame(width: diameter, height: diameter)
                .background {
                    if plain { Circle().fill(.primary.opacity(hovered ? 0.12 : 0)) }
                }
                .contentShape(Circle()) // Full-size click target even without a visible background.
                .scaleEffect(hovered && !reduceMotion ? 1.08 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: Motion.instant), value: hovered)
    }

    private var foreground: AnyShapeStyle {
        // The prominent button is tinted with the accent rather than sitting on an accent disc.
        if let accent { return AnyShapeStyle(accent) }
        return plain ? AnyShapeStyle(.primary) : AnyShapeStyle(.white)
    }
}

extension SecondaryAction {
    var title: String {
        switch self {
        case .shuffle: return "Shuffle"
        case .loop: return "Loop"
        case .favorite: return "Favorite"
        case .volume: return "Volume"
        case .link: return "Copy Song Link"
        }
    }

    /// Whether the current source reports this state; unsupported buttons are disabled, never simulated.
    func isSupported(_ snapshot: PlaybackSnapshot?) -> Bool {
        switch self {
        case .shuffle: return snapshot?.shuffle != nil
        case .loop: return snapshot?.repeatMode != nil && snapshot?.nextRepeatMode != nil
        case .favorite: return snapshot?.favorite != nil
        case .volume: return snapshot?.volume != nil
        case .link: return snapshot?.link != nil
        }
    }

    /// On states are tinted: shuffle on, any repeat, favorited.
    func isActive(_ snapshot: PlaybackSnapshot?) -> Bool {
        switch self {
        case .shuffle: return snapshot?.shuffle == true
        case .loop: return (snapshot?.repeatMode ?? .off) != .off
        case .favorite: return snapshot?.favorite == true
        case .volume, .link: return false
        }
    }

    func symbol(_ snapshot: PlaybackSnapshot?, style: ControlStyle, copied: Bool = false) -> String {
        let base: String
        switch self {
        case .shuffle: base = "shuffle"
        case .loop: base = snapshot?.repeatMode == .one ? "repeat.1" : "repeat"
        case .favorite: base = "heart"
        case .volume: base = snapshot?.volume == 0 ? "speaker.slash" : "speaker.wave.2"
        case .link: base = copied ? "checkmark" : "link"
        }
        let filledHeart = self == .favorite && isActive(snapshot)
        switch style {
        case .rounded: return filledHeart ? "heart.circle.fill" : "\(base).circle"
        case .filled: return "\(base).circle.fill"
        case .minimal: return filledHeart ? "heart.fill" : base
        // Not every symbol has a .fill form (shuffle, repeat, link); those keep the outline.
        case .standard, .bold: return NSImage(systemSymbolName: "\(base).fill", accessibilityDescription: nil) != nil ? "\(base).fill" : base
        }
    }

    /// Shuffle, Loop and Favorite switch something on and off; VoiceOver reads them as switches.
    var isToggle: Bool { self == .shuffle || self == .loop || self == .favorite }

    /// The state VoiceOver reads after the name ("Loop, one").
    func accessibilityValue(_ snapshot: PlaybackSnapshot?) -> String {
        guard let snapshot, isSupported(snapshot) else { return snapshot == nil ? "" : "Not available" }
        switch self {
        case .shuffle: return snapshot.shuffle == true ? "On" : "Off"
        case .loop: return snapshot.repeatMode == .one ? "One" : snapshot.repeatMode == .all ? "All" : "Off"
        case .favorite: return snapshot.favorite == true ? "On" : "Off"
        case .volume: return "\(snapshot.volume ?? 0)%"
        case .link: return ""
        }
    }

    func help(_ snapshot: PlaybackSnapshot?) -> String {
        guard let snapshot else { return title }
        guard isSupported(snapshot) else { return "\(title): not available in \(snapshot.appName)" }
        switch self {
        case .shuffle: return snapshot.shuffle == true ? "Shuffle: on" : "Shuffle: off"
        case .loop: return "Loop: \(snapshot.repeatMode == .one ? "one" : snapshot.repeatMode == .all ? "all" : "off")"
        case .favorite: return snapshot.favorite == true ? "Remove from Favorites" : "Favorite"
        case .volume: return "Volume: \(snapshot.volume ?? 0)%"
        case .link: return "Copy Song Link"
        }
    }
}

private struct SecondaryButton: View {
    let action: SecondaryAction
    let session: MusicSessionManager
    let diameter: CGFloat
    let accent: Color?
    let plain: Bool
    let style: ControlStyle
    @State private var showVolume = false
    @State private var copied = false

    var body: some View {
        let current = session.current
        let supported = action.isSupported(current)
        let on = action.isActive(current) || copied
        ControlButton(symbol: action.symbol(current, style: style, copied: copied), diameter: diameter,
                      accent: nil, plain: plain, style: style, glyphBoost: 0.85, label: action.title, action: perform)
            // On states get an accent-tinted disc and keep the glyph's normal color: a tinted glyph alone would
            // vanish with the Graphite (gray) accent.
            .background(Circle().fill((accent ?? .accentColor).opacity(on ? 0.45 : 0)))
            .disabled(!supported)
            .opacity(supported ? 1 : 0.35)
            .help(action.help(current))
            .accessibilityValue(action.accessibilityValue(current))
            .accessibilityAddTraits(action.isToggle ? .isToggle : [])
            .popover(isPresented: $showVolume, arrowEdge: .bottom) { VolumePopover(session: session) }
    }

    private func perform() {
        guard let current = session.current else { return }
        switch action {
        case .shuffle: session.send(.setShuffle(current.shuffle != true))
        case .loop: if let mode = current.nextRepeatMode { session.send(.setRepeat(mode)) }
        case .favorite: session.send(.setFavorite(current.favorite != true))
        case .volume: showVolume = true
        case .link:
            guard let link = current.link else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link.absoluteString, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        }
    }
}

/// Compact volume slider for the player's own volume.
private struct VolumePopover: View {
    let session: MusicSessionManager
    @State private var value: Double
    @State private var sendPending = false

    init(session: MusicSessionManager) {
        self.session = session
        _value = State(initialValue: Double(session.current?.volume ?? 0))
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
            Slider(value: $value, in: 0...100).frame(width: 140)
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
            Text("\(Int(value.rounded()))").monospacedDigit().foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
        }
        .padding(10)
        .onChange(of: value) { _, _ in
            // At most ten updates a second while dragging; each one is an Apple Event round trip.
            guard !sendPending else { return }
            sendPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                sendPending = false
                session.send(.setVolume(Int(value.rounded())))
            }
        }
    }
}

struct ProgressLine: View {
    let snapshot: PlaybackSnapshot
    let accent: Color

    var body: some View {
        if let duration = snapshot.duration {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let fraction = (snapshot.position(at: context.date) ?? 0) / duration
                GeometryReader { proxy in
                    Capsule().fill(.white.opacity(0.25))
                        .overlay(alignment: .leading) {
                            Capsule().fill(accent).frame(width: proxy.size.width * fraction)
                        }
                }
                .frame(height: 3)
            }
        }
    }
}

// MARK: - Mini Player: Square layout (the original artwork widget)

struct ArtworkWidgetView: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let ui: WidgetUIState
    let actions: WidgetActions
    let margin: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let s = store.settings
        let side = s.artworkSize
        let type = Typography(s, side: side)
        let radius = min(s.artwork.cornerRadius, side / 2)
        let current = session.current
        let showControls = current != nil && (s.controlsMode == .always || (s.controlsMode == .hover && ui.hovering))
        let glow = s.artworkGlow ? session.artworkColor.map { Color(nsColor: $0) } : nil

        VStack(spacing: Typography.belowSpacing) {
            ZStack {
                cover(s, type: type, side: side)
                    .allowsHitTesting(false)
                if s.animatedArtworkMini && s.artworkShowImage {
                    MotionCover(session: session, shape: .square, pixels: side * displayScale).frame(width: side, height: side)
                }
                VisualizerBackdrop(settings: s.miniVisualizer, placement: s.miniVisualizer.placement(inlineSupported: false),
                                   store: store, session: session, stripHeight: side * 0.16, inset: 10)
                if s.textPlacement == .overlay, s.artworkShowImage, let current {
                    overlayText(current, type: type)
                        .allowsHitTesting(false)
                }
                if showControls {
                    ZStack {
                        Color.black.opacity(0.18).allowsHitTesting(false)
                        TransportControls(session: session, size: min(max(side * 0.16, 26), 64), accent: s.accentColor,
                                          style: s.artworkControlStyle, secondary: s.secondary(s.secondaryInMiniPlayer), maxWidth: side - 20)
                    }
                    .transition(.opacity)
                }
                if ui.hovering, let current, s.controlsMode != .never {
                    VStack {
                        Spacer()
                        ProgressLine(snapshot: current, accent: s.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.bottom, s.textPlacement == .overlay && s.artworkShowImage ? 4 : 8)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .frame(width: side, height: side)
            .background(InteractionLayer(ui: ui, actions: actions))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if ui.hovering && !s.artwork.locked {
                    ResizeGrip(actions: actions).frame(width: 18, height: 18).padding(4).transition(.opacity)
                }
            }
            .shadow(color: glow?.opacity(0.75) ?? .black.opacity(0.35), radius: glow == nil ? 10 : 20, y: glow == nil ? 4 : 0)

            if s.textPlacement == .below {
                belowText(current, type: type)
                    .frame(width: side, alignment: .leading)
                    .background(InteractionLayer(ui: ui, actions: actions))
            }
        }
        .overlay(alignment: .bottom) { if s.lyricsInMiniPlayer { LyricCaption(session: session, width: side) } }
        .padding(margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(s.animation(), value: showControls)
        .animation(s.animation(), value: ui.hovering)
        .animation(s.animation(0.35), value: session.current?.artworkKey)
    }

    @ViewBuilder
    private func cover(_ s: Settings, type: Typography, side: CGFloat) -> some View {
        if let current = session.current {
            if s.artworkShowImage, let image = session.artwork(side: side, scale: displayScale) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .id(current.artworkKey)
                    .transition(.opacity)
            } else {
                // Real track, but artwork is hidden or the source exposes none: show the metadata, not a fake cover.
                ZStack {
                    Rectangle().fill(.black.opacity(0.55)).background(BackdropView(style: .material, cornerRadius: 0))
                    VStack(spacing: 6) {
                        Image(systemName: "music.note").font(.system(size: side * 0.16, weight: .light)).foregroundStyle(.white.opacity(0.6))
                        if !s.artworkShowImage || s.textPlacement != .below {
                            Text(current.title ?? "Unknown title").font(type.title).foregroundStyle(.white).lineLimit(2)
                            if let artist = current.artist { Text(artist).font(type.artist).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding(14)
                }
            }
        } else {
            ZStack {
                Rectangle().fill(.black.opacity(0.5)).background(BackdropView(style: .material, cornerRadius: 0))
                VStack(spacing: 8) {
                    Image(systemName: "music.note").font(.system(size: side * 0.16, weight: .light))
                    Text("Nothing Playing").font(type.title)
                    Text("Play music in Spotify, Music or a browser").font(type.artist).opacity(0.6).multilineTextAlignment(.center)
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(16)
            }
        }
    }

    private func overlayText(_ current: PlaybackSnapshot, type: Typography) -> some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(current.title ?? "Unknown title", font: type.title)
                if let artist = current.artist { MarqueeText(artist, font: type.artist).opacity(0.75) }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.4), radius: 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 28)
            .padding(.bottom, 14)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func belowText(_ current: PlaybackSnapshot?, type: Typography) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            MarqueeText(current?.title ?? "Nothing Playing", font: type.title)
            MarqueeText(current?.artist ?? " ", font: type.artist).foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
        .shadow(color: .black.opacity(0.35), radius: 2)
    }
}

// MARK: - Dock companion

struct DockWidgetView: View {
    /// Invisible ring around the companion that still drags it when the background is None. Kept inside the
    /// window's transparent margin so the window size, and therefore saved positions, do not change.
    static let grabBorder: CGFloat = 6

    let session: MusicSessionManager
    let store: SettingsStore
    let ui: WidgetUIState
    let actions: WidgetActions
    let margin: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let s = store.settings
        let height = s.dockHeight
        let pad = (height * 0.14).rounded()
        let radius = min(s.dock.cornerRadius, height / 2)
        let type = Typography(s, side: height * 3.2)
        let current = session.current

        HStack(spacing: pad) {
            if s.dockShowArtwork {
                // Square like the Mini Player, with its corner rounding scaled down, not the companion's pill shape.
                let side = height - pad * 2
                thumbnail(size: side, radius: side * min(s.artwork.cornerRadius, s.artworkSize / 2) / s.artworkSize)
                    .allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 1) {
                MarqueeText(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing", font: type.title)
                if s.dockShowArtist {
                    MarqueeText(current.map { $0.artist ?? $0.appName } ?? "Auralis", font: type.artist).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            if s.dockVisualizer.placement == .inline {
                InlineVisualizer(settings: s.dockVisualizer, store: store, session: session, height: height * 0.34)
            }
            if s.dockShowControls, current != nil {
                TransportControls(session: session, size: min(max(height * 0.56, 22), 44), accent: s.accentColor,
                                  spacing: 2, style: s.dockControlStyle, plain: true,
                                  secondary: s.secondary(s.secondaryInDock), maxWidth: (s.dockWidth - height) * 0.55)
            }
        }
        .padding(.horizontal, pad + 2)
        .padding(.vertical, pad)
        .frame(width: s.dockWidth, height: height)
        .background {
            ZStack {
                background(s.dockBackground, radius: radius)
                VisualizerBackdrop(settings: s.dockVisualizer, placement: s.dockVisualizer.placement, store: store, session: session,
                                   stripHeight: height * 0.22, inset: radius * 0.5)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if ui.hovering && !s.dock.locked {
                ResizeGrip(actions: actions).frame(width: 14, height: 14).padding(2).transition(.opacity)
            }
        }
        .shadow(color: .black.opacity(s.dockBackground == .clear ? 0 : 0.3), radius: 8, y: 3)
        .padding(Self.grabBorder)
        .background {
            // The window server passes clicks through fully transparent pixels, so the grab area needs a
            // barely-nonzero alpha (≥ 1/255). It covers the content too, which is what makes "None" draggable.
            RoundedRectangle(cornerRadius: radius + Self.grabBorder, style: .continuous).fill(.black.opacity(0.01))
                .background(InteractionLayer(ui: ui, actions: actions))
        }
        .padding(margin - Self.grabBorder)
        .animation(s.animation(), value: ui.hovering)
        .animation(s.animation(0.35), value: session.current?.artworkKey)
    }

    @ViewBuilder
    private func thumbnail(size: CGFloat, radius: CGFloat) -> some View {
        ZStack {
            if let image = session.artwork(side: size, scale: displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .id(session.current?.artworkKey)
                    .transition(.opacity)
            } else {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.primary.opacity(0.1))
                Image(systemName: "music.note").font(.system(size: size * 0.4)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    @ViewBuilder
    private func background(_ style: BackgroundStyle, radius: CGFloat) -> some View {
        switch style {
        case .glass, .material: BackdropView(style: style, cornerRadius: radius)
        case .solid: Color(nsColor: .windowBackgroundColor).opacity(0.96)
        case .clear: Color.clear // The grab area behind the companion keeps it draggable.
        }
    }
}
