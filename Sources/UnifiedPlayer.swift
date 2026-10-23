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
    let exit: () -> Void
    @Environment(\.displayScale) private var displayScale
    /// The track whose portrait motion cover has a frame on screen: the artwork reshapes for it only then.
    @State private var portraitTrack: String?

    var body: some View {
        let s = store.settings
        GeometryReader { proxy in
            let m = UnifiedMetrics(s.unified, lyricsFontSize: s.lyricsFontSize, size: proxy.size)
            ZStack(alignment: .topTrailing) {
                Group {
                    switch m.arrangement {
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
                .frame(width: proxy.size.width, height: proxy.size.height)
                Button(action: exit) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .opacity(0.7)
                .padding(20)
                .help("Exit Unified Player (Esc)")
                .accessibilityLabel("Exit Unified Player")
            }
            .background { UnifiedBackgroundView(style: s.unified.background, session: session) }
        }
        .environment(\.colorScheme, .dark)
        .marqueeScope(store, .lyrics)
        .animation(s.animation(0.35), value: session.current?.artworkKey)
    }

    /// Artwork, title and artist, progress and controls: the Mini Player's parts. Stacked, they sit in a row above
    /// the lyrics; side by side, in a column beside them.
    @ViewBuilder
    private func player(_ s: Settings, _ m: UnifiedMetrics, stacked: Bool) -> some View {
        let current = session.current
        let titleSize = min(max(m.artwork * 0.075, 18), 34)
        let caption = VStack(alignment: stacked ? .leading : .center, spacing: 4) {
            MarqueeText(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing", font: .system(size: titleSize, weight: .bold))
            MarqueeText(current.map { [$0.artist, $0.album].compactMap { $0 }.joined(separator: " — ") } ?? "Auralis",
                        font: .system(size: titleSize * 0.65, weight: .medium))
                .foregroundStyle(.secondary)
        }
        let transport = VStack(spacing: 12) {
            if let current { ProgressBar(snapshot: current, accent: s.miniAccentColor) }
            TransportControls(session: session, size: m.controls, accent: s.miniAccentColor, spacing: m.controls * 0.3,
                              style: s.artworkControlStyle, plain: true, secondary: s.secondary(s.secondaryInMiniPlayer),
                              maxWidth: stacked ? nil : max(m.artwork, 280))
        }
        if stacked {
            HStack(spacing: m.pad * 0.6) {
                artwork(m.artwork, portrait: false)
                VStack(alignment: .leading, spacing: 12) {
                    caption
                    transport.frame(maxWidth: 520)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(spacing: m.pad * 0.5) {
                artwork(m.artwork, portrait: true)
                caption.frame(width: max(m.artwork, 280))
                transport.frame(width: max(m.artwork, 280))
            }
            .frame(maxHeight: .infinity)
        }
    }

    /// With `portrait` (side by side, where there's height to spare) a 3:4 motion cover is preferred: the square slot
    /// narrows to it once its first frame is up, and widens back for the next song. Otherwise the square one plays.
    private func artwork(_ side: CGFloat, portrait: Bool) -> some View {
        let s = store.settings
        let trackID = session.current?.trackID
        let tall = portrait && s.animatedArtworkUnified && session.motion.artwork(for: session.current)?.tall != nil
        let narrow = tall && trackID != nil && portraitTrack == trackID
        let width = (side * 0.75).rounded()
        return ZStack {
            if let image = session.artwork(side: side, scale: displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .id(session.current?.artworkKey)
                    .transition(.opacity)
            } else {
                Rectangle().fill(.white.opacity(0.08))
                Image(systemName: "music.note").font(.system(size: side * 0.36, weight: .light)).foregroundStyle(.secondary)
            }
            if tall {
                MotionCover(session: session, shape: .tall, pixels: width * displayScale) { ready in portraitTrack = ready ? trackID : nil }
                    .frame(width: width, height: side)
            } else if s.animatedArtworkUnified {
                MotionCover(session: session, shape: .square, pixels: side * displayScale)
            }
        }
        .frame(width: narrow ? width : side, height: side)
        .animation(s.animation(0.35), value: narrow)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.05, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: side * 0.06, y: side * 0.02)
        .allowsHitTesting(false)
    }

    /// The Lyrics Window's lyrics (every state, and the same synced lines and highlight), in larger text.
    private func lyrics(_ s: Settings, _ m: UnifiedMetrics) -> some View {
        var settings = s
        settings.lyricsFontSize = m.fontSize
        return LyricsBody(session: session, settings: settings)
    }
}

/// Behind everything: the artwork blurred out to fill the screen, a gradient of its color, or plain dark.
private struct UnifiedBackgroundView: View {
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

/// Escape leaves fullscreen (and so Unified Player). Nothing in the window takes text, so the key arrives here.
private final class UnifiedWindow: NSWindow {
    var onEscape: () -> Void = {}
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { onEscape() }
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
