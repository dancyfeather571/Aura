import AppKit
import Carbon.HIToolbox
import Observation

enum TextPlacement: String, Codable, CaseIterable { case overlay, below, hidden }
enum ControlsMode: String, Codable, CaseIterable { case hover, always, never }
enum WindowLayer: String, Codable, CaseIterable { case desktop, normal, floating }
enum DockAlignment: String, Codable, CaseIterable { case trailing, leading, center }
enum BackgroundStyle: String, Codable, CaseIterable { case glass, material, solid, clear }
enum Theme: String, Codable, CaseIterable { case system, light, dark }
enum FontStyle: String, Codable, CaseIterable { case standard, rounded, serif, monospaced }
enum ControlStyle: String, Codable, CaseIterable { case standard, minimal, bold, rounded, filled }
/// Floating: an ordinary widget window (its Layer setting applies). Desktop: part of the desktop, just above the
/// desktop icons and behind every app window, never over full-screen apps.
enum MiniPlayerMode: String, Codable, CaseIterable { case floating, desktop }

/// The position and size of the Mini Player mode not in use, swapped back in when that mode returns.
struct ParkedLayout: Codable, Equatable {
    var placement: SavedPlacement?
    var size: Double?
}

extension MiniPlayerLayout {
    /// The layouts that work as a desktop icon: artwork or a disc, nothing else.
    static let desktopLayouts: [MiniPlayerLayout] = [.square, .rounded, .cd, .spinningCD, .vinyl, .spinningVinyl]
}

enum MiniPlayerLayout: String, Codable, CaseIterable {
    case square, rounded, cd, spinningCD, vinyl, spinningVinyl, horizontal, horizontalSlim, vertical, minimal, simple
}
enum MiniPlayerBackground: String, Codable, CaseIterable { case artwork, frosted, liquidGlass, gradientBlur, solid, transparent }
enum VisualizerStyle: String, Codable, CaseIterable { case bars, waveform, dots, lines }
/// `inline` sits beside the title; `bottom` is a strip along the widget's bottom edge; `background` fills it, faintly.
enum VisualizerPlacement: String, Codable, CaseIterable { case inline, bottom, background }
enum VisualizerColor: String, Codable, CaseIterable { case artwork, systemAccent, custom }
enum SecondaryAction: String, Codable, CaseIterable, Identifiable {
    case shuffle, loop, favorite, volume, link
    var id: String { rawValue }
}

/// Optional buttons either side of Previous / Play-Pause / Next. Each action appears once: the editor moves an
/// action rather than copying it, and there's no use for two identical buttons.
struct SecondaryButtons: Codable, Equatable, Hashable {
    var left: [SecondaryAction] = []
    var right: [SecondaryAction] = []

    static let maxPerSide = 5

    var isEmpty: Bool { left.isEmpty && right.isEmpty }
    var placed: [SecondaryAction] { left + right }

    /// Drops repeats (left wins) and anything past five a side, whatever was stored.
    var normalized: SecondaryButtons {
        var seen = Set<SecondaryAction>()
        let l = left.filter { seen.insert($0).inserted }.prefix(Self.maxPerSide)
        let r = right.filter { seen.insert($0).inserted }.prefix(Self.maxPerSide)
        return SecondaryButtons(left: Array(l), right: Array(r))
    }

    // MARK: Editing. Order runs left to right through the transport buttons, which sit between the sides.

    mutating func add(_ action: SecondaryAction, left toLeft: Bool) {
        guard !placed.contains(action) else { return }
        if toLeft, left.count < Self.maxPerSide { left.insert(action, at: 0) }
        if !toLeft, right.count < Self.maxPerSide { right.append(action) }
    }

    mutating func remove(_ action: SecondaryAction) {
        left.removeAll { $0 == action }
        right.removeAll { $0 == action }
    }

    /// One step left (-1) or right (+1); stepping past the transport buttons moves to the other side.
    func moved(_ action: SecondaryAction, by step: Int) -> SecondaryButtons? {
        var slots: [SecondaryAction?] = left + [nil] + right
        guard let i = slots.firstIndex(of: action), slots.indices.contains(i + step) else { return nil }
        slots.swapAt(i, i + step)
        let split = slots.firstIndex(of: nil)!
        let result = SecondaryButtons(left: slots[..<split].compactMap { $0 }, right: slots[(split + 1)...].compactMap { $0 })
        return result.left.count <= Self.maxPerSide && result.right.count <= Self.maxPerSide ? result : nil
    }
}

enum NotchDisplays: String, Codable, CaseIterable { case main, selected, all }
enum NotchVisibility: String, Codable, CaseIterable { case always, whilePlaying, onHover }
enum NotchTrigger: String, Codable, CaseIterable { case hover, click }
enum NotchInfo: String, Codable, CaseIterable { case titleAndArtist, title, artist, hidden }

enum NotifyStyle: String, Codable, CaseIterable { case banner, notch }
enum BannerPosition: String, Codable, CaseIterable { case topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight }

enum MenuPlayerLayout: String, Codable, CaseIterable { case compact, expanded }
enum TextTruncation: String, Codable, CaseIterable { case end, middle, start }

/// Per-widget visualizer options. Colors and speed are shared (`Settings.visualizer*`) so the widgets match.
struct VisualizerSettings: Codable, Equatable {
    var enabled = false
    var style = VisualizerStyle.bars
    var placement = VisualizerPlacement.inline
    var size = 1.0

    static let sizeRange = 0.5...2.0
}

enum DockTileStyle: String, Codable, CaseIterable {
    case appIcon, square, cd, vinyl, jewelCase, polaroid
    var isDisc: Bool { self == .cd || self == .vinyl }
}

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon modifier mask (cmdKey, optionKey, controlKey, shiftKey).
    var modifiers: UInt32
    var display: String

    static let `default` = Shortcut(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(controlKey | optionKey), display: "⌃⌥M")

    /// What macOS, or every app, already does with this combination. A global shortcut takes its keys from every app,
    /// so one of these would stop working everywhere (⌘M would no longer minimize windows).
    var systemConflict: String? { Self.reserved["\(modifiers)-\(keyCode)"] }

    private static let reserved: [String: String] = {
        let cmd = cmdKey, shift = shiftKey, ctrl = controlKey, opt = optionKey
        let table: [(Int, [(Int, String)])] = [
            (cmd, [(kVK_ANSI_Q, "Quit"), (kVK_ANSI_W, "Close Window"), (kVK_ANSI_H, "Hide"), (kVK_ANSI_M, "Minimize"),
                   (kVK_ANSI_N, "New"), (kVK_ANSI_O, "Open"), (kVK_ANSI_S, "Save"), (kVK_ANSI_P, "Print"),
                   (kVK_ANSI_A, "Select All"), (kVK_ANSI_C, "Copy"), (kVK_ANSI_V, "Paste"), (kVK_ANSI_X, "Cut"),
                   (kVK_ANSI_Z, "Undo"), (kVK_ANSI_F, "Find"), (kVK_ANSI_G, "Find Next"), (kVK_ANSI_T, "New Tab"),
                   (kVK_ANSI_Comma, "Settings"), (kVK_ANSI_Grave, "Cycle Windows"), (kVK_Tab, "App Switcher"),
                   (kVK_Space, "Spotlight")]),
            (cmd | shift, [(kVK_ANSI_Z, "Redo"), (kVK_ANSI_3, "Screenshot"), (kVK_ANSI_4, "Screenshot"),
                           (kVK_ANSI_5, "Screenshot"), (kVK_ANSI_Q, "Log Out")]),
            (cmd | ctrl, [(kVK_ANSI_F, "Full Screen"), (kVK_ANSI_Q, "Lock Screen"), (kVK_Space, "Emoji & Symbols")]),
            (cmd | opt, [(kVK_Escape, "Force Quit"), (kVK_ANSI_D, "Show or Hide the Dock"), (kVK_ANSI_H, "Hide Others"),
                         (kVK_ANSI_M, "Minimize All"), (kVK_ANSI_W, "Close All")]),
        ]
        var result: [String: String] = [:]
        for (modifiers, keys) in table { for (key, name) in keys { result["\(modifiers)-\(key)"] = name } }
        return result
    }()
}

enum ScreenEdge: String, Codable, CaseIterable { case left, right }
/// How much of the screen edge around the hidden banner takes a reveal swipe: just the handle, or a taller, wider strip.
enum EdgeRevealZone: String, Codable, CaseIterable { case handle, medium, large }
/// Unified Player: artwork and controls beside the lyrics, above them, or the lyrics alone with a small header.
enum UnifiedLayout: String, Codable, CaseIterable { case automatic, sideBySide, stacked, lyricsOnly }
enum UnifiedBackground: String, Codable, CaseIterable { case artwork, gradient, dark }
/// The fullscreen player's look. Classic is Unified Player as it has always been.
enum FullscreenMode: String, Codable, CaseIterable { case classic, artwork, colors, type }
/// The cover's shape in fullscreen. A square image is never stretched: portrait needs a portrait (3:4) source, which only
/// Apple Music's animated covers have; without one the cover stays square.
enum FullscreenArtworkShape: String, Codable, CaseIterable { case automatic, square, portrait }
enum FullscreenAlignment: String, Codable, CaseIterable { case leading, center, trailing }

/// The fullscreen player Edge Lyrics expands into. It shows the same session and lyrics as every other surface.
struct UnifiedPlayerSettings: Codable, Equatable {
    var layout = UnifiedLayout.automatic
    /// The artwork's side as a share of the screen's height (side by side) or of its width (stacked).
    var artworkSize = 0.5
    /// The lyrics column's share of the screen's width, side by side.
    var lyricsWidth = 0.5
    var background = UnifiedBackground.artwork

    var mode = FullscreenMode.classic
    // Lyrics in each layout, all drawn by the same engine as everywhere else.
    var classicShowLyrics = true
    var coverShowLyrics = false
    /// Automatic is Classic's own rule: portrait beside the lyrics while its animated cover plays.
    var artworkShape = FullscreenArtworkShape.automatic
    // Artwork: the cover's height as a share of the screen's, and the title and artist beneath it.
    var coverSize = 0.72
    var coverCaption = true
    // Colors: the lyrics, over the colors.
    var colorsShowLyrics = true
    // Type
    var typeSize = 1.0
    var typeAlignment = FullscreenAlignment.leading
    /// Space between the lines, as a multiple of the default.
    var typeSpacing = 1.0
    var typeShowLyrics = true

    static let artworkRange = 0.25...0.7
    static let lyricsWidthRange = 0.35...0.7
    static let coverSizeRange = 0.4...0.9
    static let typeSizeRange = 0.6...1.6
    static let typeSpacingRange = 0.6...2.0
}

/// The Edge Lyrics banner: the current lyric line against the left or right edge of a screen, swiped away and back.
struct EdgeLyricsSettings: Codable, Equatable {
    var enabled = false
    var edge = ScreenEdge.right
    /// 0 = the main display; otherwise that display while connected, falling back to the main one.
    var displayID: UInt32 = 0
    var width = 320.0
    var height = 120.0
    var cornerRadius = 22.0
    /// Where the banner's middle sits in the screen's usable height: 0 = bottom, 1 = top.
    var verticalPosition = 0.62
    var backgroundOpacity = 0.85
    var blur = true
    var fontSize = 17.0
    var weight = LyricWeight.bold
    var showArtwork = true
    var showNext = true
    var alwaysOnTop = true
    var gestures = true
    /// Dragging the banner's inner side, top or bottom resizes it.
    var resizable = true
    var revealZone = EdgeRevealZone.medium
    /// Dragging the banner's body moves it up and down the edge.
    var dragToMove = true
    /// Slide away once nothing has played for `autoHideDelay` seconds; back when timed lyrics play again.
    var autoHide = true
    var autoHideDelay = 20.0
    /// Swiped (or clicked) away by the user; kept across restarts.
    var hidden = false

    /// Up to the whole usable display: the layout clamps both to the screen the banner is on.
    static let widthRange = 140.0...8192.0
    static let heightRange = 40.0...8192.0
    static let cornerRange = 0.0...40.0
    static let fontRange = 12.0...32.0
    static let autoHideRange = 5.0...120.0
}

struct WidgetWindowSettings: Codable, Equatable {
    var enabled = true
    var layer = WindowLayer.floating
    var allSpaces = true
    var overFullscreen = false
    var opacity = 1.0
    var cornerRadius = 16.0
    var clickThrough = false
    var locked = false
    /// Top-left anchored position; `nil` until first shown.
    var placement: SavedPlacement?
}

struct Settings: Codable, Equatable {
    // General
    var showMenuBarIcon = true
    var automaticSource = true
    var defaultSource = ProviderKind.spotify
    var systemNowPlayingEnabled = true
    var shortcut = Shortcut.default
    var shortcutEnabled = true
    var demoMode = false

    // Mini Player (keys keep the original "artwork" names so saved settings carry over)
    /// Square is the original artwork widget, unchanged.
    var miniLayout = MiniPlayerLayout.square
    var miniBackground = MiniPlayerBackground.frosted
    var miniShowProgress = true
    var miniVisualizer = VisualizerSettings(placement: .bottom)
    var artwork = WidgetWindowSettings()
    var artworkSize = 240.0
    var artworkShowImage = true
    var textPlacement = TextPlacement.overlay
    var controlsMode = ControlsMode.hover
    /// Vinyl and Spinning Vinyl (Mini Player and desktop item): the label artwork's diameter as a fraction of the record's.
    var miniVinylLabel = Double(DockTileRenderer.defaultVinylLabel)
    /// Scrolling for title and artist lines that don't fit (Mini Player, Dock companion, desktop item, menu bar, notch).
    var marquee = MarqueeSettings()
    /// `artwork.placement` and `artworkSize` always belong to the current mode; change it with `setMiniMode`.
    var miniMode = MiniPlayerMode.floating
    var miniParked = ParkedLayout()
    /// Desktop mode: light/dark and accent color from macOS rather than Appearance.
    var miniMatchSystem = true
    /// Desktop mode: hide when macOS is set not to show items on the desktop.
    var miniFollowWidgetSettings = true
    /// Desktop mode has its own layout, one of `MiniPlayerLayout.desktopLayouts`.
    var miniDesktopLayout = MiniPlayerLayout.spinningCD
    var miniDesktopLabel = DesktopLabel.both
    /// Desktop mode's own playback controls setting, separate from Floating's `controlsMode`.
    var miniDesktopControls = ControlsMode.hover

    // Dock companion
    var dock = WidgetWindowSettings(cornerRadius: 14)
    var dockWidth = 340.0
    var dockHeight = 56.0
    var dockAutoPlace = true
    var dockAlignment = DockAlignment.trailing
    /// Manual calibration added to the automatic Dock placement.
    var dockOffsetX = 0.0
    var dockOffsetY = 0.0
    var dockBackground = BackgroundStyle.glass
    var dockShowArtwork = true
    var dockShowArtist = true
    var dockShowControls = true
    var dockVisualizer = VisualizerSettings()

    // Dock icon (Auralis's own Dock tile, not the floating companion)
    /// Shows Auralis in the Dock and ⌘-Tab. Off keeps it a menu bar agent, as before.
    var dockTileEnabled = false
    var dockTileStyle = DockTileStyle.square
    /// The vinyl Dock icon's label artwork diameter, separate from the Mini Player's.
    var dockTileVinylLabel = Double(DockTileRenderer.defaultVinylLabel)
    var dockTileSpin = true

    // Menu bar: optional Controls and Player items beside the Auralis icon, which is unchanged.
    var menuControlsEnabled = false
    var menuControlsStyle = ControlStyle.standard
    var menuControlsSize = 18.0
    var menuControlsSpacing = 2.0
    var menuControlsVisualizer = VisualizerSettings()
    var menuPlayerEnabled = false
    var menuPlayerLayout = MenuPlayerLayout.compact
    var menuPlayerShowArtwork = true
    var menuPlayerShowArtist = true
    var menuPlayerVisualizer = VisualizerSettings()
    /// The item shrinks to fit shorter titles and truncates past this.
    var menuPlayerMaxWidth = 160.0
    var menuPlayerTruncation = TextTruncation.end
    var menuPlayerOpensMiniPlayer = true
    var menuPlayerTintArtist = false
    /// With both on, the controls sit inside the player item instead of in their own.
    var menuBarCombined = true
    var menuBarHideWhenIdle = true
    var menuBarColor = VisualizerColor.artwork
    var menuBarHex = "#FF5E7E"

    // Secondary playback buttons (shuffle, loop, favorite, volume, link), shared by the surfaces that opt in.
    var secondaryEnabled = false
    var secondaryButtons = SecondaryButtons(left: [.shuffle], right: [.loop, .favorite])
    var secondaryInMiniPlayer = true
    var secondaryInDock = true
    var secondaryInNotch = true

    // Dynamic Notch
    var notchEnabled = false
    var notchDisplays = NotchDisplays.main
    /// For `.selected`; falls back to the main display while that display is disconnected.
    var notchDisplayID: UInt32 = 0
    var notchVisibility = NotchVisibility.whilePlaying
    var notchTrigger = NotchTrigger.hover
    var notchHoverDelay = 0.2
    var notchInfo = NotchInfo.titleAndArtist
    var notchShowArtwork = true
    var notchVisualizer = VisualizerSettings(enabled: true)
    /// Room for song info on each side of the camera (or of the center, without a notch).
    var notchWingWidth = 90.0
    /// Extends the compact notch below the menu bar.
    var notchExtraHeight = 0.0
    var notchExpandedWidth = 400.0
    /// Horizontal shift on displays without a notch (a physical notch fixes the position).
    var notchOffsetX = 0.0
    var notchColor = VisualizerColor.artwork
    var notchHex = "#FF5E7E"
    var notchArtworkGlow = true
    /// Apple Music's animated album covers, per surface, when Music has them cached.
    var animatedArtworkMini = false
    var animatedArtworkUnified = false
    /// The desktop item's Square and Rounded layouts (a disc's printed cover stays still).
    var animatedArtworkDesktop = false
    var notchHaptics = false
    var notchOverFullScreen = false

    // Lyrics
    var lyricsWindow = WidgetWindowSettings(enabled: false, cornerRadius: 18)
    var lyricsWidth = 340.0
    var lyricsHeight = 420.0
    var lyricsFontSize = 17.0
    /// Look lyrics up on LRCLIB (sends title, artist, album and duration). Off: only lyrics already on this Mac.
    var lyricsOnline = false
    /// For Apple Music playback, use the word-timed lyrics Music has already downloaded (read from its cache).
    var lyricsAppleMusicCache = true
    var lyricsInMiniPlayer = false
    var lyricsInNotch = false
    // Lyrics Window look
    var lyricsAnimation = LyricAnimation.sweep
    /// Shifts when every lyric display shows each line and word, in milliseconds; positive shows them earlier.
    /// Applied when displaying, never to the stored lyrics.
    var lyricsOffset = 0.0
    /// How soft the highlight's edge is and how gently it eases (0...1); never changes timing.
    var lyricsSmoothness = 0.5
    /// A still highlight in every lyric display, as with macOS's Reduce Motion.
    var lyricsReduceMotion = false
    /// 0 = no glow.
    var lyricsGlow = 0.5
    var lyricsScale = true
    /// Held notes swell, glow and pulse while sung (needs lyrics with word end times).
    var lyricsSustain = true
    /// How much a held note enlarges at most (0.08 = 8%).
    var lyricsSwellSize = 0.08
    /// Effects that react to the music's sound (needs System Audio Recording permission while on).
    var lyricsReactive = LyricReactiveMode.off
    var lyricsEffects = LyricEffects()
    /// How strongly Dynamic applies the effects overall (0...1).
    var lyricsDynamicIntensity = 0.6
    var lyricsColor = LyricColor.automatic
    var lyricsHex = "#FFD60A"
    var lyricsWeight = LyricWeight.bold
    /// `nil` follows Appearance's font.
    var lyricsFont: FontStyle?
    var lyricsAlignment = LyricAlignment.leading

    // Edge Lyrics
    var edgeLyrics = EdgeLyricsSettings()
    var unified = UnifiedPlayerSettings()

    // Wallposter: the widgets' look is set per widget, in the widget itself.
    /// Keep the current song in the app group container for the Wallposter widgets.
    var wallposterSharing = true
    /// Widgets can't play video: with this on, the poster shows one still frame of the album's animated cover.
    var wallposterMotionStill = false

    // Song notifications
    var notifyEnabled = false
    var notifyOnTrackChange = true
    var notifyOnPlaybackStart = false
    var notifyStyle = NotifyStyle.banner
    var notifyDuration = 3.0
    var notifyPosition = BannerPosition.topRight
    var notifyDisplays = NotchDisplays.main
    var notifyDisplayID: UInt32 = 0
    var notifyArtworkColors = true

    // Appearance
    var theme = Theme.dark
    var accentHex = "#8E7CFF"
    /// Follow the macOS accent color (System Settings › Appearance) instead of `accentHex`.
    var useSystemAccent = false
    var animationSpeed = 1.0
    var artworkGlow = false
    var fontStyle = FontStyle.standard
    var boldTitles = true
    var artworkControlStyle = ControlStyle.standard
    var dockControlStyle = ControlStyle.standard
    var visualizerColor = VisualizerColor.artwork
    var visualizerHex = "#FF5E7E"
    var visualizerSpeed = 1.0

    static let artworkSizeRange = 120.0...600.0
    static let dockWidthRange = 220.0...720.0
    static let dockHeightRange = 40.0...120.0
    static let lyricsWidthRange = 220.0...720.0
    static let lyricsHeightRange = 160.0...900.0
    static let lyricsFontRange = 12.0...30.0
    static let notifyDurationRange = 1.0...5.0
    static let lyricsOffsetRange = -2000.0...2000.0
    static let lyricsSwellRange = 0.0...0.6
    static let notchWingRange = 40.0...200.0
    static let notchExtraHeightRange = 0.0...16.0
    static let notchExpandedWidthRange = 320.0...560.0
    static let notchOffsetRange = -400.0...400.0
    static let menuControlsSizeRange = 14.0...22.0
    static let menuControlsSpacingRange = 0.0...12.0
    static let menuPlayerWidthRange = 80.0...400.0

    /// Animated covers are only looked up while a surface uses them.
    var motionArtworkWanted: Bool {
        animatedArtworkMini || animatedArtworkUnified || animatedArtworkDesktop || (wallposterSharing && wallposterMotionStill)
            || unified.artworkShape == .portrait // A portrait still comes from the animated cover, played or not.
    }

    /// Lyrics are only looked up while something shows them.
    var lyricsWanted: Bool { lyricsWindow.enabled || lyricsInMiniPlayer || lyricsInNotch || edgeLyrics.enabled }

    /// The buttons a surface shows: none unless the feature and that surface are both on.
    func secondary(_ surface: Bool) -> SecondaryButtons {
        secondaryEnabled && surface ? secondaryButtons.normalized : SecondaryButtons()
    }

    /// Decodes stored settings on top of the defaults, so keys added in later versions keep their default values.
    static func decode(_ data: Data) -> Settings {
        guard var stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Settings() }
        // The first version had one toggle, used by the Mini Player and Unified Player; each now has its own.
        if let single = stored["animatedArtwork"] as? Bool {
            for key in ["animatedArtworkMini", "animatedArtworkUnified"] where stored[key] == nil { stored[key] = single }
        }
        guard let defaults = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings())) as? [String: Any],
              let merged = try? JSONSerialization.data(withJSONObject: deepMerge(defaults, stored)),
              let settings = try? JSONDecoder().decode(Settings.self, from: merged) else { return Settings() }
        return settings
    }

    private static func deepMerge(_ base: [String: Any], _ overlay: [String: Any]) -> [String: Any] {
        base.merging(overlay) { old, new in
            if let old = old as? [String: Any], let new = new as? [String: Any] { return deepMerge(old, new) }
            return new
        }
    }
}

@Observable
final class SettingsStore {
    var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            save()
            observers.forEach { $0(oldValue, settings) }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String
    @ObservationIgnored private var observers: [(Settings, Settings) -> Void] = []

    init(defaults: UserDefaults = .standard, key: String = "settings.v1") {
        self.defaults = defaults
        self.key = key
        settings = defaults.data(forKey: key).map(Settings.decode) ?? Settings()
    }

    func observe(_ handler: @escaping (_ old: Settings, _ new: Settings) -> Void) { observers.append(handler) }

    func reset() { settings = Settings() }

    private func save() {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: key) }
    }
}

extension Settings {
    /// Switches the Mini Player's mode, keeping each mode's own position and size. A mode used for the first time
    /// starts where the Mini Player is now.
    mutating func setMiniMode(_ mode: MiniPlayerMode) {
        guard mode != miniMode else { return }
        let current = ParkedLayout(placement: artwork.placement, size: artworkSize)
        artwork.placement = miniParked.placement ?? current.placement
        artworkSize = miniParked.size ?? artworkSize
        miniParked = current
        miniMode = mode
    }

    var miniIsDesktop: Bool { miniMode == .desktop }
    var desktopLayout: MiniPlayerLayout {
        MiniPlayerLayout.desktopLayouts.contains(miniDesktopLayout) ? miniDesktopLayout : .spinningCD
    }
    var miniUsesSystemLook: Bool { miniIsDesktop && miniMatchSystem }
}
