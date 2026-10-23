import AppKit

/// System-wide Now Playing (browsers, YouTube, YouTube Music, any app publishing Media Session /
/// MPNowPlayingInfoCenter metadata).
///
/// MediaRemote is private and, since macOS 15.4, only answers Apple-entitled processes. Auralis therefore runs
/// its small helper dylib inside Apple's `/usr/bin/perl` (the approach used by the open-source
/// ungive/mediaremote-adapter) and talks to it over pipes. This uses no privilege escalation and reads only what
/// the system Now Playing widget already shows, but it is unsupported: a future macOS update may close it,
/// in which case this provider reports `.failed` and the dedicated Spotify/Music providers keep working.
final class SystemNowPlayingProvider: MusicProvider {
    let kind = ProviderKind.system
    var onUpdate: ((PlaybackSnapshot?) -> Void)?
    var onStatus: ((ProviderStatus) -> Void)?

    static let perlScript = """
    use strict; use warnings; require DynaLoader;
    my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die "dl_load_file: " . DynaLoader::dl_error() . "\\n";
    my $sym = DynaLoader::dl_find_symbol($lib, "auralis_nowplaying_run") or die "helper symbol missing\\n";
    DynaLoader::dl_install_xsub("main::run", $sym);
    main::run();
    """

    private var process: Process?
    private var input: FileHandle?
    private var running = false
    private var recentExits: [Date] = []
    private var lastSnapshot: PlaybackSnapshot?
    private var lastArtworkHash: String?
    private var lastError: String?

    var helperURL: URL? {
        Bundle.main.privateFrameworksURL?.appendingPathComponent("libAuralisNowPlaying.dylib")
    }

    private var enabled = false

    func start() {
        enabled = true
        guard !running else { return }
        running = true
        recentExits.removeAll()
        launch()
    }

    func stop() {
        enabled = false
        running = false
        process?.terminate()
        process = nil
        input = nil
        lastSnapshot = nil
        onStatus?(ProviderStatus(state: .inactive, detail: "System Now Playing integration is turned off.", lastUpdate: nil))
        onUpdate?(nil)
    }

    func refresh() { write("refresh") }

    func send(_ command: PlaybackCommand) {
        let words: [PlaybackCommand: String] = [.togglePlayPause: "toggle", .play: "play", .pause: "pause", .next: "next", .previous: "previous"]
        if let word = words[command] { write(word) }
    }

    private func write(_ line: String) {
        try? input?.write(contentsOf: Data((line + "\n").utf8))
    }

    private func launch() {
        guard let helperURL, FileManager.default.fileExists(atPath: helperURL.path) else {
            onStatus?(ProviderStatus(state: .failed, detail: "Helper library missing from the app bundle. Rebuild Auralis.", lastUpdate: nil))
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-e", Self.perlScript, helperURL.path]
        let stdout = Pipe(), stdin = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardInput = stdin
        process.standardError = stderr

        var buffer = Data() // Only touched by the stdout readability handler (serial).
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                if let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
                    // Decode artwork off the main thread.
                    if let base64 = message["artwork"] as? String, let hash = message["artworkHash"] as? String,
                       let data = Data(base64Encoded: base64) {
                        ArtworkManager.shared.insert(data, key: hash)
                    }
                    DispatchQueue.main.async { self?.handle(message) }
                }
            }
        }
        process.terminationHandler = { [weak self] finished in
            let errorText = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            DispatchQueue.main.async { self?.helperExited(code: finished.terminationStatus, stderr: errorText) }
        }
        do {
            try process.run()
            self.process = process
            input = stdin.fileHandleForWriting
            onStatus?(ProviderStatus(state: .waitingForPermission, detail: "Starting Now Playing helper…", lastUpdate: nil))
        } catch {
            onStatus?(ProviderStatus(state: .failed, detail: "Could not start /usr/bin/perl: \(error.localizedDescription)", lastUpdate: nil))
        }
    }

    private func helperExited(code: Int32, stderr: String) {
        process = nil
        input = nil
        guard running else { return }
        lastSnapshot = nil
        onUpdate?(nil)
        let now = Date()
        recentExits = recentExits.filter { now.timeIntervalSince($0) < 120 } + [now]
        let reason = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if recentExits.count >= 3 {
            onStatus?(ProviderStatus(state: .failed, detail: "Now Playing helper keeps exiting (code \(code)). \(reason.isEmpty ? lastError ?? "" : reason) Use Refresh Music Detection to retry.", lastUpdate: nil))
            running = false
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.running, self.process == nil else { return }
            self.launch()
        }
    }

    /// Retries after repeated failures (used by "Refresh Music Detection").
    func restartIfFailed() {
        if !running && enabled { start() }
    }

    private func handle(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "ready":
            onStatus?(ProviderStatus(state: .running, detail: "Connected to system Now Playing.", lastUpdate: Date()))
        case "fatal", "error":
            lastError = message["message"] as? String
            if message["type"] as? String == "fatal" {
                onStatus?(ProviderStatus(state: .failed, detail: lastError ?? "Helper failed.", lastUpdate: nil))
            }
        case "nowPlaying":
            let snapshot = Self.snapshot(from: message)
            lastSnapshot = snapshot
            let detail = snapshot.map { "\($0.appName): \($0.title ?? "untitled")" } ?? "Nothing is playing system-wide."
            onStatus?(ProviderStatus(state: .running, detail: detail, lastUpdate: Date()))
            onUpdate?(snapshot)
        default:
            break
        }
    }

    static func snapshot(from message: [String: Any], now: Date = Date()) -> PlaybackSnapshot? {
        if message["empty"] as? Bool == true { return nil }
        let bundle = message["bundle"] as? String
        let appName = (message["appName"] as? String) ?? bundle.flatMap(Self.appName(forBundle:)) ?? "Unknown app"
        let elapsedAt = (message["timestamp"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? now
        let playing = message["playing"] as? Bool ?? ((message["rate"] as? Double ?? 0) > 0)
        let hash = message["artworkHash"] as? String
        // ponytail: if NSCache evicted the current artwork, it stays blank until the track changes.
        let artworkKey = hash.flatMap { ArtworkManager.shared.cachedImage(key: $0) != nil ? $0 : nil }
        return PlaybackSnapshot(provider: .system, appBundleID: bundle, appName: appName, trackID: message["id"] as? String,
                                title: message["title"] as? String, artist: message["artist"] as? String,
                                album: message["album"] as? String, artworkKey: artworkKey, isPlaying: playing,
                                duration: message["duration"] as? Double, elapsed: message["elapsed"] as? Double,
                                elapsedAt: elapsedAt, rate: message["rate"] as? Double ?? 1, updatedAt: now)
    }

    private static func appName(forBundle bundle: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
    }
}
