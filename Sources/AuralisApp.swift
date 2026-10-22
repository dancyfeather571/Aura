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
    let session = MusicSessionManager()
    private var statusItem: NSStatusItem?

    func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "Auralis")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        session.start()
    }

    func stop() { session.stop() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = session.current
        let title = current.map { [$0.title, $0.artist].compactMap { $0 }.joined(separator: " — ") } ?? "Nothing playing"
        menu.addItem(NSMenuItem(title: title.isEmpty ? "Unknown track" : title, action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Source: \(current?.appName ?? "none")", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(item("Refresh Music Detection", #selector(refresh)))
        menu.addItem(item("Quit Auralis", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
    }

    private func item(_ title: String, _ action: Selector, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target ?? self
        return item
    }

    @objc private func refresh() { session.refreshAll() }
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
