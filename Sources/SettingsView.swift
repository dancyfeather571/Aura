import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager
    let shortcuts: GlobalShortcutManager

    var body: some View {
        TabView {
            GeneralTab(store: store, shortcuts: shortcuts).tabItem { Label("General", systemImage: "gearshape") }
            ArtworkTab(store: store, session: session).tabItem { Label("Mini Player", systemImage: "play.square") }
            DockTab(store: store, session: session).tabItem { Label("Dock Companion", systemImage: "dock.rectangle") }
            DockIconTab(store: store, session: session).tabItem { Label("Dock Icon", systemImage: "app.badge") }
            MenuBarTab(store: store, session: session).tabItem { Label("Menu Bar", systemImage: "menubar.rectangle") }
            NotchTab(store: store, session: session).tabItem { Label("Notch", systemImage: "rectangle.topthird.inset.filled") }
            LyricsTab(store: store, session: session).tabItem { Label("Lyrics & Alerts", systemImage: "quote.bubble") }
            AppearanceTab(store: store, session: session).tabItem { Label("Appearance", systemImage: "paintpalette") }
            DiagnosticsTab(session: session, store: store).tabItem { Label("Diagnostics", systemImage: "stethoscope") }
        }
        .frame(width: 740, height: 600)
    }
}

// MARK: - Shared controls

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    var format: (Double) -> String = { "\(Int($0))" }

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range, step: step)
                Text(format(value)).monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
            }
        }
    }
}

private struct WindowBehaviorSection: View {
    @Binding var window: WidgetWindowSettings

    var body: some View {
        Section("Window") {
            Picker("Layer", selection: $window.layer) {
                Text("Desktop (behind windows)").tag(WindowLayer.desktop)
                Text("Normal").tag(WindowLayer.normal)
                Text("Always on top").tag(WindowLayer.floating)
            }
            Toggle("Show on all Spaces", isOn: $window.allSpaces)
            Toggle("Show over full-screen apps", isOn: $window.overFullscreen)
                .help("Joins other apps' full-screen Spaces. macOS may still hide it in some exclusive full-screen modes.")
            SliderRow(title: "Opacity", value: $window.opacity, range: 0.2...1, step: 0.05, format: { "\(Int($0 * 100))%" })
            Toggle("Lock position", isOn: $window.locked)
            Toggle("Click-through", isOn: $window.clickThrough)
            if window.clickThrough {
                Text("Clicks pass through the widget. Turn this off here or with “Disable Click-Through” in the menu bar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private extension ProviderKind {
    static var selectable: [ProviderKind] { [.spotify, .appleMusic, .system] }
}

// MARK: - Tabs

private struct GeneralTab: View {
    @Bindable var store: SettingsStore
    let shortcuts: GlobalShortcutManager
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                if SMAppService.mainApp.status == .requiresApproval {
                    Text("Approve Auralis in System Settings › General › Login Items.").font(.caption).foregroundStyle(.secondary)
                }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Toggle("Show menu bar icon", isOn: $store.settings.showMenuBarIcon)
                if !store.settings.showMenuBarIcon {
                    Text("To get back here, open Auralis again from Finder or Spotlight, or use the global shortcut.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Music source") {
                Toggle("Detect the active source automatically", isOn: $store.settings.automaticSource)
                Picker(store.settings.automaticSource ? "Preferred source (manual mode)" : "Source", selection: $store.settings.defaultSource) {
                    ForEach(ProviderKind.selectable) { Text($0.displayName).tag($0) }
                }
                .disabled(store.settings.automaticSource)
                Text("Automatic: keeps the current source while it plays, otherwise switches to whatever is playing (Spotify › Music › browsers).")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Browser & system Now Playing (YouTube, YouTube Music…)", isOn: $store.settings.systemNowPlayingEnabled)
                Toggle("Demo mode (generated track, for testing the UI)", isOn: $store.settings.demoMode)
            }
            Section("Global shortcut: show/hide widgets") {
                Toggle("Enabled", isOn: $store.settings.shortcutEnabled)
                LabeledContent("Shortcut") { ShortcutRecorder(shortcut: $store.settings.shortcut) }
                    .disabled(!store.settings.shortcutEnabled)
                if let error = shortcuts.error { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

private struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button(recording ? "Type shortcut… (Esc to cancel)" : shortcut.display) {
            recording ? stop() : start()
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil } // Esc
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !flags.intersection([.command, .option, .control]).isEmpty else { NSSound.beep(); return nil }
            shortcut = Shortcut(keyCode: UInt32(event.keyCode), modifiers: GlobalShortcutManager.carbonModifiers(flags),
                                display: GlobalShortcutManager.display(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, flags: flags))
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}

private struct ArtworkTab: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager
    @State private var previewUI = WidgetUIState()

    var body: some View {
        let layout = store.settings.miniLayout
        Form {
            Section {
                Toggle("Show Mini Player", isOn: $store.settings.artwork.enabled)
                preview
            }
            Section("Layout") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 10) {
                    ForEach(MiniPlayerLayout.allCases, id: \.self) { option in
                        LayoutTile(layout: option, selected: layout == option) { store.settings.miniLayout = option }
                    }
                }
                .padding(.vertical, 4)
            }
            Section("Style") {
                SliderRow(title: "Size", value: $store.settings.artworkSize, range: Settings.artworkSizeRange, step: 10)
                if layout.usesCornerRadius {
                    SliderRow(title: "Corner radius", value: $store.settings.artwork.cornerRadius, range: 0...60)
                }
                if layout.hasBackground {
                    Picker("Background", selection: $store.settings.miniBackground) {
                        ForEach(MiniPlayerBackground.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                if layout.spins {
                    Text("Spins while music plays and stops when it pauses. Speed follows Appearance › Animation speed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Content") {
                if layout == .square {
                    Toggle("Show album artwork", isOn: $store.settings.artworkShowImage)
                    Picker("Title and artist", selection: $store.settings.textPlacement) {
                        Text("Over the artwork").tag(TextPlacement.overlay)
                        Text("Below the artwork").tag(TextPlacement.below)
                        Text("Hidden").tag(TextPlacement.hidden)
                    }
                } else if layout.hasOptionalText {
                    Toggle("Show title and artist", isOn: Binding(
                        get: { store.settings.textPlacement != .hidden },
                        // Square's own choice (over or below) is kept unless the text is turned back on from hidden.
                        set: { store.settings.textPlacement = $0 ? (store.settings.textPlacement == .hidden ? .below : store.settings.textPlacement) : .hidden }))
                }
                if layout.hasProgress {
                    Toggle("Show progress", isOn: $store.settings.miniShowProgress)
                }
                Picker("Playback controls", selection: $store.settings.controlsMode) {
                    Text("Show on hover").tag(ControlsMode.hover)
                    Text("Always").tag(ControlsMode.always)
                    Text("Never").tag(ControlsMode.never)
                }
            }
            VisualizerSection(visualizer: $store.settings.miniVisualizer, store: store, session: session,
                              inlineSupported: layout.supportsInlineVisualizer)
            WindowBehaviorSection(window: $store.settings.artwork)
            Section {
                Button("Reset Position and Size") {
                    store.settings.artwork.placement = nil
                    store.settings.artworkSize = Settings().artworkSize
                }
            }
        }
        .formStyle(.grouped)
    }

    /// The real Mini Player view, scaled down to fit.
    private var preview: some View {
        let size = MiniPlayerMetrics(store.settings).size
        let margin: CGFloat = 16
        let scale = min(1, 300 / (size.width + margin * 2), 210 / (size.height + margin * 2))
        return MiniPlayerView(session: session, store: store, ui: previewUI, actions: WidgetActions(), margin: margin)
            .frame(width: size.width + margin * 2, height: size.height + margin * 2)
            .scaleEffect(scale)
            .frame(width: (size.width + margin * 2) * scale, height: (size.height + margin * 2) * scale)
            .allowsHitTesting(false)
            .frame(maxWidth: .infinity)
    }

    private struct LayoutTile: View {
        let layout: MiniPlayerLayout
        let selected: Bool
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                VStack(spacing: 4) {
                    Image(systemName: layout.symbol).font(.system(size: 20)).frame(height: 26)
                    Text(layout.title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.15) : .clear))
                .background(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.25)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

private extension MiniPlayerLayout {
    var title: String {
        switch self {
        case .square: return "Square"
        case .rounded: return "Rounded"
        case .cd: return "CD"
        case .spinningCD: return "Spinning CD"
        case .vinyl: return "Vinyl"
        case .spinningVinyl: return "Spinning Vinyl"
        case .horizontal: return "Horizontal"
        case .horizontalSlim: return "Slim"
        case .vertical: return "Vertical"
        case .minimal: return "Minimal"
        case .simple: return "Simple"
        }
    }

    var symbol: String {
        switch self {
        case .square: return "square.fill"
        case .rounded: return "app.fill"
        case .cd: return "opticaldisc"
        case .spinningCD: return "opticaldisc.fill"
        case .vinyl: return "record.circle"
        case .spinningVinyl: return "record.circle.fill"
        case .horizontal: return "rectangle.lefthalf.inset.filled"
        case .horizontalSlim: return "capsule"
        case .vertical: return "rectangle.portrait.topthird.inset.filled"
        case .minimal: return "play.circle"
        case .simple: return "textformat"
        }
    }
}

private extension MiniPlayerBackground {
    var title: String {
        switch self {
        case .artwork: return "Album Artwork"
        case .frosted: return "Frosted Glass"
        case .liquidGlass: return "Liquid Glass"
        case .gradientBlur: return "Gradient Blur"
        case .solid: return "Solid"
        case .transparent: return "Transparent"
        }
    }
}

private struct DockTab: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager
    @State private var preciseSize = AXIsProcessTrusted()

    var body: some View {
        Form {
            Section {
                Toggle("Show Dock companion", isOn: $store.settings.dock.enabled)
                Toggle("Place next to the Dock automatically", isOn: $store.settings.dockAutoPlace)
                Picker("Alignment", selection: $store.settings.dockAlignment) {
                    Text("After the Dock (right / below)").tag(DockAlignment.trailing)
                    Text("Before the Dock (left / above)").tag(DockAlignment.leading)
                    Text("Centered above / beside").tag(DockAlignment.center)
                }
                .disabled(!store.settings.dockAutoPlace)
                SliderRow(title: "Fine-tune X", value: $store.settings.dockOffsetX, range: -200...200)
                    .disabled(!store.settings.dockAutoPlace)
                SliderRow(title: "Fine-tune Y", value: $store.settings.dockOffsetY, range: -100...100)
                    .disabled(!store.settings.dockAutoPlace)
                Text("Follows the Dock when it moves to another display. If there is no room beside the Dock, the companion sits centered just above it so Dock icons stay visible. Dragging it switches to manual positioning.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Precise Dock size (optional)") {
                LabeledContent("Accessibility access", value: preciseSize ? "Allowed: measuring the Dock" : "Not allowed: estimating the Dock")
                if !preciseSize {
                    Button("Allow Accessibility Access…") {
                        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        preciseSize = AXIsProcessTrustedWithOptions(options)
                    }
                }
                Text("Following the Dock between displays works without this. With access, Auralis reads only the size of the Dock's icon bar so the companion sits exactly beside it; it never controls the Dock or other apps. Change it in System Settings › Privacy & Security › Accessibility.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Size and style") {
                SliderRow(title: "Width", value: $store.settings.dockWidth, range: Settings.dockWidthRange, step: 10)
                SliderRow(title: "Height", value: $store.settings.dockHeight, range: Settings.dockHeightRange, step: 2)
                SliderRow(title: "Corner radius", value: $store.settings.dock.cornerRadius, range: 0...40)
                Picker("Background", selection: $store.settings.dockBackground) {
                    Text("Glass").tag(BackgroundStyle.glass)
                    Text("Blur").tag(BackgroundStyle.material)
                    Text("Solid").tag(BackgroundStyle.solid)
                    Text("None").tag(BackgroundStyle.clear)
                }
                Toggle("Show artwork", isOn: $store.settings.dockShowArtwork)
                Toggle("Show artist", isOn: $store.settings.dockShowArtist)
                Toggle("Show playback controls", isOn: $store.settings.dockShowControls)
            }
            VisualizerSection(visualizer: $store.settings.dockVisualizer, store: store, session: session, inlineSupported: true)
            WindowBehaviorSection(window: $store.settings.dock)
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            preciseSize = AXIsProcessTrusted()
        }
    }
}

/// Per-widget visualizer options with a live preview. Colors and speed live in Appearance.
private struct VisualizerSection: View {
    @Binding var visualizer: VisualizerSettings
    let store: SettingsStore
    let session: MusicSessionManager
    let inlineSupported: Bool
    var title = "Visualizer"
    /// `nil` = the shared visualizer colors.
    var colors: [Color]? = nil
    /// The menu bar has only one place for it.
    var placements = true

    var body: some View {
        Section(title) {
            Toggle("Show visualizer", isOn: $visualizer.enabled)
            if visualizer.enabled {
                Picker("Style", selection: $visualizer.style) {
                    ForEach(VisualizerStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                VisualizerView(style: visualizer.style, colors: colors ?? store.settings.visualizerColors(artwork: session.artworkColor),
                               activity: PlaybackActivity(session.current), speed: store.settings.visualizerSpeed)
                    .frame(height: 28 * visualizer.size)
                    .frame(maxWidth: 220 * visualizer.size)
                    .frame(maxWidth: .infinity)
                if placements {
                    Picker("Placement", selection: $visualizer.placement) {
                        if inlineSupported { Text("Beside the title").tag(VisualizerPlacement.inline) }
                        Text("Along the bottom").tag(VisualizerPlacement.bottom)
                        Text("Behind everything").tag(VisualizerPlacement.background)
                    }
                }
                if placements && !inlineSupported && visualizer.placement == .inline {
                    Text("This layout has no title line, so the visualizer runs along the bottom.").font(.caption).foregroundStyle(.secondary)
                }
                if !placements || visualizer.placement != .background {
                    SliderRow(title: "Size", value: $visualizer.size, range: VisualizerSettings.sizeRange, step: 0.1,
                              format: { String(format: "%.1f×", $0) })
                }
            }
        }
    }
}

private extension VisualizerStyle {
    var title: String {
        switch self {
        case .bars: return "Bars"
        case .waveform: return "Waveform"
        case .dots: return "Dots"
        case .lines: return "Lines"
        }
    }
}

private struct DockIconTab: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        Form {
            Section {
                Toggle("Show Auralis in the Dock", isOn: $store.settings.dockTileEnabled)
                Text("Auralis then also appears in ⌘-Tab. Clicking the icon opens Settings; right-click it for playback controls.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Icon artwork") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 12) {
                    ForEach(DockTileStyle.allCases, id: \.self) { style in
                        StyleTile(style: style, selected: store.settings.dockTileStyle == style, artwork: previewArt) {
                            store.settings.dockTileStyle = style
                        }
                    }
                }
                .padding(.vertical, 4)
                Toggle("Spin while playing", isOn: $store.settings.dockTileSpin)
                    .disabled(!store.settings.dockTileStyle.isDisc)
                Text("Spinning applies to CD and vinyl. Speed follows Appearance › Animation speed. With nothing playing the Dock shows the regular Auralis icon.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!store.settings.dockTileEnabled)
            Section("What the Dock allows") {
                Text("The Dock only displays a picture for each app: Auralis repaints it about 15 times a second while a disc spins and stops when playback pauses. Nothing interactive can run inside the Dock, which is why the Dock companion is a separate floating window placed next to it. The icon returns to the default when Auralis quits.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var previewArt: CGImage? { session.artwork(side: 128, scale: 1)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }

    private struct StyleTile: View {
        let style: DockTileStyle
        let selected: Bool
        let artwork: CGImage?
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                VStack(spacing: 4) {
                    Group {
                        if let image = DockTileRenderer.render(style, artwork: artwork, angle: 0.4, pixels: 128) {
                            Image(decorative: image, scale: 2)
                        } else {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable()
                        }
                    }
                    .frame(width: 64, height: 64)
                    Text(style.title).font(.caption)
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

private extension DockTileStyle {
    var title: String {
        switch self {
        case .appIcon: return "App icon"
        case .square: return "Artwork"
        case .cd: return "CD"
        case .vinyl: return "Vinyl"
        case .jewelCase: return "Jewel case"
        case .polaroid: return "Polaroid"
        }
    }
}

private struct AppearanceTab: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        Form {
            Picker("Theme", selection: $store.settings.theme) {
                Text("Automatic").tag(Theme.system)
                Text("Light").tag(Theme.light)
                Text("Dark").tag(Theme.dark)
            }
            Picker("Accent color", selection: $store.settings.useSystemAccent) {
                Text("Custom").tag(false)
                Text("System").tag(true)
            }
            if store.settings.useSystemAccent {
                Text("Follows the accent color in System Settings › Appearance.").font(.caption).foregroundStyle(.secondary)
            } else {
                ColorPicker("Custom accent color", selection: Binding(
                    get: { store.settings.customAccentColor },
                    set: { store.settings.accentHex = NSColor($0).hexString }), supportsOpacity: false)
            }
            SliderRow(title: "Animation speed", value: $store.settings.animationSpeed, range: 0.5...2, step: 0.25,
                      format: { String(format: "%.2g×", $0) })
            Toggle("Artwork glow", isOn: $store.settings.artworkGlow)
            Text("Tints the artwork shadow with the cover's average color (computed once per track).")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Font", selection: $store.settings.fontStyle) {
                Text("System").tag(FontStyle.standard)
                Text("Rounded").tag(FontStyle.rounded)
                Text("Serif").tag(FontStyle.serif)
                Text("Monospaced").tag(FontStyle.monospaced)
            }
            Toggle("Bold titles", isOn: $store.settings.boldTitles)
            Section("Visualizer") {
                Picker("Colors", selection: $store.settings.visualizerColor) {
                    Text("Match album artwork").tag(VisualizerColor.artwork)
                    Text("System accent color").tag(VisualizerColor.systemAccent)
                    Text("Custom").tag(VisualizerColor.custom)
                }
                if store.settings.visualizerColor == .custom {
                    ColorPicker("Custom color", selection: Binding(
                        get: { Color(nsColor: NSColor(hex: store.settings.visualizerHex) ?? .systemPink) },
                        set: { store.settings.visualizerHex = NSColor($0).hexString }), supportsOpacity: false)
                }
                SliderRow(title: "Speed", value: $store.settings.visualizerSpeed, range: 0.25...2.5, step: 0.25,
                          format: { String(format: "%.2g×", $0) })
                Text("Shared by the Mini Player and Dock companion. The visualizer is a decorative animation that follows play, pause and stop; it doesn't listen to the audio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Mini Player buttons", selection: $store.settings.artworkControlStyle) { ControlStyle.options }
            Picker("Dock companion buttons", selection: $store.settings.dockControlStyle) { ControlStyle.options }
            Picker("Menu bar buttons", selection: $store.settings.menuControlsStyle) { ControlStyle.options }
            SecondaryButtonsSection(store: store, session: session)
            Button("Restore All Default Settings", role: .destructive) { store.reset() }
        }
        .formStyle(.grouped)
    }
}

private extension ControlStyle {
    static var options: some View {
        ForEach(ControlStyle.allCases, id: \.self) { style in
            Label(style.title, systemImage: style.symbol("play")).tag(style)
        }
    }

    var title: String {
        switch self {
        case .standard: return "Default"
        case .minimal: return "Minimal"
        case .bold: return "Bold"
        case .rounded: return "Rounded"
        case .filled: return "Filled"
        }
    }
}

private struct MenuBarTab: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        let s = store.settings
        let colors = s.menuBarColors(artwork: session.artworkColor)
        Form {
            Section("Controls") {
                Toggle("Show playback controls in the menu bar", isOn: $store.settings.menuControlsEnabled)
                Picker("Button style", selection: $store.settings.menuControlsStyle) { ControlStyle.options }
                SliderRow(title: "Icon size", value: $store.settings.menuControlsSize, range: Settings.menuControlsSizeRange)
                SliderRow(title: "Spacing", value: $store.settings.menuControlsSpacing, range: Settings.menuControlsSpacingRange)
            }
            VisualizerSection(visualizer: $store.settings.menuControlsVisualizer, store: store, session: session,
                              inlineSupported: true, title: "Controls visualizer", colors: colors, placements: false)
            Section("Player") {
                Toggle("Show the current song in the menu bar", isOn: $store.settings.menuPlayerEnabled)
                Picker("Layout", selection: $store.settings.menuPlayerLayout) {
                    Text("Compact (one line)").tag(MenuPlayerLayout.compact)
                    Text("Expanded (two lines)").tag(MenuPlayerLayout.expanded)
                }
                .pickerStyle(.segmented)
                Toggle("Show album artwork", isOn: $store.settings.menuPlayerShowArtwork)
                Toggle("Show artist", isOn: $store.settings.menuPlayerShowArtist)
                SliderRow(title: "Maximum text width", value: $store.settings.menuPlayerMaxWidth, range: Settings.menuPlayerWidthRange, step: 10)
                Picker("Truncate long titles", selection: $store.settings.menuPlayerTruncation) {
                    Text("At the end").tag(TextTruncation.end)
                    Text("In the middle").tag(TextTruncation.middle)
                    Text("At the start").tag(TextTruncation.start)
                }
                Toggle("Clicking the song shows or hides the Mini Player", isOn: $store.settings.menuPlayerOpensMiniPlayer)
                if !s.menuPlayerOpensMiniPlayer {
                    Text("Clicking the song opens the Auralis menu instead.").font(.caption).foregroundStyle(.secondary)
                }
            }
            VisualizerSection(visualizer: $store.settings.menuPlayerVisualizer, store: store, session: session,
                              inlineSupported: true, title: "Player visualizer", colors: colors, placements: false)
            Section("Colors") {
                Picker("Colors", selection: $store.settings.menuBarColor) {
                    Text("Match album artwork").tag(VisualizerColor.artwork)
                    Text("System accent color").tag(VisualizerColor.systemAccent)
                    Text("Custom").tag(VisualizerColor.custom)
                }
                if s.menuBarColor == .custom {
                    ColorPicker("Custom color", selection: Binding(
                        get: { Color(nsColor: NSColor(hex: store.settings.menuBarHex) ?? .systemPink) },
                        set: { store.settings.menuBarHex = NSColor($0).hexString }), supportsOpacity: false)
                }
                Toggle("Tint the artist name", isOn: $store.settings.menuPlayerTintArtist)
                Text("Used by the menu bar visualizers and, if on, the artist name. Song titles stay in the menu bar's own text color so they're readable on any wallpaper.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Both") {
                Toggle("Combine into one item when both are on", isOn: $store.settings.menuBarCombined)
                Toggle("Hide when nothing is playing", isOn: $store.settings.menuBarHideWhenIdle)
                Text("Hold ⌘ and drag to reorder menu bar items. Right-click either item for the Auralis menu; the Auralis icon (General › Show menu bar icon) still opens it and Settings. When the menu bar runs out of room, macOS hides items, so keep the width modest on notched displays.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Editor for the secondary buttons: a live preview, the order row (left side, the transport buttons, right side),
/// and the actions not placed yet.
private struct SecondaryButtonsSection: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        let s = store.settings
        let buttons = s.secondaryButtons.normalized
        Section("Secondary buttons") {
            Toggle("Show secondary buttons", isOn: $store.settings.secondaryEnabled)
            if s.secondaryEnabled {
                TransportControls(session: session, size: 30, accent: s.accentColor, spacing: 6, style: s.artworkControlStyle,
                                  plain: true, secondary: buttons)
                    .padding(.vertical, 6).padding(.horizontal, 12)
                    .background(.quaternary, in: Capsule())
                    .frame(maxWidth: .infinity)
                LabeledContent("Order") {
                    HStack(spacing: 4) {
                        ForEach(buttons.left) { chip($0, buttons) }
                        Image(systemName: "playpause.fill").font(.caption).foregroundStyle(.secondary)
                            .frame(width: 34, height: 44).help("Previous, Play/Pause and Next")
                        ForEach(buttons.right) { chip($0, buttons) }
                    }
                }
                let unused = SecondaryAction.allCases.filter { !buttons.placed.contains($0) }
                if !unused.isEmpty {
                    LabeledContent("Add") {
                        HStack(spacing: 6) {
                            ForEach(unused) { action in
                                HStack(spacing: 2) {
                                    arrow("chevron.left", "Add \(action.title) on the left", enabled: buttons.left.count < SecondaryButtons.maxPerSide) {
                                        store.settings.secondaryButtons.add(action, left: true)
                                    }
                                    Image(systemName: action.symbol(nil, style: .minimal)).help(action.title)
                                    arrow("chevron.right", "Add \(action.title) on the right", enabled: buttons.right.count < SecondaryButtons.maxPerSide) {
                                        store.settings.secondaryButtons.add(action, left: false)
                                    }
                                }
                                .padding(4)
                                .background(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.3)))
                            }
                        }
                    }
                }
                Toggle("In the Mini Player", isOn: $store.settings.secondaryInMiniPlayer)
                Toggle("In the Dock companion", isOn: $store.settings.secondaryInDock)
                Toggle("In the Dynamic Notch", isOn: $store.settings.secondaryInNotch)
                Text("Up to five a side; either side can be empty. Style follows the Mini Player buttons. Buttons the current source can't do are dimmed: Spotify has no favorite or repeat-one, Music has no song links, and browsers offer none of these. In smaller layouts the whole row shrinks to fit, so the same buttons always show.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// A placed button: its icon, arrows to move it (across the transport buttons too), and remove.
    private func chip(_ action: SecondaryAction, _ buttons: SecondaryButtons) -> some View {
        VStack(spacing: 2) {
            Image(systemName: action.symbol(nil, style: .minimal)).frame(height: 18).help(action.title)
            HStack(spacing: 0) {
                arrow("chevron.left", "Move left", enabled: buttons.moved(action, by: -1) != nil) { move(action, -1) }
                arrow("xmark", "Remove \(action.title)", enabled: true) { store.settings.secondaryButtons.remove(action) }
                arrow("chevron.right", "Move right", enabled: buttons.moved(action, by: 1) != nil) { move(action, 1) }
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.12)))
    }

    private func move(_ action: SecondaryAction, _ step: Int) {
        if let moved = store.settings.secondaryButtons.normalized.moved(action, by: step) { store.settings.secondaryButtons = moved }
    }

    private func arrow(_ symbol: String, _ help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).frame(width: 14, height: 16) }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.3)
            .help(help)
    }
}

private struct NotchTab: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        let s = store.settings
        let screens = NSScreen.screens
        let notched = screens.contains { NotchGeometry($0).hasNotch }
        Form {
            Section {
                Toggle("Show the Dynamic Notch", isOn: $store.settings.notchEnabled)
                Text(notched
                     ? "Grows out of the camera housing: song info either side of it, and the full player when you open it."
                     : "None of your displays has a notch, so Auralis draws one at the top center of the screen.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Where") {
                Picker("Displays", selection: $store.settings.notchDisplays) {
                    Text("Main display").tag(NotchDisplays.main)
                    Text("Chosen display").tag(NotchDisplays.selected)
                    Text("All displays").tag(NotchDisplays.all)
                }
                if s.notchDisplays == .selected {
                    Picker("Display", selection: $store.settings.notchDisplayID) {
                        if !screens.map(ScreenGeometry.id(of:)).contains(s.notchDisplayID) {
                            Text("Choose…").tag(s.notchDisplayID)
                        }
                        ForEach(screens, id: \.self) { screen in
                            Text(screen.localizedName + (NotchGeometry(screen).hasNotch ? " (notch)" : "")).tag(ScreenGeometry.id(of: screen))
                        }
                    }
                }
                Toggle("Show over full-screen apps", isOn: $store.settings.notchOverFullScreen)
            }
            Section("Behavior") {
                Picker("Visible", selection: $store.settings.notchVisibility) {
                    Text("Always").tag(NotchVisibility.always)
                    Text("While playing").tag(NotchVisibility.whilePlaying)
                    Text("On hover").tag(NotchVisibility.onHover)
                }
                Picker("Open the player", selection: $store.settings.notchTrigger) {
                    Text("On hover").tag(NotchTrigger.hover)
                    Text("On click").tag(NotchTrigger.click)
                }
                if s.notchTrigger == .hover {
                    SliderRow(title: "Hover delay", value: $store.settings.notchHoverDelay, range: 0...2, step: 0.1,
                              format: { String(format: "%.1f s", $0) })
                    Toggle("Haptic feedback when it opens", isOn: $store.settings.notchHaptics)
                    Text("Needs a Force Touch trackpad (built-in or Magic Trackpad), with a finger on it. Mice can't give haptic feedback.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Content") {
                Picker("Song info", selection: $store.settings.notchInfo) {
                    Text("Title and artist").tag(NotchInfo.titleAndArtist)
                    Text("Title only").tag(NotchInfo.title)
                    Text("Artist only").tag(NotchInfo.artist)
                    Text("Hidden").tag(NotchInfo.hidden)
                }
                Toggle("Show album artwork", isOn: $store.settings.notchShowArtwork)
                Toggle("Album artwork glow when open", isOn: $store.settings.notchArtworkGlow)
            }
            Section("Size and position") {
                SliderRow(title: "Width beside the notch", value: $store.settings.notchWingWidth, range: Settings.notchWingRange, step: 5)
                SliderRow(title: "Extra height", value: $store.settings.notchExtraHeight, range: Settings.notchExtraHeightRange)
                SliderRow(title: "Open width", value: $store.settings.notchExpandedWidth, range: Settings.notchExpandedWidthRange, step: 10)
                SliderRow(title: "Horizontal offset", value: $store.settings.notchOffsetX, range: Settings.notchOffsetRange, step: 10)
                Text("The offset applies to displays without a notch; a physical notch fixes the position. Keep the width modest: wide song info covers menu titles and status icons beside the notch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            VisualizerSection(visualizer: $store.settings.notchVisualizer, store: store, session: session, inlineSupported: true,
                              colors: s.notchColors(artwork: session.artworkColor), placements: false)
            Section("Visualizer colors") {
                Picker("Colors", selection: $store.settings.notchColor) {
                    Text("Match album artwork").tag(VisualizerColor.artwork)
                    Text("System accent color").tag(VisualizerColor.systemAccent)
                    Text("Custom").tag(VisualizerColor.custom)
                }
                if s.notchColor == .custom {
                    ColorPicker("Custom color", selection: Binding(
                        get: { Color(nsColor: NSColor(hex: store.settings.notchHex) ?? .systemPink) },
                        set: { store.settings.notchHex = NSColor($0).hexString }), supportsOpacity: false)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct LyricsTab: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        let s = store.settings
        Form {
            Section("Lyrics") {
                Toggle("Show lyrics window", isOn: $store.settings.lyricsWindow.enabled)
                Toggle("Current line under the Mini Player", isOn: $store.settings.lyricsInMiniPlayer)
                Toggle("Current line in the open Dynamic Notch", isOn: $store.settings.lyricsInNotch)
                SliderRow(title: "Text size", value: $store.settings.lyricsFontSize, range: Settings.lyricsFontRange)
                LabeledContent("This song", value: Self.describe(session.lyrics.state))
            }
            Section("Where lyrics come from") {
                Toggle("Look up lyrics online (LRCLIB)", isOn: $store.settings.lyricsOnline)
                Text("Without online lookup, Auralis only uses lyrics already on this Mac: a .lrc file next to a song file in Music (timed), or lyrics saved in Music's Get Info (timed if written in LRC format). Apple Music and Spotify don't share their own lyrics with other apps, so streamed songs usually need online lookup.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Online lookup sends the song's title, artist, album and length to lrclib.net, a free, community-run lyrics database with an open API. Its lyrics are contributed by users and aren't licensed from music publishers, so they can be missing, mistimed or wrong.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            WindowBehaviorSection(window: $store.settings.lyricsWindow)
            Section("Song notifications") {
                Toggle("Show song notifications", isOn: $store.settings.notifyEnabled)
                Toggle("When the song changes", isOn: $store.settings.notifyOnTrackChange)
                Toggle("When playback starts", isOn: $store.settings.notifyOnPlaybackStart)
                Picker("Style", selection: $store.settings.notifyStyle) {
                    Text("Floating banner").tag(NotifyStyle.banner)
                    Text("Dynamic Notch").tag(NotifyStyle.notch)
                }
                .pickerStyle(.segmented)
                if s.notifyStyle == .notch && !s.notchEnabled {
                    Text("The Dynamic Notch is off (Settings › Notch), so notifications use the banner.").font(.caption).foregroundStyle(.secondary)
                }
                SliderRow(title: "Duration", value: $store.settings.notifyDuration, range: Settings.notifyDurationRange, step: 0.5,
                          format: { String(format: "%.1f s", $0) })
                if s.notifyStyle == .banner || !s.notchEnabled {
                    Picker("Position", selection: $store.settings.notifyPosition) {
                        Text("Top left").tag(BannerPosition.topLeft)
                        Text("Top center").tag(BannerPosition.topCenter)
                        Text("Top right").tag(BannerPosition.topRight)
                        Text("Bottom left").tag(BannerPosition.bottomLeft)
                        Text("Bottom center").tag(BannerPosition.bottomCenter)
                        Text("Bottom right").tag(BannerPosition.bottomRight)
                    }
                    Picker("Displays", selection: $store.settings.notifyDisplays) {
                        Text("Main display").tag(NotchDisplays.main)
                        Text("Chosen display").tag(NotchDisplays.selected)
                        Text("All displays").tag(NotchDisplays.all)
                    }
                    if s.notifyDisplays == .selected {
                        Picker("Display", selection: $store.settings.notifyDisplayID) {
                            if !NSScreen.screens.map(ScreenGeometry.id(of:)).contains(s.notifyDisplayID) { Text("Choose…").tag(s.notifyDisplayID) }
                            ForEach(NSScreen.screens, id: \.self) { Text($0.localizedName).tag(ScreenGeometry.id(of: $0)) }
                        }
                    }
                }
                Toggle("Tint with album artwork colors", isOn: $store.settings.notifyArtworkColors)
                Button("Show Test Notification") { NotificationCenter.default.post(name: .auralisTestNotification, object: nil) }
                    .disabled(session.current == nil)
                Text("Shown once per song: switching sources, a metadata refresh or a pause shorter than two seconds doesn't repeat it. Not shown on displays running a full-screen app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    static func describe(_ state: LyricsState) -> String {
        switch state {
        case .off: return "Lyrics are off"
        case .loading: return "Looking…"
        case .synced(_, let source): return "Timed lyrics from \(source)"
        case .plain(_, let source): return "Lyrics from \(source) (not timed)"
        case .instrumental(let source): return "Instrumental (\(source))"
        case .unavailable: return "None found"
        case .failed: return "Lookup failed"
        }
    }
}

private struct DiagnosticsTab: View {
    let session: MusicSessionManager
    let store: SettingsStore
    @State private var automation: [ProviderKind: String] = [:]

    var body: some View {
        Form {
            Section("Current session") {
                LabeledContent("Selected source", value: session.current.map { "\($0.appName) (\($0.provider.displayName))" } ?? "None")
                LabeledContent("Track", value: session.current.map { [$0.title, $0.artist].compactMap { $0 }.joined(separator: " — ") } ?? "—")
                LabeledContent("Last successful update", value: session.current.map { $0.updatedAt.formatted(date: .omitted, time: .standard) } ?? "—")
                LabeledContent("Mode", value: store.settings.demoMode ? "Demo" : store.settings.automaticSource ? "Automatic" : "Manual: \(store.settings.defaultSource.displayName)")
            }
            ForEach([ProviderKind.spotify, .appleMusic], id: \.self) { kind in
                Section(kind.displayName) {
                    statusRows(kind)
                    LabeledContent("Automation permission", value: automation[kind] ?? "Not checked")
                    HStack {
                        Button("Request Access") { checkAutomation(kind, ask: true) }
                        Button("Open Automation Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                        }
                    }
                }
            }
            Section("Browsers & system Now Playing") {
                statusRows(.system)
                Text("Chrome, Safari and other apps publish Media Session metadata (YouTube, YouTube Music, …) to macOS Now Playing. Auralis reads it through a helper hosted by /usr/bin/perl because macOS restricts the private MediaRemote framework. This is unsupported by Apple and may stop working after a macOS update; Spotify and Music keep working through AppleScript.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Browser extension bridge", value: "Not implemented (not needed while system Now Playing works)")
            }
            Section {
                HStack {
                    Button("Refresh Music Detection") { session.refreshAll(); recheckAll() }
                    Button("Copy Diagnostics Report") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Diagnostics.report(session), forType: .string)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: recheckAll)
    }

    @ViewBuilder
    private func statusRows(_ kind: ProviderKind) -> some View {
        let status = session.statuses[kind]
        LabeledContent("Status", value: status.map { Self.describe($0.state) } ?? "Not started")
        if let detail = status?.detail, !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
        if let date = status?.lastUpdate { LabeledContent("Last update", value: date.formatted(date: .omitted, time: .standard)) }
    }

    private static func describe(_ state: ProviderStatus.State) -> String {
        switch state {
        case .inactive: return "Off"
        case .notInstalled: return "Not installed"
        case .notRunning: return "App not running"
        case .waitingForPermission: return "Waiting…"
        case .permissionDenied: return "Permission denied"
        case .running: return "Connected"
        case .failed: return "Error"
        }
    }

    private func recheckAll() {
        checkAutomation(.spotify, ask: false)
        checkAutomation(.appleMusic, ask: false)
    }

    private func checkAutomation(_ kind: ProviderKind, ask: Bool) {
        guard let provider = session.provider(kind) as? ScriptableAppProvider else { return }
        guard provider.isInstalled else { automation[kind] = "App not installed"; return }
        guard provider.isRunning else { automation[kind] = "Open \(provider.app.name) to check"; return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = provider.automationPermission(askUser: ask)
            let text: String
            switch result {
            case .granted: text = "Allowed"
            case .denied: text = "Denied — enable Auralis under Automation in System Settings"
            case .needsConsent: text = "Not yet requested"
            case .unknown: text = "Unknown"
            }
            DispatchQueue.main.async {
                automation[kind] = text
                if ask { session.refreshAll() }
            }
        }
    }
}
