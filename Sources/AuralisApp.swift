import AppKit
import SwiftUI
import WidgetKit

@main
enum AuralisMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: AppCoordinator?
    /// Links that arrived before launch finished (a widget click that launched Auralis).
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return } // Unit-test host.
        if CommandLine.arguments.contains("--diagnose") { return Diagnostics.runAndExit() }
        if let i = CommandLine.arguments.firstIndex(of: "--listen") { return Diagnostics.listenAndExit(CommandLine.arguments.dropFirst(i + 1)) }
        coordinator = AppCoordinator()
        coordinator?.start()
        pendingURLs.forEach { coordinator?.open($0, click: NSEvent.mouseLocation) }
        pendingURLs = []
    }

    /// Launching Auralis again (Finder, Spotlight) opens Settings: the way back if the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator?.openSettings()
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { coordinator?.dockMenu() }

    /// `auralis://wallposter/edit?…`: a Wallposter widget was clicked.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let coordinator else { return pendingURLs += urls }
        urls.forEach { coordinator.open($0, click: NSEvent.mouseLocation) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stop()
    }
}

final class AppCoordinator: NSObject, NSMenuDelegate {
    let settings = SettingsStore()
    let session = MusicSessionManager()
    private var statusItem: NSStatusItem?
    private var widgets: [WidgetWindowController] = []
    private var widgetsHidden = false
    private let shortcuts = GlobalShortcutManager()
    private var settingsWindow: NSWindow?
    private var dockTile: DockTileController?
    private var menuBar: MenuBarController?
    private var notch: NotchController?
    private var lyrics: LyricsService?
    private var motionArtwork: MotionArtworkService?
    private var edgeLyrics: EdgeLyricsController?
    private var unified: UnifiedPlayerController?
    private var notifications: SongNotificationController?
    private var wallposter: WallposterPublisher?
    private var wallposterEditor: WallposterEditorController?

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "Auralis")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        applySessionSettings(settings.settings)
        session.start(enableSystemProvider: settings.settings.systemNowPlayingEnabled)
        SpinClock.shared.follow(session, settings) // Before the widgets, so they start on the shared angle.
        widgets = [ArtworkWidgetController(store: settings, session: session), DesktopItemController(store: settings, session: session),
                   DockWidgetController(store: settings, session: session),
                   LyricsWidgetController(store: settings, session: session)]
        widgets.forEach { $0.openSettings = { [weak self] in self?.openSettings() } }
        installMainMenu()
        dockTile = DockTileController(store: settings, session: session)
        menuBar = MenuBarController(store: settings, session: session, menu: { [weak self] in
            let menu = NSMenu()
            menu.delegate = self
            return menu
        }, toggleMiniPlayer: { [weak self] in self?.toggleMiniPlayer() })
        notch = NotchController(store: settings, session: session)
        lyrics = LyricsService(store: settings, session: session)
        motionArtwork = MotionArtworkService(store: settings, session: session)
        edgeLyrics = EdgeLyricsController(store: settings, session: session)
        edgeLyrics?.openSettings = { [weak self] in
            UserDefaults.standard.set(SettingsPane.edgeLyrics.rawValue, forKey: SettingsPane.storageKey)
            self?.openSettings()
        }
        let unified = UnifiedPlayerController(store: settings, session: session)
        // The Mini Player (either mode) and Lyrics Window stand down behind it; the Dock companion and notch stay.
        unified.onPresent = { [weak self] showing in
            guard let self else { return }
            for widget in self.widgets where !(widget is DockWidgetController) { widget.suspended = showing }
            self.edgeLyrics?.suspended = showing
        }
        self.unified = unified
        edgeLyrics?.openUnified = { [weak self] in self?.openUnifiedPlayer() }
        NotificationCenter.default.addObserver(forName: .openUnifiedPlayer, object: nil, queue: .main) { [weak self] _ in
            self?.openUnifiedPlayer()
        }
        notifications = SongNotificationController(store: settings, session: session, notch: notch)
        wallposter = WallposterPublisher(store: settings, session: session)
        wallposterEditor = WallposterEditorController(session: session)
        NotificationCenter.default.addObserver(forName: .openWallposterEditor, object: nil, queue: .main) { [weak self] note in
            (note.object as? URL).map { self?.open($0, click: nil) }
        }
        shortcuts.action = { [weak self] in self?.toggleWidgets() }
        shortcuts.register(settings.settings.shortcutEnabled ? settings.settings.shortcut : nil)
        settings.observe { [weak self] old, new in
            guard let self else { return }
            self.applySessionSettings(new)
            if old.shortcut != new.shortcut || old.shortcutEnabled != new.shortcutEnabled {
                self.shortcuts.register(new.shortcutEnabled ? new.shortcut : nil)
            }
            if old.systemNowPlayingEnabled != new.systemNowPlayingEnabled {
                self.session.setSystemProviderEnabled(new.systemNowPlayingEnabled)
            }
        }
    }

    func stop() {
        shortcuts.unregister()
        session.stop()
    }

    private func applySessionSettings(_ s: Settings) {
        session.manualSource = s.automaticSource ? nil : s.defaultSource
        session.demoMode = s.demoMode
        NSApp.appearance = WidgetWindowController.appearance(for: s.theme)
        statusItem?.isVisible = s.showMenuBarIcon
    }

    func toggleWidgets() {
        widgetsHidden.toggle()
        widgets.forEach { $0.globallyHidden = widgetsHidden }
        notch?.hidden = widgetsHidden
        edgeLyrics?.globallyHidden = widgetsHidden
    }

    /// Shows the Mini Player (also un-hiding widgets hidden by the shortcut), or hides it if it is already showing.
    func toggleMiniPlayer() {
        if widgetsHidden || !settings.settings.artwork.enabled {
            if widgetsHidden { toggleWidgets() }
            settings.settings.artwork.enabled = true
        } else {
            settings.settings.artwork.enabled = false
        }
    }

    /// A Wallposter's design in the editor, beside the widget when `click` is where it was clicked. A widget without
    /// a design (one from before designs existed, until it's edited) opens the Wallposter settings instead.
    func open(_ url: URL, click: NSPoint?) {
        guard let link = WallposterLink.parse(url) else { return }
        guard let design = link.design else {
            UserDefaults.standard.set(SettingsPane.wallposter.rawValue, forKey: SettingsPane.storageKey)
            return openSettings()
        }
        wallposterEditor?.open(designID: design, family: link.family, click: click)
    }

    /// Fullscreen on the Edge Lyrics display.
    func openUnifiedPlayer() {
        unified?.open(on: EdgeLayout.screen(for: settings.settings.edgeLyrics.displayID))
    }

    /// ⌃⌘F: opens Unified Player, or leaves it when it's showing.
    func toggleUnifiedPlayer() {
        if unified?.isOpen == true { unified?.close() } else { openUnifiedPlayer() }
    }

    func openSettings() {
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(store: settings, session: session, shortcuts: shortcuts))
            // The window is resizable; SwiftUI only sets its minimum size.
            controller.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbar = NSToolbar(identifier: "AuralisSettings")
            window.toolbarStyle = .unified
            // SwiftUI retitles the window on each pane switch, but not for the pane it opens on.
            window.title = (UserDefaults.standard.string(forKey: SettingsPane.storageKey).flatMap(SettingsPane.init) ?? .general).title
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 820, height: 640))
            window.center()
            window.setFrameAutosaveName("AuralisSettings")
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Only visible while Auralis is in the Dock and active; without it ⌘Q and ⌘W wouldn't work there.
    private func installMainMenu() {
        let app = NSMenu()
        app.addItem(ClosureMenuItem("Settings…", key: ",") { [weak self] in self?.openSettings() })
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Auralis", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Auralis", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        // ⌃⌘F, the system's fullscreen shortcut, means Unified Player in and out. Sent to the key window it would make
        // Settings (or the Wallposter editor) fullscreen instead.
        let unifiedItem = ClosureMenuItem("Unified Player", key: "f") { [weak self] in self?.toggleUnifiedPlayer() }
        unifiedItem.keyEquivalentModifierMask = [.control, .command]
        window.addItem(unifiedItem)
        let main = NSMenu()
        for submenu in [app, window] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        NSApp.mainMenu = main
    }

    /// Right-click menu on the Dock icon: the track and transport controls.
    func dockMenu() -> NSMenu {
        let menu = NSMenu()
        addPlaybackItems(to: menu)
        return menu
    }

    private func addPlaybackItems(to menu: NSMenu) {
        let current = session.current
        let title = current.map { [$0.title, $0.artist].compactMap { $0 }.joined(separator: " — ") } ?? "Nothing playing"
        let header = NSMenuItem(title: title.isEmpty ? "Unknown track" : title, action: nil, keyEquivalent: "")
        header.attributedTitle = NSAttributedString(string: header.title, attributes: [.font: NSFont.menuFont(ofSize: 0).bold])
        menu.addItem(header)
        menu.addItem(NSMenuItem(title: "Source: \(current.map { $0.appName } ?? "none")\(settings.settings.automaticSource ? " (automatic)" : "")",
                                action: nil, keyEquivalent: ""))
        if current != nil {
            menu.addItem(ClosureMenuItem(current?.isPlaying == true ? "Pause" : "Play") { [weak self] in self?.session.send(.togglePlayPause) })
            menu.addItem(ClosureMenuItem("Next Track") { [weak self] in self?.session.send(.next) })
            menu.addItem(ClosureMenuItem("Previous Track") { [weak self] in self?.session.send(.previous) })
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        addPlaybackItems(to: menu)
        menu.addItem(.separator())
        let s = settings.settings
        menu.addItem(ClosureMenuItem("Show Mini Player", checked: s.artwork.enabled) { [weak self] in self?.settings.settings.artwork.enabled.toggle() })
        menu.addItem(ClosureMenuItem("Show Dock Companion", checked: s.dock.enabled) { [weak self] in self?.settings.settings.dock.enabled.toggle() })
        menu.addItem(ClosureMenuItem("Show Dynamic Notch", checked: s.notchEnabled) { [weak self] in self?.settings.settings.notchEnabled.toggle() })
        menu.addItem(ClosureMenuItem("Show Lyrics", checked: s.lyricsWindow.enabled) { [weak self] in self?.settings.settings.lyricsWindow.enabled.toggle() })
        menu.addItem(ClosureMenuItem("Open Unified Player") { [weak self] in self?.openUnifiedPlayer() })
        if s.artwork.clickThrough || s.dock.clickThrough || s.lyricsWindow.clickThrough {
            menu.addItem(ClosureMenuItem("Disable Click-Through") { [weak self] in
                self?.settings.settings.artwork.clickThrough = false
                self?.settings.settings.dock.clickThrough = false
                self?.settings.settings.lyricsWindow.clickThrough = false
            })
        }
        let toggle = ClosureMenuItem(widgetsHidden ? "Show All Widgets" : "Hide All Widgets") { [weak self] in self?.toggleWidgets() }
        if s.shortcutEnabled, s.shortcut.systemConflict == nil { toggle.toolTip = s.shortcut.display }
        menu.addItem(toggle)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Refresh Music Detection") { [weak self] in self?.session.refreshAll() })
        menu.addItem(ClosureMenuItem("Settings…", key: ",") { [weak self] in self?.openSettings() })
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Auralis", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }
}

extension NSFont {
    var bold: NSFont { NSFontManager.shared.convert(self, toHaveTrait: .boldFontMask) }
}

/// `Auralis --diagnose [--send togglePlayPause|play|pause|next|previous]`: starts every provider, waits,
/// optionally sends a command to the selected session, prints what each provider sees, and exits.
enum Diagnostics {
    static func runAndExit(wait: TimeInterval = 4) {
        let session = MusicSessionManager()
        session.start()
        let args = CommandLine.arguments
        let command = args.firstIndex(of: "--send").flatMap { args.indices.contains($0 + 1) ? PlaybackCommand(rawValue: args[$0 + 1]) : nil }
        var widgets = "unknown"
        WidgetCenter.shared.getCurrentConfigurations { result in
            let found = ((try? result.get()) ?? []).filter { $0.kind == WallposterShare.kind }
            widgets = found.isEmpty ? "none" : found.map {
                "\($0.family.title) design=\($0.widgetConfigurationIntent(of: WallposterIntent.self)?.design?.id ?? "∅")"
            }.joined(separator: ", ")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            guard let command else { print(report(session) + "\nWallposter widgets: \(widgets)"); exit(0) }
            print("Before: \(session.current?.title ?? "none") playing=\(session.current?.isPlaying ?? false)")
            print("Sending \(command.rawValue) to \(session.current?.appName ?? "nothing")")
            session.send(command)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                print("After:  \(session.current?.title ?? "none") playing=\(session.current?.isPlaying ?? false)")
                exit(0)
            }
        }
    }

    /// `Auralis --listen [bundle ID] [seconds]`: the reactive lyrics' audio measurements for one app, as numbers only
    /// (nothing recorded), with the measured latency and the CPU it took.
    static func listenAndExit(_ args: ArraySlice<String>) {
        let bundleID = args.first ?? "com.apple.Music", seconds = args.dropFirst().first.flatMap(Double.init) ?? 20
        let capture = LyricAudioCapture(bundleID: bundleID)
        do { try capture.start() } catch {
            print("Couldn't listen: \(LyricAudio.explain(error, app: bundleID))")
            exit(1)
        }
        print(String(format: "Listening to %@ for %.0f s. Output latency (device-reported): %.1f ms", bundleID, seconds, capture.outputLatency * 1000))
        print("time\tlevel\tlow\tmid\thigh\tflux\tvocal\tonsets/s")
        let start = CACurrentMediaTime(), startCPU = cpuSeconds()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            let now = CACurrentMediaTime()
            guard let f = capture.features(at: now) else { return print(String(format: "%.2f\t(no features)", now - start)) }
            print(String(format: "%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.1f", now - start, f.level, f.low, f.mid, f.high, f.flux, f.vocal, f.onsetRate))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            timer.invalidate()
            let m = capture.measurements
            capture.stop()
            let cpu = cpuSeconds() - startCPU
            print(String(format: "Analysis lag (capture to features ready): %.1f ms. Digital silence at the end: %.1f s", m.analysisLag * 1000, m.digitalSilence))
            print(String(format: "CPU while listening: %.2f s over %.0f s (%.1f%% of one core)", cpu, seconds, cpu / seconds * 100))
            exit(0)
        }
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    static func report(_ session: MusicSessionManager) -> String {
        var lines = ["Auralis diagnostics — \(Date())"]
        for kind in ProviderKind.allCases where kind != .demo {
            let status = session.statuses[kind]
            lines.append("[\(kind.displayName)] \(status?.state.rawValue ?? "no status"): \(status?.detail ?? "")")
            if let s = session.snapshots[kind] {
                lines.append("    app=\(s.appName) bundle=\(s.appBundleID ?? "-") playing=\(s.isPlaying)")
                lines.append("    title=\(s.title ?? "∅") artist=\(s.artist ?? "∅") album=\(s.album ?? "∅")")
                lines.append("    duration=\(s.duration.map { String(format: "%.1f", $0) } ?? "∅") position=\(s.position().map { String(format: "%.1f", $0) } ?? "∅") artwork=\(s.artworkKey ?? "∅")")
            }
        }
        lines.append("Selected: \(session.current.map { "\($0.provider.rawValue) — \($0.title ?? "∅")" } ?? "none")")
        lines.append("Lyric timing: \(LyricTimingDiagnostics.shared.summary)")
        lines.append("Artwork loaded: \(session.artwork.map { "\(Int($0.size.width))×\(Int($0.size.height))" } ?? "no")")
        return lines.joined(separator: "\n")
    }
}
