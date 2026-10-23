import AppIntents
import AppKit
import SwiftUI
import WidgetKit

// Wallposter designs: each widget picks one in its own configuration (Edit “Wallposter”), and Auralis's editor
// changes a design's look. Designs live in the app group container, because WidgetKit gives an app no way to
// change a widget's configuration and no identity for a widget beyond its configuration and size.
//
// A widget that hasn't chosen a design shows the Default design. WidgetKit doesn't store a default it was given (it
// asks the query again on every read), so a per-widget default ID wouldn't stay the same; Default is one fixed ID.
// Choosing New Design in Edit “Wallposter” stores that widget's own design ID. The editor counts the widgets showing
// the design it's editing and says when Done changes more than one.

enum PosterTypeface: String, Codable, CaseIterable {
    case system, serif, rounded

    var design: Font.Design {
        switch self {
        case .system: return .default
        case .serif: return .serif
        case .rounded: return .rounded
        }
    }

    var title: String {
        switch self {
        case .system: return "System"
        case .serif: return "Serif"
        case .rounded: return "Rounded"
        }
    }
}

/// One design as stored. A design that was never saved looks like `PosterDesign()`.
struct PosterDesign: Codable, Equatable {
    /// Assigned on first save, for its name.
    var number = 0
    var frame = true
    var frameThickness = 8.0
    var frameHex = "#1C1C1E"
    var background = PosterBackground.paper
    var artworkOnly = false
    var showAlbum = true
    var showDetails = true
    var typeface = PosterTypeface.system
    var frameStyle = PosterFrameStyle.flat
    var depth = 0.5
    var recess = 0.4
    var glass = false
    var reflection = 0.5
    var glossy = true
    var infoPlacement = PosterInfoPlacement.fitted
    var infoSize = 0.5
    var textScale = 1.0
    var showRule = true

    static let thicknessRange = 2.0...24.0
    /// Framers' stock; any other color can be picked too.
    static let frameColors: [(name: String, hex: String)] = [
        ("Black", "#1C1C1E"), ("Graphite", "#5A5B5F"), ("White", "#F7F6F2"), ("Natural Oak", "#C8A57A"),
        ("Walnut", "#5C3D2B"), ("Brass", "#B5A06A"),
    ]

    var style: PosterStyle {
        PosterStyle(frame: frame, frameThickness: frameThickness.rounded(), frameColor: NSColor(hex: frameHex) ?? .black,
                    background: background, artworkOnly: artworkOnly, showAlbum: showAlbum, showDetails: showDetails,
                    showRule: showRule, design: typeface.design, frameStyle: frameStyle, depth: depth, recess: recess,
                    glass: glass, reflection: reflection, glossy: glossy, infoPlacement: infoPlacement, infoSize: infoSize,
                    textScale: textScale)
    }

    var name: String { number > 0 ? "Poster \(number)" : "New Design" }

    /// The design of every widget that hasn't chosen one.
    static let defaultID = "default"

    static func name(id: String, _ design: PosterDesign?) -> String {
        id == defaultID ? "Default" : design?.name ?? "New Design"
    }

    var summary: String {
        if artworkOnly { return "Artwork only" }
        let color = Self.frameColors.first { $0.hex.caseInsensitiveCompare(frameHex) == .orderedSame }?.name ?? "Custom"
        let frameName = frameStyle == .flat ? "frame" : "\(frameStyle.title.lowercased()) frame"
        return [background.title, frame ? "\(color) \(frameName)" : "No frame", glass ? "glass" : nil,
                typeface == .system ? nil : typeface.title].compactMap { $0 }.joined(separator: ", ")
    }

    // Older files keep working as fields are added.
    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PosterDesign()
        number = try c.decodeIfPresent(Int.self, forKey: .number) ?? d.number
        frame = try c.decodeIfPresent(Bool.self, forKey: .frame) ?? d.frame
        frameThickness = try c.decodeIfPresent(Double.self, forKey: .frameThickness) ?? d.frameThickness
        frameHex = try c.decodeIfPresent(String.self, forKey: .frameHex) ?? d.frameHex
        background = (try? c.decodeIfPresent(PosterBackground.self, forKey: .background)) ?? d.background
        artworkOnly = try c.decodeIfPresent(Bool.self, forKey: .artworkOnly) ?? d.artworkOnly
        showAlbum = try c.decodeIfPresent(Bool.self, forKey: .showAlbum) ?? d.showAlbum
        showDetails = try c.decodeIfPresent(Bool.self, forKey: .showDetails) ?? d.showDetails
        typeface = (try? c.decodeIfPresent(PosterTypeface.self, forKey: .typeface)) ?? d.typeface
        frameStyle = (try? c.decodeIfPresent(PosterFrameStyle.self, forKey: .frameStyle)) ?? d.frameStyle
        depth = try c.decodeIfPresent(Double.self, forKey: .depth) ?? d.depth
        recess = try c.decodeIfPresent(Double.self, forKey: .recess) ?? d.recess
        glass = try c.decodeIfPresent(Bool.self, forKey: .glass) ?? d.glass
        reflection = try c.decodeIfPresent(Double.self, forKey: .reflection) ?? d.reflection
        glossy = try c.decodeIfPresent(Bool.self, forKey: .glossy) ?? d.glossy
        infoPlacement = (try? c.decodeIfPresent(PosterInfoPlacement.self, forKey: .infoPlacement)) ?? d.infoPlacement
        infoSize = try c.decodeIfPresent(Double.self, forKey: .infoSize) ?? d.infoSize
        textScale = try c.decodeIfPresent(Double.self, forKey: .textScale) ?? d.textScale
        showRule = try c.decodeIfPresent(Bool.self, forKey: .showRule) ?? d.showRule
    }
}

extension PosterFrameStyle {
    var title: String {
        switch self {
        case .flat: return "Flat"
        case .framed: return "Framed"
        case .gallery: return "Gallery"
        }
    }
}

extension PosterBackground {
    var title: String {
        switch self {
        case .paper: return "Paper"
        case .white: return "White"
        case .black: return "Black"
        case .artwork: return "Artwork Color"
        }
    }
}

/// The designs file, keyed by design ID. Auralis writes it; the widget extension reads it.
enum WallposterDesigns {
    static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WallposterShare.appGroup)?
            .appendingPathComponent("WallposterDesigns.json")
    }

    static func load(from file: URL? = file) -> [String: PosterDesign] {
        guard let file, let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: PosterDesign].self, from: data)) ?? [:]
    }

    static func design(_ id: String?, from file: URL? = file) -> PosterDesign {
        id.flatMap { load(from: file)[$0] } ?? PosterDesign()
    }

    /// Saves one design, leaving every other as it was. Returns it as saved (numbered on its first save).
    @discardableResult
    static func save(_ design: PosterDesign, id: String, to file: URL? = file) throws -> PosterDesign {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        var all = load(from: file)
        var design = design
        if design.number == 0 && id != PosterDesign.defaultID { design.number = (all.values.map(\.number).max() ?? 0) + 1 }
        all[id] = design
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try encoder.encode(all).write(to: file, options: .atomic)
        return design
    }
}

/// Clicking a widget opens its design in Auralis's editor, previewed at that widget's size.
enum WallposterLink {
    static func edit(design: String?, family: WidgetFamily) -> URL {
        var c = URLComponents()
        c.scheme = "auralis"
        c.host = "wallposter"
        c.path = "/edit"
        c.queryItems = [URLQueryItem(name: "family", value: family.name)] + (design.map { [URLQueryItem(name: "design", value: $0)] } ?? [])
        return c.url!
    }

    static func parse(_ url: URL) -> (design: String?, family: WidgetFamily)? {
        guard url.scheme == "auralis", url.host == "wallposter", url.path == "/edit",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let family = items.first { $0.name == "family" }?.value.flatMap(WidgetFamily.init(name:)) ?? .systemLarge
        return (items.first { $0.name == "design" }?.value, family)
    }
}

extension WidgetFamily {
    /// Every size Wallposter offers; the portrait one from macOS 27.
    static var posterFamilies: [WidgetFamily] {
        var all: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge]
        if #available(macOS 27.0, *) { all.append(.systemExtraLargePortrait) }
        return all
    }

    var isPortraitPoster: Bool {
        if #available(macOS 27.0, *) { return self == .systemExtraLargePortrait }
        return false
    }

    var name: String {
        if isPortraitPoster { return "extraLargePortrait" }
        switch self {
        case .systemSmall: return "small"
        case .systemMedium: return "medium"
        case .systemExtraLarge: return "extraLarge"
        default: return "large"
        }
    }

    init?(name: String) {
        guard let family = Self.posterFamilies.first(where: { $0.name == name }) else { return nil }
        self = family
    }

    var title: String {
        if isPortraitPoster { return "Portrait" }
        switch self {
        case .systemSmall: return "Small"
        case .systemMedium: return "Medium"
        case .systemExtraLarge: return "Extra Large"
        default: return "Large"
        }
    }

    /// The widget's size on the desktop, in points. macOS varies these slightly by display; close enough to lay
    /// the preview out as the widget will be.
    var posterSize: CGSize {
        if isPortraitPoster { return CGSize(width: 344, height: 704) } // As macOS 27.0.1 lays it out (chronod).
        switch self {
        case .systemSmall: return CGSize(width: 170, height: 170)
        case .systemMedium: return CGSize(width: 364, height: 170)
        case .systemExtraLarge: return CGSize(width: 761, height: 382)
        default: return CGSize(width: 364, height: 382)
        }
    }
}

// MARK: - Widget configuration

struct WallposterIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Wallposter"
    static var description = IntentDescription("Choose this poster's design. Click the poster to customize it in Auralis.")
    static var isDiscoverable = false

    @Parameter(title: "Design")
    var design: PosterDesignEntity?
}

struct PosterDesignEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Design"
    static var defaultQuery = PosterDesignQuery()

    let id: String
    let name: String
    let summary: String

    init(id: String, design: PosterDesign?) {
        self.id = id
        name = PosterDesign.name(id: id, design)
        summary = design?.summary ?? "Customize it in Auralis"
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(summary)") }

    /// A design no widget has yet.
    static func fresh() -> PosterDesignEntity { PosterDesignEntity(id: UUID().uuidString, design: nil) }
}

struct PosterDesignQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [PosterDesignEntity] {
        let all = WallposterDesigns.load()
        return identifiers.map { PosterDesignEntity(id: $0, design: all[$0]) }
    }

    /// Default, the saved designs, then a new one: choosing it gives a widget a design of its own.
    func suggestedEntities() async throws -> [PosterDesignEntity] {
        let all = WallposterDesigns.load()
        let saved = all.filter { $0.key != PosterDesign.defaultID }.sorted { $0.value.number < $1.value.number }
        return [PosterDesignEntity(id: PosterDesign.defaultID, design: all[PosterDesign.defaultID])]
            + saved.map { PosterDesignEntity(id: $0.key, design: $0.value) } + [.fresh()]
    }

    /// Fixed, because WidgetKit asks again on every read rather than storing it.
    func defaultResult() async -> PosterDesignEntity? {
        PosterDesignEntity(id: PosterDesign.defaultID, design: WallposterDesigns.load()[PosterDesign.defaultID])
    }
}
