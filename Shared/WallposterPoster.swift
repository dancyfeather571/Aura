import AppKit
import SwiftUI
import WidgetKit

// Wallposter: the album that's playing as a printed poster. Artwork near the top, editorial type below, an optional
// frame around it. Built into both Auralis (the Settings preview) and the WidgetKit extension that shows it, so it
// knows nothing about the app's session or settings: a track, its artwork and a style go in.

enum PosterBackground: String, Codable, CaseIterable { case paper, white, black, artwork }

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
        frame = style.frame ? min(style.frameThickness, min(size.width, size.height) * 0.12) : 0
        let inner = CGSize(width: size.width - frame * 2, height: size.height - frame * 2)
        padding = max(8, (min(inner.width, inner.height) * 0.075).rounded())
        let content = CGSize(width: inner.width - padding * 2, height: inner.height - padding * 2)
        gap = (padding * 0.8).rounded()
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

/// The poster at whatever size it's given. In a widget the system clips it to the widget's shape; the poster's
/// own corners inside the frame follow that shape (`ContainerRelativeShape`).
struct PosterView: View {
    let track: PosterTrack?
    let artwork: NSImage?
    let style: PosterStyle
    /// Desktop widgets are tinted while the desktop isn't in use (Widget style: Automatic; macOS renders them
    /// accented). The system then tints every fill, so an opaque paper turns pale and washes the type out: leave paper
    /// and frame to the system's own background. The artwork keeps its colors (`fullColorInWidgets`).
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        GeometryReader { geo in poster(geo.size) }
    }

    @ViewBuilder
    private func poster(_ size: CGSize) -> some View {
        let l = WallposterLayout(size: size, style: style)
        if style.artworkOnly {
            artworkOnly(size, side: l.artSide)
        } else {
            let vibrant = renderingMode != .fullColor
            let paper = style.background.color(artwork: track?.colorHex.flatMap(NSColor.init(hex:)))
            let ink = paper.isLight && !vibrant ? Color(white: 0.08) : .white
            ZStack {
                if l.lines.isEmpty {
                    printed(l.artSide)
                } else if l.horizontal {
                    HStack(alignment: .bottom, spacing: l.gap) {
                        printed(l.artSide)
                        text(l, ink: ink).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        printed(l.artSide)
                        text(l, ink: ink).frame(width: l.artSide).padding(.top, l.gap)
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(l.padding)
            .background(vibrant ? .clear : Color(nsColor: paper))
            .clipShape(ContainerRelativeShape())
            .padding(l.frame)
            .background {
                if l.frame > 0 && !vibrant {
                    ZStack {
                        Color(nsColor: style.frameColor)
                        // Light from above: the frame's inner edge sits in a little shadow.
                        ContainerRelativeShape().strokeBorder(.black.opacity(0.25), lineWidth: 1).padding(l.frame - 1)
                    }
                }
            }
        }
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
    /// soft shadow beneath it.
    private func printed(_ side: CGFloat) -> some View {
        art(side)
            .overlay(Rectangle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: side * 0.02, y: side * 0.01)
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
