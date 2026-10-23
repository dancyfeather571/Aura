import AppKit
import Observation
import SwiftUI

// Edge Lyrics: the current lyric line in a banner against the left or right edge of a screen. A two-finger swipe
// toward the edge slides it away, leaving a small handle; swiping in over the handle (or clicking it) brings it back.
// The lines come from the same cursor and line view as the Lyrics Window, so it has no clock of its own.

// MARK: - Layout

/// Where the banner and its handle sit, in screen coordinates (y up), within one display's usable area.
enum EdgeLayout {
    /// Gap between the banner and the screen edge.
    static let inset: CGFloat = 10
    /// macOS keeps scroll events within about 16 points of a screen edge for itself (measured on macOS 27: none reach
    /// an app window there), so the handle sits just inside that.
    static let edgeDeadZone: CGFloat = 16
    /// The strip left at the edge while hidden: wide enough to swipe or click on, barely there to look at.
    static let handle = CGSize(width: 44, height: 84)

    static func bannerSize(_ e: EdgeLyricsSettings, visible: CGRect) -> CGSize {
        CGSize(width: max(1, min(e.width, visible.width - inset * 2)), height: max(1, min(e.height, visible.height - inset * 2)))
    }

    /// The window while the banner shows: from the screen edge to the banner's inner side. Sliding happens inside it,
    /// so the banner is clipped exactly at the edge and never slides onto a neighboring display.
    static func windowFrame(_ e: EdgeLyricsSettings, visible: CGRect) -> CGRect {
        let size = bannerSize(e, visible: visible)
        let y = visible.minY + inset + (visible.height - inset * 2 - size.height) * min(max(e.verticalPosition, 0), 1)
        let width = size.width + inset
        let x = e.edge == .right ? visible.maxX - width : visible.minX
        return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: size.height)
    }

    /// The window while hidden: just the handle against the edge, level with the banner's middle.
    static func handleFrame(_ e: EdgeLyricsSettings, visible: CGRect) -> CGRect {
        let banner = windowFrame(e, visible: visible)
        let x = e.edge == .right ? visible.maxX - handle.width : visible.minX
        return CGRect(x: x, y: (banner.midY - handle.height / 2).rounded(), width: handle.width, height: handle.height)
    }

    /// How far the banner slides to leave the screen.
    static func travel(_ e: EdgeLyricsSettings, visible: CGRect) -> CGFloat { bannerSize(e, visible: visible).width + inset }

    /// The chosen display, or the main one (the one with the menu bar) while it's disconnected.
    static func screen(for displayID: UInt32, in screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        screens.first { displayID != 0 && ScreenGeometry.id(of: $0) == displayID } ?? screens.first
    }
}

// MARK: - Swipe

/// A two-finger horizontal swipe as banner travel: 0 = fully shown, `travel` = fully hidden past the edge.
struct EdgeSwipe {
    let edge: ScreenEdge
    let travel: CGFloat
    private(set) var offset: CGFloat
    private var samples: [(time: TimeInterval, distance: CGFloat)] = []

    /// How far past fully shown the banner can be pulled before it stops, resisting all the way.
    static let overpull: CGFloat = 24
    /// A flick faster than this (points per second) decides by its direction alone.
    static let flick: CGFloat = 350

    init(edge: ScreenEdge, travel: CGFloat, offset: CGFloat) {
        self.edge = edge
        self.travel = travel
        self.offset = offset
    }

    /// How far the fingers moved to the right, from a scroll event: with natural scrolling the deltas follow the
    /// fingers, otherwise they're reversed.
    static func fingerDX(_ event: NSEvent) -> CGFloat {
        event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
    }

    /// The fingers moved `fingerDX` points to the right. Toward the banner's edge hides it.
    mutating func move(_ fingerDX: CGFloat, at time: TimeInterval) {
        let outward = edge == .right ? fingerDX : -fingerDX
        samples.append((time, outward))
        samples.removeAll { $0.time < time - 0.1 }
        // Past fully shown, the banner moves a quarter as far, like pulling against a spring.
        let next = offset + (offset + outward < 0 ? outward * 0.25 : outward)
        offset = min(max(next, -Self.overpull), travel)
    }

    /// Outward speed over the last tenth of a second, in points per second.
    var velocity: CGFloat {
        guard samples.count > 1, let first = samples.first, let last = samples.last, last.time > first.time else { return 0 }
        return samples.dropFirst().map(\.distance).reduce(0, +) / CGFloat(last.time - first.time)
    }

    /// A quick flick goes the way it was flicked; otherwise the banner goes wherever it's closer to.
    var endsHidden: Bool { abs(velocity) > Self.flick ? velocity > 0 : offset > travel / 2 }
}

// MARK: - Model and view

@Observable
final class EdgeLyricsModel {
    /// 0 = shown; `travel` = past the edge.
    var offset: CGFloat = 0
    var travel: CGFloat = 330
    var bannerSize = CGSize(width: 320, height: 120)
    /// Hidden and settled: the window is only the handle, and the banner isn't rendered at all.
    var collapsed = false
}

struct EdgeLyricsView: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let model: EdgeLyricsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let e = store.settings.edgeLyrics
        let right = e.edge == .right
        ZStack(alignment: right ? .trailing : .leading) {
            if !model.collapsed {
                banner(e)
                    .padding(right ? .trailing : .leading, EdgeLayout.inset)
                    .offset(x: right ? model.offset : -model.offset)
            }
            // The handle shows as the banner leaves.
            Capsule()
                .fill(.white.opacity(0.4))
                .overlay(Capsule().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
                .frame(width: 5, height: EdgeLayout.handle.height - 24)
                .shadow(color: .black.opacity(0.25), radius: 2)
                .padding(right ? .trailing : .leading, EdgeLayout.edgeDeadZone + 4)
                .frame(height: EdgeLayout.handle.height)
                .opacity(model.collapsed ? 1 : Double(min(max(model.offset / max(model.travel, 1), 0), 1)))
                .accessibilityLabel("Show Edge Lyrics")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? .trailing : .leading)
    }

    private func banner(_ e: EdgeLyricsSettings) -> some View {
        let shape = RoundedRectangle(cornerRadius: min(e.cornerRadius, model.bannerSize.height / 2), style: .continuous)
        return HStack(spacing: 12) {
            if e.showArtwork, let artwork = session.artwork {
                Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            // Lines wrap at exactly the room left beside the artwork.
            EdgeLyricLines(session: session, settings: store.settings, reduceMotion: reduceMotion)
                .frame(width: max(40, model.bannerSize.width - 32 - (e.showArtwork && session.artwork != nil ? 56 : 0)))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: model.bannerSize.width, height: model.bannerSize.height, alignment: .leading)
        .background {
            Group {
                if e.blur { BackdropView(style: .glass, cornerRadius: e.cornerRadius) } else { Color(nsColor: .windowBackgroundColor) }
            }
            .opacity(e.backgroundOpacity)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
    }
}

/// The line being sung (with the shared highlight) and, optionally, the next one.
private struct EdgeLyricLines: View {
    let session: MusicSessionManager
    let settings: Settings
    let reduceMotion: Bool

    var body: some View {
        let e = settings.edgeLyrics
        var look = LyricLook(settings, artwork: session.artworkColor, reduceMotion: reduceMotion)
        look.size = e.fontSize
        look.weight = e.weight
        look.centered = false
        let still = look.animation == .still
        return Group {
            if case .synced(let lines, _) = session.lyrics.state, let current = session.current {
                let playback = session.lyrics.playback(current)
                FollowingLyrics(lines: lines, playback: playback) { i in
                    VStack(alignment: .leading, spacing: e.fontSize * 0.35 + look.lineSpacing - look.size * 0.6) {
                        Group {
                            if let i {
                                LyricLineView(line: lines[i], next: i + 1 < lines.count ? lines[i + 1].time : nil, look: look, playback: playback)
                            } else {
                                Text("♪").font(.system(size: e.fontSize, weight: .semibold)).foregroundStyle(.secondary)
                            }
                        }
                        .id(i ?? -1)
                        .transition(still ? .identity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                                    removal: .move(edge: .top).combined(with: .opacity)))
                        let next = (i ?? -1) + 1
                        if e.showNext, next < lines.count, !lines[next].text.isEmpty {
                            Text(lines[next].text)
                                .font(.system(size: e.fontSize * 0.72, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .id("next-\(next)")
                                .transition(still ? .identity : .opacity)
                        }
                    }
                    // Not clipped here: the line grows a little while sung, into the banner's padding.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .animation(still ? nil : .spring(duration: 0.3 + 0.3 * look.smoothness, bounce: 0.1), value: i)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.current?.title ?? "Nothing Playing").font(.system(size: e.fontSize * 0.8, weight: .semibold)).lineLimit(1)
                    Text(Self.status(session.lyrics.state)).font(.system(size: e.fontSize * 0.65)).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    static func status(_ state: LyricsState) -> String {
        switch state {
        case .loading: return "Looking for lyrics…"
        case .plain: return "These lyrics aren't timed"
        case .instrumental: return "♪ Instrumental"
        case .unavailable, .failed: return "No lyrics for this song"
        case .off, .synced: return ""
        }
    }
}

// MARK: - Window

/// Hands two-finger scrolls and clicks to the controller before SwiftUI sees them.
final class EdgeHostingView: NSHostingView<EdgeLyricsView> {
    var onScroll: (NSEvent) -> Bool = { _ in false }
    var onClick: () -> Bool = { false }
    var contextMenu: () -> NSMenu? = { nil }

    required init(rootView: EdgeLyricsView) { super.init(rootView: rootView) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func scrollWheel(with event: NSEvent) {
        if !onScroll(event) { super.scrollWheel(with: event) }
    }

    /// Everything inside the window is ours, transparent or not: as the banner slides out from under the pointer,
    /// the rest of the swipe (and its end) must still arrive here rather than fall through to the app underneath.
    /// The window is only ever the banner (plus the gap at the edge) or the handle strip, so nothing else is covered.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    // A click on the handle works without activating Auralis or taking focus from the frontmost app.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if !onClick() { super.mouseDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }
}

final class EdgeLyricsController: NSObject {
    private let store: SettingsStore
    private let session: MusicSessionManager
    let panel = WidgetPanel()
    let model = EdgeLyricsModel()
    let host: EdgeHostingView
    var openSettings: () -> Void = {}
    /// The global show/hide shortcut.
    var globallyHidden = false { didSet { applyVisibility() } }

    private var swipe: EdgeSwipe?
    /// Per gesture: nil until the fingers have moved enough to tell; then whether it's a horizontal swipe (ours).
    private var horizontal: Bool?
    private var moved = CGSize.zero
    /// Hidden by auto-hide rather than the user, so it comes back by itself.
    private var autoHidden = false
    private var autoHideWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?

    init(store: SettingsStore, session: MusicSessionManager) {
        self.store = store
        self.session = session
        host = EdgeHostingView(rootView: EdgeLyricsView(session: session, store: store, model: model))
        super.init()
        host.sizingOptions = []
        panel.contentView = host
        host.onScroll = { [weak self] in self?.scroll($0) ?? false }
        host.onClick = { [weak self] in self?.click() ?? false }
        host.contextMenu = { [weak self] in self?.menu() }
        model.collapsed = store.settings.edgeLyrics.hidden
        model.offset = model.collapsed ? model.travel : 0
        store.observe { [weak self] old, new in
            guard let self, old.edgeLyrics != new.edgeLyrics || old.theme != new.theme else { return }
            if old.edgeLyrics.hidden != new.edgeLyrics.hidden, new.edgeLyrics.hidden != self.isHidden {
                self.setHidden(new.edgeLyrics.hidden, velocity: 0, byUser: false)
            }
            self.apply()
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in self?.apply() }
        followActivity()
        apply()
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    private var settings: EdgeLyricsSettings { store.settings.edgeLyrics }
    /// Hidden, or on its way there.
    private var isHidden: Bool { model.collapsed || model.offset >= model.travel / 2 }

    // MARK: Placement

    func apply() {
        let e = settings
        panel.level = e.alwaysOnTop ? .floating : .normal
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenDisallowsTiling]
        behavior.insert(e.alwaysOnTop ? .fullScreenAuxiliary : .auxiliary)
        panel.collectionBehavior = behavior
        panel.appearance = WidgetWindowController.appearance(for: store.settings.theme)
        // Set explicitly: otherwise macOS passes events over transparent pixels (where the banner just slid away
        // from) to the window underneath, mid-swipe.
        panel.ignoresMouseEvents = false
        if let screen = EdgeLayout.screen(for: e.displayID) {
            let visible = screen.visibleFrame
            model.bannerSize = EdgeLayout.bannerSize(e, visible: visible)
            let travel = EdgeLayout.travel(e, visible: visible)
            if model.travel != travel {
                if isHidden { model.offset = travel }
                model.travel = travel
            }
            setFrame(model.collapsed ? EdgeLayout.handleFrame(e, visible: visible) : EdgeLayout.windowFrame(e, visible: visible))
        }
        applyVisibility()
    }

    private func setFrame(_ frame: CGRect) {
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    private func applyVisibility() {
        if settings.enabled && !globallyHidden { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
    }

    // MARK: Hiding and showing

    /// Lays the banner out past the edge in the full-size window, ready to slide in. Nothing visible changes.
    private func expand() {
        guard model.collapsed else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            model.offset = model.travel
            model.collapsed = false
        }
        apply()
    }

    /// Settled hidden: only the handle remains, and the banner stops rendering (and following lyrics) until shown.
    private func collapse() {
        guard !model.collapsed, model.offset >= model.travel else { return }
        model.collapsed = true
        apply()
    }

    /// Springs the banner to shown or hidden, carrying on at the swipe's speed (`velocity`, outward points per second).
    func setHidden(_ hidden: Bool, velocity: CGFloat, byUser: Bool) {
        if !hidden { expand() }
        let target = hidden ? model.travel : 0
        let distance = abs(target - model.offset)
        // SwiftUI's spring takes its starting speed as a share of the distance per second, toward the target.
        let initial = distance > 1 ? min(max((hidden ? velocity : -velocity) / distance, 0), 40) : 0
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || store.settings.lyricsReduceMotion
        let animation: Animation = reduce ? .easeOut(duration: 0.18)
            : .interpolatingSpring(mass: 1, stiffness: 230, damping: 27, initialVelocity: Double(initial))
        withAnimation(animation) { model.offset = target } completion: { [weak self] in
            if hidden { self?.collapse() }
        }
        if byUser {
            autoHidden = false
            if store.settings.edgeLyrics.hidden != hidden { store.settings.edgeLyrics.hidden = hidden }
        }
    }

    private func click() -> Bool {
        guard model.collapsed || isHidden else { return false }
        setHidden(false, velocity: 0, byUser: true)
        return true
    }

    // MARK: Two-finger swipe

    /// Trackpad scrolls over the banner or handle. A mostly horizontal one moves the banner with the fingers and, when
    /// they lift, springs it to whichever side it was headed. Vertical scrolls and mouse wheels pass through untouched.
    func scroll(_ event: NSEvent) -> Bool {
        guard settings.gestures, event.hasPreciseScrollingDeltas else { return false }
        // The momentum after lifting belongs to a swipe that has already settled.
        if !event.momentumPhase.isEmpty { return horizontal == true || swipe != nil }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            horizontal = nil
            moved = .zero
            swipe = nil
        }
        if horizontal == nil {
            moved.width += abs(event.scrollingDeltaX)
            moved.height += abs(event.scrollingDeltaY)
            guard moved.width + moved.height >= 3 else { return false }
            horizontal = moved.width > moved.height * 1.2
            if horizontal == true { beginSwipe() }
        }
        guard horizontal == true, var swipe else { return false }
        if event.phase.contains(.changed) || event.phase.contains(.began) {
            swipe.move(EdgeSwipe.fingerDX(event), at: event.timestamp)
            self.swipe = swipe
            var direct = Transaction()
            direct.disablesAnimations = true
            withTransaction(direct) { model.offset = swipe.offset }
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            setHidden(swipe.endsHidden, velocity: swipe.velocity, byUser: true)
            self.swipe = nil
            horizontal = nil
        }
        return true
    }

    private func beginSwipe() {
        expand()
        swipe = EdgeSwipe(edge: settings.edge, travel: model.travel, offset: model.offset)
    }

    // MARK: Auto-hide

    /// Watches whether timed lyrics are playing: after `autoHideDelay` seconds without, the banner slides away; it
    /// comes back when they play again, unless the user hid it. Timers only start on changes; nothing polls.
    private func followActivity() {
        let active = withObservationTracking {
            Self.isActive(session.current, session.lyrics.state)
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.followActivity() }
        }
        activityChanged(active)
    }

    /// Playing with timed lyrics, or still looking them up (a slow lookup isn't inactivity).
    static func isActive(_ playback: PlaybackSnapshot?, _ state: LyricsState) -> Bool {
        guard playback?.isPlaying == true else { return false }
        switch state {
        case .synced, .loading: return true
        default: return false
        }
    }

    private func activityChanged(_ active: Bool) {
        autoHideWork?.cancel()
        if active {
            if autoHidden && !settings.hidden { autoHidden = false; setHidden(false, velocity: 0, byUser: false) }
            return
        }
        guard settings.enabled, settings.autoHide, !isHidden else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.settings.autoHide, !self.isHidden,
                  !Self.isActive(self.session.current, self.session.lyrics.state) else { return }
            self.autoHidden = true
            self.setHidden(true, velocity: 0, byUser: false)
        }
        autoHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + settings.autoHideDelay, execute: work)
    }

    // MARK: Menu

    private func menu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(isHidden ? "Show Edge Lyrics" : "Hide Edge Lyrics") { [weak self] in
            guard let self else { return }
            self.setHidden(!self.isHidden, velocity: 0, byUser: true)
        })
        menu.addItem(ClosureMenuItem("Edge Lyrics Settings…") { [weak self] in self?.openSettings() })
        return menu
    }
}
