import AppKit

struct ScreenGeometry: Equatable {
    var id: UInt32
    var frame: CGRect
    var visibleFrame: CGRect

    static var current: [ScreenGeometry] {
        NSScreen.screens.map { ScreenGeometry(id: id(of: $0), frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    static func id(of screen: NSScreen) -> UInt32 {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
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

/// Places the Dock companion next to the real Dock. The Dock process is never modified: its geometry is read
/// from the Dock's own window, its preferences and, only if the user allowed Accessibility, the icon bar's frame.
enum DockPositionManager {
    /// Returns `nil` when the Dock's display can't be determined (e.g. mid-move); callers keep the last known Dock.
    static func currentDock(screens: [ScreenGeometry] = ScreenGeometry.current,
                            dockWindows: [CGRect] = dockWindowFrames(), bar: CGRect? = accessibilityBarFrame()) -> DockInfo? {
        guard let screen = dockScreen(windows: dockWindows, screens: screens) else { return nil }
        let edge = DockEdge(rawValue: dockPref("orientation") as? String ?? "bottom") ?? .bottom
        let autohide = dockPref("autohide") as? Bool ?? false
        let tile = CGFloat((dockPref("tilesize") as? NSNumber)?.doubleValue ?? 48)
        let inset: CGFloat
        switch edge {
        case .bottom: inset = screen.visibleFrame.minY - screen.frame.minY
        case .left: inset = screen.visibleFrame.minX - screen.frame.minX
        case .right: inset = screen.frame.maxX - screen.visibleFrame.maxX
        }
        // macOS doesn't inset a secondary display's visible frame for the Dock, so estimate the band there.
        // ponytail: tile + 26 matches the measured 76pt band at tile size 50; Fine-tune Y covers other sizes.
        let thickness = autohide || inset <= 0 ? tile + 26 : inset
        let span = edge == .bottom ? screen.frame.width : screen.frame.height
        let measured = bar.map { edge == .bottom ? $0.width : $0.height }
        return DockInfo(edge: edge, screen: screen, thickness: thickness,
                        length: min(span, measured ?? estimatedLength(tileSize: tile)), autohide: autohide)
    }

    /// While shown, the Dock has one Dock-level window spanning its display. Visible frames can't tell: they
    /// aren't inset on secondary displays, and NSScreen isn't refreshed when the Dock changes displays.
    /// Two different screens (mid-move) or none (Dock hidden) means unknown.
    static func dockScreen(windows: [CGRect], screens: [ScreenGeometry]) -> ScreenGeometry? {
        let matches = Set(windows.compactMap { window in
            screens.first { $0.frame.insetBy(dx: -2, dy: -2).contains(window) && window.width >= $0.frame.width * 0.9 }?.id
        })
        guard matches.count == 1 else { return nil }
        return screens.first { $0.id == matches.first }
    }

    /// Frames (Cocoa coordinates) of the Dock's on-screen Dock-level windows; empty while the Dock is hidden
    /// (auto-hide, full-screen apps). Off-screen ones are skipped: a hidden Dock's window can sit on another
    /// display than the Dock. Window bounds need no permission.
    static func dockWindowFrames() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        return list.compactMap { info in
            guard info[kCGWindowOwnerName as String] as? String == "Dock", info[kCGWindowLayer as String] as? Int == dockLevel,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
            return cocoaRect(fromGlobal: bounds)
        }
    }

    /// The Dock's icon bar, read through Accessibility. Only used when the user granted it; `nil` otherwise.
    static func accessibilityBarFrame() -> CGRect? {
        guard AXIsProcessTrusted(),
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &children) == .success else { return nil }
        for child in children as? [AXUIElement] ?? [] {
            var role: CFTypeRef?, position: CFTypeRef?, size: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &role)
            guard role as? String == kAXListRole,
                  AXUIElementCopyAttributeValue(child, kAXPositionAttribute as CFString, &position) == .success,
                  AXUIElementCopyAttributeValue(child, kAXSizeAttribute as CFString, &size) == .success else { continue }
            var origin = CGPoint.zero, extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            return cocoaRect(fromGlobal: CGRect(origin: origin, size: extent))
        }
        return nil
    }

    /// Converts top-left-origin global coordinates (Core Graphics, Accessibility) to Cocoa screen coordinates.
    static func cocoaRect(fromGlobal rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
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

    // ponytail: without Accessibility, Dock length is estimated from item counts × tile size (magnification and
    // spacers ignored). The dockOffsetX/Y settings are the calibration knob.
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
