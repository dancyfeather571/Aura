import XCTest
@testable import Auralis

final class DockTileTests: XCTestCase {
    /// Red stand-in for album artwork, with a yellow bar so rotation shows in dumped frames.
    let art: CGImage = {
        let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.85, green: 0.1, blue: 0.2, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        ctx.setFillColor(red: 1, green: 0.8, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 28, y: 0, width: 8, height: 64))
        return ctx.makeImage()!
    }()

    /// RGBA at (x, y) with y measured from the top.
    func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return p
    }

    func testAppIconStyleRendersNothing() {
        XCTAssertNil(DockTileRenderer.render(.appIcon, artwork: art, pixels: 128))
    }

    func testEveryStyleRendersAtRequestedSize() throws {
        let dump = ProcessInfo.processInfo.environment["AURALIS_DUMP_TILES"]
        for style in DockTileStyle.allCases where style != .appIcon {
            for artwork in [art, nil] {
                let image = try XCTUnwrap(DockTileRenderer.render(style, artwork: artwork, angle: 0.5, pixels: 256), "\(style)")
                XCTAssertEqual(image.width, 256)
                XCTAssertEqual(pixel(image, 0, 0)[3], 0, "\(style): corner stays transparent for the Dock")
                if let dump, artwork != nil || style == .vinyl {
                    let url = URL(fileURLWithPath: dump).appendingPathComponent("\(style)\(artwork == nil ? "-none" : "").png")
                    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
                    CGImageDestinationAddImage(dest, image, nil)
                    CGImageDestinationFinalize(dest)
                }
            }
        }
    }

    func testDiscsHaveSpindleHoleAndShowArtwork() throws {
        for style in [DockTileStyle.cd, .vinyl] {
            let image = try XCTUnwrap(DockTileRenderer.render(style, artwork: art, pixels: 256))
            // Only the drop shadow may show through the hole; the disc itself is cut out.
            XCTAssertLessThan(pixel(image, 128, 128)[3], 128, "\(style): center hole is see-through")
            let label = pixel(image, 105, style == .cd ? 60 : 100) // On the printed area / label, left of the bar.
            XCTAssertGreaterThan(label[0], label[1] &+ 60, "\(style): artwork visible \(label)")
        }
    }

    func testSettingsWithoutDockTileKeysKeepDefaults() {
        let old = try! JSONSerialization.data(withJSONObject: ["artworkSize": 300])
        let s = Settings.decode(old)
        XCTAssertEqual(s.artworkSize, 300)
        XCTAssertFalse(s.dockTileEnabled)
        XCTAssertEqual(s.dockTileStyle, .square)
    }
}
