import AppKit
import Observation
import SwiftUI

// Living Material: the shared design tokens. Surfaces adopt them as they're touched rather than all at once, so a
// literal elsewhere isn't a mistake yet, just not migrated. SwiftUI views read the accessibility settings from their
// environment; AppKit code (Core Animation layers, window controllers) reads `AccessibilityDisplay`.

/// macOS's display accommodations (System Settings › Accessibility › Display) for code outside SwiftUI's environment.
/// Observable, so a change re-runs whatever read it.
@Observable
final class AccessibilityDisplay {
    static let shared = AccessibilityDisplay()

    // Kept current from macOS's notification; tests set them directly on an instance that doesn't observe.
    var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    var increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

    init(observing: Bool = true) {
        guard observing else { return }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    private func refresh() {
        let w = NSWorkspace.shared
        if reduceMotion != w.accessibilityDisplayShouldReduceMotion { reduceMotion = w.accessibilityDisplayShouldReduceMotion }
        if reduceTransparency != w.accessibilityDisplayShouldReduceTransparency { reduceTransparency = w.accessibilityDisplayShouldReduceTransparency }
        if increaseContrast != w.accessibilityDisplayShouldIncreaseContrast { increaseContrast = w.accessibilityDisplayShouldIncreaseContrast }
    }
}

/// Corner radii. Content inset inside a rounded shape takes `inner`, so the two corners stay concentric.
enum Radius {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 18
    static let xl: CGFloat = 28

    /// The corner for something inset `padding` inside a shape with corner `outer`.
    static func inner(_ outer: CGFloat, padding: CGFloat, minimum: CGFloat = 0) -> CGFloat { max(minimum, outer - padding) }
}

/// Durations at 1× Animation speed (`Settings.animation(_:)` scales them).
enum Motion {
    /// Hover and press.
    static let instant = 0.12
    /// Showing and hiding.
    static let quick = 0.2
    /// Artwork crossfades and content swaps.
    static let standard = 0.35
    /// Layout and mode changes.
    static let deliberate = 0.6
}

/// Text opacity on dark surfaces (fullscreen, notch, over artwork), raised with Increase Contrast.
enum Ink {
    static func secondary(_ contrast: ColorSchemeContrast) -> Double { contrast == .increased ? 0.88 : 0.72 }
    static func tertiary(_ contrast: ColorSchemeContrast) -> Double { contrast == .increased ? 0.7 : 0.5 }
}

extension View {
    /// The fine edge every glass surface gets, stronger with Increase Contrast.
    func hairline<S: InsettableShape>(_ shape: S) -> some View { modifier(Hairline(shape: shape)) }
}

private struct Hairline<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.4 : 0.08),
                                           lineWidth: contrast == .increased ? 1 : 0.5).allowsHitTesting(false))
    }
}

/// The current song's cover at `side` points, pre-scaled for the display, crossfading when the song changes; a
/// placeholder when there's none. Decorative to VoiceOver: the title and artist beside it say what's playing.
struct ArtworkView: View {
    let session: MusicSessionManager
    let side: CGFloat
    let radius: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            if let image = session.artwork(side: side, scale: displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .id(session.current?.artworkKey)
                    .transition(.opacity)
            } else {
                Rectangle().fill(.primary.opacity(0.1))
                Image(systemName: "music.note").font(.system(size: side * 0.4)).foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .accessibilityHidden(true)
    }
}
