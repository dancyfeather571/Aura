import AppKit
import QuartzCore

/// Draws the artwork styles for Auralis's own Dock icon. Plain Core Graphics, so a frame can be rendered
/// without a view hierarchy, and the same drawing can back previews and, later, other widgets.
enum DockTileRenderer {
    /// The vinyl label (the artwork in the middle) as a fraction of the record's diameter: Auralis's original proportion.
    static let defaultVinylLabel: CGFloat = 0.36
    static let vinylLabelRange: ClosedRange<Double> = 0.25...0.85

    /// `label`: the vinyl label's diameter as a fraction of the record's (ignored by the other styles).
    static func render(_ style: DockTileStyle, artwork: CGImage?, angle: CGFloat = 0, pixels: Int,
                       label: CGFloat = defaultVinylLabel) -> CGImage? {
        guard style != .appIcon, let ctx = bitmap(pixels) else { return nil }
        let body = iconBody(pixels)
        switch style {
        case .appIcon: break
        case .square: square(ctx, body, artwork)
        case .cd, .vinyl: disc(ctx, style, body, artwork, angle, pixels: pixels, label: label)
        case .jewelCase: jewelCase(ctx, body, artwork)
        case .polaroid: polaroid(ctx, body, artwork)
        }
        return ctx.makeImage()
    }

    /// The disc split for Core Animation: only `print` turns (about its center), `under` and `over` stay put.
    static func discParts(_ style: DockTileStyle, artwork: CGImage?, pixels: Int,
                          label: CGFloat = defaultVinylLabel) -> (under: CGImage, print: CGImage, over: CGImage?)? {
        guard style.isDisc, let ctx = bitmap(pixels), let layers = discLayers(style, iconBody(pixels), pixels: pixels, label: label)
        else { return nil }
        clipped(ctx, layers.print, evenOdd: true) { fill(ctx, artwork, layers.printRect) }
        return ctx.makeImage().map { (layers.under, $0, layers.over) }
    }

    /// macOS icon grid: the icon body is 824 of 1024 units, centered, leaving room for the shadow.
    private static func iconBody(_ pixels: Int) -> CGRect {
        let s = CGFloat(pixels)
        return CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * 100 / 1024, dy: s * 100 / 1024)
    }

    private static func bitmap(_ pixels: Int) -> CGContext? {
        guard pixels > 0, let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        return ctx
    }

    // MARK: Styles

    private static func square(_ ctx: CGContext, _ body: CGRect, _ art: CGImage?) {
        let radius = body.width * 185 / 824 // The system icon corner radius.
        let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)
        shadowed(ctx, body) { ctx.addPath(shape); ctx.setFillColor(.black); ctx.fillPath() }
        clipped(ctx, shape) { fill(ctx, art, body) }
        stroke(ctx, shape, white: 1, alpha: 0.12, width: body.width * 0.006)
    }

    /// Everything on a disc that doesn't turn (shadow, grooves, hub, light sheen), drawn once per style and size,
    /// so an animation frame is two image draws around one rotated artwork draw.
    private final class DiscLayers {
        let under: CGImage
        let over: CGImage?
        /// The printed area (CD) or label (vinyl) the rotating artwork is clipped to, even-odd.
        let print: CGPath
        let printRect: CGRect

        init(under: CGImage, over: CGImage?, print: CGPath, printRect: CGRect) {
            self.under = under
            self.over = over
            self.print = print
            self.printRect = printRect
        }
    }

    /// Bounded: resizing the Mini Player passes through many sizes.
    private static let layerCache: NSCache<NSString, DiscLayers> = {
        let cache = NSCache<NSString, DiscLayers>()
        cache.countLimit = 6
        return cache
    }()

    private static func discLayers(_ style: DockTileStyle, _ body: CGRect, pixels: Int, label: CGFloat) -> DiscLayers? {
        // The label only changes the vinyl; clamped so a stray value can't swallow the grooves or the hole.
        let label = style == .vinyl ? min(max(label, CGFloat(vinylLabelRange.lowerBound)), CGFloat(vinylLabelRange.upperBound)) : 0
        let key = "\(style.rawValue)@\(pixels)/\(label)" as NSString
        if let hit = layerCache.object(forKey: key) { return hit }
        let layers = makeDiscLayers(style, body, pixels: pixels, label: label)
        if let layers { layerCache.setObject(layers, forKey: key) }
        return layers
    }

    private static func disc(_ ctx: CGContext, _ style: DockTileStyle, _ body: CGRect, _ art: CGImage?, _ angle: CGFloat, pixels: Int,
                             label: CGFloat) {
        guard let layers = discLayers(style, body, pixels: pixels, label: label) else { return }
        let full = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        ctx.draw(layers.under, in: full)
        clipped(ctx, layers.print, evenOdd: true) {
            rotated(ctx, CGPoint(x: body.midX, y: body.midY), angle) { fill(ctx, art, layers.printRect) }
        }
        if let over = layers.over { ctx.draw(over, in: full) }
    }

    private static func makeDiscLayers(_ style: DockTileStyle, _ body: CGRect, pixels: Int, label: CGFloat) -> DiscLayers? {
        let c = CGPoint(x: body.midX, y: body.midY), r = body.width / 2
        func layer(_ draw: (CGContext) -> Void) -> CGImage? {
            guard let ctx = bitmap(pixels) else { return nil }
            draw(ctx)
            return ctx.makeImage()
        }
        if style == .cd {
            let disc = annulus(c, outer: r, inner: r * 0.125)
            let under = layer { ctx in
                shadowed(ctx, body) { ctx.addPath(disc); ctx.setFillColor(gray: 0.8, alpha: 1); ctx.fillPath(using: .evenOdd) }
                // Clear plastic hub with the mirrored stacking ring around it.
                clipped(ctx, disc, evenOdd: true) {
                    ctx.setBlendMode(.copy)
                    ctx.setFillColor(gray: 1, alpha: 0.22)
                    ctx.fillEllipse(in: circle(c, r * 0.36))
                    ctx.setBlendMode(.normal)
                    clipped(ctx, annulus(c, outer: r * 0.36, inner: r * 0.27), evenOdd: true) {
                        ctx.drawLinearGradient(gradient([(0.92, 1), (0.62, 1), (0.88, 1)]),
                                               start: CGPoint(x: c.x - r, y: c.y + r), end: CGPoint(x: c.x + r, y: c.y - r), options: [])
                    }
                }
            }
            let print = annulus(c, outer: r, inner: r * 0.36)
            let over = layer { ctx in
                // Light reflects off the data side at fixed angles, so the sheen stays put while the print spins.
                clipped(ctx, print, evenOdd: true) {
                    sheen(ctx, c, colors: [.clear, .systemPink, .systemYellow, .systemCyan, .clear, .clear,
                                           .systemPink, .systemYellow, .systemCyan, .clear, .clear], alpha: 0.28)
                    sheen(ctx, c, colors: [.clear, .white, .clear, .clear, .clear, .white, .clear, .clear], alpha: 0.22)
                }
                stroke(ctx, CGPath(ellipseIn: body, transform: nil), white: 1, alpha: 0.45, width: body.width * 0.006)
                stroke(ctx, CGPath(ellipseIn: circle(c, r * 0.125), transform: nil), white: 1, alpha: 0.5, width: body.width * 0.004)
            }
            return under.map { DiscLayers(under: $0, over: over, print: print, printRect: body) }
        }
        let disc = annulus(c, outer: r, inner: r * 0.035)
        // At the default 0.36: grooves to 0.40 of the radius, the dark run-out ring at 0.39, as originally drawn.
        let labelRadius = r * label
        let under = layer { ctx in
            shadowed(ctx, body) { ctx.addPath(disc); ctx.setFillColor(gray: 0.06, alpha: 1); ctx.fillPath(using: .evenOdd) }
            clipped(ctx, disc, evenOdd: true) {
                var radius = r * 0.97, i = 0
                while radius > labelRadius + r * 0.04 {
                    ctx.setStrokeColor(gray: 1, alpha: i % 3 == 0 ? 0.07 : 0.035)
                    ctx.setLineWidth(max(0.5, r * 0.004))
                    ctx.strokeEllipse(in: circle(c, radius))
                    radius -= r * 0.018
                    i += 1
                }
                ctx.setStrokeColor(gray: 0, alpha: 0.6) // Run-out area before the label.
                ctx.setLineWidth(r * 0.02)
                ctx.strokeEllipse(in: circle(c, labelRadius + r * 0.03))
                sheen(ctx, c, colors: [.clear, .white, .clear, .clear, .white, .clear, .clear], alpha: 0.16)
            }
            stroke(ctx, CGPath(ellipseIn: body, transform: nil), white: 1, alpha: 0.12, width: body.width * 0.005)
        }
        return under.map { DiscLayers(under: $0, over: nil, print: annulus(c, outer: labelRadius, inner: r * 0.035),
                                      printRect: circle(c, labelRadius)) }
    }

    private static func jewelCase(_ ctx: CGContext, _ body: CGRect, _ art: CGImage?) {
        let w = body.width, h = w * 0.88
        let box = CGRect(x: body.minX, y: body.midY - h / 2, width: w, height: h)
        let shape = CGPath(roundedRect: box, cornerWidth: w * 0.018, cornerHeight: w * 0.018, transform: nil)
        let spine = w * 0.1, inset = w * 0.03
        shadowed(ctx, box) { ctx.addPath(shape); ctx.setFillColor(gray: 0.08, alpha: 0.85); ctx.fillPath() }
        clipped(ctx, shape) {
            let artRect = CGRect(x: box.minX + spine + inset, y: box.minY + inset, width: w - spine - inset * 2, height: h - inset * 2)
            fill(ctx, art, artRect)
            stroke(ctx, CGPath(rect: artRect, transform: nil), white: 0, alpha: 0.35, width: w * 0.004)
            // Hinge: frosted strip with ridges.
            let hinge = CGRect(x: box.minX, y: box.minY, width: spine, height: h)
            ctx.drawLinearGradient(gradient([(0.32, 0.95), (0.55, 0.95), (0.22, 0.95)]),
                                   start: CGPoint(x: hinge.minX, y: 0), end: CGPoint(x: hinge.maxX, y: 0), options: [])
            ctx.setStrokeColor(gray: 1, alpha: 0.18)
            ctx.setLineWidth(max(0.5, w * 0.003))
            for x in stride(from: hinge.minX + spine * 0.2, to: hinge.maxX, by: spine * 0.2) {
                ctx.strokeLineSegments(between: [CGPoint(x: x, y: hinge.minY), CGPoint(x: x, y: hinge.maxY)])
            }
            // Glare across the upper-left half of the lid.
            let glare = CGMutablePath()
            glare.addLines(between: [CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.minX + w * 0.78, y: box.maxY),
                                     CGPoint(x: box.minX, y: box.minY + h * 0.18)])
            clipped(ctx, glare) {
                ctx.drawLinearGradient(gradient([(1, 0.38), (1, 0.06)]), start: CGPoint(x: box.minX, y: box.maxY),
                                       end: CGPoint(x: box.minX + w * 0.4, y: box.minY + h * 0.55), options: [])
            }
        }
        stroke(ctx, shape, white: 1, alpha: 0.4, width: w * 0.008)
    }

    private static func polaroid(_ ctx: CGContext, _ body: CGRect, _ art: CGImage?) {
        let w = body.width * 0.8, h = w * 1.2, border = w * 0.06
        let card = CGRect(x: body.midX - w / 2, y: body.midY - h / 2, width: w, height: h)
        let shape = CGPath(roundedRect: card, cornerWidth: w * 0.015, cornerHeight: w * 0.015, transform: nil)
        rotated(ctx, CGPoint(x: body.midX, y: body.midY), -0.07) {
            shadowed(ctx, card) { ctx.addPath(shape); ctx.setFillColor(gray: 0.97, alpha: 1); ctx.fillPath() }
            let side = w - border * 2
            let photo = CGRect(x: card.minX + border, y: card.maxY - border - side, width: side, height: side)
            clipped(ctx, CGPath(rect: photo, transform: nil)) { fill(ctx, art, photo) }
        }
    }

    // MARK: Helpers

    private static func circle(_ c: CGPoint, _ r: CGFloat) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2) }

    private static func annulus(_ c: CGPoint, outer: CGFloat, inner: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addEllipse(in: circle(c, outer))
        path.addEllipse(in: circle(c, inner))
        return path
    }

    private static func gradient(_ stops: [(white: CGFloat, alpha: CGFloat)]) -> CGGradient {
        let colors = stops.map { CGColor(gray: $0.white, alpha: $0.alpha) }
        return CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2), colors: colors as CFArray, locations: nil)!
    }

    private static func sheen(_ ctx: CGContext, _ c: CGPoint, colors: [NSColor], alpha: CGFloat) {
        let cg = colors.map { $0.withAlphaComponent($0.alphaComponent * alpha).cgColor }
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: cg as CFArray, locations: nil) else { return }
        CGContextDrawConicGradient(ctx, g, c, .pi / 4)
    }

    /// Aspect-fills `rect` with the artwork, or a neutral note tile when the source has none.
    private static func fill(_ ctx: CGContext, _ art: CGImage?, _ rect: CGRect) {
        guard let art else {
            ctx.drawLinearGradient(gradient([(0.32, 1), (0.14, 1)]), start: CGPoint(x: rect.minX, y: rect.maxY),
                                   end: CGPoint(x: rect.maxX, y: rect.minY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            let config = NSImage.SymbolConfiguration(pointSize: rect.width * 0.45, weight: .light)
                .applying(.init(paletteColors: [.white.withAlphaComponent(0.55)]))
            guard let note = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            note.draw(in: CGRect(x: rect.midX - note.size.width / 2, y: rect.midY - note.size.height / 2,
                                 width: note.size.width, height: note.size.height))
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        let scale = max(rect.width / CGFloat(art.width), rect.height / CGFloat(art.height))
        let w = CGFloat(art.width) * scale, h = CGFloat(art.height) * scale
        ctx.draw(art, in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
    }

    private static func shadowed(_ ctx: CGContext, _ rect: CGRect, _ draw: () -> Void) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -rect.width * 0.012), blur: rect.width * 0.04, color: CGColor(gray: 0, alpha: 0.4))
        draw()
        ctx.restoreGState()
    }

    private static func clipped(_ ctx: CGContext, _ path: CGPath, evenOdd: Bool = false, _ draw: () -> Void) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip(using: evenOdd ? .evenOdd : .winding)
        draw()
        ctx.restoreGState()
    }

    /// Clockwise by `angle` radians, like a record seen from above.
    private static func rotated(_ ctx: CGContext, _ c: CGPoint, _ angle: CGFloat, _ draw: () -> Void) {
        ctx.saveGState()
        ctx.translateBy(x: c.x, y: c.y)
        ctx.rotate(by: -angle)
        ctx.translateBy(x: -c.x, y: -c.y)
        draw()
        ctx.restoreGState()
    }

    private static func stroke(_ ctx: CGContext, _ path: CGPath, white: CGFloat, alpha: CGFloat, width: CGFloat) {
        ctx.addPath(path)
        ctx.setStrokeColor(gray: white, alpha: alpha)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }
}

/// Shows Auralis in the Dock when enabled and paints the current artwork onto its Dock tile.
/// The tile is a picture the Dock process draws; nothing interactive can run inside it, so spinning
/// styles hand the Dock a new frame on a timer, and only while a track is playing.
/// Main thread only; `@unchecked Sendable` just lets the Observation callback hop back to main with `self`.
final class DockTileController: @unchecked Sendable {
    static let framesPerSecond = 10.0
    /// Degrees per second at 1× animation speed: a slow, legible turn rather than a real 33⅓ or CD rpm.
    static let degreesPerSecond = 80.0
    static let pixels = 256

    private let store: SettingsStore
    private let session: MusicSessionManager
    private var timer: Timer?
    private var art: CGImage?
    private var artKey: String?
    private let tileView: NSImageView = {
        let view = NSImageView(frame: NSRect(origin: .zero, size: NSApp.dockTile.size))
        view.imageScaling = .scaleProportionallyUpOrDown
        return view
    }()

    init(store: SettingsStore, session: MusicSessionManager) {
        self.store = store
        self.session = session
        store.observe { [weak self] old, new in
            if old.dockTileEnabled != new.dockTileEnabled || old.dockTileStyle != new.dockTileStyle
                || old.dockTileSpin != new.dockTileSpin || old.animationSpeed != new.animationSpeed
                || old.dockTileVinylLabel != new.dockTileVinylLabel { self?.update() }
        }
        trackSession()
        update()
    }

    /// Re-arms after every change: Observation reports only the first change per registration.
    private func trackSession() {
        withObservationTracking {
            _ = session.current?.isPlaying
            _ = session.artwork
            _ = SpinClock.shared.timeline // Pauses and speed changes: redraw at the shared angle.
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.update(); self?.trackSession() }
        }
    }

    private func update() {
        let s = store.settings
        let policy: NSApplication.ActivationPolicy = s.dockTileEnabled ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            let wasActive = NSApp.isActive
            NSApp.setActivationPolicy(policy)
            // Leaving `.regular` deactivates the app; keep an open Settings window in front.
            if wasActive { NSApp.activate(ignoringOtherApps: true) }
        }
        guard s.dockTileEnabled, s.dockTileStyle != .appIcon, let current = session.current else {
            stopTimer()
            if NSApp.dockTile.contentView != nil {
                NSApp.dockTile.contentView = nil // Back to the bundle icon.
                NSApp.dockTile.display()
            }
            return
        }
        if artKey != current.artworkKey || (art == nil) != (session.artwork == nil) {
            artKey = current.artworkKey
            // Pre-scaled once per track, so each animation frame resamples a small image.
            art = session.artwork(side: CGFloat(Self.pixels), scale: 1)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        // The shared clock stops for a pause and for Reduce Motion: then one frame at its angle is enough.
        if s.dockTileSpin && s.dockTileStyle.isDisc && current.isPlaying && SpinClock.shared.timeline.running {
            startTimer()
        } else {
            stopTimer()
        }
        draw()
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1 / Self.framesPerSecond, repeats: true) { [weak self] _ in self?.tick() }
        timer.tolerance = 0.2 / Self.framesPerSecond
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() { draw() }

    private func draw() {
        // The shared clock's angle, so the icon matches the Mini Player and desktop item. A frame stays up for a tenth of
        // a second, so it shows the angle at the middle of that time: never more than half a frame off either way.
        let turns = SpinClock.shared.timeline.turns(at: CACurrentMediaTime() + 0.5 / Self.framesPerSecond)
        let angle = store.settings.dockTileSpin ? CGFloat(2 * .pi * (turns - turns.rounded(.down))) : 0
        guard let frame = DockTileRenderer.render(store.settings.dockTileStyle, artwork: art, angle: angle, pixels: Self.pixels,
                                                  label: CGFloat(store.settings.dockTileVinylLabel)) else { return }
        tileView.image = NSImage(cgImage: frame, size: NSSize(width: 128, height: 128))
        if NSApp.dockTile.contentView !== tileView { NSApp.dockTile.contentView = tileView }
        NSApp.dockTile.display()
    }
}
