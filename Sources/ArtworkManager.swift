import AppKit
import CryptoKit
import CoreImage

/// In-memory cache for artwork handed over as data, plus a size-capped disk cache for artwork fetched by URL.
final class ArtworkManager {
    static let shared = ArtworkManager()

    private let memory = NSCache<NSString, NSImage>()
    private let colors = NSCache<NSString, NSColor>()
    private let scaled = NSCache<NSString, NSImage>()
    private let directory: URL
    private let maxDiskFiles = 60
    private let ioQueue = DispatchQueue(label: "auralis.artwork", qos: .utility)

    init(directory: URL? = nil) {
        memory.countLimit = 24
        scaled.totalCostLimit = 48 << 20
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.alemartinez.Auralis/Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    static func key(for data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func key(for url: URL) -> String { key(for: Data(url.absoluteString.utf8)) }

    /// Registers artwork data under `key` (decoded lazily). Returns false when the data isn't an image.
    @discardableResult
    func insert(_ data: Data, key: String) -> Bool {
        if memory.object(forKey: key as NSString) != nil { return true }
        guard let image = NSImage(data: data) else { return false }
        memory.setObject(image, forKey: key as NSString)
        return true
    }

    func cachedImage(key: String) -> NSImage? { memory.object(forKey: key as NSString) }

    /// Resolves artwork for a snapshot: memory first, then disk, then network (URL artwork only).
    func image(for snapshot: PlaybackSnapshot, completion: @escaping (NSImage?) -> Void) {
        guard let key = snapshot.artworkKey else { return completion(nil) }
        if let image = cachedImage(key: key) { return completion(image) }
        guard let url = snapshot.artworkURL else { return completion(nil) }
        let file = directory.appendingPathComponent(key)
        ioQueue.async { [self] in
            if let data = try? Data(contentsOf: file), let image = NSImage(data: data) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
                memory.setObject(image, forKey: key as NSString)
                return DispatchQueue.main.async { completion(image) }
            }
            URLSession.shared.dataTask(with: url) { data, response, _ in
                let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
                guard ok, let data, let image = NSImage(data: data) else { return DispatchQueue.main.async { completion(nil) } }
                self.memory.setObject(image, forKey: key as NSString)
                self.ioQueue.async {
                    try? data.write(to: file, options: .atomic)
                    self.pruneDisk()
                }
                DispatchQueue.main.async { completion(image) }
            }.resume()
        }
    }

    /// `image` redrawn so its shorter side is exactly `pixels`, for the size and backing scale it is shown at.
    /// Letting the GPU shrink a 640px cover to a ~28px thumbnail samples only a few source pixels and aliases,
    /// worst on 1x displays; Core Graphics' high-quality resampling averages them. Never upscales.
    func image(_ image: NSImage, key: String, pixels: Int) -> NSImage {
        guard pixels > 0, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              min(cg.width, cg.height) > pixels else { return image }
        let cacheKey = "\(key)@\(pixels)" as NSString
        if let hit = scaled.object(forKey: cacheKey) { return hit }
        let ratio = CGFloat(pixels) / CGFloat(min(cg.width, cg.height))
        let width = Int((CGFloat(cg.width) * ratio).rounded()), height = Int((CGFloat(cg.height) * ratio).rounded())
        let space = cg.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let output = context.makeImage() else { return image }
        let result = NSImage(cgImage: output, size: NSSize(width: width, height: height))
        scaled.setObject(result, forKey: cacheKey, cost: width * height * 4)
        return result
    }

    /// Average color of the artwork, used for the optional glow. Computed once per artwork.
    func averageColor(of image: NSImage, key: String) -> NSColor? {
        if let color = colors.object(forKey: key as NSString) { return color }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: cg)
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: input, kCIInputExtentKey: CIVector(cgRect: input.extent)]),
              let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(output, toBitmap: &pixel, rowBytes: 4,
                                                                  bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        colors.setObject(color, forKey: key as NSString)
        return color
    }

    /// Keeps the newest `maxDiskFiles` files.
    private func pruneDisk() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > maxDiskFiles else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        sorted.dropFirst(maxDiskFiles).forEach { try? fm.removeItem(at: $0) }
    }
}
