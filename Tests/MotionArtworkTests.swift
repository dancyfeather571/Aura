import AVFoundation
import SQLite3
import SwiftUI
import XCTest
@testable import Auralis

/// The Music app as Auralis sees it, minus Music: snapshots are handed in by the test.
private final class StandInMusic: MusicProvider {
    let kind = ProviderKind.appleMusic
    var onUpdate: ((PlaybackSnapshot?) -> Void)?
    var onStatus: ((ProviderStatus) -> Void)?
    func start() {}
    func stop() {}
    func refresh() {}
    func send(_ command: PlaybackCommand) {}
}

/// A made-up Music cache (Music's table layout, invented albums and songs), never the real one.
final class MotionArtworkTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MotionArtworkTests-\(UUID())")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("fsCachedData"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private static let squareA = "https://mvod.itunes.apple.com/a/P1_default.m3u8"
    private static let tallA = "https://mvod.itunes.apple.com/a/P2_default.m3u8"

    private func album(_ id: String, _ name: String, artist: String = "Artist", square: String? = nil, tall: String? = nil) -> [String: Any] {
        var video: [String: Any] = [:]
        if let square { video["motionSquareVideo1x1"] = ["video": square]; video["motionDetailSquare"] = ["video": square] }
        if let tall { video["motionTallVideo3x4"] = ["video": tall] }
        var attributes: [String: Any] = ["name": name, "artistName": artist]
        if !video.isEmpty { attributes["editorialVideo"] = video }
        return ["id": id, "type": "albums", "attributes": attributes]
    }

    /// The song resource Music requests as a track starts; its catalog link names the album edition.
    private func song(_ albumID: String, name: String = "Song", album: String = "Album", artist: String = "Artist", ms: Double = 200_000) -> [String: Any] {
        ["id": "9\(albumID)", "type": "songs", "attributes": ["name": name, "artistName": artist, "albumName": album, "durationInMillis": ms,
                                                           "url": "https://music.apple.com/us/album/x/\(albumID)?i=9\(albumID)"]]
    }

    private func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    /// Music's two cache tables; `onDisk` stores the body as a file in fsCachedData, as Music does for large ones.
    private func makeCache(_ rows: [(body: Data, stamp: String, onDisk: Bool)], key: String = "https://amp-api.music.apple.com/v1/catalog/us/x") {
        var db: OpaquePointer?
        sqlite3_open(root.appendingPathComponent("Cache.db").path, &db)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS cfurl_cache_response(entry_ID INTEGER PRIMARY KEY, request_key TEXT, time_stamp TEXT);
            CREATE TABLE IF NOT EXISTS cfurl_cache_receiver_data(entry_ID INTEGER PRIMARY KEY, isDataOnFS INTEGER, receiver_data BLOB);
            """, nil, nil, nil)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in rows {
            var body = row.body
            if row.onDisk {
                let name = UUID().uuidString
                try! row.body.write(to: root.appendingPathComponent("fsCachedData").appendingPathComponent(name))
                body = Data(name.utf8)
            }
            var s: OpaquePointer?
            sqlite3_prepare_v2(db, "INSERT INTO cfurl_cache_response(request_key, time_stamp) VALUES (?, ?)", -1, &s, nil)
            sqlite3_bind_text(s, 1, key, -1, transient)
            sqlite3_bind_text(s, 2, row.stamp, -1, transient)
            sqlite3_step(s); sqlite3_finalize(s)
            let id = sqlite3_last_insert_rowid(db)
            sqlite3_prepare_v2(db, "INSERT INTO cfurl_cache_receiver_data VALUES (?, ?, ?)", -1, &s, nil)
            sqlite3_bind_int64(s, 1, id)
            sqlite3_bind_int(s, 2, row.onDisk ? 1 : 0)
            _ = body.withUnsafeBytes { sqlite3_bind_blob(s, 3, $0.baseAddress, Int32(body.count), transient) }
            sqlite3_step(s); sqlite3_finalize(s)
        }
    }

    /// Its memory lives next to the made-up cache, never in Auralis's real one.
    private func motionCache() -> AppleMusicMotionCache { AppleMusicMotionCache(root: root, index: root.appendingPathComponent("motion-index.json")) }

    private let track = AppleMusicMotionCache.Track(title: "Song", artist: "Artist", album: "Album", duration: 200.6)

    func testThePlayingEditionsMotionCoverIsFoundFromMusicsOwnSongRequest() async {
        makeCache([(json(["data": [album("100", "Album", square: Self.squareA, tall: Self.tallA)]]), "2026-10-23 10:00:00", true),
                   (json(["resources": ["songs": ["9100": song("100")]]]), "2026-10-23 10:05:00", false)])
        let found = await motionCache().album(for: track)
        XCTAssertEqual(found?.id, "100")
        XCTAssertEqual(found?.square?.absoluteString, Self.squareA)
        XCTAssertEqual(found?.tall?.absoluteString, Self.tallA)
    }

    func testATwinEditionWithMotionIsNeverBorrowed() async {
        // The playing edition (200: clean, deluxe, or a "(P2)" sequel's twin) has no motion cover; 100 has one.
        makeCache([(json(["data": [album("100", "Album", square: Self.squareA), album("200", "Album")]]), "2026-10-23 10:00:00", true),
                   (json(["resources": ["songs": ["9200": song("200")]]]), "2026-10-23 10:05:00", false)])
        let found = await motionCache().album(for: track)
        XCTAssertNil(found)
    }

    func testTheNewestPlaybackRequestPicksBetweenCleanAndExplicit() async {
        makeCache([(json(["data": [album("100", "Album", square: Self.squareA), album("200", "Album", square: "https://mvod.itunes.apple.com/b.m3u8")]]),
                    "2026-10-23 09:00:00", false),
                   (json(["resources": ["songs": ["9100": song("100")]]]), "2026-10-23 10:00:00", false),
                   (json(["resources": ["songs": ["9200": song("200")]]]), "2026-10-23 11:00:00", false)])
        let found = await motionCache().album(for: track)
        XCTAssertEqual(found?.id, "200")
    }

    func testAnotherRecordingOfTheSongDoesntCount() async {
        // Same title on a live album, 40 s longer: not this recording, so nothing is known about the edition.
        makeCache([(json(["data": [album("100", "Album", square: Self.squareA), album("300", "Album", square: "https://mvod.itunes.apple.com/c.m3u8")]]),
                    "2026-10-23 09:00:00", false),
                   (json(["resources": ["songs": ["9300": song("300", ms: 240_000)]]]), "2026-10-23 10:00:00", false)])
        let found = await motionCache().album(for: track)
        XCTAssertNil(found, "two same-titled editions with different covers and no record of this recording: uncertain")
    }

    func testWithoutASongRecordOnlyAnUnambiguousTitleMatches() async {
        makeCache([(json(["data": [album("100", "Album", artist: "Artist", square: Self.squareA),
                                   album("101", "Album (Deluxe)", artist: "Artist", square: "https://mvod.itunes.apple.com/d.m3u8"),
                                   album("102", "Album", artist: "Someone Else", square: "https://mvod.itunes.apple.com/e.m3u8")]]),
                    "2026-10-23 09:00:00", false)])
        let cache = motionCache()
        let featured = AppleMusicMotionCache.Track(title: "Other", artist: "Artist & Guest", album: "Album", duration: 100)
        let found = await cache.album(for: featured)
        XCTAssertEqual(found?.id, "100", "the deluxe edition and another artist's album don't count")
        let deluxe = await cache.album(for: AppleMusicMotionCache.Track(title: "Other", artist: "Artist", album: "Album (Deluxe)", duration: 1))
        XCTAssertEqual(deluxe?.id, "101")
    }

    func testAnUnconfirmedTwinWithoutMotionMakesTheTitleMatchUncertain() async {
        makeCache([(json(["data": [album("100", "Album", square: Self.squareA), album("200", "Album")]]), "2026-10-23 09:00:00", false)])
        let found = await motionCache().album(for: AppleMusicMotionCache.Track(title: "Other", artist: "Artist", album: "Album", duration: 1))
        XCTAssertNil(found)
    }

    func testOnlyApplesHTTPSHostsAreTrustedAndUnreadableCachesFindNothing() async {
        XCTAssertNotNil(MotionVideoCache.trusted("https://mvod.itunes.apple.com/x.m3u8"))
        XCTAssertNil(MotionVideoCache.trusted("http://mvod.itunes.apple.com/x.m3u8"))
        XCTAssertNil(MotionVideoCache.trusted("https://evil.example/apple.com/x.m3u8"))
        XCTAssertNil(MotionVideoCache.trusted("https://notapple.com/x.m3u8"))
        makeCache([(json(["data": [album("100", "Album", square: "https://evil.example/x.m3u8")]]), "2026-10-23 09:00:00", false),
                   (json(["resources": ["songs": ["9100": song("100")]]]), "2026-10-23 10:00:00", false)])
        let untrusted = await motionCache().album(for: track)
        XCTAssertNil(untrusted, "an off-Apple video URL is dropped")
        let missing = await AppleMusicMotionCache(root: root.appendingPathComponent("nowhere"), index: nil).album(for: track)
        XCTAssertNil(missing)
    }

    func testRenditionChoiceFavorsTheSmallestHEVCThatCovers() {
        let base = URL(string: "https://mvod.itunes.apple.com/a/P1_default.m3u8")!
        let playlist = """
        #EXTM3U
        #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,RESOLUTION=768x768,URI="iframes.m3u8"
        #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=900,BANDWIDTH=1000,CODECS="avc1.64001f",RESOLUTION=768x768
        P1_avc_768.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=800,CODECS="hvc1.2.20000000.L123.B0",RESOLUTION=768x768
        P1_hevc_768.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=300,CODECS="hvc1.2.20000000.L123.B0",RESOLUTION=360x360
        P1_hevc_360.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=9000,CODECS="hvc1.2.20000000.H150.B0",RESOLUTION=2160x2160
        https://mvod.itunes.apple.com/a/P1_hevc_2160.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=9000,CODECS="hvc1",RESOLUTION=4000x4000
        https://evil.example/P1.m3u8
        """
        let variants = MotionVideoCache.variants(playlist, base: base)
        XCTAssertEqual(variants.count, 4, "I-frame lists and off-Apple renditions are skipped")
        XCTAssertEqual(variants.first?.bandwidth, 1000, "BANDWIDTH, not AVERAGE-BANDWIDTH")
        XCTAssertEqual(MotionVideoCache.pick(variants, minSide: 600)?.url.lastPathComponent, "P1_hevc_768.m3u8")
        XCTAssertEqual(MotionVideoCache.pick(variants, minSide: 300)?.url.lastPathComponent, "P1_hevc_360.m3u8")
        XCTAssertEqual(MotionVideoCache.pick(variants, minSide: 5000)?.width, 2160, "the largest when none is big enough")
    }

    func testCachedFilesAreReusedOfflineAndTheFolderStaysWithinItsLimit() async throws {
        let directory = root.appendingPathComponent("videos")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Nothing listens at this host: any network attempt fails, so only cached files can be returned.
        let master = URL(string: "https://offline.invalid.apple.com/P1_default.m3u8")!
        let key = MotionVideoCache.key(master)
        for (name, age) in [("\(key)_360x360.mp4", 30.0), ("\(key)_768x768.mp4", 20.0), ("other_768x768.mp4", 10.0)] {
            let url = directory.appendingPathComponent(name)
            try Data(count: 1000).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: url.path)
        }
        let cache = MotionVideoCache(directory: directory, limit: 2500)
        let fits = await cache.file(for: master, pixels: 600)
        XCTAssertEqual(fits?.lastPathComponent, "\(key)_768x768.mp4", "a cached file big enough is used without the network")
        let bigger = await cache.file(for: master, pixels: 1200)
        XCTAssertEqual(bigger?.lastPathComponent, "\(key)_768x768.mp4", "offline, the best cached copy beats none")
        let unknown = await cache.file(for: URL(string: "https://offline.invalid.apple.com/P9_default.m3u8")!, pixels: 600)
        XCTAssertNil(unknown, "offline with nothing cached: no video, so the still stays")

        await cache.evict()
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        XCTAssertEqual(left, ["\(key)_768x768.mp4", "other_768x768.mp4"], "the least recently used file goes first")
    }

    func testAMotionCoverIsOnlyEverShownForTheTrackItWasFoundFor() {
        let model = MotionArtworkModel()
        model.current = MotionArtwork(trackID: "A", albumID: "100", square: URL(string: Self.squareA), tall: nil)
        func snapshot(_ id: String) -> PlaybackSnapshot {
            PlaybackSnapshot(provider: .appleMusic, appName: "Music", trackID: id, title: "Song", artist: "Artist", album: "Album",
                             isPlaying: true, duration: 200, elapsed: 0)
        }
        XCTAssertEqual(model.artwork(for: snapshot("A"))?.albumID, "100")
        XCTAssertNil(model.artwork(for: snapshot("B")), "the next song never shows the last album's animation")
        XCTAssertNil(model.artwork(for: nil))
    }

    // MARK: Music trimming its cache

    func testWhatMusicFetchedSurvivesItsCachePurgeAndARelaunch() async throws {
        makeCache([(json(["data": [album("100", "Album", square: Self.squareA, tall: Self.tallA), album("200", "Album")]]), "2026-10-23 10:00:00", true),
                   (json(["resources": ["songs": ["9100": song("100")]]]), "2026-10-23 10:05:00", false)])
        let before = await motionCache().album(for: track)
        XCTAssertEqual(before?.id, "100")
        // Music rewrites its cache with none of it, and Auralis is relaunched.
        try FileManager.default.removeItem(at: root.appendingPathComponent("Cache.db"))
        makeCache([(json(["data": [album("300", "Something Else")]]), "2026-10-23 11:00:00", false)])
        let relaunched = motionCache()
        let after = await relaunched.album(for: track)
        XCTAssertEqual(after?.id, "100", "the playing edition and its animated cover are remembered")
        XCTAssertEqual(after?.tall?.absoluteString, Self.tallA)
        let other = await relaunched.album(for: AppleMusicMotionCache.Track(title: "Other", artist: "Artist", album: "Album", duration: 1))
        XCTAssertNil(other, "the remembered twin without motion still makes a title-only match uncertain")
    }

    func testALaterResponseWithoutMotionDoesntEraseAKnownCover() async {
        makeCache([(json(["data": [album("100", "Album", square: Self.squareA)]]), "2026-10-23 10:00:00", false),
                   (json(["resources": ["songs": ["9100": song("100")]]]), "2026-10-23 10:05:00", false)])
        let cache = motionCache()
        _ = await cache.album(for: track)
        makeCache([(json(["data": [album("100", "Album")]]), "2026-10-23 12:00:00", false)]) // e.g. a library shelf, no motion asked for
        let found = await cache.album(for: track)
        XCTAssertEqual(found?.square?.absoluteString, Self.squareA)
    }

    // MARK: Per-surface settings

    func testTheSingleToggleMigratesToMiniAndUnifiedOnly() throws {
        let old = Settings.decode(try JSONSerialization.data(withJSONObject: ["animatedArtwork": true]))
        XCTAssertTrue(old.animatedArtworkMini)
        XCTAssertTrue(old.animatedArtworkUnified)
        XCTAssertFalse(old.animatedArtworkDesktop, "the desktop item never animated before")
        XCTAssertFalse(old.wallposterMotionStill)
        let chosen = Settings.decode(try JSONSerialization.data(withJSONObject: ["animatedArtwork": true, "animatedArtworkUnified": false]))
        XCTAssertTrue(chosen.animatedArtworkMini)
        XCTAssertFalse(chosen.animatedArtworkUnified, "a per-surface choice already made wins over the old toggle")
        XCTAssertFalse(Settings.decode(try JSONSerialization.data(withJSONObject: [String: Any]())).animatedArtworkMini, "off by default")
    }

    func testEachSurfaceKeepsItsOwnSettingAcrossLaunches() {
        let defaults = UserDefaults(suiteName: "MotionArtworkTests-\(UUID())")!
        let store = SettingsStore(defaults: defaults, key: "settings")
        store.settings.animatedArtworkMini = true
        store.settings.animatedArtworkDesktop = true
        let relaunched = SettingsStore(defaults: defaults, key: "settings").settings
        XCTAssertEqual([relaunched.animatedArtworkMini, relaunched.animatedArtworkUnified, relaunched.animatedArtworkDesktop], [true, false, true])
    }

    func testCoversAreLookedUpOnlyWhileASurfaceUsesThem() {
        var s = Settings()
        XCTAssertFalse(s.motionArtworkWanted)
        s.wallposterMotionStill = true
        s.wallposterSharing = false
        XCTAssertFalse(s.motionArtworkWanted, "the still option does nothing while Wallposter sharing is off")
        s.wallposterSharing = true
        XCTAssertTrue(s.motionArtworkWanted)
        s = Settings()
        s.animatedArtworkDesktop = true
        XCTAssertTrue(s.motionArtworkWanted)
    }

    // MARK: Wallposter still

    func testWallposterTakesTheStillFromTheMiddleOfTheLoop() async throws {
        // Two seconds: dark for the first, bright for the second. The middle frame is the first bright one.
        let file = root.appendingPathComponent("loop.mp4")
        try await Self.makeVideo(file)
        let still = await WallposterPublisher.still(file: file)
        let cg = try XCTUnwrap(still?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(cg.width, 64)
        let rep = NSBitmapImageRep(cgImage: cg)
        let brightness = try XCTUnwrap(rep.colorAt(x: 32, y: 32)?.usingColorSpace(.deviceRGB)?.brightnessComponent)
        XCTAssertGreaterThan(brightness, 0.7, "the middle of the loop, not its first frame")
        let missing = await WallposterPublisher.still(file: root.appendingPathComponent("none.mp4"))
        XCTAssertNil(missing, "no file: no still, so the regular cover is used")
    }

    /// A 64-pixel H.264 video, dark for its first second and bright for its second.
    static func makeVideo(_ file: URL) async throws {
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<20 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            memset(CVPixelBufferGetBaseAddress(buffer!), frame < 10 ? 20 : 230, CVPixelBufferGetDataSize(buffer!))
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 20, timescale: 10))
        await writer.finishWriting()
    }

    // MARK: End to end: every surface, from Music's cache to a playing, muted loop

    @MainActor
    func testEachSurfaceAnimatesOnItsOwnSwitchAndOnlyWhileItCanBeSeen() async throws {
        // Music's cache: album 100 has square and portrait covers, album 200 none; Music requested both songs.
        let square = "https://mvod.itunes.apple.com/fixture/P1_default.m3u8", tall = "https://mvod.itunes.apple.com/fixture/P2_default.m3u8"
        makeCache([(json(["data": [album("100", "Album", square: square, tall: tall), album("200", "Plain")]]), "2026-10-23 10:00:00", true),
                   (json(["resources": ["songs": ["9100": song("100"), "9200": song("200", name: "Other", album: "Plain")]]]), "2026-10-23 10:05:00", false)])
        // Both covers already downloaded, larger than any surface asks for: no network at all.
        let videos = root.appendingPathComponent("videos")
        try FileManager.default.createDirectory(at: videos, withIntermediateDirectories: true)
        try await Self.makeVideo(videos.appendingPathComponent("\(MotionVideoCache.key(URL(string: square)!))_2160x2160.mp4"))
        try await Self.makeVideo(videos.appendingPathComponent("\(MotionVideoCache.key(URL(string: tall)!))_2048x2732.mp4"))
        let previous = MotionVideoCache.shared
        MotionVideoCache.shared = MotionVideoCache(directory: videos)
        defer { MotionVideoCache.shared = previous }

        let suite = "MotionArtworkTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, key: "settings")
        store.settings.miniLayout = .rounded
        store.settings.artworkSize = 180
        store.settings.miniDesktopLayout = .square
        let music = StandInMusic()
        let session = MusicSessionManager(providers: [music])
        let service = MotionArtworkService(store: store, session: session, cache: motionCache())
        func play(_ id: String, _ title: String, album: String, playing: Bool = true) {
            music.onUpdate?(PlaybackSnapshot(provider: .appleMusic, appBundleID: ScriptableApp.appleMusic.bundleID, appName: "Music", trackID: id,
                                             title: title, artist: "Artist", album: album, isPlaying: playing, duration: 200.4, elapsed: 5))
        }

        func window(_ frame: NSRect, _ view: some View) -> NSWindow {
            let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: view)
            w.orderFrontRegardless()
            return w
        }
        let mini = window(NSRect(x: 20, y: 60, width: 200, height: 240),
                          MiniPlayerView(session: session, store: store, ui: WidgetUIState(), actions: WidgetActions(), margin: 0))
        let desktop = window(NSRect(x: 240, y: 60, width: 120, height: 140),
                             DesktopItemView(session: session, store: store, ui: WidgetUIState(), model: DesktopItemModel(), actions: WidgetActions()))
        let unified = window(NSRect(x: 380, y: 60, width: 880, height: 560), UnifiedPlayerView(session: session, store: store, exit: {}))
        defer { [mini, desktop, unified].forEach { $0.orderOut(nil) } }

        func players(_ view: NSView) -> [MotionPlayerNSView] { ((view as? MotionPlayerNSView).map { [$0] } ?? []) + view.subviews.flatMap(players) }
        func player(_ w: NSWindow) -> MotionPlayerNSView? { players(w.contentView!).first }
        func animating(_ w: NSWindow) -> Bool { player(w).map { $0.isShowingVideo && $0.isPlaying } ?? false }
        /// Waits until the surfaces show `expected` (mini, desktop, unified), then reports what they show.
        func surfaces(_ expected: [Bool], _ message: String, file: StaticString = #filePath, line: UInt = #line) async {
            var shown: [Bool] = []
            for _ in 0..<120 {
                try? await Task.sleep(for: .milliseconds(25))
                shown = [mini, desktop, unified].map(animating)
                if shown == expected { break }
            }
            XCTAssertEqual(shown, expected, message, file: file, line: line)
        }

        play("A", "Song", album: "Album")
        await surfaces([false, false, false], "all switches off: static everywhere")
        store.settings.animatedArtworkMini = true
        await surfaces([true, false, false], "Mini Player alone")
        store.settings.animatedArtworkMini = false
        store.settings.animatedArtworkDesktop = true
        await surfaces([false, true, false], "Desktop alone (Square)")
        store.settings.miniDesktopLayout = .rounded
        await surfaces([false, true, false], "Desktop alone (Rounded)")
        store.settings.miniDesktopLayout = .spinningVinyl
        await surfaces([false, false, false], "a disc layout stays static")
        store.settings.miniDesktopLayout = .square
        store.settings.animatedArtworkDesktop = false
        store.settings.animatedArtworkUnified = true
        await surfaces([false, false, true], "Unified Player alone")
        XCTAssertTrue(player(unified)?.fileName?.hasSuffix("_2048x2732.mp4") == true, "portrait beside the lyrics")
        store.settings.animatedArtworkMini = true
        store.settings.animatedArtworkDesktop = true
        await surfaces([true, true, true], "all three at once")
        XCTAssertEqual(player(mini)?.fileName, player(desktop)?.fileName, "one cached file serves both")

        // Saved switches come back on relaunch.
        let relaunched = SettingsStore(defaults: defaults, key: "settings").settings
        XCTAssertEqual([relaunched.animatedArtworkMini, relaunched.animatedArtworkUnified, relaunched.animatedArtworkDesktop], [true, true, true])

        // Visibility and the music's own state.
        desktop.orderOut(nil)
        await surfaces([true, false, true], "a hidden window pauses only its own animation")
        XCTAssertNotNil(player(desktop), "paused, not torn down")
        desktop.orderFrontRegardless()
        await surfaces([true, true, true], "shown again, it plays again")
        play("A", "Song", album: "Album", playing: false)
        await surfaces([false, false, false], "music paused: every animation holds its frame")
        play("A", "Song", album: "Album")
        await surfaces([true, true, true], "music resumed")
        try? await Task.sleep(for: .seconds(2.3))
        XCTAssertGreaterThanOrEqual(player(mini)?.loops ?? 0, 1, "the 2 s loop came round")

        // Songs without an animated cover, and rapid switching: never a previous album's animation.
        play("B", "Other", album: "Plain")
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue([mini, desktop, unified].allSatisfy { player($0) == nil }, "gone at once for a song without one")
        for (index, id) in ["A", "B", "A", "B", "B", "A", "B"].enumerated() {
            if id == "A" { play("A\(index)", "Song", album: "Album") } else { play("B\(index)", "Other", album: "Plain") }
            try? await Task.sleep(for: .milliseconds(20))
            if id == "B" { XCTAssertTrue([mini, desktop, unified].allSatisfy { player($0) == nil }, "switch \(index)") }
        }
        await surfaces([false, false, false], "settled on a song without an animated cover")

        // Off while playing: everything goes.
        play("A", "Song", album: "Album")
        await surfaces([true, true, true], "back on a song with one")
        store.settings.animatedArtworkMini = false
        store.settings.animatedArtworkUnified = false
        store.settings.animatedArtworkDesktop = false
        await surfaces([false, false, false], "every switch off while playing")
        _ = service
    }
}
