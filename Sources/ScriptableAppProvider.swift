import AppKit
import CoreServices

/// Describes a player that exposes playback through its AppleScript dictionary.
struct ScriptableApp {
    let kind: ProviderKind
    let bundleID: String
    let name: String
    /// Distributed notification the app posts on every playback change.
    let changeNotification: String
    /// Returns `{state}` or `{state, id, name, artist, album, duration, position, artwork url or "", shuffle,
    /// repeat, volume[, favorite]}`. Each secondary value is read in its own `try` and left `""` if the app
    /// doesn't answer, so a missing property disables one button instead of breaking playback.
    let stateScript: String
    /// Returns artwork bytes for the current track, if the app exposes them.
    let artworkScript: String?
    let durationInMilliseconds: Bool
    let commandScripts: [PlaybackCommand: String]
    /// The modes the app can set, in Loop button order.
    let repeatModes: [RepeatMode]
    let secondaryScript: (SecondaryCommand) -> String?
    /// A web link for a track ID, when the app's IDs map to one.
    let link: (String?) -> URL?

    static let spotify = ScriptableApp(
        kind: .spotify, bundleID: "com.spotify.client", name: "Spotify",
        changeNotification: "com.spotify.client.PlaybackStateChanged",
        stateScript: """
        tell application id "com.spotify.client"
            set s to player state as string
            if s is "stopped" then return {s}
            set t to current track
            set extras to {"", "", ""}
            try
                set item 1 of extras to shuffling
            end try
            try
                set item 2 of extras to repeating
            end try
            try
                set item 3 of extras to sound volume
            end try
            return {s, id of t, name of t, artist of t, album of t, duration of t, player position, artwork url of t} & extras
        end tell
        """,
        artworkScript: nil, durationInMilliseconds: true,
        commandScripts: commands(bundleID: "com.spotify.client"),
        // Spotify's `repeating` is on/off (repeat all); it has no repeat-one or like/favorite in its dictionary.
        repeatModes: [.off, .all],
        secondaryScript: { command in
            let tell = "tell application id \"com.spotify.client\" to "
            switch command {
            case .setShuffle(let on): return tell + "set shuffling to \(on)"
            case .setRepeat(let mode): return mode == .one ? nil : tell + "set repeating to \(mode == .all)"
            case .setVolume(let value): return tell + "set sound volume to \(min(100, max(0, value)))"
            case .setFavorite: return nil
            }
        },
        link: spotifyLink)

    /// `spotify:track:ID` (or episode/show/album) → `https://open.spotify.com/track/ID`. Local files and ads have no link.
    static func spotifyLink(_ uri: String?) -> URL? {
        let parts = (uri ?? "").split(separator: ":")
        guard parts.count == 3, parts[0] == "spotify", ["track", "episode", "show", "album"].contains(parts[1]),
              parts[2].allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return URL(string: "https://open.spotify.com/\(parts[1])/\(parts[2])")
    }

    static let appleMusic = ScriptableApp(
        kind: .appleMusic, bundleID: "com.apple.Music", name: "Music",
        changeNotification: "com.apple.Music.playerInfo",
        stateScript: """
        tell application id "com.apple.Music"
            set s to player state as string
            if s is "stopped" then return {s}
            set extras to {"", "", "", ""}
            try
                set item 1 of extras to shuffle enabled
            end try
            try
                set item 2 of extras to (song repeat as string)
            end try
            try
                set item 3 of extras to sound volume
            end try
            try
                set t to current track
                try
                    set item 4 of extras to favorited of t
                end try
                return {s, persistent ID of t, name of t, artist of t, album of t, duration of t, player position, ""} & extras
            on error
                try
                    return {s, "", current stream title, "", "", 0, player position, ""} & extras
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
        commandScripts: commands(bundleID: "com.apple.Music"),
        repeatModes: [.off, .all, .one],
        secondaryScript: { command in
            let tell = "tell application id \"com.apple.Music\" to "
            switch command {
            case .setShuffle(let on): return tell + "set shuffle enabled to \(on)"
            case .setRepeat(let mode): return tell + "set song repeat to \(mode.rawValue)"
            case .setVolume(let value): return tell + "set sound volume to \(min(100, max(0, value)))"
            case .setFavorite(let on): return tell + "set favorited of current track to \(on)"
            }
        },
        // Music's dictionary has no store or share URL for a track; persistent IDs are library-local.
        link: { _ in nil })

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

    func send(_ command: PlaybackCommand) { run(command: app.commandScripts[command]) }
    func send(_ command: SecondaryCommand) { run(command: app.secondaryScript(command), settle: true) }

    /// `settle`: Music applies shuffle and repeat changes a moment after the command returns, so the state is read
    /// again shortly after; otherwise the button would show (and next cycle from) the old value.
    private func run(command source: String?, settle: Bool = false) {
        guard let source else { return }
        queue.async { [weak self] in
            guard let self, self.isRunning else { return }
            _ = self.run(source)
            self.poll()
            if settle { self.queue.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.poll() } }
        }
    }

    /// Music only: lyrics saved with the current track and its file path (local files), if it's still the song
    /// titled `title` (matched by title, so a Music session seen through system Now Playing works too).
    /// Streamed Apple Music tracks have neither.
    func localLyrics(title: String) async -> (lyrics: String?, path: String?) {
        guard app.kind == .appleMusic else { return (nil, nil) }
        return await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self, self.isRunning, let list = self.run(Self.musicLyricsScript).descriptor, list.numberOfItems >= 3,
                      list.atIndex(1)?.stringValue == title else { return continuation.resume(returning: (nil, nil)) }
                continuation.resume(returning: (PlaybackSnapshot.clean(list.atIndex(2)?.stringValue),
                                                PlaybackSnapshot.clean(list.atIndex(3)?.stringValue)))
            }
        }
    }

    private static let musicLyricsScript = """
    tell application id "com.apple.Music"
        set t to current track
        set l to ""
        try
            set l to lyrics of t
        end try
        set p to ""
        try
            set p to POSIX path of (location of t)
        end try
        return {name of t, l, p}
    end tell
    """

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
        // The position is as of mid-call, not when the reply (or a new track's artwork) arrives.
        let sent = Date()
        let result = run(app.stateScript)
        let readAt = sent.addingTimeInterval(Date().timeIntervalSince(sent) / 2)
        guard let list = result.descriptor else {
            if result.errorNumber == -1743 {
                report(.permissionDenied, "Automation access to \(app.name) is denied. Enable it in System Settings › Privacy & Security › Automation › Auralis.")
            } else {
                report(.failed, "AppleScript error \(result.errorNumber): \(result.errorMessage)")
            }
            DispatchQueue.main.async { self.onUpdate?(nil) }
            return
        }
        let snapshot = makeSnapshot(from: list, readAt: readAt)
        report(.running, snapshot.map { "\($0.isPlaying ? "Playing" : "Paused"): \($0.title ?? "untitled")" } ?? "\(app.name) is stopped.",
               lastUpdate: Date())
        DispatchQueue.main.async { self.onUpdate?(snapshot) }
    }

    private func makeSnapshot(from list: NSAppleEventDescriptor, readAt: Date) -> PlaybackSnapshot? {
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
        var snapshot = PlaybackSnapshot(provider: app.kind, appBundleID: app.bundleID, appName: app.name, trackID: trackID,
                                        title: item(3)?.stringValue, artist: item(4)?.stringValue, album: item(5)?.stringValue,
                                        artworkKey: key, artworkURL: artworkURL, isPlaying: state == "playing",
                                        duration: duration, elapsed: item(7)?.doubleValue, elapsedAt: readAt)
        Self.readSecondary(list, app: app, into: &snapshot)
        return snapshot
    }

    /// Items 9–12 of the state list: shuffle, repeat (a boolean for Spotify, off/one/all for Music), volume, favorite.
    static func readSecondary(_ list: NSAppleEventDescriptor, app: ScriptableApp, into snapshot: inout PlaybackSnapshot) {
        func item(_ i: Int) -> NSAppleEventDescriptor? { i <= list.numberOfItems ? list.atIndex(i) : nil }
        func flag(_ d: NSAppleEventDescriptor?) -> Bool? {
            switch d?.descriptorType {
            case typeTrue: return true
            case typeFalse: return false
            case typeBoolean: return d?.booleanValue
            default: return nil
            }
        }
        snapshot.shuffle = flag(item(9))
        if let on = flag(item(10)) {
            snapshot.repeatMode = on ? .all : .off
        } else {
            snapshot.repeatMode = item(10)?.stringValue.flatMap(RepeatMode.init(rawValue:))
        }
        snapshot.repeatModes = snapshot.repeatMode == nil ? [] : app.repeatModes
        if let volume = item(11), [typeSInt16, typeSInt32, typeSInt64].contains(volume.descriptorType) {
            snapshot.volume = Int(volume.int32Value)
        }
        snapshot.favorite = flag(item(12))
        snapshot.link = app.link(snapshot.trackID)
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
