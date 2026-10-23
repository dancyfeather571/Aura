import AppKit
import SwiftUI
import WidgetKit

// Wallposter: the album that's playing as a printed poster. Artwork near the top, editorial type below, an optional
// frame around it. Built into both Auralis (the Settings preview) and the WidgetKit extension that shows it, so it
// knows nothing about the app's session or settings: a track, its artwork and a style go in.

enum PosterBackground: String, Codable, CaseIterable { case paper, white, black, artwork }
/// Portrait: a tall poster hung on a wall inside the widget, with a wall label beside it where there's room.
/// Fill: the poster is the whole widget.
enum PosterComposition: String, Codable, CaseIterable { case portrait, fill }
/// Flat: a plain colored band. Framed: a raised moulding with the poster set back in it. Gallery: a slim moulding
/// around a wide mat, the artwork showing through a bevel-cut window.
enum PosterFrameStyle: String, Codable, CaseIterable { case flat, framed, gallery }

/// One widget's look, set in that widget's configuration.
struct PosterStyle: Equatable {
    var frame = true
    var frameThickness: CGFloat = 8
    var frameColor = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    var background = PosterBackground.paper
    /// Just the cover: no frame, no type.
    var artworkOnly = false
    /// Each extra line appears only when the poster has room for it.
    var showAlbum = true
    var showDetails = true
    var design = Font.Design.default
    var composition = PosterComposition.portrait
    var frameStyle = PosterFrameStyle.flat
    /// How far the moulding stands out (Framed and Gallery), 0...1.
    var depth: CGFloat = 0.5
    /// How deep the poster sits inside the frame: its inner shadow, 0...1.
    var recess: CGFloat = 0.4
    /// The poster's shadow on the wall, 0...1.
    var shadow: CGFloat = 0.5
    /// Glass over the poster, with a fixed reflection of `reflection` strength (0...1).
    var glass = false
    var reflection: CGFloat = 0.5
    /// Glossy: a polished moulding and clear glass. Matte: softer highlights, non-glare glass.
    var glossy = true
    /// Off for a print whose type is on the wall label beside it.
    var textInPoster = true
}

/// What the poster shows about a song. Nothing more than it prints: no IDs, links or player details.
struct PosterTrack: Codable, Equatable {
    var title: String?
    var artist: String?
    var album: String?
    var duration: TimeInterval?
    /// The player's name, for the details line.
    var source: String?
    /// The artwork's average color, for the Artwork background.
    var colorHex: String?

    /// The widget gallery's preview while nothing has played yet.
    static let sample = PosterTrack(title: "Wallposter", artist: "Auralis", album: "Now Playing", duration: 222, source: "Auralis")
}

/// Where everything sits for a poster size. Whitespace and type grow with the poster; lines beyond title and artist
/// appear only once there's room for them, and when even those don't fit the poster becomes artwork alone.
/// Wide posters (the medium and extra large widgets) set the type beside the artwork instead of below it.
struct WallposterLayout: Equatable {
    enum Line: CaseIterable { case title, artist, album, details }

    var frame: CGFloat = 0
    var padding: CGFloat = 0
    var artSide: CGFloat = 0
    var gap: CGFloat = 0
    var titleSize: CGFloat = 0
    var lines: [Line] = []
    var horizontal = false

    var smallSize: CGFloat { max(8, (titleSize * 0.46).rounded()) }
    /// Either side of the hairline rule above the album name.
    var ruleSpace: CGFloat { max(6, (gap * 0.6).rounded()) }

    init(size: CGSize, style: PosterStyle) {
        guard !style.artworkOnly else { artSide = min(size.width, size.height); return }
        let gallery = style.frame && style.frameStyle == .gallery
        // A gallery moulding is slim; its mat is the poster's paper, wider than a plain poster's margin.
        let thickness = gallery ? max(3, (style.frameThickness * 0.5).rounded()) : style.frameThickness
        frame = style.frame ? min(thickness, min(size.width, size.height) * 0.12) : 0
        let inner = CGSize(width: size.width - frame * 2, height: size.height - frame * 2)
        padding = max(8, (min(inner.width, inner.height) * 0.075 * (gallery ? 1.6 : 1)).rounded())
        let content = CGSize(width: inner.width - padding * 2, height: inner.height - padding * 2)
        gap = (padding * 0.8).rounded()
        guard style.textInPoster else {
            artSide = max(0, min(content.width, content.height))
            return
        }
        // Beside the artwork only with a real column for the type.
        horizontal = content.width >= content.height * 1.5 && content.width - content.height - gap >= 80
        if horizontal {
            artSide = max(0, content.height)
            let column = content.width - artSide - gap
            titleSize = min(max(min(column * 0.09, content.height * 0.12).rounded(), 11), 30)
            fill(room: content.height, width: column, minimums: (110, 150), style)
        } else {
            titleSize = min(max((min(content.width, content.height * 0.75) * 0.075).rounded(), 11), 36)
            let required = height(.title) + height(.artist) + gap
            // A short poster shrinks the artwork for the title and artist, but not below half its width.
            artSide = min(content.width, content.height - required)
            guard artSide >= content.width * 0.5 else {
                artSide = max(0, min(content.width, content.height))
                return
            }
            fill(room: content.height - artSide - gap, width: artSide, minimums: (140, 190), style)
        }
    }

    /// Title and artist together or nothing; then each wanted extra line that fits. Small type on a narrow column
    /// crowds it, so extra lines need width as well as height.
    private mutating func fill(room: CGFloat, width: CGFloat, minimums: (album: CGFloat, details: CGFloat), _ style: PosterStyle) {
        var room = room
        let candidates: [(Line, Bool, CGFloat)] = [(.title, true, 60), (.artist, true, 60), (.album, style.showAlbum, minimums.album),
                                                   (.details, style.showDetails, minimums.details)]
        for (line, wanted, minWidth) in candidates where wanted && width >= minWidth && height(line) <= room {
            lines.append(line)
            room -= height(line)
        }
        if Array(lines.prefix(2)) != [.title, .artist] { lines = [] }
    }

    func height(_ line: Line) -> CGFloat {
        switch line {
        case .title: return (titleSize * 1.25).rounded(.up)
        case .artist: return (titleSize * 0.72 * 1.3).rounded(.up)
        case .album: return (smallSize * 1.5 + ruleSpace * 2 + 0.5).rounded(.up)
        case .details: return (smallSize * 1.5).rounded(.up)
        }
    }

    var textHeight: CGFloat { lines.map(height).reduce(0, +) }

    /// Type alone, for the wall label beside a portrait poster: the wanted lines that fit, in order.
    init(label size: CGSize, lines wanted: [Line]) {
        titleSize = min(max(min(size.width * 0.08, size.height * 0.15).rounded(), 11), 26)
        gap = (titleSize * 0.8).rounded()
        var room = size.height
        for line in wanted where height(line) <= room {
            lines.append(line)
            room -= height(line)
        }
    }
}

/// Where a portrait poster hangs inside a widget, and its wall label. WidgetKit's sizes are fixed (none of them
/// portrait), so the poster is a 3:4-ish rectangle inside the widget, the rest of the widget being the wall.
///  - Small: too small for a poster on a wall to stay legible; the poster fills the widget.
///  - Large: the poster alone, centered, with all its type.
///  - Medium and Extra Large: too wide for one poster to use; a print (the artwork in its mat) beside a wall label
///    carrying all the type, as in a gallery.
struct PosterScene: Equatable {
    static let ratio: CGFloat = 0.72

    /// The poster's frame in the widget; the whole widget when it fills it.
    var poster: CGRect
    var posterStyle: PosterStyle
    var label: CGRect?
    var labelLines: [WallposterLayout.Line] = []
    var fills: Bool { label == nil && poster.origin == .zero }

    init(size: CGSize, style: PosterStyle) {
        poster = CGRect(origin: .zero, size: size)
        posterStyle = style
        guard style.composition == .portrait, !style.artworkOnly, max(size.width, size.height) >= 220 else { return }
        let margin = max(10, (min(size.width, size.height) * 0.07).rounded())
        let height = size.height - margin * 2
        let width = (height * Self.ratio).rounded()
        let gap = (margin * 1.5).rounded()
        let room = size.width - width - margin * 2 - gap
        guard room >= 150 else {
            poster = CGRect(x: ((size.width - width) / 2).rounded(), y: margin, width: width, height: height)
            return
        }
        labelLines = [.title, .artist] + [(WallposterLayout.Line.album, style.showAlbum), (.details, style.showDetails)].filter(\.1).map(\.0)
        posterStyle.textInPoster = false
        let labelWidth = min(room, 280)
        let x = ((size.width - width - gap - labelWidth) / 2).rounded()
        poster = CGRect(x: x, y: margin, width: width, height: height)
        label = CGRect(x: x + width + gap, y: margin, width: labelWidth, height: height)
    }
}

extension PosterBackground {
    func color(artwork: NSColor?) -> NSColor {
        switch self {
        case .paper: return NSColor(srgbRed: 0.953, green: 0.937, blue: 0.906, alpha: 1)
        case .white: return .white
        case .black: return NSColor(srgbRed: 0.07, green: 0.07, blue: 0.075, alpha: 1)
        case .artwork: return (artwork ?? .darkGray).blended(withFraction: 0.35, of: .black) ?? .darkGray
        }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }

    /// Dark ink reads on it (relative luminance above the midpoint).
    var isLight: Bool {
        guard let c = usingColorSpace(.sRGB) else { return false }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent > 0.55
    }
}

/// The poster at whatever size it's given: hung on a wall (portrait) or filling it. In a widget the system clips
/// it to the widget's shape; a poster filling the widget follows that shape inside its frame (`ContainerRelativeShape`).
/// Depth, glass and reflection are drawn, not lit: a fixed light from above, the same in every frame.
struct PosterView: View {
    let track: PosterTrack?
    let artwork: NSImage?
    let style: PosterStyle
    /// Desktop widgets are tinted while the desktop isn't in use (Widget style: Automatic; macOS renders them
    /// accented). The system then tints every fill, so an opaque paper turns pale and washes the type out: leave paper,
    /// frame, wall and glass to the system's own background. The artwork keeps its colors (`fullColorInWidgets`).
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var colorScheme

    private var tinted: Bool { renderingMode != .fullColor }

    var body: some View {
        GeometryReader { geo in
            let scene = PosterScene(size: geo.size, style: style)
            if scene.fills {
                framed(geo.size, scene.posterStyle, shape: AnyShape(ContainerRelativeShape()), onWall: false)
            } else {
                ZStack(alignment: .topLeading) {
                    if !tinted { PosterWall() }
                    framed(scene.poster.size, scene.posterStyle, shape: AnyShape(Rectangle()), onWall: true)
                        .offset(x: scene.poster.minX, y: scene.poster.minY)
                    if let label = scene.label {
                        wallLabel(WallposterLayout(label: label.size, lines: scene.labelLines), size: label.size)
                            .offset(x: label.minX, y: label.minY)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
        }
    }

    // MARK: The poster

    @ViewBuilder
    private func framed(_ size: CGSize, _ style: PosterStyle, shape: AnyShape, onWall: Bool) -> some View {
        let l = WallposterLayout(size: size, style: style)
        if style.artworkOnly {
            artworkOnly(size, side: l.artSide)
        } else {
            let paper = style.background.color(artwork: track?.colorHex.flatMap(NSColor.init(hex:)))
            let ink = paper.isLight && !tinted ? Color(white: 0.08) : .white
            let paperSize = CGSize(width: size.width - l.frame * 2, height: size.height - l.frame * 2)
            let artRect = Self.artRect(l, paper: paperSize)
            let gallery = l.frame > 0 && style.frameStyle == .gallery
            ZStack(alignment: .topLeading) {
                if l.lines.isEmpty {
                    printed(l.artSide, gallery: gallery).offset(x: artRect.minX - l.padding, y: artRect.minY - l.padding)
                } else if l.horizontal {
                    HStack(alignment: .bottom, spacing: l.gap) {
                        printed(l.artSide, gallery: gallery)
                        text(l, ink: ink).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        printed(l.artSide, gallery: gallery)
                        text(l, ink: ink).frame(width: l.artSide).padding(.top, l.gap)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(l.padding)
            .background(tinted ? .clear : Color(nsColor: paper))
            .overlay {
                if !tinted && l.frame > 0 && style.recess > 0 { Recess(shape: shape, depth: style.recess) }
            }
            .overlay {
                if !tinted && style.glass { Glass(art: artRect, padding: l.padding, strength: style.reflection, glossy: style.glossy) }
            }
            .clipShape(shape)
            .padding(l.frame)
            .background {
                if l.frame > 0 && !tinted {
                    Moulding(shape: shape, color: style.frameColor, width: l.frame,
                             depth: style.frameStyle == .flat ? 0 : style.depth, glossy: style.glossy)
                }
            }
            .frame(width: size.width, height: size.height)
            // One layer, so the wall shadow falls from the poster's outline and not from each line of type in it.
            .compositingGroup()
            // Contact shadow, then the soft one: a raised frame stands further off the wall.
            .shadow(color: .black.opacity(onWall && !tinted ? 0.2 * style.shadow : 0), radius: 1.5, y: 1)
            .shadow(color: .black.opacity(onWall && !tinted ? 0.34 * style.shadow : 0),
                    radius: 5 + 12 * raise(style), y: 2 + 8 * raise(style))
        }
    }

    private func raise(_ style: PosterStyle) -> CGFloat { style.frame && style.frameStyle != .flat ? style.depth : 0.2 }

    /// Where the artwork sits on the paper (the poster inside its frame), matching the stacks above. A print with no
    /// type sits a little above center, as in a bottom-weighted mat.
    static func artRect(_ l: WallposterLayout, paper: CGSize) -> CGRect {
        let content = CGSize(width: paper.width - l.padding * 2, height: paper.height - l.padding * 2)
        let side = l.artSide
        if l.lines.isEmpty {
            return CGRect(x: l.padding + (content.width - side) / 2, y: l.padding + (content.height - side) * 0.35, width: side, height: side)
        }
        if l.horizontal { return CGRect(x: l.padding, y: l.padding, width: side, height: side) }
        return CGRect(x: l.padding + (content.width - side) / 2, y: l.padding, width: side, height: side)
    }

    /// Square artwork as is; on a wide widget, the cover at full height over a blurred fill of itself.
    private func artworkOnly(_ size: CGSize, side: CGFloat) -> some View {
        ZStack {
            if size.width > size.height * 1.3 {
                art(max(size.width, size.height)).blur(radius: 24, opaque: true).overlay(Color.black.opacity(0.2))
                art(side).shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            } else {
                art(max(size.width, size.height))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    /// The artwork as a print on the paper: a faint edge, so light artwork doesn't bleed into light paper, and a
    /// soft shadow beneath it. In a gallery mat, the window's bevel: a bright cut edge, shaded on the lit side.
    @ViewBuilder
    private func printed(_ side: CGFloat, gallery: Bool = false) -> some View {
        if gallery && !tinted {
            art(side)
                .overlay(Rectangle().stroke(LinearGradient(colors: [.black.opacity(0.28), .black.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .padding(2)
                .background(Rectangle().fill(Color(white: 0.98)).shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5))
                .padding(-2)
        } else {
            art(side)
                .overlay(Rectangle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: side * 0.02, y: side * 0.01)
        }
    }

    // MARK: The wall label

    private func wallLabel(_ l: WallposterLayout, size: CGSize) -> some View {
        let ink: Color = tinted || colorScheme == .dark ? .white : Color(white: 0.1)
        return VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            text(l, ink: ink)
        }
        .frame(width: size.width, height: size.height, alignment: .bottomLeading)
    }

    private func art(_ side: CGFloat) -> some View {
        ZStack {
            if let artwork {
                Image(nsImage: artwork).resizable().interpolation(.high).fullColorInWidgets().aspectRatio(contentMode: .fill)
            } else {
                let tint = Color(nsColor: track?.colorHex.flatMap(NSColor.init(hex:)) ?? NSColor(srgbRed: 0.45, green: 0.42, blue: 0.62, alpha: 1))
                LinearGradient(colors: [tint, tint.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note").font(.system(size: side * 0.3, weight: .ultraLight)).foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(width: side, height: side)
        .clipped()
    }

    private func text(_ l: WallposterLayout, ink: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(l.lines, id: \.self) { line in
                self.line(line, l, ink: ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: l.height(line), maxHeight: l.height(line),
                           alignment: line == .album ? .topLeading : .leading)
            }
        }
    }

    @ViewBuilder
    private func line(_ line: WallposterLayout.Line, _ l: WallposterLayout, ink: Color) -> some View {
        let small = Font.system(size: l.smallSize, weight: .semibold, design: style.design)
        switch line {
        case .title:
            Text(track.map { $0.title ?? "Unknown title" } ?? "Nothing Playing")
                .font(.system(size: l.titleSize, weight: .bold, design: style.design))
                .tracking(-l.titleSize * 0.015)
                .foregroundStyle(ink)
        case .artist:
            Text(track.map { $0.artist ?? $0.source ?? "" } ?? "Auralis")
                .font(.system(size: (l.titleSize * 0.72).rounded(), design: style.design))
                .foregroundStyle(ink.opacity(0.7))
        case .album:
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(ink.opacity(0.25)).frame(height: 0.5).padding(.vertical, l.ruleSpace)
                Text((track?.album ?? "").uppercased()).font(small).tracking(l.smallSize * 0.12)
                    .foregroundStyle(ink.opacity(0.75))
            }
        case .details:
            Text(Self.details(track)).font(small.weight(.regular)).tracking(l.smallSize * 0.12).monospacedDigit()
                .foregroundStyle(ink.opacity(0.5))
        }
    }

    static func details(_ track: PosterTrack?) -> String {
        guard let track else { return "" }
        let length = track.duration.map { String(format: "%d:%02d", Int($0) / 60, Int($0) % 60) }
        return [length, track.source?.uppercased()].compactMap { $0 }.joined(separator: "  ·  ")
    }
}

private extension Image {
    /// Artwork keeps its colors when macOS tints widgets (accented rendering).
    @ViewBuilder
    func fullColorInWidgets() -> some View {
        if #available(macOS 15.0, *) { widgetAccentedRenderingMode(.fullColor) } else { self }
    }
}

/// The wall around a portrait poster: plaster lit from above, in the system's light or dark appearance.
struct PosterWall: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            LinearGradient(colors: dark ? [Color(white: 0.2), Color(white: 0.12)]
                                        : [Color(red: 0.93, green: 0.92, blue: 0.9), Color(red: 0.84, green: 0.83, blue: 0.8)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [.white.opacity(dark ? 0.08 : 0.4), .clear], center: .top, startRadius: 0, endRadius: 380)
        }
    }
}

/// The frame. Flat (`depth` 0): a plain band. Raised: the face lighter toward the top, its outer edge rounded over
/// toward the light, and an inner lip stepping down to the poster, shaded on the lit side. Glossy adds a polished
/// highlight along the top of the face.
private struct Moulding: View {
    let shape: AnyShape
    let color: NSColor
    let width: CGFloat
    let depth: CGFloat
    let glossy: Bool

    var body: some View {
        let shine = glossy ? 1.0 : 0.5
        let lip = max(1, (width * 0.16).rounded())
        ZStack {
            shape.fill(Color(nsColor: color))
            if depth > 0 {
                shape.fill(LinearGradient(colors: [.white.opacity(0.18 * depth * shine), .clear, .black.opacity(0.24 * depth)],
                                          startPoint: .top, endPoint: .bottom))
                shape.stroke(LinearGradient(colors: [.white.opacity(0.4 * depth * shine), .black.opacity(0.35 * depth)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: lip)
                    .padding(lip / 2)
                shape.stroke(LinearGradient(colors: [.black.opacity(0.45 * depth), .white.opacity(0.25 * depth * shine)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: lip)
                    .padding(width - lip / 2)
                if glossy {
                    shape.stroke(.white.opacity(0.35 * depth), lineWidth: 0.75)
                        .padding(width * 0.35)
                        .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .center))
                }
            } else {
                // Flat, light from above: the inner edge sits in a little shadow.
                shape.stroke(.black.opacity(0.25), lineWidth: 1).padding(width - 0.5)
            }
        }
    }
}

/// The poster set back in its frame: the frame's shadow falling on it, deepest along the top and left.
private struct Recess: View {
    let shape: AnyShape
    let depth: CGFloat

    var body: some View {
        shape.stroke(Color.black.opacity(0.5 * depth), lineWidth: 2 + 10 * depth)
            .blur(radius: 1 + 3 * depth)
            .offset(x: 1 * depth, y: 2.5 * depth)
            .mask(shape)
            .allowsHitTesting(false)
    }
}

/// Glass over the poster: a faint sheen from the top left, a diagonal reflection kept to the artwork so it never
/// lies across the type, and the glass's edge catching the light. A drawing, so it doesn't move.
private struct Glass: View {
    let art: CGRect
    let padding: CGFloat
    let strength: CGFloat
    let glossy: Bool

    var body: some View {
        let s = strength * (glossy ? 1 : 0.45)
        let window = art.insetBy(dx: -padding * 0.5, dy: -padding * 0.5)
        ZStack {
            LinearGradient(colors: [.white.opacity(0.1 * s), .clear], startPoint: .topLeading, endPoint: .center)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.16), .init(color: .white.opacity(0.32 * s), location: 0.24),
                .init(color: .white.opacity(0.08 * s), location: 0.34), .init(color: .clear, location: 0.4),
                .init(color: .white.opacity(0.12 * s), location: 0.47), .init(color: .clear, location: 0.52),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
                .blur(radius: glossy ? 0 : 4)
                .mask(Rectangle().frame(width: window.width, height: window.height).position(x: window.midX, y: window.midY))
            VStack(spacing: 0) {
                Rectangle().fill(.white.opacity(0.3 * s)).frame(height: 1)
                Spacer(minLength: 0)
                Rectangle().fill(.black.opacity(0.1 * s)).frame(height: 1)
            }
        }
        .allowsHitTesting(false)
    }
}
