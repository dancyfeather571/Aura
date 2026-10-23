import XCTest
@testable import Auralis

final class LyricsTests: XCTestCase {
    func testParsesTimedLyricsWithTagsOffsetsAndRepeats() {
        let lrc = """
        [ar:Someone]
        [offset:+500]
        [00:12.50]First line
        [00:20.00][01:05.00]Chorus <00:20.40>with <00:20.80>words
        [00:30.00]
        not a timed line
        """
        let lines = LRC.parse(lrc)
        XCTAssertEqual(lines.map(\.text), ["First line", "Chorus with words", "", "Chorus with words"])
        XCTAssertEqual(lines[0].time, 12.0, accuracy: 0.001, "a positive offset shows lines earlier")
        XCTAssertEqual(lines[3].time, 64.5, accuracy: 0.001)
        XCTAssertTrue(LRC.parse("Just plain lyrics\nwith no stamps").isEmpty)
    }

    func testCurrentLineIsTheLastOneStarted() {
        let lines = [LyricLine(time: 5, text: "a"), LyricLine(time: 10, text: "b"), LyricLine(time: 20, text: "c")]
        XCTAssertNil(LyricLine.index(at: 2, in: lines), "before the first line")
        XCTAssertEqual(LyricLine.index(at: 5, in: lines), 0)
        XCTAssertEqual(LyricLine.index(at: 19.9, in: lines), 1)
        XCTAssertEqual(LyricLine.index(at: 500, in: lines), 2)
        XCTAssertNil(LyricLine.index(at: 1, in: []))
    }

    func testUpdatesAreScheduledOnlyForUpcomingLines() {
        let lines = [LyricLine(time: 5, text: "a"), LyricLine(time: 10, text: "b"), LyricLine(time: 20, text: "c")]
        let now = Date(timeIntervalSince1970: 1_000)
        let playing = PlaybackSnapshot(provider: .appleMusic, appName: "Music", title: "T", artist: nil, album: nil,
                                       isPlaying: true, duration: 100, elapsed: 8, elapsedAt: now)
        let dates = LyricLine.schedule(lines, snapshot: playing, now: now)
        let waits = dates.map { $0.timeIntervalSince(now) }
        XCTAssertEqual(waits.count, 3, "now, then b and c")
        for (wait, expected) in zip(waits, [0, 2 - LyricLine.lead, 12 - LyricLine.lead]) { XCTAssertEqual(wait, expected, accuracy: 0.01) }
        var paused = playing
        paused.isPlaying = false
        XCTAssertEqual(LyricLine.schedule(lines, snapshot: paused, now: now), [now], "nothing to wake for while paused")
    }

    /// Each wake-up must land on the line it was scheduled for. Waking exactly at a line's start and rounding back
    /// a hair before it left the line unshown until something else redrew the view (seconds late, or skipped).
    func testEveryScheduledWakeupShowsItsLine() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let times = (0..<20).map { Double($0) * 3.7 + Double.random(in: 0..<1, using: &generator) }.map { ($0 * 100).rounded() / 100 }
            let lines = times.map { LyricLine(time: $0, text: "x") }
            let now = Date(timeIntervalSinceReferenceDate: Double.random(in: 700_000_000..<800_000_000, using: &generator))
            let snapshot = PlaybackSnapshot(provider: .appleMusic, appName: "Music", title: "T", artist: nil, album: nil, isPlaying: true,
                                            duration: 300, elapsed: Double.random(in: 0..<2, using: &generator),
                                            elapsedAt: now.addingTimeInterval(-Double.random(in: 0..<10, using: &generator)),
                                            rate: [1, 1, 1.25, 0.75].randomElement()!)
            let dates = LyricLine.schedule(lines, snapshot: snapshot, now: now).dropFirst()
            let first = lines.count - dates.count
            for (offset, date) in dates.enumerated() {
                XCTAssertEqual(LyricLine.index(in: lines, snapshot: snapshot, at: date), first + offset)
            }
        }
    }

    /// The cursor lights each line when it starts, and a seek or pause takes effect at once rather than on the old
    /// schedule.
    func testCursorFollowsLinesAndPlaybackChanges() {
        let lines = [LyricLine(time: 0, text: "a"), LyricLine(time: 0.4, text: "b"), LyricLine(time: 0.8, text: "c"), LyricLine(time: 30, text: "d")]
        let cursor = LyricCursor()
        func playing(at position: Double, _ isPlaying: Bool = true) -> PlaybackSnapshot {
            PlaybackSnapshot(provider: .appleMusic, appName: "Music", title: "T", artist: nil, album: nil, isPlaying: isPlaying,
                             duration: 100, elapsed: position, elapsedAt: Date())
        }
        cursor.follow(lines, playing(at: 0.1))
        XCTAssertEqual(cursor.index, 0)
        RunLoop.main.run(until: Date() + 0.4)
        XCTAssertEqual(cursor.index, 1, "lit when it started, by the timer")
        RunLoop.main.run(until: Date() + 0.4)
        XCTAssertEqual(cursor.index, 2)
        cursor.follow(lines, playing(at: 31))
        XCTAssertEqual(cursor.index, 3, "a seek forward shows at once")
        cursor.follow(lines, playing(at: 0.05, false))
        XCTAssertEqual(cursor.index, 0, "a seek back while paused too")
        RunLoop.main.run(until: Date() + 0.6)
        XCTAssertEqual(cursor.index, 0, "and stays put while paused")
        let next = [LyricLine(time: 50, text: "x"), LyricLine(time: 51, text: "y")]
        cursor.follow(next, playing(at: 50.5))
        XCTAssertEqual(cursor.index, 0, "a new track starts over on its own lines")
        cursor.follow(next, nil)
        XCTAssertNil(cursor.index, "and nothing playing shows nothing")
    }

    func testLRCLIBPrefersTimedLyricsWithAMatchingLength() {
        let records = [LRCLIB.Record(trackName: "Song", duration: 300, plainLyrics: "wrong edit", syncedLyrics: "[00:01.00]x\n[00:02.00]y"),
                       LRCLIB.Record(trackName: "Song", duration: 193, plainLyrics: "plain only"),
                       LRCLIB.Record(trackName: "Song", duration: 194, plainLyrics: "p", syncedLyrics: "[00:01.00]a\n[00:02.00]b")]
        XCTAssertEqual(LRCLIB.pick(records, duration: 193)?.duration, 194)
        XCTAssertNil(LRCLIB.pick([records[0]], duration: 193), "nothing within 3 s")
        XCTAssertEqual(LRCLIB.state(LRCLIB.Record(instrumental: true)), .instrumental(source: "LRCLIB"))
        XCTAssertEqual(LRCLIB.state(records[1]), .plain("plain only", source: "LRCLIB"))
        XCTAssertNil(LRCLIB.state(LRCLIB.Record()))
    }

    @MainActor
    func testWithoutOnlineLookupStreamedSongsAreClearlyUnavailable() async {
        let spotify = PlaybackSnapshot(provider: .spotify, appName: "Spotify", title: "T", artist: "A", album: nil,
                                       isPlaying: true, duration: 100, elapsed: 0)
        guard case .unavailable(let reason) = await LyricsService.lookup(spotify, music: nil, online: false).0 else { return XCTFail() }
        XCTAssertTrue(reason.contains("online lookup"))
        let demo = PlaybackSnapshot(provider: .demo, appName: "Demo", title: "T", artist: "A", album: nil, isPlaying: true, duration: 200, elapsed: 0)
        guard case .synced(let lines, "Demo") = await LyricsService.lookup(demo, music: nil, online: false).0 else { return XCTFail() }
        XCTAssertGreaterThan(lines.count, 10)
    }

    func testSameSongAcrossSourcesKeepsItsLyrics() {
        let a = PlaybackSnapshot(provider: .appleMusic, appName: "Music", title: "Back Home", artist: "Yeat & Joji", album: nil, isPlaying: true, duration: nil, elapsed: nil)
        var b = a
        b.provider = .system
        b.trackID = "other-id"
        XCTAssertEqual(LyricsService.key(a), LyricsService.key(b))
        XCTAssertTrue(LyricsIdentity(a).sameRecording(LyricsIdentity(b)))
    }

    func testOtherRecordingsOfTheSameSongGetTheirOwnLyrics() {
        func song(album: String?, duration: TimeInterval?) -> LyricsIdentity {
            LyricsIdentity(PlaybackSnapshot(provider: .appleMusic, appName: "Music", title: "Breathe", artist: "Artist",
                                            album: album, isPlaying: true, duration: duration, elapsed: 0))
        }
        let studio = song(album: "Studio", duration: 200)
        XCTAssertFalse(studio.sameRecording(song(album: "Live at Wembley", duration: 200)), "other album")
        XCTAssertFalse(studio.sameRecording(song(album: "Studio", duration: 260)), "extended mix on the same album")
        XCTAssertTrue(studio.sameRecording(song(album: "studio", duration: 201.5)), "case and rounding")
        XCTAssertTrue(studio.sameRecording(song(album: nil, duration: nil)), "a source that doesn't report them")
        XCTAssertTrue(song(album: nil, duration: nil).sameRecording(studio))
        let filled = song(album: nil, duration: nil).filled(from: studio)
        XCTAssertFalse(filled.sameRecording(song(album: "Live at Wembley", duration: 200)), "filled-in album still counts")
    }

    func testOffByDefault() {
        let s = Settings.decode(try! JSONSerialization.data(withJSONObject: ["miniLayout": "vertical"]))
        XCTAssertFalse(s.lyricsWanted)
        XCTAssertFalse(s.lyricsOnline)
        XCTAssertFalse(s.notifyEnabled)
        XCTAssertEqual(s.miniLayout, .vertical)
    }
}

final class NotificationTriggerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func song(_ title: String, playing: Bool = true, provider: ProviderKind = .appleMusic, artist: String = "A") -> PlaybackSnapshot {
        PlaybackSnapshot(provider: provider, appName: provider.displayName, title: title, artist: artist, album: nil,
                         isPlaying: playing, duration: 200, elapsed: 0)
    }

    func testAnnouncesNewSongsOnce() {
        var trigger = NotificationTrigger()
        XCTAssertTrue(trigger.update(song("One"), trackChanges: true, playbackStarts: false, now: t0))
        XCTAssertFalse(trigger.update(song("One"), trackChanges: true, playbackStarts: false, now: t0 + 5), "metadata refresh")
        XCTAssertTrue(trigger.update(song("Two"), trackChanges: true, playbackStarts: false, now: t0 + 30))
    }

    func testSourceSwitchIsNotANewSong() {
        var trigger = NotificationTrigger()
        _ = trigger.update(song("Back Home"), trackChanges: true, playbackStarts: true, now: t0)
        // Music hands over to the system session (different provider and artist string), with a short gap.
        XCTAssertFalse(trigger.update(nil, trackChanges: true, playbackStarts: true, now: t0 + 30))
        XCTAssertFalse(trigger.update(song("Back Home", provider: .system, artist: "Yeat, Joji"), trackChanges: true, playbackStarts: true, now: t0 + 31))
    }

    func testPlaybackStartsOnlyWhenEnabledAndAfterARealPause() {
        var trigger = NotificationTrigger()
        _ = trigger.update(song("One"), trackChanges: true, playbackStarts: false, now: t0)
        _ = trigger.update(song("One", playing: false), trackChanges: true, playbackStarts: false, now: t0 + 20)
        XCTAssertFalse(trigger.update(song("One"), trackChanges: true, playbackStarts: false, now: t0 + 40), "starts are off")
        _ = trigger.update(song("One", playing: false), trackChanges: true, playbackStarts: true, now: t0 + 60)
        XCTAssertTrue(trigger.update(song("One"), trackChanges: true, playbackStarts: true, now: t0 + 80))
        _ = trigger.update(song("One", playing: false), trackChanges: true, playbackStarts: true, now: t0 + 100)
        XCTAssertFalse(trigger.update(song("One"), trackChanges: true, playbackStarts: true, now: t0 + 101), "a 1 s blip isn't a start")
    }

    func testSongSkippedWhilePausedIsAnnouncedWhenItPlays() {
        var trigger = NotificationTrigger()
        _ = trigger.update(song("One"), trackChanges: true, playbackStarts: false, now: t0)
        XCTAssertFalse(trigger.update(song("Two", playing: false), trackChanges: true, playbackStarts: false, now: t0 + 20))
        XCTAssertTrue(trigger.update(song("Two"), trackChanges: true, playbackStarts: false, now: t0 + 25))
    }

    func testNeverTheSameSongTwiceWithinTheRepeatWindow() {
        var trigger = NotificationTrigger()
        _ = trigger.update(song("One"), trackChanges: true, playbackStarts: true, now: t0)
        _ = trigger.update(song("One", playing: false), trackChanges: true, playbackStarts: true, now: t0 + 1)
        XCTAssertFalse(trigger.update(song("One"), trackChanges: true, playbackStarts: true, now: t0 + 5))
    }

    func testBannerSitsInsideTheVisibleAreaAtEachPosition() {
        let visible = CGRect(x: 0, y: 62, width: 1470, height: 861)
        for position in BannerPosition.allCases {
            let banner = BannerLayout.frame(position, visible: visible).insetBy(dx: BannerLayout.margin, dy: BannerLayout.margin)
            XCTAssertTrue(visible.contains(banner), "\(position)")
        }
        XCTAssertEqual(BannerLayout.frame(.topRight, visible: visible).insetBy(dx: BannerLayout.margin, dy: BannerLayout.margin).maxX, 1458)
        XCTAssertEqual(BannerLayout.frame(.topCenter, visible: visible).midX, 735)
    }
}

/// Music and Spotify don't announce seeks; the system Now Playing session for the same app does.
final class SeekDetectionTests: XCTestCase {
    private final class Provider: MusicProvider {
        let kind: ProviderKind
        var onUpdate: ((PlaybackSnapshot?) -> Void)?
        var onStatus: ((ProviderStatus) -> Void)?
        var refreshes = 0
        init(_ kind: ProviderKind) { self.kind = kind }
        func start() {}
        func stop() {}
        func refresh() { refreshes += 1 }
        func send(_ command: PlaybackCommand) {}
    }

    private func song(_ provider: ProviderKind, elapsed: Double, at date: Date, playing: Bool = true) -> PlaybackSnapshot {
        PlaybackSnapshot(provider: provider, appBundleID: "com.apple.Music", appName: "Music", title: "Song", artist: "A", album: nil,
                         isPlaying: playing, duration: 300, elapsed: elapsed, elapsedAt: date)
    }

    func testASeekSeenBySystemNowPlayingRereadsTheApp() {
        let music = Provider(.appleMusic), system = Provider(.system)
        let session = MusicSessionManager(providers: [music, system])
        let t0 = Date()
        music.onUpdate?(song(.appleMusic, elapsed: 10, at: t0))
        system.onUpdate?(song(.system, elapsed: 15.2, at: t0 + 5))
        XCTAssertEqual(music.refreshes, 0, "agrees within 0.5 s: nothing to do")
        system.onUpdate?(song(.system, elapsed: 60, at: t0 + 6))
        XCTAssertEqual(music.refreshes, 1, "a seek: ask Music now instead of waiting for the next poll")
        system.onUpdate?(song(.system, elapsed: 16, at: t0 + 6, playing: false))
        XCTAssertEqual(music.refreshes, 2, "paused per the system session")
        var other = song(.system, elapsed: 0, at: t0 + 7)
        other.title = "Another song"
        system.onUpdate?(other)
        XCTAssertEqual(music.refreshes, 2, "a different song isn't a seek")
        XCTAssertEqual(session.current?.provider, .appleMusic)
    }
}
