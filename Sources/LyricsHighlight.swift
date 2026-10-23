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

    /// Word timing: each word fills from its start to the next word's start.
    static func words(_ line: LyricLine, next: TimeInterval?, layout: LyricTextLayout) -> [Point] {
        let words = line.words
        return words.indices.flatMap { i -> [Point] in
            let word = words[i]
            var end = i + 1 < words.count ? words[i + 1].time : word.time + lastWordHold
            if i + 1 == words.count, let next { end = min(end, max(word.time, next)) }
            return [(word.time, layout.offset(word.range.lowerBound)), (end, layout.offset(word.range.upperBound))]
        }
    }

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

    static func value(_ times: [TimeInterval], _ values: [CGFloat], at time: TimeInterval) -> CGFloat {
        guard let first = times.first, let last = times.last, time > first else { return values.first ?? 0 }
        guard time < last else { return values.last ?? 0 }
        let i = times.lastIndex { $0 <= time }!
        let span = times[i + 1] - times[i]
        return span > 0 ? values[i] + (values[i + 1] - values[i]) * CGFloat((time - times[i]) / span) : values[i + 1]
    }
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
    /// One row of the sung highlight: glow under bright text, revealed by its own moving gradient mask. Each row has
    /// its own images so a row's glow is never clipped by, or shown through, another row's mask.
    private struct LitRow {
        let layer = CALayer()
        let glow = CALayer()
        let fill = CALayer()
        let mask = CAGradientLayer()
    }

    /// Holds everything, scaled up a little while the line is sung.
    private let content = CALayer()
    /// The line at rest, dimmed.
    private let base = CALayer()
    /// The sung part, one `LitRow` per row of text.
    private let lit = CALayer()
    private var rows: [LitRow] = []

    private var line = LyricLine(time: 0, text: "")
    private var next: TimeInterval?
    private var look: LyricLook?
    private var playback: PlaybackSnapshot?

    private var textLayout: LyricTextLayout?
    private var drawn: (key: String, lit: Bool)?
    /// The sweep keyframes for the current line and size, and the playback they were last started from.
    private var keyframes: (times: [TimeInterval], values: [[CGFloat]])?
    private var synced: (media: CFTimeInterval, position: TimeInterval, rate: Double, playing: Bool)?

    static let dimmed: Float = 0.32
    private static let context = CIContext()
    private static let still: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]

    static func shown(_ line: LyricLine) -> String { line.text.isEmpty ? "♪" : line.text }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = false
        content.addSublayer(base)
        content.addSublayer(lit)
        layer?.addSublayer(content)
        base.opacity = Self.dimmed
        lit.opacity = 0
        for layer in [content, base, lit] { layer.actions = Self.still }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(line: LyricLine, next: TimeInterval?, look: LyricLook, playback: PlaybackSnapshot?) {
        if line != self.line || next != self.next || look != self.look { keyframes = nil; synced = nil }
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

    private func refresh() {
        guard let look, bounds.width > 0 else { return }
        let layout = LyricTextLayout.cached(Self.shown(line), look: look, width: bounds.width)
        if layout !== textLayout { textLayout = layout; keyframes = nil; synced = nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.anchorPoint = CGPoint(x: look.centered ? 0.5 : 0, y: 0.5)
        content.frame = bounds
        base.frame = CGRect(origin: .zero, size: layout.size)
        lit.frame = CGRect(x: -pad, y: -pad, width: bounds.width + pad * 2, height: layout.size.height + pad * 2)
        draw(lit: playback != nil || drawn?.lit == true)
        CATransaction.commit()
        animate()
    }

    /// Renders the line's images, only when what they show changed. The bright and glow images wait until the line
    /// is first sung.
    private func draw(lit wantLit: Bool) {
        guard let look, let layout = textLayout else { return }
        let key = "\(Self.shown(line))|\(layout.size)|\(look)|\(effectiveAppearance.name.rawValue)|\(window?.backingScaleFactor ?? 2)"
        if drawn?.key == key && (drawn?.lit == true || !wantLit) { return }
        let scale = window?.backingScaleFactor ?? 2
        var label = NSColor.labelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { label = NSColor.labelColor.withAlphaComponent(1).cgColor }
        base.contents = image(layout, rows: layout.rows.indices, margin: 0, color: label, scale: scale)
        base.contentsScale = scale
        if wantLit {
            rows.forEach { $0.layer.removeFromSuperlayer() }
            rows = layout.rows.indices.map { i in
                let row = LitRow()
                for layer in [row.layer, row.glow, row.fill, row.mask] { layer.actions = Self.still }
                // Row i's band, plus the glow's room above and below.
                row.layer.frame = CGRect(x: 0, y: layout.size.height - CGFloat(i + 1) * layout.rowHeight, width: lit.bounds.width,
                                         height: layout.rowHeight + pad * 2)
                let bright = image(layout, rows: i..<i + 1, margin: pad, color: look.color?.cgColor ?? label, scale: scale)
                row.fill.contents = bright
                row.glow.contents = look.glow > 0 ? bright.flatMap { blurred($0, radius: look.size * 0.32 * scale) } : nil
                row.glow.opacity = Float(min(1, look.glow * 1.25))
                for layer in [row.glow, row.fill] {
                    layer.frame = row.layer.bounds
                    layer.contentsScale = scale
                    row.layer.addSublayer(layer)
                }
                lit.addSublayer(row.layer)
                return row
            }
            keyframes = nil
            synced = nil
        }
        drawn = (key, wantLit)
    }

    /// `rows` of the line in `color`, with `margin` around them: the whole line for the dimmed base, one row with room
    /// for its glow for a lit row.
    private func image(_ layout: LyricTextLayout, rows: Range<Int>, margin pad: CGFloat, color: CGColor, scale: CGFloat) -> CGImage? {
        let height = CGFloat(rows.count) * layout.rowHeight
        let size = CGSize(width: layout.size.width + pad * 2, height: height + pad * 2)
        guard let context = CGContext(data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(color)
        for i in rows {
            let row = layout.rows[i]
            // Core Text draws from the baseline, y up; rows run down from the top.
            context.textPosition = CGPoint(x: pad + row.x, y: pad + height - CGFloat(i - rows.lowerBound) * layout.rowHeight - layout.ascent)
            CTLineDraw(row.line, context)
        }
        return context.makeImage()
    }

    private func blurred(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
        return Self.context.createCGImage(output, from: input.extent)
    }

    // MARK: Highlight

    private func animate() {
        guard let look, let layout = textLayout else { return }
        guard let playback else {
            // Leaving: the highlight fades back into the dimmed line, and the line settles to its normal size.
            setLit(0, scale: 1, animated: look.animation != .still)
            synced = nil
            return
        }
        setLit(1, scale: look.scale ? 1.04 : 1, animated: look.animation != .still)
        let sweeps = look.animation == .sweep && (line.hasWordTiming || look.estimate) && !line.text.isEmpty
        guard sweeps, rows.count == layout.rows.count else {
            rows.forEach { $0.layer.mask = nil }
            return
        }
        if keyframes == nil {
            let path = line.hasWordTiming ? LyricSweep.words(line, next: next, layout: layout)
                                          : LyricSweep.estimated(line, next: next, length: layout.length)
            keyframes = LyricSweep.keyframes(path, rows: layout.rows.map { ($0.start, $0.width) })
            buildMasks(layout)
        }
        sync(playback)
    }

    private func setLit(_ opacity: Float, scale: CGFloat, animated: Bool) {
        guard lit.opacity != opacity || content.transform.m11 != scale else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(opacity > 0 ? 0.3 : 0.5)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        if opacity == 0 {
            // Once faded out, a line no longer sung gives back its bright and glow images; they're redrawn if it returns.
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.playback == nil, let drawn = self.drawn else { return }
                self.rows.forEach { $0.layer.removeFromSuperlayer() }
                self.rows = []
                self.drawn = (drawn.key, false)
            }
        }
        lit.opacity = opacity
        content.transform = CATransform3DMakeScale(scale, scale, 1)
        CATransaction.commit()
    }

    /// The soft leading edge of the highlight.
    private var edge: CGFloat { ceil((look?.size ?? 17) * 0.8) }

    /// Each row's mask: a horizontal gradient, opaque behind the highlight and fading to clear across `edge`.
    private func buildMasks(_ layout: LyricTextLayout) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (row, text) in zip(rows, layout.rows) {
            let mask = row.mask
            mask.startPoint = CGPoint(x: 0, y: 0.5)
            mask.endPoint = CGPoint(x: 1, y: 0.5)
            let width = text.width + pad * 2 + edge
            mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
            mask.locations = [0, NSNumber(value: Double((text.width + pad * 2) / width)), 1]
            mask.frame = CGRect(x: 0, y: 0, width: width, height: row.layer.bounds.height)
            row.layer.mask = mask
        }
        CATransaction.commit()
    }

    /// The mask's center for a highlight that has reached `reach` (0...width) into a row. Its opaque part covers the
    /// row plus the glow's padding; the soft edge starts just before the row and ends past it, so the first and last
    /// letters light fully, glow included.
    private func maskX(_ reach: CGFloat, row: LyricTextLayout.Row) -> CGFloat {
        let share = row.width > 0 ? reach / row.width : 0
        let lead = pad + row.x - edge + share * (row.width + pad + edge)
        return lead - (row.width + pad * 2) + (row.width + pad * 2 + edge) / 2
    }

    /// Starts (or freezes) the sweep at the playback position. Re-run on every playback update, but a sweep already
    /// on time is left alone: only seeks, pauses, speed changes and real drift restart it.
    private func sync(_ playback: PlaybackSnapshot) {
        guard let keyframes, let layout = textLayout, let first = keyframes.times.first, let last = keyframes.times.last else { return }
        let now = CACurrentMediaTime()
        let position = (playback.position() ?? 0) + LyricLine.lead
        if let synced, synced.playing == playback.isPlaying, synced.rate == playback.rate {
            let expected = synced.position + (synced.playing ? (now - synced.media) * synced.rate : 0)
            if abs(expected - position) < 0.12 { return }
        }
        synced = (now, position, playback.rate, playback.isPlaying)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, row) in layout.rows.enumerated() {
            let mask = rows[i].mask
            let values = keyframes.values[i]
            mask.removeAllAnimations()
            mask.position.x = maskX(LyricSweep.value(keyframes.times, values, at: position), row: row)
            guard playback.isPlaying, position < last else { continue }
            let duration = max(last - first, 0.01)
            let animation = CAKeyframeAnimation(keyPath: "position.x")
            animation.values = values.map { maskX($0, row: row) }
            animation.keyTimes = keyframes.times.map { NSNumber(value: ($0 - first) / duration) }
            animation.calculationMode = .linear
            animation.duration = duration
            animation.speed = Float(playback.rate)
            // Anchored by start time, in the past mid-line or just ahead when the line lit early (`lead`). Not
            // `timeOffset`: that wraps the animation, so it would end holding its value at the offset, not the end.
            animation.beginTime = mask.convertTime(now, from: nil) + (first - position) / playback.rate
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            mask.add(animation, forKey: "sweep")
        }
        CATransaction.commit()
    }
}
