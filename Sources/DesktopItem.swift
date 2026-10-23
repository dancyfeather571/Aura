import AppKit
import ApplicationServices
import Observation
import SwiftUI

// The Mini Player's Desktop mode: an item drawn by Auralis that follows Finder's desktop View Options and grid.
// It isn't a Finder item (Finder offers no way to add one that animates or has controls, and Auralis creates no
// files): it reads Finder's settings and icon positions, snaps to the same grid and keeps clear of Finder's icons.

/// Finder › View › Show View Options on the desktop. Stored in Finder's preferences under undocumented keys;
/// anything missing keeps Finder's own default.
struct FinderDesktopOptions: Equatable {
    var iconSize: CGFloat = 64
    var textSize: CGFloat = 12
    var gridSpacing: CGFloat = 54
    var labelOnBottom = true
    var showItemInfo = false

    init() {}

    init(_ desktopViewSettings: [String: Any]?) {
        guard let icon = desktopViewSettings?["IconViewSettings"] as? [String: Any] else { return }
        func number(_ key: String) -> CGFloat? { (icon[key] as? NSNumber).map { CGFloat($0.doubleValue) } }
        iconSize = min(max(number("iconSize") ?? iconSize, 16), 512)
        textSize = min(max(number("textSize") ?? textSize, 10), 16)
        gridSpacing = number("gridSpacing") ?? gridSpacing
        labelOnBottom = (icon["labelOnBottom"] as? NSNumber)?.boolValue ?? labelOnBottom
        showItemInfo = (icon["showItemInfo"] as? NSNumber)?.boolValue ?? showItemInfo
    }

    static func current() -> FinderDesktopOptions {
        FinderDesktopOptions(UserDefaults(suiteName: "com.apple.finder")?.dictionary(forKey: "DesktopViewSettings"))
    }
}

/// Finder's desktop grid on one display. Positions are icon centers in screen coordinates; cells count from an
/// anchor (one of Finder's own icons when the display has any, otherwise the top-right cell Finder fills first),
/// columns to the right and rows downward.
struct DesktopGrid {
    struct Cell: Hashable { var column: Int; var row: Int }

    /// Gap between the menu bar (or the top of the visible area) and the first row's icons, as Finder draws it.
    static let topInset: CGFloat = 8
    /// The selection box drawn around the icon.
    static let iconPadding: CGFloat = 4

    let options: FinderDesktopOptions
    let pitch: CGSize
    let visible: CGRect
    let anchor: CGPoint

    init(options: FinderDesktopOptions, pitch: CGSize, visible: CGRect, icons: [CGRect]) {
        self.options = options
        self.pitch = pitch
        self.visible = visible
        let s = options.iconSize
        if let icon = icons.first(where: { visible.contains(CGPoint(x: $0.midX, y: $0.midY)) }) {
            anchor = CGPoint(x: icon.midX, y: icon.midY)
        } else if options.labelOnBottom {
            anchor = CGPoint(x: visible.maxX - pitch.width / 2, y: visible.maxY - Self.topInset - s / 2)
        } else {
            anchor = CGPoint(x: visible.maxX - pitch.width + Self.iconPadding + s / 2, y: visible.maxY - pitch.height / 2)
        }
    }

    /// Finder's cell size. The formula matches Finder at the settings measured on a real desktop (icon 76, text 10,
    /// spacing 1: 104 × 120); Finder's exact formula is undocumented, so `measured(from:)` takes precedence.
    static func estimatedPitch(_ o: FinderDesktopOptions) -> CGSize {
        // ponytail: linear guess for the spacing slider, calibrated at one point; measuring real icons replaces it.
        let extra = max(0, o.gridSpacing - 1) * 0.3
        return o.labelOnBottom
            ? CGSize(width: (o.iconSize + 2.8 * o.textSize + extra).rounded(), height: (o.iconSize + 18 + 2.6 * o.textSize + extra).rounded())
            : CGSize(width: (o.iconSize + 8 + 9 * o.textSize + extra).rounded(), height: (o.iconSize + 8 + extra).rounded())
    }

    /// The cell size from Finder's own icons: the smallest gap between icons sharing a column (or a row).
    static func pitch(_ o: FinderDesktopOptions, icons: [CGRect]) -> CGSize {
        let estimate = estimatedPitch(o)
        func smallestGap(_ along: (CGRect) -> CGFloat, sharing: (CGRect) -> CGFloat) -> CGFloat? {
            var best: CGFloat?
            for a in icons {
                for b in icons where abs(sharing(a) - sharing(b)) < 3 {
                    let gap = abs(along(a) - along(b))
                    if gap > o.iconSize * 0.5, gap < (best ?? .infinity) { best = gap }
                }
            }
            return best
        }
        return CGSize(width: smallestGap({ $0.midX }, sharing: { $0.midY }) ?? estimate.width,
                      height: smallestGap({ $0.midY }, sharing: { $0.midX }) ?? estimate.height)
    }

    func center(_ c: Cell) -> CGPoint {
        CGPoint(x: anchor.x + CGFloat(c.column) * pitch.width, y: anchor.y - CGFloat(c.row) * pitch.height)
    }

    func cell(nearest p: CGPoint) -> Cell {
        Cell(column: Int(((p.x - anchor.x) / pitch.width).rounded()), row: Int(((anchor.y - p.y) / pitch.height).rounded()))
    }

    /// The whole area the item takes in a cell: icon and label.
    func itemFrame(_ c: Cell) -> CGRect {
        let p = center(c), s = options.iconSize
        if options.labelOnBottom {
            let top = p.y + s / 2 + Self.topInset
            return CGRect(x: p.x - pitch.width / 2, y: top - pitch.height, width: pitch.width, height: pitch.height)
        }
        return CGRect(x: p.x - s / 2 - Self.iconPadding, y: p.y - pitch.height / 2, width: pitch.width, height: pitch.height)
    }

    /// The icon center of an item laid out in `frame` (the inverse of `itemFrame`).
    func iconCenter(inItem frame: CGRect) -> CGPoint {
        let s = options.iconSize
        return options.labelOnBottom
            ? CGPoint(x: frame.midX, y: frame.maxY - Self.topInset - s / 2)
            : CGPoint(x: frame.minX + Self.iconPadding + s / 2, y: frame.midY)
    }

    func isValid(_ c: Cell) -> Bool { visible.insetBy(dx: -1, dy: -1).contains(itemFrame(c)) }

    /// Cells taken by Finder's icons.
    func occupied(by icons: [CGRect]) -> Set<Cell> {
        Set(icons.map { CGPoint(x: $0.midX, y: $0.midY) }.filter { visible.insetBy(dx: -1, dy: -1).contains($0) }.map(cell(nearest:)))
    }

    /// `preferred` if it is on the display and free, otherwise the nearest free cell.
    func place(preferred: Cell, occupied: Set<Cell>) -> Cell? {
        if isValid(preferred), !occupied.contains(preferred) { return preferred }
        let columns = Int((visible.width / pitch.width).rounded(.up)) + 1, rows = Int((visible.height / pitch.height).rounded(.up)) + 1
        let target = center(preferred)
        var best: (cell: Cell, distance: CGFloat)?
        for column in -columns...columns {
            for row in -rows...rows {
                let c = Cell(column: column, row: row)
                guard isValid(c), !occupied.contains(c) else { continue }
                let p = center(c), d = hypot(p.x - target.x, p.y - target.y)
                if d < (best?.distance ?? .infinity) { best = (c, d) }
            }
        }
        return best?.cell
    }
}

/// Finder's desktop: its View Options and where its icons are. Everything is event-driven: Finder's preferences by
/// key-value observing, icons by Finder's own accessibility notifications (selection changes, items appearing and
/// disappearing) plus volume mounts, each followed by one short read. No polling, and no access to the Desktop
/// folder (which would need a privacy permission).
final class FinderDesktop: NSObject {
    private static let preferenceKeys = ["DesktopViewSettings", "ShowExternalHardDrivesOnDesktop", "ShowHardDrivesOnDesktop",
                                         "ShowRemovableMediaOnDesktop", "ShowMountedServersOnDesktop"]
    private let preferences = UserDefaults(suiteName: "com.apple.finder")
    private(set) var options = FinderDesktopOptions.current()
    /// Frames of Finder's desktop icons in screen coordinates. Empty without Accessibility access.
    private(set) var icons: [CGRect] = []
    var onChange: () -> Void = {}
    private var observer: AXObserver?
    private var observedPID: pid_t = 0
    private var reads: [DispatchWorkItem] = []
    private var tokens: [NSObjectProtocol] = []

    override init() {
        super.init()
        Self.preferenceKeys.forEach { preferences?.addObserver(self, forKeyPath: $0, options: [], context: nil) }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification,
                     NSWorkspace.didLaunchApplicationNotification] {
            tokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard name != NSWorkspace.didLaunchApplicationNotification || app?.bundleIdentifier == "com.apple.finder" else { return }
                self?.scheduleRead()
            })
        }
        readIcons()
    }

    deinit {
        Self.preferenceKeys.forEach { preferences?.removeObserver(self, forKeyPath: $0) }
        tokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let options = FinderDesktopOptions.current()
            if options != self.options { self.options = options; self.onChange() }
            self.scheduleRead() // Finder re-arranges its icons after a View Options change.
        }
    }

    /// Finder moves icons with a short animation, and a selection change comes before a drag ends: read once soon
    /// and once more after things settle.
    func scheduleRead() {
        reads.forEach { $0.cancel() }
        reads = [0.4, 1.5].map { delay in
            let work = DispatchWorkItem { [weak self] in self?.readIcons() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    private func readIcons() {
        let frames = currentIconFrames() ?? []
        if frames != icons { icons = frames; onChange() }
    }

    private func currentIconFrames() -> [CGRect]? {
        guard AXIsProcessTrusted(),
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return nil }
        let app = AXUIElementCreateApplication(finder.processIdentifier)
        guard let area = Self.children(app).first(where: { Self.string($0, kAXRoleAttribute) == "AXScrollArea" && Self.string($0, kAXDescriptionAttribute) == "desktop" }),
              let group = Self.children(area).first else { return nil }
        if observedPID != finder.processIdentifier { watch(group, pid: finder.processIdentifier) }
        // Accessibility uses top-left-origin coordinates measured from the top of the menu bar display.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return Self.children(group).filter { Self.string($0, kAXRoleAttribute) == "AXImage" }.compactMap { item in
            guard let position = Self.value(item, kAXPositionAttribute, CGPoint.zero, .cgPoint),
                  let size = Self.value(item, kAXSizeAttribute, CGSize.zero, .cgSize) else { return nil }
            return CGRect(x: position.x, y: top - position.y - size.height, width: size.width, height: size.height)
        }
    }

    private func watch(_ group: AXUIElement, pid: pid_t) {
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<FinderDesktop>.fromOpaque(refcon).takeUnretainedValue().scheduleRead()
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXCreatedNotification, kAXUIElementDestroyedNotification, kAXSelectedChildrenChangedNotification] {
            AXObserverAddNotification(created, group, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        observedPID = pid
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        return value as? [AXUIElement] ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: AnyObject?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return value as? String
    }

    private static func value<T>(_ element: AXUIElement, _ attribute: String, _ initial: T, _ type: AXValueType) -> T? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value else { return nil }
        var result = initial
        return AXValueGetValue(value as! AXValue, type, &result) ? result : nil
    }
}

// MARK: - View

@Observable
final class DesktopItemModel {
    var options = FinderDesktopOptions()
    var pitch = DesktopGrid.estimatedPitch(FinderDesktopOptions())
    var selected = false
}

/// What the desktop item's label shows.
enum DesktopLabel: String, Codable, CaseIterable { case title, artist, both, hidden }

struct DesktopItemView: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let ui: WidgetUIState
    let model: DesktopItemModel
    let actions: WidgetActions
    var margin: CGFloat = 0
    var onClick: (Int) -> Void = { _ in }

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let o = model.options
        Group {
            if o.labelOnBottom {
                VStack(spacing: 2) {
                    icon
                    label.frame(maxWidth: model.pitch.width - 4)
                }
                .padding(.top, DesktopGrid.topInset - DesktopGrid.iconPadding)
                .frame(width: model.pitch.width, height: model.pitch.height, alignment: .top)
            } else {
                HStack(spacing: 4) {
                    icon
                    label.frame(maxWidth: model.pitch.width - o.iconSize - 16, alignment: .leading)
                }
                .frame(width: model.pitch.width, height: model.pitch.height, alignment: .leading)
            }
        }
        .padding(margin)
        .animation(store.settings.animation(0.2), value: ui.hovering)
        .marqueeScope(store, .desktopItem)
    }

    private var icon: some View {
        let s = store.settings, side = model.options.iconSize
        return ZStack {
            // Finder's gray selection box. Never fully clear: fully transparent pixels let clicks through the window.
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(model.selected ? 0.22 : 0.01))
                .allowsHitTesting(false) // Clicks go to the interaction view behind.
            artwork(s, side: side).shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            if session.current != nil, s.miniDesktopControls == .always || (s.miniDesktopControls == .hover && ui.hovering) {
                TransportControls(session: session, size: max(12, side * 0.24), accent: s.miniAccentColor, spacing: 0,
                                  style: s.artworkControlStyle, plain: true, maxWidth: side - 6)
                    .padding(.horizontal, 3)
                    .background(.regularMaterial, in: Capsule())
                    .environment(\.colorScheme, .dark)
                    .transition(.opacity)
            }
        }
        .frame(width: side + DesktopGrid.iconPadding * 2, height: side + DesktopGrid.iconPadding * 2)
        .background(DesktopItemInteraction(ui: ui, hover: true, actions: actions, onClick: onClick))
    }

    @ViewBuilder
    private func artwork(_ s: Settings, side: CGFloat) -> some View {
        let layout = s.desktopLayout
        if let disc = layout.disc {
            DiscView(style: disc, artwork: session.artwork(side: side, scale: 2)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                     artworkKey: session.current?.artworkKey, side: side,
                     spins: layout.spins, timeline: SpinClock.shared.timeline,
                     label: CGFloat(s.miniVinylLabel))
                .frame(width: side, height: side)
                .allowsHitTesting(false)
        } else {
            ZStack {
                if let image = session.artwork(side: side, scale: displayScale) {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .id(session.current?.artworkKey)
                        .transition(.opacity)
                } else {
                    Rectangle().fill(.white.opacity(0.15))
                    Image(systemName: "music.note").font(.system(size: side * 0.4, weight: .light)).foregroundStyle(.white.opacity(0.8))
                }
                // Square and Rounded only: a disc's printed cover stays still.
                if s.animatedArtworkDesktop { MotionCover(session: session, shape: .square, pixels: side * displayScale) }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: side * (layout == .rounded ? 0.22 : 0.04), style: .continuous))
            .animation(s.animation(0.3), value: session.current?.artworkKey)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var label: some View {
        let s = store.settings, o = model.options
        let current = session.current
        let title = current.map { $0.title ?? "Unknown title" } ?? "Auralis"
        let artist = current.map { $0.artist ?? $0.appName } ?? "Nothing Playing"
        let selection = s.miniUsesSystemLook ? Color(nsColor: .selectedContentBackgroundColor) : s.accentColor
        if s.miniDesktopLabel != .hidden {
            VStack(alignment: o.labelOnBottom ? .center : .leading, spacing: 0) {
                switch s.miniDesktopLabel {
                case .title: Text(title).lineLimit(2)
                case .artist: Text(artist).lineLimit(2)
                case .both, .hidden:
                    MarqueeText(title, font: .system(size: o.textSize, weight: .semibold))
                    // Like Finder's item info line ("118 GB free") when that View Option is on.
                    MarqueeText(artist, font: .system(size: o.textSize, weight: .semibold)).opacity(o.showItemInfo ? 1 : 0.85)
                }
            }
            .font(.system(size: o.textSize, weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(o.labelOnBottom ? .center : .leading)
            .truncationMode(.middle)
            .shadow(color: .black.opacity(model.selected ? 0 : 0.9), radius: 1.5, y: 1)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(model.selected ? selection : .white.opacity(0.01)))
            .allowsHitTesting(false)
            .background(DesktopItemInteraction(ui: ui, hover: false, actions: actions, onClick: onClick))
        }
    }
}

/// Clicks like a Finder icon: one click selects (and drags), a double click runs `onClick(2)`; right-click opens the
/// menu. Only the icon tracks hover, so the controls appear over the artwork.
struct DesktopItemInteraction: NSViewRepresentable {
    let ui: WidgetUIState
    let hover: Bool
    let actions: WidgetActions
    let onClick: (Int) -> Void

    func makeNSView(context: Context) -> ItemView { ItemView() }

    func updateNSView(_ view: ItemView, context: Context) {
        view.ui = ui
        view.hover = hover
        view.actions = actions
        view.onClick = onClick
        view.updateTrackingAreas()
    }

    final class ItemView: NSView {
        var ui: WidgetUIState?
        var hover = false
        var actions = WidgetActions()
        var onClick: (Int) -> Void = { _ in }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            onClick(event.clickCount)
            if event.clickCount == 1, ui?.locked == false { window?.performDrag(with: event) }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            onClick(1)
            return actions.menu()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            if hover {
                addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
            }
        }

        override func mouseEntered(with event: NSEvent) { ui?.hovering = true }
        override func mouseExited(with event: NSEvent) { ui?.hovering = false }
    }
}

// MARK: - Window

final class DesktopItemController: WidgetWindowController {
    private let finder = FinderDesktop()
    private let model = DesktopItemModel()
    private var clickMonitors: [Any] = []

    init(store: SettingsStore, session: MusicSessionManager) {
        super.init(name: "Mini Player", store: store, session: session, settingsPath: \.artwork, margin: 6)
        setContent(DesktopItemView(session: session, store: store, ui: ui, model: model, actions: actions, margin: margin) { [weak self] clicks in
            self?.clicked(clicks)
        })
        finder.onChange = { [weak self] in self?.apply() }
        MacDesktop.shared.onChange { [weak self] in self?.apply() }
        apply()
    }

    override var desktopMode: Bool { true }
    override var systemLook: Bool { store.settings.miniUsesSystemLook }

    override func apply() {
        let s = store.settings
        if model.options != finder.options { model.options = finder.options }
        let pitch = DesktopGrid.pitch(finder.options, icons: finder.icons)
        if model.pitch != pitch { model.pitch = pitch }
        autoHidden = !s.miniIsDesktop || (s.miniFollowWidgetSettings && MacDesktop.shared.itemsHidden)
        if autoHidden { deselect() }
        super.apply()
    }

    override func contentSize(_ settings: Settings) -> CGSize { model.pitch }

    /// The saved cell, unless a Finder icon now takes it or it no longer fits a display: then the nearest free cell,
    /// without overwriting the saved one, so the item goes back once its cell is free again.
    override func automaticFrame(windowSize: CGSize, settings: Settings) -> CGRect? {
        let screens = ScreenGeometry.current
        guard let window = settings.artwork.placement.flatMap({ WidgetLayoutStore.frame(for: $0, size: windowSize, screens: screens) })
                ?? WidgetLayoutStore.defaultFrame(size: windowSize, screens: screens, inset: 0) else { return nil }
        return snapped(window)
    }

    /// A drop is the user's choice: snap it to the nearest free cell and remember that cell.
    override func userDidMove(_ settings: inout Settings) {
        guard let frame = snapped(panel.frame) else { return }
        settings.artwork.placement = WidgetLayoutStore.placement(for: frame, screens: ScreenGeometry.current)
        finder.scheduleRead() // The user may have just rearranged Finder's icons too.
    }

    private func snapped(_ window: CGRect) -> CGRect? {
        let item = window.insetBy(dx: margin, dy: margin)
        let point = CGPoint(x: item.midX, y: item.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.screens.first else { return nil }
        let grid = DesktopGrid(options: finder.options, pitch: model.pitch, visible: screen.visibleFrame, icons: finder.icons)
        guard let cell = grid.place(preferred: grid.cell(nearest: grid.iconCenter(inItem: item)), occupied: grid.occupied(by: finder.icons))
        else { return nil }
        return grid.itemFrame(cell).insetBy(dx: -margin, dy: -margin)
    }

    private func clicked(_ count: Int) {
        if count == 2 { session.send(.togglePlayPause) }
        select()
    }

    /// Selected until the next click anywhere else, like a Finder icon.
    private func select() {
        guard !model.selected else { return }
        model.selected = true
        let deselect: (NSEvent) -> Void = { [weak self] event in
            guard let self, event.window !== self.panel else { return }
            self.deselect()
        }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: deselect) { clickMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { deselect($0); return $0 }) { clickMonitors.append(local) }
    }

    private func deselect() {
        if model.selected { model.selected = false }
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
    }

    override func addMenuItems(to menu: NSMenu) {
        menu.addItem(ClosureMenuItem("Desktop Mode", checked: true) { [weak self] in
            self?.store.settings.setMiniMode(.floating)
        })
    }
}
