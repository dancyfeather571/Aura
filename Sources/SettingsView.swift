import AppKit
import ServiceManagement
import SwiftUI
import WidgetKit

struct SettingsView: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager
    let shortcuts: GlobalShortcutManager
    /// The last pane shown, so Settings reopens where it was left.
    @AppStorage(SettingsPane.storageKey) private var pane = SettingsPane.general

    var body: some View {
        // Always both columns. Left to itself the split view collapses the sidebar on leaving full screen, and with
        // the sidebar toggle removed nothing brings it back.
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding<SettingsPane?>(get: { pane }, set: { if let new = $0 { pane = new } })) {
                Section {
                    ForEach(SettingsPane.features) { PaneRow(pane: $0) }
                }
                Section {
                    PaneRow(pane: .diagnostics)
                }
            }
            .frame(minWidth: 230)
            .navigationSplitViewColumnWidth(min: 230, ideal: 230, max: 300)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail
                .id(pane)
                .navigationTitle(pane.title)
        }
        .frame(minWidth: 700, idealWidth: 820, minHeight: 460, idealHeight: 640)
    }

    @ViewBuilder
    private var detail: some View {
        switch pane {
        case .general: GeneralPane(store: store, shortcuts: shortcuts)
        case .desktop: DesktopPane(store: store, session: session)
        case .miniPlayer: MiniPlayerPane(store: store, session: session)
        case .wallposter: WallposterPane(store: store, session: session)
        case .notch: NotchPane(store: store, session: session)
        case .menuBar: MenuBarPane(store: store, session: session)
        case .lyrics: LyricsPane(store: store, session: session)
        case .edgeLyrics: EdgeLyricsPane(store: store, session: session)
        case .fullscreen: FullscreenPane(store: store, session: session)
        case .appearance: AppearancePane(store: store, session: session)
        case .diagnostics: DiagnosticsPane(session: session, store: store)
        }
    }
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, desktop, miniPlayer, wallposter, notch, menuBar, lyrics, edgeLyrics, fullscreen, appearance, diagnostics

    static let storageKey = "settingsPane"
    var id: Self { self }
    static var features: [SettingsPane] { allCases.filter { $0 != .diagnostics } }

    var title: String {
        switch self {
        case .general: return "General"
        case .desktop: return "Dock"
        case .miniPlayer: return "Mini Player"
        case .wallposter: return "Wallposter"
        case .notch: return "Dynamic Notch"
        case .menuBar: return "Menu Bar"
        case .lyrics: return "Lyrics & Notifications"
        case .edgeLyrics: return "Edge Lyrics"
        case .fullscreen: return "Fullscreen"
        case .appearance: return "Appearance"
        case .diagnostics: return "Diagnostics"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .desktop: return "dock.rectangle"
        case .miniPlayer: return "play.square.fill"
        case .wallposter: return "photo.artframe"
        case .notch: return "capsule.fill"
        case .menuBar: return "menubar.rectangle"
        case .lyrics: return "quote.bubble.fill"
        case .edgeLyrics: return "sidebar.right"
        case .fullscreen: return "arrow.up.left.and.arrow.down.right"
        case .appearance: return "paintpalette.fill"
        case .diagnostics: return "stethoscope"
        }
    }

    var color: Color {
        switch self {
        case .general: return .gray
        case .desktop: return .blue
        case .miniPlayer: return .pink
        case .wallposter: return .brown
        case .notch: return .indigo
        case .menuBar: return .teal
        case .lyrics: return .orange
        case .edgeLyrics: return .cyan
        case .fullscreen: return .mint
        case .appearance: return .purple
        case .diagnostics: return .green
        }
    }
}

// MARK: - Shared controls

/// The colored rounded-square icon used in the sidebar and pane headers, as in System Settings.
private struct PaneIcon: View {
    let pane: SettingsPane
    var side: CGFloat = 20

    var body: some View {
        Image(systemName: pane.symbol)
            .font(.system(size: side * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(pane.color.gradient, in: RoundedRectangle(cornerRadius: side * 0.24, style: .continuous))
    }
}

private struct PaneRow: View {
    let pane: SettingsPane

    var body: some View {
        Label { Text(pane.title) } icon: { PaneIcon(pane: pane) }
            .tag(pane)
    }
}

/// The first section of every pane: what it is and, where there is one, its main switch.
private struct PaneHeader: View {
    let pane: SettingsPane
    let summary: String
    var toggle: (label: String, isOn: Binding<Bool>)? = nil

    var body: some View {
        Section {
            HStack(spacing: 12) {
                PaneIcon(pane: pane, side: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pane.title).font(.headline)
                    Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if let toggle {
                    Toggle(toggle.label, isOn: toggle.isOn).labelsHidden().toggleStyle(.switch).help(toggle.label)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// Explanatory text under a control or at the foot of a section.
private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// A segmented switch between the parts of a pane.
private struct PartPicker<Part: Hashable>: View {
    @Binding var selection: Part
    let parts: [(Part, String)]

    var body: some View {
        Picker("Section", selection: $selection) {
            ForEach(parts, id: \.0) { Text($0.1).tag($0.0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
    }
}

/// A grouped form with the spacing every pane shares.
private struct PaneForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .contentMargins(.top, 0, for: .scrollContent)
    }
}

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// nil: continuous, without tick marks (ranges too long for them).
    var step: Double? = 1
    var format: (Double) -> String = { "\(Int($0))" }

    var body: some View {
        LabeledContent(title) {
            HStack {
                if let step { Slider(value: $value, in: range, step: step) } else { Slider(value: $value, in: range) }
                Text(format(value)).monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
            }
        }
    }
}

/// The vinyl label artwork's diameter, shown as a share of the record's diameter.
private struct VinylLabelSlider: View {
    @Binding var value: Double

    var body: some View {
        SliderRow(title: "Vinyl artwork size", value: $value, range: DockTileRenderer.vinylLabelRange, step: 0.01,
                  format: { "\(Int(($0 * 100).rounded()))%" })
            .help("How much of the record the album artwork in the middle covers. 36% is the original look.")
    }
}

private struct ColorChoice: View {
    let title: String
    @Binding var choice: VisualizerColor
    @Binding var hex: String

    var body: some View {
        Picker(title, selection: $choice) {
            Text("Match album artwork").tag(VisualizerColor.artwork)
            Text("System accent color").tag(VisualizerColor.systemAccent)
            Text("Custom").tag(VisualizerColor.custom)
        }
        if choice == .custom {
            ColorPicker("Custom color", selection: Binding(
                get: { Color(nsColor: NSColor(hex: hex) ?? .systemPink) },
                set: { hex = NSColor($0).hexString }), supportsOpacity: false)
        }
    }
}

private struct DisplayChoice: View {
    @Binding var displays: NotchDisplays
    @Binding var displayID: UInt32
    var markNotch = false

    var body: some View {
        let screens = NSScreen.screens
        Picker("Displays", selection: $displays) {
            Text("Main display").tag(NotchDisplays.main)
            Text("Chosen display").tag(NotchDisplays.selected)
            Text("All displays").tag(NotchDisplays.all)
        }
        if displays == .selected {
            Picker("Display", selection: $displayID) {
                if !screens.map(ScreenGeometry.id(of:)).contains(displayID) { Text("Choose…").tag(displayID) }
                ForEach(screens, id: \.self) { screen in
                    Text(screen.localizedName + (markNotch && NotchGeometry(screen).hasNotch ? " (notch)" : ""))
                        .tag(ScreenGeometry.id(of: screen))
                }
            }
        }
    }
}

private struct WindowBehaviorSection: View {
    @Binding var window: WidgetWindowSettings
    /// A desktop widget always sits on the desktop and never over full-screen apps.
    var desktop = false

    var body: some View {
        Section("Window") {
            if !desktop {
                Picker("Layer", selection: $window.layer) {
                    Text("Desktop (behind windows)").tag(WindowLayer.desktop)
                    Text("Normal").tag(WindowLayer.normal)
                    Text("Always on top").tag(WindowLayer.floating)
                }
            }
            SliderRow(title: "Opacity", value: $window.opacity, range: 0.2...1, step: 0.05, format: { "\(Int($0 * 100))%" })
            Toggle("Show on all Spaces", isOn: $window.allSpaces)
            if !desktop {
                Toggle("Show over full-screen apps", isOn: $window.overFullscreen)
                    .help("Joins other apps' full-screen Spaces. macOS may still hide it in some exclusive full-screen modes.")
            }
            Toggle("Lock position", isOn: $window.locked)
            Toggle("Click-through", isOn: $window.clickThrough)
            if window.clickThrough {
                Note("Clicks pass through the widget. Turn this off here or with “Disable Click-Through” in the menu bar.")
            }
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
    /// The menu bar and notch have only one place for it.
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
                    Note("This layout has no title line, so the visualizer runs along the bottom.")
                }
                if !placements || visualizer.placement != .background {
                    SliderRow(title: "Size", value: $visualizer.size, range: VisualizerSettings.sizeRange, step: 0.1,
                              format: { String(format: "%.1f×", $0) })
                }
            }
        }
    }
}

/// A real view scaled down to fit a preview box.
private struct ScaledPreview<Content: View>: View {
    let size: CGSize
    let fit: CGSize
    @ViewBuilder let content: Content

    var body: some View {
        let scale = min(1, fit.width / size.width, fit.height / size.height)
        content
            .frame(width: size.width, height: size.height)
            .scaleEffect(scale)
            .frame(width: size.width * scale, height: size.height * scale)
            .allowsHitTesting(false)
            .frame(maxWidth: .infinity)
    }
}

/// A real view of a fixed size, scaled down (never up) to the width it's offered, its height following. Unlike a
/// fixed frame it never asks for more width than the pane has, so it can't widen the pane past the window.
private struct WidthFittedPreview<Content: View>: View {
    let size: CGSize
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geo in
            let scale = min(1, geo.size.width / size.width)
            content
                .frame(width: size.width, height: size.height)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
                .allowsHitTesting(false)
        }
        .aspectRatio(size.width / size.height, contentMode: .fit)
        .frame(maxWidth: size.width)
        .frame(maxWidth: .infinity)
    }
}

private extension ProviderKind {
    static var selectable: [ProviderKind] { [.spotify, .appleMusic, .system] }
}

// MARK: - General

private struct GeneralPane: View {
    @Bindable var store: SettingsStore
    let shortcuts: GlobalShortcutManager
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        PaneForm {
            PaneHeader(pane: .general, summary: "Startup, where Auralis gets its music, and the global shortcut.")
            Section("Startup") {
                Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                if SMAppService.mainApp.status == .requiresApproval {
                    Note("Approve Auralis in System Settings › General › Login Items.")
                }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Toggle("Show menu bar icon", isOn: $store.settings.showMenuBarIcon)
                if !store.settings.showMenuBarIcon {
                    // The global shortcut shows and hides widgets; it never opened Settings.
                    Note(store.settings.menuPlayerEnabled || store.settings.menuControlsEnabled
                         ? "To get back here, open Auralis again from Finder or Spotlight, or right-click its menu bar items."
                         : "To get back here, open Auralis again from Finder or Spotlight.")
                }
            }
            Section {
                Toggle("Detect the active source automatically", isOn: $store.settings.automaticSource)
                if !store.settings.automaticSource {
                    Picker("Source", selection: $store.settings.defaultSource) {
                        ForEach(ProviderKind.selectable) { Text($0.displayName).tag($0) }
                    }
                }
                Toggle("Browser & system Now Playing", isOn: $store.settings.systemNowPlayingEnabled)
                    .help("YouTube, YouTube Music and other apps that publish to macOS Now Playing.")
            } header: {
                Text("Music source")
            } footer: {
                Note(store.settings.automaticSource
                     ? "Keeps the current source while it plays, otherwise switches to whatever is playing (Spotify › Music › browsers)."
                     : "Auralis follows only the chosen source.")
            }
            Section("Global shortcut") {
                Toggle("Show or hide widgets with a shortcut", isOn: $store.settings.shortcutEnabled)
                if store.settings.shortcutEnabled {
                    LabeledContent("Shortcut") { ShortcutRecorder(shortcut: $store.settings.shortcut) }
                }
                if let error = shortcuts.error, store.settings.shortcutEnabled {
                    Label { Text(error).font(.caption).fixedSize(horizontal: false, vertical: true) } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            }
            Section {
                Button("Restore All Default Settings…", role: .destructive) { confirmReset = true }
                    .confirmationDialog("Restore all default settings?", isPresented: $confirmReset) {
                        Button("Restore Defaults", role: .destructive) { store.reset() }
                    } message: {
                        Text("Every Auralis setting returns to its default. This can't be undone.")
                    }
            }
        }
    }

    @State private var confirmReset = false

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
    /// The last combination refused because macOS uses it.
    @State private var refused: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button(recording ? "Type shortcut… (Esc to cancel)" : shortcut.display) {
                recording ? stop() : start()
            }
            if let refused { Text(refused).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        refused = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil } // Esc
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard !flags.intersection([.command, .option, .control]).isEmpty else { NSSound.beep(); return nil }
            let typed = Shortcut(keyCode: UInt32(event.keyCode), modifiers: GlobalShortcutManager.carbonModifiers(flags),
                                 display: GlobalShortcutManager.display(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, flags: flags))
            // Taking it would break it in every app; keep recording so another can be typed.
            if let conflict = typed.systemConflict {
                NSSound.beep()
                refused = "\(typed.display) is \(conflict) in macOS. Try adding ⌃ or ⌥."
                return nil
            }
            shortcut = typed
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

// MARK: - Desktop & Dock

private struct DesktopPane: View {
    enum Part { case companion, icon }

    @Bindable var store: SettingsStore
    let session: MusicSessionManager
    @State private var part = Part.companion
    @State private var preciseSize = AXIsProcessTrusted()

    var body: some View {
        PaneForm {
            PaneHeader(pane: .desktop, summary: "A player that sits beside the Dock, and the Auralis icon in the Dock itself.")
            PartPicker(selection: $part, parts: [(.companion, "Dock Companion"), (.icon, "Dock Icon")])
            switch part {
            case .companion: companion
            case .icon: icon
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            preciseSize = AXIsProcessTrusted()
        }
    }

    @ViewBuilder
    private var companion: some View {
        let s = store.settings
        Section {
            Toggle("Show Dock Companion", isOn: $store.settings.dock.enabled)
        } footer: {
            Note("A compact player window that follows the Dock, even onto another display.")
        }
        if s.dock.enabled {
            Section {
                Toggle("Place next to the Dock automatically", isOn: $store.settings.dockAutoPlace)
                if s.dockAutoPlace {
                    Picker("Alignment", selection: $store.settings.dockAlignment) {
                        Text("After the Dock (right / below)").tag(DockAlignment.trailing)
                        Text("Before the Dock (left / above)").tag(DockAlignment.leading)
                        Text("Centered above / beside").tag(DockAlignment.center)
                    }
                    SliderRow(title: "Fine-tune X", value: $store.settings.dockOffsetX, range: -200...200)
                    SliderRow(title: "Fine-tune Y", value: $store.settings.dockOffsetY, range: -100...100)
                }
            } header: {
                Text("Position")
            } footer: {
                Note(s.dockAutoPlace
                     ? "If there is no room beside the Dock, the companion sits centered just above it so Dock icons stay visible. Dragging it switches to manual positioning."
                     : "Drag the companion wherever you like.")
            }
            Section {
                LabeledContent("Accessibility access", value: preciseSize ? "Allowed: measuring the Dock" : "Not allowed: estimating the Dock")
                if !preciseSize {
                    Button("Allow Accessibility Access…") {
                        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        preciseSize = AXIsProcessTrustedWithOptions(options)
                    }
                }
            } header: {
                Text("Precise Dock size (optional)")
            } footer: {
                Note("Following the Dock between displays works without this. With access, Auralis reads only the size of the Dock's icon bar so the companion sits exactly beside it; it never controls the Dock or other apps. Change it in System Settings › Privacy & Security › Accessibility.")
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
            }
            Section("Content") {
                Toggle("Show artwork", isOn: $store.settings.dockShowArtwork)
                Toggle("Show artist", isOn: $store.settings.dockShowArtist)
                Toggle("Show playback controls", isOn: $store.settings.dockShowControls)
            }
            VisualizerSection(visualizer: $store.settings.dockVisualizer, store: store, session: session, inlineSupported: true)
            WindowBehaviorSection(window: $store.settings.dock)
        }
    }

    @ViewBuilder
    private var icon: some View {
        Section {
            Toggle("Show Auralis in the Dock", isOn: $store.settings.dockTileEnabled)
        } footer: {
            Note("Auralis then also appears in ⌘-Tab. Clicking the icon opens Settings; right-click it for playback controls.")
        }
        if store.settings.dockTileEnabled {
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 12) {
                    ForEach(DockTileStyle.allCases, id: \.self) { style in
                        StyleTile(style: style, selected: store.settings.dockTileStyle == style, artwork: previewArt,
                                  label: CGFloat(store.settings.dockTileVinylLabel)) {
                            store.settings.dockTileStyle = style
                        }
                    }
                }
                .padding(.vertical, 4)
                if store.settings.dockTileStyle.isDisc {
                    Toggle("Spin while playing", isOn: $store.settings.dockTileSpin)
                }
                if store.settings.dockTileStyle == .vinyl {
                    VinylLabelSlider(value: $store.settings.dockTileVinylLabel)
                }
            } header: {
                Text("Icon artwork")
            } footer: {
                Note("Spinning applies to CD and vinyl; its speed follows Appearance › Animation speed. With nothing playing the Dock shows the regular Auralis icon.")
            }
            Section {
            } footer: {
                Note("The Dock only displays a picture for each app: Auralis repaints it about 15 times a second while a disc spins and stops when playback pauses. Nothing interactive can run inside the Dock, which is why the Dock companion is a separate floating window placed next to it. The icon returns to the default when Auralis quits.")
            }
        }
    }

    private var previewArt: CGImage? { session.artwork(side: 128, scale: 1)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }

    private struct StyleTile: View {
        let style: DockTileStyle
        let selected: Bool
        let artwork: CGImage?
        var label = DockTileRenderer.defaultVinylLabel
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                VStack(spacing: 4) {
                    Group {
                        if let image = DockTileRenderer.render(style, artwork: artwork, angle: 0.4, pixels: 128, label: label) {
                            Image(decorative: image, scale: 2)
                        } else {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable()
                        }
                    }
                    .frame(width: 64, height: 64)
                    Text(style.title).font(.caption)
                }
                .frame(maxWidth: .infinity)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.15) : .clear))
                .background(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.25)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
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

// MARK: - Mini Player

private struct MiniPlayerPane: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager
    @State private var previewUI = WidgetUIState()

    var body: some View {
        let desktop = store.settings.miniIsDesktop
        PaneForm {
            PaneHeader(pane: .miniPlayer, summary: "A floating player in eleven layouts, or a music icon on your desktop.",
                       toggle: ("Show Mini Player", $store.settings.artwork.enabled))
            if store.settings.artwork.enabled {
                Section { (desktop ? AnyView(desktopPreview) : AnyView(preview)).padding(.vertical, 6) }
                Section {
                    Picker("Mode", selection: Binding(get: { store.settings.miniMode }, set: { store.settings.setMiniMode($0) })) {
                        Text("Floating").tag(MiniPlayerMode.floating)
                        Text("Desktop").tag(MiniPlayerMode.desktop)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Positioning")
                } footer: {
                    Note(desktop
                         ? "An icon among your desktop items, sized and spaced by Finder's desktop View Options. It snaps to Finder's grid and moves aside only when one of Finder's icons takes its place. Each mode remembers its own position."
                         : "A floating window above or among your apps; its layer is set under Window. Each mode remembers its own position and size.")
                }
                Section("Layout") {
                    let options = desktop ? MiniPlayerLayout.desktopLayouts : MiniPlayerLayout.allCases
                    let current = desktop ? store.settings.desktopLayout : store.settings.miniLayout
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 10)], spacing: 10) {
                        ForEach(options, id: \.self) { option in
                            LayoutTile(layout: option, selected: current == option) {
                                if desktop { store.settings.miniDesktopLayout = option } else { store.settings.miniLayout = option }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                if desktop { desktopSections } else { floatingSections }
            }
        }
    }

    @ViewBuilder
    private var desktopSections: some View {
        let options = FinderDesktopOptions.current()
        Section {
            Picker("Label", selection: $store.settings.miniDesktopLabel) {
                Text("Song title").tag(DesktopLabel.title)
                Text("Artist").tag(DesktopLabel.artist)
                Text("Both").tag(DesktopLabel.both)
                Text("Hidden").tag(DesktopLabel.hidden)
            }
            Picker("Playback controls", selection: $store.settings.miniDesktopControls) {
                Text("Show on hover").tag(ControlsMode.hover)
                Text("Always").tag(ControlsMode.always)
                Text("Never").tag(ControlsMode.never)
            }
            if store.settings.desktopLayout.disc == .vinyl {
                VinylLabelSlider(value: $store.settings.miniVinylLabel)
            }
            if store.settings.desktopLayout.disc == nil {
                Toggle("Animated album artwork", isOn: $store.settings.animatedArtworkDesktop)
                    .help("Plays Apple Music's own animated cover in the Square and Rounded layouts, when Music has it for the album playing. The disc layouts stay still.")
            }
            LabeledContent("Finder icon size", value: "\(Int(options.iconSize)) pt")
            LabeledContent("Finder text size", value: "\(Int(options.textSize)) pt, label \(options.labelOnBottom ? "below" : "beside") the icon")
            LabeledContent("Avoid Finder's icons", value: AXIsProcessTrusted() ? "On" : "Needs Accessibility access")
        } header: {
            Text("Desktop item")
        } footer: {
            Note("Size, spacing, text size and label position follow Finder › View › Show View Options on the desktop. Click to select, double-click to play or pause (also with controls off), drag to move. Finder doesn't know about the item, so it won't make room for it: if one of its icons lands on the item's cell, Auralis moves to the nearest free cell and returns when the cell is free.")
        }
        Section {
            Toggle("Match macOS appearance", isOn: $store.settings.miniMatchSystem)
                .help("Light or dark mode and the accent color from System Settings › Appearance.")
            Toggle("Hide when macOS hides desktop items", isOn: $store.settings.miniFollowWidgetSettings)
                .help("Follows “Show Items: On Desktop” in System Settings › Desktop & Dock.")
        } header: {
            Text("System")
        }
        WindowBehaviorSection(window: $store.settings.artwork, desktop: true)
        Section {
            Button("Reset Position") { store.settings.artwork.placement = nil }
        }
    }

    @ViewBuilder
    private var floatingSections: some View {
        let layout = store.settings.miniLayout
        Section {
            SliderRow(title: "Size", value: $store.settings.artworkSize, range: Settings.artworkSizeRange, step: 10)
            if layout.usesCornerRadius {
                SliderRow(title: "Corner radius", value: $store.settings.artwork.cornerRadius, range: 0...60)
            }
            if layout.hasBackground {
                Picker("Background", selection: $store.settings.miniBackground) {
                    ForEach(MiniPlayerBackground.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            if layout.disc == .vinyl { VinylLabelSlider(value: $store.settings.miniVinylLabel) }
        } header: {
            Text("Style")
        } footer: {
            if layout.spins { Note("Spins while music plays and stops when it pauses. Speed follows Appearance › Animation speed.") }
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
            if layout != .simple && layout.disc == nil {
                Toggle("Animated album artwork", isOn: $store.settings.animatedArtworkMini)
                    .help("Plays Apple Music's own animated cover, when Music has it for the album playing. Otherwise the regular cover shows.")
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
        } footer: {
            Note("Button styles, secondary buttons and colors are in Appearance; the lyric line is in Lyrics & Notifications.")
        }
    }

    /// The desktop item as it looks on the desktop, on a dark backdrop.
    private var desktopPreview: some View {
        let model = DesktopItemModel()
        model.options = FinderDesktopOptions.current()
        model.pitch = DesktopGrid.estimatedPitch(model.options)
        return DesktopItemView(session: session, store: store, ui: previewUI, model: model, actions: WidgetActions())
            .allowsHitTesting(false)
            .padding(16)
            .background(LinearGradient(colors: [Color(white: 0.22), Color(white: 0.08)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(maxWidth: .infinity)
    }

    /// The real Mini Player view, scaled down to fit.
    private var preview: some View {
        let size = MiniPlayerMetrics(store.settings).size
        let margin: CGFloat = 16
        return ScaledPreview(size: CGSize(width: size.width + margin * 2, height: size.height + margin * 2), fit: CGSize(width: 320, height: 220)) {
            MiniPlayerView(session: session, store: store, ui: previewUI, actions: WidgetActions(), margin: margin)
        }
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
            .accessibilityAddTraits(selected ? .isSelected : [])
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

// MARK: - Dynamic Notch

// MARK: - Wallposter

private struct WallposterPane: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        let track = session.current.map { PosterTrack($0, color: session.artworkColor) }
        PaneForm {
            PaneHeader(pane: .wallposter, summary: "The album that's playing as a poster: a macOS widget for your desktop or Notification Center. Bigger, it gains whitespace and more lines; smaller, it simplifies down to title, artist and artwork.",
                       toggle: ("Share the current song with Wallposter widgets", $store.settings.wallposterSharing))
            Section {
                // Roughly the small, medium and large widgets, scaled to the pane: at their own size they're wider
                // than the pane, which then pushed the sidebar and the controls out of the window.
                WidthFittedPreview(size: CGSize(width: 120 + 254 + 254 + 14 * 2, height: 266)) {
                    HStack(alignment: .bottom, spacing: 14) {
                        // By position: two sizes share a width and two a height.
                        ForEach(Array([CGSize(width: 120, height: 120), CGSize(width: 254, height: 120), CGSize(width: 254, height: 266)].enumerated()),
                                id: \.offset) { _, size in
                            // The Default design as saved (what widgets without a design of their own show).
                            PosterView(track: track ?? .sample, artwork: session.artwork, style: defaultDesign.style)
                                .frame(width: size.width, height: size.height)
                                .containerShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            Section {
                Toggle("Use a still from the animated cover", isOn: $store.settings.wallposterMotionStill)
                    .disabled(!store.settings.wallposterSharing)
            } header: {
                Text("Artwork")
            } footer: {
                Note("Widgets can't play video, so Wallposter never animates. With this on, when Apple Music has an animated cover for the album playing, the poster shows one still frame from it (the middle of its loop) instead of the regular cover; otherwise the regular cover. The poster changes when the song does, with macOS's own widget transition. The preview above shows the regular cover.")
            }
            Section {
                if placed.isEmpty {
                    Text("No Wallposter widgets yet.").foregroundStyle(.secondary)
                }
                ForEach(Array(placed.enumerated()), id: \.offset) { _, widget in
                    let design = widget.design.map { WallposterDesigns.design($0) }
                    LabeledContent {
                        Button("Customize…") {
                            NotificationCenter.default.post(name: .openWallposterEditor, object: WallposterLink.edit(design: widget.design, family: widget.family))
                        }
                        .disabled(widget.design == nil)
                    } label: {
                        Text("\(widget.family.title) — \(widget.design.map { PosterDesign.name(id: $0, design) } ?? "No design")")
                        Text(design?.summary ?? "Choose a design in Edit “Wallposter”.")
                    }
                }
            } header: {
                Text("Your Wallposters")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Note("To add one, right-click the desktop, choose Edit Widgets, then Auralis. Click a Wallposter to customize it in a window beside it. New widgets show the Default design; to give one a design of its own, right-click it, choose Edit “Wallposter” and pick New Design. Widgets can also share a saved design on purpose.")
                    Note("macOS decides when widgets redraw, so a new song can take a moment to appear. While sharing is on, the song's title, artist, album, length, player name and one copy of its artwork are kept in Auralis's app group container for the widget; nothing leaves this Mac. Turning sharing off deletes them.")
                }
            }
        }
        .task { await loadPlaced() }
        // Widgets added or designs edited while the pane is open: Auralis becomes active again, or the editor saved.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .wallposterDesignsChanged)) { _ in reload() }
    }

    @State private var placed: [(family: WidgetFamily, design: String?)] = []
    @State private var defaultDesign = WallposterDesigns.design(PosterDesign.defaultID)

    private func reload() {
        defaultDesign = WallposterDesigns.design(PosterDesign.defaultID)
        Task { await loadPlaced() }
    }

    /// The Wallposters on the desktop and in Notification Center, as WidgetKit reports them.
    private func loadPlaced() async {
        let widgets = await withCheckedContinuation { done in
            WidgetCenter.shared.getCurrentConfigurations { done.resume(returning: (try? $0.get()) ?? []) }
        }
        placed = widgets.filter { $0.kind == WallposterShare.kind }
            .map { ($0.family, $0.widgetConfigurationIntent(of: WallposterIntent.self)?.design?.id) }
    }
}

private struct NotchPane: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        let s = store.settings
        let notched = NSScreen.screens.contains { NotchGeometry($0).hasNotch }
        PaneForm {
            PaneHeader(pane: .notch,
                       summary: notched
                           ? "Grows out of the camera housing: song info either side of it, and the full player when you open it."
                           : "None of your displays has a notch, so Auralis draws one at the top center of the screen.",
                       toggle: ("Show the Dynamic Notch", $store.settings.notchEnabled))
            if s.notchEnabled {
                Section("Where") {
                    DisplayChoice(displays: $store.settings.notchDisplays, displayID: $store.settings.notchDisplayID, markNotch: true)
                    Toggle("Show over full-screen apps", isOn: $store.settings.notchOverFullScreen)
                }
                Section {
                    Picker("Visible", selection: $store.settings.notchVisibility) {
                        Text("Always").tag(NotchVisibility.always)
                        Text("While playing").tag(NotchVisibility.whilePlaying)
                        Text("On hover").tag(NotchVisibility.onHover)
                    }
                    Picker("Open the player", selection: $store.settings.notchTrigger) {
                        Text("On hover").tag(NotchTrigger.hover)
                        Text("On click").tag(NotchTrigger.click)
                    }
                    .pickerStyle(.segmented)
                    if s.notchTrigger == .hover {
                        SliderRow(title: "Hover delay", value: $store.settings.notchHoverDelay, range: 0...2, step: 0.1,
                                  format: { String(format: "%.1f s", $0) })
                        Toggle("Haptic feedback when it opens", isOn: $store.settings.notchHaptics)
                    }
                } header: {
                    Text("Behavior")
                } footer: {
                    if s.notchTrigger == .hover && s.notchHaptics {
                        Note("Haptics need a Force Touch trackpad (built-in or Magic Trackpad), with a finger on it. Mice can't give haptic feedback.")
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
                Section {
                    SliderRow(title: "Width beside the notch", value: $store.settings.notchWingWidth, range: Settings.notchWingRange, step: 5)
                    SliderRow(title: "Extra height", value: $store.settings.notchExtraHeight, range: Settings.notchExtraHeightRange)
                    SliderRow(title: "Open width", value: $store.settings.notchExpandedWidth, range: Settings.notchExpandedWidthRange, step: 10)
                    SliderRow(title: "Horizontal offset", value: $store.settings.notchOffsetX, range: Settings.notchOffsetRange, step: 10)
                } header: {
                    Text("Size and position")
                } footer: {
                    Note("The offset applies to displays without a notch; a physical notch fixes the position. Keep the width modest: wide song info covers menu titles and status icons beside the notch.")
                }
                VisualizerSection(visualizer: $store.settings.notchVisualizer, store: store, session: session, inlineSupported: true,
                                  colors: s.notchColors(artwork: session.artworkColor), placements: false)
                if s.notchVisualizer.enabled {
                    Section("Visualizer colors") {
                        ColorChoice(title: "Colors", choice: $store.settings.notchColor, hex: $store.settings.notchHex)
                    }
                }
                Section {
                } footer: {
                    Note("Secondary buttons in the notch are set in Appearance; the lyric line and notch notifications in Lyrics & Notifications.")
                }
            }
        }
    }
}

// MARK: - Menu Bar

private struct MenuBarPane: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        let s = store.settings
        let colors = s.menuBarColors(artwork: session.artworkColor)
        let anyOn = s.menuControlsEnabled || s.menuPlayerEnabled
        PaneForm {
            PaneHeader(pane: .menuBar, summary: "Playback controls and the current song, right in the menu bar.")
            if anyOn {
                Section { preview(s) }
            }
            Section("Controls") {
                Toggle("Show playback controls in the menu bar", isOn: $store.settings.menuControlsEnabled)
                if s.menuControlsEnabled {
                    Picker("Button style", selection: $store.settings.menuControlsStyle) { ControlStyle.options }
                    SliderRow(title: "Icon size", value: $store.settings.menuControlsSize, range: Settings.menuControlsSizeRange)
                    SliderRow(title: "Spacing", value: $store.settings.menuControlsSpacing, range: Settings.menuControlsSpacingRange)
                }
            }
            if s.menuControlsEnabled {
                VisualizerSection(visualizer: $store.settings.menuControlsVisualizer, store: store, session: session,
                                  inlineSupported: true, title: "Controls visualizer", colors: colors, placements: false)
            }
            Section {
                Toggle("Show the current song in the menu bar", isOn: $store.settings.menuPlayerEnabled)
                if s.menuPlayerEnabled {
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
                }
            } header: {
                Text("Player")
            } footer: {
                if s.menuPlayerEnabled && !s.menuPlayerOpensMiniPlayer { Note("Clicking the song opens the Auralis menu instead.") }
            }
            if s.menuPlayerEnabled {
                VisualizerSection(visualizer: $store.settings.menuPlayerVisualizer, store: store, session: session,
                                  inlineSupported: true, title: "Player visualizer", colors: colors, placements: false)
            }
            if anyOn {
                Section {
                    ColorChoice(title: "Colors", choice: $store.settings.menuBarColor, hex: $store.settings.menuBarHex)
                    if s.menuPlayerEnabled {
                        Toggle("Tint the artist name", isOn: $store.settings.menuPlayerTintArtist)
                    }
                } header: {
                    Text("Colors")
                } footer: {
                    Note("Used by the menu bar visualizers and, if on, the artist name. Song titles stay in the menu bar's own text color so they're readable on any wallpaper.")
                }
                Section {
                    if s.menuControlsEnabled && s.menuPlayerEnabled {
                        Toggle("Combine controls and song into one item", isOn: $store.settings.menuBarCombined)
                    }
                    Toggle("Hide when nothing is playing", isOn: $store.settings.menuBarHideWhenIdle)
                } header: {
                    Text("Behavior")
                } footer: {
                    Note("Hold ⌘ and drag to reorder menu bar items. Right-click either item for the Auralis menu; the Auralis icon (General › Show menu bar icon) still opens it and Settings. When the menu bar runs out of room, macOS hides items, so keep the width modest on notched displays.")
                }
            }
        }
    }

    /// The real menu bar items on a strip of menu bar.
    private func preview(_ s: Settings) -> some View {
        let show = MenuBarController.visibility(s, idle: false)
        return HStack(spacing: 8) {
            Spacer(minLength: 0)
            if show.player { MenuBarPlayerView(store: store, session: session) }
            if show.controls { MenuBarControlsView(store: store, session: session) }
            Image(systemName: "wifi").font(.system(size: 13))
            Text(Date.now, format: .dateTime.hour().minute()).font(.system(size: 13))
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(.bar, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.separator))
        .allowsHitTesting(false)
        .padding(.vertical, 4)
    }
}

// MARK: - Lyrics & Notifications

private struct LyricsPane: View {
    enum Part { case lyrics, notifications }

    @Bindable var store: SettingsStore
    let session: MusicSessionManager
    @State private var part = Part.lyrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PaneForm {
            PaneHeader(pane: .lyrics, summary: "Lyrics while you listen, and a quick note when the song changes.")
            PartPicker(selection: $part, parts: [(.lyrics, "Lyrics"), (.notifications, "Song Notifications")])
            switch part {
            case .lyrics: lyrics
            case .notifications: notifications
            }
        }
    }

    @ViewBuilder
    private var lyrics: some View {
        let s = store.settings
        Section("Show lyrics") {
            Toggle("In a floating lyrics window", isOn: $store.settings.lyricsWindow.enabled)
            Toggle("Current line under the Mini Player", isOn: $store.settings.lyricsInMiniPlayer)
            Toggle("Current line in the open Dynamic Notch", isOn: $store.settings.lyricsInNotch)
            LabeledContent("This song", value: Self.describe(session.lyrics.state))
            if s.lyricsAppleMusicCache, let apple = session.lyrics.appleMusic, apple != "Used" {
                LabeledContent("Apple Music lyrics", value: apple)
            }
        }
        Section {
            Toggle("Use Apple Music's own lyrics when available", isOn: $store.settings.lyricsAppleMusicCache)
            Toggle("Look up lyrics online (LRCLIB)", isOn: $store.settings.lyricsOnline)
        } header: {
            Text("Where lyrics come from")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Note("Apple Music's own lyrics: for songs playing in Music, Auralis reads the word-timed lyrics Music has already downloaded, from Music's cache on this Mac. Nothing is sent anywhere and no account information is read. Only songs Music has fetched lyrics for are there, and the cache's format is private to Apple and could change with a macOS update; when they're not there, Auralis uses the sources below.")
                Note("Without online lookup, Auralis only uses lyrics already on this Mac: a .lrc file next to a song file in Music (timed), or lyrics saved in Music's Get Info (timed if written in LRC format). Spotify and browsers don't share their lyrics with other apps, so their songs (and Apple Music songs Music hasn't fetched lyrics for) need online lookup.")
                Note("Online lookup sends the song's title, artist, album and length to lrclib.net, a free, community-run lyrics database with an open API. Its lyrics are contributed by users and aren't licensed from music publishers, so they can be missing, mistimed or wrong.")
            }
        }
        if s.lyricsWanted {
            LyricAnimationSection(store: store, session: session)
        }
        if s.lyricsWindow.enabled {
            Section("Lyrics Window text") {
                SliderRow(title: "Text size", value: $store.settings.lyricsFontSize, range: Settings.lyricsFontRange)
                Picker("Font", selection: $store.settings.lyricsFont) {
                    Text("Match Appearance").tag(FontStyle?.none)
                    Text("System").tag(FontStyle?.some(.standard))
                    Text("Rounded").tag(FontStyle?.some(.rounded))
                    Text("Serif").tag(FontStyle?.some(.serif))
                    Text("Monospaced").tag(FontStyle?.some(.monospaced))
                }
                Picker("Weight", selection: $store.settings.lyricsWeight) {
                    Text("Medium").tag(LyricWeight.medium)
                    Text("Semibold").tag(LyricWeight.semibold)
                    Text("Bold").tag(LyricWeight.bold)
                    Text("Heavy").tag(LyricWeight.heavy)
                }
                Picker("Alignment", selection: $store.settings.lyricsAlignment) {
                    Text("Left").tag(LyricAlignment.leading)
                    Text("Centered").tag(LyricAlignment.center)
                }
                .pickerStyle(.segmented)
            }
            WindowBehaviorSection(window: $store.settings.lyricsWindow)
        }
    }

    @ViewBuilder
    private var notifications: some View {
        let s = store.settings
        let banner = s.notifyStyle == .banner || !s.notchEnabled
        Section {
            Toggle("Show song notifications", isOn: $store.settings.notifyEnabled)
        } footer: {
            Note("Shown once per song: switching sources, a metadata refresh or a pause shorter than two seconds doesn't repeat it. Not shown on displays running a full-screen app.")
        }
        if s.notifyEnabled {
            Section {
                ScaledPreview(size: CGSize(width: BannerLayout.size.width + BannerLayout.margin * 2,
                                           height: BannerLayout.size.height + BannerLayout.margin * 2),
                              fit: CGSize(width: 380, height: 120)) {
                    SongBannerView(session: session, store: store) {}
                }
                Button("Show Test Notification") { NotificationCenter.default.post(name: .auralisTestNotification, object: nil) }
                    .disabled(session.current == nil)
                    .frame(maxWidth: .infinity)
            }
            Section("When") {
                Toggle("When the song changes", isOn: $store.settings.notifyOnTrackChange)
                Toggle("When playback starts", isOn: $store.settings.notifyOnPlaybackStart)
            }
            Section {
                Picker("Style", selection: $store.settings.notifyStyle) {
                    Text("Floating banner").tag(NotifyStyle.banner)
                    Text("Dynamic Notch").tag(NotifyStyle.notch)
                }
                .pickerStyle(.segmented)
                SliderRow(title: "Duration", value: $store.settings.notifyDuration, range: Settings.notifyDurationRange, step: 0.5,
                          format: { String(format: "%.1f s", $0) })
                if banner {
                    Picker("Position", selection: $store.settings.notifyPosition) {
                        Text("Top left").tag(BannerPosition.topLeft)
                        Text("Top center").tag(BannerPosition.topCenter)
                        Text("Top right").tag(BannerPosition.topRight)
                        Text("Bottom left").tag(BannerPosition.bottomLeft)
                        Text("Bottom center").tag(BannerPosition.bottomCenter)
                        Text("Bottom right").tag(BannerPosition.bottomRight)
                    }
                    DisplayChoice(displays: $store.settings.notifyDisplays, displayID: $store.settings.notifyDisplayID)
                }
                Toggle("Tint with album artwork colors", isOn: $store.settings.notifyArtworkColors)
            } header: {
                Text("Look")
            } footer: {
                if s.notifyStyle == .notch && !s.notchEnabled {
                    Note("The Dynamic Notch is off, so notifications use the banner.")
                }
            }
        }
    }

    static func describe(_ state: LyricsState) -> String {
        switch state {
        case .off: return "Lyrics are off"
        case .loading: return "Looking…"
        case .synced(_, let source): return "\(source): \(state.hasWordTiming ? "Word Timing" : "Line Timing")"
        case .plain(_, let source): return "Lyrics from \(source) (not timed)"
        case .instrumental(let source): return "Instrumental (\(source))"
        case .unavailable: return "None found"
        case .failed: return "Lookup failed"
        }
    }
}

/// How every lyric display (Lyrics Window, Edge Lyrics, Mini Player, notch, fullscreen) animates. One set of settings,
/// in Lyrics & Notifications (Edge Lyrics links there), so the displays always match.
private struct LyricAnimationSection: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let s = store.settings
        Section {
            LyricsPreview(settings: s, artwork: session.artworkColor)
            Picker("Animation", selection: $store.settings.lyricsAnimation) {
                Text("Sweep").tag(LyricAnimation.sweep)
                Text("Fade").tag(LyricAnimation.fade)
                Text("Static").tag(LyricAnimation.still)
            }
            if s.lyricsAnimation == .sweep {
                Toggle("Swell held notes", isOn: $store.settings.lyricsSustain)
                if s.lyricsSustain {
                    SliderRow(title: "Swell size", value: $store.settings.lyricsSwellSize, range: Settings.lyricsSwellRange, step: 0.01,
                              format: { $0 == 0 ? "Off" : "\(Int(($0 * 100).rounded()))%" })
                }
            }
            SliderRow(title: "Glow", value: $store.settings.lyricsGlow, range: 0...1, step: 0.05,
                      format: { $0 == 0 ? "Off" : "\(Int(($0 * 100).rounded()))%" })
            SliderRow(title: "Smoothness", value: $store.settings.lyricsSmoothness, range: 0...1, step: 0.05,
                      format: { "\(Int(($0 * 100).rounded()))%" })
            SliderRow(title: "Timing offset", value: $store.settings.lyricsOffset, range: Settings.lyricsOffsetRange, step: 50,
                      format: { $0 == 0 ? "0 ms" : String(format: "%+.0f ms", $0) })
                .help("Positive shows lyrics earlier, negative later. Applies to every lyric display; the lyrics themselves aren't changed.")
            Toggle("Enlarge the line being sung", isOn: $store.settings.lyricsScale)
            Picker("Highlight color", selection: $store.settings.lyricsColor) {
                Text("Automatic").tag(LyricColor.automatic)
                Text("Match album artwork").tag(LyricColor.artwork)
                Text("System accent color").tag(LyricColor.systemAccent)
                Text("Custom").tag(LyricColor.custom)
            }
            if s.lyricsColor == .custom {
                ColorPicker("Custom color", selection: Binding(
                    get: { Color(nsColor: NSColor(hex: s.lyricsHex) ?? .systemYellow) },
                    set: { store.settings.lyricsHex = NSColor($0).hexString }), supportsOpacity: false)
            }
            Toggle("Reduce motion", isOn: $store.settings.lyricsReduceMotion)
        } header: {
            Text("Lyric animation")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Note("Shared by every lyric display. Sweep is progressive illumination: with word timing (Apple Music, enhanced LRC), it crosses each word over exactly the time it's sung, so a stretched word fills slowly and nothing runs ahead of the singer. Lyrics timed only by line, including LRCLIB's, light a whole line at once, since their timing doesn't say when each word is sung. Fade lights each line as a whole with a soft fade; Static lights each line instantly, with no fade or sweep.")
                Note("Smoothness softens the highlight's edge and easing only; it never moves timing. Timing offset shifts when lines and words appear, in every display, without changing the lyrics.")
                if reduceMotion {
                    Note("Reduce Motion is on in System Settings › Accessibility › Display, so lyrics are highlighted without animation.")
                }
            }
        }
        ReactiveLyricsSection(store: store, reduceMotion: reduceMotion)
    }
}

/// Effects that follow the music's sound, on top of the animation style (Sweep + Dynamic, for example).
private struct ReactiveLyricsSection: View {
    @Bindable var store: SettingsStore
    let reduceMotion: Bool

    var body: some View {
        let s = store.settings
        Section {
            Picker("Reactive effects", selection: $store.settings.lyricsReactive) {
                Text("Off").tag(LyricReactiveMode.off)
                Text("Manual").tag(LyricReactiveMode.manual)
                Text("Dynamic").tag(LyricReactiveMode.dynamic)
            }
            .pickerStyle(.segmented)
            if s.lyricsReactive != .off {
                ReactiveStatus(reduceMotion: reduceMotion || s.lyricsReduceMotion)
                if s.lyricsReactive == .dynamic {
                    SliderRow(title: "Intensity", value: $store.settings.lyricsDynamicIntensity, range: 0...1, step: 0.05, format: Self.percent)
                }
                let dynamic = s.lyricsReactive == .dynamic
                effect("Jitter", \.jitter, amount: dynamic ? "Max shake" : "Shake", rate: "Speed", dynamic: dynamic)
                effect("Radiance", \.radiance, amount: dynamic ? "Max glow" : "Glow", rate: "Spread", dynamic: dynamic)
                effect("Wave", \.wave, amount: dynamic ? "Max height" : "Height", rate: "Speed", sensitivity: "Responsiveness", dynamic: dynamic)
                effect("Impact", \.impact, amount: dynamic ? "Max strength" : "Strength", rate: "Recovery", dynamic: dynamic)
                effect("Shimmer", \.shimmer, amount: dynamic ? "Max intensity" : "Intensity", rate: "Speed", dynamic: dynamic)
            }
        } header: {
            Text("Reactive lyrics")
        } footer: {
            Note("Reactive effects move the line being sung with the music: Auralis listens to the playing app's sound only (never the microphone or other apps), analyzes it in memory, and never records, saves or sends it. macOS asks once for System Audio Recording. Manual uses each effect as set; Dynamic decides how much of each from loudness, bass, rhythm and changes in the sound, up to each maximum. Lyric timing always comes from the lyrics, never from the audio. With Reduce Motion, only a still glow remains.")
        }
    }

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    @ViewBuilder
    private func effect(_ name: String, _ path: WritableKeyPath<LyricEffects, LyricEffect>, amount: String, rate: String,
                        sensitivity: String = "Sensitivity", dynamic: Bool) -> some View {
        let binding = $store.settings.lyricsEffects[dynamicMember: path]
        DisclosureGroup {
            SliderRow(title: amount, value: binding.amount, range: 0...1, step: 0.05, format: Self.percent)
            SliderRow(title: rate, value: binding.rate, range: 0...1, step: 0.05, format: Self.percent)
            // Dynamic sets how much the sound drives each effect itself.
            if !dynamic {
                SliderRow(title: sensitivity, value: binding.sensitivity, range: 0...1, step: 0.05, format: Self.percent)
            }
        } label: {
            Toggle(name, isOn: binding.enabled)
        }
    }
}

/// Whether the effects are really hearing the music right now, so they never seem to react when they can't.
private struct ReactiveStatus: View {
    let reduceMotion: Bool

    var body: some View {
        let (symbol, color, text): (String, Color, String) = {
            if reduceMotion { return ("figure.walk.motion.trianglebadge.exclamationmark", .secondary, "Reduce Motion is on: effects are paused and lyrics keep a still glow.") }
            switch LyricAudio.shared.status {
            case .idle: return ("waveform", .secondary, "Listens to the music once timed lyrics are playing.")
            case .live(let app): return ("waveform", .green, "Live: reacting to \(app).")
            case .inactive(let reason): return ("waveform.slash", .orange, "Live reactivity is inactive. \(reason)")
            }
        }()
        Label { Text(text).font(.caption).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(color) }
    }
}

/// Made-up lines on a loop, drawn exactly as the Lyrics Window draws them: three timed by word (one with a held
/// note), one only by line.
private struct LyricsPreview: View {
    let settings: Settings
    let artwork: NSColor?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    static let loop = 15.0
    static let lines = LRC.parse("""
    [00:00.60]<00:00.60>Words <00:01.00>light <00:01.35>up <00:01.60>as <00:01.85>they're <00:02.25>sung<00:03.30>
    [00:04.00]<00:04.00>Oooooh<00:06.30> <00:06.40>held <00:06.75>notes <00:07.10>swell<00:07.90>
    [00:08.60]<00:08.60>Fol<00:08.85>low<00:09.10>ing <00:09.40>the <00:09.65>voice<00:10.20>
    [00:11.00]This line is timed as a whole
    [00:14.20]
    """)

    var body: some View {
        TimelineView(.periodic(from: start, by: Self.loop)) { context in
            let playback = PlaybackSnapshot(provider: .demo, appName: "Preview", title: "Preview", artist: nil, album: nil,
                                            isPlaying: true, duration: Self.loop, elapsed: 0, elapsedAt: context.date)
            SyncedLyrics(lines: Self.lines, playback: playback, settings: settings, artwork: artwork, reduceMotion: reduceMotion,
                         simulatedAudio: true)
        }
        .frame(height: max(150, settings.lyricsFontSize * 7))
        .background {
            ZStack {
                BackdropView(style: .glass, cornerRadius: 14)
                if let artwork {
                    LinearGradient(colors: [Color(nsColor: artwork).opacity(0.25), .clear], startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .topTrailing) {
            // The preview's effects follow made-up audio, never the real music.
            if settings.lyricsReactive != .off && !reduceMotion && !settings.lyricsReduceMotion {
                Label("Simulated audio", systemImage: "waveform.badge.magnifyingglass")
                    .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.thinMaterial, in: Capsule())
                    .padding(8)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Edge Lyrics

private struct EdgeLyricsPane: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        let e = store.settings.edgeLyrics
        let screens = NSScreen.screens
        PaneForm {
            PaneHeader(pane: .edgeLyrics, summary: "The line being sung, in a banner against the edge of your screen. Swipe it away with two fingers; swipe it back in near the handle it leaves.",
                       toggle: ("Show Edge Lyrics", $store.settings.edgeLyrics.enabled))
            if e.enabled {
                Section("Display") {
                    Picker("Screen edge", selection: $store.settings.edgeLyrics.edge) {
                        Text("Left").tag(ScreenEdge.left)
                        Text("Right").tag(ScreenEdge.right)
                    }
                    .pickerStyle(.segmented)
                    if screens.count > 1 {
                        Picker("Display", selection: $store.settings.edgeLyrics.displayID) {
                            Text("Main display").tag(UInt32(0))
                            ForEach(screens, id: \.self) { Text($0.localizedName).tag(ScreenGeometry.id(of: $0)) }
                            if e.displayID != 0 && !screens.map(ScreenGeometry.id(of:)).contains(e.displayID) {
                                Text("Disconnected display (using main)").tag(e.displayID)
                            }
                        }
                    }
                    SliderRow(title: "Corner radius", value: $store.settings.edgeLyrics.cornerRadius, range: EdgeLyricsSettings.cornerRange)
                    SliderRow(title: "Background opacity", value: $store.settings.edgeLyrics.backgroundOpacity, range: 0...1, step: 0.05,
                              format: { "\(Int(($0 * 100).rounded()))%" })
                    Toggle("Blur the background", isOn: $store.settings.edgeLyrics.blur)
                    SliderRow(title: "Text size", value: $store.settings.edgeLyrics.fontSize, range: EdgeLyricsSettings.fontRange)
                    Picker("Weight", selection: $store.settings.edgeLyrics.weight) {
                        Text("Medium").tag(LyricWeight.medium)
                        Text("Semibold").tag(LyricWeight.semibold)
                        Text("Bold").tag(LyricWeight.bold)
                        Text("Heavy").tag(LyricWeight.heavy)
                    }
                    Toggle("Album artwork", isOn: $store.settings.edgeLyrics.showArtwork)
                    Toggle("Lines around the one being sung, when there's room", isOn: $store.settings.edgeLyrics.showNext)
                }
                Section {
                    // Up to the whole usable area of the banner's display.
                    let visible = EdgeLayout.screen(for: e.displayID)?.visibleFrame.insetBy(dx: EdgeLayout.inset, dy: EdgeLayout.inset).size
                        ?? CGSize(width: 1440, height: 900)
                    SliderRow(title: "Width", value: $store.settings.edgeLyrics.width,
                              range: EdgeLyricsSettings.widthRange.lowerBound...max(EdgeLyricsSettings.widthRange.lowerBound + 1, visible.width),
                              step: nil, format: { "\(Int($0.rounded()))" })
                    SliderRow(title: "Height", value: $store.settings.edgeLyrics.height,
                              range: EdgeLyricsSettings.heightRange.lowerBound...max(EdgeLyricsSettings.heightRange.lowerBound + 1, visible.height),
                              step: nil, format: { "\(Int($0.rounded()))" })
                    Toggle("Resize by dragging its edges", isOn: $store.settings.edgeLyrics.resizable)
                    Button("Reset to Default Size") {
                        store.settings.edgeLyrics.width = EdgeLyricsSettings().width
                        store.settings.edgeLyrics.height = EdgeLyricsSettings().height
                    }
                    .disabled(e.width == EdgeLyricsSettings().width && e.height == EdgeLyricsSettings().height)
                } header: {
                    Text("Size")
                } footer: {
                    Note("Drag the banner's inner side, top, bottom or an inner corner, like a window. As it grows it shows more lines around the one being sung, and the artwork grows with it; small, it shows just that line (a long one set smaller). Dragged to fill the screen, it opens Unified Player.")
                }
                Section {
                    SliderRow(title: "Vertical position", value: $store.settings.edgeLyrics.verticalPosition, range: 0...1, step: 0.01,
                              format: { "\(Int(($0 * 100).rounded()))%" })
                    Toggle("Drag to reposition", isOn: $store.settings.edgeLyrics.dragToMove)
                } header: {
                    Text("Position")
                } footer: {
                    Note("0% is the bottom of the screen above the Dock, 100% the top below the menu bar. The same position is kept on either edge and on any display.")
                }
                Section {
                    Toggle("Two-finger swipe to hide and show", isOn: $store.settings.edgeLyrics.gestures)
                    if e.gestures {
                        Picker("Reveal zone", selection: $store.settings.edgeLyrics.revealZone) {
                            Text("Handle only").tag(EdgeRevealZone.handle)
                            Text("Medium").tag(EdgeRevealZone.medium)
                            Text("Large").tag(EdgeRevealZone.large)
                        }
                        .pickerStyle(.segmented)
                    }
                } header: {
                    Text("Gestures")
                } footer: {
                    Note("While hidden, a strip along the edge around the handle takes inward swipes and clicks: Medium is 64 points wide and a little taller than the banner, Large 96 points and much taller. Scrolling and clicking in that strip go to Edge Lyrics instead of the app beneath, so keep it small if an app's scroll bar sits there. Swipes elsewhere on screen never reach Auralis.")
                }
                Section {
                    Toggle("Always on top", isOn: $store.settings.edgeLyrics.alwaysOnTop)
                    Toggle("Hide when nothing is playing", isOn: $store.settings.edgeLyrics.autoHide)
                    if e.autoHide {
                        SliderRow(title: "After", value: $store.settings.edgeLyrics.autoHideDelay, range: EdgeLyricsSettings.autoHideRange,
                                  step: 5, format: { "\(Int($0)) s" })
                    }
                    Button(e.hidden ? "Show Edge Lyrics Now" : "Hide Edge Lyrics Now") { store.settings.edgeLyrics.hidden.toggle() }
                } header: {
                    Text("Behavior")
                } footer: {
                    Note("Swipe toward the edge over the banner to slide it away; swipe inward near the handle it leaves, or click there, to bring it back. Swipes need a trackpad (or Magic Mouse); a mouse wheel can't swipe sideways, so use the handle. It never takes keyboard focus. Auto-hide waits until no timed lyrics have played for that long and brings the banner back when they play again, unless you hid it yourself.")
                }
                Section {
                    Button("Open Unified Player") { NotificationCenter.default.post(name: .openUnifiedPlayer, object: nil) }
                    Button("Fullscreen Settings…") { UserDefaults.standard.set(SettingsPane.fullscreen.rawValue, forKey: SettingsPane.storageKey) }
                } header: {
                    Text("Unified Player")
                } footer: {
                    Note("Edge Lyrics, the Mini Player and the Lyrics Window as one fullscreen player, on the Edge Lyrics display. Open it here, with the button in the banner's corner, from its menu or the Auralis menu, or by dragging the banner to fill the screen. Escape, the green button or ⌃⌘F leave it, and every window comes back as it was. ⌃⌘F also opens it while Auralis is the active app, with Settings open for example. Its layout and look are in Fullscreen.")
                }
                Section {
                    Button("Lyric Style…") { UserDefaults.standard.set(SettingsPane.lyrics.rawValue, forKey: SettingsPane.storageKey) }
                } header: {
                    Text("Lyric style")
                } footer: {
                    Note("Animation, highlight color, glow, Swell, timing offset and reactive effects are shared by every lyric display, Edge Lyrics included. They're in Lyrics & Notifications.")
                }
            }
        }
    }
}

// MARK: - Fullscreen

private struct FullscreenPane: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager
    /// Previews draw a typical screen, scaled down, with the real views.
    private static let screen = CGSize(width: 1440, height: 900)

    var body: some View {
        let u = store.settings.unified
        PaneForm {
            PaneHeader(pane: .fullscreen, summary: "Unified Player: the song playing, fullscreen, in the layout you choose. Open it from the Auralis menu, the corner button on Edge Lyrics, or ⌃⌘F while Auralis is active; Escape or ⌃⌘F leaves it.")
            Section {
                ScaledPreview(size: Self.screen, fit: CGSize(width: 560, height: 350)) {
                    UnifiedPlayerView(session: session, store: store, mode: u.mode, preview: true, exit: {})
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.vertical, 6)
                Button("Open Unified Player") { NotificationCenter.default.post(name: .openUnifiedPlayer, object: nil) }
            }
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(FullscreenMode.allCases, id: \.self) { mode in
                        Button { store.settings.unified.mode = mode } label: {
                            VStack(spacing: 6) {
                                ScaledPreview(size: Self.screen, fit: CGSize(width: 150, height: 94)) {
                                    UnifiedPlayerView(session: session, store: store, mode: mode, preview: true, exit: {})
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                Text(mode.title).font(.callout.weight(u.mode == mode ? .semibold : .regular))
                            }
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 10).fill(u.mode == mode ? Color.accentColor.opacity(0.15) : .clear))
                            .background(RoundedRectangle(cornerRadius: 10).strokeBorder(u.mode == mode ? Color.accentColor : .secondary.opacity(0.25)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(mode.title) layout")
                        .accessibilityAddTraits(u.mode == mode ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Layout")
            } footer: {
                Note(u.mode.summary + " Lyrics in every layout follow the Lyrics settings: animation, word highlighting, Swell, glow, color, reactive effects, timing offset and Reduce Motion.")
            }
            options(u.mode)
            Section {
                Picker("Shape", selection: $store.settings.unified.artworkShape) {
                    Text("Automatic").tag(FullscreenArtworkShape.automatic)
                    Text("Always square (1:1)").tag(FullscreenArtworkShape.square)
                    Text("Prefer portrait (3:4)").tag(FullscreenArtworkShape.portrait)
                }
                Toggle("Animated album artwork", isOn: $store.settings.animatedArtworkUnified)
            } header: {
                Text("Artwork")
            } footer: {
                Note("Portrait uses the 3:4 animated cover Apple Music has for some albums: playing with Animated album artwork on, or as a still from it with it off. Every other cover stays square; a square image is never stretched. Automatic goes portrait only beside Classic's lyrics, while the animated cover plays.")
            }
            if u.mode != .colors {
                Section("Background") {
                    Picker("Background", selection: $store.settings.unified.background) {
                        Text("Blurred artwork").tag(UnifiedBackground.artwork)
                        Text("Artwork color").tag(UnifiedBackground.gradient)
                        Text("Dark").tag(UnifiedBackground.dark)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func options(_ mode: FullscreenMode) -> some View {
        let u = store.settings.unified
        switch mode {
        case .classic:
            Section {
                Toggle("Lyrics", isOn: $store.settings.unified.classicShowLyrics)
                Picker("Arrangement", selection: $store.settings.unified.layout) {
                    Text("Automatic").tag(UnifiedLayout.automatic)
                    Text("Side by side").tag(UnifiedLayout.sideBySide)
                    Text("Stacked").tag(UnifiedLayout.stacked)
                    Text("Lyrics first").tag(UnifiedLayout.lyricsOnly)
                }
                if u.layout != .lyricsOnly {
                    SliderRow(title: "Artwork size", value: $store.settings.unified.artworkSize, range: UnifiedPlayerSettings.artworkRange,
                              step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" })
                }
                if u.layout != .stacked && u.layout != .lyricsOnly {
                    SliderRow(title: "Lyrics width", value: $store.settings.unified.lyricsWidth, range: UnifiedPlayerSettings.lyricsWidthRange,
                              step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" })
                }
            } header: {
                Text("Classic")
            } footer: {
                Note("Automatic puts the artwork beside the lyrics on wide screens and above them on narrow ones. Lyrics use the Lyrics settings, larger.")
            }
        case .artwork:
            Section("Artwork") {
                SliderRow(title: "Size", value: $store.settings.unified.coverSize, range: UnifiedPlayerSettings.coverSizeRange,
                          step: 0.01, format: { "\(Int(($0 * 100).rounded()))%" })
                Toggle("Title and artist", isOn: $store.settings.unified.coverCaption)
                Toggle("Lyrics", isOn: $store.settings.unified.coverShowLyrics)
            }
        case .colors:
            Section {
                Toggle("Lyrics", isOn: $store.settings.unified.colorsShowLyrics)
            } header: {
                Text("Colors")
            } footer: {
                Note("The colors come from the album artwork and drift slowly, crossfading when the song changes. With Reduce Motion on (System Settings › Accessibility › Display) they stay still.")
            }
        case .type:
            Section {
                SliderRow(title: "Text size", value: $store.settings.unified.typeSize, range: UnifiedPlayerSettings.typeSizeRange,
                          step: 0.05, format: { "\(Int(($0 * 100).rounded()))%" })
                Picker("Alignment", selection: $store.settings.unified.typeAlignment) {
                    Text("Left").tag(FullscreenAlignment.leading)
                    Text("Center").tag(FullscreenAlignment.center)
                    Text("Right").tag(FullscreenAlignment.trailing)
                }
                .pickerStyle(.segmented)
                SliderRow(title: "Spacing", value: $store.settings.unified.typeSpacing, range: UnifiedPlayerSettings.typeSpacingRange,
                          step: 0.05, format: { "\(Int(($0 * 100).rounded()))%" })
                Toggle("Lyrics", isOn: $store.settings.unified.typeShowLyrics)
            } header: {
                Text("Type")
            } footer: {
                Note("Typeface and weight follow Appearance.")
            }
        }
    }
}

// MARK: - Appearance

private struct AppearancePane: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        PaneForm {
            PaneHeader(pane: .appearance, summary: "Theme, color, type and motion shared by every Auralis surface.")
            Section("Theme") {
                Picker("Appearance", selection: $store.settings.theme) {
                    Text("Automatic").tag(Theme.system)
                    Text("Light").tag(Theme.light)
                    Text("Dark").tag(Theme.dark)
                }
                .pickerStyle(.segmented)
                Picker("Accent color", selection: $store.settings.useSystemAccent) {
                    Text("Custom").tag(false)
                    Text("System").tag(true)
                }
                .pickerStyle(.segmented)
                if store.settings.useSystemAccent {
                    Note("Follows the accent color in System Settings › Appearance.")
                } else {
                    ColorPicker("Custom accent color", selection: Binding(
                        get: { store.settings.customAccentColor },
                        set: { store.settings.accentHex = NSColor($0).hexString }), supportsOpacity: false)
                }
            }
            Section("Text") {
                Picker("Font", selection: $store.settings.fontStyle) {
                    Text("System").tag(FontStyle.standard)
                    Text("Rounded").tag(FontStyle.rounded)
                    Text("Serif").tag(FontStyle.serif)
                    Text("Monospaced").tag(FontStyle.monospaced)
                }
                Toggle("Bold titles", isOn: $store.settings.boldTitles)
            }
            ScrollingTextSection(store: store)
            Section {
                SliderRow(title: "Animation speed", value: $store.settings.animationSpeed, range: 0.5...2, step: 0.25,
                          format: { String(format: "%.2g×", $0) })
                Toggle("Artwork glow", isOn: $store.settings.artworkGlow)
            } header: {
                Text("Motion and effects")
            } footer: {
                Note("Artwork glow tints the artwork shadow with the cover's average color (computed once per track).")
            }
            Section {
                ColorChoice(title: "Colors", choice: $store.settings.visualizerColor, hex: $store.settings.visualizerHex)
                SliderRow(title: "Speed", value: $store.settings.visualizerSpeed, range: 0.25...2.5, step: 0.25,
                          format: { String(format: "%.2g×", $0) })
            } header: {
                Text("Visualizer")
            } footer: {
                Note("Shared by the Mini Player and Dock companion. The visualizer is a decorative animation that follows play, pause and stop; it doesn't listen to the audio.")
            }
            Section {
                Picker("Mini Player", selection: $store.settings.artworkControlStyle) { ControlStyle.options }
                Picker("Dock Companion", selection: $store.settings.dockControlStyle) { ControlStyle.options }
            } header: {
                Text("Playback buttons")
            } footer: {
                Note("The Mini Player style also applies to the desktop item, the notch and fullscreen. The menu bar's style is in Menu Bar, beside its other controls.")
            }
            SecondaryButtonsSection(store: store, session: session)
        }
    }
}

/// Settings for long titles and artists, with a live preview on sample metadata that doesn't fit.
private struct ScrollingTextSection: View {
    @Bindable var store: SettingsStore

    var body: some View {
        let m = store.settings.marquee
        Section {
            Toggle("Scroll titles and artists that don't fit", isOn: $store.settings.marquee.enabled)
            if m.enabled {
                VStack(alignment: .leading, spacing: 2) {
                    MarqueeText("Pensamientos Intrusivos (Extended Version) – Live from the Hollywood Bowl", font: .system(size: 13, weight: .semibold))
                    MarqueeText("Kali Uchis, Tyler, The Creator & Rico Nasty", font: .system(size: 11)).foregroundStyle(.secondary)
                }
                .frame(width: 200, alignment: .leading)
                .padding(.vertical, 8).padding(.horizontal, 12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(maxWidth: .infinity)
                .marqueeScope(store, nil)
                Picker("Style", selection: $store.settings.marquee.style) {
                    Text("Pause, scroll, pause").tag(MarqueeStyle.pauseScroll)
                    Text("Bounce back and forth").tag(MarqueeStyle.bounce)
                    Text("Continuous loop").tag(MarqueeStyle.loop)
                    Text("Continuous loop with faded edges").tag(MarqueeStyle.fadeLoop)
                }
                Picker("Direction", selection: $store.settings.marquee.direction) {
                    Text("Left").tag(MarqueeDirection.left)
                    Text("Right").tag(MarqueeDirection.right)
                }
                .pickerStyle(.segmented)
                Picker("Title and artist", selection: $store.settings.marquee.synced) {
                    Text("In sync").tag(true)
                    Text("Independent").tag(false)
                }
                .pickerStyle(.segmented)
                SliderRow(title: "Speed", value: $store.settings.marquee.speed, range: MarqueeSettings.speedRange, step: 5,
                          format: { "\(Int($0)) pt/s" })
                SliderRow(title: "Start delay", value: $store.settings.marquee.startDelay, range: MarqueeSettings.delayRange, step: 0.5,
                          format: { String(format: "%.1f s", $0) })
                if m.style == .pauseScroll || m.style == .bounce {
                    SliderRow(title: "Pause at each end", value: $store.settings.marquee.pause, range: MarqueeSettings.pauseRange, step: 0.5,
                              format: { String(format: "%.1f s", $0) })
                }
            }
        } header: {
            Text("Scrolling text")
        } footer: {
            Note(m.enabled
                 ? "Only lines that don't fit move; the rest stay still, and nothing changes size. With Reduce Motion on (System Settings › Accessibility › Display), long lines truncate instead."
                 : "Long titles and artists are shortened with “…”.")
        }
        if m.enabled {
            Section {
                Toggle("Dock Companion", isOn: $store.settings.marquee.dock)
                Toggle("Mini Player", isOn: $store.settings.marquee.miniPlayer)
                Toggle("Desktop Item", isOn: $store.settings.marquee.desktopItem)
                Toggle("Menu Bar Player", isOn: $store.settings.marquee.menuBar)
                Toggle("Dynamic Notch", isOn: $store.settings.marquee.notch)
                Toggle("Song Notifications", isOn: $store.settings.marquee.notifications)
                Toggle("Lyrics Window", isOn: $store.settings.marquee.lyrics)
                    .help("The song title and artist at the top; lyric lines wrap and never scroll.")
            } header: {
                Text("Apply Scrolling To")
            } footer: {
                Note("Song notifications show for a few seconds, so keep the start delay short there. In the Lyrics Window only the title and artist at the top scroll.")
            }
            .toggleStyle(.checkbox)
        }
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

/// Editor for the secondary buttons: a live preview, the order row (left side, the transport buttons, right side),
/// and the actions not placed yet.
private struct SecondaryButtonsSection: View {
    @Bindable var store: SettingsStore
    let session: MusicSessionManager

    var body: some View {
        let s = store.settings
        let buttons = s.secondaryButtons.normalized
        Section {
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
                LabeledContent("Show in") {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Mini Player", isOn: $store.settings.secondaryInMiniPlayer)
                        Toggle("Dock Companion", isOn: $store.settings.secondaryInDock)
                        Toggle("Dynamic Notch", isOn: $store.settings.secondaryInNotch)
                    }
                    .toggleStyle(.checkbox)
                }
            }
        } header: {
            Text("Secondary buttons")
        } footer: {
            if s.secondaryEnabled {
                Note("Up to five a side; either side can be empty. Style follows the Mini Player buttons. Buttons the current source can't do are dimmed: Spotify has no favorite or repeat-one, Music has no song links, and browsers offer none of these. In smaller layouts the whole row shrinks to fit, so the same buttons always show.")
            } else {
                Note("Shuffle, repeat, favorite, volume and song link beside the playback buttons.")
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
            .accessibilityLabel(help)
    }
}

// MARK: - Diagnostics

private struct DiagnosticsPane: View {
    static func source(_ state: LyricsState) -> String {
        switch state {
        case .off: return "Off"
        case .loading: return "Looking…"
        case .unavailable, .failed: return "None found"
        default: return state.source ?? "Unknown"
        }
    }

    static func timing(_ state: LyricsState) -> String {
        switch state {
        case .synced: return state.hasWordTiming ? "Word-timed" : "Line-timed"
        case .plain: return "Static (not timed)"
        case .instrumental: return "Instrumental"
        default: return "—"
        }
    }

    let session: MusicSessionManager
    @Bindable var store: SettingsStore
    @State private var automation: [ProviderKind: String] = [:]

    var body: some View {
        PaneForm {
            PaneHeader(pane: .diagnostics, summary: "Connection status for each music source, permissions and a demo track for testing.")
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
            Section {
                statusRows(.system)
                LabeledContent("Browser extension bridge", value: "Not implemented (not needed while system Now Playing works)")
            } header: {
                Text("Browsers & system Now Playing")
            } footer: {
                Note("Chrome, Safari and other apps publish Media Session metadata (YouTube, YouTube Music, …) to macOS Now Playing. Auralis reads it through a helper hosted by /usr/bin/perl because macOS restricts the private MediaRemote framework. This is unsupported by Apple and may stop working after a macOS update; Spotify and Music keep working through AppleScript.")
            }
            Section {
                let lyrics = session.lyrics
                LabeledContent("Lyrics source", value: Self.source(lyrics.state))
                LabeledContent("Lyrics timing", value: Self.timing(lyrics.state))
                LabeledContent("Music's lyrics cache", value: lyrics.check ?? lyrics.appleMusic.map { $0 == "Used" ? "Found" : $0 } ?? "Not looked in")
                Button("Retry Lyrics") { NotificationCenter.default.post(name: .retryLyrics, object: nil) }
                LabeledContent("Lyric timing", value: LyricTimingDiagnostics.shared.summary)
                LabeledContent("Reactive lyrics", value: LyricAudio.shared.summary)
            } header: {
                Text("Lyrics")
            } footer: {
                Note("For Apple Music, lyrics come from Music's own cache first, then from this Mac, then LRCLIB. If Music saves a song's lyrics after it starts, Auralis looks again a few times and switches to them. Retry Lyrics looks again from scratch. Timing numbers are since Auralis started; no song titles, lyrics or audio are recorded.")
            }
            Section("Testing") {
                Toggle("Demo mode (generated track, for testing the UI)", isOn: $store.settings.demoMode)
                HStack {
                    Button("Refresh Music Detection") { session.refreshAll(); recheckAll() }
                    Button("Copy Diagnostics Report") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Diagnostics.report(session), forType: .string)
                    }
                }
            }
        }
        .onAppear(perform: recheckAll)
    }

    @ViewBuilder
    private func statusRows(_ kind: ProviderKind) -> some View {
        let status = session.statuses[kind]
        LabeledContent("Status", value: status.map { Self.describe($0.state) } ?? "Not started")
        if let detail = status?.detail, !detail.isEmpty { Note(detail).textSelection(.enabled) }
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
