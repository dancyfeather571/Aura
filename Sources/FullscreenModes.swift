import AppKit
import SwiftUI

// The fullscreen player's layouts besides Classic (UnifiedPlayer.swift): Artwork, Colors and Type. Each is a
// presentation of the same session, artwork, motion cover, lyrics and controls as everything else; none has its own
// player. They share the cover (`FullscreenCover`, also Classic's) and the controls that appear when the pointer moves
// (`FullscreenStage`).

extension FullscreenMode {
    var title: String {
        switch self {
        case .classic: return "Classic"
        case .artwork: return "Artwork"
        case .colors: return "Colors"
        case .type: return "Type"
        }
    }

    var summary: String {
        switch self {
        case .classic: return "Artwork, controls and synced lyrics side by side."
        case .artwork: return "The album cover, centered, with the lyrics beneath it if you like."
        case .colors: return "Slowly drifting colors from the artwork, with the lyrics across the middle."
        case .type: return "The song in large type, with the lyrics beneath it."
        }
    }
}

extension FullscreenAlignment {
    var horizontal: HorizontalAlignment { self == .leading ? .leading : self == .center ? .center : .trailing }
    var text: TextAlignment { self == .leading ? .leading : self == .center ? .center : .trailing }
    var frame: Alignment { self == .leading ? .leading : self == .center ? .center : .trailing }
}

// MARK: - Cover

/// The album cover in fullscreen, `side` tall: square, or 3:4 when the shape setting asks for it and the album has a
/// portrait animated cover. Then the slot narrows once a portrait frame is actually up (the playing video's first frame,
/// or a still from it with animation off) and widens back for the next song. A square image is only ever cropped to
/// its own square, never stretched; without a portrait source the cover stays square.
struct FullscreenCover: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let side: CGFloat
    /// Whether the layout has the room for a portrait cover (Classic's stacked row doesn't, unless asked).
    var roomForPortrait = true
    /// Settings' previews: no video players, the static cover (or portrait still) only.
    var preview = false
    @Environment(\.displayScale) private var displayScale
    /// The track whose portrait video has a frame on screen.
    @State private var portraitTrack: String?
    /// A still from the portrait cover, for when it doesn't play.
    @State private var still: (master: URL, image: NSImage)?

    static func wantsPortrait(_ shape: FullscreenArtworkShape, room: Bool, animated: Bool) -> Bool {
        guard room else { return false }
        switch shape {
        case .square: return false
        case .automatic: return animated // As Classic has always done: portrait while its animated cover plays.
        case .portrait: return true
        }
    }

    var body: some View {
        let s = store.settings
        let animated = s.animatedArtworkUnified && !preview
        let trackID = session.current?.trackID
        let tall = Self.wantsPortrait(s.unified.artworkShape, room: roomForPortrait, animated: s.animatedArtworkUnified)
            ? session.motion.artwork(for: session.current)?.tall : nil
        let width = (side * 0.75).rounded()
        let stillUp = tall != nil && still?.master == tall
        let narrow = tall != nil && (animated ? trackID != nil && portraitTrack == trackID : stillUp)
        return ZStack {
            if let image = session.artwork(side: side, scale: displayScale) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .id(session.current?.artworkKey)
                    .transition(.opacity)
            } else {
                Rectangle().fill(.white.opacity(0.08))
                Image(systemName: "music.note").font(.system(size: side * 0.36, weight: .light)).foregroundStyle(.secondary)
            }
            if let tall, animated {
                MotionCover(session: session, shape: .tall, pixels: width * displayScale) { ready in portraitTrack = ready ? trackID : nil }
                    .frame(width: width, height: side)
            } else if tall != nil, stillUp, let image = still?.image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: width, height: side)
                    .transition(.opacity)
            } else if animated {
                MotionCover(session: session, shape: .square, pixels: side * displayScale)
            }
        }
        .frame(width: narrow ? width : side, height: side)
        .animation(s.animation(0.35), value: narrow)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.05, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: side * 0.06, y: side * 0.02)
        .allowsHitTesting(false)
        .task(id: animated ? nil : tall) {
            // Animation off (or a preview) and portrait wanted: a still from the portrait cover's cached video.
            guard let tall, !animated else { return }
            if still?.master != tall { still = nil }
            guard let image = await MotionVideoCache.still(tall, pixels: Int(width * displayScale)), !Task.isCancelled else { return }
            still = (tall, image)
        }
    }
}

// MARK: - Lyrics

/// The lyrics in the Artwork, Colors and Type layouts: the same engine as Classic, the Lyrics Window and Edge Lyrics
/// (`LyricsBody`): every animation, glow, Swell and reactive effect, the timing offset and Reduce Motion, set from the
/// Lyrics settings, at this layout's text size and alignment. Shown as a band where the line being sung sits in the
/// middle and its neighbours fade out above and below. Only timed lyrics: untimed text and messages would crowd a
/// layout built around the cover or the type (Classic shows those).
struct FullscreenLyrics: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let size: CGFloat
    let alignment: LyricAlignment

    /// Room for the sung line (two rows if it wraps) and part of each neighbour, which the stack fades out.
    static func height(_ size: CGFloat) -> CGFloat { (size * 4.4).rounded() }

    var body: some View {
        var settings = store.settings
        settings.lyricsFontSize = size
        settings.lyricsAlignment = alignment
        return Group {
            if case .synced = session.lyrics.state { LyricsBody(session: session, settings: settings) }
        }
        .frame(height: Self.height(size))
        .allowsHitTesting(false)
    }
}

// MARK: - Controls

/// A layout with the playback controls floating at the bottom, shown while the pointer moves and gone 3 s after it
/// stops, so the screen is just the music otherwise.
struct FullscreenStage<Content: View>: View {
    /// The height the controls take at the bottom: layouts keep their content above it, so nothing goes under them.
    static var controlsHeight: CGFloat { 172 }
    let session: MusicSessionManager
    let store: SettingsStore
    var preview = false
    @ViewBuilder let content: Content
    @State private var awake = true
    @State private var sleep: Task<Void, Never>?

    var body: some View {
        let s = store.settings
        ZStack(alignment: .bottom) {
            content
            if awake || preview {
                VStack(spacing: 10) {
                    if let current = session.current { ProgressBar(snapshot: current, accent: s.miniAccentColor) }
                    TransportControls(session: session, size: 44, accent: s.miniAccentColor, spacing: 13, style: s.artworkControlStyle,
                                      plain: true, secondary: s.secondary(s.secondaryInMiniPlayer))
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .frame(width: 520)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.bottom, 36)
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in if case .active = phase { wake() } }
        .onAppear { wake() }
        .onDisappear { sleep?.cancel() }
        .animation(s.animation(0.3), value: awake)
    }

    private func wake() {
        if !awake { awake = true }
        sleep?.cancel()
        guard !preview else { return }
        sleep = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { awake = false }
        }
    }
}

// MARK: - Artwork

/// The cover alone, centered, as large as asked; the title and artist beneath it if wanted.
struct ArtworkFullscreen: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let size: CGSize
    var preview = false

    static func lyricsSize(_ size: CGSize) -> CGFloat { min(max(size.height * 0.03, 18), 40).rounded() }

    static func coverSide(_ u: UnifiedPlayerSettings, size: CGSize, titleSize: CGFloat) -> CGFloat {
        let pad = (min(size.width, size.height) * 0.06).rounded()
        let caption = (u.coverCaption ? titleSize * 3.1 : 0) + (u.coverShowLyrics ? FullscreenLyrics.height(lyricsSize(size)) : 0)
        let share = min(max(u.coverSize, UnifiedPlayerSettings.coverSizeRange.lowerBound), UnifiedPlayerSettings.coverSizeRange.upperBound)
        let room = size.height - FullscreenStage<EmptyView>.controlsHeight - pad
        return max(60, min(size.height * share, room - caption, size.width - pad * 2)).rounded()
    }

    var body: some View {
        let s = store.settings
        let current = session.current
        let titleSize = min(max(size.height * 0.032, 18), 40)
        let side = Self.coverSide(s.unified, size: size, titleSize: titleSize)
        let type = Typography(s, side: 0)
        FullscreenStage(session: session, store: store, preview: preview) {
            VStack(spacing: titleSize * 0.8) {
                FullscreenCover(session: session, store: store, side: side, preview: preview)
                if s.unified.coverCaption {
                    VStack(spacing: 4) {
                        MarqueeText(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing",
                                    font: .system(size: titleSize, weight: .bold, design: type.design))
                        MarqueeText(current.map { $0.artist ?? $0.appName } ?? "Auralis", font: .system(size: titleSize * 0.62, design: type.design))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: max(side, 320))
                    .allowsHitTesting(false)
                }
                if s.unified.coverShowLyrics {
                    FullscreenLyrics(session: session, store: store, size: Self.lyricsSize(size), alignment: .center)
                        .frame(width: min(size.width * 0.8, max(side * 1.6, 520)))
                }
            }
            // Centered in the room above the controls.
            .frame(width: size.width, height: size.height - FullscreenStage<EmptyView>.controlsHeight)
            .padding(.top, (min(size.width, size.height) * 0.03).rounded())
            .frame(width: size.width, height: size.height, alignment: .top)
        }
    }
}

// MARK: - Colors

/// The artwork's colors as a slowly drifting field (Core Animation: the render server moves it, Auralis does no work per
/// frame), the line being sung across the middle and the song in the corner.
struct ColorsFullscreen: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let size: CGSize
    var preview = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let s = store.settings
        let current = session.current
        let pad = (min(size.width, size.height) * 0.06).rounded()
        let type = Typography(s, side: 0)
        let titleSize = min(max(size.height * 0.03, 16), 34)
        let palette = session.artwork.map { ArtworkPalette.colors(of: $0, key: current?.artworkKey ?? "") } ?? []
        FullscreenStage(session: session, store: store, preview: preview) {
            ZStack(alignment: .bottomLeading) {
                ColorField(colors: palette.isEmpty ? ArtworkPalette.fallback : palette, moving: !reduceMotion)
                LinearGradient(colors: [.clear, .black.opacity(0.4)], startPoint: .center, endPoint: .bottom)
                if s.unified.colorsShowLyrics {
                    FullscreenLyrics(session: session, store: store, size: min(size.height / 13, 72).rounded(), alignment: .center)
                        .padding(.horizontal, pad * 1.5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack(spacing: titleSize * 0.8) {
                    FullscreenCover(session: session, store: store, side: titleSize * 3.6, roomForPortrait: false, preview: preview)
                    VStack(alignment: .leading, spacing: 3) {
                        MarqueeText(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing",
                                    font: .system(size: titleSize, weight: .bold, design: type.design))
                        MarqueeText(current.map { $0.artist ?? $0.appName } ?? "Auralis", font: .system(size: titleSize * 0.65, design: type.design))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .frame(maxWidth: size.width * 0.3, alignment: .leading)
                }
                .foregroundStyle(.white)
                .padding(pad)
                .allowsHitTesting(false)
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

/// A few of the artwork's own colors, most vivid first, for the Colors layout.
enum ArtworkPalette {
    static let fallback: [NSColor] = [NSColor(srgbRed: 0.35, green: 0.3, blue: 0.75, alpha: 1), NSColor(srgbRed: 0.75, green: 0.3, blue: 0.55, alpha: 1),
                                      NSColor(srgbRed: 0.2, green: 0.5, blue: 0.7, alpha: 1)]
    private static let cache = NSCache<NSString, NSArray>()

    /// Up to `count` colors: the artwork's pixels grouped by hue (grays apart), each group's weighted average, the most
    /// vivid and plentiful first. Fewer hues than `count`: lighter and darker shades of the first fill the rest.
    static func colors(of image: NSImage, key: String, count: Int = 5) -> [NSColor] {
        let cacheKey = "\(key)#\(count)" as NSString
        if let hit = cache.object(forKey: cacheKey) as? [NSColor] { return hit }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var sums = [(r: CGFloat, g: CGFloat, b: CGFloat, weight: CGFloat)](repeating: (0, 0, 0, 0), count: 13)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let color = NSColor(srgbRed: CGFloat(pixels[i]) / 255, green: CGFloat(pixels[i + 1]) / 255, blue: CGFloat(pixels[i + 2]) / 255, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            let bucket = s < 0.18 || b < 0.12 ? 12 : min(11, Int(h * 12))
            let weight = 0.1 + s * b
            sums[bucket].r += color.redComponent * weight
            sums[bucket].g += color.greenComponent * weight
            sums[bucket].b += color.blueComponent * weight
            sums[bucket].weight += weight
        }
        var result = sums.filter { $0.weight > 0 }.sorted { $0.weight > $1.weight }.prefix(count)
            .map { NSColor(srgbRed: $0.r / $0.weight, green: $0.g / $0.weight, blue: $0.b / $0.weight, alpha: 1) }
        if let base = result.first {
            while result.count < count {
                let shade = CGFloat(result.count) * 0.18
                result.append(base.blended(withFraction: min(0.6, shade), of: result.count % 2 == 0 ? .white : .black) ?? base)
            }
        }
        cache.setObject(result as NSArray, forKey: cacheKey)
        return result
    }
}

/// Soft radial blobs of `colors` drifting over a dark base. Every movement is a repeating Core Animation, so the
/// render server runs it; it pauses while the window is covered or hidden, and stands still with Reduce Motion.
/// A song change crossfades the colors.
struct ColorField: NSViewRepresentable {
    let colors: [NSColor]
    let moving: Bool

    func makeNSView(context: Context) -> ColorFieldView { ColorFieldView() }
    func updateNSView(_ view: ColorFieldView, context: Context) { view.update(colors: colors, moving: moving) }
}

final class ColorFieldView: NSView {
    private let blobs = (0..<5).map { _ in CAGradientLayer() }
    /// Where each blob rests, as fractions of the view.
    private static let anchors: [CGPoint] = [CGPoint(x: 0.2, y: 0.75), CGPoint(x: 0.82, y: 0.8), CGPoint(x: 0.5, y: 0.42),
                                             CGPoint(x: 0.14, y: 0.15), CGPoint(x: 0.86, y: 0.2)]
    private var colors: [NSColor] = []
    private var moving = true
    private var laidOut = CGSize.zero
    private var occlusion: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        for blob in blobs {
            blob.type = .radial
            blob.startPoint = CGPoint(x: 0.5, y: 0.5)
            blob.endPoint = CGPoint(x: 1, y: 1)
            layer?.addSublayer(blob)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(colors new: [NSColor], moving: Bool) {
        if new != colors {
            let fade = !colors.isEmpty
            colors = new
            CATransaction.begin()
            CATransaction.setAnimationDuration(fade ? 1.6 : 0)
            for (i, blob) in blobs.enumerated() {
                let color = new[i % new.count]
                blob.colors = [color.withAlphaComponent(0.9).cgColor, color.withAlphaComponent(0).cgColor]
            }
            layer?.backgroundColor = (new.last?.blended(withFraction: 0.78, of: .black) ?? .black).cgColor
            CATransaction.commit()
        }
        if moving != self.moving { self.moving = moving; drift() }
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOut else { return }
        laidOut = bounds.size
        let diameter = max(bounds.width, bounds.height) * 0.95
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, blob) in blobs.enumerated() {
            blob.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            blob.position = CGPoint(x: bounds.width * Self.anchors[i].x, y: bounds.height * Self.anchors[i].y)
        }
        CATransaction.commit()
        drift()
    }

    /// Each blob wanders to and fro on its own slow period, so the field never visibly repeats.
    private func drift() {
        for (i, blob) in blobs.enumerated() {
            blob.removeAllAnimations()
            guard moving, bounds.width > 0 else { continue }
            let travel = CGPoint(x: bounds.width * (i % 2 == 0 ? 0.22 : -0.2), y: bounds.height * (i < 2 ? -0.25 : 0.22))
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = blob.position
            move.toValue = CGPoint(x: blob.position.x + travel.x, y: blob.position.y + travel.y)
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.85
            grow.toValue = 1.25
            for (animation, period) in [(move, 23.0 + Double(i) * 6), (grow, 17.0 + Double(i) * 4)] {
                animation.duration = period
                animation.autoreverses = true
                animation.repeatCount = .infinity
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animation.beginTime = CACurrentMediaTime() - period * Double(i) / 5 // Out of step with each other.
                blob.add(animation, forKey: animation.keyPath)
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
        occlusion = window.map {
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: $0, queue: .main) { [weak self] _ in
                self?.pauseIfHidden()
            }
        }
        pauseIfHidden()
    }

    /// Covered or hidden, the field holds still: nothing is composited for it until it's seen again.
    private func pauseIfHidden() {
        guard let layer else { return }
        let hidden = window?.occlusionState.contains(.visible) != true
        if hidden, layer.speed != 0 {
            let now = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = 0
            layer.timeOffset = now
        } else if !hidden, layer.speed == 0 {
            let paused = layer.timeOffset
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
            layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - paused
        }
    }

    var isMoving: Bool { (layer?.speed ?? 0) > 0 && blobs.first?.animation(forKey: "position") != nil }

    deinit {
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
    }
}

// MARK: - Type

/// The song as typography: the title large, then artist and album, and the line being sung, aligned and spaced as set.
struct TypeFullscreen: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let size: CGSize
    var preview = false

    /// The title's point size for a screen `size` big at the size setting.
    static func titleSize(_ u: UnifiedPlayerSettings, size: CGSize) -> CGFloat {
        let scale = min(max(u.typeSize, UnifiedPlayerSettings.typeSizeRange.lowerBound), UnifiedPlayerSettings.typeSizeRange.upperBound)
        return (min(size.width / 11, (size.height - FullscreenStage<EmptyView>.controlsHeight) / 5.5) * scale).rounded()
    }

    var body: some View {
        let s = store.settings, u = s.unified
        let current = session.current
        let base = Self.titleSize(u, size: size)
        let spacing = min(max(u.typeSpacing, UnifiedPlayerSettings.typeSpacingRange.lowerBound), UnifiedPlayerSettings.typeSpacingRange.upperBound)
        let type = Typography(s, side: 0)
        let pad = (min(size.width, size.height) * 0.08).rounded()
        let room = CGSize(width: size.width, height: size.height - FullscreenStage<EmptyView>.controlsHeight)
        FullscreenStage(session: session, store: store, preview: preview) {
            VStack(alignment: u.typeAlignment.horizontal, spacing: base * 0.16 * spacing) {
                Text(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing")
                    .font(.system(size: base, weight: .bold, design: type.design))
                    .tracking(-base * 0.02)
                    .lineLimit(3)
                    .lineSpacing(max(0, base * 0.12 * (spacing - 1)))
                    .minimumScaleFactor(0.5)
                Text(current.map { $0.artist ?? $0.appName } ?? "Auralis")
                    .font(.system(size: base * 0.42, weight: .medium, design: type.design))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(2)
                if let album = current?.album {
                    Text(album.uppercased())
                        .font(.system(size: max(12, base * 0.2), weight: .semibold, design: type.design))
                        .tracking(base * 0.02)
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
                if u.typeShowLyrics {
                    // Lyrics align left or centered; right-aligned type keeps them centered beneath it.
                    FullscreenLyrics(session: session, store: store, size: (base * 0.38).rounded(),
                                     alignment: u.typeAlignment == .leading ? .leading : .center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, base * 0.1 * spacing)
                }
            }
            .multilineTextAlignment(u.typeAlignment.text)
            .foregroundStyle(.white)
            .frame(maxWidth: size.width * 0.82, alignment: u.typeAlignment.frame)
            .padding(.horizontal, pad)
            .padding(.top, pad * 0.5)
            // In the room above the controls.
            .frame(width: room.width, height: room.height, alignment: u.typeAlignment.frame)
            .frame(width: size.width, height: size.height, alignment: .top)
            .allowsHitTesting(false)
            .animation(s.animation(0.35), value: current?.trackID)
        }
    }
}
