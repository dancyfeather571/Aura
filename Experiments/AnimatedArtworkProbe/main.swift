// AnimatedArtworkProbe: an isolated experiment, not part of Auralis. Finds Apple Music's animated album artwork
// ("motion art") through the catalog responses Music.app has already cached (read-only, no tokens, no account data),
// fetches one rendition from Apple's public video CDN into a small capped temporary cache, and plays it muted and
// looping with AVFoundation while measuring what it costs. The video files are plain, unencrypted fragmented MP4.
//
//   swiftc -O -swift-version 5 main.swift -o probe
//   ./probe index                                   albums in Music's cache that carry motion art
//   ./probe match <artist> <album>                  how a now-playing artist/album resolves
//   ./probe fetch <album ID> square|tall [min side] fetch one rendition, validate it, check the loop seam
//   ./probe play <album ID | file> square|tall [s]  window playback: static → video → hidden → visible

import AppKit
import AVFoundation
import SQLite3

setvbuf(stdout, nil, _IOLBF, 0)
func fail(_ s: String) -> Never { print(s); exit(1) }
let args = CommandLine.arguments.dropFirst().map { $0 }
let musicCache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.apple.Music")

// MARK: Music's cached catalog responses (read-only)

struct Album { let id, artist, name: String; let square, tall, artwork: String? }

func cachedBodies(_ dir: URL, where filter: String) -> [(key: String, body: Data)] {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(dir.appendingPathComponent("Cache.db").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        fail("Can't open \(dir.lastPathComponent)/Cache.db read-only")
    }
    sqlite3_busy_timeout(db, 250)
    var st: OpaquePointer?
    defer { sqlite3_finalize(st) }
    let sql = """
        SELECT r.request_key, d.isDataOnFS, d.receiver_data FROM cfurl_cache_response r
        JOIN cfurl_cache_receiver_data d USING(entry_ID) WHERE r.request_key LIKE '\(filter)'
        """
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { fail("Unknown cache layout: \(String(cString: sqlite3_errmsg(db)))") }
    var out: [(String, Data)] = []
    while sqlite3_step(st) == SQLITE_ROW {
        let key = String(cString: sqlite3_column_text(st, 0))
        let blob = sqlite3_column_blob(st, 2).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(st, 2))) } ?? Data()
        // Large bodies live in fsCachedData; the row then holds the file's name.
        let body = sqlite3_column_int(st, 1) != 0
            ? (try? Data(contentsOf: dir.appendingPathComponent("fsCachedData/" + String(decoding: blob, as: UTF8.self))))
            : blob
        if let body { out.append((key, body)) }
    }
    return out
}

func catalogAlbums() -> [Album] {
    var found: [String: Album] = [:]
    func walk(_ o: Any) {
        if let d = o as? [String: Any] {
            if d["type"] as? String == "albums", let id = d["id"] as? String, let a = d["attributes"] as? [String: Any],
               let name = a["name"] as? String {
                let ev = a["editorialVideo"] as? [String: Any] ?? [:]
                func video(_ keys: String...) -> String? { keys.lazy.compactMap { (ev[$0] as? [String: Any])?["video"] as? String }.first }
                let album = Album(id: id, artist: a["artistName"] as? String ?? "", name: name,
                                  square: video("motionSquareVideo1x1", "motionDetailSquare"),
                                  tall: video("motionTallVideo3x4", "motionDetailTall"),
                                  artwork: (a["artwork"] as? [String: Any])?["url"] as? String)
                // The same album shows up in several responses; keep the one that knows the most.
                if found[id]?.square == nil && found[id]?.tall == nil { found[id] = album }
            }
            d.values.forEach(walk)
        } else if let a = o as? [Any] {
            a.forEach(walk)
        }
    }
    for (_, body) in cachedBodies(musicCache, where: "%amp-api%/v1/%") {
        if let json = try? JSONSerialization.jsonObject(with: body) { walk(json) }
    }
    return found.values.sorted { ($0.artist, $0.name) < ($1.artist, $1.name) }
}

// MARK: Matching a now-playing artist and album (all Auralis knows about a Music track)

// ponytail: diacritic folding also folds kana voicing marks (ベ = ヘ); fold Latin only if that ever matters.
func normalize(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: " and ").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
}
func stripEdition(_ s: String) -> String {
    s.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"(?i)\s+-\s+(single|ep)\s*$"#, with: "", options: .regularExpression)
}
func artistMatches(_ a: String, _ b: String) -> Bool {
    let (a, b) = (normalize(a).replacingOccurrences(of: #"^the "#, with: "", options: .regularExpression),
                  normalize(b).replacingOccurrences(of: #"^the "#, with: "", options: .regularExpression))
    return !a.isEmpty && !b.isEmpty && (a == b || " \(a) ".contains(" \(b) ") || " \(b) ".contains(" \(a) "))
}
/// 2: same title; 1: same once edition markers are dropped ("Fancy That" vs "Fancy That - EP"); 0: different.
func albumScore(_ local: String, _ remote: String) -> Int {
    if normalize(local) == normalize(remote) { return 2 }
    let (a, b) = (normalize(stripEdition(local)), normalize(stripEdition(remote)))
    return !a.isEmpty && a == b ? 1 : 0
}
func matches(artist: String, album: String, in albums: [Album]) -> [(Album, Int)] {
    albums.compactMap { a in
        guard artistMatches(artist, a.artist) else { return nil }
        let s = albumScore(album, a.name)
        return s > 0 ? (a, s) : nil
    }.sorted { $0.1 > $1.1 }
}

// MARK: HLS: one rendition, which Apple serves as a single fragmented MP4

struct Variant { let url: URL; let width, height, bandwidth: Int; let codec: String }

func get(_ url: URL) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(from: url)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return data
}
func attribute(_ name: String, in line: String) -> String? {
    guard let r = line.range(of: #"[:,]\#(name)=("[^"]*"|[^,]*)"#, options: .regularExpression) else { return nil }
    return String(line[r].dropFirst(name.count + 2)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
}
func variants(master: URL) async throws -> [Variant] {
    let lines = String(decoding: try await get(master), as: UTF8.self).components(separatedBy: .newlines)
    return lines.indices.compactMap { i in
        guard lines[i].hasPrefix("#EXT-X-STREAM-INF:"), i + 1 < lines.count, let url = URL(string: lines[i + 1], relativeTo: master),
              let size = attribute("RESOLUTION", in: lines[i])?.split(separator: "x").compactMap({ Int($0) }), size.count == 2 else { return nil }
        return Variant(url: url.absoluteURL, width: size[0], height: size[1], bandwidth: Int(attribute("BANDWIDTH", in: lines[i]) ?? "") ?? 0,
                       codec: attribute("CODECS", in: lines[i]) ?? "?")
    }
}
/// The smallest rendition whose short side covers `minSide` (HEVC first: smaller and hardware-decoded), else the largest.
func pick(_ vs: [Variant], minSide: Int) -> Variant? {
    let big = vs.filter { min($0.width, $0.height) >= minSide }
    if big.isEmpty { return vs.max { $0.width * $0.height < $1.width * $1.height } }
    return big.min { ($0.codec.hasPrefix("hvc1") ? 0 : 1, $0.width * $0.height, $0.bandwidth) < ($1.codec.hasPrefix("hvc1") ? 0 : 1, $1.width * $1.height, $1.bandwidth) }
}

let videoCache = FileManager.default.temporaryDirectory.appendingPathComponent("AuralisAnimatedArtworkProbe", isDirectory: true)
let videoCacheLimit = 40 << 20, fileLimit = 20 << 20

/// Downloads the rendition's one MP4 into the capped cache (oldest files evicted first) and returns its path.
func download(_ v: Variant) async throws -> URL {
    let playlist = String(decoding: try await get(v.url), as: UTF8.self)
    guard !playlist.contains("#EXT-X-KEY") else { fail("Encrypted rendition; not touching it.") }
    let uris = Set(playlist.components(separatedBy: .newlines).filter { !$0.isEmpty && !$0.hasPrefix("#") })
    guard uris.count == 1, let file = URL(string: uris.first!, relativeTo: v.url)?.absoluteURL else {
        fail("Rendition isn't a single file (\(uris.count) URIs); would need real HLS playback.")
    }
    try FileManager.default.createDirectory(at: videoCache, withIntermediateDirectories: true)
    let local = videoCache.appendingPathComponent(file.lastPathComponent)
    if FileManager.default.fileExists(atPath: local.path) {
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: local.path)
        return local
    }
    let (data, response) = try await URLSession.shared.data(from: file)
    guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= fileLimit else { fail("Download refused: \(data.count) bytes") }
    try data.write(to: local)
    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
    var files = try FileManager.default.contentsOfDirectory(at: videoCache, includingPropertiesForKeys: keys).map {
        ($0, try $0.resourceValues(forKeys: Set(keys)))
    }.sorted { $0.1.contentModificationDate! > $1.1.contentModificationDate! }
    var total = 0
    files.removeAll { total += $0.1.fileSize ?? 0; return total <= videoCacheLimit }
    files.forEach { try? FileManager.default.removeItem(at: $0.0) }
    return local
}

// MARK: Validating the file and its loop seam

func gray(_ image: CGImage) -> [UInt8] {
    var px = [UInt8](repeating: 0, count: 64 * 64)
    let ctx = CGContext(data: &px, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
                        bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
    return px
}
func difference(_ a: [UInt8], _ b: [UInt8]) -> Double { Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count) }

func validate(_ file: URL) async throws {
    let asset = AVURLAsset(url: file)
    let duration = try await asset.load(.duration).seconds
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { fail("No video track") }
    let (size, fps, formats) = try await track.load(.naturalSize, .nominalFrameRate, .formatDescriptions)
    let codec = formats.first.map { CMFormatDescriptionGetMediaSubType($0) }.map { String(bytes: withUnsafeBytes(of: $0.bigEndian) { Array($0) }, encoding: .ascii)! } ?? "?"
    let audio = try await asset.loadTracks(withMediaType: .audio).count
    let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    print(String(format: "File: %@  %.1f MB, %@ %.0fx%.0f (%.3f), %.2f fps, %.2f s, %d audio track(s), playable %@",
                 file.lastPathComponent, Double(bytes) / 1_048_576, codec, size.width, size.height, size.width / size.height,
                 fps, duration, audio, try await asset.load(.isPlayable) ? "yes" : "no"))

    let gen = AVAssetImageGenerator(asset: asset)
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    let frame = 1 / Double(fps)
    func at(_ t: Double) async throws -> CGImage { try await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image }
    let first = try await at(0), second = try await at(frame), last = try await at(duration - frame), middle = try await at(duration / 2)
    print(String(format: "Loop seam: last→first frame differs by %.2f (adjacent frames %.2f, first vs middle %.2f; 0–255 gray)",
                 difference(gray(last), gray(first)), difference(gray(first), gray(second)), difference(gray(first), gray(middle))))
    let png = file.deletingPathExtension().appendingPathExtension("png")
    let dest = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, middle, nil)
    CGImageDestinationFinalize(dest)
    print("Middle frame: \(png.path)")
}

// MARK: Cost

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}
func cpuSeconds() -> Double {
    var u = rusage()
    getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
}
/// Hardware decoding can run in VideoToolbox's XPC service rather than in-process; count it too.
func decoderCPU() -> Double {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-Ao", "%cpu=,comm="]
    p.standardOutput = out
    try? p.run()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)  // drain before waiting
    p.waitUntilExit()
    return text.split(separator: "\n")
        .filter { $0.contains("VTDecoderXPCService") }.compactMap { Double($0.split(separator: " ").first ?? "") }.reduce(0, +)
}

// MARK: Playback

final class Playback: NSObject {
    let window: NSWindow
    let player = AVQueuePlayer()
    var looper: AVPlayerLooper?
    let videoLayer: AVPlayerLayer
    var ready: NSKeyValueObservation?
    var lastTick: (wall: Double, time: Double, item: AVPlayerItem?) = (0, 0, nil)
    var seamStalls: [Double] = []

    init(file: URL?, still: NSImage?, aspect: CGFloat) {
        let height: CGFloat = 420
        window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: height * aspect, height: height),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Animated artwork probe (muted)"
        window.isReleasedWhenClosed = false
        let view = window.contentView!
        view.wantsLayer = true
        // The static artwork stays underneath: it's what shows until the first video frame, and if the video fails.
        view.layer!.contents = still
        view.layer!.contentsGravity = .resizeAspectFill
        videoLayer = AVPlayerLayer(player: player)
        videoLayer.frame = view.bounds
        videoLayer.videoGravity = .resizeAspect
        videoLayer.isHidden = true
        view.layer!.addSublayer(videoLayer)
        super.init()

        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        if let file {
            // Music's own cache files have no extension, so say what they are.
            let asset = AVURLAsset(url: file, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset))
            ready = videoLayer.observe(\.isReadyForDisplay) { layer, _ in DispatchQueue.main.async { layer.isHidden = !layer.isReadyForDisplay } }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            self?.visibilityChanged()
        }
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 120), queue: .main) { [weak self] t in self?.tick(t.seconds) }
    }

    var wantsPlayback = false
    func visibilityChanged() {
        if wantsPlayback && window.occlusionState.contains(.visible) { player.play() } else { player.pause() }
    }

    /// At a loop boundary, any wall time beyond the video time that passed is a stall.
    func tick(_ t: Double) {
        let wall = CACurrentMediaTime(), item = player.currentItem
        if let old = lastTick.item, item !== old, player.rate > 0 {
            let remaining = old.duration.seconds - lastTick.time
            seamStalls.append(max(0, (wall - lastTick.wall) - remaining - t))
        }
        lastTick = (wall, t, item)
    }
}

@MainActor func run(file: URL?, still: NSImage?, aspect: CGFloat, seconds: Int) {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let pb = Playback(file: file, still: still, aspect: aspect)
    // The probe keeps sampling while hidden; App Nap would otherwise throttle its timer (an app wouldn't do this).
    let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "measuring")
    _ = activity
    pb.window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)

    // Phases: the still alone, the video, the window hidden, the window back.
    let phases: [(String, Int, () -> Void)] = [
        ("static", 3, {}),
        ("playing", seconds, { pb.wantsPlayback = true; pb.visibilityChanged() }),
        ("hidden", 4, { pb.window.orderOut(nil) }),
        ("visible again", 3, { pb.window.orderFront(nil) }),
    ]
    var rows: [(String, Double, Double, Double)] = []
    var phase = 0, elapsed = 0
    var mark = (cpu: cpuSeconds(), wall: CACurrentMediaTime())
    func sample(_ name: String) {
        let now = (cpu: cpuSeconds(), wall: CACurrentMediaTime())
        let cpu = 100 * (now.cpu - mark.cpu) / (now.wall - mark.wall), dec = decoderCPU(), mem = footprintMB()
        mark = now
        rows.append((name, cpu, dec, mem))
        print(String(format: "%-14@ cpu %5.1f%%  decoder %4.1f%%  footprint %6.1f MB  rate %.0f  loops %d  layer %@",
                     name, cpu, dec, mem, pb.player.rate, pb.looper?.loopCount ?? 0, pb.videoLayer.isHidden ? "still" : "video"))
    }
    phases[0].2()
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
        sample(phases[phase].0)
        elapsed += 1
        if elapsed == phases[phase].1 {
            phase += 1
            elapsed = 0
            guard phase < phases.count else {
                timer.invalidate()
                for (name, _, _) in phases {
                    let r = rows.filter { $0.0 == name }.dropFirst()  // the first second of a phase is the transition
                    guard !r.isEmpty else { continue }
                    print(String(format: "Mean %-14@ cpu %5.1f%%  decoder %4.1f%%  footprint %6.1f MB", name,
                                 r.map(\.1).reduce(0, +) / Double(r.count), r.map(\.2).reduce(0, +) / Double(r.count), r.map(\.3).max()!))
                }
                if let looper = pb.looper {
                    print("Looper status \(looper.status.rawValue) (1 = ready), error \(looper.error.map { "\($0)" } ?? "none"), loops \(looper.loopCount)")
                    print("Seam stalls (s): \(pb.seamStalls.map { String(format: "%.3f", $0) })")
                }
                exit(0)
            }
            phases[phase].2()
        }
    }
}

// MARK: Commands

func album(_ id: String) -> Album {
    guard let a = catalogAlbums().first(where: { $0.id == id }) else { fail("Album \(id) isn't in Music's cache.") }
    return a
}
func stillImage(_ a: Album) async -> NSImage? {
    guard let t = a.artwork, let url = URL(string: t.replacingOccurrences(of: "{w}", with: "600").replacingOccurrences(of: "{h}", with: "600")
        .replacingOccurrences(of: "{f}", with: "jpg")) else { return nil }
    return (try? await get(url)).flatMap(NSImage.init(data:))
}
func rendition(_ a: Album, _ shape: String, minSide: Int) async throws -> Variant? {
    guard let master = (shape == "tall" ? a.tall : a.square).flatMap(URL.init(string:)) else { return nil }
    let vs = try await variants(master: master)
    let shapes = Set(vs.map { String(format: "%.3f", Double($0.width) / Double($0.height)) })
    print("\(a.artist) – \(a.name) [\(a.id)] \(shape): \(vs.count) renditions, \(Set(vs.map(\.codec)).sorted()), aspect \(shapes.sorted()), " +
          "\(vs.map { "\($0.width)x\($0.height)" }.first ?? "")…\(vs.map { "\($0.width)x\($0.height)" }.last ?? "")")
    return pick(vs, minSide: minSide)
}

Task { @MainActor in do {
    switch args.first {
    case "index":
        let all = catalogAlbums(), motion = all.filter { $0.square != nil || $0.tall != nil }
        print("\(all.count) albums in Music's cached catalog responses, \(motion.count) with motion art:")
        for a in motion { print("  \(a.id)  \(a.square != nil ? "square" : "      ") \(a.tall != nil ? "tall" : "    ")  \(a.artist) – \(a.name)") }
        let local = cachedBodies(musicCache.appendingPathComponent("MusicUIVideoArtworkCache"), where: "%.mp4")
        print("Music's own video artwork cache: \(local.count) MP4 file(s): \(local.map { URL(string: $0.key)!.lastPathComponent })")
    case "match" where args.count == 3:
        let found = matches(artist: args[1], album: args[2], in: catalogAlbums())
        if found.isEmpty { print("No match: static artwork.") }
        for (a, s) in found { print("\(s == 2 ? "exact  " : "edition") \(a.id)  \(a.artist) – \(a.name)  square \(a.square != nil), tall \(a.tall != nil)") }
    case "fetch" where args.count >= 3:
        let started = CACurrentMediaTime()
        guard let v = try await rendition(album(args[1]), args[2], minSide: Int(args.count > 3 ? args[3] : "") ?? 600) else { fail("No \(args[2]) motion art.") }
        print("Picked \(v.width)x\(v.height) \(v.codec) \(v.bandwidth / 1000) kb/s")
        let file = try await download(v)
        print(String(format: "Resolved and fetched in %.2f s", CACurrentMediaTime() - started))
        try await validate(file)
    case "play" where args.count >= 3:
        let seconds = Int(args.count > 3 ? args[3] : "") ?? 12
        if FileManager.default.fileExists(atPath: args[1]) {
            let url = URL(fileURLWithPath: args[1])
            let size = try await AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"]).loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? CGSize(width: 1, height: 1)
            await run(file: url, still: nil, aspect: size.width / size.height, seconds: seconds)
        } else {
            let a = album(args[1])
            let v = try await rendition(a, args[2], minSide: 600)
            var file: URL?
            if let v { file = try await download(v) }
            let still = await stillImage(a)
            await run(file: file, still: still, aspect: v.map { CGFloat($0.width) / CGFloat($0.height) } ?? 1, seconds: seconds)
        }
    default:
        fail("usage: probe index | match <artist> <album> | fetch <album ID> square|tall [min side] | play <album ID | file> square|tall [seconds]")
    }
    if args.first != "play" { exit(0) }
} catch {
    fail("\(error)")
} }
/// On this Mac something sends a regular app a Quit event once it has no visible window; the probe quits on its own.
final class KeepRunning: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { print("(quit request ignored)"); return .terminateCancel }
}
let keepRunning = KeepRunning()
NSApplication.shared.delegate = keepRunning
// AppKit's run loop owns the main thread; the command runs on it as a task.
NSApplication.shared.run()
