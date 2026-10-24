import Accelerate
import AppKit
import QuartzCore
import SwiftUI

// MARK: - Look

/// How the line being sung lights up in the Lyrics Window.
enum LyricAnimation: String, Codable, CaseIterable { case sweep, fade, still }
enum LyricColor: String, Codable, CaseIterable { case automatic, artwork, systemAccent, custom }
enum LyricWeight: String, Codable, CaseIterable { case medium, semibold, bold, heavy }
enum LyricAlignment: String, Codable, CaseIterable { case leading, center }
/// Effects that follow the music's sound, on top of the animation style. Manual: each effect at its own settings.
/// Dynamic: Auralis picks how much of each from what it measures, within each effect's maximum.
enum LyricReactiveMode: String, Codable, CaseIterable { case off, manual, dynamic }

/// One reactive effect. `amount` is its strength (Dynamic's maximum); `rate` is its speed (spread for Radiance,
/// recovery for Impact); `sensitivity` is how strongly the sound drives it.
struct LyricEffect: Codable, Equatable {
    var enabled = true
    var amount = 0.5
    var rate = 0.5
    var sensitivity = 0.5
}

struct LyricEffects: Codable, Equatable {
    var jitter = LyricEffect()
    var radiance = LyricEffect(amount: 0.6)
    var wave = LyricEffect(amount: 0.4)
    var impact = LyricEffect()
    var shimmer = LyricEffect(amount: 0.4)
}

/// Reactive effects as a lyric line needs them. `simulated`: driven by `SimulatedAudio` (the settings preview), never
/// by capture.
struct ReactiveLook: Equatable {
    var mode: LyricReactiveMode
    var effects: LyricEffects
    var intensity: Double
    var simulated = false
}

/// Everything a lyric line needs to draw itself, resolved from Settings (and Reduce Motion) once per render.
struct LyricLook: Equatable {
    var size: CGFloat
    var weight: LyricWeight
    var design: FontStyle
    var centered: Bool
    /// `nil` = the label color of the window's appearance.
    var color: NSColor?
    var glow: Double
    var scale: Bool
    var animation: LyricAnimation
    /// Held notes swell a little while their glow follows the voice (word timing with end times only).
    var sustain: Bool
    /// How much a held note enlarges at most: 0.08 = 8%.
    var swell: Double
    /// nil: no reactive effects (off, or Reduce Motion, which keeps only the still glow).
    var reactive: ReactiveLook?
    /// 0...1: how soft the highlight's edge is and how gently lines and words ease in and out. Never moves timing.
    var smoothness: Double

    init(_ s: Settings, artwork: NSColor?, reduceMotion: Bool) {
        size = s.lyricsFontSize
        weight = s.lyricsWeight
        design = s.lyricsFont ?? s.fontStyle
        centered = s.lyricsAlignment == .center
        switch s.lyricsColor {
        case .automatic: color = nil
        case .artwork: color = NSColor(Settings.palette(.artwork, hex: s.lyricsHex, artwork: artwork)[0])
        case .systemAccent: color = SystemAccent.shared.color
        case .custom: color = NSColor(hex: s.lyricsHex)
        }
        // macOS's Reduce Motion, or Auralis's own lyric setting.
        let still = reduceMotion || s.lyricsReduceMotion
        glow = s.lyricsGlow
        scale = s.lyricsScale && !still
        animation = still ? .still : s.lyricsAnimation
        sustain = s.lyricsSustain && !still
        swell = min(max(s.lyricsSwellSize, Settings.lyricsSwellRange.lowerBound), Settings.lyricsSwellRange.upperBound)
        reactive = s.lyricsReactive == .off || still ? nil
            : ReactiveLook(mode: s.lyricsReactive, effects: s.lyricsEffects, intensity: min(max(s.lyricsDynamicIntensity, 0), 1))
        smoothness = min(max(s.lyricsSmoothness, 0), 1)
    }

    var font: NSFont {
        let weights: [LyricWeight: NSFont.Weight] = [.medium: .medium, .semibold: .semibold, .bold: .bold, .heavy: .heavy]
        let font = NSFont.systemFont(ofSize: size, weight: weights[weight] ?? .bold)
        let designs: [FontStyle: NSFontDescriptor.SystemDesign] = [.rounded: .rounded, .serif: .serif, .monospaced: .monospaced]
        guard let design = designs[design], let descriptor = font.fontDescriptor.withDesign(design) else { return font }
        return NSFont(descriptor: descriptor, size: size) ?? font
    }

    /// Room between lines so a swelling word never reaches the next line: the default swell fits the usual spacing.
    var lineSpacing: CGFloat {
        let swelling = sustain ? max(0, swell - 0.08) : 0
        // Jitter, Wave and Impact move letters up to about a quarter of the text size.
        return size * (0.6 + 0.6 * CGFloat(swelling) + (reactive == nil ? 0 : 0.25))
    }
}

// MARK: - Layout

/// A lyric line broken into rows with Core Text, so the highlight knows where every character sits.
final class LyricTextLayout {
    struct Row {
        let line: CTLine
        let range: Range<Int>
        let x: CGFloat
        let width: CGFloat
        /// Distance along the highlight's path (rows laid end to end) where this row starts.
        let start: CGFloat
    }

    let rows: [Row]
    let size: CGSize
    let ascent: CGFloat
    let rowHeight: CGFloat

    init(text: String, font: NSFont, width: CGFloat, centered: Bool) {
        // Drawn in whatever color the context is set to, so one layout serves the dim and bright images.
        let string = NSAttributedString(string: text, attributes: [.font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        ascent = ceil(font.ascender)
        rowHeight = ceil(font.ascender - font.descender + font.leading)
        var rows: [Row] = []
        var index = 0, path: CGFloat = 0
        while index < string.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, index, Double(max(width, 1))))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: index, length: count))
            let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
            rows.append(Row(line: line, range: index..<index + count, x: centered ? max(0, (width - w) / 2) : 0, width: w, start: path))
            path += w
            index += count
        }
        self.rows = rows
        size = CGSize(width: width, height: CGFloat(max(rows.count, 1)) * rowHeight)
    }

    var length: CGFloat { rows.last.map { $0.start + $0.width } ?? 0 }

    /// Where the UTF-16 `index` sits along the highlight's path.
    func offset(_ index: Int) -> CGFloat {
        guard let row = rows.last(where: { $0.range.lowerBound <= index }) else { return 0 }
        let x = CTLineGetOffsetForStringIndex(row.line, index, nil)
        return row.start + min(max(x, 0), row.width)
    }

    private static let cache = NSCache<NSString, LyricTextLayout>()

    static func cached(_ text: String, look: LyricLook, width: CGFloat) -> LyricTextLayout {
        let key = "\(look.size)|\(look.weight)|\(look.design)|\(look.centered)|\(width)|\(text)" as NSString
        if let layout = cache.object(forKey: key) { return layout }
        let layout = LyricTextLayout(text: text, font: look.font, width: width, centered: look.centered)
        cache.setObject(layout, forKey: key)
        return layout
    }
}

// MARK: - Timing

/// When each word is sung, from the lyrics' own word timing.
enum LyricSweep {
    /// Last words without an end stamp hold at most this long, so a gap before the next line isn't one slow word.
    static let lastWordHold: TimeInterval = 1.5

    /// Each word's fill, from its start to its end. An end comes from the lyrics (the word's end stamp), else the next
    /// word's start; the last word without one holds briefly, never past the next line.
    static func notes(_ line: LyricLine, next: TimeInterval?) -> [LyricNote] {
        let words = line.words, text = Array(line.text.utf16)
        return words.indices.map { i in
            let word = words[i]
            var end = word.end ?? (i + 1 < words.count ? words[i + 1].time : word.time + lastWordHold)
            if let next, word.end == nil { end = min(end, max(word.time, next)) }
            let letters = text[min(word.range.lowerBound, text.count)..<min(word.range.upperBound, text.count)].filter { $0 != 32 && $0 != 9 }.count
            return LyricNote(range: word.range, start: word.time, end: max(end, word.time),
                             held: word.end.map { isHeld($0 - word.time, letters: letters) } ?? false)
        }
    }

    /// A note sung longer than its letters need: at least 0.9 s, and 0.15 s a letter for longer words.
    // ponytail: a fixed threshold; Apple-style TTML ends (median syllable ~0.2 s, held ones 1-4 s) fit it well.
    static func isHeld(_ duration: TimeInterval, letters: Int) -> Bool { duration >= max(0.9, Double(letters) * 0.15) }
}

/// One word's highlight: where it sits in the text, when it's sung, and whether it's a held note.
struct LyricNote: Equatable {
    var range: Range<Int>
    var start: TimeInterval
    var end: TimeInterval
    var held: Bool
}

// MARK: - View

/// One lyric line of a `LyricStack`. Drawn once into layer contents; the line being sung gets a bright copy and a
/// blurred glow, revealed by gradient masks that Core Animation moves along each row. The window server plays the
/// sweep, so Auralis does no per-frame work, and nothing else in the window redraws.
final class LyricLineLayerView: NSView {
    /// One row of a line without word timing (or with progressive illumination off): glow under bright text, lit as
    /// a whole. Line timing says when the line starts, not when each word does, so nothing sweeps across it.
    private struct LitRow {
        let layer = CALayer()
        let glow = CALayer()
        let fill = CALayer()
    }

    /// One word of a word-timed line: its own dimmed and bright copies, so a held note can swell without the line
    /// underneath showing through.
    private struct LitWord {
        let layer = CALayer()
        let dim = CALayer()
        /// Glow, fill and the extra glow of the word being sung, revealed by `mask` as the word is sung.
        let bright = CALayer()
        let glow = CALayer()
        let fill = CALayer()
        let boost = CALayer()
        let mask = CAGradientLayer()
        var row = 0
    }

    /// One letter of a line with reactive effects: slices of the row's shared images, so it can move on its own.
    /// `layer` places it, `react` carries its pose, and the word's sweep reaches it through `mask`.
    private struct LitLetter {
        let layer = CALayer()
        let react = CALayer()
        let dim = CALayer()
        let bright = CALayer()
        let fill = CALayer()
        let mask = CAGradientLayer()
    }

    /// The glow under a word (or, without word timing, a row) of a reactive line. Letters move over it; it only
    /// swells with its word and brightens and widens with Radiance. `sheen` is Shimmer's band of extra glow.
    private struct LitHalo {
        let layer = CALayer()
        let glow = CALayer()
        let boost = CALayer()
        let sheen = CALayer()
        let band = CAGradientLayer()
        let mask = CAGradientLayer()
    }

    /// Holds everything, scaled up a little while the line is sung.
    private let content = CALayer()
    /// The line at rest, dimmed.
    private let base = CALayer()
    /// The sung part. Fades in and out as the line starts and ends.
    private let lit = CALayer()
    /// The playback clock: its local time is the song position, so every highlight animation is placed at the
    /// song time it happens and nothing is recomputed per update. Pausing sets its speed to 0; seeking moves its
    /// offset; playback speed is its speed.
    private let stage = CALayer()
    private var rows: [LitRow] = []
    private var words: [LitWord] = []
    private var letters: [LitLetter] = []
    private var halos: [LitHalo] = []
    private var geometry: (letters: [LyricReactor.Letter], words: [LyricReactor.Word], halos: [LyricReactor.Halo]) = ([], [], [])
    private var link: CADisplayLink?
    /// Holding live audio capture open (`LyricAudio.want`).
    private var listening = false
    /// How present the reactive effects are, 0...1: they rise as the line starts and decay to rest after it ends
    /// (enter, react, release), so a line never snaps into motion or stops dead.
    private var presence: Float = 0
    /// The line is being sung: presence heads to 1; otherwise to 0, and the line lets go once it's at rest.
    private var present = false
    /// The song clock to keep posing by while the line releases (it no longer gets playback updates).
    private var releasing: PlaybackSnapshot?
    private var lastStep: CFTimeInterval?
    /// The line finished fading while its letters were still settling: give the bright layers back once they rest.
    private var releasePending = false

    private var line = LyricLine(time: 0, text: "")
    private var next: TimeInterval?
    private var look: LyricLook?
    private var playback: PlaybackSnapshot?

    private var textLayout: LyricTextLayout?
    private var drawn: (key: String, lit: Bool)?
    private var synced: (media: CFTimeInterval, position: TimeInterval, rate: Double, playing: Bool)?

    static let dimmed: Float = 0.32
    private static let still: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
    /// A letter's pose eases back to rest when the line ends; per-frame poses disable actions.
    private static let settle: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]

    static func shown(_ line: LyricLine) -> String { line.text.isEmpty ? "♪" : line.text }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = false
        content.addSublayer(base)
        content.addSublayer(lit)
        lit.addSublayer(stage)
        layer?.addSublayer(content)
        base.opacity = Self.dimmed
        lit.opacity = 0
        for layer in [content, base, lit, stage] { layer.actions = Self.still }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopReacting(animated: false) }
    }

    func update(line: LyricLine, next: TimeInterval?, look: LyricLook, playback: PlaybackSnapshot?) {
        // Lines that aren't being sung are handed the same values on every playback update: nothing to do.
        guard line != self.line || next != self.next || look != self.look || playback != self.playback else { return }
        let ended = playback == nil && line == self.line && look == self.look ? self.playback : nil
        self.line = line
        self.next = next
        self.look = look
        self.playback = playback
        refresh(ended: ended)
    }

    override func layout() {
        super.layout()
        refresh()
    }

    /// Draws the highlight now, while nothing is moving, so the line lights on cue without that work.
    func prepare() {
        guard playback == nil, look != nil, bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        draw(lit: true)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        drawn = nil
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        drawn = nil
        refresh()
    }

    /// Room around the text for the glow.
    private var pad: CGFloat { ceil((look?.size ?? 17) * 0.7) }
    /// The soft leading edge of the highlight.
    private var edge: CGFloat { ceil((look?.size ?? 17) * CGFloat(0.35 + 0.9 * (look?.smoothness ?? 0.5))) }
    /// Easing scaled by smoothness: `base` seconds at the default, from about half to one and a half times that.
    private func ease(_ base: Double) -> Double { base * (0.5 + (look?.smoothness ?? 0.5)) }

    /// Word timing and the Sweep style: the highlight crosses each word as it's sung.
    private var sweeping: Bool {
        look?.animation == .sweep && line.hasWordTiming && !line.text.isEmpty
    }

    /// Word by word (and held notes) when sweeping without reactive effects; otherwise by row (or by letter).
    private var byWord: Bool { sweeping && look?.reactive == nil }

    /// Reactive effects: by letter, whatever the timing.
    private var reactive: Bool { look?.reactive != nil && !line.text.isEmpty }

    private func refresh(ended: PlaybackSnapshot? = nil) {
        guard let look, bounds.width > 0 else { return }
        textLayout = LyricTextLayout.cached(Self.shown(line), look: look, width: bounds.width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.anchorPoint = CGPoint(x: look.centered ? 0.5 : 0, y: 0.5)
        content.frame = bounds
        base.frame = CGRect(origin: .zero, size: textLayout!.size)
        lit.frame = CGRect(x: -pad, y: -pad, width: bounds.width + pad * 2, height: textLayout!.size.height + pad * 2)
        stage.frame = lit.bounds
        draw(lit: playback != nil || drawn?.lit == true)
        CATransaction.commit()
        if let playback { activate(playback) } else { deactivate(from: ended) }
    }

    // MARK: Drawing

    /// Renders the line's images and builds its highlight, only when what they show changed. The bright layers wait
    /// until the line is first sung, and are given back once it fades out.
    private func draw(lit wantLit: Bool) {
        guard let look, let layout = textLayout else { return }
        let key = "\(line)|\(next ?? -1)|\(layout.size)|\(look)|\(effectiveAppearance.name.rawValue)|\(window?.backingScaleFactor ?? 2)"
        if drawn?.key == key && (drawn?.lit == true || !wantLit) { return }
        let scale = window?.backingScaleFactor ?? 2
        var label = NSColor.labelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { label = NSColor.labelColor.withAlphaComponent(1).cgColor }
        base.contents = image(layout, rows: layout.rows.indices, margin: 0, color: label, scale: scale)
        base.contentsScale = scale
        release()
        if wantLit {
            let bright = look.color?.cgColor ?? label
            if reactive {
                buildLetters(layout, dim: label, bright: bright, scale: scale)
            } else if byWord {
                buildWords(layout, dim: label, bright: bright, scale: scale)
            } else {
                buildRows(layout, bright: bright, scale: scale)
            }
            synced = nil
        }
        drawn = (key, wantLit)
    }

    private func release() {
        stage.sublayers?.forEach { $0.removeFromSuperlayer() }
        rows = []
        words = []
        letters = []
        halos = []
        geometry = ([], [], [])
    }

    /// `rows` of the line in `color`, with `margin` around them, optionally only the stretch `clip` of a single row
    /// (one word), drawn at the image's left margin.
    private func image(_ layout: LyricTextLayout, rows: Range<Int>, margin pad: CGFloat, color: CGColor, scale: CGFloat,
                       clip: ClosedRange<CGFloat>? = nil) -> CGImage? {
        let height = CGFloat(rows.count) * layout.rowHeight
        let width = clip.map { $0.upperBound - $0.lowerBound } ?? layout.size.width
        let size = CGSize(width: width + pad * 2, height: height + pad * 2)
        guard let context = CGContext(data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(color)
        if clip != nil { context.clip(to: CGRect(x: pad, y: 0, width: width, height: size.height)) }
        for i in rows {
            let row = layout.rows[i]
            // Core Text draws from the baseline, y up; rows run down from the top.
            let x = clip.map { pad - $0.lowerBound } ?? pad + row.x
            context.textPosition = CGPoint(x: x, y: pad + height - CGFloat(i - rows.lowerBound) * layout.rowHeight - layout.ascent)
            CTLineDraw(row.line, context)
        }
        return context.makeImage()
    }

    private func blurred(_ image: CGImage, radius: CGFloat) -> CGImage? { Self.blur(image, sigma: radius) }

    /// A Gaussian blur of `sigma` pixels, approximated by three box passes on the CPU, edges extended. Core Image did
    /// this on the GPU, but a round trip per word made lighting a line stall the main thread for tens of milliseconds.
    /// A glow this soft loses nothing blurred at a lower resolution, so a wide one is shrunk first (a quarter of the
    /// pixels per halving) and comes back at its own size: the layer showing it stretches it on the GPU.
    static func blur(_ image: CGImage, sigma: CGFloat) -> CGImage? {
        guard let format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)),
              var source = try? vImage_Buffer(cgImage: image, format: format) else { return nil }
        defer { source.free() }
        let shrink = sigma >= 24 ? 4 : sigma >= 10 ? 2 : 1
        let width = max(1, Int(source.width) / shrink), height = max(1, Int(source.height) / shrink)
        guard var a = try? vImage_Buffer(width: width, height: height, bitsPerPixel: 32),
              var b = try? vImage_Buffer(width: width, height: height, bitsPerPixel: 32) else { return nil }
        defer { a.free(); b.free() }
        if shrink > 1 {
            vImageScale_ARGB8888(&source, &a, nil, vImage_Flags(kvImageNoFlags))
        } else {
            vImageCopyBuffer(&source, &a, 4, vImage_Flags(kvImageNoFlags))
        }
        // The box width whose three passes match the Gaussian's spread; odd, so it stays centered.
        let s = sigma / CGFloat(shrink)
        let box = UInt32(max(1, Int((sqrt(4 * s * s + 1)).rounded())) | 1)
        let flags = vImage_Flags(kvImageEdgeExtend)
        vImageBoxConvolve_ARGB8888(&a, &b, nil, 0, 0, box, box, nil, flags)
        vImageBoxConvolve_ARGB8888(&b, &a, nil, 0, 0, box, box, nil, flags)
        vImageBoxConvolve_ARGB8888(&a, &b, nil, 0, 0, box, box, nil, flags)
        return try? b.createCGImage(format: format)
    }

    private func glowImage(_ image: CGImage?, scale: CGFloat) -> CGImage? {
        guard let look, look.glow > 0 else { return nil }
        return image.flatMap { blurred($0, radius: look.size * 0.32 * scale) }
    }

    /// A horizontal gradient: opaque for `width` plus the glow's room, then fading to clear across `edge`.
    private func gradient(_ mask: CAGradientLayer, width: CGFloat, height: CGFloat) {
        mask.actions = Self.still
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        let total = width + pad * 2 + edge
        mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        mask.locations = [0, NSNumber(value: Double((width + pad * 2) / total)), 1]
        mask.frame = CGRect(x: 0, y: 0, width: total, height: height)
    }

    /// The mask's center when the highlight has reached `reach` (0...width) into text starting at `x`. The soft edge
    /// starts just before the text and ends past it, so the first and last letters light fully, glow included.
    private func maskX(_ reach: CGFloat, x: CGFloat, width: CGFloat) -> CGFloat {
        let share = width > 0 ? reach / width : 0
        let lead = pad + x - edge + share * (width + pad + edge)
        return lead - (width + pad * 2) + (width + pad * 2 + edge) / 2
    }

    /// An animation placed on the stage clock at song time `start`.
    private func timed<A: CAAnimation>(_ animation: A, at start: TimeInterval, duration: TimeInterval) -> A {
        animation.beginTime = max(start, 0.0001) // 0 would mean "now"
        animation.duration = max(duration, 0.01)
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        return animation
    }

    // MARK: By row

    private func buildRows(_ layout: LyricTextLayout, bright: CGColor, scale: CGFloat) {
        guard let look else { return }
        rows = layout.rows.indices.map { i in
            let row = LitRow()
            for layer in [row.layer, row.glow, row.fill] { layer.actions = Self.still }
            // Row i's band, plus the glow's room above and below.
            row.layer.frame = CGRect(x: 0, y: layout.size.height - CGFloat(i + 1) * layout.rowHeight, width: stage.bounds.width,
                                     height: layout.rowHeight + pad * 2)
            let fill = image(layout, rows: i..<i + 1, margin: pad, color: bright, scale: scale)
            row.fill.contents = fill
            row.glow.contents = glowImage(fill, scale: scale)
            row.glow.opacity = Float(min(1, look.glow * 1.25))
            for layer in [row.glow, row.fill] {
                layer.frame = row.layer.bounds
                layer.contentsScale = scale
                row.layer.addSublayer(layer)
            }
            stage.addSublayer(row.layer)
            return row
        }
    }

    // MARK: By word

    private func buildWords(_ layout: LyricTextLayout, dim: CGColor, bright: CGColor, scale: CGFloat) {
        guard let look else { return }
        let text = Array(line.text.utf16)
        words = LyricSweep.notes(line, next: next).compactMap { note in
            guard let r = layout.rows.lastIndex(where: { $0.range.lowerBound <= note.range.lowerBound }) else { return nil }
            let row = layout.rows[r]
            // The word's letters, without the space after it.
            var upper = min(note.range.upperBound, text.count)
            while upper > note.range.lowerBound, text[upper - 1] == 32 || text[upper - 1] == 9 { upper -= 1 }
            let from = min(max(CTLineGetOffsetForStringIndex(row.line, note.range.lowerBound, nil), 0), row.width)
            let to = min(max(CTLineGetOffsetForStringIndex(row.line, upper, nil), from), row.width)
            var word = LitWord()
            word.row = r
            for layer in [word.layer, word.dim, word.bright, word.glow, word.fill, word.boost] { layer.actions = Self.still }
            word.layer.frame = CGRect(x: row.x + from, y: layout.size.height - CGFloat(r + 1) * layout.rowHeight,
                                      width: to - from + pad * 2, height: layout.rowHeight + pad * 2)
            // Swells from the middle of the letters, a little below center so it rises off the baseline.
            word.layer.anchorPoint = CGPoint(x: 0.5, y: 0.45)
            word.layer.position = CGPoint(x: word.layer.frame.midX, y: word.layer.frame.minY + word.layer.frame.height * 0.45)
            let clip = from...to
            let fill = image(layout, rows: r..<r + 1, margin: pad, color: bright, scale: scale, clip: clip)
            let glow = glowImage(fill, scale: scale)
            word.dim.contents = image(layout, rows: r..<r + 1, margin: pad, color: dim, scale: scale, clip: clip)
            word.dim.opacity = Self.dimmed
            word.fill.contents = fill
            word.glow.contents = glow
            word.glow.opacity = Float(min(1, look.glow * 1.25))
            word.boost.contents = glow
            for layer in [word.dim, word.bright, word.glow, word.fill, word.boost] {
                layer.frame = word.layer.bounds
                layer.contentsScale = scale
            }
            for layer in [word.glow, word.boost, word.fill] { word.bright.addSublayer(layer) }
            for layer in [word.dim, word.bright] { word.layer.addSublayer(layer) }
            gradient(word.mask, width: to - from, height: word.layer.bounds.height)
            word.bright.mask = word.mask
            let sweep = timed(CABasicAnimation(keyPath: "position.x"), at: note.start, duration: note.end - note.start)
            sweep.fromValue = maskX(0, x: 0, width: to - from)
            sweep.toValue = maskX(to - from, x: 0, width: to - from)
            word.mask.position.x = maskX(0, x: 0, width: to - from)
            word.mask.add(sweep, forKey: "sweep")
            word.boost.opacity = 0
            emphasize(word, note)
            stage.addSublayer(word.layer)
            return word
        }
        makeRoom(notes: LyricSweep.notes(line, next: next))
    }

    /// How a held note swells: its peak scale and keyframe times over `span` seconds from its start, or nil.
    private func swell(_ note: LyricNote) -> (grow: CGFloat, keyTimes: [NSNumber], span: TimeInterval)? {
        guard let look, note.held, look.sustain, look.swell > 0 else { return nil }
        let duration = max(note.end - note.start, 0.01)
        // Longer notes swell further, up to Swell Size. At the default 8% this is the original swell.
        let grow = 1 + look.swell * min(1, (0.03 + 0.012 * duration) / 0.08)
        // Grows over most of the note, stays there to its end, then settles back.
        let span = duration + ease(0.4 + look.swell)
        return (grow, [0, NSNumber(value: duration * 0.7 / span), NSNumber(value: duration / span), 1], span)
    }

    /// The rest of a held note's row moves aside while it swells, so it never covers its neighbors: rightward from a
    /// leading-aligned word, both ways from a centered one. Additive, on the same clock as the swell.
    private func makeRoom(notes: [LyricNote]) {
        guard let look, words.count == notes.count else { return }
        let anchor: CGFloat = look.centered ? 0.5 : 0
        for (i, note) in notes.enumerated() {
            guard let swell = swell(note) else { continue }
            let width = words[i].layer.bounds.width - pad * 2, extra = (swell.grow - 1) * width
            for (j, word) in words.enumerated() where word.row == words[i].row {
                let shift = j == i ? extra * (0.5 - anchor) : j < i ? -extra * anchor : extra * (1 - anchor)
                guard abs(shift) > 0.01 else { continue }
                let room = timed(CAKeyframeAnimation(keyPath: "position.x"), at: note.start, duration: swell.span)
                room.isAdditive = true
                room.values = [0, shift, shift, 0]
                room.keyTimes = swell.keyTimes
                room.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut)]
                word.layer.add(room, forKey: "room-\(i)")
            }
        }
    }

    /// The word being sung glows a little brighter from its start to its end, then lets go. A held note (one the
    /// lyrics give a long end time) also swells and lifts slightly for as long as it's held, and settles once the
    /// voice leaves it. The fill itself is the sweep: it crosses the word over exactly the word's duration, so a
    /// stretched "gooooo" fills slowly instead of pulsing.
    private func emphasize(_ word: LitWord, _ note: LyricNote) {
        guard let look else { return }
        let duration = max(note.end - note.start, 0.01), settle = ease(0.4)
        let total = duration + settle
        let held = note.held && look.sustain
        if look.glow > 0 {
            let rise = min(ease(0.12), duration / 3)
            let peak = held ? min(1, look.glow * 1.4) : min(0.6, look.glow * 0.8)
            let glow = timed(CAKeyframeAnimation(keyPath: "opacity"), at: note.start, duration: total)
            glow.values = [0, peak, peak, 0]
            glow.keyTimes = [0, NSNumber(value: rise / total), NSNumber(value: duration / total), 1]
            word.boost.add(glow, forKey: "current")
        }
        guard held, let shape = swell(note) else { return }
        var raised = CATransform3DMakeTranslation(0, look.size * 0.07 * min(1, look.swell / 0.08), 0)
        raised = CATransform3DScale(raised, shape.grow, shape.grow, 1)
        let swell = timed(CAKeyframeAnimation(keyPath: "transform"), at: note.start, duration: shape.span)
        swell.values = [CATransform3DIdentity, raised, raised, CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
        swell.keyTimes = shape.keyTimes
        swell.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut)]
        word.layer.add(swell, forKey: "hold")
        // Over its neighbors, not under them.
        word.layer.zPosition = 1
    }

    // MARK: By letter (reactive effects)

    private var restingGlow: Float { Float(look.map { $0.glow > 0 ? min(1, $0.glow * 1.25) : 0 } ?? 0) }

    /// Each row is drawn once (dim and bright); every letter shows its slice of those images through `contentsRect`,
    /// so splitting a line into letters costs layers, not drawing. Spaces ride with the letter before them, and a
    /// row's first and last letters take its margins, so the slices tile the row exactly. Glow is drawn per word as
    /// in Sweep (per row without word timing), under the letters.
    private func buildLetters(_ layout: LyricTextLayout, dim: CGColor, bright: CGColor, scale: CGFloat) {
        guard let look, let reactive = look.reactive else { return }
        let text = line.text as NSString, units = Array(line.text.utf16)
        func isSpace(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 }
        let notes = sweeping ? LyricSweep.notes(line, next: next) : []
        let imageWidth = layout.size.width + pad * 2
        let glows = look.glow > 0 || reactive.effects.radiance.enabled || reactive.effects.shimmer.enabled
        func top(_ r: Int) -> CGFloat { layout.size.height - CGFloat(r + 1) * layout.rowHeight }
        func offset(_ row: LyricTextLayout.Row, _ index: Int) -> CGFloat { min(max(CTLineGetOffsetForStringIndex(row.line, index, nil), 0), row.width) }
        func x(_ row: LyricTextLayout.Row, _ index: Int) -> CGFloat { pad + row.x + offset(row, index) }
        // Each timed word's row and letters' extent.
        let spans: [(row: Int, from: CGFloat, to: CGFloat)] = notes.map { note in
            let r = layout.rows.lastIndex(where: { $0.range.lowerBound <= note.range.lowerBound }) ?? 0
            var upper = min(note.range.upperBound, units.count)
            while upper > note.range.lowerBound, isSpace(units[upper - 1]) { upper -= 1 }
            let from = offset(layout.rows[r], note.range.lowerBound)
            return (r, from, max(from, offset(layout.rows[r], upper)))
        }
        let wordGeometry = zip(notes, spans).map { note, span in
            LyricReactor.Word(start: note.start, end: note.end, held: note.held, row: span.row,
                              left: pad + layout.rows[span.row].x + span.from, right: pad + layout.rows[span.row].x + span.to)
        }
        var letterGeometry: [LyricReactor.Letter] = [], haloGeometry: [LyricReactor.Halo] = []

        func halo(frame: CGRect, glow: CGImage?, word: Int?, row: Int) {
            let halo = LitHalo()
            for layer in [halo.layer, halo.glow, halo.boost, halo.sheen] { layer.actions = Self.still }
            halo.layer.actions = Self.settle
            halo.band.actions = Self.still
            halo.layer.frame = frame
            for layer in [halo.glow, halo.boost, halo.sheen] {
                layer.contents = glow
                layer.contentsScale = scale
                layer.frame = halo.layer.bounds
                halo.layer.addSublayer(layer)
            }
            halo.glow.opacity = restingGlow
            halo.boost.opacity = 0
            halo.sheen.opacity = 0
            // Shimmer's band: clear, lit, clear.
            let band = look.size * 2.5
            halo.band.startPoint = CGPoint(x: 0, y: 0.5)
            halo.band.endPoint = CGPoint(x: 1, y: 0.5)
            halo.band.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
            halo.band.frame = CGRect(x: -band * 4, y: 0, width: band * 2, height: frame.height)
            halo.sheen.mask = halo.band
            let ax = word.map { wordGeometry[$0].left + (wordGeometry[$0].right - wordGeometry[$0].left) * (look.centered ? 0.5 : 0) } ?? frame.midX
            // Swells from its word's anchor, like the word's letters.
            halo.layer.anchorPoint = CGPoint(x: (ax - frame.minX) / frame.width, y: 0.5)
            halo.layer.frame = frame
            if let word {
                let note = notes[word], width = spans[word].to - spans[word].from
                gradient(halo.mask, width: width, height: frame.height)
                halo.mask.position.x = maskX(0, x: 0, width: width)
                let sweep = timed(CABasicAnimation(keyPath: "position.x"), at: note.start, duration: note.end - note.start)
                sweep.fromValue = maskX(0, x: 0, width: width)
                sweep.toValue = maskX(width, x: 0, width: width)
                halo.mask.add(sweep, forKey: "sweep")
                halo.layer.mask = halo.mask
                if look.glow > 0 {
                    let duration = max(note.end - note.start, 0.01), total = duration + ease(0.4)
                    let peak = note.held && look.sustain ? min(1, look.glow * 1.4) : min(0.6, look.glow * 0.8)
                    let current = timed(CAKeyframeAnimation(keyPath: "opacity"), at: note.start, duration: total)
                    current.values = [0, peak, peak, 0]
                    current.keyTimes = [0, NSNumber(value: min(ease(0.12), duration / 3) / total), NSNumber(value: duration / total), 1]
                    halo.boost.add(current, forKey: "current")
                }
            }
            stage.addSublayer(halo.layer)
            halos.append(halo)
            haloGeometry.append(LyricReactor.Halo(row: row, left: frame.minX, anchor: ax, word: word))
        }

        var rowImages: [(dim: CGImage?, fill: CGImage?)] = []
        for (r, _) in layout.rows.enumerated() {
            let fill = image(layout, rows: r..<r + 1, margin: pad, color: bright, scale: scale)
            rowImages.append((image(layout, rows: r..<r + 1, margin: pad, color: dim, scale: scale), fill))
            guard glows else { continue }
            if notes.isEmpty {
                halo(frame: CGRect(x: 0, y: top(r), width: imageWidth, height: layout.rowHeight + pad * 2),
                     glow: fill.flatMap { blurred($0, radius: look.size * 0.32 * scale) }, word: nil, row: r)
            }
        }
        if glows {
            for (w, span) in spans.enumerated() {
                let row = layout.rows[span.row]
                let fill = image(layout, rows: span.row..<span.row + 1, margin: pad, color: bright, scale: scale, clip: span.from...span.to)
                halo(frame: CGRect(x: row.x + span.from, y: top(span.row), width: span.to - span.from + pad * 2, height: layout.rowHeight + pad * 2),
                     glow: fill.flatMap { blurred($0, radius: look.size * 0.32 * scale) }, word: w, row: span.row)
            }
        }

        for (r, row) in layout.rows.enumerated() {
            // Letters (composed characters), each with the spaces after it.
            var starts: [Int] = []
            var i = row.range.lowerBound
            while i < row.range.upperBound {
                let range = text.rangeOfComposedCharacterSequence(at: i)
                if !isSpace(units[i]) || starts.isEmpty { starts.append(range.location) }
                i = max(i + 1, range.location + range.length)
            }
            for (k, start) in starts.enumerated() {
                let end = k + 1 < starts.count ? starts[k + 1] : row.range.upperBound
                let u0 = k == 0 ? 0 : x(row, start), u1 = k == starts.count - 1 ? imageWidth : x(row, end)
                guard u1 > u0 else { continue }
                var ink = end
                while ink > start, isSpace(units[ink - 1]) { ink -= 1 }
                let word = notes.firstIndex { $0.range.contains(start) }
                let center = (x(row, start) + x(row, ink)) / 2
                letterGeometry.append(LyricReactor.Letter(center: CGPoint(x: center, y: top(r) + pad + layout.rowHeight / 2), row: r, word: word))
                let letter = LitLetter()
                for layer in [letter.layer, letter.dim, letter.bright, letter.fill] { layer.actions = Self.still }
                letter.react.actions = Self.settle
                letter.layer.frame = CGRect(x: u0, y: top(r), width: u1 - u0, height: layout.rowHeight + pad * 2)
                let slice = CGRect(x: u0 / imageWidth, y: 0, width: (u1 - u0) / imageWidth, height: 1)
                for (layer, contents) in [(letter.dim, rowImages[r].dim), (letter.fill, rowImages[r].fill)] {
                    layer.contents = contents
                    layer.contentsRect = slice
                    layer.contentsScale = scale
                    layer.frame = letter.layer.bounds
                }
                // Poses turn and scale about the letter's own ink, not its slice (a row's last slice runs to the edge).
                letter.react.anchorPoint = CGPoint(x: (center - u0) / (u1 - u0), y: 0.5)
                for layer in [letter.react, letter.bright] { layer.frame = letter.layer.bounds }
                letter.dim.opacity = Self.dimmed
                letter.bright.addSublayer(letter.fill)
                for layer in [letter.dim, letter.bright] { letter.react.addSublayer(layer) }
                letter.layer.addSublayer(letter.react)
                if let word {
                    // The word's sweep, seen through this letter: the same gradient and timing, shifted to the letter.
                    let note = notes[word], w = wordGeometry[word], width = w.right - w.left
                    let shift = (w.left - pad) - u0
                    gradient(letter.mask, width: width, height: letter.layer.bounds.height)
                    letter.mask.position.x = maskX(0, x: 0, width: width) + shift
                    let sweep = timed(CABasicAnimation(keyPath: "position.x"), at: note.start, duration: note.end - note.start)
                    sweep.fromValue = maskX(0, x: 0, width: width) + shift
                    sweep.toValue = maskX(width, x: 0, width: width) + shift
                    letter.mask.add(sweep, forKey: "sweep")
                    letter.bright.mask = letter.mask
                }
                stage.addSublayer(letter.layer)
                letters.append(letter)
            }
        }
        geometry = (letterGeometry, wordGeometry, haloGeometry)
    }

    private func startReacting(_ playback: PlaybackSnapshot) {
        guard let reactive = look?.reactive, window != nil, !letters.isEmpty else { return }
        present = true
        releasing = nil
        releasePending = false
        // Live audio only for real playback that's playing; the preview's audio is simulated.
        let bundle = reactive.simulated || !playback.isPlaying ? nil : playback.appBundleID
        if let bundle {
            LyricAudio.shared.want(self, bundleID: bundle, app: playback.appName)
            listening = true
        } else if listening {
            LyricAudio.shared.release(self)
            listening = false
        }
        if let link {
            link.isPaused = false
        } else {
            let link = displayLink(target: self, selector: #selector(step))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    /// The line has ended: its effects ease to rest at the song's pace (the link keeps posing them, scaled down by
    /// presence) while the next line starts on its own timing. Without motion to settle, it stops at once.
    private func leave(_ playback: PlaybackSnapshot?, animated: Bool) {
        present = false
        guard animated, link != nil, presence > 0.01, let playback, !letters.isEmpty else { return stopReacting(animated: animated) }
        releasing = playback
        link?.isPaused = false
    }

    private func stopReacting(animated: Bool) {
        link?.invalidate()
        link = nil
        present = false
        presence = 0
        releasing = nil
        lastStep = nil
        if listening {
            LyricAudio.shared.release(self)
            listening = false
        }
        guard !letters.isEmpty else { return }
        // Letters ease back to rest as the line fades.
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(ease(0.4))
        for letter in letters {
            letter.react.transform = CATransform3DIdentity
            letter.layer.zPosition = 0
        }
        for halo in halos {
            halo.layer.transform = CATransform3DIdentity
            halo.glow.opacity = restingGlow
            halo.sheen.opacity = 0
        }
        CATransaction.commit()
    }

    /// One frame: the audio heard now (live or simulated), smoothed into effect levels, posed onto every letter.
    /// Lyric timing never comes from audio: the song position places the swell, the waves and the sweep.
    @objc private func step(_ link: CADisplayLink) {
        guard look?.reactive != nil, let playback = playback ?? releasing else { return stopReacting(animated: false) }
        let started = CACurrentMediaTime()
        // Presence follows the line: a quick rise as it starts, a longer release after it ends.
        let host = link.targetTimestamp, dt = min(max(host - (lastStep ?? host), 0), 0.1)
        lastStep = host
        let target: Float = present ? 1 : 0
        presence += (target - presence) * Float(1 - exp(-dt / (present ? ease(0.18) : ease(0.22))))
        let levels = react(song: (playback.position() ?? 0) + LyricLine.lead, host: host, presence: presence)
        LyricAudio.shared.posed(in: CACurrentMediaTime() - started)
        if !present && presence < 0.04 {
            // All but at rest (a fraction of a point): eased the rest of the way, and the bright layers go if the
            // line has already faded out.
            stopReacting(animated: true)
            if releasePending, self.playback == nil, let drawn {
                releasePending = false
                release()
                self.drawn = (drawn.key, false)
            }
            return
        }
        // Paused and at rest: nothing moves until playback resumes (activate unpauses).
        if present && !playback.isPlaying && levels.settled { link.isPaused = true }
    }

    /// Poses every letter for song time `song`, with the audio heard at host time `host`.
    /// `presence` scales the effects (not the timing): 1 while sung, rising as the line enters and decaying as it leaves.
    /// The levels come from one mixer per audio feed, shared by every line and display, so an entering and a leaving
    /// line react to the same moment of the music.
    @discardableResult
    func react(song: TimeInterval, host: CFTimeInterval, mixer: ReactiveMixer? = nil, presence: Float = 1) -> ReactiveLevels {
        guard let look, let reactive = look.reactive else { return ReactiveLevels() }
        let features = reactive.simulated ? SimulatedAudio.features(song: song, host: host) : LyricAudio.shared.features(at: host)
        let mixer = mixer ?? (reactive.simulated ? ReactiveMixer.simulated : ReactiveMixer.live)
        let levels = mixer.update(LyricReactor.target(features, reactive, at: host), at: host)
        let shown = levels.scaled(presence)
        let vocal = features == nil ? nil : shown.vocal
        apply(LyricReactor.poses(geometry.letters, words: geometry.words, look: look, levels: shown, song: song, vocal: vocal),
              LyricReactor.halos(geometry.halos, words: geometry.words, look: look, levels: shown, song: song, vocal: vocal, lineWidth: bounds.width))
        return levels
    }

    private func apply(_ poses: [LyricReactor.Pose], _ glows: [LyricReactor.HaloPose]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (letter, pose) in zip(letters, poses) {
            letter.react.transform = pose.transform
            letter.layer.zPosition = pose.raised ? 1 : 0
        }
        for (halo, pose) in zip(halos, glows) {
            halo.layer.transform = pose.transform
            halo.glow.opacity = pose.glow
            halo.sheen.opacity = pose.sheen
            halo.band.position.x = pose.sheenAt - halo.layer.frame.minX
        }
        CATransaction.commit()
    }

    // MARK: Playback

    private func activate(_ playback: PlaybackSnapshot) {
        guard let look else { return }
        // By word (or letter), each carries its own dimmed copy, so the line's base steps aside; by row, the bright
        // rows fade in over it.
        let ownCopies = byWord || reactive
        let animated = look.animation != .still && !sweeping
        setLit(1, base: ownCopies ? 0 : Self.dimmed, scale: look.scale ? 1.04 : 1, animated: animated)
        sync(playback)
        if reactive { startReacting(playback) }
    }

    private func deactivate(from playback: PlaybackSnapshot? = nil) {
        guard let look else { return }
        // The highlight fades back into the dimmed line, the line settles to its normal size, and its reactive
        // motion decays to rest meanwhile (release) instead of stopping dead.
        setLit(0, base: Self.dimmed, scale: 1, animated: look.animation != .still)
        leave(playback, animated: look.animation != .still)
        synced = nil
    }

    private func setLit(_ opacity: Float, base baseOpacity: Float, scale: CGFloat, animated: Bool) {
        guard lit.opacity != opacity || base.opacity != baseOpacity || content.transform.m11 != scale else { return }
        if opacity > 0 && lit.opacity == 0 { LyricMotionProbe.watch(self) }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(opacity > 0 ? ease(0.3) : ease(0.5))
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        if opacity == 0 {
            // Once faded out, a line no longer sung gives back its bright layers; they're rebuilt if it returns.
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.playback == nil, let drawn = self.drawn else { return }
                guard self.link == nil else { self.releasePending = true; return } // Still settling: once at rest.
                self.release()
                self.drawn = (drawn.key, false)
            }
        }
        // Fading out by word, the base fades in as the words fade, so the line never dips.
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = base.opacity
        if animated && base.opacity != baseOpacity { base.add(fade, forKey: "opacity") }
        lit.opacity = opacity
        base.opacity = baseOpacity
        content.transform = CATransform3DMakeScale(scale, scale, 1)
        CATransaction.commit()
    }

    /// Points the stage clock at the playback position. Re-run on every playback update, but a clock already on time
    /// is left alone: only seeks, pauses, speed changes and real drift move it.
    private func sync(_ playback: PlaybackSnapshot) {
        let now = CACurrentMediaTime()
        let position = (playback.position() ?? 0) + LyricLine.lead
        if let synced, synced.playing == playback.isPlaying, synced.rate == playback.rate {
            let expected = synced.position + (synced.playing ? (now - synced.media) * synced.rate : 0)
            if abs(expected - position) < 0.12 { return }
        }
        synced = (now, position, playback.rate, playback.isPlaying)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.beginTime = lit.convertTime(now, from: nil)
        stage.timeOffset = position
        stage.speed = playback.isPlaying ? Float(playback.rate) : 0
        CATransaction.commit()
    }
}

// MARK: - Stack

/// Timed lines as one stack that glides so the line being sung sits at the middle: the Lyrics Window, Edge Lyrics and
/// Unified Player all scroll with it. The glide is Core Animation's, played by the window server at the display's own
/// refresh rate, so it stays smooth whatever the main thread is doing (lighting the new line, reactive effects).
struct LyricStack: View {
    let lines: [LyricLine]
    let current: Int?
    let playback: PlaybackSnapshot
    let look: LyricLook
    var inset: CGFloat = 16
    var alone = false
    var fit = false

    /// How far past the stack's frame the glow, a growing line and a swelling word may reach before they've faded out.
    /// The text still wraps inside the frame; only the light and growth around it spill over, then fade to nothing,
    /// instead of stopping at the frame's edge. Lines can't be clicked, so the spill never gets in a control's way.
    static func bleed(_ look: LyricLook) -> CGFloat {
        // The glow's blur is about a third of the text size and fades out over twice that; a held note swells by up
        // to `swell`; Jitter, Wave and Impact move letters by about a quarter of the size.
        (look.size * (0.7 + (look.sustain ? CGFloat(look.swell) : 0) + (look.reactive == nil ? 0 : 0.25))).rounded()
    }

    var body: some View {
        let bleed = Self.bleed(look)
        LyricStackLines(lines: lines, current: current, playback: playback, look: look, inset: inset + bleed, alone: alone, fit: fit)
            .mask {
                GeometryReader { proxy in
                    let h = max(proxy.size.height, 1), w = max(proxy.size.width, 1)
                    let band = alone ? 0 : min(0.12, max(0, (h - look.size * 3) / 2) / h)
                    let side = min(0.45, bleed / w)
                    // Lines fade out at the top and bottom instead of being cut off, short of where the sung line sits;
                    // at the sides, the spill fades out across the bleed.
                    LinearGradient(stops: [.init(color: band > 0 ? .clear : .black, location: 0), .init(color: .black, location: band),
                                           .init(color: .black, location: 1 - band), .init(color: band > 0 ? .clear : .black, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: side),
                                                     .init(color: .black, location: 1 - side), .init(color: .clear, location: 1)],
                                             startPoint: .leading, endPoint: .trailing))
                }
            }
            .padding(.horizontal, -bleed)
    }
}

private struct LyricStackLines: NSViewRepresentable {
    let lines: [LyricLine]
    let current: Int?
    let playback: PlaybackSnapshot
    let look: LyricLook
    /// Room beside the lines for the glow and the sung line's growth.
    var inset: CGFloat = 16
    /// Only the line being sung shows; the others fade away as they leave (Edge Lyrics with other lines off).
    var alone = false
    /// A line too tall for the view is set smaller (Edge Lyrics).
    var fit = false

    func makeNSView(context: Context) -> LyricStackView { LyricStackView() }

    func updateNSView(_ view: LyricStackView, context: Context) {
        view.update(LyricStackView.Content(lines: lines, look: look, inset: inset, alone: alone, fit: fit), current: current, playback: playback)
    }
}

final class LyricStackView: NSView {
    struct Content: Equatable {
        var lines: [LyricLine]
        var look: LyricLook
        var inset: CGFloat
        var alone: Bool
        var fit: Bool
    }

    private(set) var content = Content(lines: [], look: LyricLook(Settings(), artwork: nil, reduceMotion: false), inset: 0, alone: false, fit: false)
    private var current: Int?
    private var playback: PlaybackSnapshot?
    /// Each line's top, height and text size, for `measured`'s content and size.
    private var tops: [CGFloat] = []
    private var heights: [CGFloat] = []
    private var sizes: [CGFloat] = []
    private var measured: (content: Content, size: CGSize)?
    /// Only lines on screen (or about to be) have views. Keyed by line index, so a line keeps its view as it moves.
    private(set) var views: [Int: LyricLineLayerView] = [:]
    /// The stack's resting offset: where the glide is headed.
    private(set) var offset: CGFloat = 0
    private var glides = 0

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        place(animated: false)
    }

    func update(_ content: Content, current: Int?, playback: PlaybackSnapshot) {
        let previous = self.current, sameLines = content.lines == self.content.lines
        self.content = content
        self.current = current
        self.playback = playback
        // One line on: glide. A seek, a jump back, new lyrics: straight there, never through unrelated lines.
        let next = (previous ?? -1) + 1
        place(animated: sameLines && current != previous && (current ?? 0) == next, reset: !sameLines)
    }

    /// Where line `i`'s middle sits in the stack, and the offset that brings it to the view's middle.
    func offset(for i: Int?) -> CGFloat {
        guard !tops.isEmpty else { return 0 }
        let i = min(max(i ?? 0, 0), tops.count - 1)
        return (bounds.height / 2 - (tops[i] + heights[i] / 2)).rounded()
    }

    private func measure() {
        guard measured?.content != content || measured?.size != bounds.size else { return }
        let look = content.look, width = max(1, bounds.width - content.inset * 2)
        sizes = content.lines.map { line in
            content.fit ? EdgeLyricFit.size(for: LyricLineLayerView.shown(line), look: look, room: CGSize(width: width, height: bounds.height)) : look.size
        }
        var y: CGFloat = 0
        tops = []
        heights = []
        for (line, size) in zip(content.lines, sizes) {
            var fitted = look
            fitted.size = size
            let height = LyricTextLayout.cached(LyricLineLayerView.shown(line), look: fitted, width: width).size.height
            tops.append(y)
            heights.append(height)
            y += height + look.lineSpacing
        }
        measured = (content, bounds.size)
    }

    private func place(animated: Bool, reset: Bool = false) {
        guard let layer, bounds.width > 0, bounds.height > 0 else { return }
        if reset {
            views.values.forEach { $0.removeFromSuperview() }
            views = [:]
        }
        measure()
        let target = offset(for: current)
        let still = content.look.animation == .still
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if target != offset {
            if animated && !still && window != nil {
                glide(from: offset - target)
            } else {
                layer.removeAnimations(forKeyPathPrefix: "glide")
                // Reduce Motion: the change is a quick fade, never a slide.
                if still && animated {
                    let change = CATransition()
                    change.type = .fade
                    change.duration = 0.2
                    layer.add(change, forKey: kCATransition)
                }
            }
            offset = target
            layer.sublayerTransform = CATransform3DMakeTranslation(0, target, 0)
        }
        layoutLines(previous: animated ? offset(for: current.map { $0 - 1 }) : target)
        CATransaction.commit()
        if animated { prepareNext() }
    }

    /// Glides from `distance` away to rest, on top of any glide still under way: each one is additive, so a new line
    /// arriving mid-glide carries on from where the stack is, at the speed it's moving, instead of restarting.
    private func glide(from distance: CGFloat) {
        let look = content.look
        let spring = CASpringAnimation(perceptualDuration: 0.35 + 0.35 * look.smoothness, bounce: 0)
        spring.keyPath = "sublayerTransform.translation.y"
        spring.isAdditive = true
        spring.fromValue = distance
        spring.toValue = 0
        spring.duration = spring.settlingDuration
        glides += 1
        layer?.add(spring, forKey: "glide-\(glides)")
    }

    /// Lines within a screen of what's visible now or after the glide get views; the rest let theirs go.
    private func layoutLines(previous: CGFloat) {
        let width = max(1, bounds.width - content.inset * 2)
        let low = -max(offset, previous) - bounds.height, high = -min(offset, previous) + bounds.height * 2
        let wanted = content.lines.indices.filter { tops[$0] + heights[$0] >= low && tops[$0] <= high }
        for (i, view) in views where !wanted.contains(i) {
            view.removeFromSuperview()
            views[i] = nil
        }
        for i in wanted {
            let view = views[i] ?? {
                let view = LyricLineLayerView()
                addSubview(view)
                views[i] = view
                return view
            }()
            view.frame = CGRect(x: content.inset, y: tops[i], width: width, height: heights[i])
            var look = content.look
            look.size = sizes[i]
            view.update(line: content.lines[i], next: i + 1 < content.lines.count ? content.lines[i + 1].time : nil, look: look,
                        playback: i == current ? playback : nil)
            let shown: CGFloat = !content.alone || i == (current ?? 0) ? 1 : 0
            if view.alphaValue != shown {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = content.look.animation == .still || window == nil ? 0 : 0.3 + 0.3 * content.look.smoothness
                    view.animator().alphaValue = shown
                }
            }
        }
    }

    /// Once the glide has settled, the next line draws its highlight ahead of time, so lighting it on cue costs nothing
    /// and never holds up the frame it starts on.
    private func prepareNext() {
        guard let next = current.map({ $0 + 1 }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.current == next - 1 else { return }
            self.views[next]?.prepare()
        }
    }
}

private extension CALayer {
    func removeAnimations(forKeyPathPrefix prefix: String) {
        animationKeys()?.filter { $0.hasPrefix(prefix) }.forEach(removeAnimation)
    }
}
