import AppKit
import XCTest
@testable import Auralis

final class LyricReactorTests: XCTestCase {
    private func look(_ mode: LyricReactiveMode, configure: (inout Settings) -> Void = { _ in }) -> LyricLook {
        var s = Settings()
        s.lyricsReactive = mode
        configure(&s)
        return LyricLook(s, artwork: nil, reduceMotion: false)
    }

    private func features(level: Float, low: Float = 0, flux: Float = 0, high: Float = 0, rate: Float = 0, vocal: Float = 0,
                          onset: CFTimeInterval = -.infinity, strength: Float = 0) -> AudioFeatures {
        var f = AudioFeatures()
        (f.level, f.low, f.flux, f.high, f.onsetRate, f.vocal, f.onsetTime, f.onsetStrength) = (level, low, flux, high, rate, vocal, onset, strength)
        return f
    }

    // MARK: Levels

    func testDynamicIsRestrainedWhenQuietAndFierceWhenLoud() throws {
        let reactive = try XCTUnwrap(look(.dynamic).reactive)
        let quiet = LyricReactor.target(features(level: 0.25, low: 0.2), reactive, at: 10)
        XCTAssertEqual(quiet.jitter, 0, "no jitter in a quiet passage")
        XCTAssertEqual(quiet.impact, 0)
        XCTAssertGreaterThan(quiet.radiance, 0, "a subtle glow")
        XCTAssertLessThan(quiet.radiance, 0.2)
        let loud = LyricReactor.target(features(level: 0.95, low: 0.95, flux: 0.7, high: 0.6, rate: 4, onset: 10, strength: 1), reactive, at: 10)
        XCTAssertGreaterThan(loud.jitter, 0.1)
        XCTAssertGreaterThan(loud.impact, 0.2)
        XCTAssertGreaterThan(loud.radiance, quiet.radiance * 3)
        let reach = loud.jitter * Float(LyricReactor.jitterReach) + loud.wave * Float(LyricReactor.waveReach) + loud.impact * Float(LyricReactor.impactLift)
        XCTAssertLessThanOrEqual(reach, LyricReactor.motionBudget + 0.001, "the effects share one displacement budget")
    }

    func testIntensityMeansSomethingAcrossTheWholeRange() throws {
        let loud = features(level: 0.95, low: 0.95, flux: 0.8, high: 0.6, rate: 4, onset: 10, strength: 1)
        let groove = features(level: 0.7, low: 0.4, high: 0.5, rate: 3.5)
        func at(_ i: Double, _ f: AudioFeatures) throws -> ReactiveLevels {
            LyricReactor.target(f, try XCTUnwrap(look(.dynamic) { $0.lyricsDynamicIntensity = i }.reactive), at: 10)
        }
        var previous = try at(0, loud)
        XCTAssertTrue(previous.settled, "0% is still")
        for i in [0.3, 0.6, 0.8, 1.0] {
            let l = try at(i, loud), g = try at(i, groove)
            XCTAssertGreaterThan(l.radiance, previous.radiance, "\(i): every step does more, nothing pinned at its maximum early")
            XCTAssertGreaterThan(l.impact, previous.impact)
            XCTAssertGreaterThan(g.wave, 0)
            previous = l
        }
        // A louder moment still reads louder at full intensity: levels aren't clipped flat.
        let full = try at(1, loud), half = try at(1, features(level: 0.6, low: 0.6, flux: 0.4, high: 0.3, rate: 4, onset: 10, strength: 0.5))
        XCTAssertGreaterThan(full.radiance, half.radiance)
    }

    func testImpactRisesOverAFewFramesInsteadOfJumping() {
        let mixer = ReactiveMixer()
        var hit = ReactiveLevels()
        hit.impact = 1
        _ = mixer.update(ReactiveLevels(), at: 0)
        let first = mixer.update(hit, at: 1 / 60.0)
        XCTAssertGreaterThan(first.impact, 0.2, "the hit still lands at once")
        XCTAssertLessThan(first.impact, 0.6, "but not in a single frame")
        var t = 1 / 60.0
        for _ in 0..<6 { t += 1 / 60.0; _ = mixer.update(hit, at: t) }
        XCTAssertGreaterThan(mixer.levels.impact, 0.95)
    }

    func testDynamicRhythmicPassageWaves() throws {
        let reactive = try XCTUnwrap(look(.dynamic).reactive)
        let groove = LyricReactor.target(features(level: 0.7, low: 0.4, high: 0.5, rate: 3.5), reactive, at: 10)
        XCTAssertGreaterThan(groove.wave, 0.2)
        XCTAssertGreaterThan(groove.shimmer, 0)
        XCTAssertEqual(groove.jitter, 0, "energetic but not aggressive")
        let steady = LyricReactor.target(features(level: 0.7, low: 0.4, high: 0.5, rate: 0), reactive, at: 10)
        XCTAssertEqual(steady.wave, 0, "no rhythm, no wave")
    }

    func testDynamicIntensityAndMaximumsAndToggles() throws {
        let loud = features(level: 0.95, low: 0.95, flux: 0.8, high: 0.6, rate: 4, onset: 10, strength: 1)
        let full = LyricReactor.target(loud, try XCTUnwrap(look(.dynamic) { $0.lyricsDynamicIntensity = 1 }.reactive), at: 10)
        let low = LyricReactor.target(loud, try XCTUnwrap(look(.dynamic) { $0.lyricsDynamicIntensity = 0.2 }.reactive), at: 10)
        XCTAssertLessThan(low.radiance, full.radiance)
        let capped = LyricReactor.target(loud, try XCTUnwrap(look(.dynamic) { $0.lyricsEffects.radiance.amount = 0.3; $0.lyricsDynamicIntensity = 1 }.reactive), at: 10)
        XCTAssertLessThanOrEqual(capped.radiance, 0.3, "each effect's maximum")
        let off = LyricReactor.target(loud, try XCTUnwrap(look(.dynamic) { $0.lyricsEffects.jitter.enabled = false }.reactive), at: 10)
        XCTAssertEqual(off.jitter, 0)
    }

    func testManualEffectsFollowTheirSettings() throws {
        let loud = features(level: 0.9, low: 0.9, high: 0.5, onset: 10, strength: 0.8)
        let base = LyricReactor.target(loud, try XCTUnwrap(look(.manual).reactive), at: 10)
        XCTAssertGreaterThan(base.jitter, 0)
        let strong = LyricReactor.target(loud, try XCTUnwrap(look(.manual) { $0.lyricsEffects.jitter.amount = 1 }.reactive), at: 10)
        XCTAssertGreaterThan(strong.jitter, base.jitter)
        let deaf = LyricReactor.target(loud, try XCTUnwrap(look(.manual) { $0.lyricsEffects.jitter.sensitivity = 0 }.reactive), at: 10)
        XCTAssertLessThan(deaf.jitter, base.jitter, "less sensitive: needs a more intense passage")
        let fastRecovery = LyricReactor.target(loud, try XCTUnwrap(look(.manual) { $0.lyricsEffects.impact.rate = 1 }.reactive), at: 10.2)
        let slowRecovery = LyricReactor.target(loud, try XCTUnwrap(look(.manual) { $0.lyricsEffects.impact.rate = 0 }.reactive), at: 10.2)
        XCTAssertLessThan(fastRecovery.impact, slowRecovery.impact)
        let silence = LyricReactor.target(features(level: 0), try XCTUnwrap(look(.manual).reactive), at: 10)
        XCTAssertTrue(silence.settled, "nothing moves in silence (or while paused)")
    }

    func testNoAudioMeansNothingPretendsToReact() throws {
        let none = LyricReactor.target(nil, try XCTUnwrap(look(.dynamic).reactive), at: 10)
        XCTAssertTrue(none.settled)
    }

    func testMixerEasesBetweenBehaviors() {
        let mixer = ReactiveMixer()
        var target = ReactiveLevels()
        target.jitter = 1
        _ = mixer.update(ReactiveLevels(), at: 0)
        let first = mixer.update(target, at: 1 / 60.0)
        XCTAssertGreaterThan(first.jitter, 0)
        XCTAssertLessThan(first.jitter, 0.2, "eases in, doesn't jump")
        XCTAssertEqual(mixer.update(target, at: 1 / 60.0), first, "a second display in the same frame sees the same levels")
        var t = 1 / 60.0
        for _ in 0..<120 { t += 1 / 60.0; _ = mixer.update(target, at: t) }
        XCTAssertGreaterThan(mixer.levels.jitter, 0.95)
    }

    // MARK: Swell

    private let held = LyricReactor.Word(start: 10, end: 13, held: true, row: 0, left: 0, right: 60)
    private let short = LyricReactor.Word(start: 13.1, end: 13.4, held: false, row: 0, left: 70, right: 100)

    func testSwellUsesVoiceEnergyWhenMeasuredAndTimingOtherwise() {
        let l = look(.dynamic) { $0.lyricsSwellSize = 0.4 }
        let fallback = LyricReactor.swells([held, short], look: l, song: 12.5, vocal: nil)
        XCTAssertGreaterThan(fallback[0], 0.5, "no audio: the held note swells from its timing")
        let silentVoice = LyricReactor.swells([held, short], look: l, song: 12.5, vocal: 0)
        XCTAssertEqual(silentVoice[0], 0, "measured: no voice-band energy, no swell, whatever the duration")
        let sung = LyricReactor.swells([held, short], look: l, song: 12.5, vocal: 0.9)
        XCTAssertGreaterThan(sung[0], 0.5)
        let shortSung = LyricReactor.swells([held, short], look: l, song: 13.3, vocal: 0.9)
        XCTAssertGreaterThan(shortSung[1], 0, "with audio, any word being sung can swell a little")
        XCTAssertLessThan(shortSung[1], sung[0], "less than a long one")
        let after = LyricReactor.swells([held, short], look: l, song: 16, vocal: 0.9)
        XCTAssertEqual(after[0], 0, "settled back after the note")
        XCTAssertEqual(LyricReactor.swells([held], look: look(.dynamic) { $0.lyricsSwellSize = 0 }, song: 12.5, vocal: 1), [0])
    }

    func testSwellGrowsSmoothlyAndHoldsThroughTheNote() {
        let l = look(.dynamic) { $0.lyricsSwellSize = 0.4 }
        let curve = stride(from: 10.0, through: 13.0, by: 0.25).map { LyricReactor.swells([held], look: l, song: $0, vocal: 0.8)[0] }
        XCTAssertEqual(curve.first, 0)
        for (a, b) in zip(curve, curve.dropFirst()) { XCTAssertGreaterThanOrEqual(b + 0.0001, a, "never shrinks while held") }
        XCTAssertEqual(curve.last!, curve[curve.count - 3], accuracy: 0.001, "stays enlarged to the end")
    }

    // MARK: Poses

    private func letters() -> [LyricReactor.Letter] {
        (0..<8).map { LyricReactor.Letter(center: CGPoint(x: CGFloat($0) * 12 + 6, y: 10), row: 0, word: $0 < 5 ? 0 : 1) }
    }

    func testEffectsComposeWithoutOverwritingEachOther() {
        let l = look(.manual) { $0.lyricsSwellSize = 0.3 }
        // vocal 0: no swell unless asked for, so each effect is measured alone.
        func pose(_ levels: ReactiveLevels, vocal: Float? = 0) -> CATransform3D {
            LyricReactor.poses(letters(), words: [held, short], look: l, levels: levels, song: 12.3, vocal: vocal)[2].transform
        }
        var jitter = ReactiveLevels(); jitter.jitter = 1
        var wave = ReactiveLevels(); wave.wave = 1
        var impact = ReactiveLevels(); impact.impact = 1
        var all = ReactiveLevels(); (all.jitter, all.wave, all.impact) = (1, 1, 1)
        let j = pose(jitter), w = pose(wave), i = pose(impact), together = pose(all, vocal: 1)
        XCTAssertNotEqual(j.m41, 0)
        XCTAssertNotEqual(w.m42, 0)
        XCTAssertGreaterThan(i.m11, 1)
        // Translations add up; the scale is impact's times the swell's.
        XCTAssertEqual(together.m42, j.m42 + w.m42 + i.m42 + pose(ReactiveLevels(), vocal: 1).m42, accuracy: 0.5)
        XCTAssertGreaterThan(pose(ReactiveLevels(), vocal: 1).m11, 1)
        XCTAssertGreaterThan(hypot(together.m11, together.m12), hypot(i.m11, i.m12), "impact and swell both scale")
    }

    func testJitterIsPerLetterAndDeterministic() {
        var levels = ReactiveLevels()
        levels.jitter = 1
        let l = look(.manual)
        let a = LyricReactor.poses(letters(), words: [], look: l, levels: levels, song: 20, vocal: nil)
        let b = LyricReactor.poses(letters(), words: [], look: l, levels: levels, song: 20, vocal: nil)
        XCTAssertEqual(a.map(\.transform.m41), b.map(\.transform.m41), "same moment, same pose: no random flicker")
        XCTAssertGreaterThan(Set(a.map { ($0.transform.m41 * 100).rounded() }).count, 5, "each letter moves its own way")
        let later = LyricReactor.poses(letters(), words: [], look: l, levels: levels, song: 20.01, vocal: nil)
        for (p, q) in zip(a, later) { XCTAssertEqual(p.transform.m41, q.transform.m41, accuracy: l.size * LyricReactor.jitterReach * 0.6, "smooth from frame to frame") }
    }

    func testSwellingWordPushesItsRowAside() {
        let l = look(.manual) { $0.lyricsSwellSize = 0.4 }
        let poses = LyricReactor.poses(letters(), words: [held, short], look: l, levels: ReactiveLevels(), song: 12.5, vocal: nil)
        XCTAssertTrue(poses[0].raised)
        XCTAssertGreaterThan(poses[0].transform.m11, 1.2)
        XCTAssertGreaterThan(poses[6].transform.m41, 15, "the next word moves right by the growth")
        XCTAssertFalse(poses[6].raised)
    }

    func testRadianceAndShimmerOnlyBrightenTheGlow() {
        let l = look(.manual)
        let units = [LyricReactor.Halo(row: 0, left: 0, anchor: 0, word: 0), LyricReactor.Halo(row: 0, left: 70, anchor: 70, word: 1)]
        let rest = LyricReactor.halos(units, words: [held, short], look: l, levels: ReactiveLevels(), song: 1, vocal: 0, lineWidth: 100)
        var bright = ReactiveLevels(); bright.radiance = 1
        let lit = LyricReactor.halos(units, words: [held, short], look: l, levels: bright, song: 1, vocal: 0, lineWidth: 100)
        XCTAssertGreaterThan(lit[0].glow, rest[0].glow)
        XCTAssertGreaterThan(lit[0].transform.m11, 1, "spread widens it")
        XCTAssertTrue(LyricReactor.poses(letters(), words: [], look: l, levels: bright, song: 1, vocal: nil).allSatisfy { CATransform3DIsIdentity($0.transform) },
                      "glow effects don't move letters")
        var shimmer = ReactiveLevels(); shimmer.shimmer = 1
        let a = LyricReactor.halos(units, words: [], look: l, levels: shimmer, song: 1, vocal: nil, lineWidth: 100)
        let b = LyricReactor.halos(units, words: [], look: l, levels: shimmer, song: 1.5, vocal: nil, lineWidth: 100)
        XCTAssertGreaterThan(a[0].sheen, 0)
        XCTAssertNotEqual(a[0].sheenAt, b[0].sheenAt, "a band of light traveling along the line, not a flash")
        XCTAssertEqual(LyricReactor.halos(units, words: [], look: l, levels: ReactiveLevels(), song: 1, vocal: nil, lineWidth: 100)[0].sheen, 0)
    }

    func testGlowSwellsWithItsWord() {
        let l = look(.manual) { $0.lyricsSwellSize = 0.4 }
        let units = [LyricReactor.Halo(row: 0, left: -12, anchor: 0, word: 0), LyricReactor.Halo(row: 0, left: 58, anchor: 70, word: 1)]
        let poses = LyricReactor.halos(units, words: [held, short], look: l, levels: ReactiveLevels(), song: 12.5, vocal: nil, lineWidth: 100)
        XCTAssertGreaterThan(poses[0].transform.m11, 1.2)
        XCTAssertGreaterThan(poses[1].transform.m41, 15, "the next word's glow moves aside with its letters")
    }

    func testPausedPosesHoldStill() {
        var levels = ReactiveLevels()
        (levels.jitter, levels.wave) = (0.6, 0.6)
        let l = look(.manual)
        let a = LyricReactor.poses(letters(), words: [held], look: l, levels: levels, song: 11, vocal: nil)
        let b = LyricReactor.poses(letters(), words: [held], look: l, levels: levels, song: 11, vocal: nil)
        XCTAssertEqual(a.map(\.transform.m42), b.map(\.transform.m42), "motion follows the song position, which stops when paused")
    }

    // MARK: Look and settings

    func testReduceMotionKeepsOnlyTheStillGlow() {
        var s = Settings()
        s.lyricsReactive = .dynamic
        XCTAssertNil(LyricLook(s, artwork: nil, reduceMotion: true).reactive)
        s.lyricsReduceMotion = true
        XCTAssertNil(LyricLook(s, artwork: nil, reduceMotion: false).reactive)
        XCTAssertGreaterThan(LyricLook(s, artwork: nil, reduceMotion: false).glow, 0)
    }

    func testReactiveSettingsPersistAndOlderSavesGetDefaults() throws {
        let suite = "AuralisTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        store.settings.lyricsReactive = .dynamic
        store.settings.lyricsAnimation = .sweep
        store.settings.lyricsSwellSize = 0.35
        store.settings.lyricsEffects.jitter.enabled = false
        store.settings.lyricsEffects.wave.rate = 0.9
        store.settings.lyricsDynamicIntensity = 0.8
        let reloaded = SettingsStore(defaults: defaults).settings
        XCTAssertEqual(reloaded.lyricsReactive, .dynamic)
        XCTAssertEqual(reloaded.lyricsAnimation, .sweep, "Sweep and Dynamic together")
        XCTAssertEqual(reloaded.lyricsSwellSize, 0.35)
        XCTAssertFalse(reloaded.lyricsEffects.jitter.enabled)
        XCTAssertEqual(reloaded.lyricsEffects.wave.rate, 0.9)
        XCTAssertEqual(reloaded.lyricsDynamicIntensity, 0.8)
        let old = Settings.decode(try JSONSerialization.data(withJSONObject: ["lyricsAnimation": "fade"]))
        XCTAssertEqual(old.lyricsReactive, .off, "off unless chosen")
        XCTAssertEqual(old.lyricsSwellSize, 0.08)
        XCTAssertEqual(old.lyricsEffects, LyricEffects())
    }

    func testAnotherAppsSongMovesCaptureToThatApp() {
        let audio = LyricAudio()
        let line = NSObject(), next = NSObject()
        audio.want(line, bundleID: "com.example.first-\(UUID())", app: "First")
        audio.want(next, bundleID: "com.example.second-\(UUID())", app: "Second")
        guard case .inactive(let reason) = audio.status else { return XCTFail("expected inactive, got \(audio.status)") }
        XCTAssertTrue(reason.contains("Second"), "a new song in another app is listened to right away, not after a retry delay")
        audio.release(line)
        audio.release(next)
    }

    func testCaptureFailureIsReportedNotHidden() {
        let audio = LyricAudio()
        let holder = NSObject()
        audio.want(holder, bundleID: "com.example.not-playing-\(UUID())", app: "Nothing")
        guard case .inactive(let reason) = audio.status else { return XCTFail("expected inactive, got \(audio.status)") }
        XCTAssertTrue(reason.contains("Nothing"))
        XCTAssertNil(audio.features(at: CACurrentMediaTime()), "and no features pretend otherwise")
        audio.release(holder)
    }
}

/// The real line view with reactive effects on.
final class ReactiveLineViewTests: XCTestCase {
    /// A letter has one sublayer (its pose); a glow has three (glow, current-word glow, shimmer).
    func isLetter(_ layer: CALayer) -> Bool { layer.sublayers?.count == 1 }

    private func lineView(_ line: LyricLine, look: LyricLook, at position: TimeInterval, playing: Bool = false) -> (LyricLineLayerView, lit: CALayer, stage: CALayer, base: CALayer) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        let view = LyricLineLayerView(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
        window.contentView = view
        view.update(line: line, next: 20, look: look, playback: snapshot(at: position, playing: playing))
        let content = view.layer!.sublayers![0]
        return (view, content.sublayers![1], content.sublayers![1].sublayers![0], content.sublayers![0])
    }

    private func snapshot(at position: TimeInterval, playing: Bool) -> PlaybackSnapshot {
        PlaybackSnapshot(provider: .demo, appName: "D", title: "T", artist: nil, album: nil, isPlaying: playing,
                         duration: 100, elapsed: position - LyricLine.lead, elapsedAt: Date())
    }

    private func look(_ configure: (inout Settings) -> Void = { _ in }) -> LyricLook {
        var s = Settings()
        s.lyricsReactive = .dynamic
        configure(&s)
        var look = LyricLook(s, artwork: nil, reduceMotion: false)
        look.reactive?.simulated = true
        return look
    }

    func testWordTimedLineSplitsIntoLettersKeepingEachWordsSweep() throws {
        let line = try XCTUnwrap(AppleTTML.parse(AppleMusicLyricsTests.wordTTML).first)
        let (_, _, stage, base) = lineView(line, look: look(), at: 10.4)
        let letters = try XCTUnwrap(stage.sublayers).filter(isLetter)
        XCTAssertEqual(letters.count, line.text.filter { $0 != " " }.count, "one layer per letter, spaces ride along")
        XCTAssertEqual(try XCTUnwrap(stage.sublayers).count - letters.count, LyricSweep.notes(line, next: 20).count, "and a glow per word")
        XCTAssertEqual(base.opacity, 0, "letters carry their own dim copies")
        // Every letter of a word sweeps on that word's exact time: Apple's timestamps stay authoritative.
        let sweeps = letters.compactMap { $0.sublayers?.last?.sublayers?.last?.mask?.animation(forKey: "sweep") }
        XCTAssertEqual(sweeps.count, letters.count)
        let notes = LyricSweep.notes(line, next: 20)
        XCTAssertEqual(Set(sweeps.map(\.beginTime)), Set(notes.map(\.start)))
        // The slices tile each row: no gaps, no overlaps.
        let rects = letters.map(\.frame).sorted { $0.minX < $1.minX }
        for (a, b) in zip(rects, rects.dropFirst()) { XCTAssertEqual(a.maxX, b.minX, accuracy: 0.01) }
    }

    func testLineTimedLyricsGetEffectsOnTheWholeLineWithoutInventedWords() throws {
        let line = LyricLine(time: 10, text: "Only the line is timed")
        let (view, lit, stage, _) = lineView(line, look: look(), at: 11)
        let letters = try XCTUnwrap(stage.sublayers).filter(isLetter)
        XCTAssertEqual(letters.count, 18)
        XCTAssertEqual(try XCTUnwrap(stage.sublayers).count, 19, "one glow for the row")
        XCTAssertTrue(letters.allSatisfy { $0.sublayers?.last?.sublayers?.last?.mask == nil }, "nothing sweeps")
        XCTAssertEqual(lit.opacity, 1)
        // Loud simulated chorus (14 s into the script): letters move.
        let mixer = ReactiveMixer()
        var t = 100.0
        for _ in 0..<60 { t += 1 / 60.0; view.react(song: 14, host: t, mixer: mixer) }
        XCTAssertTrue(letters.contains { !CATransform3DIsIdentity($0.sublayers!.last!.transform) })
    }

    func testStylesStillApplyUnderReactiveEffects() throws {
        let line = try XCTUnwrap(AppleTTML.parse(AppleMusicLyricsTests.wordTTML).first)
        for style in [LyricAnimation.fade, .still] {
            let stage = lineView(line, look: look { $0.lyricsAnimation = style }, at: 10.4).stage
            XCTAssertTrue(try XCTUnwrap(stage.sublayers).filter(isLetter).allSatisfy { $0.sublayers?.last?.sublayers?.last?.mask == nil },
                          "\(style): the whole line lights, no sweep")
        }
    }

    func testQuietLoudAndTransientPassages() throws {
        let line = LyricLine(time: 0, text: "Feel it move")
        let (view, _, stage, _) = lineView(line, look: look(), at: 1)
        let letters = try XCTUnwrap(stage.sublayers).filter(isLetter).map { $0.sublayers!.last! }
        func motion(at song: TimeInterval) -> CGFloat {
            let mixer = ReactiveMixer()
            var t = 50.0
            for i in 0..<90 { t += 1 / 60.0; view.react(song: song + Double(i) / 60, host: t, mixer: mixer) }
            return letters.map { abs($0.transform.m41) + abs($0.transform.m42) + abs($0.transform.m11 - 1) * 20 }.reduce(0, +)
        }
        let quiet = motion(at: 2), loud = motion(at: 13)
        XCTAssertLessThan(quiet, 0.5, "quiet verse: letters stay put")
        XCTAssertGreaterThan(loud, 3, "loud chorus: letters move (within the shared motion budget)")
    }

    func testSettlesBackWhenTheLineEnds() throws {
        let line = LyricLine(time: 0, text: "Feel it")
        let (view, _, stage, _) = lineView(line, look: look(), at: 1)
        let mixer = ReactiveMixer()
        var t = 50.0
        for _ in 0..<60 { t += 1 / 60.0; view.react(song: 13, host: t, mixer: mixer) }
        view.update(line: line, next: 20, look: look(), playback: nil)
        XCTAssertTrue(try XCTUnwrap(stage.sublayers).allSatisfy { CATransform3DIsIdentity($0.sublayers!.last!.transform) && CATransform3DIsIdentity($0.transform) })
    }

    func testPresenceScalesTheEffectsNotTheTiming() throws {
        let line = LyricLine(time: 0, text: "Feel it")
        let (view, _, stage, _) = lineView(line, look: look(), at: 1)
        let mixer = ReactiveMixer()
        var t = 50.0
        func motion() throws -> CGFloat {
            try XCTUnwrap(stage.sublayers).map { abs($0.sublayers!.last!.transform.m42) + abs($0.sublayers!.last!.transform.m41) }.reduce(0, +)
        }
        for _ in 0..<60 { t += 1 / 60.0; view.react(song: 13, host: t, mixer: mixer) }
        let full = try motion()
        view.react(song: 13, host: t, mixer: mixer, presence: 0.5)
        let half = try motion()
        view.react(song: 13, host: t, mixer: mixer, presence: 0)
        XCTAssertGreaterThan(full, 1)
        XCTAssertEqual(half, full / 2, accuracy: full * 0.2, "a line easing in or out moves part of the way")
        XCTAssertEqual(try motion(), 0, accuracy: 0.001, "entering from (and releasing to) exactly at rest")
    }

    func testReactiveLooksSpaceLinesForMotion() {
        XCTAssertGreaterThan(look().lineSpacing, LyricLook(Settings(), artwork: nil, reduceMotion: false).lineSpacing)
    }
}

extension ReactiveLineViewTests {
    func testLettersScaleAboutTheirOwnInk() throws {
        let line = LyricLine(time: 0, text: "Hi")
        let stage = lineView(line, look: look(), at: 1).stage
        let last = try XCTUnwrap(stage.sublayers?.filter(isLetter).last)
        let react = try XCTUnwrap(last.sublayers?.last)
        let inkCenter = last.frame.minX + react.anchorPoint.x * last.bounds.width
        XCTAssertLessThan(inkCenter, 40, "the last slice reaches the row's end, but the letter 'i' sits near the start")
    }
}
