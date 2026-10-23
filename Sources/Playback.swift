import Foundation

enum ProviderKind: String, CaseIterable, Codable, Identifiable {
    case spotify, appleMusic, system, demo
    var id: String { rawValue }

    /// Higher wins when several sources are playing and none is already selected.
    var priority: Int {
        switch self {
        case .demo: return 4
        case .spotify: return 3
        case .appleMusic: return 2
        case .system: return 1
        }
    }

    var displayName: String {
        switch self {
        case .spotify: return "Spotify"
        case .appleMusic: return "Apple Music"
        case .system: return "Browsers & other apps"
        case .demo: return "Demo"
        }
    }
}

enum PlaybackCommand: String, CaseIterable, Codable {
    case togglePlayPause, play, pause, next, previous
}

enum RepeatMode: String, Codable, CaseIterable { case off, all, one }

/// Commands behind the optional secondary buttons. A snapshot supports one only if its source reported the matching
/// state (see `PlaybackSnapshot.supports`).
enum SecondaryCommand: Equatable {
    case setShuffle(Bool), setRepeat(RepeatMode), setFavorite(Bool), setVolume(Int)
}

/// One provider's view of its playback session. Missing metadata stays `nil`; nothing is invented.
struct PlaybackSnapshot: Equatable {
    var provider: ProviderKind
    var appBundleID: String?
    var appName: String
    var trackID: String
    var title: String?
    var artist: String?
    var album: String?
    /// Key into `ArtworkManager`; `nil` means the source exposes no artwork for this track.
    var artworkKey: String?
    var artworkURL: URL?
    var isPlaying: Bool
    var duration: TimeInterval?
    var elapsed: TimeInterval?
    var elapsedAt: Date
    /// Playback speed while playing (1 = normal), when the source reports it.
    var rate: Double
    var commands: Set<PlaybackCommand>
    var updatedAt: Date
    // Secondary state. `nil` means the source doesn't expose it, so the matching button is unavailable.
    var shuffle: Bool?
    var repeatMode: RepeatMode?
    /// The modes the source can switch between, in the order the Loop button cycles them.
    var repeatModes: [RepeatMode] = []
    var favorite: Bool?
    /// 0...100, the player's own volume.
    var volume: Int?
    /// A shareable web link the source itself identifies the track by.
    var link: URL?

    init(provider: ProviderKind, appBundleID: String? = nil, appName: String, trackID: String? = nil,
         title: String?, artist: String?, album: String?, artworkKey: String? = nil, artworkURL: URL? = nil,
         isPlaying: Bool, duration: TimeInterval?, elapsed: TimeInterval?, elapsedAt: Date = Date(), rate: Double = 1,
         commands: Set<PlaybackCommand> = Set(PlaybackCommand.allCases), updatedAt: Date = Date()) {
        self.provider = provider
        self.appBundleID = appBundleID
        self.appName = appName
        self.title = Self.clean(title)
        self.artist = Self.clean(artist)
        self.album = Self.clean(album)
        self.artworkKey = Self.clean(artworkKey)
        self.artworkURL = artworkURL
        self.isPlaying = isPlaying
        let duration = Self.validTime(duration).flatMap { $0 > 0 ? $0 : nil }
        self.duration = duration
        var elapsed = Self.validTime(elapsed)
        if let value = elapsed, let duration { elapsed = min(value, duration) }
        self.elapsed = elapsed
        self.elapsedAt = elapsedAt
        self.rate = rate.isFinite && rate > 0 ? rate : 1
        self.commands = commands
        self.updatedAt = updatedAt
        self.trackID = Self.clean(trackID) ?? [self.title, self.artist, self.album].map { $0 ?? "" }.joined(separator: "|")
    }

    var hasMetadata: Bool { title != nil || artist != nil }

    func supports(_ command: SecondaryCommand) -> Bool {
        switch command {
        case .setShuffle: return shuffle != nil
        case .setRepeat(let mode): return repeatMode != nil && repeatModes.contains(mode)
        case .setFavorite: return favorite != nil
        case .setVolume: return volume != nil
        }
    }

    /// The repeat mode after the current one, for the Loop button.
    var nextRepeatMode: RepeatMode? {
        guard let repeatMode, let i = repeatModes.firstIndex(of: repeatMode) else { return repeatModes.first }
        return repeatModes[(i + 1) % repeatModes.count]
    }

    /// Extrapolated playback position at `date`, clamped to the duration.
    func position(at date: Date = Date()) -> TimeInterval? {
        guard var value = elapsed else { return nil }
        if isPlaying { value += max(0, date.timeIntervalSince(elapsedAt)) * rate }
        if let duration { value = min(value, duration) }
        return value
    }

    static func clean(_ string: String?) -> String? {
        guard let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func validTime(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }
}

enum SourceSelection {
    /// Picks the session the UI should show.
    /// - A manual choice wins whenever that source has a fresh session.
    /// - Otherwise the current source is kept while it is still playing (prevents flapping).
    /// - Otherwise the highest-priority playing source, then the current paused one, then the newest paused one.
    /// System sessions that duplicate a dedicated provider's app (e.g. Spotify via Now Playing) are dropped.
    static func select(_ snapshots: [PlaybackSnapshot], current: ProviderKind?, manual: ProviderKind?,
                       now: Date = Date(), staleAfter: TimeInterval = 30) -> PlaybackSnapshot? {
        let dedicatedBundles = Set(snapshots.filter { $0.provider != .system }.compactMap(\.appBundleID))
        let candidates = snapshots.filter { snapshot in
            if now.timeIntervalSince(snapshot.updatedAt) > staleAfter { return false }
            if snapshot.provider == .system, let bundle = snapshot.appBundleID, dedicatedBundles.contains(bundle) { return false }
            return snapshot.hasMetadata || snapshot.isPlaying
        }
        if let demo = candidates.first(where: { $0.provider == .demo }) { return demo }
        if let manual { return candidates.first { $0.provider == manual } }
        if let kept = candidates.first(where: { $0.provider == current && $0.isPlaying }) { return kept }
        if let playing = candidates.filter(\.isPlaying).max(by: { $0.provider.priority < $1.provider.priority }) { return playing }
        if let kept = candidates.first(where: { $0.provider == current }) { return kept }
        return candidates.max { $0.updatedAt < $1.updatedAt }
    }
}

struct ProviderStatus: Equatable {
    enum State: String { case inactive, notInstalled, notRunning, waitingForPermission, permissionDenied, running, failed }
    var state: State
    var detail: String
    var lastUpdate: Date?
}
