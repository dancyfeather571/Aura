import AppKit
import Observation
import SwiftUI

// Edge Lyrics: the current lyric line in a banner against the left or right edge of a screen. A two-finger swipe
// toward the edge slides it away, leaving a small handle; swiping in anywhere in the reveal zone around the handle
// (or clicking there) brings it back. Dragging the banner moves it along the edge; dragging its edges resizes it,
// up to the whole screen, where it opens Unified Player (UnifiedPlayer.swift).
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

    /// How close to the banner's inner side, top or bottom a drag resizes it rather than moving it.
    static let gripWidth: CGFloat = 8

    /// Never shorter than one row of the line being sung (grown a little while sung). Other lines, and the artwork,
    /// only show when there's room for them; a line too long for the banner is set smaller.
    static func minHeight(_ e: EdgeLyricsSettings) -> CGFloat { (e.fontSize * 1.4 + 24).rounded(.up) }

    /// The artwork's side in a banner `size` big: 44 points as before, growing with large banners, and left out
    /// (0) when the banner is too small for it to fit whole.
    static func artworkSide(_ size: CGSize) -> CGFloat {
        let side = min(size.height - 24, max(44, min(size.width * 0.2, size.height * 0.3)), 180)
        return side >= 28 && size.width >= 220 ? side.rounded() : 0
    }

    /// The banner is as large as the screen allows, give or take: dragging it there opens Unified Player.
    static func fillsScreen(_ e: EdgeLyricsSettings, visible: CGRect) -> Bool {
        let size = bannerSize(e, visible: visible)
        return size.width >= visible.width - inset * 2 - 40 && size.height >= visible.height - inset * 2 - 40
    }

    /// The Unified Player button, in the banner's top inner corner (banner coordinates, y up).
    static func expandButton(in banner: CGRect, edge: ScreenEdge) -> CGRect {
        let side: CGFloat = 22
        let x = edge == .right ? banner.minX + 8 : banner.maxX - 8 - side
        return CGRect(x: x, y: banner.maxY - 8 - side, width: side, height: side)
    }

    static func bannerSize(_ e: EdgeLyricsSettings, visible: CGRect) -> CGSize {
        CGSize(width: max(1, min(e.width, visible.width - inset * 2)).rounded(),
               height: max(1, min(max(e.height, minHeight(e)), visible.height - inset * 2)).rounded())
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

    /// The window while hidden: a strip against the edge around the handle, level with the banner's middle. Swipes
    /// and clicks anywhere in it reveal the banner; only the handle in its middle is drawn. Everything in it is ours,
    /// so it stays a narrow strip: an app's scroll bar under it can't be scrolled there.
    static func zoneFrame(_ e: EdgeLyricsSettings, visible: CGRect) -> CGRect {
        let banner = windowFrame(e, visible: visible)
        let size = switch e.revealZone {
        case .handle: handle
        case .medium: CGSize(width: 64, height: max(160, banner.height + 48))
        case .large: CGSize(width: 96, height: max(280, banner.height + 160))
        }
        let height = min(size.height, visible.height)
        let x = e.edge == .right ? visible.maxX - size.width : visible.minX
        let y = min(max(banner.midY - height / 2, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y.rounded(), width: size.width, height: height)
    }

    /// The vertical position that puts a banner `height` tall at `minY`: the inverse of `windowFrame`.
    static func position(minY: CGFloat, height: CGFloat, visible: CGRect, current: Double) -> Double {
        let free = visible.height - inset * 2 - height
        return free > 0 ? min(max((minY - visible.minY - inset) / free, 0), 1) : current
    }

    /// Which part of the banner (`banner`, in the same coordinates as `p`) a drag starting at `p` takes hold of.
    static func grip(at p: CGPoint, banner: CGRect, edge: ScreenEdge) -> EdgeGrip {
        EdgeGrip(side: edge == .right ? p.x < banner.minX + gripWidth : p.x > banner.maxX - gripWidth,
                 top: p.y > banner.maxY - gripWidth, bottom: p.y < banner.minY + gripWidth)
    }

    /// The settings after dragging `grip` by `delta` (screen points, y up) from where `start` placed the banner.
    /// The side away from the screen edge sets the width; the top or bottom sets the height, the opposite one
    /// staying put; the body moves the banner along the edge.
    static func dragged(_ start: EdgeLyricsSettings, grip: EdgeGrip, by delta: CGSize, visible: CGRect) -> EdgeLyricsSettings {
        var e = start
        let frame = windowFrame(start, visible: visible)
        if grip.side {
            let width = frame.width - inset + (start.edge == .right ? -delta.width : delta.width)
            e.width = min(max(width, EdgeLyricsSettings.widthRange.lowerBound), EdgeLyricsSettings.widthRange.upperBound,
                          visible.width - inset * 2)
        }
        guard grip.top || grip.bottom || grip.isBody else { return e }
        var minY = frame.minY + (grip.isBody ? delta.height : 0)
        var height = frame.height
        if grip.top || grip.bottom {
            let range = EdgeLyricsSettings.heightRange
            height = min(max(frame.height + (grip.top ? delta.height : -delta.height), max(range.lowerBound, minHeight(start))),
                         range.upperBound, visible.height - inset * 2)
            if grip.bottom { minY = frame.maxY - height }
            e.height = height
        }
        e.verticalPosition = position(minY: minY, height: height, visible: visible, current: start.verticalPosition)
        return e
    }

    /// How far the banner slides to leave the screen.
    static func travel(_ e: EdgeLyricsSettings, visible: CGRect) -> CGFloat { bannerSize(e, visible: visible).width + inset }

    /// The chosen display, or the main one (the one with the menu bar) while it's disconnected.
    static func screen(for displayID: UInt32, in screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        screens.first { displayID != 0 && ScreenGeometry.id(of: $0) == displayID } ?? screens.first
    }
}

/// The edges of the banner a pointer drag holds: none of them means the body.
struct EdgeGrip: Equatable {
    var side = false
    var top = false
    var bottom = false
    var isBody: Bool { !side && !top && !bottom }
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
    /// Hidden and settled: the window is only the reveal zone, and the banner isn't rendered at all.
    var collapsed = false
    /// From the window's top to the banner's, and to the handle's: the window can be taller than the banner.
    var bannerTop: CGFloat = 0
    var handleTop: CGFloat = 0
    /// The pointer is over the banner: shows the Unified Player button.
    var hovering = false
    /// The edge or corner a drag from the pointer would resize, shown with a grabber.
    var hoverGrip: EdgeGrip?
    /// Unified Player is showing: nothing here renders until it closes.
    var suspended = false
}

struct EdgeLyricsView: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let model: EdgeLyricsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let e = store.settings.edgeLyrics
        let right = e.edge == .right
        ZStack(alignment: right ? .topTrailing : .topLeading) {
            if !model.collapsed && !model.suspended {
                banner(e)
                    .padding(right ? .trailing : .leading, EdgeLayout.inset)
                    .padding(.top, model.bannerTop)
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
                .padding(.top, model.handleTop)
                .opacity(model.collapsed ? 1 : Double(min(max(model.offset / max(model.travel, 1), 0), 1)))
                .accessibilityLabel("Show Edge Lyrics")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? .topTrailing : .topLeading)
    }

    private func banner(_ e: EdgeLyricsSettings) -> some View {
        let size = model.bannerSize
        let shape = RoundedRectangle(cornerRadius: min(e.cornerRadius, size.height / 2), style: .continuous)
        let side = e.showArtwork && session.artwork != nil ? EdgeLayout.artworkSide(size) : 0
        return HStack(spacing: 12) {
            if side > 0, let artwork = session.artwork {
                Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: side * 0.18, style: .continuous))
            }
            // Lines wrap at exactly the room left beside the artwork, and as many as fit the height show.
            EdgeLyricLines(session: session, settings: store.settings, reduceMotion: reduceMotion,
                           room: CGSize(width: max(40, size.width - 32 - (side > 0 ? side + 12 : 0)), height: size.height - 24))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .background {
            Group {
                if e.blur { BackdropView(style: .glass, cornerRadius: e.cornerRadius) } else { Color(nsColor: .windowBackgroundColor) }
            }
            .opacity(e.backgroundOpacity)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .overlay(alignment: e.edge == .right ? .topLeading : .topTrailing) {
            // Opens Unified Player; the controller takes the click (`EdgeLayout.expandButton`).
            if model.hovering && size.width >= 160 && size.height >= 56 {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(.regularMaterial, in: Circle())
                    .padding(8)
                    .transition(.opacity)
                    .help("Unified Player")
                    .accessibilityLabel("Open Unified Player")
            }
        }
        .overlay { if let grip = model.hoverGrip { GripHint(grip: grip, right: e.edge == .right, size: size) } }
        .animation(.easeOut(duration: 0.15), value: model.hovering)
        .animation(.easeOut(duration: 0.12), value: model.hoverGrip)
    }
}

/// Grabbers on the edges a drag would resize, like a window's resize affordance.
private struct GripHint: View {
    let grip: EdgeGrip
    let right: Bool
    let size: CGSize

    var body: some View {
        let bar = Capsule().fill(.primary.opacity(0.55)).shadow(color: .black.opacity(0.3), radius: 1)
        ZStack {
            if grip.side {
                bar.frame(width: 4, height: min(48, size.height * 0.4))
                    .frame(maxWidth: .infinity, alignment: right ? .leading : .trailing).padding(.horizontal, 2)
            }
            if grip.top || grip.bottom {
                bar.frame(width: min(64, size.width * 0.4), height: 4)
                    .frame(maxHeight: .infinity, alignment: grip.top ? .top : .bottom).padding(.vertical, 2)
            }
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

/// Which lines fit around the one being sung, measured with the same Core Text layout the lines draw with.
enum EdgeLyricFit {
    /// The lines shown, from `count` lines whose heights `height` gives, `spacing` apart, in `available` points.
    /// `current` (-1 before the first line, for the ♪ placeholder) always shows; then lines are added one at a
    /// time, next and previous in turn, while each fits whole. A side that has no room left stops growing.
    static func range(current: Int, count: Int, spacing: CGFloat, available: CGFloat, height: (Int) -> CGFloat) -> ClosedRange<Int> {
        var lo = current, hi = current, used = height(current)
        var open = (next: true, previous: true), nextTurn = true
        while open.next || open.previous {
            let next = open.next && (nextTurn || !open.previous)
            let i = next ? hi + 1 : lo - 1
            if i >= 0, i < count, used + spacing + height(i) <= available {
                used += spacing + height(i)
                if next { hi = i } else { lo = i }
                nextTurn.toggle()
            } else if next {
                open.next = false
            } else {
                open.previous = false
            }
        }
        return lo...hi
    }

    /// The text size at which `text` fits `room` (at most `size`, at least half of it): unusually long lines are set
    /// smaller rather than cut off.
    static func size(for text: String, look: LyricLook, room: CGSize) -> CGFloat {
        var fitted = look
        while fitted.size > max(10, look.size * 0.5),
              LyricTextLayout.cached(text, look: fitted, width: room.width).size.height > room.height {
            fitted.size -= 1
        }
        return fitted.size
    }

    /// The lines to show and the look to draw them with (smaller only if the line being sung wouldn't fit).
    static func shown(lines: [LyricLine], current: Int?, look: LyricLook, room: CGSize, others: Bool) -> (range: ClosedRange<Int>, look: LyricLook) {
        var look = look
        let i = current ?? -1
        if i >= 0 { look.size = EdgeLyricFit.size(for: LyricLineLayerView.shown(lines[i]), look: look, room: room) }
        func height(_ j: Int) -> CGFloat {
            j < 0 ? look.size * 1.4 : LyricTextLayout.cached(LyricLineLayerView.shown(lines[j]), look: look, width: room.width).size.height
        }
        guard others else { return (i...i, look) }
        return (EdgeLyricFit.range(current: i, count: lines.count, spacing: look.lineSpacing, available: room.height, height: height), look)
    }
}

/// The line being sung (with the shared highlight) and as many lines around it as the banner has room for.
private struct EdgeLyricLines: View {
    let session: MusicSessionManager
    let settings: Settings
    let reduceMotion: Bool
    let room: CGSize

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
                    let shown = EdgeLyricFit.shown(lines: lines, current: i, look: look, room: room, others: e.showNext)
                    VStack(alignment: .leading, spacing: shown.look.lineSpacing) {
                        ForEach(Array(shown.range), id: \.self) { j in
                            Group {
                                if j >= 0 {
                                    LyricLineView(line: lines[j], next: j + 1 < lines.count ? lines[j + 1].time : nil, look: shown.look,
                                                  playback: j == i ? playback : nil)
                                        .equatable()
                                } else {
                                    Text("♪").font(.system(size: shown.look.size, weight: .semibold)).foregroundStyle(.secondary)
                                        .frame(height: shown.look.size * 1.4)
                                }
                            }
                            .transition(still ? .identity : .opacity)
                        }
                    }
                    // Not clipped here: the line grows a little while sung, into the banner's padding.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .animation(still ? nil : .spring(duration: 0.3 + 0.3 * look.smoothness, bounce: 0.1), value: i)
                    .animation(still ? nil : .easeOut(duration: 0.2), value: shown.range)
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

/// Hands two-finger scrolls, clicks and drags to the controller before SwiftUI sees them.
final class EdgeHostingView: NSHostingView<EdgeLyricsView> {
    var onScroll: (NSEvent) -> Bool = { _ in false }
    var onMouseDown: (NSEvent) -> Void = { _ in }
    var onMouseDragged: () -> Void = {}
    var onMouseUp: () -> Void = {}
    var onMouseMoved: (NSEvent) -> Void = { _ in }
    var onHover: (Bool) -> Void = { _ in }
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
        onMouseDown(event)
        if NSCursor.current == .openHand { NSCursor.closedHand.set() }
    }
    override func mouseDragged(with event: NSEvent) { onMouseDragged() }
    override func mouseUp(with event: NSEvent) { onMouseUp() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) {
        onHover(false)
        NSCursor.arrow.set()
    }

    override func mouseMoved(with event: NSEvent) { onMouseMoved(event) }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }
}

final class EdgeLyricsController: NSObject {
    private let store: SettingsStore
    private let session: MusicSessionManager
    let panel = WidgetPanel()
    let model = EdgeLyricsModel()
    let host: EdgeHostingView
    var openSettings: () -> Void = {}
    var openUnified: () -> Void = {}
    /// The global show/hide shortcut.
    var globallyHidden = false { didSet { applyVisibility() } }

    private var swipe: EdgeSwipe?
    /// Per gesture: nil until the fingers have moved enough to tell; then whether it's a horizontal swipe (ours).
    private var horizontal: Bool?
    private var moved = CGSize.zero
    /// The fingers' rightward travel so far this gesture, before it's known to be horizontal.
    private var movedDX: CGFloat = 0
    /// Swiping in from the reveal zone: until it settles the window covers both the zone and the banner, so the
    /// fingers can start anywhere in the zone and the rest of the swipe still lands here.
    private var revealing = false
    /// A pointer drag on the banner: which part, where it started (screen points) and the settings it started from.
    private var drag: (grip: EdgeGrip, from: CGPoint, start: EdgeLyricsSettings)?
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
        host.onMouseDown = { [weak self] in self?.mouseDown($0) }
        host.onMouseDragged = { [weak self] in self?.mouseDragged() }
        host.onMouseUp = { [weak self] in self?.mouseUp() }
        host.onHover = { [weak self] in
            self?.model.hovering = $0
            if !$0 { self?.model.hoverGrip = nil }
        }
        host.onMouseMoved = { [weak self] in self?.mouseMoved($0) }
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
            let banner = EdgeLayout.windowFrame(e, visible: visible)
            let zone = EdgeLayout.zoneFrame(e, visible: visible)
            let frame = model.collapsed ? zone : revealing ? banner.union(zone) : banner
            model.bannerTop = frame.maxY - banner.maxY
            model.handleTop = min(max((frame.maxY - banner.midY - EdgeLayout.handle.height / 2).rounded(), 0),
                                  frame.height - EdgeLayout.handle.height)
            setFrame(frame)
        }
        applyVisibility()
    }

    private func setFrame(_ frame: CGRect) {
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    private func applyVisibility() {
        if settings.enabled && !globallyHidden && !suspended { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
    }

    /// While Unified Player shows: out of sight and not rendering, its settings (hidden or not, size, place) untouched.
    var suspended = false {
        didSet {
            guard suspended != oldValue else { return }
            model.suspended = suspended
            model.hovering = false
            drag = nil
            applyVisibility()
        }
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
            guard let self, self.swipe == nil else { return }
            if hidden { self.collapse() }
            if self.revealing { self.revealing = false; self.apply() }
        }
        if byUser {
            autoHidden = false
            if store.settings.edgeLyrics.hidden != hidden { store.settings.edgeLyrics.hidden = hidden }
        }
    }

    // MARK: Pointer

    /// A click while hidden brings the banner back; on the shown banner, a drag resizes or moves it.
    private func mouseDown(_ event: NSEvent) {
        drag = nil
        if model.collapsed || isHidden { return setHidden(false, velocity: 0, byUser: true) }
        guard swipe == nil else { return }
        let p = event.locationInWindow
        if model.hovering, EdgeLayout.expandButton(in: bannerRect, edge: settings.edge).contains(p) { return openUnified() }
        guard let grip = grip(at: p) else { return }
        drag = (grip, NSEvent.mouseLocation, settings)
    }

    /// A resize that ends with the banner filling the screen opens Unified Player; the banner keeps the size it had
    /// before, for when Unified Player closes.
    private func mouseUp() {
        defer { drag = nil; model.hoverGrip = nil }
        guard let drag, !drag.grip.isBody, let screen = EdgeLayout.screen(for: settings.displayID),
              EdgeLayout.fillsScreen(settings, visible: screen.visibleFrame),
              !EdgeLayout.fillsScreen(drag.start, visible: screen.visibleFrame) else { return }
        store.settings.edgeLyrics = drag.start
        openUnified()
    }

    private func mouseDragged() {
        guard let drag, let screen = EdgeLayout.screen(for: drag.start.displayID) else { return }
        let p = NSEvent.mouseLocation
        let next = EdgeLayout.dragged(drag.start, grip: drag.grip, by: CGSize(width: p.x - drag.from.x, height: p.y - drag.from.y),
                                      visible: screen.visibleFrame)
        if next != settings { store.settings.edgeLyrics = next }
    }

    /// The banner in window coordinates (y up), wherever it sits in the window.
    private var bannerRect: CGRect {
        let size = model.bannerSize
        let x = settings.edge == .right ? 0 : EdgeLayout.inset
        return CGRect(x: x, y: panel.frame.height - model.bannerTop - size.height, width: size.width, height: size.height)
    }

    /// What a drag from `p` (window coordinates) would hold: an edge or corner, the body, or nothing.
    private func grip(at p: CGPoint) -> EdgeGrip? {
        guard !model.collapsed, !isHidden, bannerRect.contains(p),
              !(model.hovering && EdgeLayout.expandButton(in: bannerRect, edge: settings.edge).contains(p)) else { return nil }
        let grip = settings.resizable ? EdgeLayout.grip(at: p, banner: bannerRect, edge: settings.edge) : EdgeGrip()
        return grip.isBody && !settings.dragToMove ? nil : grip
    }

    /// Shows which edge a drag would resize. macOS only lets the active app set the pointer, and the banner never
    /// activates Auralis, so the banner draws a grabber on that edge; the resize cursor itself shows only while
    /// Auralis happens to be active (Settings open, say).
    private func mouseMoved(_ event: NSEvent) {
        guard drag == nil else { return }
        let grip = grip(at: event.locationInWindow)
        let edgeGrip = grip.flatMap { $0.isBody ? nil : $0 }
        if model.hoverGrip != edgeGrip { model.hoverGrip = edgeGrip }
        (grip.map { $0.isBody ? NSCursor.openHand : Self.cursor($0, right: settings.edge == .right) } ?? .arrow).set()
    }

    /// macOS's own window-resize cursor for that edge or corner (macOS 15 and later), else the closest classic one.
    private static func cursor(_ grip: EdgeGrip, right: Bool) -> NSCursor {
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition = switch (grip.top, grip.bottom, grip.side) {
            case (true, _, true): right ? .topLeft : .topRight
            case (_, true, true): right ? .bottomLeft : .bottomRight
            case (true, _, _): .top
            case (_, true, _): .bottom
            default: right ? .left : .right
            }
            return .frameResize(position: position, directions: .all)
        }
        return grip.side && !(grip.top || grip.bottom) ? .resizeLeftRight : grip.side ? .crosshair : .resizeUpDown
    }

    // MARK: Two-finger swipe

    /// Trackpad scrolls over the banner or handle. A mostly horizontal one moves the banner with the fingers and, when
    /// they lift, springs it to whichever side it was headed. Vertical scrolls and mouse wheels pass through untouched.
    func scroll(_ event: NSEvent) -> Bool {
        guard settings.gestures, event.hasPreciseScrollingDeltas, drag == nil else { return false }
        // The momentum after lifting belongs to a swipe that has already settled.
        if !event.momentumPhase.isEmpty { return horizontal == true || swipe != nil }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            horizontal = nil
            moved = .zero
            movedDX = 0
            swipe = nil
        }
        if horizontal == nil {
            moved.width += abs(event.scrollingDeltaX)
            moved.height += abs(event.scrollingDeltaY)
            movedDX += EdgeSwipe.fingerDX(event)
            guard moved.width + moved.height >= 3 else { return false }
            // While hidden, only a swipe in from the edge counts: one toward it has nothing to hide.
            let inward = settings.edge == .right ? movedDX < 0 : movedDX > 0
            horizontal = moved.width > moved.height * 1.2 && (inward || !isHidden)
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
        if model.collapsed { revealing = true }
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
        menu.addItem(ClosureMenuItem("Open Unified Player") { [weak self] in self?.openUnified() })
        menu.addItem(ClosureMenuItem("Edge Lyrics Settings…") { [weak self] in self?.openSettings() })
        return menu
    }
}
