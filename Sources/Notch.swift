import AppKit
import Observation
import SwiftUI

// MARK: - Geometry

/// Where the notch sits on one display. A display with a camera housing reports it through `safeAreaInsets` and the
/// auxiliary top areas either side of it; elsewhere Auralis draws the same shape hanging from the top center.
struct NotchGeometry: Equatable {
    var screen: CGRect
    /// The physical notch in screen coordinates; `nil` on displays without one.
    var hardware: CGRect?
    /// Menu bar height (on a notched display, the notch's). A display without a menu bar gets a nominal 24.
    var barHeight: CGFloat

    init(screen: CGRect, visible: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?) {
        self.screen = screen
        if safeTop > 0, let left, let right, right.minX > left.maxX {
            hardware = CGRect(x: left.maxX, y: screen.maxY - safeTop, width: right.minX - left.maxX, height: safeTop)
            barHeight = safeTop
        } else {
            hardware = nil
            let bar = screen.maxY - visible.maxY
            barHeight = bar > 0 && bar < 60 ? bar : 24
        }
    }

    init(_ screen: NSScreen) {
        self.init(screen: screen.frame, visible: screen.visibleFrame, safeTop: screen.safeAreaInsets.top,
                  left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
    }

    var hasNotch: Bool { hardware != nil }
    var notchWidth: CGFloat { hardware?.width ?? 0 }

    /// A physical notch fixes the center; otherwise the offset moves it, keeping it on the display.
    func centerX(offset: CGFloat) -> CGFloat {
        if let hardware { return hardware.midX }
        let limit = max(0, screen.width / 2 - 200)
        return screen.midX + min(max(offset, -limit), limit)
    }

    /// A shape of `size` hanging from the top edge.
    func frame(_ size: CGSize, offset: CGFloat) -> CGRect {
        CGRect(x: centerX(offset: offset) - size.width / 2, y: screen.maxY - size.height, width: size.width, height: size.height)
    }
}

/// `peek` is a song notification: a short drop below the notch that goes back by itself.
enum NotchPhase { case rest, compact, peek, expanded }

/// Sizes and corner shapes per phase, shared by the view (drawing) and the window controller (window frame).
enum NotchLayout {
    static let expandedContentHeight: CGFloat = 128
    /// The current lyric line adds a row under the artist.
    static let lyricRowHeight: CGFloat = 16
    static let peekContentHeight: CGFloat = 54
    /// Transparent room around the expanded shape for its shadow.
    static let shadowMargin: CGFloat = 24

    static func compactHeight(_ g: NotchGeometry, _ s: Settings) -> CGFloat { g.barHeight + s.notchExtraHeight }

    /// Each side of the camera. Without song text (or a song) the sides just fit the artwork and visualizer.
    static func wing(_ g: NotchGeometry, _ s: Settings, hasTrack: Bool) -> CGFloat {
        hasTrack && s.notchInfo != .hidden ? s.notchWingWidth : compactHeight(g, s) + 4
    }

    static func shoulder(_ phase: NotchPhase) -> CGFloat {
        switch phase {
        case .rest: return 0
        case .compact: return 6
        case .peek: return 10
        case .expanded: return 12
        }
    }

    static func radius(_ phase: NotchPhase, _ g: NotchGeometry, _ s: Settings) -> CGFloat {
        switch phase {
        case .rest: return g.hasNotch ? 8 : 0
        case .compact: return min(12, compactHeight(g, s) * 0.42)
        case .peek: return 22
        case .expanded: return 28
        }
    }

    /// Even widths keep the shape centered on whole points as it changes size.
    static func size(_ phase: NotchPhase, _ g: NotchGeometry, _ s: Settings, hasTrack: Bool) -> CGSize {
        func even(_ x: CGFloat) -> CGFloat { (x / 2).rounded() * 2 }
        switch phase {
        case .rest:
            // Notched: just inside the camera housing, so it can't be seen. Otherwise a thin strip along the top
            // edge that only catches the pointer.
            return g.hasNotch ? CGSize(width: even(g.notchWidth - 4), height: g.barHeight - 1) : CGSize(width: 160, height: 3)
        case .compact:
            let width = g.notchWidth + 2 * wing(g, s, hasTrack: hasTrack) + 2 * shoulder(.compact)
            return CGSize(width: even(width), height: compactHeight(g, s))
        case .peek:
            let compact = size(.compact, g, s, hasTrack: hasTrack).width
            return CGSize(width: even(max(360, compact)), height: g.barHeight + peekContentHeight)
        case .expanded:
            let compact = size(.compact, g, s, hasTrack: hasTrack).width
            return CGSize(width: even(max(s.notchExpandedWidth, compact)),
                          height: g.barHeight + expandedContentHeight + (s.lyricsInNotch ? lyricRowHeight : 0))
        }
    }
}

/// Flush with the top edge, concave shoulders where it meets the bezel, rounded bottom corners: the outline of the
/// camera housing, so the compact and expanded states read as the notch growing rather than a window.
struct NotchShape: Shape {
    var shoulder: CGFloat
    var radius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(shoulder, radius) }
        set { shoulder = newValue.first; radius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let s = max(0, min(shoulder, r.width / 4, r.height / 2))
        let rad = max(0, min(radius, r.height - s, (r.width - 2 * s) / 2))
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + s, y: r.minY + s), control: CGPoint(x: r.minX + s, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + s, y: r.maxY - rad))
        p.addQuadCurve(to: CGPoint(x: r.minX + s + rad, y: r.maxY), control: CGPoint(x: r.minX + s, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - s - rad, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - s, y: r.maxY - rad), control: CGPoint(x: r.maxX - s, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - s, y: r.minY + s))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - s, y: r.minY))
        p.closeSubpath()
        return p
    }
}

extension Settings {
    var notchAnimation: Animation { .spring(response: 0.42 / max(0.25, animationSpeed), dampingFraction: 0.8) }
    func notchColors(artwork: NSColor?) -> [Color] { Self.palette(notchColor, hex: notchHex, artwork: artwork) }
}

// MARK: - View

@Observable
final class NotchModel {
    var phase = NotchPhase.rest
    var geometry: NotchGeometry
    @ObservationIgnored var onTap: () -> Void = {}

    init(geometry: NotchGeometry) { self.geometry = geometry }
}

struct NotchView: View {
    let model: NotchModel
    let store: SettingsStore
    let session: MusicSessionManager
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let s = store.settings
        let g = model.geometry
        // Reduce Motion: no spring or zoom; the shape eases to its new size and its content fades.
        let animation = reduceMotion ? Animation.easeOut(duration: Motion.quick) : s.notchAnimation
        let grow: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .top))
        let phase = model.phase
        let size = NotchLayout.size(phase, g, s, hasTrack: session.current != nil)
        let shape = NotchShape(shoulder: NotchLayout.shoulder(phase), radius: NotchLayout.radius(phase, g, s))
        ZStack(alignment: .top) {
            // Off a notch, the resting strip is all but transparent: it only has to catch the pointer.
            shape.fill(Color.black.opacity(phase == .rest && !g.hasNotch ? 0.01 : 1))
            if phase == .expanded && s.notchArtworkGlow || phase == .peek && s.notifyArtworkColors, let color = session.artworkColor {
                RadialGradient(colors: [Color(nsColor: color).opacity(0.4), .clear], center: .topLeading,
                               startRadius: 0, endRadius: size.width * 0.75)
                    .transition(.opacity)
            }
            switch phase {
            case .rest: EmptyView()
            case .compact: compact(s, g).transition(.opacity)
            case .peek: peek(s, g).transition(grow)
            case .expanded: expanded(s, g, size).transition(grow)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture { model.onTap() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now Playing")
        .accessibilityAction { model.onTap() }
        .shadow(color: .black.opacity(phase == .expanded ? 0.45 : 0), radius: 14, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .animation(animation, value: phase)
        .animation(animation, value: size)
        .marqueeScope(store, .notch)
    }

    // MARK: Compact: song info either side of the camera

    private func compact(_ s: Settings, _ g: NotchGeometry) -> some View {
        let current = session.current
        let h = NotchLayout.compactHeight(g, s)
        let wing = NotchLayout.wing(g, s, hasTrack: current != nil)
        let type = Typography(s, side: 0)
        let title = current.map { $0.title ?? "Unknown title" }
        let artist = current.map { $0.artist ?? $0.appName }
        let left: String?, right: String?
        switch s.notchInfo {
        case .titleAndArtist: (left, right) = (title, artist)
        case .title: (left, right) = (title, nil)
        case .artist: (left, right) = (artist, nil)
        case .hidden: (left, right) = (nil, nil)
        }
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                if current == nil {
                    Image(systemName: "music.note").font(.system(size: h * 0.42)).foregroundStyle(.secondary)
                } else if s.notchShowArtwork {
                    artwork(side: h - 10, radius: 5)
                }
                if let left { MarqueeText(left, font: .system(size: 12, weight: type.titleWeight, design: type.design)) }
            }
            .padding(.leading, 4)
            .frame(width: wing, alignment: .leading)
            Color.clear.frame(width: g.notchWidth)
            HStack(spacing: 6) {
                if let right {
                    MarqueeText(right, font: .system(size: 12, design: type.design)).foregroundStyle(.secondary)
                }
                if current != nil {
                    InlineVisualizer(settings: s.notchVisualizer, store: store, session: session, height: min(14, h * 0.42),
                                     colors: s.notchColors(artwork: session.artworkColor))
                }
            }
            .padding(.trailing, 6)
            .frame(width: wing, alignment: .trailing)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, NotchLayout.shoulder(.compact))
        .frame(height: h)
    }

    // MARK: Expanded: the player

    private func expanded(_ s: Settings, _ g: NotchGeometry, _ size: CGSize) -> some View {
        let current = session.current
        let type = Typography(s, side: 0)
        return VStack(spacing: 10) {
            Color.clear.frame(height: g.barHeight - 6) // The camera and menu bar.
            HStack(spacing: 12) {
                if s.notchShowArtwork { artwork(side: 64, radius: 12) }
                VStack(alignment: .leading, spacing: 3) {
                    MarqueeText(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing",
                                font: .system(size: 15, weight: type.titleWeight, design: type.design))
                    MarqueeText(current.map { $0.artist ?? $0.appName } ?? "Play music in Spotify, Music or a browser",
                                font: .system(size: 12, design: type.design)).foregroundStyle(.secondary)
                    if s.lyricsInNotch {
                        CurrentLyricLine(session: session, font: .system(size: 12, weight: .medium, design: type.design))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(height: NotchLayout.lyricRowHeight - 2, alignment: .leading)
                    }
                    if let current { ProgressBar(snapshot: current, accent: s.accentColor).frame(height: 14).padding(.top, 2) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if current != nil {
                    InlineVisualizer(settings: s.notchVisualizer, store: store, session: session, height: 16,
                                     colors: s.notchColors(artwork: session.artworkColor))
                }
            }
            TransportControls(session: session, size: 30, accent: s.accentColor, spacing: 8, style: s.artworkControlStyle,
                              plain: true, secondary: s.secondary(s.secondaryInNotch), maxWidth: size.width - 56)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22 + NotchLayout.shoulder(.expanded))
        .padding(.bottom, 14)
    }

    // MARK: Peek: a song notification

    private func peek(_ s: Settings, _ g: NotchGeometry) -> some View {
        let current = session.current
        let type = Typography(s, side: 0)
        return VStack(spacing: 0) {
            Color.clear.frame(height: g.barHeight - 2)
            HStack(spacing: 10) {
                artwork(side: 38, radius: 8)
                VStack(alignment: .leading, spacing: 1) {
                    MarqueeText(current.map { $0.title ?? "Unknown title" } ?? "", font: .system(size: 13, weight: type.titleWeight, design: type.design))
                    MarqueeText(current.map { $0.artist ?? $0.appName } ?? "", font: .system(size: 11, design: type.design)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                InlineVisualizer(settings: s.notchVisualizer, store: store, session: session, height: 14,
                                 colors: s.notchColors(artwork: session.artworkColor))
            }
            .padding(.horizontal, 14 + NotchLayout.shoulder(.peek))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
    }

    private func artwork(side: CGFloat, radius: CGFloat) -> some View {
        ZStack {
            if let image = session.artwork(side: side, scale: displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .id(session.current?.artworkKey)
                    .transition(.opacity)
            } else {
                Color.white.opacity(0.1)
                Image(systemName: "music.note").font(.system(size: side * 0.4)).foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// MARK: - Window per display

/// Hosts the notch and reports the pointer entering and leaving the shape (not the transparent margin).
private final class NotchContainerView: NSView {
    let host: NSHostingView<NotchView>
    var hotRect = NSRect.zero { didSet { if hotRect != oldValue { updateTrackingAreas() } } }
    var onHover: (Bool) -> Void = { _ in }

    init(_ view: NotchView) {
        host = NSHostingView(rootView: view)
        super.init(frame: .zero)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
        // The shape changes size under a still pointer; without this, leaving the new shape wouldn't report.
        if let window, hotRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { options.insert(.assumeInside) }
        addTrackingArea(NSTrackingArea(rect: hotRect, options: options, owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
}

final class NotchWindowController {
    let displayID: UInt32
    private let store: SettingsStore
    private let session: MusicSessionManager
    private let model: NotchModel
    private let panel = WidgetPanel()
    private let container: NotchContainerView
    private var expandWork: DispatchWorkItem?
    private var shrinkWork: DispatchWorkItem?
    private var stickyTimer: Timer?

    init(screen: NSScreen, displayID: UInt32, store: SettingsStore, session: MusicSessionManager) {
        self.displayID = displayID
        self.store = store
        self.session = session
        model = NotchModel(geometry: NotchGeometry(screen))
        container = NotchContainerView(NotchView(model: model, store: store, session: session))
        // Above the menu bar and status items; menus and popovers still open above it.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.contentView = container
        model.onTap = { [weak self] in self?.tapped() }
        container.onHover = { [weak self] inside in self?.hover(inside) }
    }

    func close() {
        expandWork?.cancel()
        peekWork?.cancel()
        shrinkWork?.cancel()
        stickyTimer?.invalidate()
        panel.orderOut(nil)
    }

    func update(screen: NSScreen, hidden: Bool) {
        let geometry = NotchGeometry(screen)
        if geometry != model.geometry { model.geometry = geometry }
        refresh(hidden: hidden)
    }

    /// Settings, playback or displays changed: settle into the right resting state unless the player is open.
    func refresh(hidden: Bool = false) {
        let s = store.settings
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenDisallowsTiling]
        behavior.insert(s.notchOverFullScreen ? .fullScreenAuxiliary : .auxiliary) // Hiding otherwise: FullScreenSpaces.
        panel.collectionBehavior = behavior
        // Off a notch, "while playing" with no session at all leaves nothing on screen, not even the hover strip.
        let shown = !hidden && (model.geometry.hasNotch || s.notchVisibility != .whilePlaying || session.current != nil)
        guard shown else { close(); model.phase = .rest; return }
        if model.phase == .expanded || model.phase == .peek { setFrame(for: model.phase) } else { go(resting) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private var resting: NotchPhase {
        switch store.settings.notchVisibility {
        case .always: return .compact
        case .whilePlaying: return session.current?.isPlaying == true ? .compact : .rest
        case .onHover: return .rest
        }
    }

    private var peekWork: DispatchWorkItem?

    /// Shows a song notification for `duration`, unless the player is open (the song is already in view).
    /// `false` when this display isn't showing the notch.
    func peek(duration: TimeInterval) -> Bool {
        guard panel.isVisible else { return false }
        guard model.phase != .expanded else { return true }
        peekWork?.cancel()
        go(.peek)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.phase == .peek else { return }
            self.go(self.resting)
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        return true
    }

    private var canExpand: Bool { session.current != nil || store.settings.notchVisibility == .always }

    // MARK: Phases

    private func frame(for phase: NotchPhase) -> (window: CGRect, shape: CGRect) {
        let s = store.settings
        let size = NotchLayout.size(phase, model.geometry, s, hasTrack: session.current != nil)
        let shape = model.geometry.frame(size, offset: s.notchOffsetX)
        let m = phase == .expanded ? NotchLayout.shadowMargin : 0
        return (CGRect(x: shape.minX - m, y: shape.minY - m, width: shape.width + 2 * m, height: shape.height + m), shape)
    }

    private func setFrame(for phase: NotchPhase) {
        let f = frame(for: phase)
        place(window: f.window, shape: f.shape)
    }

    private func place(window: CGRect, shape: CGRect) {
        if panel.frame != window { panel.setFrame(window, display: true) }
        container.hotRect = NSRect(x: shape.minX - window.minX, y: shape.minY - window.minY, width: shape.width, height: shape.height)
    }

    /// The window grows before the shape animates and shrinks after, so the shape is never cut off and the
    /// window is never bigger than the shape for longer than the animation.
    private func go(_ phase: NotchPhase) {
        shrinkWork?.cancel()
        guard phase != model.phase else { return setFrame(for: phase) }
        let from = frame(for: model.phase).window, to = frame(for: phase)
        place(window: from.union(to.window), shape: to.shape)
        model.phase = phase
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.model.phase == phase else { return }
            self.setFrame(for: phase)
        }
        shrinkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55 / max(0.25, store.settings.animationSpeed), execute: work)
    }

    private func expand(fromHover: Bool) {
        guard model.phase != .expanded, canExpand else { return }
        go(.expanded)
        // Force Touch trackpads only, and only while a finger rests on one.
        if fromHover, store.settings.notchHaptics {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    private func collapse() {
        stickyTimer?.invalidate()
        stickyTimer = nil
        if model.phase == .expanded { go(resting) }
    }

    // MARK: Pointer

    private func tapped() {
        if model.phase != .expanded { expandWork?.cancel(); expand(fromHover: false) }
    }

    private func hover(_ inside: Bool) {
        expandWork?.cancel()
        if inside {
            stickyTimer?.invalidate()
            stickyTimer = nil
            guard store.settings.notchTrigger == .hover, model.phase != .expanded else { return }
            let work = DispatchWorkItem { [weak self] in self?.expand(fromHover: true) }
            expandWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + store.settings.notchHoverDelay, execute: work)
        } else if model.phase == .expanded, stickyTimer == nil {
            // Stay open while the pointer is just below (the volume popover hangs there); collapse once it's away.
            stickyTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                guard let self else { return }
                let keep = self.frame(for: .expanded).shape.insetBy(dx: -24, dy: 0)
                    .union(self.frame(for: .expanded).shape.offsetBy(dx: 0, dy: -90))
                if !keep.contains(NSEvent.mouseLocation) { self.collapse() }
            }
        }
    }
}

// MARK: - Full-screen Spaces

/// Which displays are showing a full-screen Space. `.canJoinAllSpaces` windows appear in full-screen Spaces whether or
/// not they're `.fullScreenAuxiliary`, so hiding there needs to know. The window server's per-display Space list
/// (type 4 = full screen) is private but read-only and long-standing; it's loaded at runtime, and if it's ever
/// missing nothing counts as full screen.
enum FullScreenSpaces {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private static let functions: (MainConnection, CopySpaces)? = {
        let handle = dlopen(nil, RTLD_NOW)
        guard let connection = dlsym(handle, "CGSMainConnectionID"), let copy = dlsym(handle, "CGSCopyManagedDisplaySpaces") else { return nil }
        return (unsafeBitCast(connection, to: MainConnection.self), unsafeBitCast(copy, to: CopySpaces.self))
    }()

    static func displays(_ screens: [NSScreen] = NSScreen.screens) -> Set<UInt32> {
        guard let (connection, copy) = functions,
              let spaces = copy(connection())?.takeRetainedValue() as? [[String: Any]] else { return [] }
        let ids = Dictionary(screens.map { screen -> (String, UInt32) in
            let id = ScreenGeometry.id(of: screen)
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? ""
            return (uuid, id)
        }, uniquingKeysWith: { a, _ in a })
        var result = Set<UInt32>()
        for display in spaces where (display["Current Space"] as? [String: Any])?["type"] as? Int == 4 {
            let identifier = display["Display Identifier"] as? String ?? ""
            // "Main" when displays share one set of Spaces (Displays have separate Spaces off).
            if identifier == "Main" { result.formUnion(ids.values) } else if let id = ids[identifier] { result.insert(id) }
        }
        return result
    }
}

// MARK: - All displays

/// Owns one notch window per chosen display and keeps them in step with settings, playback and display changes.
final class NotchController {
    private let store: SettingsStore
    private let session: MusicSessionManager
    private var windows: [UInt32: NotchWindowController] = [:]
    private var screenWork: DispatchWorkItem?
    var hidden = false { didSet { rebuild() } }

    init(store: SettingsStore, session: MusicSessionManager) {
        self.store = store
        self.session = session
        store.observe { [weak self] old, new in
            if old != new { self?.rebuild() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in self?.scheduleRebuild() }
        // Entering or leaving a full-screen app switches Spaces.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in self?.scheduleRebuild() }
        trackSession()
        rebuild()
    }

    /// The displays to show on: the main display (the one with the menu bar in System Settings › Displays), a
    /// chosen one (main while it's disconnected), or all.
    static func targets(_ s: Settings, displays: [UInt32]) -> [UInt32] {
        targets(s.notchDisplays, chosen: s.notchDisplayID, displays: displays)
    }

    /// Also used for banner notifications.
    static func targets(_ choice: NotchDisplays, chosen: UInt32, displays: [UInt32]) -> [UInt32] {
        guard let main = displays.first else { return [] }
        switch choice {
        case .main: return [main]
        case .selected: return [displays.contains(chosen) ? chosen : main]
        case .all: return displays
        }
    }

    /// A song notification in every notch that's showing; `false` if none is (then a banner is used).
    func peek(duration: TimeInterval) -> Bool {
        windows.values.map { $0.peek(duration: duration) }.contains(true)
    }

    private func rebuild() {
        let s = store.settings
        let screens = Dictionary(NSScreen.screens.map { (ScreenGeometry.id(of: $0), $0) }, uniquingKeysWith: { a, _ in a })
        let wanted = s.notchEnabled ? Set(Self.targets(s, displays: NSScreen.screens.map(ScreenGeometry.id(of:)))) : []
        let fullScreen = s.notchEnabled && !s.notchOverFullScreen ? FullScreenSpaces.displays() : []
        for (id, window) in windows where !wanted.contains(id) {
            window.close()
            windows[id] = nil
        }
        for id in wanted {
            guard let screen = screens[id] else { continue }
            let window = windows[id] ?? NotchWindowController(screen: screen, displayID: id, store: store, session: session)
            windows[id] = window
            window.update(screen: screen, hidden: hidden || fullScreen.contains(id))
        }
    }

    private func scheduleRebuild() {
        screenWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rebuild() }
        screenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Playing, pausing, and a session appearing or ending change the resting state.
    private func trackSession() {
        withObservationTracking {
            _ = session.current?.isPlaying
            _ = session.current == nil
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.rebuild(); self?.trackSession() }
        }
    }
}
