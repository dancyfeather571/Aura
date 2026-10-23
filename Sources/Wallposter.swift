import AppKit
import WidgetKit

/// Keeps the Wallposter widgets' song current: when the song or its artwork changes, writes it to the app group
/// container and asks WidgetKit to reload them. WidgetKit decides when that happens (it budgets reloads), so a
/// widget can lag a song change; nothing here polls. Position updates and pauses don't count as changes.
final class WallposterPublisher {
    private let store: SettingsStore
    private let session: MusicSessionManager
    /// What the widgets have now; read back at launch so a restart doesn't trigger a reload by itself.
    private var published = WallposterShare.read()
    private var pending: DispatchWorkItem?

    init(store: SettingsStore, session: MusicSessionManager) {
        self.store = store
        self.session = session
        store.observe { [weak self] old, new in
            if old.wallposterSharing != new.wallposterSharing { self?.schedule() }
        }
        trackSession()
        schedule()
    }

    /// Re-arms after every change: Observation reports only the first change per registration.
    private func trackSession() {
        withObservationTracking {
            _ = session.current
            _ = session.artwork
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.schedule(); self?.trackSession() }
        }
    }

    /// A song change arrives in steps (metadata, then artwork); publish once it settles.
    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.publish() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    func publish() {
        guard store.settings.wallposterSharing else {
            published = nil
            if WallposterShare.clear() { reload() }
            return
        }
        // Nothing playing (or not detected yet at launch): the widgets keep the last song.
        guard let current = session.current else { return }
        let artwork = session.artwork
        let key = artwork == nil ? nil : current.artworkKey
        let state = WallposterShare.State(track: PosterTrack(current, color: session.artworkColor),
                                          artworkFile: key.map { "artwork-\(ArtworkManager.key(for: Data($0.utf8))).jpg" })
        guard state != published else { return }
        do {
            try WallposterShare.write(state, artwork: { artwork.flatMap { Self.jpeg($0, key: key ?? "") } })
            published = state
            reload()
        } catch {
            NSLog("[Wallposter] couldn't share the current song: \(error)")
        }
    }

    func reload() { WidgetCenter.shared.reloadTimelines(ofKind: WallposterShare.kind) }

    private static func jpeg(_ image: NSImage, key: String) -> Data? {
        let scaled = ArtworkManager.shared.image(image, key: key, pixels: WallposterShare.artworkPixels)
        guard let cg = scaled.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }
}

extension PosterTrack {
    init(_ snapshot: PlaybackSnapshot, color: NSColor?) {
        self.init(title: snapshot.title, artist: snapshot.artist, album: snapshot.album, duration: snapshot.duration,
                  source: snapshot.appName, colorHex: color?.hexString)
    }
}
