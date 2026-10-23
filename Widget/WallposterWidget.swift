import AppIntents
import SwiftUI
import WidgetKit

// The Wallposter widget: Right-click the desktop › Edit Widgets › Auralis. Each widget shows the design chosen in
// its configuration (`WallposterIntent`, shared with the app); designs and the song come from Auralis through the app
// group container (`WallposterDesigns`, `WallposterShare`).

@main
struct AuralisWidgets: WidgetBundle {
    var body: some Widget { WallposterWidget() }
}

struct WallposterWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WallposterShare.kind, intent: WallposterIntent.self, provider: WallposterProvider()) { entry in
            WallposterEntryView(entry: entry)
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
    /// `nil` in the gallery and placeholders.
    var designID: String? = nil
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
        let id = configuration.design?.id
        return WallposterEntry(date: .now, track: state?.track ?? (preview ? .sample : nil),
                               artwork: state.flatMap { WallposterShare.artwork($0) }, style: WallposterDesigns.design(id).style,
                               designID: id)
    }
}

extension PosterStyle {
    /// What the system shows behind the poster, and alone where it removes widget backgrounds.
    var containerColor: NSColor {
        if artworkOnly { return .black }
        return frame ? frameColor : background.color(artwork: nil)
    }
}

/// Clicking the poster opens its design in Auralis.
private struct WallposterEntryView: View {
    let entry: WallposterEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        PosterView(track: entry.track, artwork: entry.artwork, style: entry.style)
            .containerBackground(for: .widget) {
                if PosterScene(size: family.posterSize, style: entry.style).fills {
                    Color(nsColor: entry.style.containerColor)
                } else {
                    PosterWall()
                }
            }
            .widgetURL(WallposterLink.edit(design: entry.designID, family: family))
    }
}
