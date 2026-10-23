import AppKit
import SwiftUI
import WidgetKit

// Wallposter: the album that's playing as a printed poster, and the widget is the poster. Its frame runs along the
// widget's edges, the paper fills the frame, the artwork spans the paper's width and the song's details sit beneath
// it. Built into both Auralis (Settings and the editor's preview) and the WidgetKit extension, so it knows nothing
// about the app's session or settings: a track, its artwork and a style go in.

enum PosterBackground: String, Codable, CaseIterable { case paper, white, black, artwork }
/// Flat: a plain colored band. Framed: a raised moulding with the poster set back in it. Gallery: a slim moulding
/// around a wide mat, the artwork showing through a bevel-cut window.
enum PosterFrameStyle: String, Codable, CaseIterable { case flat, framed, gallery }
/// Where the song's details go. Fitted: beneath the artwork, unless the widget is so wide that artwork across its
/// full width would be a thin strip of the cover (medium, extra large); then beside it. Below: always beneath,
/// cropping the artwork as needed.
enum PosterInfoPlacement: String, Codable, CaseIterable { case fitted, below }

/// One widget's look, set in that widget's design.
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
    /// A hairline between the title and artist and the extra lines.
    var showRule = true
    var design = Font.Design.default
    var frameStyle = PosterFrameStyle.flat
    /// How far the moulding stands out (Framed and Gallery), 0...1.
    var depth: CGFloat = 0.5
    /// How deep the poster sits inside the frame: its inner shadow, 0...1.
    var recess: CGFloat = 0.4
    /// Glass over the poster, with a fixed reflection of `reflection` strength (0...1).
    var glass = false
    var reflection: CGFloat = 0.5
    /// Glossy: a polished moulding and clear glass. Matte: softer highlights, non-glare glass.
    var glossy = true
    var infoPlacement = PosterInfoPlacement.fitted
    /// The details area's share of the poster, 0 (smallest) ... 1 (largest).
    var infoSize: CGFloat = 0.5
    /// The type's size relative to the poster, 0.8 ... 1.3.
    var textScale: CGFloat = 1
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

/// Where everything sits on a poster of a given size. The frame band runs along the edge; inside it, the paper
/// (`paper`), and on the paper the artwork (`art`) and the details (`info`), both in paper coordinates.
/// The details keep title and artist at a readable size and drop the extra lines first when space runs out.
struct WallposterLayout: Equatable {
    enum Line: CaseIterable { case title, artist, rule, album, details }

    var frame: CGFloat = 0
    var paper: CGSize = .zero
    var padding: CGFloat = 0
    var art: CGRect = .zero
    var info: CGRect = .zero
    var titleSize: CGFloat = 0
    var lines: [Line] = []
    /// Details beside the artwork (a wide widget), bottom-aligned with it.
    var beside = false
    /// A poster taller than its cover is wide (Portrait): the cover stays square and the details are centered beneath.
    var portrait = false

    /// Artwork across the full width is fine up to this shape; past it the details go beside it (Fitted).
    static let widestArt: CGFloat = 1.6
    static let minTitle: CGFloat = 11

    var smallSize: CGFloat { max(8, (titleSize * 0.46).rounded()) }
    var ruleSpace: CGFloat { max(5, (titleSize * 0.3).rounded()) }

    init(size: CGSize, style: PosterStyle) {
        guard !style.artworkOnly else {
            paper = size
            art = CGRect(origin: .zero, size: size)
            return
        }
        let gallery = style.frame && style.frameStyle == .gallery
        // A gallery moulding is slim; its mat is the poster's paper, wider than a plain poster's margin.
        let thickness = gallery ? max(3, (style.frameThickness * 0.5).rounded()) : style.frameThickness
        frame = style.frame ? min(thickness, min(size.width, size.height) * 0.12) : 0
        paper = CGSize(width: size.width - frame * 2, height: size.height - frame * 2)
        padding = max(6, (min(paper.width, paper.height) * 0.05 * (gallery ? 1.6 : 1)).rounded())
        let content = CGRect(x: padding, y: padding, width: paper.width - padding * 2, height: paper.height - padding * 2)
        let gap = max(6, (padding * 0.8).rounded())
        let scale = min(max(style.textScale, 0.8), 1.3)

        // Beneath the artwork: the details take a share of the height, never less than title and artist need.
        let share = 0.2 + 0.22 * min(max(style.infoSize, 0), 1)
        titleSize = Self.clampTitle(min(content.width * 0.075, content.height * share * 0.34) * scale)
        let infoHeight = max(content.height * share, height(.title) + height(.artist))
        let artHeight = content.height - infoHeight - gap
        if style.infoPlacement == .below || content.width / max(artHeight, 1) <= Self.widestArt {
            // Never taller than wide: on a portrait poster the cover stays whole across the width, and the details
            // take the height it leaves. Every other size has less room than that, so nothing changes for them.
            let height = min(max(0, artHeight), content.width)
            portrait = height < artHeight
            art = CGRect(x: content.minX, y: content.minY, width: content.width, height: height)
            info = CGRect(x: content.minX, y: art.maxY + gap, width: content.width, height: portrait ? content.maxY - art.maxY - gap : infoHeight)
            // With height to spare, the title can be a size bigger.
            if portrait { titleSize = Self.clampTitle(content.width * 0.09 * scale) }
        } else {
            // Beside: square artwork at full height, the details in the column it leaves.
            beside = true
            let side = min(content.height, content.width * 0.55)
            art = CGRect(x: content.minX, y: content.minY, width: side, height: side)
            info = CGRect(x: art.maxX + gap * 1.5, y: content.minY, width: content.maxX - art.maxX - gap * 1.5, height: content.height)
            titleSize = Self.clampTitle(min(info.width * 0.085, content.height * 0.16) * scale)
        }
        fill(style)
        // A portrait poster's details sit centered in the room under the cover, not against it with paper below.
        if portrait {
            info.origin.y += max(0, (info.height - textHeight) / 2)
            info.size.height = textHeight
        }
    }

    private static func clampTitle(_ size: CGFloat) -> CGFloat { min(max(size.rounded(), minTitle), 40) }

    /// Title and artist first, shrinking the title only as far as `minTitle` to fit them; then each wanted extra
    /// line that fits, with the hairline above the first. Extra lines need width as well as height.
    private mutating func fill(_ style: PosterStyle) {
        while titleSize > Self.minTitle && height(.title) + height(.artist) > info.height { titleSize -= 1 }
        var room = info.height
        for line in [Line.title, .artist] where height(line) <= room {
            lines.append(line)
            room -= height(line)
        }
        guard lines.count == 2 else { return }
        let extras: [(Line, Bool, CGFloat)] = [(.album, style.showAlbum, 100), (.details, style.showDetails, 140)]
        for (line, wanted, minWidth) in extras where wanted && info.width >= minWidth {
            let rule = style.showRule && !lines.contains(.rule) ? height(.rule) : 0
            guard height(line) + rule <= room else { continue }
            if rule > 0 { lines.append(.rule) }
            lines.append(line)
            room -= height(line) + rule
        }
    }

    func height(_ line: Line) -> CGFloat {
        switch line {
        case .title: return (titleSize * 1.25).rounded(.up)
        case .artist: return (titleSize * 0.72 * 1.3).rounded(.up)
        case .rule: return ruleSpace * 2 + 0.5
        case .album, .details: return (smallSize * 1.5).rounded(.up)
        }
    }

    var textHeight: CGFloat { lines.map(height).reduce(0, +) }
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

extension PosterStyle {
    /// What the widget shows behind the poster, which is also where the system removes widget backgrounds: the
    /// frame's color, so the poster's edge is the widget's edge.
    var containerColor: NSColor {
        if artworkOnly { return .black }
        return frame ? frameColor : background.color(artwork: nil)
    }
}

/// The poster at whatever size it's given, edge to edge: the frame is the outermost band. In a widget the system
/// clips it to the widget's shape and the paper's corners follow that shape (`ContainerRelativeShape`).
/// Depth, glass and reflection are drawn, not lit: a fixed light from above, the same in every frame.
struct PosterView: View {
    let track: PosterTrack?
    let artwork: NSImage?
    let style: PosterStyle
    /// Desktop widgets are tinted while the desktop isn't in use (Widget style: Automatic; macOS renders them
    /// accented). The system then tints every fill, so an opaque paper turns pale and washes the type out: leave paper,
    /// frame and glass to the system's own background. The artwork keeps its colors (`fullColorInWidgets`).
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var tinted: Bool { renderingMode != .fullColor }

    var body: some View {
        GeometryReader { geo in poster(geo.size) }
    }

    @ViewBuilder
    private func poster(_ size: CGSize) -> some View {
        let l = WallposterLayout(size: size, style: style)
        if style.artworkOnly {
            artworkOnly(size)
        } else {
            let paper = style.background.color(artwork: track?.colorHex.flatMap(NSColor.init(hex:)))
            let ink = paper.isLight && !tinted ? Color(white: 0.08) : .white
            let gallery = l.frame > 0 && style.frameStyle == .gallery
            ZStack(alignment: .topLeading) {
                printed(l.art.size, gallery: gallery)
                    .offset(x: l.art.minX, y: l.art.minY)
                text(l, ink: ink)
                    .frame(width: l.info.width, height: l.info.height, alignment: l.beside ? .bottomLeading : .topLeading)
                    .offset(x: l.info.minX, y: l.info.minY)
            }
            .frame(width: l.paper.width, height: l.paper.height, alignment: .topLeading)
            .background(tinted ? .clear : Color(nsColor: paper))
            .overlay {
                if !tinted && l.frame > 0 && style.recess > 0 { Recess(depth: style.recess) }
            }
            .clipShape(ContainerRelativeShape())
            .padding(l.frame)
            .background {
                if l.frame > 0 && !tinted {
                    Moulding(color: style.frameColor, width: l.frame, depth: style.frameStyle == .flat ? 0 : style.depth,
                             glossy: style.glossy)
                }
            }
            .frame(width: size.width, height: size.height)
            // Over the whole widget, frame included: one pane of glass.
            .overlay {
                if !tinted && style.glass { Glass(text: Self.textRect(l), strength: style.reflection, glossy: style.glossy) }
            }
        }
    }

    /// Where the lines of type actually are, in the widget's coordinates.
    static func textRect(_ l: WallposterLayout) -> CGRect {
        let y = l.beside ? l.info.maxY - l.textHeight : l.info.minY
        return CGRect(x: l.frame + l.info.minX, y: l.frame + y, width: l.info.width, height: l.textHeight)
    }

    /// The cover filling the poster; on a wide widget, the cover at full height over a blurred fill of itself.
    private func artworkOnly(_ size: CGSize) -> some View {
        ZStack {
            if size.width > size.height * 1.3 {
                art(size).blur(radius: 24, opaque: true).overlay(Color.black.opacity(0.2))
                art(CGSize(width: size.height, height: size.height)).shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            } else {
                art(size)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    /// The artwork as a print on the paper: a faint edge, so light artwork doesn't bleed into light paper, and a
    /// soft shadow beneath it. In a gallery mat, the window's bevel: a bright cut edge, shaded on the lit side.
    @ViewBuilder
    private func printed(_ size: CGSize, gallery: Bool) -> some View {
        if gallery && !tinted {
            art(size)
                .overlay(Rectangle().stroke(LinearGradient(colors: [.black.opacity(0.28), .black.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .padding(2)
                .background(Rectangle().fill(Color(white: 0.98)).shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5))
                .padding(-2)
        } else {
            art(size)
                .overlay(Rectangle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: min(size.width, size.height) * 0.02, y: min(size.width, size.height) * 0.01)
        }
    }

    /// The cover filling `size`: cropped evenly to the shape when that isn't square.
    private func art(_ size: CGSize) -> some View {
        ZStack {
            if let artwork {
                Image(nsImage: artwork).resizable().interpolation(.high).fullColorInWidgets().aspectRatio(contentMode: .fill)
            } else {
                let tint = Color(nsColor: track?.colorHex.flatMap(NSColor.init(hex:)) ?? NSColor(srgbRed: 0.45, green: 0.42, blue: 0.62, alpha: 1))
                LinearGradient(colors: [tint, tint.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note").font(.system(size: min(size.width, size.height) * 0.3, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func text(_ l: WallposterLayout, ink: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(l.lines, id: \.self) { line in
                self.line(line, l, ink: ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, minHeight: l.height(line), maxHeight: l.height(line), alignment: .leading)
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
        case .rule:
            Rectangle().fill(ink.opacity(0.25)).frame(height: 0.5)
        case .album:
            Text((track?.album ?? "").uppercased()).font(small).tracking(l.smallSize * 0.12)
                .foregroundStyle(ink.opacity(0.75))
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

/// The frame, following the widget's shape. Flat (`depth` 0): a plain band. Raised: the face lighter toward the top,
/// its outer edge rounded over toward the light, and an inner lip stepping down to the poster, shaded on the lit
/// side. Glossy adds a polished highlight along the top of the face.
private struct Moulding: View {
    let color: NSColor
    let width: CGFloat
    let depth: CGFloat
    let glossy: Bool

    var body: some View {
        let shape = ContainerRelativeShape()
        let shine = glossy ? 1.0 : 0.5
        let lip = max(1, (width * 0.16).rounded())
        ZStack {
            shape.fill(Color(nsColor: color))
            if depth > 0 {
                shape.fill(LinearGradient(colors: [.white.opacity(0.18 * depth * shine), .clear, .black.opacity(0.24 * depth)],
                                          startPoint: .top, endPoint: .bottom))
                shape.inset(by: lip / 2)
                    .stroke(LinearGradient(colors: [.white.opacity(0.4 * depth * shine), .black.opacity(0.35 * depth)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: lip)
                shape.inset(by: width - lip / 2)
                    .stroke(LinearGradient(colors: [.black.opacity(0.45 * depth), .white.opacity(0.25 * depth * shine)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: lip)
                if glossy {
                    shape.inset(by: width * 0.35)
                        .stroke(.white.opacity(0.35 * depth), lineWidth: 0.75)
                        .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .center))
                }
            } else {
                // Flat, light from above: the inner edge sits in a little shadow.
                shape.inset(by: width - 0.5).stroke(.black.opacity(0.25), lineWidth: 1)
            }
        }
    }
}

/// The poster set back in its frame: the frame's shadow falling on it, deepest along the top and left.
private struct Recess: View {
    let depth: CGFloat

    var body: some View {
        ContainerRelativeShape().stroke(Color.black.opacity(0.5 * depth), lineWidth: 2 + 10 * depth)
            .blur(radius: 1 + 3 * depth)
            .offset(x: 1 * depth, y: 2.5 * depth)
            .mask(ContainerRelativeShape())
            .allowsHitTesting(false)
    }
}

/// Glass over the whole widget, frame and all, as one pane: a faint sheen from the top left, a diagonal reflection
/// across the full width, and the glass's edge catching the light along the widget's outline. Over the lines of type
/// the reflection is held to half strength so it never competes with them. A drawing, so it doesn't move.
private struct Glass: View {
    let text: CGRect
    let strength: CGFloat
    let glossy: Bool

    var body: some View {
        let s = strength * (glossy ? 1 : 0.45)
        let shape = ContainerRelativeShape()
        ZStack {
            LinearGradient(colors: [.white.opacity(0.1 * s), .clear], startPoint: .topLeading, endPoint: .center)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.16), .init(color: .white.opacity(0.32 * s), location: 0.24),
                .init(color: .white.opacity(0.08 * s), location: 0.34), .init(color: .clear, location: 0.4),
                .init(color: .white.opacity(0.12 * s), location: 0.47), .init(color: .clear, location: 0.52),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
                .blur(radius: glossy ? 0 : 4)
                .mask {
                    ZStack(alignment: .topLeading) {
                        Color.white
                        Color.black.opacity(0.5).frame(width: text.width, height: text.height).offset(x: text.minX, y: text.minY)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                }
            shape.inset(by: 0.5)
                .stroke(LinearGradient(colors: [.white.opacity(0.35 * s), .clear, .black.opacity(0.12 * s)],
                                       startPoint: .top, endPoint: .bottom), lineWidth: 1)
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}
