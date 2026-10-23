import AppKit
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
        XCTAssertEqual(chorus.words.map { ns.substring(with: NSRange($0.range)) }, ["Chor", "us ", "with ", "words", ""])
        for (time, expected) in zip(chorus.words.map(\.time), [19.8, 20.1, 20.4, 20.8, 21.8]) {
            XCTAssertEqual(time, expected, accuracy: 0.0001, "the offset moves words too")
        }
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

    func testDemoLyricsAreWordTimed() {
        let demo = PlaybackSnapshot(provider: .demo, appName: "Demo", title: "T", artist: nil, album: nil, isPlaying: true, duration: 200, elapsed: 0)
        let lines = DemoLyrics.lines(for: demo)
        XCTAssertEqual(lines.count, 25)
        XCTAssertTrue(lines[1].hasWordTiming)
        XCTAssertEqual(lines[1].text, "Every line here is generated")
        XCTAssertEqual(lines[1].words.first?.time ?? 0, 8, accuracy: 0.001)
    }

    func testPlaybackSpeedScalesPositionAndLineWakeups() {
        let now = Date(timeIntervalSince1970: 1_000)
        let fast = PlaybackSnapshot(provider: .system, appName: "Safari", title: "T", artist: nil, album: nil, isPlaying: true,
                                    duration: 100, elapsed: 8, elapsedAt: now, rate: 2)
        XCTAssertEqual(fast.position(at: now + 2) ?? 0, 12, accuracy: 0.001)
        let lines = [LyricLine(time: 5, text: "a"), LyricLine(time: 10, text: "b")]
        let waits = LyricLine.schedule(lines, snapshot: fast, now: now).map { $0.timeIntervalSince(now) }
        XCTAssertEqual(waits[1], (2 - LyricLine.lead) / 2, accuracy: 0.001)
        XCTAssertEqual(PlaybackSnapshot(provider: .system, appName: "x", title: nil, artist: nil, album: nil, isPlaying: false,
                                        duration: nil, elapsed: nil, rate: 0).rate, 1, "paused sources report 0")
    }

    func testKeyframesSplitAtRowBoundariesAndClampPerRow() {
        // Two rows, 100 and 50 wide; the path runs 0→150 over 3 s.
        let k = LyricSweep.keyframes([(0, 0), (3, 150)], rows: [(0, 100), (100, 50)])
        XCTAssertEqual(k.times, [0, 2, 3])
        XCTAssertEqual(k.values[0], [0, 100, 100])
        XCTAssertEqual(k.values[1], [0, 0, 50])
        XCTAssertEqual(LyricSweep.value(k.times, k.values[0], at: 1), 50)
        XCTAssertEqual(LyricSweep.value(k.times, k.values[1], at: 1), 0, "the second row waits for the first")
        XCTAssertEqual(LyricSweep.value(k.times, k.values[1], at: 2.5), 25)
        XCTAssertEqual(LyricSweep.value(k.times, k.values[1], at: -5), 0)
        XCTAssertEqual(LyricSweep.value(k.times, k.values[1], at: 99), 50)
        let backward = LyricSweep.keyframes([(0, 0), (1, 80), (2, 40)], rows: [(0, 100)])
        XCTAssertEqual(backward.values[0], [0, 80, 80], "never runs backward")
    }

    func testWordPathFollowsTheWordsAndHoldsTheLastOneBriefly() {
        let line = LRC.parse("[00:10.00]<00:10.00>one <00:11.00>two")[0]
        let layout = LyricTextLayout(text: line.text, font: look.font, width: 1000, centered: false)
        let path = LyricSweep.words(line, next: 30, layout: layout)
        XCTAssertEqual(path.map(\.time), [10, 11, 11, 11 + LyricSweep.lastWordHold])
        XCTAssertEqual(path[0].offset, 0)
        XCTAssertEqual(path[1].offset, path[2].offset, "one word ends where the next starts")
        XCTAssertEqual(path[3].offset, layout.length, accuracy: 0.5)
        XCTAssertEqual(LyricSweep.words(line, next: 11.5, layout: layout).last?.time, 11.5, "never past the next line")
    }

    func testEstimatedSweepNeverRunsIntoTheNextLine() {
        let line = LyricLine(time: 10, text: String(repeating: "word ", count: 20))
        XCTAssertEqual(LyricSweep.estimated(line, next: 13, length: 300).last!.time, 12.7, accuracy: 0.001)
        XCTAssertEqual(LyricSweep.estimated(line, next: nil, length: 300).last!.offset, 300)
        XCTAssertEqual(LyricSweep.estimated(LyricLine(time: 0, text: "Hi"), next: 60, length: 20).last!.time, 1.2, "short lines still glide")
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
        let s = Settings.decode(try! JSONSerialization.data(withJSONObject: ["lyricsFontSize": 24, "theme": "light", "fontStyle": "serif"]))
        XCTAssertEqual(s.lyricsFontSize, 24)
        XCTAssertEqual(s.lyricsAnimation, .sweep)
        XCTAssertFalse(s.lyricsEstimateSweep, "line timing isn't swept unless asked")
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
    }

    func testTimingLabelNeverOverclaims() {
        let line = LyricsState.synced([LyricLine(time: 0, text: "a"), LyricLine(time: 1, text: "b")], source: "LRCLIB")
        XCTAssertEqual(line.timing, "line timing")
        XCTAssertEqual(LyricsState.synced(LRC.parse("[00:01.00]<00:01.00>a <00:02.00>b"), source: "x").timing, "word timing")
        XCTAssertNil(LyricsState.plain("x", source: "y").timing)
    }

    /// The real view: a paused, half-sung line holds its sweep partway; playing adds one animation per row, at the
    /// playback speed; leaving the line fades it out.
    func testLineViewFreezesWhenPausedAndAnimatesWhilePlaying() throws {
        let line = LRC.parse("[00:10.00]<00:10.00>Every <00:10.50>word <00:11.00>lights <00:11.50>up<00:12.00>")[0]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        let view = LyricLineLayerView(frame: NSRect(x: 0, y: 0, width: 400, height: 40))
        window.contentView = view
        let at = Date()
        var paused = PlaybackSnapshot(provider: .demo, appName: "D", title: "T", artist: nil, album: nil, isPlaying: false,
                                      duration: 100, elapsed: 11 - LyricLine.lead, elapsedAt: at)
        view.update(line: line, next: 20, look: look, playback: paused)
        let lit = try XCTUnwrap(view.layer?.sublayers?.first?.sublayers?.last)
        let masks = try XCTUnwrap(lit.sublayers?.compactMap(\.mask))
        XCTAssertEqual(masks.count, 1, "one row, one mask")
        XCTAssertNil(masks[0].animation(forKey: "sweep"), "paused: no animation")
        let half = masks[0].position.x
        paused.elapsed = 12
        view.update(line: line, next: 20, look: look, playback: paused)
        XCTAssertGreaterThan(masks[0].position.x, half, "seeking forward moves the frozen highlight")

        var playing = paused
        playing.isPlaying = true
        playing.rate = 1.5
        playing.elapsed = 10.2
        playing.elapsedAt = Date()
        view.update(line: line, next: 20, look: look, playback: playing)
        let animation = try XCTUnwrap(masks[0].animation(forKey: "sweep") as? CAKeyframeAnimation)
        XCTAssertEqual(animation.speed, 1.5)
        XCTAssertEqual(animation.timeOffset, 0, "an offset would wrap the sweep and leave it stuck partway when it ends")
        let started = masks[0].convertTime(CACurrentMediaTime(), from: nil) - animation.beginTime
        XCTAssertEqual(started * 1.5, 10.2 + LyricLine.lead - 10, accuracy: 0.05, "began as far back as the line has played")

        view.update(line: line, next: 20, look: look, playback: nil)
        XCTAssertEqual(lit.opacity, 0, "a finished line goes back to dim")
        CATransaction.flush()
        RunLoop.main.run(until: Date() + 0.7)
        XCTAssertEqual(lit.sublayers?.count ?? 0, 0, "and gives back its bright images once faded")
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
        for t in [10.0, 10.6, 11.4, 12.5, 13.6, 14.3] { frame(words, next: 16, at: t) }
        settings.lyricsGlow = 1
        settings.lyricsColor = .artwork
        frame(words, next: 16, at: 11.4)
        settings = Settings()
        settings.lyricsEstimateSweep = true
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

    private func compose(_ view: LyricLineLayerView) -> CGImage {
        let content = view.layer!.sublayers![0]
        let base = content.sublayers![0], lit = content.sublayers![1]
        let size = lit.bounds.size, scale: CGFloat = 2
        func context() -> CGContext {
            let c = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.scaleBy(x: scale, y: scale)
            return c
        }
        let litContext = context()
        for row in lit.sublayers ?? [] {
            let rowContext = context()
            rowContext.translateBy(x: row.frame.minX, y: row.frame.minY)
            for layer in row.sublayers ?? [] {
                guard let image = layer.contents.map({ $0 as! CGImage }) else { continue }
                rowContext.setAlpha(CGFloat(layer.opacity))
                rowContext.draw(image, in: row.bounds)
            }
            if let mask = row.mask {
                // Blend modes only apply where something is drawn, so the mask goes through an image covering everything.
                let maskContext = context()
                maskContext.translateBy(x: row.frame.minX + mask.frame.minX, y: row.frame.minY + mask.frame.minY)
                mask.render(in: maskContext)
                rowContext.setAlpha(1)
                rowContext.translateBy(x: -row.frame.minX, y: -row.frame.minY)
                rowContext.setBlendMode(.destinationIn)
                rowContext.draw(maskContext.makeImage()!, in: CGRect(origin: .zero, size: size))
            }
            litContext.draw(rowContext.makeImage()!, in: CGRect(origin: .zero, size: size))
        }
        let out = context()
        out.setFillColor(NSColor(white: 0.12, alpha: 1).cgColor)
        out.fill(CGRect(origin: .zero, size: size))
        out.saveGState()
        out.translateBy(x: base.frame.minX - lit.frame.minX, y: base.frame.minY - lit.frame.minY)
        out.setAlpha(CGFloat(base.opacity))
        out.draw(base.contents as! CGImage, in: base.bounds)
        out.restoreGState()
        out.setAlpha(CGFloat(lit.opacity))
        out.draw(litContext.makeImage()!, in: CGRect(origin: .zero, size: size))
        return out.makeImage()!
    }
}
