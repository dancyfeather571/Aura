import AppKit
import CoreServices

/// Describes a player that exposes playback through its AppleScript dictionary.
struct ScriptableApp {
    let kind: ProviderKind
    let bundleID: String
    let name: String
    /// Distributed notification the app posts on every playback change.
    let changeNotification: String
    /// Returns `{state}` or `{state, id, name, artist, album, duration, position[, artwork url]}`.
    let stateScript: String
    /// Returns artwork bytes for the current track, if the app exposes them.
    let artworkScript: String?
    let durationInMilliseconds: Bool
    let commandScripts: [PlaybackCommand: String]

    static let spotify = ScriptableApp(
        kind: .spotify, bundleID: "com.spotify.client", name: "Spotify",
        changeNotification: "com.spotify.client.PlaybackStateChanged",
        stateScript: """
        tell application id "com.spotify.client"
            set s to player state as string
            if s is "stopped" then return {s}
            set t to current track
            return {s, id of t, name of t, artist of t, album of t, duration of t, player position, artwork url of t}
        end tell
        """,
        artworkScript: nil, durationInMilliseconds: true,
        commandScripts: commands(bundleID: "com.spotify.client"))

    static let appleMusic = ScriptableApp(
        kind: .appleMusic, bundleID: "com.apple.Music", name: "Music",
        changeNotification: "com.apple.Music.playerInfo",
        stateScript: """
        tell application id "com.apple.Music"
            set s to player state as string
            if s is "stopped" then return {s}
            try
                set t to current track
                return {s, persistent ID of t, name of t, artist of t, album of t, duration of t, player position}
            on error
                try
                    return {s, "", current stream title, "", "", 0, player position}
                end try
            end try
            return {s}
        end tell
        """,
        artworkScript: """
        tell application id "com.apple.Music"
            try
                return raw data of artwork 1 of current track
            end try
        end tell
        """,
        durationInMilliseconds: false,
        commandScripts: commands(bundleID: "com.apple.Music"))

    private static func commands(bundleID: String) -> [PlaybackCommand: String] {
        let verbs: [PlaybackCommand: String] = [.togglePlayPause: "playpause", .play: "play", .pause: "pause",
                                                .next: "next track", .previous: "previous track"]
        return verbs.mapValues { "tell application id \"\(bundleID)\" to \($0)" }
    }
}

/// Spotify and Apple Music provider using Apple Events. Never launches the target app:
/// every script runs only after confirming the app is already running.
final class ScriptableAppProvider: MusicProvider {
    var kind: ProviderKind { app.kind }
    var onUpdate: ((PlaybackSnapshot?) -> Void)?
    var onStatus: ((ProviderStatus) -> Void)?

    let app: ScriptableApp
    private let queue: DispatchQueue
    private var scripts: [String: NSAppleScript] = [:] // Accessed on `queue` only.
    private var artworkTrackID: String?                  // Accessed on `queue` only.
    private var artworkKey: String?                      // Accessed on `queue` only.
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var started = false

    init(_ app: ScriptableApp) {
        self.app = app
        queue = DispatchQueue(label: "auralis.provider.\(app.kind.rawValue)", qos: .utility)
    }

    var isInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) != nil }
    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty }

    func start() {
        guard !started else { return }
        guard isInstalled else {
            report(.notInstalled, "\(app.name) is not installed.")
            return
        }
        started = true
        let distributed = DistributedNotificationCenter.default()
        observers.append((distributed, distributed.addObserver(forName: .init(app.changeNotification), object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }))
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let launched = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if launched?.bundleIdentifier == self?.app.bundleID { self?.refresh() }
            }))
        }
        refresh()
    }

    func stop() {
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        started = false
        onUpdate?(nil)
    }

    func refresh() {
        guard started else { return }
        guard isRunning else {
            report(.notRunning, "\(app.name) is not running.")
            onUpdate?(nil)
            return
        }
        queue.async { [weak self] in self?.poll() }
    }

    func send(_ command: PlaybackCommand) {
        guard let source = app.commandScripts[command] else { return }
        queue.async { [weak self] in
            guard let self, self.isRunning else { return }
            _ = self.run(source)
            self.poll()
        }
    }

    // MARK: - Background work

    private func poll() {
        switch automationPermission(askUser: false) {
        case .denied:
            report(.permissionDenied, "Automation access to \(app.name) is denied. Enable it in System Settings › Privacy & Security › Automation › Auralis.")
            DispatchQueue.main.async { self.onUpdate?(nil) }
            return
        case .needsConsent:
            report(.waitingForPermission, "Waiting for you to allow Auralis to control \(app.name).")
        case .granted, .unknown:
            break
        }
        guard isRunning else { return }
        let result = run(app.stateScript)
        guard let list = result.descriptor else {
            if result.errorNumber == -1743 {
                report(.permissionDenied, "Automation access to \(app.name) is denied. Enable it in System Settings › Privacy & Security › Automation › Auralis.")
            } else {
                report(.failed, "AppleScript error \(result.errorNumber): \(result.errorMessage)")
            }
            DispatchQueue.main.async { self.onUpdate?(nil) }
            return
        }
        let snapshot = makeSnapshot(from: list)
        report(.running, snapshot.map { "\($0.isPlaying ? "Playing" : "Paused"): \($0.title ?? "untitled")" } ?? "\(app.name) is stopped.",
               lastUpdate: Date())
        DispatchQueue.main.async { self.onUpdate?(snapshot) }
    }

    private func makeSnapshot(from list: NSAppleEventDescriptor) -> PlaybackSnapshot? {
        func item(_ i: Int) -> NSAppleEventDescriptor? { i <= list.numberOfItems ? list.atIndex(i) : nil }
        guard list.numberOfItems >= 7, let state = item(1)?.stringValue else { return nil }
        let trackID = item(2)?.stringValue
        var duration = item(6)?.doubleValue
        if app.durationInMilliseconds { duration = duration.map { $0 / 1000 } }
        var artworkURL: URL?
        var key: String?
        if let string = PlaybackSnapshot.clean(item(8)?.stringValue), let url = URL(string: string) {
            artworkURL = url
            key = ArtworkManager.key(for: url)
        } else if let artworkScript = app.artworkScript {
            if trackID != artworkTrackID || trackID == nil {
                artworkTrackID = trackID
                artworkKey = nil
                if let data = run(artworkScript).descriptor?.data, !data.isEmpty {
                    let dataKey = ArtworkManager.key(for: data)
                    if ArtworkManager.shared.insert(data, key: dataKey) { artworkKey = dataKey }
                }
            }
            key = artworkKey
        }
        return PlaybackSnapshot(provider: app.kind, appBundleID: app.bundleID, appName: app.name, trackID: trackID,
                                title: item(3)?.stringValue, artist: item(4)?.stringValue, album: item(5)?.stringValue,
                                artworkKey: key, artworkURL: artworkURL, isPlaying: state == "playing",
                                duration: duration, elapsed: item(7)?.doubleValue)
    }

    private func run(_ source: String) -> (descriptor: NSAppleEventDescriptor?, errorNumber: Int, errorMessage: String) {
        let script = scripts[source] ?? NSAppleScript(source: source)!
        scripts[source] = script
        var error: NSDictionary?
        let descriptor = script.executeAndReturnError(&error)
        if let error {
            return (nil, error[NSAppleScript.errorNumber] as? Int ?? 0, error[NSAppleScript.errorMessage] as? String ?? "unknown error")
        }
        return (descriptor, 0, "")
    }

    enum Permission { case granted, denied, needsConsent, unknown }

    /// Reads the Automation (TCC) state. With `askUser`, macOS shows the consent prompt if undecided.
    /// Must not be called on the main thread when `askUser` is true (it blocks until the user answers).
    func automationPermission(askUser: Bool) -> Permission {
        guard isRunning else { return .unknown } // macOS can only answer for a running target.
        var target = NSAppleEventDescriptor(bundleIdentifier: app.bundleID).aeDesc!.pointee
        switch AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, askUser) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .needsConsent
        default: return .unknown
        }
    }

    private func report(_ state: ProviderStatus.State, _ detail: String, lastUpdate: Date? = nil) {
        DispatchQueue.main.async {
            self.onStatus?(ProviderStatus(state: state, detail: detail, lastUpdate: lastUpdate))
        }
    }
}
