import AppKit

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

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return } // Unit-test host.
        if CommandLine.arguments.contains("--diagnose") { return Diagnostics.runAndExit() }
        coordinator = AppCoordinator()
        coordinator?.start()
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

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "Auralis")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        applySessionSettings(settings.settings)
        session.start(enableSystemProvider: settings.settings.systemNowPlayingEnabled)
        widgets = [ArtworkWidgetController(store: settings, session: session), DockWidgetController(store: settings, session: session)]
        widgets.forEach { $0.openSettings = { [weak self] in self?.openSettings() } }
        settings.observe { [weak self] old, new in
            guard let self else { return }
            self.applySessionSettings(new)
            if old.systemNowPlayingEnabled != new.systemNowPlayingEnabled {
                self.session.setSystemProviderEnabled(new.systemNowPlayingEnabled)
            }
        }
    }

    func stop() { session.stop() }

    private func applySessionSettings(_ s: Settings) {
        session.manualSource = s.automaticSource ? nil : s.defaultSource
        session.demoMode = s.demoMode
        NSApp.appearance = WidgetWindowController.appearance(for: s.theme)
        statusItem?.isVisible = s.showMenuBarIcon
    }

    func toggleWidgets() {
        widgetsHidden.toggle()
        widgets.forEach { $0.globallyHidden = widgetsHidden }
    }

    func openSettings() {
        // Settings window arrives in Phase 4.
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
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
        menu.addItem(.separator())
        let s = settings.settings
        menu.addItem(ClosureMenuItem("Show Artwork Widget", checked: s.artwork.enabled) { [weak self] in self?.settings.settings.artwork.enabled.toggle() })
        menu.addItem(ClosureMenuItem("Show Dock Companion", checked: s.dock.enabled) { [weak self] in self?.settings.settings.dock.enabled.toggle() })
        if s.artwork.clickThrough || s.dock.clickThrough {
            menu.addItem(ClosureMenuItem("Disable Click-Through") { [weak self] in
                self?.settings.settings.artwork.clickThrough = false
                self?.settings.settings.dock.clickThrough = false
            })
        }
        menu.addItem(ClosureMenuItem(widgetsHidden ? "Show All Widgets" : "Hide All Widgets") { [weak self] in self?.toggleWidgets() })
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

/// `Auralis --diagnose`: starts every provider, waits, prints what each one sees, and exits.
enum Diagnostics {
    static func runAndExit(wait: TimeInterval = 4) {
        let session = MusicSessionManager()
        session.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            print(report(session))
            exit(0)
        }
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
        lines.append("Artwork loaded: \(session.artwork.map { "\(Int($0.size.width))×\(Int($0.size.height))" } ?? "no")")
        return lines.joined(separator: "\n")
    }
}
