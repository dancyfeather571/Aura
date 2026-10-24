import AppKit
import CoreImage
import SwiftUI

// Unified Player: Edge Lyrics, the Mini Player and the Lyrics Window as one fullscreen view. It's a presentation of
// the same session, artwork and lyrics (same `LyricsBody`, `TransportControls`, `ProgressBar`), not a copy of those
// windows: while it shows they're stood down (`suspended`) without touching their settings, and come back as they were.
//
// Native fullscreen rather than a borderless window over the screen: it gets its own Space, so the menu bar and Dock
// get out of the way the way the user expects, and every system way out works (Escape here, the green button,
// ⌃⌘F, the menu bar's exit). The cost is the Space animation on the way in and out.

// MARK: - Layout

/// Where everything goes for a screen `size` big.
struct UnifiedMetrics: Equatable {
    enum Arrangement { case sideBySide, stacked }

    let arrangement: Arrangement
    let pad: CGFloat
    let artwork: CGFloat
    let lyricsWidth: CGFloat
    let fontSize: CGFloat
    let controls: CGFloat

    init(_ u: UnifiedPlayerSettings, lyricsFontSize: Double, size: CGSize) {
        pad = (max(24, min(size.width, size.height) * 0.06)).rounded()
        let inner = CGSize(width: max(1, size.width - pad * 2), height: max(1, size.height - pad * 2))
        let wide = size.width >= size.height * 1.15 && size.width >= 800
        arrangement = u.layout == .sideBySide || (u.layout == .automatic && wide) ? .sideBySide : .stacked
        let artworkShare = min(max(u.artworkSize, UnifiedPlayerSettings.artworkRange.lowerBound), UnifiedPlayerSettings.artworkRange.upperBound)
        switch arrangement {
        case .sideBySide:
            let share = min(max(u.lyricsWidth, UnifiedPlayerSettings.lyricsWidthRange.lowerBound), UnifiedPlayerSettings.lyricsWidthRange.upperBound)
            lyricsWidth = (inner.width * share).rounded()
            // Room under the artwork for the title, progress and controls.
            artwork = max(0, min(inner.width - lyricsWidth - pad, inner.height * artworkShare * 1.4, inner.height - 220)).rounded()
        case .stacked:
            lyricsWidth = inner.width
            artwork = u.layout == .lyricsOnly ? 72 : max(72, min(inner.width * artworkShare * 0.5, inner.height * 0.28)).rounded()
        }
        controls = min(max(artwork * 0.14, 34), 60).rounded()
        // The Lyrics Window's text size, scaled up to suit the screen.
        fontSize = max(lyricsFontSize, min(size.height / 24, 60)).rounded()
    }
}

// MARK: - View

struct UnifiedPlayerView: View {
    let session: MusicSessionManager
    let store: SettingsStore
    /// Settings' previews show a given layout; otherwise it's the chosen one.
    var mode: FullscreenMode? = nil
    /// Settings' previews: no exit button, no video players, controls always shown.
    var preview = false
    let exit: () -> Void
    /// The pointer moved in the last few seconds: the exit button and floating controls show, and the pointer with them.
    @State private var awake = true
    @State private var sleep: Task<Void, Never>?
    @Environment(\.colorSchemeContrast) private var contrast

    /// How long a still pointer keeps the chrome up.
    static let idle: Duration = .seconds(3)

    var body: some View {
        let s = store.settings
        let mode = mode ?? s.unified.mode
        GeometryReader { proxy in
            ZStack(alignment: .topTrailing) {
                layout(mode, s, size: proxy.size)
                    .id(mode)
                    .transition(.opacity)
                if !preview && awake { exitButton.transition(.opacity) }
            }
            .background {
                // Colors draws its own field.
                if mode != .colors { UnifiedBackgroundView(style: s.unified.background, session: session) }
            }
        }
        .environment(\.colorScheme, .dark)
        .environment(\.fullscreenAwake, awake || preview)
        .contentShape(Rectangle())
        .onContinuousHover { phase in if case .active = phase { wake() } }
        .onAppear { wake() }
        .onDisappear { sleep?.cancel() }
        .marqueeScope(store, .lyrics)
        .animation(s.animation(Motion.standard), value: session.current?.artworkKey)
        .animation(s.animation(0.45), value: mode)
        .animation(s.animation(0.3), value: awake)
    }

    /// Shows the chrome and starts the idle countdown again; once it runs out, the chrome fades and the pointer hides
    /// until it next moves.
    private func wake() {
        if !awake { awake = true }
        sleep?.cancel()
        guard !preview else { return }
        sleep = Task { @MainActor in
            try? await Task.sleep(for: Self.idle)
            guard !Task.isCancelled else { return }
            awake = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    @ViewBuilder
    private func layout(_ mode: FullscreenMode, _ s: Settings, size: CGSize) -> some View {
        switch mode {
        case .classic: classic(s, size: size)
        case .artwork: ArtworkFullscreen(session: session, store: store, size: size, preview: preview)
        case .colors: ColorsFullscreen(session: session, store: store, size: size, preview: preview)
        case .type: TypeFullscreen(session: session, store: store, size: size, preview: preview)
        }
    }

    /// A legible control on any background: a regular-material disc with an edge, at full strength while awake.
    private var exitButton: some View {
        Button(action: exit) {
            Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(.regularMaterial, in: Circle())
                .hairline(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(contrast == .increased ? 1 : 0.9)
        .padding(20)
        .help("Exit Unified Player (Esc)")
        .accessibilityLabel("Exit Unified Player")
    }

    /// Unified Player as it has always been: the Mini Player's parts beside (or above) the Lyrics Window's lyrics.
    private func classic(_ s: Settings, size: CGSize) -> some View {
        let m = UnifiedMetrics(s.unified, lyricsFontSize: s.lyricsFontSize, size: size)
        return Group {
            switch m.arrangement {
            case _ where !s.unified.classicShowLyrics:
                // Lyrics off: the player alone, centered.
                player(s, m, stacked: false).frame(maxWidth: .infinity)
            case .sideBySide:
                HStack(spacing: m.pad) {
                    player(s, m, stacked: false).frame(maxWidth: .infinity)
                    lyrics(s, m).frame(width: m.lyricsWidth)
                }
            case .stacked:
                VStack(spacing: m.pad * 0.6) {
                    player(s, m, stacked: true)
                    lyrics(s, m).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding(m.pad)
        .frame(width: size.width, height: size.height)
    }

    /// Artwork, title and artist, progress and controls: the Mini Player's parts. Stacked, they sit in a row above
    /// the lyrics; side by side, in a column beside them.
    @ViewBuilder
    private func player(_ s: Settings, _ m: UnifiedMetrics, stacked: Bool) -> some View {
        let current = session.current
        let titleSize = min(max(m.artwork * 0.075, 18), 34)
        // Song details in the content typeface (Appearance › Font), like the lyrics beside them.
        let design = Typography(s, side: 0).design
        let caption = VStack(alignment: stacked ? .leading : .center, spacing: 4) {
            MarqueeText(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing", font: .system(size: titleSize, weight: .bold, design: design))
            MarqueeText(current.map { [$0.artist, $0.album].compactMap { $0 }.joined(separator: " — ") } ?? "Auralis",
                        font: .system(size: titleSize * 0.65, weight: .medium, design: design))
                .foregroundStyle(.secondary)
        }
        let transport = VStack(spacing: 12) {
            if let current { ProgressBar(snapshot: current, accent: s.miniAccentColor, timeSize: ProgressBar.timeSize(title: titleSize)) }
            TransportControls(session: session, size: m.controls, accent: s.miniAccentColor, spacing: m.controls * 0.3,
                              style: s.artworkControlStyle, plain: true, secondary: s.secondary(s.secondaryInMiniPlayer),
                              maxWidth: stacked ? nil : max(m.artwork, 280))
        }
        if stacked {
            HStack(spacing: m.pad * 0.6) {
                // A stacked row only goes portrait when asked to.
                FullscreenCover(session: session, store: store, side: m.artwork, roomForPortrait: s.unified.artworkShape == .portrait,
                                preview: preview)
                VStack(alignment: .leading, spacing: 12) {
                    caption
                    transport.frame(maxWidth: 520)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(spacing: m.pad * 0.5) {
                FullscreenCover(session: session, store: store, side: m.artwork, preview: preview)
                caption.frame(width: max(m.artwork, 280))
                transport.frame(width: max(m.artwork, 280))
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// The Lyrics Window's lyrics (every state, and the same synced lines and highlight), in larger text.
    private func lyrics(_ s: Settings, _ m: UnifiedMetrics) -> some View {
        var settings = s
        settings.lyricsFontSize = m.fontSize
        return LyricsBody(session: session, settings: settings)
    }
}

/// Behind everything: the artwork blurred out to fill the screen, a gradient of its color, or plain dark.
struct UnifiedBackgroundView: View {
    let style: UnifiedBackground
    let session: MusicSessionManager

    var body: some View {
        ZStack {
            Color(white: 0.06)
            switch style {
            case .artwork:
                if let image = Self.blurred(session) {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .scaleEffect(1.2)
                        .id(session.current?.artworkKey)
                        .transition(.opacity)
                    Color.black.opacity(0.45)
                }
            case .gradient:
                let base = session.artworkColor ?? SystemAccent.shared.color
                LinearGradient(colors: [Color(nsColor: base).opacity(0.75), Color(nsColor: base.blended(withFraction: 0.75, of: .black) ?? base)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            case .dark:
                EmptyView()
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private static let cache = NSCache<NSString, NSImage>()
    private static let context = CIContext()

    /// A small copy of the artwork, blurred once per song: scaled up it's smooth, and the screen never re-blurs.
    static func blurred(_ session: MusicSessionManager) -> NSImage? {
        guard let key = session.current?.artworkKey, let small = session.artwork(side: 64, scale: 1) else { return nil }
        if let image = cache.object(forKey: key as NSString) { return image }
        guard let cg = small.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: cg)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: 6).cropped(to: input.extent)
        guard let blurred = context.createCGImage(output, from: output.extent) else { return nil }
        let image = NSImage(cgImage: blurred, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}

// MARK: - Window

/// Escape leaves fullscreen (and so Unified Player); Space plays or pauses, ← and → skip. Nothing in the window takes
/// text, so the keys arrive here unless a focused button (Keyboard navigation) takes Space itself.
private final class UnifiedWindow: NSWindow {
    var onEscape: () -> Void = {}
    var onCommand: (PlaybackCommand) -> Void = { _ in }
    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        switch (event.keyCode, plain) {
        case (53, _): onEscape()
        case (49, true): onCommand(.togglePlayPause)
        case (123, true): onCommand(.previous)
        case (124, true): onCommand(.next)
        default: super.keyDown(with: event)
        }
    }
    override func cancelOperation(_ sender: Any?) { onEscape() }
}

extension EnvironmentValues {
    /// Unified Player's chrome is showing (the pointer moved recently). Outside Unified Player, always.
    @Entry var fullscreenAwake = true
}

extension Notification.Name {
    /// Posted by Settings' "Open Unified Player" button.
    static let openUnifiedPlayer = Notification.Name("AuralisOpenUnifiedPlayer")
}

final class UnifiedPlayerController: NSObject, NSWindowDelegate {
    private let store: SettingsStore
    private let session: MusicSessionManager
    private var window: UnifiedWindow?
    /// The app that was in front, to hand focus back to on the way out.
    private var previousApp: NSRunningApplication?
    private var enteredFullScreen = false
    /// `true` as Unified Player starts covering the screen, `false` once it's gone: the other windows stand down and
    /// come back.
    var onPresent: (Bool) -> Void = { _ in }

    init(store: SettingsStore, session: MusicSessionManager) {
        self.store = store
        self.session = session
    }

    var isOpen: Bool { window != nil }

    /// Opens on `screen` (the Edge Lyrics display, normally). Opening while open just brings it forward.
    func open(on screen: NSScreen?) {
        if let window { return window.makeKeyAndOrderFront(nil) }
        guard let screen = screen ?? NSScreen.main else { return }
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        let window = UnifiedWindow(contentRect: screen.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        window.title = "Unified Player"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.animationBehavior = .none
        let host = NSHostingView(rootView: UnifiedPlayerView(session: session, store: store) { [weak self] in self?.close() })
        host.sizingOptions = [] // The window's size is macOS's to set, fullscreen.
        window.contentView = host
        window.onEscape = { [weak self] in self?.close() }
        window.onCommand = { [weak self] in self?.session.send($0) }
        window.delegate = self
        window.setFrame(screen.frame, display: false)
        self.window = window
        onPresent(true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Fullscreen once the window is key, so the new Space opens with Auralis active.
    func windowDidBecomeKey(_ notification: Notification) {
        guard let window, !window.styleMask.contains(.fullScreen), !enteredFullScreen else { return }
        enteredFullScreen = true
        window.toggleFullScreen(nil)
    }

    /// Leaves fullscreen; Unified Player finishes closing once macOS has left its Space.
    func close() {
        guard let window else { return }
        if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) } else { finish() }
    }

    func windowDidExitFullScreen(_ notification: Notification) { finish() }
    func windowWillClose(_ notification: Notification) { finish() }

    private func finish() {
        guard let window else { return }
        self.window = nil
        enteredFullScreen = false
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil // Stops the lyrics and artwork in it right away.
        onPresent(false)
        previousApp?.activate()
        previousApp = nil
    }
}
