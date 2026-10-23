import AppKit
import SwiftUI

// Wallposter: the album that's playing as a printed poster on the desktop. Artwork near the top, editorial type
// below, an optional frame around it. A widget window like the others, so dragging, the resize grip, click-through,
// layers, Spaces and each display's saved placement all come from `WidgetWindowController`.

enum PosterBackground: String, Codable, CaseIterable { case paper, white, black, artwork, glass }

struct WallposterSettings: Codable, Equatable {
    /// On the desktop, behind app windows, like a poster on the wall.
    var window = WidgetWindowSettings(enabled: false, layer: .desktop, cornerRadius: 2)
    var width = 300.0
    var height = 420.0
    var frame = true
    var frameThickness = 10.0
    var frameHex = "#1C1C1E"
    var background = PosterBackground.paper
    /// 0 = flat against the desktop.
    var shadow = 0.5
    /// Just the cover: no frame, no type. Square, `width` on a side.
    var artworkOnly = false
    /// Each extra line appears only when the poster has room for it.
    var showAlbum = true
    var showDetails = true

    static let widthRange = 140.0...900.0
    static let heightRange = 160.0...1200.0
    static let frameRange = 1.0...40.0
    static let cornerRange = 0.0...24.0

    var contentSize: CGSize { artworkOnly ? CGSize(width: width, height: width) : CGSize(width: width, height: height) }

    /// Dragging the grip by `delta` from these settings. Artwork-only stays square, following the larger drag axis.
    func resized(by delta: CGSize) -> WallposterSettings {
        func clamp(_ v: Double, _ r: ClosedRange<Double>) -> Double { min(max(v, r.lowerBound), r.upperBound).rounded() }
        var s = self
        if artworkOnly {
            s.width = clamp(width + max(delta.width, delta.height), Self.widthRange)
        } else {
            s.width = clamp(width + delta.width, Self.widthRange)
            s.height = clamp(height + delta.height, Self.heightRange)
        }
        return s
    }

    mutating func resetLayout() {
        window.placement = nil
        width = Self().width
        height = Self().height
    }
}

/// Where everything sits for a poster size. Whitespace and type grow with the poster; lines beyond title and artist
/// appear only once there's room for them, and when even those don't fit the poster becomes artwork alone.
struct WallposterLayout: Equatable {
    enum Line: CaseIterable { case title, artist, album, details }

    var frame: CGFloat = 0
    var padding: CGFloat = 0
    var artSide: CGFloat = 0
    var gap: CGFloat = 0
    var titleSize: CGFloat = 0
    var lines: [Line] = []

    var smallSize: CGFloat { max(8, (titleSize * 0.46).rounded()) }
    /// Either side of the hairline rule above the album name.
    var ruleSpace: CGFloat { max(6, (gap * 0.6).rounded()) }

    init(_ p: WallposterSettings) {
        let size = p.contentSize
        guard !p.artworkOnly else { artSide = size.width; return }
        frame = p.frame ? min(p.frameThickness, min(size.width, size.height) * 0.12) : 0
        let inner = CGSize(width: size.width - frame * 2, height: size.height - frame * 2)
        padding = max(8, (min(inner.width, inner.height) * 0.075).rounded())
        let contentWidth = inner.width - padding * 2
        let contentHeight = inner.height - padding * 2
        gap = (padding * 0.8).rounded()
        titleSize = min(max((contentWidth * 0.075).rounded(), 11), 36)
        let required = height(.title) + height(.artist) + gap
        // A short poster shrinks the artwork for the title and artist, but not below half its width.
        artSide = min(contentWidth, contentHeight - required)
        guard artSide >= contentWidth * 0.5 else {
            artSide = max(0, min(contentWidth, contentHeight))
            return
        }
        lines = [.title, .artist]
        var room = contentHeight - artSide - required
        // Small type on a narrow poster crowds it: extra lines need width as well as height.
        let optional: [(Line, Bool, CGFloat)] = [(.album, p.showAlbum, 160), (.details, p.showDetails, 220)]
        for (line, wanted, minWidth) in optional where wanted && inner.width >= minWidth && height(line) <= room {
            lines.append(line)
            room -= height(line)
        }
    }

    func height(_ line: Line) -> CGFloat {
        switch line {
        case .title: return (titleSize * 1.25).rounded(.up)
        case .artist: return (titleSize * 0.72 * 1.3).rounded(.up)
        // The album line carries the hairline rule above it.
        case .album: return (smallSize * 1.5 + ruleSpace * 2 + 0.5).rounded(.up)
        case .details: return (smallSize * 1.5).rounded(.up)
        }
    }
}

extension PosterBackground {
    /// `nil` for glass, which follows light and dark mode.
    func color(artwork: NSColor?) -> NSColor? {
        switch self {
        case .paper: return NSColor(srgbRed: 0.953, green: 0.937, blue: 0.906, alpha: 1)
        case .white: return .white
        case .black: return NSColor(srgbRed: 0.07, green: 0.07, blue: 0.075, alpha: 1)
        case .artwork: return (artwork ?? .darkGray).blended(withFraction: 0.35, of: .black)
        case .glass: return nil
        }
    }

    var title: String {
        switch self {
        case .paper: return "Paper"
        case .white: return "White"
        case .black: return "Black"
        case .artwork: return "Artwork color"
        case .glass: return "Glass"
        }
    }
}

extension NSColor {
    /// Dark ink reads on it (relative luminance above the midpoint).
    var isLight: Bool {
        guard let c = usingColorSpace(.sRGB) else { return false }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent > 0.55
    }
}

/// The poster itself, without window chrome: also the Settings preview.
struct PosterContent: View {
    let session: MusicSessionManager
    let poster: WallposterSettings
    let design: Font.Design
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let l = WallposterLayout(poster)
        let size = poster.contentSize
        let radius = min(poster.window.cornerRadius, WallposterSettings.cornerRange.upperBound)
        if poster.artworkOnly {
            artwork(l.artSide).clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            let paper = poster.background.color(artwork: session.artworkColor)
            let ink: Color = paper.map { $0.isLight ? Color(white: 0.08) : .white } ?? .primary
            let innerRadius = max(0, radius - l.frame)
            ZStack {
                if poster.background == .glass {
                    BackdropView(style: .glass, cornerRadius: innerRadius)
                } else if let paper {
                    Color(nsColor: paper)
                }
                VStack(alignment: .leading, spacing: 0) {
                    artwork(l.artSide)
                        .frame(maxWidth: .infinity)
                        // A print's faint edge, so light artwork doesn't bleed into light paper.
                        .overlay(Rectangle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5).frame(width: l.artSide, height: l.artSide))
                    if !l.lines.isEmpty {
                        text(l, ink: ink).padding(.top, l.gap)
                    }
                    Spacer(minLength: 0)
                }
                .padding(l.padding)
            }
            .clipShape(RoundedRectangle(cornerRadius: innerRadius, style: .continuous))
            .padding(l.frame)
            .background {
                if l.frame > 0 {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Color(nsColor: NSColor(hex: poster.frameHex) ?? .black))
                        // Light from above: the frame's lower inner edge sits in a little shadow.
                        .overlay(RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                            .strokeBorder(.black.opacity(0.25), lineWidth: 1).padding(l.frame - 1))
                }
            }
            .frame(width: size.width, height: size.height)
        }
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
        let current = session.current
        let small = Font.system(size: l.smallSize, weight: .semibold, design: design)
        switch line {
        case .title:
            Text(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing")
                .font(.system(size: l.titleSize, weight: .bold, design: design))
                .tracking(-l.titleSize * 0.015)
                .foregroundStyle(ink)
        case .artist:
            Text(current.map { $0.artist ?? $0.appName } ?? "Auralis")
                .font(.system(size: (l.titleSize * 0.72).rounded(), design: design))
                .foregroundStyle(ink.opacity(0.7))
        case .album:
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(ink.opacity(0.25)).frame(height: 0.5).padding(.vertical, l.ruleSpace)
                Text((current?.album ?? "").uppercased()).font(small).tracking(l.smallSize * 0.12)
                    .foregroundStyle(ink.opacity(0.75))
            }
        case .details:
            Text(details(current)).font(small.weight(.regular)).tracking(l.smallSize * 0.12).monospacedDigit()
                .foregroundStyle(ink.opacity(0.5))
        }
    }

    private func details(_ s: PlaybackSnapshot?) -> String {
        guard let s else { return "" }
        return ([s.duration.map(ProgressBar.format)] + [s.appName.uppercased()]).compactMap { $0 }.joined(separator: "  ·  ")
    }

    private func artwork(_ side: CGFloat) -> some View {
        ZStack {
            if let image = session.artwork(side: side, scale: displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .id(session.current?.artworkKey)
                    .transition(.opacity)
            } else {
                Rectangle().fill(Color(white: 0.5).opacity(0.18))
                Image(systemName: "music.note").font(.system(size: side * 0.3, weight: .ultraLight)).foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipped()
    }
}

struct WallposterView: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let ui: WidgetUIState
    let actions: WidgetActions
    let margin: CGFloat

    var body: some View {
        let s = store.settings
        let p = s.wallposter
        let k = p.shadow
        ZStack {
            InteractionLayer(ui: ui, actions: actions)
            PosterContent(session: session, poster: p, design: Typography(s, side: 0).design)
                .allowsHitTesting(false)
        }
        .frame(width: p.contentSize.width, height: p.contentSize.height)
        .overlay(alignment: .bottomTrailing) {
            if ui.hovering && !p.window.locked {
                ResizeGrip(actions: actions).frame(width: 16, height: 16).padding(4).transition(.opacity)
            }
        }
        // A contact shadow plus a soft, wider one: hung slightly off the wall.
        .shadow(color: .black.opacity(0.22 * k), radius: 2 * k, y: 1 * k)
        .shadow(color: .black.opacity(0.35 * k), radius: 18 * k, y: 9 * k)
        .padding(margin)
        .animation(s.animation(), value: ui.hovering)
    }
}

final class WallposterController: WidgetWindowController {
    init(store: SettingsStore, session: MusicSessionManager) {
        // The margin holds the widest shadow (radius 18 + offset 9).
        super.init(name: "Wallposter", store: store, session: session, settingsPath: \.wallposter.window, margin: 32)
        setContent(WallposterView(session: session, store: store, ui: ui, actions: actions, margin: margin))
        apply()
    }

    override func contentSize(_ settings: Settings) -> CGSize { settings.wallposter.contentSize }

    override func resize(from start: Settings, delta: CGSize) {
        let resized = start.wallposter.resized(by: delta)
        store.settings.wallposter.width = resized.width
        store.settings.wallposter.height = resized.height
    }

    override func resetLayout(_ settings: inout Settings) { settings.wallposter.resetLayout() }

    override func addMenuItems(to menu: NSMenu) {
        let p = store.settings.wallposter
        menu.addItem(ClosureMenuItem("Artwork Only", checked: p.artworkOnly) { [weak self] in self?.store.settings.wallposter.artworkOnly.toggle() })
        if !p.artworkOnly {
            menu.addItem(ClosureMenuItem("Show Frame", checked: p.frame) { [weak self] in self?.store.settings.wallposter.frame.toggle() })
        }
    }
}
