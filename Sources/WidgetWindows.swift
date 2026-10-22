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

    private let settingsPath: WritableKeyPath<Settings, WidgetWindowSettings>
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var applyingFrame = false
    private var resizeStart: Settings?
    private var screenObserver: NSObjectProtocol?
    private var screenWork: DispatchWorkItem?
    private var pendingMove: DispatchWorkItem?
    private var wantsVisible = false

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
        store.observe { [weak self] _, _ in self?.apply() }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            self?.scheduleScreenRefresh()
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    func setContent<V: View>(_ view: V) { host.rootView = AnyView(view) }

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

    // MARK: Applying settings

    func apply() {
        let w = windowSettings
        switch w.layer {
        case .desktop: panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        case .normal: panel.level = .normal
        case .floating: panel.level = .floating
        }
        var behavior: NSWindow.CollectionBehavior = [.ignoresCycle, .fullScreenDisallowsTiling]
        if w.allSpaces || w.overFullscreen { behavior.insert(.canJoinAllSpaces) }
        if w.layer == .desktop { behavior.insert(.stationary) }
        if w.overFullscreen {
            behavior.formUnion([.fullScreenAuxiliary, .canJoinAllApplications])
        } else {
            behavior.insert(.auxiliary) // Utility window: stays out of Stage Manager sets.
        }
        panel.collectionBehavior = behavior
        panel.ignoresMouseEvents = w.clickThrough
        if ui.locked != w.locked { ui.locked = w.locked }
        if ui.hovering && w.clickThrough { ui.hovering = false }
        panel.appearance = Self.appearance(for: store.settings.theme)
        applyFrame()
        applyVisibility()
    }

    static func appearance(for theme: Theme) -> NSAppearance? {
        switch theme {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    func applyFrame() {
        guard pendingMove == nil else { return } // The user is dragging; the window server owns the frame.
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
        applyingFrame = true
        panel.setFrame(frame, display: true)
        applyingFrame = false
    }

    func applyVisibility() {
        let show = windowSettings.enabled && !globallyHidden
        let opacity = CGFloat(windowSettings.opacity)
        let duration = 0.2 / max(0.25, store.settings.animationSpeed)
        wantsVisible = show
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

    /// Fires continuously while dragging; persist once the window has been still for a moment.
    func windowDidMove(_ notification: Notification) {
        guard !applyingFrame else { return }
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

final class ArtworkWidgetController: WidgetWindowController {
    init(store: SettingsStore, session: MusicSessionManager) {
        super.init(name: "Artwork Widget", store: store, session: session, settingsPath: \.artwork, margin: 24)
        setContent(ArtworkWidgetView(session: session, store: store, ui: ui, actions: actions, margin: margin))
        apply()
    }

    override func contentSize(_ settings: Settings) -> CGSize {
        let side = settings.artworkSize
        let below = settings.textPlacement == .below ? Typography(settings, side: side).belowHeight : 0
        return CGSize(width: side, height: side + below)
    }

    override func resize(from start: Settings, delta: CGSize) {
        let side = start.artworkSize + max(delta.width, delta.height) // Square artwork: follow the larger drag axis.
        store.settings.artworkSize = min(max(side, Settings.artworkSizeRange.lowerBound), Settings.artworkSizeRange.upperBound).rounded()
    }

    override func resetLayout(_ settings: inout Settings) {
        settings.artworkSize = Settings().artworkSize
    }
}

final class DockWidgetController: WidgetWindowController {
    private var observers: [NSObjectProtocol] = []
    private var edgeMonitor: Any?
    private var edgeCheck: DispatchWorkItem?
    /// Reading Dock geometry costs a LaunchServices round trip per running app, so it is cached and only
    /// re-read when displays, the Dock, or running apps change, not on every settings change. If the Dock
    /// can't be located, the last known Dock is kept rather than guessing.
    private var cachedDock: DockInfo?
    private var dockStale = true

    init(store: SettingsStore, session: MusicSessionManager) {
        super.init(name: "Dock Companion", store: store, session: session, settingsPath: \.dock, margin: 14)
        setContent(DockWidgetView(session: session, store: store, ui: ui, actions: actions, margin: margin))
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
        // macOS posts nothing when the Dock moves to another display; it moves when the cursor pushes against
        // that display's Dock edge. Watching for that (a comparison per mouse move, no permission needed)
        // avoids polling.
        edgeMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            self?.cursorMoved()
        }
        apply()
    }

    deinit {
        observers.forEach {
            NSWorkspace.shared.notificationCenter.removeObserver($0)
            NotificationCenter.default.removeObserver($0)
        }
        if let edgeMonitor { NSEvent.removeMonitor(edgeMonitor) }
    }

    private func cursorMoved() {
        guard store.settings.dockAutoPlace, store.settings.dock.enabled else { return }
        let p = NSEvent.mouseLocation
        let edge = cachedDock?.edge ?? .bottom
        let atEdge = NSScreen.screens.contains { screen in
            let f = screen.frame
            guard f.insetBy(dx: -1, dy: -1).contains(p) else { return false }
            switch edge {
            case .bottom: return p.y <= f.minY + 2
            case .left: return p.x <= f.minX + 2
            case .right: return p.x >= f.maxX - 3
            }
        }
        guard atEdge else { return }
        // The Dock moves after a short dwell plus an animation; check once the cursor has settled.
        edgeCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkDockScreen(retries: 2) }
        edgeCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// Cheap check (one window list read) that only triggers a full refresh if the Dock changed displays.
    private func checkDockScreen(retries: Int) {
        let screens = ScreenGeometry.current
        guard let screen = DockPositionManager.dockScreen(windows: DockPositionManager.dockWindowFrames(), screens: screens) else {
            if retries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.checkDockScreen(retries: retries - 1) } }
            return
        }
        if screen != cachedDock?.screen { scheduleScreenRefresh() }
    }

    override func contentSize(_ settings: Settings) -> CGSize { CGSize(width: settings.dockWidth, height: settings.dockHeight) }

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
