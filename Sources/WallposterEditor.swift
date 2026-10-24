import AppKit
import SwiftUI
import WidgetKit

// Auralis's editor for a Wallposter design, opened by clicking a Wallposter widget (or from Settings). macOS's own
// Edit “Wallposter” panel is the system's: it covers the widget, applies each change as it's made and has no
// Cancel, and apps can't move or extend it. This window sits beside the widget, previews the draft at the widget's
// size with the widget's own renderer, and saves only on Done.

extension Notification.Name {
    /// Settings asks the coordinator to open the editor; `object` is the widget's `WallposterLink` URL.
    static let openWallposterEditor = Notification.Name("AuralisOpenWallposterEditor")
    /// A design was saved; Settings' previews show it.
    static let wallposterDesignsChanged = Notification.Name("AuralisWallposterDesignsChanged")
}

/// One editing session. The preview follows `draft`; the stored design changes only on `done()`.
@Observable
final class WallposterEditSession {
    let designID: String
    let original: PosterDesign
    var draft: PosterDesign
    var family: WidgetFamily
    /// Other widgets showing this design: Done changes them too.
    var otherWidgets = 0
    private(set) var finished = false
    @ObservationIgnored private let save: (PosterDesign) throws -> Void

    init(designID: String, original: PosterDesign, family: WidgetFamily, save: @escaping (PosterDesign) throws -> Void) {
        self.designID = designID
        self.original = original
        draft = original
        self.family = family
        self.save = save
    }

    func done() throws {
        guard !finished else { return }
        try save(draft)
        finished = true
    }

    /// Also what closing the window without Done does.
    func cancel() {
        guard !finished else { return }
        draft = original
        finished = true
    }
}

final class WallposterEditorController: NSObject, NSWindowDelegate {
    private let session: MusicSessionManager
    private var window: NSWindow?
    private var edit: WallposterEditSession?

    init(session: MusicSessionManager) {
        self.session = session
    }

    /// `click`: where the widget was clicked, to open beside it; `nil` centers the editor (opened from Settings).
    func open(designID: String, family: WidgetFamily, click: NSPoint?) {
        if let window, edit?.designID == designID {
            edit?.family = family
            return present(window)
        }
        window?.close() // Another design's editor: closing it discards its changes.
        let edit = WallposterEditSession(designID: designID, original: WallposterDesigns.load()[designID] ?? PosterDesign(),
                                         family: family) { draft in
            try WallposterDesigns.save(draft, id: designID)
            WidgetCenter.shared.reloadTimelines(ofKind: WallposterShare.kind)
            NotificationCenter.default.post(name: .wallposterDesignsChanged, object: nil)
        }
        countOtherWidgets(edit)
        let screen = click.flatMap { p in NSScreen.screens.first { $0.frame.contains(p) } } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let view = WallposterEditorView(edit: edit, session: session, previewBox: Self.previewBox(in: visible)) { [weak self] in
            self?.window?.close()
        }
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.title = "Customize Wallposter"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(hosting.view.fittingSize)
        window.setFrame(Self.frame(size: window.frame.size, click: click, widget: family.posterSize, in: visible), display: false)
        self.window = window
        self.edit = edit
        present(window)
    }

    private func present(_ window: NSWindow) {
        NSApp.unhide(nil) // Activating doesn't show a hidden app's windows.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        edit?.cancel() // No-op after Done.
        edit = nil
        window = nil
    }

    private func countOtherWidgets(_ edit: WallposterEditSession) {
        WidgetCenter.shared.getCurrentConfigurations { result in
            guard case .success(let widgets) = result else { return }
            let using = widgets.filter {
                $0.kind == WallposterShare.kind && $0.widgetConfigurationIntent(of: WallposterIntent.self)?.design?.id == edit.designID
            }
            DispatchQueue.main.async { edit.otherWidgets = max(0, using.count - 1) }
        }
    }

    /// The preview's area: generous, but leaving most of the screen to the desktop.
    static func previewBox(in visible: CGRect) -> CGSize {
        CGSize(width: min(560, max(300, visible.width * 0.42)), height: min(420, max(220, visible.height * 0.5)))
    }

    /// Beside the widget: the click was somewhere on it, so a widget's width from the click clears it on that side.
    /// The side with room wins; without room either side, the roomier one, kept on screen.
    static func frame(size: CGSize, click: NSPoint?, widget: CGSize, in visible: CGRect) -> CGRect {
        var frame = CGRect(origin: CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2), size: size)
        if let click {
            let gap: CGFloat = 16
            let right = click.x + widget.width + gap, left = click.x - widget.width - gap - size.width
            let roomRight = visible.maxX - right - size.width, roomLeft = left - visible.minX
            frame.origin.x = roomRight >= 0 ? right : roomLeft >= 0 ? left : (roomRight >= roomLeft ? right : left)
            frame.origin.y = click.y - size.height / 2
        }
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - size.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - size.height)
        return frame.integral
    }
}

struct WallposterEditorView: View {
    @Bindable var edit: WallposterEditSession
    let session: MusicSessionManager
    let previewBox: CGSize
    let close: () -> Void
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                preview
                Divider()
                controls.frame(width: 290)
            }
            Divider()
            footer
        }
        .frame(height: previewBox.height + 150)
    }

    // MARK: Preview

    private var preview: some View {
        let size = edit.family.posterSize
        let scale = min(1.4, (previewBox.width - 40) / size.width, (previewBox.height - 40) / size.height)
        let corner = 22.0
        return VStack(spacing: 14) {
            PosterView(track: session.current.map { PosterTrack($0, color: session.artworkColor) } ?? .sample,
                       artwork: session.artwork, style: edit.draft.style)
                .frame(width: size.width, height: size.height)
                .containerShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                .scaleEffect(scale)
                .frame(width: size.width * scale, height: size.height * scale)
                .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
                .frame(width: previewBox.width, height: previewBox.height)
                .background(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.14)], startPoint: .top, endPoint: .bottom))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel("Poster preview")
            Picker("Size", selection: $edit.family) {
                ForEach(WidgetFamily.posterFamilies, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: min(previewBox.width, 380))
            Text("Previews the design at each widget size. A placed widget keeps its size; choose one when adding it in Edit Widgets.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(width: min(previewBox.width, 380))
        }
        .padding(.horizontal, 20)
        .padding(.top, 34)
        .padding(.bottom, 16)
    }

    // MARK: Controls

    private var controls: some View {
        Form {
            Section {
                Toggle("Artwork only", isOn: $edit.draft.artworkOnly)
            }
            if !edit.draft.artworkOnly {
                Section("Poster") {
                    Picker("Background", selection: $edit.draft.background) {
                        ForEach(PosterBackground.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Typeface", selection: $edit.draft.typeface) {
                        ForEach(PosterTypeface.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                Section("Song details") {
                    Picker("Placement", selection: $edit.draft.infoPlacement) {
                        Text("Below, or beside when wide").tag(PosterInfoPlacement.fitted)
                        Text("Always below").tag(PosterInfoPlacement.below)
                    }
                    slider("Area", $edit.draft.infoSize)
                    slider("Text size", $edit.draft.textScale, 0.8...1.3) { "\(Int(($0 * 100).rounded()))%" }
                    Toggle("Album name", isOn: $edit.draft.showAlbum)
                    Toggle("Length and player", isOn: $edit.draft.showDetails)
                    Toggle("Separator line", isOn: $edit.draft.showRule)
                }
                Section("Frame") {
                    Picker("Frame", selection: frameChoice) {
                        Text("None").tag(PosterFrameStyle?.none)
                        ForEach(PosterFrameStyle.allCases, id: \.self) { Text($0.title).tag(PosterFrameStyle?.some($0)) }
                    }
                    if edit.draft.frame {
                        swatches
                        slider("Thickness", $edit.draft.frameThickness, PosterDesign.thicknessRange, step: 1) { "\(Int($0))" }
                        if edit.draft.frameStyle != .flat {
                            slider("Depth", $edit.draft.depth)
                            Picker("Finish", selection: $edit.draft.glossy) {
                                Text("Matte").tag(false)
                                Text("Glossy").tag(true)
                            }
                            .pickerStyle(.segmented)
                        }
                        slider("Recess", $edit.draft.recess)
                    }
                }
                Section("Glass") {
                    Toggle("Glass", isOn: $edit.draft.glass)
                    if edit.draft.glass {
                        slider("Reflection", $edit.draft.reflection)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.top, 22)
    }

    /// None turns the frame off; any style turns it on in that style.
    private var frameChoice: Binding<PosterFrameStyle?> {
        Binding(get: { edit.draft.frame ? edit.draft.frameStyle : nil },
                set: { style in
                    edit.draft.frame = style != nil
                    if let style { edit.draft.frameStyle = style }
                })
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double> = 0...1, step: Double = 0.05,
                        format: @escaping (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range, step: step)
                Text(format(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    .frame(minWidth: 40, alignment: .trailing)
            }
        }
    }

    private var swatches: some View {
        LabeledContent("Color") {
            HStack(spacing: 6) {
                ForEach(PosterDesign.frameColors, id: \.hex) { preset in
                    let selected = preset.hex.caseInsensitiveCompare(edit.draft.frameHex) == .orderedSame
                    Button { edit.draft.frameHex = preset.hex } label: {
                        Circle().fill(Color(nsColor: NSColor(hex: preset.hex) ?? .black))
                            .overlay(Circle().strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
                            .frame(width: 18, height: 18)
                            .padding(2)
                            .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: selected ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                    .accessibilityLabel(preset.name)
                }
                ColorPicker("Custom", selection: Binding(
                    get: { Color(nsColor: NSColor(hex: edit.draft.frameHex) ?? .black) },
                    set: { edit.draft.frameHex = NSColor($0).hexString }), supportsOpacity: false)
                    .labelsHidden()
                    .help("Any color")
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(PosterDesign.name(id: edit.designID, edit.original)).font(.headline)
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else if edit.otherWidgets > 0 {
                    Text("Also shown by \(edit.otherWidgets) other widget\(edit.otherWidgets == 1 ? "" : "s"), which Done changes too. To change just this one, right-click it, choose Edit “Wallposter” and pick New Design first.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Changes show here as you make them and reach the widget when you click Done.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            Button("Cancel") {
                edit.cancel()
                close()
            }
            .keyboardShortcut(.cancelAction)
            Button("Done") {
                do {
                    try edit.done()
                    close()
                } catch {
                    self.error = "Couldn't save: \(error.localizedDescription)"
                }
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }
}
