import AppKit
import CoreImage
import XCTest
@testable import Auralis

final class LyricsHighlightTests: XCTestCase {
    private let look = LyricLook(Settings(), artwork: nil, reduceMotion: false)

    func testEnhancedLRCKeepsWordAndSyllableTimes() {
        let lines = LRC.parse("""
        [offset:+200]
        [00:20.00]<00:20.00>Chor<00:20.30>us <00:20.60>with <00:21.00>words<00:22.00>
        [00:30.00]Lead in <00:30.50>then <00:31.00>stamped
        [00:40.00]<00:41.00>back<00:40.50>wards
        [00:50.00]Plain line
        """)
        XCTAssertEqual(lines.map(\.text), ["Chorus with words", "Lead in then stamped", "backwards", "Plain line"])
        let chorus = lines[0]
        XCTAssertTrue(chorus.hasWordTiming)
        let ns = chorus.text as NSString
        XCTAssertEqual(chorus.words.map { ns.substring(with: NSRange($0.range)) }, ["Chor", "us ", "with ", "words"])
        for (time, expected) in zip(chorus.words.map(\.time), [19.8, 20.1, 20.4, 20.8]) {
            XCTAssertEqual(time, expected, accuracy: 0.0001, "the offset moves words too")
        }
        XCTAssertEqual(chorus.words.last?.end ?? 0, 21.8, accuracy: 0.0001, "a closing stamp is the last word's end")
        XCTAssertNil(chorus.words[0].end, "the next word's start isn't an end: there may be a rest")
        XCTAssertEqual((lines[1].text as NSString).substring(with: NSRange(lines[1].words[0].range)), "then ")
        XCTAssertFalse(lines[2].hasWordTiming, "stamps running backward aren't trusted")
        XCTAssertFalse(lines[3].hasWordTiming)
    }

    func testRepeatedLineReusesWordTimesRelativeToEachStamp() {
        let lines = LRC.parse("[00:10.00][01:10.00]<00:10.00>la <00:10.50>la")
        XCTAssertEqual(lines.map { $0.words.map(\.time) }, [[10, 10.5], [70, 70.5]])
        let leading = LRC.parse("[00:01.00]  <00:01.00>Hi <00:01.50>there")[0]
        XCTAssertEqual(leading.text, "Hi there")
        XCTAssertEqual(leading.words.map(\.range), [0..<3, 3..<8], "ranges follow the trimmed text")
    }

    func testEndStampsAfterWordsMarkWhereTheVoiceLeaves() {
        let line = LRC.parse("[00:05.00]<00:05.00>Oooooh<00:07.40> <00:07.60>yeah<00:08.00>")[0]
        XCTAssertEqual(line.text, "Oooooh yeah")
        XCTAssertEqual(line.words.map(\.time), [5, 7.6])
        XCTAssertEqual(line.words.map(\.end), [7.4, 8])
        let single = LRC.parse("[00:01.00]<00:01.00>Hey<00:03.00>")[0]
        XCTAssertTrue(single.hasWordTiming, "one word with a start and an end is real timing")
        XCTAssertEqual(LRC.parse("[00:10.00][00:20.00]<00:10.00>Ooh<00:12.00>").map { $0.words[0].end }, [12, 22])
    }

    func testOnlyNotesTheLyricsSayAreLongAreHeld() {
        let line = LRC.parse("[00:05.00]<00:05.00>Oooooh<00:07.40> <00:07.60>yeah<00:08.00> <00:08.10>and <00:09.80>on")[0]
        let notes = LyricSweep.notes(line, next: 30)
        XCTAssertEqual(notes.map(\.held), [true, false, false, false])
        XCTAssertEqual(notes.map(\.end), [7.4, 8, 9.8, 9.8 + LyricSweep.lastWordHold])
        XCTAssertFalse(notes[2].held, "1.7 s until the next word could be a rest, so it isn't a held note")
        XCTAssertEqual(LyricSweep.notes(line, next: 10.5).last?.end, 10.5, "never past the next line")
        XCTAssertTrue(LyricSweep.isHeld(1.0, letters: 3))
        XCTAssertFalse(LyricSweep.isHeld(1.2, letters: 10), "a long word sung at an ordinary pace")
        XCTAssertTrue(LyricLine(time: 0, text: "Line timed only").words.isEmpty, "line timing has no notes at all")
    }

    func testDemoLyricsAreWordTimed() {
        let demo = PlaybackSnapshot(provider: .demo, appName: "Demo", title: "T", artist: nil, album: nil, isPlaying: true, duration: 200, elapsed: 0)
        let lines = DemoLyrics.lines(for: demo)
        XCTAssertEqual(lines.count, 25)
        XCTAssertTrue(lines[1].hasWordTiming)
        XCTAssertEqual(lines[1].text, "Every line here is generated")
        XCTAssertEqual(lines[1].words.first?.time ?? 0, 8, accuracy: 0.001)
        let held = lines.first { $0.text.hasPrefix("Ooo") }!
        XCTAssertTrue(LyricSweep.notes(held, next: nil)[0].held, "demo mode has a held note to try")
    }

    func testPlaybackSpeedScalesPositionAndLineWakeups() {
        let now = Date(timeIntervalSince1970: 1_000)
        let fast = PlaybackSnapshot(provider: .system, appName: "Safari", title: "T", artist: nil, album: nil, isPlaying: true,
                                    duration: 100, elapsed: 8, elapsedAt: now, rate: 2)
        XCTAssertEqual(fast.position(at: now + 2) ?? 0, 12, accuracy: 0.001)
        let lines = [LyricLine(time: 5, text: "a"), LyricLine(time: 10, text: "b")]
        let waits = LyricLine.schedule(lines, snapshot: fast, now: now).map { $0.timeIntervalSince(now) }
        XCTAssertEqual(waits[1], (2 - LyricLine.lead) / 2, accuracy: 0.01)
        XCTAssertEqual(PlaybackSnapshot(provider: .system, appName: "x", title: nil, artist: nil, album: nil, isPlaying: false,
                                        duration: nil, elapsed: nil, rate: 0).rate, 1, "paused sources report 0")
    }

    func testLayoutWrapsAndMeasuresAlongThePath() {
        let text = "A long lyric line that has to wrap onto several rows here"
        let layout = LyricTextLayout(text: text, font: look.font, width: 160, centered: true)
        XCTAssertGreaterThan(layout.rows.count, 1)
        XCTAssertEqual(layout.size.height, CGFloat(layout.rows.count) * layout.rowHeight)
        let offsets = (0...text.utf16.count).map(layout.offset)
        XCTAssertEqual(offsets, offsets.sorted(), "the path only moves forward")
        XCTAssertEqual(offsets.last!, layout.length, accuracy: 0.5)
        XCTAssertTrue(layout.rows.allSatisfy { $0.width <= 160 && $0.x >= 0 })
    }

    func testOlderPreferencesKeepTheirValuesAndGainDefaults() {
        // An older save, including a key since removed (the estimated line sweep).
        let s = Settings.decode(try! JSONSerialization.data(withJSONObject: ["lyricsFontSize": 24, "theme": "light", "fontStyle": "serif",
                                                                              "lyricsEstimateSweep": true]))
        XCTAssertEqual(s.lyricsFontSize, 24, "kept, not reset")
        XCTAssertEqual(s.theme, .light)
        XCTAssertEqual(s.lyricsAnimation, .sweep)
        XCTAssertEqual(s.lyricsOffset, 0)
        XCTAssertEqual(s.lyricsSmoothness, 0.5)
        XCTAssertFalse(s.lyricsReduceMotion)
        XCTAssertFalse(s.edgeLyrics.enabled)
        XCTAssertNil(s.lyricsFont)
        XCTAssertEqual(LyricLook(s, artwork: nil, reduceMotion: false).design, .serif, "follows Appearance's font by default")
        var stored = Settings()
        stored.lyricsFont = .rounded
        stored.lyricsColor = .custom
        XCTAssertEqual(Settings.decode(try! JSONEncoder().encode(stored)), stored)
    }

    func testReduceMotionShowsAStillHighlight() {
        var s = Settings()
        s.lyricsAnimation = .sweep
        let still = LyricLook(s, artwork: nil, reduceMotion: true)
        XCTAssertEqual(still.animation, .still)
        XCTAssertFalse(still.scale)
        XCTAssertFalse(still.sustain)
        s.lyricsReduceMotion = true
        let own = LyricLook(s, artwork: nil, reduceMotion: false)
        XCTAssertEqual(own.animation, .still, "Auralis's own setting works like macOS's")
        XCTAssertFalse(own.scale)
    }

    func testSmoothnessNeverMovesTiming() throws {
        let line = LRC.parse("[00:10.00]<00:10.00>Every<00:10.40> <00:10.50>word<00:11.00>")[0]
        func begins(_ smoothness: Double) throws -> [CFTimeInterval] {
            var s = Settings()
            s.lyricsSmoothness = smoothness
            let stage = lineView(line, look: LyricLook(s, artwork: nil, reduceMotion: false), playback: snapshot(at: 10, playing: false)).stage
            return try XCTUnwrap(stage.sublayers).compactMap { $0.sublayers?.last?.mask?.animation(forKey: "sweep") }
                .flatMap { [$0.beginTime, $0.duration] }.map { ($0 * 1000).rounded() / 1000 }
        }
        XCTAssertEqual(try begins(0), [10, 0.4, 10.5, 0.5])
        XCTAssertEqual(try begins(1), try begins(0), "softer edges and easing, same timestamps")
    }

    func testOffsetShiftsEveryDisplayTheSameWayWithoutTouchingTheLyrics() {
        let lines = [LyricLine(time: 10, text: "a"), LyricLine(time: 12, text: "b")]
        let model = LyricsModel()
        let at = Date()
        let playback = PlaybackSnapshot(provider: .appleMusic, appName: "Music", title: "T", artist: nil, album: nil, isPlaying: true,
                                        duration: 100, elapsed: 11.6, elapsedAt: at)
        XCTAssertEqual(LyricLine.index(in: lines, snapshot: model.playback(playback), at: at), 0)
        model.offset = 500
        XCTAssertEqual(LyricLine.index(in: lines, snapshot: model.playback(playback), at: at), 1, "+500 ms shows the next line earlier")
        XCTAssertEqual(model.playback(playback).position(at: at) ?? 0, 12.1, accuracy: 0.001)
        XCTAssertEqual(lines.map(\.time), [10, 12], "the lyrics themselves aren't changed")
        model.offset = -500
        XCTAssertEqual(LyricLine.index(in: lines, snapshot: model.playback(playback), at: at), 0)
    }

    func testTimingLabelNeverOverclaims() {
        let line = LyricsState.synced([LyricLine(time: 0, text: "a"), LyricLine(time: 1, text: "b")], source: "LRCLIB")
        XCTAssertEqual(line.timing, "line timing")
        XCTAssertEqual(LyricsState.synced(LRC.parse("[00:01.00]<00:01.00>a <00:02.00>b"), source: "x").timing, "word timing")
        XCTAssertNil(LyricsState.plain("x", source: "y").timing)
    }

    private func lineView(_ line: LyricLine, look: LyricLook, playback: PlaybackSnapshot) -> (LyricLineLayerView, lit: CALayer, stage: CALayer) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        let view = LyricLineLayerView(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
        window.contentView = view
        view.update(line: line, next: 20, look: look, playback: playback)
        let lit = view.layer!.sublayers![0].sublayers![1]
        return (view, lit, lit.sublayers![0])
    }

    private func snapshot(at position: TimeInterval, playing: Bool, rate: Double = 1) -> PlaybackSnapshot {
        PlaybackSnapshot(provider: .demo, appName: "D", title: "T", artist: nil, album: nil, isPlaying: playing,
                         duration: 100, elapsed: position - LyricLine.lead, elapsedAt: Date(), rate: rate)
    }

    /// The real view: every word's sweep sits on the stage clock at the song time it's sung; the clock stands still
    /// while paused, jumps on a seek, runs at the playback speed, and a finished line fades and gives back its layers.
    func testWordsRunOnAPlaybackClock() throws {
        let line = LRC.parse("[00:10.00]<00:10.00>Every <00:10.50>word <00:11.00>Ooooooh<00:13.50>")[0]
        let (view, lit, stage) = lineView(line, look: look, playback: snapshot(at: 11, playing: false))
        let words = try XCTUnwrap(stage.sublayers)
        XCTAssertEqual(words.count, 3, "one layer per word")
        let sweeps = words.compactMap { $0.sublayers?.last?.mask?.animation(forKey: "sweep") }
        XCTAssertEqual(sweeps.map(\.beginTime), [10, 10.5, 11], "placed at song time")
        XCTAssertEqual(sweeps.map(\.duration), [0.5, 0.5, 2.5])
        XCTAssertNil(words[0].animation(forKey: "hold"))
        XCTAssertNotNil(words[2].animation(forKey: "hold"), "the long vowel with an end stamp is a held note")
        let current = words.compactMap { $0.sublayers?.last?.sublayers?.first { $0.animation(forKey: "current") != nil }?.animation(forKey: "current") }
        XCTAssertEqual(current.map(\.beginTime), [10, 10.5, 11], "the word being sung is emphasized from its own start")
        XCTAssertTrue(words.allSatisfy { $0.sublayers?.contains { $0.animationKeys()?.contains("pulse") == true } != true }, "no pulsing")
        XCTAssertEqual(stage.speed, 0, "paused")
        XCTAssertEqual(stage.timeOffset, 11, accuracy: 0.01)

        view.update(line: line, next: 20, look: look, playback: snapshot(at: 12.5, playing: false))
        XCTAssertEqual(stage.timeOffset, 12.5, accuracy: 0.01, "a seek while paused moves the clock")
        view.update(line: line, next: 20, look: look, playback: snapshot(at: 12.5, playing: true, rate: 1.5))
        XCTAssertEqual(stage.speed, 1.5)
        XCTAssertEqual(stage.convertTime(CACurrentMediaTime(), from: nil), 12.5, accuracy: 0.05, "local time is the song position")

        view.update(line: line, next: 20, look: look, playback: nil)
        XCTAssertEqual(lit.opacity, 0, "a finished line goes back to dim")
        CATransaction.flush()
        RunLoop.main.run(until: Date() + 0.7)
        XCTAssertEqual(stage.sublayers?.count ?? 0, 0, "and gives back its layers once faded")
    }

    func testHeldNotesNeedTheSettingAndMotion() throws {
        let line = LRC.parse("[00:10.00]<00:10.00>Ooooooh<00:13.00>")[0]
        var s = Settings()
        s.lyricsSustain = false
        XCTAssertNil(lineView(line, look: LyricLook(s, artwork: nil, reduceMotion: false), playback: snapshot(at: 11, playing: true))
            .stage.sublayers?.first?.animation(forKey: "hold"))
        let still = lineView(line, look: LyricLook(Settings(), artwork: nil, reduceMotion: true), playback: snapshot(at: 11, playing: true))
        XCTAssertNil(still.stage.sublayers?.first?.sublayers?.last?.mask, "Reduce Motion: the whole line lit, nothing moving")
        XCTAssertNil(still.stage.sublayers?.first?.animation(forKey: "hold"))
    }

    func testLineTimedLyricsLightAsAWholeWithoutPretendingToKnowWords() throws {
        let line = LyricLine(time: 10, text: "Only the line is timed")
        let (_, lit, stage) = lineView(line, look: look, playback: snapshot(at: 11, playing: true))
        let rows = try XCTUnwrap(stage.sublayers)
        XCTAssertEqual(rows.count, 1, "one row layer, not per-word layers")
        XCTAssertNil(rows[0].mask, "nothing sweeps across it")
        XCTAssertNil(rows[0].animation(forKey: "hold"))
        XCTAssertEqual(lit.opacity, 1, "the whole line lights")
    }

    /// The styles the Settings picker offered before the Progressive illumination toggle hid Static (90dffb5).
    func testEveryOriginalAnimationStyleRemains() {
        XCTAssertEqual(LyricAnimation.allCases, [.sweep, .fade, .still])
        XCTAssertEqual(LyricAnimation.allCases.map(\.rawValue), ["sweep", "fade", "still"], "saved preferences keep decoding")
    }

    func testChosenStylePersistsAndSurvivesOlderSaves() throws {
        let suite = "AuralisTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for style in LyricAnimation.allCases {
            SettingsStore(defaults: defaults).settings.lyricsAnimation = style
            XCTAssertEqual(SettingsStore(defaults: defaults).settings.lyricsAnimation, style, "restored after a restart")
        }
        let old = Settings.decode(try JSONSerialization.data(withJSONObject: ["lyricsAnimation": "still", "lyricsEstimateSweep": true]))
        XCTAssertEqual(old.lyricsAnimation, .still)
    }

    /// Each style draws differently, from Apple Music word timing and from LRCLIB line timing alike, and a new song or
    /// source in the same view keeps the style.
    func testStylesChangeRenderingForEveryTimingSource() throws {
        let apple = try XCTUnwrap(AppleTTML.parse(AppleMusicLyricsTests.wordTTML).first)
        XCTAssertTrue(apple.hasWordTiming)
        let lrclib = LyricLine(time: 10, text: "Only the line is timed")
        func look(_ style: LyricAnimation) -> LyricLook {
            var s = Settings()
            s.lyricsAnimation = style
            return LyricLook(s, artwork: nil, reduceMotion: false)
        }
        func sweeps(_ stage: CALayer) -> Int {
            (stage.sublayers ?? []).compactMap { $0.sublayers?.last?.mask?.animation(forKey: "sweep") }.count
        }
        /// Whether lighting `line` eases in. Layers only animate once on screen, so the line is shown, sung, dimmed, then sung again.
        func fades(_ line: LyricLine, _ style: LyricAnimation) -> Bool {
            let (view, lit, _) = lineView(line, look: look(style), playback: snapshot(at: 10.4, playing: true))
            view.update(line: line, next: 20, look: look(style), playback: nil)
            CATransaction.flush()
            view.update(line: line, next: 20, look: look(style), playback: snapshot(at: 10.4, playing: true))
            return lit.animation(forKey: "opacity") != nil
        }

        let sweep = lineView(apple, look: look(.sweep), playback: snapshot(at: 10.4, playing: true))
        XCTAssertGreaterThan(sweeps(sweep.stage), 0, "Sweep follows Apple Music's word times")
        XCTAssertEqual(sweep.stage.timeOffset, 10.4, accuracy: 0.05)
        for style in [LyricAnimation.fade, .still] {
            let (_, lit, stage) = lineView(apple, look: look(style), playback: snapshot(at: 10.4, playing: true))
            XCTAssertEqual(sweeps(stage), 0, "\(style) lights the whole line")
            XCTAssertEqual(lit.opacity, 1)
            XCTAssertEqual(fades(apple, style), style == .fade, "only Fade eases the line in")
        }
        // LRCLIB line timing: Sweep falls back to lighting the line, with Fade's ease; Static stays instant.
        for style in LyricAnimation.allCases {
            let (view, lit, stage) = lineView(lrclib, look: look(style), playback: snapshot(at: 11, playing: true))
            XCTAssertEqual(sweeps(stage), 0)
            XCTAssertEqual(lit.opacity, 1)
            XCTAssertEqual(fades(lrclib, style), style != .still)
            view.update(line: apple, next: 20, look: look(style), playback: snapshot(at: 10.4, playing: true))
            XCTAssertEqual(sweeps(stage) > 0, style == .sweep, "switching song or source keeps \(style)")
        }
    }

    /// Seeking, pausing and resuming keep the clock on the song position with any style.
    func testEveryStyleStaysInSyncThroughSeeksAndPauses() throws {
        let line = try XCTUnwrap(AppleTTML.parse(AppleMusicLyricsTests.wordTTML).first)
        for style in LyricAnimation.allCases {
            var s = Settings()
            s.lyricsAnimation = style
            let look = LyricLook(s, artwork: nil, reduceMotion: false)
            let (view, _, stage) = lineView(line, look: look, playback: snapshot(at: 10.2, playing: true))
            view.update(line: line, next: 20, look: look, playback: snapshot(at: 12, playing: false))
            XCTAssertEqual(stage.speed, 0, "\(style): paused")
            XCTAssertEqual(stage.timeOffset, 12, accuracy: 0.01, "\(style): seek")
            view.update(line: line, next: 20, look: look, playback: snapshot(at: 12, playing: true))
            XCTAssertEqual(stage.speed, 1, "\(style): resumed")
            XCTAssertEqual(stage.convertTime(CACurrentMediaTime(), from: nil), 12, accuracy: 0.05)
        }
    }

    func testSwellSizeSetsHowFarHeldNotesGrow() throws {
        let line = LRC.parse("[00:10.00]<00:10.00>Ooooooh<00:13.00>")[0]
        func peak(_ swell: Double) throws -> CGFloat {
            var s = Settings()
            s.lyricsSwellSize = swell
            let word = try XCTUnwrap(lineView(line, look: LyricLook(s, artwork: nil, reduceMotion: false), playback: snapshot(at: 11, playing: true))
                .stage.sublayers?.first)
            guard let hold = word.animation(forKey: "hold") as? CAKeyframeAnimation else { return 1 }
            XCTAssertEqual(word.zPosition, 1, "a swelling word sits over its neighbors")
            return try XCTUnwrap(hold.values?[1] as? NSValue).caTransform3DValue.m11
        }
        XCTAssertEqual(try peak(0.08), 1 + min(0.08, 0.03 + 0.012 * 3), accuracy: 0.0001, "the default is the original swell")
        XCTAssertEqual(try peak(0.5), 1 + 0.5 * (0.03 + 0.012 * 3) / 0.08, accuracy: 0.0001, "a 3 s note: most of the way; 4 s and longer reach the full size")
        XCTAssertEqual(try peak(0), 1, "0% doesn't swell")
        var s = Settings()
        s.lyricsSwellSize = 0.4
        let two = LRC.parse("[00:10.00]<00:10.00>Ooooooh<00:14.00> <00:14.10>hold<00:14.50>")[0]
        let words = try XCTUnwrap(lineView(two, look: LyricLook(s, artwork: nil, reduceMotion: false), playback: snapshot(at: 11, playing: true)).stage.sublayers)
        let room = try XCTUnwrap(words[1].animation(forKey: "room-0") as? CAKeyframeAnimation, "the next word moves aside")
        XCTAssertEqual(try XCTUnwrap(room.values?[1] as? CGFloat), 0.4 * 0.975 * (words[0].bounds.width - 2 * ceil(17 * 0.7)), accuracy: 0.5,
                       "by exactly the growth, leading-aligned")
        var big = Settings()
        big.lyricsSwellSize = 0.6
        XCTAssertGreaterThan(LyricLook(big, artwork: nil, reduceMotion: false).lineSpacing, LyricLook(Settings(), artwork: nil, reduceMotion: false).lineSpacing,
                             "lines move apart so a big swell doesn't reach the next line")
        XCTAssertEqual(LyricLook(Settings(), artwork: nil, reduceMotion: false).lineSpacing, 17 * 0.6, "default spacing unchanged")
    }

    /// The fill crosses each word over exactly its own time: rapid words quickly, held words slowly, and a pause
    /// between words isn't filled.
    func testFillFollowsTheSingersPacing() throws {
        let line = LRC.parse("[00:20.00]<00:20.00>I'm<00:20.12> <00:20.12>on<00:20.24> <00:20.24>it<00:20.40> <00:22.00>gooooo<00:25.00> <00:25.10>now<00:25.40>")[0]
        let notes = LyricSweep.notes(line, next: 30)
        XCTAssertEqual(notes.map { ($0.end - $0.start) * 100 }.map { $0.rounded() }, [12, 12, 16, 300, 30])
        XCTAssertEqual(notes.map(\.held), [false, false, false, true, false])
        let stage = lineView(line, look: look, playback: snapshot(at: 21, playing: false)).stage
        let sweeps = try XCTUnwrap(stage.sublayers).compactMap { $0.sublayers?.last?.mask?.animation(forKey: "sweep") }
        XCTAssertEqual(sweeps.map { ($0.beginTime * 100).rounded() / 100 }, [20, 20.12, 20.24, 22, 25.1])
        XCTAssertEqual(sweeps[2].beginTime + sweeps[2].duration, 20.4, accuracy: 0.001, "done when the voice leaves, not stretched over the pause")
        XCTAssertEqual(sweeps[3].duration, 3, accuracy: 0.001, "a held word fills over the whole note")
    }
}

/// Frames of the highlight for a person to look at: run with TEST_RUNNER_AURALIS_RENDER_DIR=<dir> (and optionally
/// TEST_RUNNER_AURALIS_LRC=<file> for real lyrics). Composites the layers' contents and masks at their current model
/// values, since `CALayer.render(in:)` ignores masks.
final class LyricsHighlightRenderTests: XCTestCase {
    func testRenderFramesForVisualReview() throws {
        guard let dir = ProcessInfo.processInfo.environment["AURALIS_RENDER_DIR"] else { throw XCTSkip("set AURALIS_RENDER_DIR") }
        let real = ProcessInfo.processInfo.environment["AURALIS_LRC"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }.map(LRC.parse) ?? []
        var settings = Settings()
        var frames: [CGImage] = []
        func frame(_ line: LyricLine, next: TimeInterval?, at position: TimeInterval, width: CGFloat = 320) {
            let look = LyricLook(settings, artwork: NSColor(srgbRed: 0.85, green: 0.25, blue: 0.3, alpha: 1), reduceMotion: false)
            let height = LyricTextLayout(text: line.text, font: look.font, width: width, centered: look.centered).size.height
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            let view = LyricLineLayerView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            window.contentView = view
            view.update(line: line, next: next, look: look, playback: PlaybackSnapshot(provider: .demo, appName: "D", title: "T", artist: nil, album: nil, isPlaying: false, duration: 999, elapsed: position - LyricLine.lead))
            frames.append(compose(view))
        }
        let words = LRC.parse("[00:10.00]<00:10.00>Every <00:10.40>word <00:10.80>lights <00:11.30>up <00:11.60>as <00:11.90>it's <00:12.20>sung, <00:12.80>row <00:13.10>by <00:13.40>row<00:14.20>")[0]
        for t in [10.0, 10.6, 11.4, 12.5, 14.3] { frame(words, next: 16, at: t) }
        let held = LRC.parse("[00:20.00]<00:20.00>Ooooooh<00:22.40> <00:22.50>hold <00:22.90>it<00:23.30>")[0]
        for t in [20.4, 21.3, 22.3, 22.6, 23.2] { frame(held, next: 26, at: t) }
        settings.lyricsGlow = 1
        settings.lyricsColor = .artwork
        frame(words, next: 16, at: 11.4)
        frame(held, next: 26, at: 21.8)
        settings = Settings()
        for swell in [0.2, 0.4, 0.6] {
            settings.lyricsSwellSize = swell
            frame(held, next: 26, at: 22.3)
        }
        // Reactive (Dynamic, simulated audio): quiet verse, loud chorus three frames apart, a held note.
        settings = Settings()
        settings.lyricsReactive = .dynamic
        settings.lyricsSwellSize = 0.3
        settings.lyricsDynamicIntensity = 1
        func reactive(_ line: LyricLine, next: TimeInterval?, song: TimeInterval, at position: TimeInterval) {
            var look = LyricLook(settings, artwork: NSColor(srgbRed: 0.85, green: 0.25, blue: 0.3, alpha: 1), reduceMotion: false)
            look.reactive?.simulated = true
            let width: CGFloat = 320
            let height = LyricTextLayout(text: line.text, font: look.font, width: width, centered: look.centered).size.height
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            let view = LyricLineLayerView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            window.contentView = view
            view.update(line: line, next: next, look: look, playback: PlaybackSnapshot(provider: .demo, appName: "D", title: "T", artist: nil, album: nil, isPlaying: false, duration: 999, elapsed: position - LyricLine.lead))
            let mixer = ReactiveMixer()
            var host = 1000.0
            // Let the levels ease in, ending exactly at `song` on the simulated script.
            for i in stride(from: 60, through: 0, by: -1) { host += 1 / 60.0; view.react(song: song - Double(i) / 60, host: host, mixer: mixer) }
            frames.append(compose(view))
        }
        let shout = LyricLine(time: 0, text: "Shout it out loud tonight")
        reactive(shout, next: nil, song: 2, at: 1)
        for t in [13.0, 13.1, 13.2] { reactive(shout, next: nil, song: t, at: 1) }
        reactive(held, next: 26, song: 22.3, at: 22.3)
        settings.lyricsAlignment = .center
        for (i, line) in real.prefix(3).enumerated() {
            frame(line, next: real[i + 1].time, at: line.time + 1.2)
        }
        let w = frames.map(\.width).max() ?? 1, h = frames.map(\.height).reduce(0, +) + frames.count * 20
        let out = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        out.setFillColor(NSColor(white: 0.12, alpha: 1).cgColor)
        out.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var y = h
        for image in frames { y -= image.height + 20; out.draw(image, in: CGRect(x: 0, y: y, width: image.width, height: image.height)) }
        let rep = NSBitmapImageRep(cgImage: out.makeImage()!)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent("lyrics-frames.png"))
    }

    /// The whole layer tree at its presentation values (animations evaluated at the paused clock), with masks.
    private func compose(_ view: LyricLineLayerView) -> CGImage {
        CATransaction.flush()
        let content = view.layer!.sublayers![0], lit = content.sublayers![1]
        let size = lit.bounds.size, scale: CGFloat = 2
        func context() -> CGContext {
            let c = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.scaleBy(x: scale, y: scale)
            return c
        }
        /// Draws `layer` in its superlayer's coordinates.
        func render(_ model: CALayer, in c: CGContext) {
            let layer = model.presentation() ?? model
            c.saveGState()
            c.translateBy(x: layer.position.x, y: layer.position.y)
            c.concatenate(CATransform3DGetAffineTransform(layer.transform))
            c.translateBy(x: -layer.bounds.width * layer.anchorPoint.x, y: -layer.bounds.height * layer.anchorPoint.y)
            c.setAlpha(CGFloat(layer.opacity))
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            if let gradient = model as? CAGradientLayer {
                gradient.presentation()?.render(in: c) ?? gradient.render(in: c)
            } else if let image = layer.contents.map({ $0 as! CGImage }) {
                // A slice of a shared image (reactive letters): crop to the layer's contentsRect.
                let r = layer.contentsRect, w = CGFloat(image.width)
                let slice = r == CGRect(x: 0, y: 0, width: 1, height: 1) ? image
                    : image.cropping(to: CGRect(x: (r.minX * w).rounded(), y: 0, width: (r.width * w).rounded(), height: CGFloat(image.height)))
                if let slice { c.draw(slice, in: layer.bounds) }
            }
            model.sublayers?.forEach { render($0, in: c) }
            if let mask = model.mask {
                // Blend modes only apply where something is drawn, so the mask goes through an image covering everything.
                let m = context()
                m.concatenate(c.ctm.concatenating(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)).concatenating(.identity))
                render(mask, in: m)
                c.saveGState()
                c.concatenate(c.ctm.inverted())
                c.scaleBy(x: scale, y: scale)
                c.setBlendMode(.destinationIn)
                c.draw(m.makeImage()!, in: CGRect(origin: .zero, size: size))
                c.restoreGState()
            }
            c.endTransparencyLayer()
            c.restoreGState()
        }
        let out = context()
        out.setFillColor(NSColor(white: 0.12, alpha: 1).cgColor)
        out.fill(CGRect(origin: .zero, size: size))
        out.translateBy(x: -lit.frame.minX, y: -lit.frame.minY)
        content.sublayers?.forEach { render($0, in: out) }
        return out.makeImage()!
    }

    /// The glow's CPU blur looks like the Gaussian it replaced: same spread, same brightness, nothing shifted.
    func testGlowBlurMatchesAGaussian() throws {
        let text = LyricTextLayout(text: "Glow", font: .boldSystemFont(ofSize: 40), width: 200, centered: false)
        let context = try XCTUnwrap(CGContext(data: nil, width: 240, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.white.cgColor)
        context.textPosition = CGPoint(x: 20, y: 40)
        CTLineDraw(text.rows[0].line, context)
        let image = try XCTUnwrap(context.makeImage())
        let sigma: CGFloat = 12
        let ours = try XCTUnwrap(LyricLineLayerView.blur(image, sigma: sigma))
        let input = CIImage(cgImage: image)
        let reference = try XCTUnwrap(CIContext().createCGImage(input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent),
                                                                 from: input.extent))
        func alpha(_ image: CGImage) -> [Double] {
            var pixels = [UInt8](repeating: 0, count: 240 * 120 * 4)
            let c = CGContext(data: &pixels, width: 240, height: 120, bitsPerComponent: 8, bytesPerRow: 240 * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(image, in: CGRect(x: 0, y: 0, width: 240, height: 120))
            return stride(from: 3, to: pixels.count, by: 4).map { Double(pixels[$0]) / 255 }
        }
        let a = alpha(ours), b = alpha(reference)
        let difference = zip(a, b).map { abs($0 - $1) }.reduce(0, +) / Double(a.count)
        XCTAssertLessThan(difference, 0.01, "on average within 1% of the Gaussian")
        XCTAssertEqual(a.reduce(0, +), b.reduce(0, +), accuracy: b.reduce(0, +) * 0.03, "the same total glow")
    }

}
