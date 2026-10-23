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
    /// Held notes swell a little while their glow follows the voice (word timing with end times only).
    var sustain: Bool
    /// How much a held note enlarges at most: 0.08 = 8%.
    var swell: Double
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
    var lineSpacing: CGFloat { size * (0.6 + 0.6 * CGFloat(sustain ? max(0, swell - 0.08) : 0)) }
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
    private var edge: CGFloat { ceil((look?.size ?? 17) * CGFloat(0.35 + 0.9 * (look?.smoothness ?? 0.5))) }
    /// Easing scaled by smoothness: `base` seconds at the default, from about half to one and a half times that.
    private func ease(_ base: Double) -> Double { base * (0.5 + (look?.smoothness ?? 0.5)) }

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
        CATransaction.setAnimationDuration(opacity > 0 ? ease(0.3) : ease(0.5))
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
