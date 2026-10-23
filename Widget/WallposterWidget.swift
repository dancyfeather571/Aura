import AppIntents
import SwiftUI
import WidgetKit

// The Wallposter widget: Right-click the desktop › Edit Widgets › Auralis. Each widget has its own look (its
// configuration intent); the song comes from Auralis through the app group container (`WallposterShare`).

@main
struct AuralisWidgets: WidgetBundle {
    var body: some Widget { WallposterWidget() }
}

struct WallposterWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WallposterShare.kind, intent: WallposterIntent.self, provider: WallposterProvider()) { entry in
            PosterView(track: entry.track, artwork: entry.artwork, style: entry.style)
                .containerBackground(for: .widget) { Color(nsColor: entry.style.containerColor) }
        }
        .configurationDisplayName("Wallposter")
        .description("The album that's playing, as a poster.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        // The poster runs to the widget's edge; its frame and paper are its margins.
        .contentMarginsDisabled()
    }
}

struct WallposterEntry: TimelineEntry {
    let date: Date
    let track: PosterTrack?
    let artwork: NSImage?
    let style: PosterStyle
}

/// One entry and no schedule: Auralis asks for a reload when the song changes.
struct WallposterProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> WallposterEntry {
        WallposterEntry(date: .now, track: .sample, artwork: nil, style: PosterStyle())
    }

    func snapshot(for configuration: WallposterIntent, in context: Context) async -> WallposterEntry {
        entry(configuration, preview: context.isPreview)
    }

    func timeline(for configuration: WallposterIntent, in context: Context) async -> Timeline<WallposterEntry> {
        Timeline(entries: [entry(configuration, preview: context.isPreview)], policy: .never)
    }

    private func entry(_ configuration: WallposterIntent, preview: Bool) -> WallposterEntry {
        let state = WallposterShare.read()
        return WallposterEntry(date: .now, track: state?.track ?? (preview ? .sample : nil),
                               artwork: state.flatMap { WallposterShare.artwork($0) }, style: configuration.style)
    }
}

// MARK: - Configuration

struct WallposterIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Wallposter"
    static var description = IntentDescription("Choose how this poster looks.")

    @Parameter(title: "Artwork Only", default: false)
    var artworkOnly: Bool

    @Parameter(title: "Background", default: .paper)
    var background: PosterBackgroundOption

    @Parameter(title: "Frame", default: true)
    var frame: Bool

    @Parameter(title: "Frame Color", default: .black)
    var frameColor: FrameColorOption

    @Parameter(title: "Frame Thickness", default: 8, controlStyle: .slider, inclusiveRange: (2, 24))
    var frameThickness: Double

    @Parameter(title: "Typeface", default: .system)
    var typeface: TypefaceOption

    @Parameter(title: "Album Name", default: true)
    var showAlbum: Bool

    @Parameter(title: "Length and Player", default: true)
    var showDetails: Bool

    var style: PosterStyle {
        PosterStyle(frame: frame, frameThickness: frameThickness.rounded(), frameColor: frameColor.color, background: background.value,
                    artworkOnly: artworkOnly, showAlbum: showAlbum, showDetails: showDetails, design: typeface.design)
    }
}

enum PosterBackgroundOption: String, AppEnum {
    case paper, white, black, artwork

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Background"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .paper: "Paper", .white: "White", .black: "Black", .artwork: "Artwork Color",
    ]
    var value: PosterBackground { PosterBackground(rawValue: rawValue) ?? .paper }
}

/// Frames as they come from a framer. App Intents have no color parameter, so these are presets.
enum FrameColorOption: String, AppEnum {
    case black, graphite, white, oak, walnut, brass

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Frame Color"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .black: "Black", .graphite: "Graphite", .white: "White", .oak: "Natural Oak", .walnut: "Walnut", .brass: "Brass",
    ]

    var color: NSColor {
        switch self {
        case .black: return NSColor(hex: "#1C1C1E")!
        case .graphite: return NSColor(hex: "#5A5B5F")!
        case .white: return NSColor(hex: "#F7F6F2")!
        case .oak: return NSColor(hex: "#C8A57A")!
        case .walnut: return NSColor(hex: "#5C3D2B")!
        case .brass: return NSColor(hex: "#B5A06A")!
        }
    }
}

enum TypefaceOption: String, AppEnum {
    case system, serif, rounded

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Typeface"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.system: "System", .serif: "Serif", .rounded: "Rounded"]

    var design: Font.Design {
        switch self {
        case .system: return .default
        case .serif: return .serif
        case .rounded: return .rounded
        }
    }
}

extension PosterStyle {
    /// What the system shows behind the poster, and alone where it removes widget backgrounds.
    var containerColor: NSColor {
        if artworkOnly { return .black }
        return frame ? frameColor : background.color(artwork: nil)
    }
}
