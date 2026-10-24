import AVFoundation
import AppKit
import CryptoKit
import OSLog
import SQLite3
import SwiftUI

// Animated album artwork: Apple Music's own motion covers, found in the catalog responses Music.app has already cached
// (read-only, like its lyrics; no tokens, no account data), fetched one rendition at a time from Apple's video CDN
// into a capped cache, and played muted and looping over the static cover. The files are plain, unencrypted MP4.
// Music only caches an album's motion cover once it has loaded that album's page, so many albums never get one here;
// those keep the static cover, quietly.

/// The motion covers of the album the current track belongs to.
struct MotionArtwork: Equatable {
    /// The session track it was found for: shown only while that track is current.
    let trackID: String
    let albumID: String
    let square: URL?
    let tall: URL?
}

@Observable
final class MotionArtworkModel {
    var current: MotionArtwork?

    /// The motion cover for `snapshot`, never one found for another track.
    func artwork(for snapshot: PlaybackSnapshot?) -> MotionArtwork? {
        guard let current, current.trackID == snapshot?.trackID else { return nil }
        return current
    }
}

// MARK: - Music's cache

/// Finds which album edition is playing and whether Music has its motion cover. The edition comes from the song Music
/// itself requested for playback (its catalog `url` names the album), so a deluxe, clean or explicit twin with the
/// same title is never mistaken for it. The cache layout is private to Music; when it can't be read, nothing new is
/// learned.
///
/// Music trims its URL cache whenever it likes, motion covers included, so what's read from it is remembered here
/// (album covers, and which album each played song belongs to) and survives that and a relaunch. The same rules
/// apply to the memory as to the cache: it only ever holds what Music itself fetched.
actor AppleMusicMotionCache {
    static let shared = AppleMusicMotionCache()

    struct Track: Equatable {
        var title: String
        var artist: String
        var album: String
        var duration: TimeInterval
    }

    struct Album: Codable, Equatable {
        let id: String
        let artist: String
        let name: String
        let square: URL?
        let tall: URL?
        var hasMotion: Bool { square != nil || tall != nil }
    }

    private struct Song: Codable { let name, artist, album: String; let duration: TimeInterval?; let albumID: String; var stamp: String }
    /// When an album or song was last seen in Music's cache: the oldest go first once the memory is full.
    private struct Seen<T: Codable>: Codable { var item: T; var stamp: String }
    private struct Memory: Codable {
        var albums: [String: Seen<Album>] = [:]
        var songs: [String: Song] = [:]
    }

    private let root: URL
    private let index: URL?
    private static let limit = 5000
    /// Music's cache rows already read: each is read once.
    private var read = Set<Int64>()
    private var memory: Memory?

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.apple.Music"),
         index: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.alemartinez.Auralis/motion-index.json")) {
        self.root = root
        self.index = index
    }

    func album(for track: Track) -> Album? {
        var memory = self.memory ?? index.flatMap { try? JSONDecoder().decode(Memory.self, from: Data(contentsOf: $0)) } ?? Memory()
        if learn(into: &memory) { save(&memory) }
        self.memory = memory
        let albums = memory.albums.values.map(\.item)
        // The exact recording, as Music requested it for playback; its album is the edition that's playing.
        // ponytail: the newest request wins when both a clean and an explicit edition were played; the track's own
        // catalog ID would settle it, but Music's AppleScript doesn't expose it.
        var newest: Song?
        for song in memory.songs.values where Self.same(song, track) && song.stamp >= (newest?.stamp ?? "") { newest = song }
        if let newest { return memory.albums[newest.albumID].map(\.item).flatMap { $0.hasMotion ? $0 : nil } }
        // No record of the song: only an album whose every same-titled edition seen has the very same motion cover.
        let fold = AppleMusicLyricsCache.fold
        let titled = albums.filter { fold($0.name) == fold(track.album) && Self.sameArtist($0.artist, track.artist) }
        guard let first = titled.first(where: { $0.hasMotion }),
              titled.allSatisfy({ $0.square == first.square && $0.tall == first.tall }) else { return nil }
        return first
    }

    /// Same title, artist and album (ignoring case, accents and punctuation) and within 2 s, as lyrics match.
    private static func same(_ song: Song, _ track: Track) -> Bool {
        let fold = AppleMusicLyricsCache.fold
        guard let duration = song.duration, abs(duration - track.duration) <= 2 else { return false }
        return fold(song.name) == fold(track.title) && fold(song.artist) == fold(track.artist) && fold(song.album) == fold(track.album)
    }

    /// Adds what Music's cache has gained since the last look. Returns whether anything changed.
    private func learn(into memory: inout Memory) -> Bool {
        var changed = false
        for (stamp, songs, albums) in newResponses() {
            for album in albums {
                // A response that didn't ask for motion covers doesn't erase one already known.
                if let known = memory.albums[album.id], known.item.hasMotion, !album.hasMotion { continue }
                if memory.albums[album.id]?.item != album { changed = true }
                memory.albums[album.id] = Seen(item: album, stamp: stamp)
            }
            for var song in songs {
                song.stamp = stamp
                let key = [song.albumID, song.name, song.artist, song.album, song.duration.map { String(Int($0.rounded())) } ?? ""]
                    .joined(separator: "|")
                if stamp > memory.songs[key]?.stamp ?? "" { memory.songs[key] = song; changed = true }
            }
        }
        return changed
    }

    private func save(_ memory: inout Memory) {
        if memory.albums.count > Self.limit {
            memory.albums = Dictionary(uniqueKeysWithValues: memory.albums.sorted { $0.value.stamp > $1.value.stamp }.prefix(Self.limit).map { ($0.key, $0.value) })
        }
        if memory.songs.count > Self.limit {
            memory.songs = Dictionary(uniqueKeysWithValues: memory.songs.sorted { $0.value.stamp > $1.value.stamp }.prefix(Self.limit).map { ($0.key, $0.value) })
        }
        guard let index, let data = try? JSONEncoder().encode(memory) else { return }
        try? FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: index, options: .atomic)
    }

    /// "Kali Uchis" plays "Kali Uchis & Peso Pluma": one artist's words inside the other's.
    static func sameArtist(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> String {
            " " + s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") + " "
        }
        let (x, y) = (words(a), words(b))
        return x.count > 2 && y.count > 2 && (x.contains(y) || y.contains(x))
    }

    /// The catalog responses Music's cache has gained since the last call (none if it can't be read).
    private func newResponses() -> [(stamp: String, songs: [Song], albums: [Album])] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let path = root.appendingPathComponent("Cache.db").path
        guard FileManager.default.isReadableFile(atPath: path), sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        sqlite3_busy_timeout(db, 250)
        var statement: OpaquePointer?
        // Catalog pages, and Home's shelves (`/v1/me/recommendations`), which carry motion covers too.
        let sql = """
            SELECT r.entry_ID, r.time_stamp, d.isDataOnFS, d.receiver_data FROM cfurl_cache_response r
            JOIN cfurl_cache_receiver_data d USING(entry_ID) WHERE r.request_key LIKE 'https://amp-api%/v1/%'
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var found: [(String, [Song], [Album])] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = sqlite3_column_int64(statement, 0)
            guard read.insert(id).inserted else { continue }
            let stamp = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            let bytes = sqlite3_column_blob(statement, 3), count = Int(sqlite3_column_bytes(statement, 3))
            var body = bytes.map { Data(bytes: $0, count: count) } ?? Data()
            if sqlite3_column_int(statement, 2) == 1 {
                // The blob names a file in fsCachedData; only a plain UUID-shaped name is followed.
                guard let name = String(data: body, encoding: .utf8), name.range(of: "^[0-9A-Fa-f-]{36}$", options: .regularExpression) != nil,
                      let data = try? Data(contentsOf: root.appendingPathComponent("fsCachedData").appendingPathComponent(name)) else { continue }
                body = data
            }
            let (songs, albums) = Self.decode(body)
            found.append((stamp, songs, albums))
        }
        return found
    }

    /// Every song (with the album its catalog link names) and every album in one response, wherever they're nested.
    private static func decode(_ data: Data) -> (songs: [Song], albums: [Album]) {
        var entry: (songs: [Song], albums: [Album]) = ([], [])
        func walk(_ object: Any) {
            if let d = object as? [String: Any] {
                if let a = d["attributes"] as? [String: Any], let name = a["name"] as? String, let id = d["id"] as? String {
                    switch d["type"] as? String {
                    case "songs":
                        if let link = (a["url"] as? String).flatMap(URLComponents.init(string:)), link.path.contains("/album/"),
                           let album = link.path.split(separator: "/").last.map(String.init), album.allSatisfy(\.isNumber) {
                            entry.songs.append(Song(name: name, artist: a["artistName"] as? String ?? "", album: a["albumName"] as? String ?? "",
                                                    duration: (a["durationInMillis"] as? Double).map { $0 / 1000 }, albumID: album, stamp: ""))
                        }
                    case "albums":
                        let video = a["editorialVideo"] as? [String: Any] ?? [:]
                        func url(_ keys: String...) -> URL? {
                            keys.lazy.compactMap { (video[$0] as? [String: Any])?["video"] as? String }.compactMap(MotionVideoCache.trusted).first
                        }
                        entry.albums.append(Album(id: id, artist: a["artistName"] as? String ?? "", name: name,
                                                  square: url("motionSquareVideo1x1", "motionDetailSquare"),
                                                  tall: url("motionTallVideo3x4", "motionDetailTall")))
                    default: break
                    }
                }
                d.values.forEach(walk)
            } else if let a = object as? [Any] {
                a.forEach(walk)
            }
        }
        if let json = try? JSONSerialization.jsonObject(with: data) { walk(json) }
        return entry
    }
}

// MARK: - Video files

/// One rendition per motion cover and size, kept on disk (newest used first, oldest evicted past the limit) so a
/// cover plays again without the network, offline included.
actor MotionVideoCache {
    /// Replaceable so tests can point the players at a fixture folder.
    static var shared = MotionVideoCache()

    struct Variant: Equatable { let url: URL; let width, height, bandwidth: Int; let codec: String }

    private let directory: URL
    private let limit: Int
    private static let fileLimit = 40 << 20
    /// Downloads under way, so two surfaces asking for the same file share one.
    private var inFlight: [String: Task<URL?, Never>] = [:]

    init(directory: URL? = nil, limit: Int = 200 << 20) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.alemartinez.Auralis/MotionArtwork", isDirectory: true)
        self.limit = limit
    }

    /// Only Apple's own HTTPS hosts: the URLs come from another app's cache.
    static func trusted(_ string: String) -> URL? {
        guard let url = URL(string: string), url.scheme == "https", let host = url.host?.lowercased(),
              host == "apple.com" || host.hasSuffix(".apple.com") else { return nil }
        return url
    }

    /// A local file of the motion cover at `master` whose short side is at least `pixels` (or the best there is).
    func file(for master: URL, pixels: Int) async -> URL? {
        let key = Self.key(master)
        let want = min(max(pixels, 360), 1440)
        if let cached = cached(key).first(where: { $0.side >= want }) { return touch(cached.url) }
        let task = inFlight["\(key)-\(want)"] ?? Task { await self.download(master, key: key, want: want) }
        inFlight["\(key)-\(want)"] = task
        let url = await task.value
        inFlight["\(key)-\(want)"] = nil
        // Offline, or the download failed: a smaller copy beats none.
        return url ?? cached(key).last.map { touch($0.url) }
    }

    private func download(_ master: URL, key: String, want: Int) async -> URL? {
        guard let playlist = await Self.text(master), let variant = Self.pick(Self.variants(playlist, base: master), minSide: want),
              let media = await Self.text(variant.url), !media.contains("#EXT-X-KEY") else { return nil }
        // Apple serves each rendition as one fragmented MP4 addressed by byte ranges: fetching it whole gets the loop.
        let uris = Set(media.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") })
        guard uris.count == 1, let file = URL(string: uris.first!, relativeTo: variant.url)?.absoluteURL,
              Self.trusted(file.absoluteString) != nil else { return nil }
        let name = "\(key)_\(variant.width)x\(variant.height).mp4"
        let destination = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) { return touch(destination) }
        do {
            let (temporary, response) = try await URLSession.shared.download(from: file)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let size = (try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
            guard (response as? HTTPURLResponse)?.statusCode == 200, size <= Self.fileLimit else { return nil }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            return nil
        }
        evict(keeping: destination)
        return destination
    }

    /// This cover's files on disk, smallest first.
    private func cached(_ key: String) -> [(url: URL, side: Int)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> (URL, Int)? in
            guard name.hasPrefix(key + "_"), name.hasSuffix(".mp4") else { return nil }
            let size = name.dropFirst(key.count + 1).dropLast(4).split(separator: "x").compactMap { Int($0) }
            guard size.count == 2 else { return nil }
            return (directory.appendingPathComponent(name), min(size[0], size[1]))
        }.sorted { $0.1 < $1.1 }
    }

    private func touch(_ url: URL) -> URL {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    /// Oldest-used files go until the folder is within its limit.
    func evict(keeping kept: URL? = nil) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []).map {
            ($0, (try? $0.resourceValues(forKeys: keys)) ?? URLResourceValues())
        }.sorted { ($0.1.contentModificationDate ?? .distantPast) > ($1.1.contentModificationDate ?? .distantPast) }
        var total = 0
        for (url, values) in files {
            total += values.fileSize ?? 0
            if total > limit && url != kept { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// The middle of an animated cover's loop, from the same cached video the players use: a still for surfaces that
    /// don't animate (Wallposter) or a portrait cover when animation is off. The first frame is usually the regular cover.
    static func still(_ master: URL, pixels: Int) async -> NSImage? {
        guard let file = await shared.file(for: master, pixels: pixels) else { return nil }
        return await still(file: file)
    }

    static func still(file: URL) async -> NSImage? {
        let asset = AVURLAsset(url: file)
        guard let duration = try? await asset.load(.duration), duration.seconds > 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero // The frame asked for, not the nearest keyframe (often the first).
        generator.requestedTimeToleranceAfter = .zero
        guard let (image, _) = try? await generator.image(at: CMTimeMultiplyByRatio(duration, multiplier: 1, divisor: 2)) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    static func key(_ master: URL) -> String {
        SHA256.hash(data: Data(master.absoluteString.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    private static func text(_ url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1 << 20 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The video renditions an HLS master playlist lists, on Apple's hosts only.
    static func variants(_ playlist: String, base: URL) -> [Variant] {
        let lines = playlist.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        func attribute(_ name: String, _ line: String) -> String? {
            guard let r = line.range(of: #"[:,]\#(name)=("[^"]*"|[^,]*)"#, options: .regularExpression) else { return nil }
            return String(line[r].dropFirst(name.count + 2)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return lines.indices.compactMap { i in
            guard lines[i].hasPrefix("#EXT-X-STREAM-INF:"), i + 1 < lines.count,
                  let url = URL(string: lines[i + 1], relativeTo: base)?.absoluteURL, trusted(url.absoluteString) != nil,
                  let size = attribute("RESOLUTION", lines[i])?.split(separator: "x").compactMap({ Int($0) }), size.count == 2 else { return nil }
            return Variant(url: url, width: size[0], height: size[1], bandwidth: Int(attribute("BANDWIDTH", lines[i]) ?? "") ?? 0,
                           codec: attribute("CODECS", lines[i]) ?? "")
        }
    }

    /// The smallest rendition whose short side covers `minSide` (HEVC first: smaller files, decoded in hardware),
    /// else the largest.
    static func pick(_ variants: [Variant], minSide: Int) -> Variant? {
        let big = variants.filter { min($0.width, $0.height) >= minSide }
        guard !big.isEmpty else { return variants.max { $0.width * $0.height < $1.width * $1.height } }
        func rank(_ v: Variant) -> (Int, Int, Int) { (v.codec.hasPrefix("hvc1") ? 0 : 1, v.width * v.height, v.bandwidth) }
        return big.min { rank($0) < rank($1) }
    }
}

// MARK: - Finding it for the current track

/// Looks the current Apple Music track's album up in Music's cache while any surface uses animated covers; each
/// surface shows it only with its own setting on.
final class MotionArtworkService {
    static let log = Logger(subsystem: "com.alemartinez.Auralis", category: "MotionArtwork")
    private let store: SettingsStore
    private let session: MusicSessionManager
    private let cache: AppleMusicMotionCache
    private var trackID: String?
    private var task: Task<Void, Never>?

    init(store: SettingsStore, session: MusicSessionManager, cache: AppleMusicMotionCache = .shared) {
        self.store = store
        self.session = session
        self.cache = cache
        store.observe { [weak self] old, new in
            if old.motionArtworkWanted != new.motionArtworkWanted { DispatchQueue.main.async { self?.refresh() } }
        }
        trackSession()
        refresh()
    }

    private func trackSession() {
        withObservationTracking {
            _ = session.current?.trackID
            _ = session.current?.album
            _ = session.current?.duration
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.refresh(); self?.trackSession() }
        }
    }

    private func refresh() {
        let model = session.motion
        guard store.settings.motionArtworkWanted, let snapshot = session.current, let track = Self.track(snapshot) else {
            task?.cancel()
            trackID = nil
            model.current = nil
            return
        }
        // Same track, its metadata merely refreshed: keep what was found (or the lookup under way).
        guard snapshot.trackID != trackID || (model.current == nil && task == nil) else { return }
        trackID = snapshot.trackID
        task?.cancel()
        if model.current?.trackID != snapshot.trackID { model.current = nil }
        let id = snapshot.trackID, cache = cache
        task = Task { @MainActor [weak self] in
            // Music records a song's request a moment after it starts; look again a couple of times, quietly.
            for delay in [0.0, 3.0, 10.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                if let album = await cache.album(for: track) {
                    guard !Task.isCancelled, let self, self.session.current?.trackID == id else { return }
                    Self.log.info("Animated cover for album \(album.id, privacy: .public): square \(album.square != nil, privacy: .public), tall \(album.tall != nil, privacy: .public)")
                    self.session.motion.current = MotionArtwork(trackID: id, albumID: album.id, square: album.square, tall: album.tall)
                    return
                }
            }
            guard !Task.isCancelled else { return }
            Self.log.info("No animated cover for \(track.album, privacy: .private): static artwork")
            self?.task = nil
        }
    }

    /// Apple Music tracks only: other sources' covers aren't in Music's catalog cache.
    static func track(_ snapshot: PlaybackSnapshot) -> AppleMusicMotionCache.Track? {
        guard snapshot.appBundleID == ScriptableApp.appleMusic.bundleID, let title = snapshot.title, let artist = snapshot.artist,
              let album = snapshot.album, let duration = snapshot.duration else { return nil }
        return AppleMusicMotionCache.Track(title: title, artist: artist, album: album, duration: duration)
    }
}

// MARK: - Playback

enum MotionShape { case square, tall }

/// Over a static cover: the album's motion cover in `shape`, faded in from the still once its first frame is ready.
/// Shows nothing (so the still stays) while there's none, it's loading, or it fails. It never outlives its track.
struct MotionCover: View {
    let session: MusicSessionManager
    let shape: MotionShape
    /// The short side it's drawn at, in pixels.
    let pixels: CGFloat
    /// Whether a frame is on screen, for layouts that reshape around a portrait cover.
    var onReady: (Bool) -> Void = { _ in }
    @State private var file: (master: URL, url: URL)?
    /// Reduce Motion: the cover's first frame, held still, instead of the loop.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let current = session.current
        let motion = session.motion.artwork(for: current)
        let master = shape == .tall ? motion?.tall : motion?.square
        ZStack {
            if let master, let file, file.master == master, let current {
                MotionPlayerView(file: file.url, playing: current.isPlaying && !reduceMotion, onReady: onReady)
                    .id(current.trackID)
                    .transition(.identity) // Gone at once on a song change, never fading over the next cover.
            }
        }
        .allowsHitTesting(false)
        .task(id: master) {
            file = nil
            onReady(false)
            guard let master, let url = await MotionVideoCache.shared.file(for: master, pixels: Int(pixels.rounded())),
                  !Task.isCancelled else { return }
            file = (master, url)
        }
    }
}

/// A muted, looping `AVPlayerLayer`. It plays only while music plays and its window is on screen.
struct MotionPlayerView: NSViewRepresentable {
    let file: URL
    let playing: Bool
    var onReady: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> MotionPlayerNSView { MotionPlayerNSView() }
    func updateNSView(_ view: MotionPlayerNSView, context: Context) {
        view.onReady = onReady
        view.update(file: file, playing: playing)
    }
    static func dismantleNSView(_ view: MotionPlayerNSView, coordinator: ()) { view.stop() }
}

final class MotionPlayerNSView: NSView {
    private let player = AVQueuePlayer()
    private let videoLayer = AVPlayerLayer()
    private var looper: AVPlayerLooper?
    private var file: URL?
    private var playing = false
    private var ready: NSKeyValueObservation?
    private var occlusion: NSObjectProtocol?
    var onReady: (Bool) -> Void = { _ in }

    /// For diagnostics and tests.
    var isPlaying: Bool { player.rate > 0 }
    var isShowingVideo: Bool { videoLayer.opacity > 0 }
    var loops: Int { looper?.loopCount ?? 0 }
    var fileName: String? { file?.lastPathComponent }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        videoLayer.player = player
        videoLayer.videoGravity = .resizeAspectFill
        videoLayer.opacity = 0
        layer?.addSublayer(videoLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        CATransaction.commit()
    }

    func update(file: URL, playing: Bool) {
        self.playing = playing
        if file != self.file { load(file) }
        apply()
    }

    private func load(_ file: URL) {
        stop()
        self.file = file
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
        ready = videoLayer.observe(\.isReadyForDisplay) { [weak self] layer, _ in
            DispatchQueue.main.async {
                // Only for this file: a callback queued before `stop()` mustn't show a player that's since emptied.
                guard let self, self.file == file, layer.isReadyForDisplay, self.videoLayer.opacity == 0 else { return }
                // From the still to the first frame: the layer fades in over it.
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.35
                self.videoLayer.opacity = 1
                self.videoLayer.add(fade, forKey: "fade")
                self.onReady(true)
                MotionArtworkService.log.info("First frame of \(self.file?.lastPathComponent ?? "-", privacy: .public)")
            }
        }
    }

    /// Stops and lets go of the decoder; the view shows nothing until loaded again.
    func stop() {
        ready = nil
        looper?.disableLooping()
        looper = nil
        player.pause()
        player.removeAllItems()
        file = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.removeAllAnimations()
        videoLayer.opacity = 0
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
        occlusion = window.map {
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: $0, queue: .main) { [weak self] _ in
                self?.apply()
            }
        }
        apply()
    }

    override func viewDidHide() { super.viewDidHide(); apply() }
    override func viewDidUnhide() { super.viewDidUnhide(); apply() }

    /// Plays only while the music plays and the window is visible; hidden or covered, it holds its frame and costs nothing.
    private func apply() {
        let visible = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
        let play = playing && visible && looper != nil
        if play != isPlaying {
            MotionArtworkService.log.debug("\(play ? "Playing" : "Paused", privacy: .public) \(self.file?.lastPathComponent ?? "-", privacy: .public) (music \(self.playing ? "playing" : "paused", privacy: .public), window \(visible ? "visible" : "hidden", privacy: .public))")
        }
        if play { player.play() } else { player.pause() }
    }

    deinit {
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
    }
}
