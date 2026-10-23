import XCTest
@testable import Auralis

final class WallposterTests: XCTestCase {
    func layout(_ width: CGFloat, _ height: CGFloat, _ edit: (inout PosterStyle) -> Void = { _ in }) -> WallposterLayout {
        var style = PosterStyle()
        edit(&style)
        return WallposterLayout(size: CGSize(width: width, height: height), style: style)
    }

    func testLargePosterShowsEveryLineAndMoreWhitespace() {
        let small = layout(200, 280), large = layout(600, 840)
        XCTAssertEqual(large.lines, [.title, .artist, .album, .details])
        XCTAssertGreaterThan(large.padding, small.padding)
        XCTAssertGreaterThan(large.titleSize, small.titleSize)
    }

    func testSmallWidgetKeepsOnlyTitleAndArtist() {
        let l = layout(170, 170)
        XCTAssertFalse(l.horizontal)
        XCTAssertEqual(l.lines, [.title, .artist])
    }

    func testWideWidgetsSetTheTypeBesideTheArtwork() {
        for (w, h) in [(364.0, 170.0), (760, 360)] {
            let l = layout(w, h)
            XCTAssertTrue(l.horizontal, "\(w)×\(h)")
            XCTAssertEqual(l.lines.prefix(2), [.title, .artist])
        }
        XCTAssertEqual(layout(760, 360).lines, [.title, .artist, .album, .details])
    }

    func testShortPosterShrinksArtworkForTitleAndArtist() {
        let l = layout(300, 240)
        XCTAssertFalse(l.horizontal)
        XCTAssertEqual(l.lines, [.title, .artist])
        XCTAssertLessThan(l.artSide, 300 - (l.frame + l.padding) * 2)
    }

    func testTinyPosterIsArtworkAlone() {
        XCTAssertEqual(layout(140, 140) { $0.frameThickness = 24 }.lines, [])
        XCTAssertEqual(layout(160, 120).lines, [], "No 30-point column of type beside the artwork")
    }

    func testEverythingFitsInsideThePoster() {
        for (w, h) in [(140.0, 140.0), (170, 170), (364, 170), (364, 382), (760, 382), (200, 280), (900, 1200), (900, 160)] {
            for frame in [true, false] {
                let l = layout(w, h) { $0.frame = frame; $0.frameThickness = 24 }
                let inner = CGSize(width: w - (l.frame + l.padding) * 2, height: h - (l.frame + l.padding) * 2)
                if l.horizontal {
                    XCTAssertLessThanOrEqual(l.artSide, inner.height + 0.5)
                    XCTAssertLessThanOrEqual(l.textHeight, inner.height + 0.5, "\(w)×\(h) frame \(frame)")
                    XCTAssertLessThanOrEqual(l.artSide + l.gap, inner.width)
                } else {
                    let used = l.artSide + (l.lines.isEmpty ? 0 : l.gap + l.textHeight)
                    XCTAssertLessThanOrEqual(used, inner.height + 0.5, "\(w)×\(h) frame \(frame)")
                    XCTAssertLessThanOrEqual(l.artSide, inner.width + 0.5)
                }
            }
        }
    }

    func testOptionalLinesCanBeTurnedOff() {
        XCTAssertEqual(layout(600, 840) { $0.showAlbum = false; $0.showDetails = false }.lines, [.title, .artist])
    }

    func testFrameOffLeavesNoBand() {
        XCTAssertEqual(layout(364, 382) { $0.frame = false }.frame, 0)
        XCTAssertEqual(layout(364, 382) { $0.frameThickness = 16 }.frame, 16)
    }

    func testArtworkOnlyIsJustTheCover() {
        let l = layout(364, 170) { $0.artworkOnly = true }
        XCTAssertEqual(l.artSide, 170)
        XCTAssertEqual(l.frame, 0)
        XCTAssertEqual(l.lines, [])
    }

    func testInkContrastsWithBackground() {
        XCTAssertTrue(PosterBackground.paper.color(artwork: nil).isLight)
        XCTAssertFalse(PosterBackground.black.color(artwork: nil).isLight)
    }

    func testDetailsLine() {
        XCTAssertEqual(PosterView.details(PosterTrack(duration: 222, source: "Music")), "3:42  ·  MUSIC")
        XCTAssertEqual(PosterView.details(nil), "")
    }

    // MARK: Sharing with the widget

    func testShareRoundTripsAndKeepsOnlyCurrentArtwork() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WallposterTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in NSColor.red.setFill(); rect.fill(); return true }
        let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!

        let first = WallposterShare.State(track: PosterTrack(title: "One", artist: "A"), artworkFile: "artwork-1.jpg")
        try WallposterShare.write(first, artwork: { png }, to: dir)
        XCTAssertEqual(WallposterShare.read(from: dir), first)
        XCTAssertNotNil(WallposterShare.artwork(first, in: dir))

        var calls = 0
        let second = WallposterShare.State(track: PosterTrack(title: "Two"), artworkFile: "artwork-2.jpg")
        try WallposterShare.write(second, artwork: { calls += 1; return png }, to: dir)
        try WallposterShare.write(second, artwork: { calls += 1; return png }, to: dir)
        XCTAssertEqual(calls, 1, "Artwork already there isn't re-encoded")
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), ["state.json", "artwork-2.jpg"])

        XCTAssertTrue(WallposterShare.clear(dir))
        XCTAssertNil(WallposterShare.read(from: dir))
        XCTAssertFalse(WallposterShare.clear(dir))
    }

    func testTrackCarriesOnlyWhatThePosterPrints() {
        var snapshot = PlaybackSnapshot(provider: .spotify, appName: "Spotify", trackID: "spotify:track:secret", title: "T", artist: "A",
                                        album: "Al", isPlaying: true, duration: 200, elapsed: 10)
        snapshot.link = URL(string: "https://open.spotify.com/track/secret")
        let track = PosterTrack(snapshot, color: .red)
        XCTAssertEqual(track, PosterTrack(title: "T", artist: "A", album: "Al", duration: 200, source: "Spotify", colorHex: "#FF0000"))
        let json = String(data: try! JSONEncoder().encode(track), encoding: .utf8)!
        XCTAssertFalse(json.contains("secret"))
    }

    func testSharingOnByDefaultAndOlderSettingsCarryOver() {
        XCTAssertTrue(Settings().wallposterSharing)
        // Settings saved by the earlier floating Wallposter: its key is ignored, the rest kept.
        let old = try! JSONSerialization.data(withJSONObject: ["miniLayout": "vinyl", "wallposter": ["width": 300]])
        let decoded = Settings.decode(old)
        XCTAssertEqual(decoded.miniLayout, .vinyl)
        XCTAssertTrue(decoded.wallposterSharing)
    }
}
