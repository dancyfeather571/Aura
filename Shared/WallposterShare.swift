import AppKit

/// The current song handed from Auralis to the Wallposter widgets through the app group container: a small JSON
/// file and one downscaled copy of the artwork, nothing else. Auralis writes it; the widget extension only reads it.
enum WallposterShare {
    /// Team-prefixed, so macOS grants it to both targets on signature alone, without a provisioning profile.
    static let appGroup = "UHDS4989DY.com.alemartinez.Auralis"
    static let kind = "Wallposter"
    /// The artwork's shorter side: the extra large widget's artwork at 2x, with a little to spare.
    static let artworkPixels = 720

    struct State: Codable, Equatable {
        var track: PosterTrack
        /// The artwork file next to the state, named for the artwork it holds.
        var artworkFile: String?
    }

    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Wallposter", isDirectory: true)
    }

    static func read(from directory: URL? = directory) -> State? {
        guard let directory, let data = try? Data(contentsOf: directory.appendingPathComponent("state.json")) else { return nil }
        return try? JSONDecoder().decode(State.self, from: data)
    }

    static func artwork(_ state: State, in directory: URL? = directory) -> NSImage? {
        guard let directory, let file = state.artworkFile else { return nil }
        return NSImage(contentsOf: directory.appendingPathComponent(file))
    }

    /// The artwork first (when it isn't there already), then the state pointing to it, then any older artwork,
    /// so a widget reading meanwhile never finds a state without its file.
    static func write(_ state: State, artwork: () -> Data?, to directory: URL? = directory) throws {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if let file = state.artworkFile, !fm.fileExists(atPath: directory.appendingPathComponent(file).path), let data = artwork() {
            try data.write(to: directory.appendingPathComponent(file), options: .atomic)
        }
        try JSONEncoder().encode(state).write(to: directory.appendingPathComponent("state.json"), options: .atomic)
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where name != "state.json" && name != state.artworkFile {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Removes everything shared. Returns whether there was anything.
    @discardableResult
    static func clear(_ directory: URL? = directory) -> Bool {
        guard let directory, FileManager.default.fileExists(atPath: directory.path) else { return false }
        return (try? FileManager.default.removeItem(at: directory)) != nil
    }
}
