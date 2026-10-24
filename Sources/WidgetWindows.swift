import AppKit
import SwiftUI

/// Borderless, transparent, non-activating panel that never takes keyboard focus.
final class WidgetPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false // Shadows and glow are drawn by SwiftUI inside the transparent margin.
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@Observable
final class WidgetUIState {
    var hovering = false
    var locked = false
}

struct WidgetActions {
    var menu: () -> NSMenu? = { nil }
    var beginResize: () -> Void = {}
    var resize: (CGSize) -> Void = { _ in }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", checked: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }
}

/// Reports pointer moves anywhere over the window, Auralis active or not, so the margin can stop taking clicks.
private final class WidgetHostingView: NSHostingView<AnyView> {
    var onMouseMoved: () -> Void = {}

    required init(rootView: AnyView) { super.init(rootView: rootView) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onMouseMoved()
    }
}

/// Shared window behavior for both widgets. Subclasses provide the content size, optional automatic
/// placement, and resizing rules.
class WidgetWindowController: NSObject, NSWindowDelegate {
    let panel = WidgetPanel()
    let store: SettingsStore
    let session: MusicSessionManager
    let ui = WidgetUIState()
    let margin: CGFloat
    let name: String
    var openSettings: () -> Void = {}
    /// Global show/hide toggle (shortcut / menu bar) layered on top of each widget's own `enabled` flag.
    var globallyHidden = false { didSet { applyVisibility() } }
    /// Hidden because the thing it accompanies is hidden (the Dock companion while the Dock is hidden).
    var autoHidden = false
    /// Stood down while Unified Player shows: out of sight, its content released so nothing renders or follows
    /// lyrics behind the fullscreen player. Settings and the window's frame are untouched, so it comes back as it was.
    var suspended = false {
        didSet {
            guard suspended != oldValue else { return }
            host.rootView = suspended ? AnyView(EmptyView()) : content
            if suspended { panel.orderOut(nil) } else { applyVisibility() }
        }
    }

    private let settingsPath: WritableKeyPath<Settings, WidgetWindowSettings>
    private let host = WidgetHostingView(rootView: AnyView(EmptyView()))
    private var content = AnyView(EmptyView())
    private var applyingFrame = false
    private var transitioning = false
    private var resizeStart: Settings?
    private var screenObserver: NSObjectProtocol?
    private var screenWork: DispatchWorkItem?
    private var pendingMove: DispatchWorkItem?
    private var wantsVisible = false
    private var pointerMonitor: Any?

    init(name: String, store: SettingsStore, session: MusicSessionManager,
         settingsPath: WritableKeyPath<Settings, WidgetWindowSettings>, margin: CGFloat) {
        self.name = name
        self.store = store
        self.session = session
        self.settingsPath = settingsPath
        self.margin = margin
        super.init()
        host.sizingOptions = [] // The controller owns the window size.
        panel.contentView = host
        panel.delegate = self
        host.onMouseMoved = { [weak self] in self?.updateClickRegion() }
        store.observe { [weak self] _, _ in self?.apply() }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            self?.scheduleScreenRefresh()
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
    }

    func setContent<V: View>(_ view: V) {
        content = AnyView(view)
        if !suspended { host.rootView = content }
    }

    var windowSettings: WidgetWindowSettings {
        get { store.settings[keyPath: settingsPath] }
        set { store.settings[keyPath: settingsPath] = newValue }
    }

    var actions: WidgetActions {
        WidgetActions(menu: { [weak self] in self?.makeMenu() },
                      beginResize: { [weak self] in self?.resizeStart = self?.store.settings },
                      resize: { [weak self] delta in
                          guard let self, let start = self.resizeStart else { return }
                          self.resize(from: start, delta: delta)
                      })
    }

    // MARK: Subclass hooks

    func contentSize(_ settings: Settings) -> CGSize { CGSize(width: 200, height: 200) }
    /// Return a frame to override the saved placement (Dock auto-placement).
    func automaticFrame(windowSize: CGSize, settings: Settings) -> CGRect? { nil }
    func resize(from start: Settings, delta: CGSize) {}
    func resetLayout(_ settings: inout Settings) {}
    func userDidMove(_ settings: inout Settings) {}
    func addMenuItems(to menu: NSMenu) {}
    /// Called when displays, the Dock, or running apps change, before the frame is re-derived.
    func geometryDidChange() {}
    /// Part of the desktop instead of a floating window (the Mini Player's Desktop Widget mode).
    var desktopMode: Bool { false }
    /// Light/dark from macOS whatever the Appearance theme.
    var systemLook: Bool { false }
    /// How far in from the window's edge clicks are taken: the transparent margin the shadow and glow are drawn in.
    var clickableInset: CGFloat { margin }

    // MARK: Applying settings

    func apply() {
        let w = windowSettings
        let desktop = desktopMode
        switch desktop ? .desktop : w.layer {
        // Just above the Finder's desktop icons (whose full-screen window would otherwise take every click) and
        // below all app windows.
        case .desktop: panel.level = Self.desktopLevel
        case .normal: panel.level = .normal
        case .floating: panel.level = .floating
        }
        var behavior: NSWindow.CollectionBehavior = [.ignoresCycle, .fullScreenDisallowsTiling]
        if w.allSpaces || (w.overFullscreen && !desktop) { behavior.insert(.canJoinAllSpaces) }
        // Stationary: stays put like the wallpaper in Mission Control and when windows move aside to show the desktop.
        if desktop || w.layer == .desktop { behavior.insert(.stationary) }
        if w.overFullscreen && !desktop {
            behavior.formUnion([.fullScreenAuxiliary, .canJoinAllApplications])
        } else {
            behavior.insert(.auxiliary) // Utility window: stays out of Stage Manager sets.
        }
        panel.collectionBehavior = behavior
        updateClickRegion()
        if ui.locked != w.locked { ui.locked = w.locked }
        panel.appearance = systemLook ? MacDesktop.systemAppearance : Self.appearance(for: store.settings.theme)
        applyFrame()
        applyVisibility()
    }

    static let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    static func appearance(for theme: Theme) -> NSAppearance? {
        switch theme {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    func applyFrame() {
        guard pendingMove == nil, !transitioning else { return } // The user is dragging, or a transition owns the frame.
        let settings = store.settings
        let content = contentSize(settings)
        let size = CGSize(width: content.width + margin * 2, height: content.height + margin * 2)
        let screens = ScreenGeometry.current
        var frame = automaticFrame(windowSize: size, settings: settings)
        if frame == nil, let placement = windowSettings.placement {
            frame = WidgetLayoutStore.frame(for: placement, size: size, screens: screens, allowance: margin)
        }
        if frame == nil, let fallback = WidgetLayoutStore.defaultFrame(size: size, screens: screens) {
            frame = fallback
            windowSettings.placement = WidgetLayoutStore.placement(for: fallback, screens: screens) // Re-enters apply(); harmless.
        }
        guard let frame = frame.map({ $0.integral }), frame != panel.frame else { return }
        if panel.isVisible, panel.alphaValue > 0,
           let from = WidgetLayoutStore.placement(for: panel.frame, screens: screens)?.displayID,
           let to = WidgetLayoutStore.placement(for: frame, screens: screens)?.displayID, from != to {
            return moveAcrossDisplays(to: frame)
        }
        applyingFrame = true
        panel.setFrame(frame, display: true)
        applyingFrame = false
    }

    /// With "Displays have separate Spaces" (the macOS default) a window can't straddle two displays, so sliding
    /// it across would be cut off at the display edge mid-way. Fade out, move while invisible, then fade in with a short
    /// rise on the new display. Only the window's alpha and frame animate; the content isn't re-rendered.
    private func moveAcrossDisplays(to frame: CGRect) {
        transitioning = true
        let duration = 0.18 / max(0.25, store.settings.animationSpeed)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.applyingFrame = true
            self.panel.setFrame(frame.offsetBy(dx: 0, dy: AccessibilityDisplay.shared.reduceMotion ? 0 : -8), display: false)
            self.applyingFrame = false
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration * 1.5
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                if self.wantsVisible { self.panel.animator().alphaValue = CGFloat(self.windowSettings.opacity) }
                self.panel.animator().setFrame(frame, display: true)
            }, completionHandler: { [weak self] in
                self?.transitioning = false
                self?.applyFrame() // Settle on anything that changed meanwhile.
            })
        })
    }

    func applyVisibility() {
        let show = windowSettings.enabled && !globallyHidden && !autoHidden && !suspended
        let opacity = CGFloat(windowSettings.opacity)
        let duration = 0.2 / max(0.25, store.settings.animationSpeed)
        wantsVisible = show
        watchPointer(show)
        if show {
            if !panel.isVisible {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                panel.animator().alphaValue = opacity
            }
        } else if panel.isVisible {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = duration
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, !self.wantsVisible else { return }
                self.panel.orderOut(nil)
            })
        }
    }

    /// Moves over other apps, and over this window's margin while it ignores the mouse, go to other apps: a global
    /// monitor sees them. Only while the widget shows; a hidden or disabled one needs no pointer at all.
    private func watchPointer(_ on: Bool) {
        if on, pointerMonitor == nil {
            pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in self?.updateClickRegion() }
        } else if !on, let monitor = pointerMonitor {
            NSEvent.removeMonitor(monitor)
            pointerMonitor = nil
        }
    }

    /// Display connected/disconnected, resolution or Dock changed: re-derive the frame from saved settings.
    /// The saved placement is not overwritten, so a widget returns to its monitor when it is reconnected.
    func scheduleScreenRefresh() {
        screenWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.geometryDidChange()
            self?.applyFrame()
        }
        screenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// The window server passes clicks through only fully transparent pixels, so the shadow and glow in the margin
    /// would catch clicks meant for the window underneath. While the pointer is over the margin the window ignores the
    /// mouse instead. Not while a button is held: a drag or resize keeps the pointer until it ends.
    func updateClickRegion(at point: NSPoint = NSEvent.mouseLocation) {
        let clickThrough = windowSettings.clickThrough
        guard clickThrough || NSEvent.pressedMouseButtons == 0 else { return }
        let ignore = clickThrough || !panel.frame.insetBy(dx: clickableInset, dy: clickableInset).contains(point)
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
        if ignore && ui.hovering { ui.hovering = false }
    }

    /// The window can move or grow under a pointer that stays still.
    func windowDidResize(_ notification: Notification) { updateClickRegion() }

    /// Fires continuously while dragging; persist once the window has been still for a moment.
    func windowDidMove(_ notification: Notification) {
        updateClickRegion()
        guard !applyingFrame, !transitioning else { return }
        pendingMove?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingMove = nil
            var settings = self.store.settings
            settings[keyPath: self.settingsPath].placement = WidgetLayoutStore.placement(for: self.panel.frame, screens: ScreenGeometry.current)
            self.userDidMove(&settings)
            self.store.settings = settings
        }
        pendingMove = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    // MARK: Context menu

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let w = windowSettings
        menu.addItem(ClosureMenuItem(w.locked ? "Unlock Position" : "Lock Position") { [weak self] in
            self?.windowSettings.locked.toggle()
        })
        menu.addItem(ClosureMenuItem("Enable Click-Through") { [weak self] in self?.confirmClickThrough() })
        addMenuItems(to: menu)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Reset Position and Size") { [weak self] in
            guard let self else { return }
            var settings = self.store.settings
            settings[keyPath: self.settingsPath].placement = nil
            self.resetLayout(&settings)
            self.store.settings = settings
        })
        menu.addItem(ClosureMenuItem("Hide \(name)") { [weak self] in self?.windowSettings.enabled = false })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Settings…") { [weak self] in self?.openSettings() })
        return menu
    }

    private func confirmClickThrough() {
        let alert = NSAlert()
        alert.messageText = "Enable click-through for the \(name)?"
        alert.informativeText = "Clicks will pass through the widget to the windows below it. To interact with it again, choose “Disable Click-Through” from the Auralis menu bar icon, or turn it off in Settings."
        alert.addButton(withTitle: "Enable Click-Through")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { windowSettings.clickThrough = true }
    }
}

/// What macOS says about the desktop. There is no public API for the desktop item settings (System Settings ›
/// Desktop & Dock › Show Items); they are read from the Window Manager's preferences, whose keys are undocumented, so
/// anything missing reads as "show". Changes arrive by key-value observing (cfprefsd forwards other processes'
/// writes), and appearance changes by the distributed notification macOS posts: no polling.
final class MacDesktop: NSObject {
    static let shared = MacDesktop()
    private static let keys = ["GloballyEnabled", "StandardHideDesktopIcons", "HideDesktop"]
    private let windowManager = UserDefaults(suiteName: "com.apple.WindowManager")
    private var handlers: [() -> Void] = []

    private override init() {
        super.init()
        Self.keys.forEach { windowManager?.addObserver(self, forKeyPath: $0, options: [], context: nil) }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
                                                            object: nil, queue: .main) { [weak self] _ in self?.changed() }
    }

    func onChange(_ handler: @escaping () -> Void) { handlers.append(handler) }

    /// "Show Items: On Desktop" (or "In Stage Manager" while Stage Manager is on) is off.
    var itemsHidden: Bool {
        guard let d = windowManager else { return false }
        return d.bool(forKey: d.bool(forKey: "GloballyEnabled") ? "HideDesktop" : "StandardHideDesktopIcons")
    }

    /// The macOS light/dark setting, also while Auralis's own theme overrides the app's appearance.
    static var systemAppearance: NSAppearance? {
        NSAppearance(named: UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .darkAqua : .aqua)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [weak self] in self?.changed() }
    }

    private func changed() { handlers.forEach { $0() } }
}

final class ArtworkWidgetController: WidgetWindowController {
    init(store: SettingsStore, session: MusicSessionManager) {
        super.init(name: "Mini Player", store: store, session: session, settingsPath: \.artwork, margin: 24)
        setContent(MiniPlayerView(session: session, store: store, ui: ui, actions: actions, margin: margin))
        apply()
    }

    /// Desktop mode is drawn by `DesktopItemController`.
    override func apply() {
        autoHidden = store.settings.miniIsDesktop
        super.apply()
    }

    override func addMenuItems(to menu: NSMenu) {
        menu.addItem(ClosureMenuItem("Desktop Mode", checked: false) { [weak self] in
            self?.store.settings.setMiniMode(.desktop)
        })
    }

    override func contentSize(_ settings: Settings) -> CGSize { MiniPlayerMetrics(settings).size }

    override func resize(from start: Settings, delta: CGSize) {
        // Layouts keep their proportions: follow the larger drag axis, relative to how wide or tall the layout is.
        let size = contentSize(start), s = start.artworkSize
        let side = s + max(delta.width * s / size.width, delta.height * s / size.height)
        store.settings.artworkSize = min(max(side, Settings.artworkSizeRange.lowerBound), Settings.artworkSizeRange.upperBound).rounded()
    }

    override func resetLayout(_ settings: inout Settings) {
        settings.artworkSize = Settings().artworkSize
    }
}

final class DockWidgetController: WidgetWindowController {
    private var observers: [NSObjectProtocol] = []
    private var cursorMonitor: Any?
    private var checks: [DispatchWorkItem] = []
    private var checksUntil = Date.distantPast
    private var cursorZone = 0
    /// Whether the real Dock is showing (not auto-hidden, not hidden by a full-screen app). Separate from its location.
    private var dockVisible = true
    /// Reading Dock geometry costs a LaunchServices round trip per running app, so it is cached and only
    /// re-read when displays, the Dock, or running apps change, not on every settings change. If the Dock
    /// can't be located, the last known Dock is kept rather than guessing.
    private var cachedDock: DockInfo?
    private var dockStale = true

    init(store: SettingsStore, session: MusicSessionManager) {
        super.init(name: "Dock Companion", store: store, session: session, settingsPath: \.dock, margin: 14)
        setContent(DockWidgetView(session: session, store: store, ui: ui, actions: actions, margin: margin).marqueeScope(store, .dock))
        // Apps launching or quitting change the Dock's length.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleScreenRefresh()
            })
        }
        // Re-measure after returning from System Settings, where Accessibility may have been granted.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                                queue: .main) { [weak self] _ in self?.scheduleScreenRefresh() })
        // Entering or leaving a full-screen app hides or shows the Dock.
        observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleDockChecks()
        })
        // macOS posts nothing when the Dock moves to another display or auto-hides; both follow the cursor
        // (pushing a display's Dock edge, leaving the Dock). Watching the cursor's zone (a comparison per mouse
        // move, no permission needed) avoids polling.
        cursorMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            self?.cursorMoved()
        }
        apply()
        checkDock()
    }

    deinit {
        observers.forEach {
            NSWorkspace.shared.notificationCenter.removeObserver($0)
            NotificationCenter.default.removeObserver($0)
        }
        if let cursorMonitor { NSEvent.removeMonitor(cursorMonitor) }
    }

    override func apply() {
        updateAutoHidden()
        super.apply()
    }

    override func scheduleScreenRefresh() {
        super.scheduleScreenRefresh()
        scheduleDockChecks()
    }

    /// Follows the Dock's visibility only while placed next to it; a manually placed companion stays visible.
    /// Never hides from under the cursor.
    private func updateAutoHidden() {
        autoHidden = store.settings.dockAutoPlace && !dockVisible && !ui.hovering
    }

    private func cursorMoved() {
        guard store.settings.dockAutoPlace, store.settings.dock.enabled else { return }
        let p = NSEvent.mouseLocation
        let edge = cachedDock?.edge ?? .bottom
        let band = (cachedDock?.thickness ?? 80) + 20
        // 2 = pushing a display's Dock edge (reveals or moves the Dock), 1 = over a Dock band, 0 = elsewhere.
        let zone = NSScreen.screens.map { screen -> Int in
            let f = screen.frame
            guard f.insetBy(dx: -1, dy: -1).contains(p) else { return 0 }
            let depth: CGFloat
            switch edge {
            case .bottom: depth = p.y - f.minY
            case .left: depth = p.x - f.minX
            case .right: depth = f.maxX - 1 - p.x
            }
            return depth <= 2 ? 2 : depth <= band ? 1 : 0
        }.max() ?? 0
        // Pushing the edge fires continuously: start a new round only once the last one finished, so they still run.
        guard zone != cursorZone || (zone == 2 && Date() > checksUntil) else { return }
        cursorZone = zone
        scheduleDockChecks()
    }

    /// The Dock reveals, hides and moves after a short delay plus an animation; sample a few times as it settles.
    private func scheduleDockChecks() {
        checks.forEach { $0.cancel() }
        checksUntil = Date().addingTimeInterval(1.6)
        checks = [0.3, 0.8, 1.6].map { delay in
            let work = DispatchWorkItem { [weak self] in self?.checkDock() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    /// One window-list read: whether the Dock is showing and, only while it shows, which display it is on
    /// (a hidden Dock's window can sit on another display). A display change triggers the full re-measure.
    private func checkDock() {
        let frames = DockPositionManager.dockWindowFrames()
        if !frames.isEmpty, let screen = DockPositionManager.dockScreen(windows: frames, screens: ScreenGeometry.current),
           screen != cachedDock?.screen {
            geometryDidChange()
            applyFrame() // Before showing, so a hidden companion reappears on the new display, not the old one.
        }
        dockVisible = !frames.isEmpty
        let wasHidden = autoHidden
        updateAutoHidden()
        if autoHidden != wasHidden { applyVisibility() }
        // The Dock hid while the cursor was on the companion: look again once the cursor may have left.
        if !dockVisible, ui.hovering {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.checkDock() }
        }
    }

    override func contentSize(_ settings: Settings) -> CGSize { CGSize(width: settings.dockWidth, height: settings.dockHeight) }
    /// The grab ring around the companion still drags it.
    override var clickableInset: CGFloat { margin - DockWidgetView.grabBorder }

    override func automaticFrame(windowSize: CGSize, settings: Settings) -> CGRect? {
        guard settings.dockAutoPlace else { return nil }
        if dockStale {
            dockStale = false
            if let dock = DockPositionManager.currentDock() { cachedDock = dock }
        }
        guard let dock = cachedDock else { return nil }
        let content = CGSize(width: windowSize.width - margin * 2, height: windowSize.height - margin * 2)
        return DockPositionManager.frame(for: content, dock: dock, alignment: settings.dockAlignment,
                                         offset: CGSize(width: settings.dockOffsetX, height: settings.dockOffsetY))
            .insetBy(dx: -margin, dy: -margin)
    }

    override func geometryDidChange() { dockStale = true }

    override func userDidMove(_ settings: inout Settings) { settings.dockAutoPlace = false }

    override func resize(from start: Settings, delta: CGSize) {
        store.settings.dockWidth = min(max(start.dockWidth + delta.width, Settings.dockWidthRange.lowerBound), Settings.dockWidthRange.upperBound).rounded()
        store.settings.dockHeight = min(max(start.dockHeight + delta.height, Settings.dockHeightRange.lowerBound), Settings.dockHeightRange.upperBound).rounded()
    }

    override func resetLayout(_ settings: inout Settings) {
        let defaults = Settings()
        settings.dockWidth = defaults.dockWidth
        settings.dockHeight = defaults.dockHeight
        settings.dockAutoPlace = true
        settings.dockOffsetX = 0
        settings.dockOffsetY = 0
    }

    override func addMenuItems(to menu: NSMenu) {
        menu.addItem(ClosureMenuItem("Snap to Dock", checked: store.settings.dockAutoPlace) { [weak self] in
            self?.store.settings.dockAutoPlace.toggle()
        })
    }
}
