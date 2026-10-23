import AppKit
import CoreImage
import QuartzCore
import SwiftUI

// MARK: - Look

/// How the line being sung lights up in the Lyrics Window.
enum LyricAnimation: String, Codable, CaseIterable { case sweep, fade, still }
enum LyricColor: String, Codable, CaseIterable { case automatic, artwork, systemAccent, custom }
enum LyricWeight: String, Codable, CaseIterable { case medium, semibold, bold, heavy }
enum LyricAlignment: String, Codable, CaseIterable { case leading, center }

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
    /// Sweep line-timed lyrics too, paced by an estimate rather than the voice.
    var estimate: Bool
    /// Held notes swell, glow and pulse (word timing with end times only).
    var sustain: Bool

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
        glow = s.lyricsGlow
        scale = s.lyricsScale && !reduceMotion
        animation = reduceMotion ? .still : s.lyricsAnimation
        estimate = s.lyricsEstimateSweep
        sustain = s.lyricsSustain && !reduceMotion
    }

    var font: NSFont {
        let weights: [LyricWeight: NSFont.Weight] = [.medium: .medium, .semibold: .semibold, .bold: .bold, .heavy: .heavy]
        let font = NSFont.systemFont(ofSize: size, weight: weights[weight] ?? .bold)
        let designs: [FontStyle: NSFontDescriptor.SystemDesign] = [.rounded: .rounded, .serif: .serif, .monospaced: .monospaced]
        guard let design = designs[design], let descriptor = font.fontDescriptor.withDesign(design) else { return font }
        return NSFont(descriptor: descriptor, size: size) ?? font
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

/// The highlight's progress through a line as (time, distance along the rows) points, turned into per-row keyframes.
enum LyricSweep {
    typealias Point = (time: TimeInterval, offset: CGFloat)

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

    /// Line timing only: an even sweep at a typical singing pace, never past the next line. An estimate, labeled as one.
    // ponytail: ~13 characters a second is a guess at sung pace; real word stamps replace it whenever a file has them.
    static func estimated(_ line: LyricLine, next: TimeInterval?, length: CGFloat) -> [Point] {
        var duration = max(1.2, Double(line.text.count) * 0.075)
        if let next { duration = min(duration, max(0.3, (next - line.time) * 0.9)) }
        return [(line.time, 0), (line.time + duration, length)]
    }

    /// For each row, how far into it the highlight has reached (0...width) at each key time. Points where the path
    /// crosses a row boundary are added so linear interpolation stays exact within every row.
    static func keyframes(_ path: [Point], rows: [(start: CGFloat, width: CGFloat)]) -> (times: [TimeInterval], values: [[CGFloat]]) {
        var points: [Point] = []
        var reached: CGFloat = 0
        for point in path.sorted(by: { $0.time < $1.time }) {
            let offset = max(point.offset, reached) // never runs backward
            if let last = points.last, offset > last.offset {
                for row in rows where row.start > last.offset && row.start < offset {
                    let share = Double((row.start - last.offset) / (offset - last.offset))
                    points.append((last.time + (point.time - last.time) * share, row.start))
                }
            }
            points.append((point.time, offset))
            reached = offset
        }
        let values = rows.map { row in points.map { min(max($0.offset - row.start, 0), row.width) } }
        return (points.map(\.time), values)
    }
}

/// One word's highlight: where it sits in the text, when it's sung, and whether it's a held note.
struct LyricNote: Equatable {
    var range: Range<Int>
    var start: TimeInterval
    var end: TimeInterval
    var held: Bool
}

// MARK: - View

/// One lyric line in the Lyrics Window. Drawn once into layer contents; the line being sung gets a bright copy and a
/// blurred glow, revealed by gradient masks that Core Animation moves along each row. The window server plays the
/// sweep, so Auralis does no per-frame work, and nothing else in the window redraws.
struct LyricLineView: NSViewRepresentable, Equatable {
    let line: LyricLine
    /// When the next line starts: where this line's highlight must have finished.
    let next: TimeInterval?
    let look: LyricLook
    /// Only the line being sung gets the playback state; every other line stays equal across updates.
    let playback: PlaybackSnapshot?

    func makeNSView(context: Context) -> LyricLineLayerView { LyricLineLayerView() }

    func updateNSView(_ view: LyricLineLayerView, context: Context) {
        view.update(line: line, next: next, look: look, playback: playback)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LyricLineLayerView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 300
        return CGSize(width: width, height: LyricTextLayout.cached(LyricLineLayerView.shown(line), look: look, width: width).size.height)
    }
}


final class LyricLineLayerView: NSView {
    /// One row of the sung highlight, for lines without word timing: glow under bright text, revealed by its own
    /// gradient mask so a row's glow is never clipped by, or shown through, another row's mask.
    private struct LitRow {
        let layer = CALayer()
        let glow = CALayer()
        let fill = CALayer()
        let mask = CAGradientLayer()
    }

    /// One word of a word-timed line: its own dimmed and bright copies, so a held note can swell without the line
    /// underneath showing through.
    private struct LitWord {
        let layer = CALayer()
        let dim = CALayer()
        /// Glow, fill and a held note's extra glow, revealed by `mask`.
        let bright = CALayer()
        let glow = CALayer()
        let fill = CALayer()
        let boost = CALayer()
        let pulse = CALayer()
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

    private var line = LyricLine(time: 0, text: "")
    private var next: TimeInterval?
    private var look: LyricLook?
    private var playback: PlaybackSnapshot?

    private var textLayout: LyricTextLayout?
    private var drawn: (key: String, lit: Bool)?
    private var synced: (media: CFTimeInterval, position: TimeInterval, rate: Double, playing: Bool)?

    static let dimmed: Float = 0.32
    private static let context = CIContext()
    private static let still: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]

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

    func update(line: LyricLine, next: TimeInterval?, look: LyricLook, playback: PlaybackSnapshot?) {
        self.line = line
        self.next = next
        self.look = look
        self.playback = playback
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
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
    private var edge: CGFloat { ceil((look?.size ?? 17) * 0.8) }

    /// Word by word (and held notes) when the line has word timing and the style is Sweep; otherwise by row.
    private var byWord: Bool {
        look?.animation == .sweep && line.hasWordTiming && !line.text.isEmpty
    }

    private func refresh() {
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
        if let playback { activate(playback) } else { deactivate() }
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
            if byWord { buildWords(layout, dim: label, bright: bright, scale: scale) } else { buildRows(layout, bright: bright, scale: scale) }
            synced = nil
        }
        drawn = (key, wantLit)
    }

    private func release() {
        stage.sublayers?.forEach { $0.removeFromSuperlayer() }
        rows = []
        words = []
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

    private func blurred(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
        return Self.context.createCGImage(output, from: input.extent)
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
        let sweeps = look.animation == .sweep && look.estimate && !line.text.isEmpty
        let keyframes = sweeps ? LyricSweep.keyframes(LyricSweep.estimated(line, next: next, length: layout.length),
                                                      rows: layout.rows.map { ($0.start, $0.width) }) : nil
        rows = layout.rows.indices.map { i in
            let row = LitRow(), text = layout.rows[i]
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
            if let keyframes, let first = keyframes.times.first, let last = keyframes.times.last {
                gradient(row.mask, width: text.width, height: row.layer.bounds.height)
                row.mask.position.x = maskX(0, x: text.x, width: text.width)
                let sweep = timed(CAKeyframeAnimation(keyPath: "position.x"), at: first, duration: last - first)
                sweep.values = keyframes.values[i].map { maskX($0, x: text.x, width: text.width) }
                sweep.keyTimes = keyframes.times.map { NSNumber(value: ($0 - first) / max(last - first, 0.01)) }
                row.mask.add(sweep, forKey: "sweep")
                row.layer.mask = row.mask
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
            let word = LitWord()
            for layer in [word.layer, word.dim, word.bright, word.glow, word.fill, word.boost, word.pulse] { layer.actions = Self.still }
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
            word.pulse.contents = glow
            for layer in [word.dim, word.bright, word.glow, word.fill, word.boost, word.pulse] {
                layer.frame = word.layer.bounds
                layer.contentsScale = scale
            }
            word.boost.addSublayer(word.pulse)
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
            if note.held && look.sustain { sustain(word, note) }
            stage.addSublayer(word.layer)
            return word
        }
    }

    /// A held note: swells and lifts a little over the note, its glow builds and gently pulses, then it settles back
    /// once the voice leaves it.
    private func sustain(_ word: LitWord, _ note: LyricNote) {
        guard let look else { return }
        let duration = note.end - note.start, settle = 0.45
        let total = duration + settle
        let grow = 1 + min(0.09, 0.035 + 0.015 * duration)
        let lift = look.size * 0.08
        var held = CATransform3DMakeTranslation(0, lift, 0)
        held = CATransform3DScale(held, grow, grow, 1)
        let swell = timed(CAKeyframeAnimation(keyPath: "transform"), at: note.start, duration: total)
        swell.values = [CATransform3DIdentity, held, CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
        swell.keyTimes = [0, NSNumber(value: duration / total), 1]
        swell.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        word.layer.add(swell, forKey: "hold")
        guard look.glow > 0 else { return }
        let rise = min(0.3, duration / 3)
        let glow = timed(CAKeyframeAnimation(keyPath: "opacity"), at: note.start, duration: total)
        let peak = min(1, look.glow * 1.4)
        glow.values = [0, peak, peak, 0]
        glow.keyTimes = [0, NSNumber(value: rise / total), NSNumber(value: duration / total), 1]
        word.boost.add(glow, forKey: "hold")
        let pulse = timed(CABasicAnimation(keyPath: "opacity"), at: note.start + rise, duration: 0.42)
        pulse.fromValue = 1
        pulse.toValue = 0.55
        pulse.autoreverses = true
        pulse.repeatDuration = max(duration - rise, 0)
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        word.pulse.add(pulse, forKey: "pulse")
    }

    // MARK: Playback

    private func activate(_ playback: PlaybackSnapshot) {
        guard let look else { return }
        // By word, each word carries its own dimmed copy, so the line's base steps aside instantly; by row, the bright
        // rows fade in over it.
        let animated = look.animation != .still && !byWord
        setLit(1, base: byWord ? 0 : Self.dimmed, scale: look.scale ? 1.04 : 1, animated: animated)
        sync(playback)
    }

    private func deactivate() {
        guard let look else { return }
        // The highlight fades back into the dimmed line, and the line settles to its normal size.
        setLit(0, base: Self.dimmed, scale: 1, animated: look.animation != .still)
        synced = nil
    }

    private func setLit(_ opacity: Float, base baseOpacity: Float, scale: CGFloat, animated: Bool) {
        guard lit.opacity != opacity || base.opacity != baseOpacity || content.transform.m11 != scale else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(opacity > 0 ? 0.3 : 0.5)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        if opacity == 0 {
            // Once faded out, a line no longer sung gives back its bright layers; they're rebuilt if it returns.
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.playback == nil, let drawn = self.drawn else { return }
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
