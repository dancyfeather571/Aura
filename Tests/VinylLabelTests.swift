import XCTest
@testable import Auralis

final class VinylLabelTests: XCTestCase {
    private func redArt() -> CGImage {
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return ctx.makeImage()!
    }

    /// RGBA at a point given as a fraction of the record's radius, right of center.
    private func pixel(_ image: CGImage, atRadius fraction: CGFloat) -> (r: UInt8, a: UInt8) {
        let size = image.width, body = CGFloat(size) * (1 - 200 / 1024.0), radius = body / 2
        let x = Int(CGFloat(size) / 2 + radius * fraction), y = size / 2
        let rep = NSBitmapImageRep(cgImage: image)
        let c = rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
        return (UInt8(c.redComponent * 255), UInt8(c.alphaComponent * 255))
    }

    func testLabelSizeMovesTheArtworkEdgeAndKeepsTheHole() {
        let art = redArt()
        let standard = DockTileRenderer.render(.vinyl, artwork: art, pixels: 400)!
        let large = DockTileRenderer.render(.vinyl, artwork: art, pixels: 400, label: 0.7)!
        let small = DockTileRenderer.render(.vinyl, artwork: art, pixels: 400, label: 0.25)!
        XCTAssertGreaterThan(pixel(standard, atRadius: 0.3).r, 200, "artwork inside the default label")
        XCTAssertLessThan(pixel(standard, atRadius: 0.55).r, 60, "grooves outside it")
        XCTAssertGreaterThan(pixel(large, atRadius: 0.55).r, 200, "a larger label covers more of the record")
        XCTAssertLessThan(pixel(small, atRadius: 0.3).r, 60, "a smaller one less")
        for image in [standard, large, small] {
            // The record's drop shadow shows faintly through the hole, as it always has; the hole itself is unchanged.
            XCTAssertEqual(pixel(image, atRadius: 0).a, pixel(standard, atRadius: 0).a, "the center hole stays the same")
            XCTAssertLessThan(pixel(image, atRadius: 0).a, 128)
            XCTAssertLessThan(pixel(image, atRadius: 0.9).r, 60, "the outer grooves are untouched")
        }
    }

    func testDefaultKeepsTheOriginalProportionAndOldSettingsCarryOver() {
        XCTAssertEqual(DockTileRenderer.defaultVinylLabel, 0.36)
        let s = Settings.decode(try! JSONSerialization.data(withJSONObject: ["miniLayout": "spinningVinyl"]))
        XCTAssertEqual(s.miniVinylLabel, 0.36)
        XCTAssertEqual(s.dockTileVinylLabel, 0.36)
        XCTAssertEqual(s.miniLayout, .spinningVinyl)
    }

    func testCDIgnoresTheLabelSetting() {
        let art = redArt()
        let a = DockTileRenderer.render(.cd, artwork: art, pixels: 200)!, b = DockTileRenderer.render(.cd, artwork: art, pixels: 200, label: 0.8)!
        XCTAssertEqual(NSBitmapImageRep(cgImage: a).tiffRepresentation, NSBitmapImageRep(cgImage: b).tiffRepresentation)
    }
}
