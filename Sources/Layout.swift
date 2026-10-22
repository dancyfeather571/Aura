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

enum DockEdge: String { case bottom, left, right }

struct DockInfo: Equatable {
    var edge: DockEdge
    var screen: ScreenGeometry
    /// Depth of the Dock band (height for a bottom Dock, width for a side Dock).
    var thickness: CGFloat
    /// Estimated length of the icon bar along its edge.
    var length: CGFloat
    var autohide: Bool
}

/// Places the Dock companion next to the real Dock. The Dock process is never modified; its geometry is
/// read from its preferences and from the gap between each screen's frame and visible frame.
enum DockPositionManager {
    static func currentDock(screens: [ScreenGeometry] = ScreenGeometry.current) -> DockInfo? {
        guard !screens.isEmpty else { return nil }
        let edge = DockEdge(rawValue: dockPref("orientation") as? String ?? "bottom") ?? .bottom
        let autohide = dockPref("autohide") as? Bool ?? false
        let tile = CGFloat((dockPref("tilesize") as? NSNumber)?.doubleValue ?? 48)
        func inset(_ s: ScreenGeometry) -> CGFloat {
            switch edge {
            case .bottom: return s.visibleFrame.minY - s.frame.minY
            case .left: return s.visibleFrame.minX - s.frame.minX
            case .right: return s.frame.maxX - s.visibleFrame.maxX
            }
        }
        // The screen showing the Dock is the one whose visible frame is inset on the Dock's edge.
        let screen = screens.max { inset($0) < inset($1) }.flatMap { inset($0) > 0 ? $0 : nil } ?? screens[0]
        let thickness = autohide || inset(screen) <= 0 ? tile + 18 : inset(screen)
        let span = edge == .bottom ? screen.frame.width : screen.frame.height
        return DockInfo(edge: edge, screen: screen, thickness: thickness,
                        length: min(span, estimatedLength(tileSize: tile)), autohide: autohide)
    }

    /// Content rect for a widget of `size` beside the Dock. `trailing` = right of / below the Dock,
    /// `leading` = left of / above it, `center` = centered above a bottom Dock or beside a side Dock.
    /// When there is no room beside a bottom Dock, falls back to centered above it so Dock icons stay uncovered.
    static func frame(for size: CGSize, dock: DockInfo, alignment: DockAlignment, gap: CGFloat = 10,
                      offset: CGSize = .zero) -> CGRect {
        let f = dock.screen.frame
        var rect = CGRect(origin: .zero, size: size)
        switch dock.edge {
        case .bottom:
            let barMinX = f.midX - dock.length / 2, barMaxX = f.midX + dock.length / 2
            let inBand = f.minY + max(gap / 2, (dock.thickness - size.height) / 2)
            let above = CGRect(x: f.midX - size.width / 2, y: f.minY + dock.thickness + gap, width: size.width, height: size.height)
            switch alignment {
            case .trailing: rect.origin = CGPoint(x: barMaxX + gap, y: inBand)
            case .leading: rect.origin = CGPoint(x: barMinX - gap - size.width, y: inBand)
            case .center: rect = above
            }
            if rect.minX < f.minX || rect.maxX > f.maxX { rect = above }
        case .left, .right:
            let barMinY = f.midY - dock.length / 2, barMaxY = f.midY + dock.length / 2
            let x = dock.edge == .left ? f.minX + dock.thickness + gap : f.maxX - dock.thickness - gap - size.width
            switch alignment {
            case .trailing: rect.origin = CGPoint(x: x, y: barMinY - gap - size.height)
            case .leading: rect.origin = CGPoint(x: x, y: barMaxY + gap)
            case .center: rect.origin = CGPoint(x: x, y: f.midY - size.height / 2)
            }
            if rect.minY < f.minY { rect.origin.y = f.minY + gap }
            if rect.maxY > dock.screen.visibleFrame.maxY { rect.origin.y = dock.screen.visibleFrame.maxY - gap - size.height }
        }
        rect = rect.offsetBy(dx: offset.width, dy: offset.height)
        return WidgetLayoutStore.clamp(rect, into: f)
    }

    // ponytail: Dock length is estimated from item counts × tile size (magnification and spacers ignored).
    // The dockOffsetX/Y settings are the calibration knob; an AX-based measurement would need Accessibility access.
    static func estimatedLength(tileSize: CGFloat) -> CGFloat {
        let persistent = (dockPref("persistent-apps") as? [[String: Any]]) ?? []
        let persistentIDs = Set(persistent.compactMap { (($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String) })
        let others = (dockPref("persistent-others") as? [Any])?.count ?? 0
        let runningExtra = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !persistentIDs.contains($0.bundleIdentifier ?? "") && $0.bundleIdentifier != "com.apple.finder"
        }.count
        let showRecents = dockPref("show-recents") as? Bool ?? true
        let recents = showRecents ? min(3, (dockPref("recent-apps") as? [Any])?.count ?? 0) : 0
        let items = 1 /* Finder */ + persistent.count + max(runningExtra, recents) + others + 1 /* Trash */
        let separators = 1 + (runningExtra + recents > 0 ? 1 : 0)
        return CGFloat(items) * tileSize * 1.06 + CGFloat(separators) * tileSize * 0.3 + tileSize * 0.4
    }

    private static func dockPref(_ key: String) -> Any? {
        CFPreferencesCopyAppValue(key as CFString, "com.apple.dock" as CFString)
    }
}
