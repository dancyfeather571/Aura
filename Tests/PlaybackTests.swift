import XCTest
@testable import Auralis

final class PlaybackTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func snap(_ provider: ProviderKind, playing: Bool, title: String = "Song", bundle: String? = nil,
                      age: TimeInterval = 0) -> PlaybackSnapshot {
        PlaybackSnapshot(provider: provider, appBundleID: bundle, appName: provider.displayName, title: title, artist: "A",
                         album: nil, isPlaying: playing, duration: 100, elapsed: 10, elapsedAt: now,
                         updatedAt: now.addingTimeInterval(-age))
    }

    // MARK: Normalization

    func testNormalizationTrimsAndDropsEmptyStrings() {
        let s = PlaybackSnapshot(provider: .system, appName: "Chrome", title: "  Title \n", artist: "   ", album: "",
                                 isPlaying: true, duration: nil, elapsed: nil)
        XCTAssertEqual(s.title, "Title")
        XCTAssertNil(s.artist)
        XCTAssertNil(s.album)
        XCTAssertTrue(s.hasMetadata)
    }

    func testNormalizationRejectsInvalidTimesAndClampsElapsed() {
        XCTAssertNil(PlaybackSnapshot(provider: .system, appName: "x", title: "t", artist: nil, album: nil,
                                      isPlaying: false, duration: .nan, elapsed: -3).duration)
        let s = PlaybackSnapshot(provider: .system, appName: "x", title: "t", artist: nil, album: nil,
                                 isPlaying: false, duration: 0, elapsed: 50)
        XCTAssertNil(s.duration, "zero duration means unknown (live streams)")
        XCTAssertEqual(s.elapsed, 50)
        let clamped = PlaybackSnapshot(provider: .system, appName: "x", title: "t", artist: nil, album: nil,
                                       isPlaying: false, duration: 30, elapsed: 50)
        XCTAssertEqual(clamped.elapsed, 30)
    }

    func testTrackIDFallsBackToMetadata() {
        let a = PlaybackSnapshot(provider: .system, appName: "x", title: "T", artist: "A", album: nil, isPlaying: true, duration: nil, elapsed: nil)
        let b = PlaybackSnapshot(provider: .system, appName: "x", trackID: "  ", title: "T", artist: "A", album: nil, isPlaying: false, duration: nil, elapsed: nil)
        XCTAssertEqual(a.trackID, b.trackID)
        XCTAssertEqual(a.trackID, "T|A|")
    }

    func testPositionExtrapolatesOnlyWhilePlaying() {
        let playing = snap(.spotify, playing: true)
        XCTAssertEqual(playing.position(at: now.addingTimeInterval(5))!, 15, accuracy: 0.001)
        XCTAssertEqual(playing.position(at: now.addingTimeInterval(500))!, 100, accuracy: 0.001)
        XCTAssertEqual(snap(.spotify, playing: false).position(at: now.addingTimeInterval(5))!, 10, accuracy: 0.001)
    }

    // MARK: Source selection

    func testPlayingBeatsPausedAndPriorityBreaksTies() {
        let picked = SourceSelection.select([snap(.system, playing: true), snap(.appleMusic, playing: false), snap(.spotify, playing: true)],
                                            current: nil, manual: nil, now: now)
        XCTAssertEqual(picked?.provider, .spotify)
        let onlySystemPlaying = SourceSelection.select([snap(.system, playing: true), snap(.spotify, playing: false)],
                                                       current: nil, manual: nil, now: now)
        XCTAssertEqual(onlySystemPlaying?.provider, .system)
    }

    func testCurrentPlayingSourceIsStickyToAvoidFlapping() {
        let picked = SourceSelection.select([snap(.system, playing: true), snap(.spotify, playing: true)],
                                            current: .system, manual: nil, now: now)
        XCTAssertEqual(picked?.provider, .system)
    }

    func testPausedCurrentKeptWhenNothingPlays() {
        let picked = SourceSelection.select([snap(.appleMusic, playing: false), snap(.spotify, playing: false)],
                                            current: .appleMusic, manual: nil, now: now)
        XCTAssertEqual(picked?.provider, .appleMusic)
    }

    func testManualSelectionWinsAndIsUnavailableWhenMissing() {
        XCTAssertEqual(SourceSelection.select([snap(.spotify, playing: true), snap(.appleMusic, playing: false)],
                                              current: .spotify, manual: .appleMusic, now: now)?.provider, .appleMusic)
        XCTAssertNil(SourceSelection.select([snap(.spotify, playing: true)], current: nil, manual: .appleMusic, now: now))
    }

    func testSystemDuplicateOfDedicatedProviderIsDropped() {
        let spotify = snap(.spotify, playing: false, bundle: "com.spotify.client")
        let systemSpotify = snap(.system, playing: true, bundle: "com.spotify.client")
        XCTAssertEqual(SourceSelection.select([spotify, systemSpotify], current: nil, manual: nil, now: now)?.provider, .spotify)
        let chrome = snap(.system, playing: true, bundle: "com.google.Chrome")
        XCTAssertEqual(SourceSelection.select([spotify, chrome], current: nil, manual: nil, now: now)?.provider, .system)
    }

    func testStaleSessionsAreIgnored() {
        let stale = snap(.spotify, playing: true, age: 31)
        let fresh = snap(.appleMusic, playing: false, age: 1)
        XCTAssertEqual(SourceSelection.select([stale, fresh], current: .spotify, manual: nil, now: now)?.provider, .appleMusic)
        XCTAssertNil(SourceSelection.select([stale], current: .spotify, manual: nil, now: now))
    }

    func testEmptySessionsAreIgnoredAndDemoOverrides() {
        let empty = PlaybackSnapshot(provider: .system, appName: "x", title: nil, artist: nil, album: nil, isPlaying: false,
                                     duration: nil, elapsed: nil, updatedAt: now)
        XCTAssertNil(SourceSelection.select([empty], current: nil, manual: nil, now: now))
        XCTAssertEqual(SourceSelection.select([snap(.spotify, playing: true), snap(.demo, playing: false)],
                                              current: .spotify, manual: .spotify, now: now)?.provider, .demo)
    }

    func testSystemMessageParsing() {
        let s = SystemNowPlayingProvider.snapshot(from: ["type": "nowPlaying", "title": "Video", "artist": "Channel",
                                                        "bundle": "com.google.Chrome", "appName": "Google Chrome",
                                                        "playing": true, "duration": 212.5, "elapsed": 12.0,
                                                        "timestamp": 999_990.0], now: now)
        XCTAssertEqual(s?.title, "Video")
        XCTAssertEqual(s?.appName, "Google Chrome")
        XCTAssertEqual(s?.isPlaying, true)
        XCTAssertNil(s?.artworkKey)
        XCTAssertEqual(s!.position(at: now)!, 22, accuracy: 0.001)
        XCTAssertNil(SystemNowPlayingProvider.snapshot(from: ["type": "nowPlaying", "empty": true], now: now))
    }
}
