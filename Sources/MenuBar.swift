import AppKit
import Observation
import SwiftUI

/// The optional menu bar Controls and Player items. They are extra status items next to the Auralis icon, which keeps
/// its own menu. Each can be ⌘-dragged; macOS remembers their order. Right-clicking either opens the Auralis menu.
final class MenuBarController {
    private let store: SettingsStore
    private let session: MusicSessionManager
    private let makeMenu: () -> NSMenu
    private let toggleMiniPlayer: () -> Void
    private var controls: NSStatusItem?
    private var player: NSStatusItem?
    private var idle = true

    init(store: SettingsStore, session: MusicSessionManager, menu: @escaping () -> NSMenu, toggleMiniPlayer: @escaping () -> Void) {
        self.store = store
        self.session = session
        makeMenu = menu
        self.toggleMiniPlayer = toggleMiniPlayer
        store.observe { [weak self] _, _ in self?.apply() }
        trackIdle()
    }

    static func visibility(_ s: Settings, idle: Bool) -> (controls: Bool, player: Bool) {
        let shown = !(idle && s.menuBarHideWhenIdle)
        return (shown && s.menuControlsEnabled && !(s.menuPlayerEnabled && s.menuBarCombined), shown && s.menuPlayerEnabled)
    }

    /// Re-arms itself on every change of the current session; only a switch between something and nothing re-applies.
    private func trackIdle() {
        let idle = withObservationTracking { session.current == nil } onChange: { [weak self] in
            DispatchQueue.main.async { self?.trackIdle() }
        }
        guard idle != self.idle || (controls == nil && player == nil) else { return }
        self.idle = idle
        apply()
    }

    private func apply() {
        let show = Self.visibility(store.settings, idle: idle)
        // Items are created on first use and then only hidden, so a ⌘-dragged position survives toggling.
        if show.controls, controls == nil {
            controls = makeItem("AuralisControls", MenuBarControlsView(store: store, session: session)) { [weak self] x in
                self?.click(x, hasControls: true, item: nil)
            }
        }
        if show.player, player == nil {
            player = makeItem("AuralisPlayer", MenuBarPlayerView(store: store, session: session)) { [weak self] x in
                guard let self else { return }
                self.click(x, hasControls: self.store.settings.menuControlsEnabled && self.store.settings.menuBarCombined, item: self.player)
            }
        }
        controls?.isVisible = show.controls
        player?.isVisible = show.player
    }

    static let padding: CGFloat = 3

    /// The command under a click `x` points from the item's trailing edge. The compact controls are three equal
    /// buttons at the trailing edge (next, play/pause, previous from the right); each gap belongs to the button
    /// on its left, and the edge padding to the nearest button.
    static func command(atTrailingOffset x: CGFloat, size: CGFloat, spacing: CGFloat) -> PlaybackCommand? {
        let slot = Int(max(0, x - padding) / (size + spacing))
        return slot < 3 ? [PlaybackCommand.next, .togglePlayPause, .previous][slot] : nil
    }

    /// `item` is the player item, whose song info sits left of any controls.
    private func click(_ x: CGFloat, hasControls: Bool, item: NSStatusItem?) {
        let s = store.settings
        if hasControls, let command = Self.command(atTrailingOffset: x, size: s.menuControlsSize, spacing: s.menuControlsSpacing) {
            session.send(command)
        } else if let item {
            s.menuPlayerOpensMiniPlayer ? toggleMiniPlayer() : showMenu(item)
        }
    }

    private func makeItem<V: View>(_ name: String, _ view: V, onClick: @escaping (CGFloat) -> Void) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: 0)
        item.autosaveName = name
        let host = StatusItemHostingView(rootView: AnyView(view))
        host.sizingOptions = [.intrinsicContentSize]
        host.onResize = { [weak item] width in item?.length = width }
        host.onRightClick = { [weak self, weak item] in if let item { self?.showMenu(item) } }
        host.onClick = onClick
        // NSStatusBarButton takes every click inside itself without hit-testing subviews, so the SwiftUI buttons
        // would never be pressed. The view goes above the button in the item's own window instead; the button stays
        // underneath for the menu bar's highlight while the Auralis menu is open.
        if let button = item.button, let container = button.superview {
            host.frame = container.bounds
            host.autoresizingMask = [.width, .height]
            container.addSubview(host, positioned: .above, relativeTo: button)
        }
        item.length = ceil(host.intrinsicContentSize.width)
        return item
    }

    /// Opens the Auralis menu under `item`, with the menu bar's usual highlight.
    private func showMenu(_ item: NSStatusItem) {
        item.menu = makeMenu()
        item.button?.performClick(nil)
        item.menu = nil
    }
}

private final class StatusItemHostingView: NSHostingView<AnyView> {
    var onResize: (CGFloat) -> Void = { _ in }
    var onRightClick: () -> Void = {}

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Distance of the click from the item's trailing edge.
    var onClick: (CGFloat) -> Void = { _ in }

    override func rightMouseDown(with event: NSEvent) { onRightClick() }

    // The menu bar hands status item windows every click located at the window's center, so SwiftUI would press
    // whatever sits there. Clicks are dispatched from the pointer's real position instead (hover tracking does
    // get real positions, so the buttons still highlight).
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard let window else { return }
        let p = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        if bounds.contains(p) { onClick(bounds.maxX - p.x) }
    }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onResize(ceil(self.intrinsicContentSize.width))
        }
    }
}

// MARK: - Views

struct MenuBarControlsView: View {
    let store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        let s = store.settings
        HStack(spacing: 4) {
            InlineVisualizer(settings: s.menuControlsVisualizer, store: store, session: session, height: 10,
                             colors: s.menuBarColors(artwork: session.artworkColor))
            TransportControls(session: session, size: s.menuControlsSize, spacing: s.menuControlsSpacing,
                              style: s.menuControlsStyle, plain: true, compact: true)
        }
        .padding(.horizontal, MenuBarController.padding)
        .fixedSize()
        .frame(maxHeight: .infinity)
    }
}

struct MenuBarPlayerView: View {
    let store: SettingsStore
    let session: MusicSessionManager
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let s = store.settings
        let current = session.current
        let expanded = s.menuPlayerLayout == .expanded
        let colors = s.menuBarColors(artwork: session.artworkColor)
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                if s.menuPlayerShowArtwork { artwork(side: expanded ? 20 : 17) }
                info(s, current, expanded: expanded, tint: s.menuPlayerTintArtist ? colors.first : nil)
                    .frame(maxWidth: s.menuPlayerMaxWidth, alignment: .leading)
                InlineVisualizer(settings: s.menuPlayerVisualizer, store: store, session: session, height: 10, colors: colors)
            }
            .help(s.menuPlayerOpensMiniPlayer ? "Show or hide the Mini Player" : "Auralis")
            if s.menuControlsEnabled && s.menuBarCombined {
                TransportControls(session: session, size: s.menuControlsSize, spacing: s.menuControlsSpacing,
                                  style: s.menuControlsStyle, plain: true, compact: true)
            }
        }
        .padding(.horizontal, MenuBarController.padding)
        .fixedSize()
        .frame(maxHeight: .infinity)
        .marqueeScope(store, .menuBar)
    }

    @ViewBuilder
    private func info(_ s: Settings, _ current: PlaybackSnapshot?, expanded: Bool, tint: Color?) -> some View {
        let type = Typography(s, side: 0)
        let title = current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing"
        let artist = s.menuPlayerShowArtist ? current.flatMap { $0.artist ?? $0.appName } : nil
        let artistStyle = tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary)
        Group {
            if expanded {
                VStack(alignment: .leading, spacing: -1) {
                    MarqueeText(title, font: .system(size: 11, weight: type.titleWeight, design: type.design))
                    if let artist { MarqueeText(artist, font: .system(size: 9.5, design: type.design)).foregroundStyle(artistStyle) }
                }
            } else {
                // One line; the artist is dimmed so the title stays easy to pick out.
                MarqueeText(Text(title).font(.system(size: 13, weight: type.titleWeight == .regular ? .regular : .medium, design: type.design))
                            + Text(artist.map { "  \($0)" } ?? "").font(.system(size: 12, design: type.design)).foregroundStyle(artistStyle),
                            key: title + (artist ?? ""))
            }
        }
        .lineLimit(1)
        .truncationMode(s.menuPlayerTruncation.mode)
    }

    @ViewBuilder
    private func artwork(side: CGFloat) -> some View {
        Group {
            if let image = session.artwork(side: side, scale: displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note").font(.system(size: side * 0.6)).foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
    }
}

extension TextTruncation {
    var mode: Text.TruncationMode {
        switch self {
        case .end: return .tail
        case .middle: return .middle
        case .start: return .head
        }
    }
}
