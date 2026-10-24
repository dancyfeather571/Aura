import SQLite3
import XCTest
@testable import Auralis

private final class StandInMusic: MusicProvider {
    let kind = ProviderKind.appleMusic
    var onUpdate: ((PlaybackSnapshot?) -> Void)?
    var onStatus: ((ProviderStatus) -> Void)?
    func start() {}
    func stop() {}
    func refresh() {}
    func send(_ command: PlaybackCommand) {}
}

/// A made-up Music cache (Music's table layout, invented songs and TTML), never the real one.
final class AppleMusicLyricsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AppleMusicLyricsTests-\(UUID())")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("fsCachedData"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// Word timing as Apple writes it: syllables, a held word, a rest, and a background vocal.
    static let wordTTML = """
    <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word"><body><div>
    <p begin="10.000" end="13.500"><span begin="10.000" end="10.300">Sing</span><span begin="10.300" end="10.500">ing</span> <span begin="10.600" end="13.100">oooh</span> <span ttm:role="x-bg"><span begin="11.000" end="11.500">(echo)</span></span></p>
    <p begin="0:14.000" end="0:16.000"><span begin="0:14.000" end="0:14.400">then</span> <span begin="0:15.200" end="0:15.600">rest</span></p>
    </div></body></tt>
    """
    static let lineTTML = """
    <tt xmlns="http://www.w3.org/ns/ttml" itunes:timing="Line" xmlns:itunes="http://music.apple.com/lyric-ttml-internal"><body><div>
    <p begin="5s" end="8s">A whole line</p><p begin="9000ms" end="11s">Another one</p></div></body></tt>
    """

    private func response(name: String = "Song", artist: String = "Artist", album: String = "Album", ms: Double = 200_000,
                          ttml: String = wordTTML) -> Data {
        let json: [String: Any] = ["data": [["id": "1", "attributes": ["name": name, "artistName": artist, "albumName": album, "durationInMillis": ms],
                                             "relationships": ["syllable-lyrics": ["data": [["attributes": ["ttmlLocalizations": ttml]]]]]]]]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    /// Music's two cache tables; `onDisk` stores the body as a file in fsCachedData, as Music does for large ones.
    private func makeCache(_ rows: [(id: Int64, body: Data, onDisk: Bool)], key: String = "https://example/v1/catalog/us/songs/1?include=syllable-lyrics") {
        var db: OpaquePointer?
        sqlite3_open(root.appendingPathComponent("Cache.db").path, &db)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS cfurl_cache_response(entry_ID INTEGER PRIMARY KEY, request_key TEXT, time_stamp TEXT);
            CREATE TABLE IF NOT EXISTS cfurl_cache_receiver_data(entry_ID INTEGER PRIMARY KEY, isDataOnFS INTEGER, receiver_data BLOB);
            """, nil, nil, nil)
        for row in rows {
            var body = row.body
            if row.onDisk {
                let name = UUID().uuidString
                try! row.body.write(to: root.appendingPathComponent("fsCachedData").appendingPathComponent(name))
                body = Data(name.utf8)
            }
            var s: OpaquePointer?
            sqlite3_prepare_v2(db, "INSERT INTO cfurl_cache_response VALUES (?, ?, '2026-10-23')", -1, &s, nil)
            sqlite3_bind_int64(s, 1, row.id)
            sqlite3_bind_text(s, 2, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_step(s); sqlite3_finalize(s)
            sqlite3_prepare_v2(db, "INSERT INTO cfurl_cache_receiver_data VALUES (?, ?, ?)", -1, &s, nil)
            sqlite3_bind_int64(s, 1, row.id)
            sqlite3_bind_int(s, 2, row.onDisk ? 1 : 0)
            _ = body.withUnsafeBytes { sqlite3_bind_blob(s, 3, $0.baseAddress, Int32(body.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            sqlite3_step(s); sqlite3_finalize(s)
        }
    }

    private let track = AppleMusicLyricsCache.Track(title: "Song", artist: "Artist", album: "Album", duration: 200.4)

    func testReadsAppleWordTimingWithEndsHeldNotesAndRests() async throws {
        makeCache([(1, response(), true)])
        guard case .found(.synced(let lines, "Apple Music")) = await AppleMusicLyricsCache(root: root).lyrics(for: track) else { return XCTFail() }
        XCTAssertEqual(lines.map(\.text), ["Singing oooh", "then rest"], "background vocals left out; syllables joined")
        let first = lines[0]
        XCTAssertEqual(first.words.map { (first.text as NSString).substring(with: NSRange($0.range)) }, ["Sing", "ing", "oooh"])
        XCTAssertEqual(first.words.map(\.time), [10, 10.3, 10.6])
        XCTAssertEqual(first.words.map(\.end), [10.3, 10.5, 13.1], "Apple gives every word its end")
        let notes = LyricSweep.notes(first, next: 14)
        XCTAssertEqual(notes.map(\.held), [false, false, true], "the 2.5 s 'oooh' is a held note")
        XCTAssertEqual(lines[1].time, 14)
        let rest = LyricSweep.notes(lines[1], next: 20)
        XCTAssertEqual(rest[0].end, 14.4, "'then' ends at 14.4; the rest until 15.2 isn't filled")
        XCTAssertEqual(rest[1].start, 15.2)
    }

    func testOnlyTheExactRecordingMatches() async {
        makeCache([(1, response(), false)])
        let cache = AppleMusicLyricsCache(root: root)
        var other = track
        other.album = "Live at Somewhere"
        let liveAlbum = await cache.lyrics(for: other)
        XCTAssertEqual(liveAlbum, .notCached)
        other = track
        other.duration = 206
        let longer = await cache.lyrics(for: other)
        XCTAssertEqual(longer, .notCached, "6 s longer: another edit")
        other = track
        other.artist = "Someone Else"
        let artist = await cache.lyrics(for: other)
        XCTAssertEqual(artist, .notCached)
        other = AppleMusicLyricsCache.Track(title: "SONG", artist: "ártist", album: "Album", duration: 199)
        guard case .found = await cache.lyrics(for: other) else { return XCTFail("case, accents and a second off still match") }
    }

    func testDecodesEachEntryOnceAndForgetsEvictedOnes() async {
        makeCache([(1, response(name: "Other"), false), (2, response(), false)])
        let cache = AppleMusicLyricsCache(root: root)
        _ = await cache.lyrics(for: track)
        _ = await cache.lyrics(for: track)
        let afterTwo = await cache.decoded
        XCTAssertEqual(afterTwo, 2, "the second lookup decoded nothing new")
        makeCache([(3, response(name: "New"), true)])
        _ = await cache.lyrics(for: track)
        let afterNew = await cache.decoded
        XCTAssertEqual(afterNew, 3, "only the new entry")
        var db: OpaquePointer?
        sqlite3_open(root.appendingPathComponent("Cache.db").path, &db)
        sqlite3_exec(db, "DELETE FROM cfurl_cache_response WHERE entry_ID = 2", nil, nil, nil)
        sqlite3_close(db)
        let evicted = await cache.lyrics(for: track)
        XCTAssertEqual(evicted, .notCached, "evicted by Music: gone")
    }

    func testMissingOrUnfamiliarCacheIsReportedNotFatal() async {
        let missing = await AppleMusicLyricsCache(root: root.appendingPathComponent("nope")).lyrics(for: track)
        guard case .unavailable = missing else { return XCTFail() }
        var db: OpaquePointer?
        sqlite3_open(root.appendingPathComponent("Cache.db").path, &db)
        sqlite3_exec(db, "CREATE TABLE something_else(x)", nil, nil, nil)
        sqlite3_close(db)
        guard case .unavailable = await AppleMusicLyricsCache(root: root).lyrics(for: track) else { return XCTFail("a changed layout") }
    }

    func testLineTimedTTMLHasNoWordTiming() {
        let lines = AppleTTML.parse(Self.lineTTML)
        XCTAssertEqual(lines.map(\.text), ["A whole line", "Another one"])
        XCTAssertEqual(lines.map(\.time), [5, 9])
        XCTAssertFalse(lines.contains(where: \.hasWordTiming), "no word timing is invented")
        XCTAssertEqual(AppleTTML.seconds("1:02.500"), 62.5)
        XCTAssertEqual(AppleTTML.seconds("62500ms"), 62.5)
        XCTAssertNil(AppleTTML.seconds("soon"))
    }

    // MARK: Source order

    private func music(_ title: String = "Song") -> PlaybackSnapshot {
        PlaybackSnapshot(provider: .appleMusic, appBundleID: ScriptableApp.appleMusic.bundleID, appName: "Music", title: title,
                         artist: "Artist", album: "Album", isPlaying: true, duration: 200.4, elapsed: 0)
    }

    @MainActor
    func testAppleMusicWordTimingComesFirstAndFallsBackCleanly() async {
        makeCache([(1, response(), false), (2, response(name: "Lined", ttml: Self.lineTTML), false)])
        let cache = AppleMusicLyricsCache(root: root)
        let (word, apple) = await LyricsService.lookup(music(), music: nil, online: false, appleCache: true, cache: cache)
        XCTAssertEqual(word.source, "Apple Music")
        XCTAssertTrue(word.hasWordTiming)
        XCTAssertEqual(apple.map { LyricsService.describe($0, using: word) }, "Used")
        let (lined, _) = await LyricsService.lookup(music("Lined"), music: nil, online: false, appleCache: true, cache: cache)
        XCTAssertEqual(lined.source, "Apple Music")
        XCTAssertFalse(lined.hasWordTiming, "Apple's line timing, labeled as such")
        let (missing, result) = await LyricsService.lookup(music("Uncached"), music: nil, online: false, appleCache: true, cache: cache)
        XCTAssertEqual(result, .notCached)
        guard case .unavailable = missing else { return XCTFail("falls back to the usual sources") }
        let (off, none) = await LyricsService.lookup(music(), music: nil, online: false, appleCache: false, cache: cache)
        XCTAssertNil(none, "setting off: the cache isn't read")
        guard case .unavailable = off else { return XCTFail() }
        var spotify = music()
        spotify.provider = .spotify
        spotify.appBundleID = "com.spotify.client"
        let (_, notAsked) = await LyricsService.lookup(spotify, music: nil, online: false, appleCache: true, cache: cache)
        XCTAssertNil(notAsked, "Spotify never reads Music's cache")
    }

    // MARK: Apple's lyrics first, even when they arrive late

    static let untimedTTML = """
    <tt xmlns="http://www.w3.org/ns/ttml" itunes:timing="None" xmlns:itunes="http://music.apple.com/lyric-ttml-internal"><body><div>
    <p>First line</p><p>Second &amp; last</p></div></body></tt>
    """

    func testLyricsAppleHasWithoutTimingStillComeFromApple() async {
        makeCache([(1, response(ttml: Self.untimedTTML), false)])
        guard case .found(.plain(let text, "Apple Music")) = await AppleMusicLyricsCache(root: root).lyrics(for: track) else { return XCTFail("untimed Apple lyrics") }
        XCTAssertEqual(text, "First line\nSecond & last")
    }

    /// A lyrics service on the made-up cache, with lyrics shown (Edge Lyrics on), online lookup off, quick rechecks.
    @MainActor
    private func service(_ music: StandInMusic, rechecks: [Double] = [0.2, 0.4, 0.8]) -> (MusicSessionManager, LyricsService) {
        let defaults = UserDefaults(suiteName: "AppleMusicLyricsTests-\(UUID())")!
        let store = SettingsStore(defaults: defaults, key: "settings")
        store.settings.edgeLyrics.enabled = true
        store.settings.lyricsOnline = false
        store.settings.lyricsAppleMusicCache = true
        let session = MusicSessionManager(providers: [music])
        return (session, LyricsService(store: store, session: session, appleMusic: AppleMusicLyricsCache(root: root), rechecks: rechecks))
    }

    /// The song's own lookup has finished without lyrics (not the "Nothing is playing" from before it arrived).
    @MainActor
    private static func lookedUp(_ session: MusicSessionManager) -> Bool {
        if case .unavailable(let reason) = session.lyrics.state { return reason != "Nothing is playing." }
        return false
    }

    private func until(_ seconds: Double = 3, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 20) where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        return condition()
    }

    @MainActor
    func testAppleLyricsCachedAfterTheSongStartsReplaceTheFallback() async {
        makeCache([])
        let musicApp = StandInMusic()
        let (session, service) = service(musicApp)
        musicApp.onUpdate?(music())
        let none = await until { Self.lookedUp(session) }
        XCTAssertTrue(none, "nothing yet: the fallback (here, none) shows")
        let waiting = await until { session.lyrics.check?.hasPrefix("Not in Music's cache yet") == true }
        XCTAssertTrue(waiting, "and Music's cache is being looked in again")
        makeCache([(1, response(), true)]) // Music saves the lyrics a moment later.
        let found = await until { session.lyrics.state.source == "Apple Music" }
        XCTAssertTrue(found, "switched to Apple's lyrics without a restart")
        XCTAssertTrue(session.lyrics.state.hasWordTiming)
        XCTAssertTrue(session.lyrics.check?.hasPrefix("Found when looked again") == true, session.lyrics.check ?? "-")
        _ = service
    }

    @MainActor
    func testANoLyricsResultIsNeverReusedAndNeverLandsOnAnotherSong() async {
        makeCache([])
        let musicApp = StandInMusic()
        let (session, service) = service(musicApp, rechecks: [0.2])
        musicApp.onUpdate?(music("Song"))
        _ = await until { Self.lookedUp(session) }
        musicApp.onUpdate?(music("Other"))
        makeCache([(1, response(name: "Song"), false)]) // Song's lyrics arrive while Other plays.
        try? await Task.sleep(for: .milliseconds(600))
        guard case .unavailable = session.lyrics.state else { return XCTFail("Other never shows Song's lyrics") }
        musicApp.onUpdate?(music("Song"))
        let found = await until { session.lyrics.state.source == "Apple Music" }
        XCTAssertTrue(found, "back on Song: the earlier 'none' wasn't kept, Apple's lyrics are found")
        _ = service
    }

    @MainActor
    func testAlbumAndDurationArrivingLateStillFindAppleLyrics() async {
        makeCache([(1, response(), false)])
        let musicApp = StandInMusic()
        let (session, service) = service(musicApp)
        // Music sometimes reports a track before its album and duration; the cache can't be searched without them.
        musicApp.onUpdate?(PlaybackSnapshot(provider: .appleMusic, appBundleID: ScriptableApp.appleMusic.bundleID, appName: "Music", title: "Song",
                                            artist: "Artist", album: nil, isPlaying: true, duration: nil, elapsed: 0))
        _ = await until { Self.lookedUp(session) }
        musicApp.onUpdate?(music())
        let found = await until { session.lyrics.state.source == "Apple Music" }
        XCTAssertTrue(found, "looked again once the album and duration came")
        _ = service
    }

    @MainActor
    func testAnotherEditionsLyricsAreNeverUsed() async {
        makeCache([(1, response(album: "Album (Deluxe)", ms: 260_000), false)])
        let musicApp = StandInMusic()
        let (session, service) = service(musicApp, rechecks: [0.1, 0.2])
        musicApp.onUpdate?(music())
        try? await Task.sleep(for: .milliseconds(800))
        guard case .unavailable = session.lyrics.state else { return XCTFail("a deluxe edition's longer take isn't this recording") }
        XCTAssertEqual(session.lyrics.check, "Not in Music's cache after looking again 2 times")
        _ = service
    }

    @MainActor
    func testRetryLooksAgainFromScratch() async {
        makeCache([])
        let musicApp = StandInMusic()
        let (session, service) = service(musicApp, rechecks: [0.1])
        musicApp.onUpdate?(music())
        let gaveUp = await until { session.lyrics.check?.hasPrefix("Not in Music's cache after") == true }
        XCTAssertTrue(gaveUp)
        makeCache([(1, response(), false)])
        NotificationCenter.default.post(name: .retryLyrics, object: nil)
        let found = await until { session.lyrics.state.source == "Apple Music" }
        XCTAssertTrue(found)
        _ = service
    }
}
