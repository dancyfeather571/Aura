import AppKit
import SwiftUI

// MARK: - When to notify

/// Decides whether a playback update deserves a song notification.
/// - Track change: a different song is playing (also when it was changed while paused and then started).
/// - Playback start: playing after not playing, when that option is on.
/// Songs are compared by normalized title only: sources disagree on artist strings ("A & B" vs "A"), and a source
/// switch or metadata refresh must not count as a new song. The same song is never announced twice within
/// `repeatWindow`, which also covers a brief gap while sources hand over.
struct NotificationTrigger {
    static let repeatWindow: TimeInterval = 10

    /// The last song seen playing.
    private var heard: String?
    private var playing = false
    /// When playback last stopped; a shorter gap than `handover` (sources switching) isn't a new start.
    private var stoppedAt: Date?
    private var lastShown: (key: String, at: Date)?
    static let handover: TimeInterval = 2

    static func key(_ snapshot: PlaybackSnapshot) -> String? {
        let key = (snapshot.title ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
        return key.isEmpty ? nil : key
    }

    mutating func update(_ snapshot: PlaybackSnapshot?, trackChanges: Bool, playbackStarts: Bool, now: Date) -> Bool {
        let isPlaying = snapshot?.isPlaying == true
        defer {
            if playing && !isPlaying { stoppedAt = now }
            playing = isPlaying
        }
        guard let snapshot, isPlaying, let key = Self.key(snapshot) else { return false }
        let changed = key != heard
        let started = !playing && (stoppedAt.map { now.timeIntervalSince($0) >= Self.handover } ?? true)
        heard = key
        guard (changed && trackChanges) || (started && playbackStarts) else { return false }
        if let last = lastShown, last.key == key, now.timeIntervalSince(last.at) < Self.repeatWindow { return false }
        lastShown = (key, now)
        return true
    }
}

// MARK: - Banner

enum BannerLayout {
    static let size = CGSize(width: 340, height: 76)
    /// Transparent room for the shadow.
    static let margin: CGFloat = 16

    /// The window frame (banner plus margin) at `position` inside a display's visible area.
    static func frame(_ position: BannerPosition, visible: CGRect) -> CGRect {
        let w = size.width + margin * 2, h = size.height + margin * 2, inset: CGFloat = 12 - margin
        let x: CGFloat
        switch position {
        case .topLeft, .bottomLeft: x = visible.minX + inset
        case .topCenter, .bottomCenter: x = visible.midX - w / 2
        case .topRight, .bottomRight: x = visible.maxX - w - inset
        }
        let top = position == .topLeft || position == .topCenter || position == .topRight
        return CGRect(x: x.rounded(), y: top ? visible.maxY - h - inset : visible.minY + inset, width: w, height: h)
    }

    /// Slides in from its own edge.
    static func entry(_ position: BannerPosition) -> CGFloat {
        switch position {
        case .topLeft, .topCenter, .topRight: return 14
        case .bottomLeft, .bottomCenter, .bottomRight: return -14
        }
    }
}

struct SongBannerView: View {
    let session: MusicSessionManager
    let store: SettingsStore
    let dismiss: () -> Void
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let s = store.settings
        let current = session.current
        let type = Typography(s, side: 0)
        HStack(spacing: 12) {
            ZStack {
                if let image = session.artwork(side: 52, scale: displayScale) {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .id(current?.artworkKey).transition(.opacity)
                } else {
                    Color.primary.opacity(0.1)
                    Image(systemName: "music.note").font(.system(size: 20)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("NOW PLAYING" + (current.map { " · \($0.appName.uppercased())" } ?? ""))
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                MarqueeText(current.map { $0.title ?? "Unknown title" } ?? "Nothing Playing",
                            font: .system(size: 14, weight: type.titleWeight, design: type.design))
                MarqueeText(current.map { $0.artist ?? $0.appName } ?? "", font: .system(size: 12, design: type.design))
                    .foregroundStyle(.secondary)
            }
            .marqueeScope(store, .notifications)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: BannerLayout.size.width, height: BannerLayout.size.height)
        .background {
            ZStack {
                BackdropView(style: .glass, cornerRadius: 18)
                if s.notifyArtworkColors, let color = session.artworkColor {
                    LinearGradient(colors: [Color(nsColor: color).opacity(0.45), Color(nsColor: color).opacity(0.1)],
                                   startPoint: .leading, endPoint: .trailing)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .hairline(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: dismiss)
        .help("Click to dismiss")
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Dismiss", dismiss)
        .padding(BannerLayout.margin)
        .animation(s.animation(0.3), value: current?.artworkKey)
    }
}

/// One banner per chosen display; a new notification while one shows restarts its timer instead of stacking.
final class SongBannerController {
    private let store: SettingsStore
    private let session: MusicSessionManager
    private var panels: [WidgetPanel] = []
    private var hideWork: DispatchWorkItem?

    init(store: SettingsStore, session: MusicSessionManager) {
        self.store = store
        self.session = session
    }

    func show(on screens: [NSScreen]) {
        let s = store.settings
        hideWork?.cancel()
        if panels.isEmpty {
            panels = screens.map { screen in
                let panel = WidgetPanel()
                panel.level = .statusBar
                panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .auxiliary]
                panel.appearance = WidgetWindowController.appearance(for: s.theme)
                panel.contentView = NSHostingView(rootView: SongBannerView(session: session, store: store) { [weak self] in self?.hide() })
                let frame = BannerLayout.frame(s.notifyPosition, visible: screen.visibleFrame)
                let rise = AccessibilityDisplay.shared.reduceMotion ? 0 : BannerLayout.entry(s.notifyPosition)
                panel.setFrame(frame.offsetBy(dx: 0, dy: rise), display: false)
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.3 / max(0.25, s.animationSpeed)
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1
                    panel.animator().setFrame(frame, display: true)
                }
                return panel
            }
        }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + s.notifyDuration, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        let closing = panels
        panels = []
        let s = store.settings
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25 / max(0.25, s.animationSpeed)
            for panel in closing {
                panel.animator().alphaValue = 0
                let rise = AccessibilityDisplay.shared.reduceMotion ? 0 : BannerLayout.entry(s.notifyPosition)
                panel.animator().setFrame(panel.frame.offsetBy(dx: 0, dy: rise), display: true)
            }
        }, completionHandler: {
            closing.forEach { $0.orderOut(nil) }
        })
    }
}

// MARK: - Controller

extension Notification.Name {
    /// Posted by Settings' "Show Test Notification" button.
    static let auralisTestNotification = Notification.Name("AuralisTestNotification")
}

final class SongNotificationController {
    private let store: SettingsStore
    private let session: MusicSessionManager
    private let notch: NotchController?
    private let banner: SongBannerController
    private var trigger = NotificationTrigger()
    /// The session settles over the first seconds (providers start one by one): nothing is announced then.
    private let quietUntil = Date().addingTimeInterval(4)

    init(store: SettingsStore, session: MusicSessionManager, notch: NotchController?) {
        self.store = store
        self.session = session
        self.notch = notch
        banner = SongBannerController(store: store, session: session)
        NotificationCenter.default.addObserver(forName: .auralisTestNotification, object: nil, queue: .main) { [weak self] _ in
            self?.present()
        }
        trackSession()
    }

    private func trackSession() {
        withObservationTracking {
            _ = session.current
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.update(); self?.trackSession() }
        }
    }

    private func update() {
        let s = store.settings
        // The trigger follows playback even while notifications are off, so turning them on doesn't announce stale changes.
        let fire = trigger.update(session.current, trackChanges: s.notifyOnTrackChange, playbackStarts: s.notifyOnPlaybackStart, now: Date())
        guard fire, s.notifyEnabled, Date() > quietUntil else { return }
        present()
    }

    private func present() {
        let s = store.settings
        announce()
        // Notch style uses the notch where it's showing; otherwise (notch off, or hidden for a full-screen app) a banner.
        if s.notifyStyle == .notch, notch?.peek(duration: s.notifyDuration) == true { return }
        let ids = NotchController.targets(s.notifyDisplays, chosen: s.notifyDisplayID, displays: NSScreen.screens.map(ScreenGeometry.id(of:)))
        let fullScreen = FullScreenSpaces.displays()
        let screens = NSScreen.screens.filter { ids.contains(ScreenGeometry.id(of: $0)) && !fullScreen.contains(ScreenGeometry.id(of: $0)) }
        if !screens.isEmpty { banner.show(on: screens) }
    }

    /// VoiceOver says what the notification shows, since a banner or the notch can't be read as it appears.
    private func announce() {
        guard let current = session.current else { return }
        let song = [current.title, current.artist].compactMap { $0 }.joined(separator: ", ")
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "Now playing: \(song)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
