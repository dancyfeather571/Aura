import XCTest
@testable import Auralis

final class WallposterTests: XCTestCase {
    func poster(_ width: Double, _ height: Double, _ edit: (inout WallposterSettings) -> Void = { _ in }) -> WallposterSettings {
        var p = WallposterSettings()
        p.width = width
        p.height = height
        edit(&p)
        return p
    }

    func testLargePosterShowsEveryLineAndMoreWhitespace() {
        let small = WallposterLayout(poster(200, 280)), large = WallposterLayout(poster(600, 840))
        XCTAssertEqual(large.lines, [.title, .artist, .album, .details])
        XCTAssertGreaterThan(large.padding, small.padding)
        XCTAssertGreaterThan(large.titleSize, small.titleSize)
    }

    func testSmallPosterKeepsOnlyTitleAndArtist() {
        XCTAssertEqual(WallposterLayout(poster(150, 210)).lines, [.title, .artist])
    }

    func testShortPosterDropsTextRatherThanSquashingArtwork() {
        let l = WallposterLayout(poster(400, 240))
        XCTAssertEqual(l.lines, [])
        XCTAssertGreaterThan(l.artSide, 0)
    }

    func testEverythingFitsInsideThePoster() {
        for (w, h) in [(140.0, 160.0), (200, 280), (300, 420), (300, 600), (900, 1200), (900, 160)] {
            for frame in [true, false] {
                let p = poster(w, h) { $0.frame = frame; $0.frameThickness = 40 }
                let l = WallposterLayout(p)
                let used = l.frame * 2 + l.padding * 2 + l.artSide + (l.lines.isEmpty ? 0 : l.gap + l.lines.map(l.height).reduce(0, +))
                XCTAssertLessThanOrEqual(used, h + 0.5, "\(w)×\(h) frame \(frame)")
                XCTAssertLessThanOrEqual(l.artSide, w - l.frame * 2 - l.padding * 2 + 0.5)
            }
        }
    }

    func testOptionalLinesCanBeTurnedOff() {
        let l = WallposterLayout(poster(600, 840) { $0.showAlbum = false; $0.showDetails = false })
        XCTAssertEqual(l.lines, [.title, .artist])
    }

    func testFrameOffLeavesNoBand() {
        XCTAssertEqual(WallposterLayout(poster(300, 420) { $0.frame = false }).frame, 0)
        XCTAssertEqual(WallposterLayout(poster(300, 420) { $0.frameThickness = 16 }).frame, 16)
    }

    func testArtworkOnlyIsASquareCover() {
        let p = poster(320, 500) { $0.artworkOnly = true }
        let l = WallposterLayout(p)
        XCTAssertEqual(p.contentSize, CGSize(width: 320, height: 320))
        XCTAssertEqual(l.artSide, 320)
        XCTAssertEqual(l.frame, 0)
        XCTAssertEqual(l.lines, [])
    }

    func testResizeClampsAndArtworkOnlyStaysSquare() {
        let p = poster(300, 420)
        XCTAssertEqual(p.resized(by: CGSize(width: 50, height: -30)).width, 350)
        XCTAssertEqual(p.resized(by: CGSize(width: 50, height: -30)).height, 390)
        XCTAssertEqual(p.resized(by: CGSize(width: -1000, height: 5000)).width, WallposterSettings.widthRange.lowerBound)
        XCTAssertEqual(p.resized(by: CGSize(width: -1000, height: 5000)).height, WallposterSettings.heightRange.upperBound)
        let square = poster(300, 420) { $0.artworkOnly = true }.resized(by: CGSize(width: 10, height: 40))
        XCTAssertEqual(square.contentSize, CGSize(width: 340, height: 340))
    }

    func testSettingsPersistAndOlderSettingsGetDefaults() {
        let defaults = UserDefaults(suiteName: "WallposterTests.\(UUID())")!
        let store = SettingsStore(defaults: defaults)
        XCTAssertFalse(store.settings.wallposter.window.enabled)
        XCTAssertEqual(store.settings.wallposter.window.layer, .desktop)
        store.settings.wallposter.window.enabled = true
        store.settings.wallposter.frameHex = "#AA3300"
        store.settings.wallposter.artworkOnly = true
        store.settings.wallposter.window.clickThrough = true
        store.settings.wallposter.window.placement = SavedPlacement(displayID: 3, left: 40, top: 60)
        store.settings.wallposter.width = 512
        let reloaded = SettingsStore(defaults: defaults).settings.wallposter
        XCTAssertEqual(reloaded, store.settings.wallposter)

        // Settings saved before Wallposter existed: no key at all.
        let old = try! JSONSerialization.data(withJSONObject: ["miniLayout": "vinyl"])
        let decoded = Settings.decode(old)
        XCTAssertEqual(decoded.miniLayout, .vinyl)
        XCTAssertEqual(decoded.wallposter, WallposterSettings())
    }

    func testResetLayoutRestoresSizeAndForgetsPosition() {
        var p = poster(700, 900) { $0.window.placement = SavedPlacement(displayID: 1, left: 5, top: 5); $0.frame = false }
        p.resetLayout()
        XCTAssertNil(p.window.placement)
        XCTAssertEqual(p.contentSize, WallposterSettings().contentSize)
        XCTAssertFalse(p.frame, "Reset only touches size and position")
    }

    func testInkContrastsWithBackground() {
        XCTAssertTrue(PosterBackground.paper.color(artwork: nil)!.isLight)
        XCTAssertFalse(PosterBackground.black.color(artwork: nil)!.isLight)
        XCTAssertNil(PosterBackground.glass.color(artwork: nil))
    }
}
