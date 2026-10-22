import AppKit

struct ScreenGeometry: Equatable {
    var id: UInt32
    var frame: CGRect
    var visibleFrame: CGRect

    static var current: [ScreenGeometry] {
        NSScreen.screens.map { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return ScreenGeometry(id: id, frame: screen.frame, visibleFrame: screen.visibleFrame)
        }
    }
}

/// A widget position relative to the top-left corner of a specific display, so resizing keeps the
/// top-left corner fixed and positions survive resolution changes.
struct SavedPlacement: Codable, Equatable {
    var displayID: UInt32
    /// Distance from the screen's left edge to the widget's left edge.
    var left: Double
    /// Distance from the screen's top edge to the widget's top edge.
    var top: Double
}

enum WidgetLayoutStore {
    /// Records `frame` relative to the screen it overlaps most.
    static func placement(for frame: CGRect, screens: [ScreenGeometry]) -> SavedPlacement? {
        guard let screen = screens.max(by: { overlap($0.frame, frame) < overlap($1.frame, frame) }) else { return nil }
        return SavedPlacement(displayID: screen.id, left: frame.minX - screen.frame.minX, top: screen.frame.maxY - frame.maxY)
    }

    /// Restores a frame of `size`. If the saved display is gone (monitor unplugged), the widget moves to the
    /// primary screen. The result is always kept on screen; `allowance` lets transparent margins hang off the edge.
    static func frame(for placement: SavedPlacement, size: CGSize, screens: [ScreenGeometry], allowance: CGFloat = 0) -> CGRect? {
        guard let screen = screens.first(where: { $0.id == placement.displayID }) ?? screens.first else { return nil }
        let rect = CGRect(x: screen.frame.minX + placement.left, y: screen.frame.maxY - placement.top - size.height,
                          width: size.width, height: size.height)
        return clamp(rect, into: screen.frame.insetBy(dx: -allowance, dy: -allowance))
    }

    /// Default spot: top-right of the primary screen's visible area.
    static func defaultFrame(size: CGSize, screens: [ScreenGeometry], inset: CGFloat = 24) -> CGRect? {
        guard let screen = screens.first else { return nil }
        return CGRect(x: screen.visibleFrame.maxX - size.width - inset, y: screen.visibleFrame.maxY - size.height - inset,
                      width: size.width, height: size.height)
    }

    static func clamp(_ rect: CGRect, into bounds: CGRect) -> CGRect {
        var r = rect
        r.origin.x = min(max(r.minX, bounds.minX), max(bounds.minX, bounds.maxX - r.width))
        // Keep the top edge visible when the widget is taller than the screen.
        r.origin.y = max(min(r.minY, bounds.maxY - r.height), min(bounds.minY, bounds.maxY - r.height))
        return r
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }
}
