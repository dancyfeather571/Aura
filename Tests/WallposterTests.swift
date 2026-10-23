import WidgetKit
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

final class WallposterDesignTests: XCTestCase {
    var file: URL!

    override func setUp() { file = FileManager.default.temporaryDirectory.appendingPathComponent("WallposterDesigns-\(UUID()).json") }
    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    func testSavingOneDesignLeavesTheOthersAlone() throws {
        var a = PosterDesign()
        a.frameHex = "#5C3D2B"
        var b = PosterDesign()
        b.background = .black
        let savedA = try WallposterDesigns.save(a, id: "A", to: file)
        let savedB = try WallposterDesigns.save(b, id: "B", to: file)
        XCTAssertEqual([savedA.number, savedB.number], [1, 2])
        XCTAssertEqual(savedA.name, "Poster 1")

        var editedA = savedA
        editedA.frameThickness = 20
        try WallposterDesigns.save(editedA, id: "A", to: file)
        let all = WallposterDesigns.load(from: file)
        XCTAssertEqual(all["A"]?.frameThickness, 20)
        XCTAssertEqual(all["A"]?.number, 1, "Keeps its name when edited")
        XCTAssertEqual(all["B"], savedB)
    }

    func testUnsavedDesignLooksDefaultAndOlderFilesDecode() throws {
        XCTAssertEqual(WallposterDesigns.design("missing", from: file), PosterDesign())
        XCTAssertEqual(WallposterDesigns.design(nil, from: file), PosterDesign())
        try Data(#"{"X":{"number":3,"frame":false}}"#.utf8).write(to: file)
        let x = WallposterDesigns.design("X", from: file)
        XCTAssertFalse(x.frame)
        XCTAssertEqual(x.typeface, .system)
        XCTAssertEqual(x.name, "Poster 3")
    }

    func testDesignBecomesTheWidgetStyle() {
        var d = PosterDesign()
        d.typeface = .serif
        d.frameHex = "#C8A57A"
        d.frameThickness = 12.4
        d.artworkOnly = true
        let style = d.style
        XCTAssertEqual(style.design, .serif)
        XCTAssertEqual(style.frameColor.hexString, "#C8A57A")
        XCTAssertEqual(style.frameThickness, 12)
        XCTAssertTrue(style.artworkOnly)
        XCTAssertEqual(d.summary, "Artwork only")
        d.artworkOnly = false
        XCTAssertEqual(d.summary, "Paper, Natural Oak frame, Serif")
    }

    func testUnchosenWidgetsShareOneStableDefault() async throws {
        let query = PosterDesignQuery()
        let first = await query.defaultResult(), second = await query.defaultResult()
        XCTAssertEqual(first?.id, PosterDesign.defaultID, "WidgetKit asks on every read; a fresh ID each time would never stick")
        XCTAssertEqual(first?.id, second?.id)
        XCTAssertEqual(first?.name, "Default")
        let suggested = try await query.suggestedEntities()
        XCTAssertEqual(suggested.first?.id, PosterDesign.defaultID)
        XCTAssertEqual(suggested.last?.name, "New Design")
        XCTAssertNotEqual(suggested.last?.id, PosterDesign.defaultID)
    }

    func testDefaultDesignIsNeverNumbered() throws {
        let saved = try WallposterDesigns.save(PosterDesign(), id: PosterDesign.defaultID, to: file)
        XCTAssertEqual(saved.number, 0)
        XCTAssertEqual(PosterDesign.name(id: PosterDesign.defaultID, saved), "Default")
        XCTAssertEqual(try WallposterDesigns.save(PosterDesign(), id: "B", to: file).number, 1)
    }

    func testLinkRoundTrips() {
        for family in WidgetFamily.posterFamilies {
            let parsed = WallposterLink.parse(WallposterLink.edit(design: "ABC-1", family: family))
            XCTAssertEqual(parsed?.design, "ABC-1")
            XCTAssertEqual(parsed?.family, family)
        }
        XCTAssertNil(WallposterLink.parse(WallposterLink.edit(design: nil, family: .systemSmall))?.design)
        XCTAssertNil(WallposterLink.parse(URL(string: "auralis://other/edit?design=x")!))
        XCTAssertNil(WallposterLink.parse(URL(string: "https://wallposter/edit")!))
    }

    // MARK: Editing

    func session(_ saved: @escaping (PosterDesign) -> Void = { _ in }) -> WallposterEditSession {
        WallposterEditSession(designID: "A", original: PosterDesign(), family: .systemMedium) { saved($0) }
    }

    func testDraftChangesSaveOnlyOnDone() throws {
        var saves: [PosterDesign] = []
        let edit = session { saves.append($0) }
        edit.draft.frame = false
        edit.draft.frameHex = "#B5A06A"
        edit.draft.frameThickness = 3
        edit.draft.background = .artwork
        edit.draft.typeface = .rounded
        edit.draft.showAlbum = false
        edit.draft.showDetails = false
        edit.draft.artworkOnly = true
        XCTAssertTrue(saves.isEmpty, "Previewing never saves")
        try edit.done()
        try edit.done()
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(saves.first, edit.draft)
        edit.cancel()
        XCTAssertEqual(edit.draft, saves.first, "Closing after Done keeps what was saved")
    }

    func testCancelAndClosingDiscardEverything() {
        var saves = 0
        let edit = session { _ in saves += 1 }
        edit.draft.background = .black
        edit.draft.frameThickness = 24
        edit.cancel() // Cancel, Escape and closing the window all end here.
        XCTAssertEqual(edit.draft, PosterDesign())
        XCTAssertEqual(saves, 0)
    }

    func testEditorOpensBesideTheWidgetAndOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 920)
        let size = CGSize(width: 860, height: 570), widget = WidgetFamily.systemLarge.posterSize
        for click in [CGPoint(x: 200, y: 600), CGPoint(x: 1300, y: 300), CGPoint(x: 735, y: 460)] {
            let frame = WallposterEditorController.frame(size: size, click: click, widget: widget, in: screen)
            XCTAssertTrue(screen.contains(frame), "\(click)")
            // Wherever on the widget the click was, the widget lies within a widget's size of it.
            let widgetReach = CGRect(x: click.x - widget.width, y: click.y - widget.height, width: widget.width * 2, height: widget.height * 2)
            if click.x < 400 || click.x > 1100 {
                XCTAssertTrue(frame.maxX <= click.x - widget.width || frame.minX >= click.x + widget.width, "Clear of the widget: \(click) \(frame)")
            }
        }
        let centered = WallposterEditorController.frame(size: size, click: nil, widget: widget, in: screen)
        XCTAssertEqual(centered.midX, screen.midX, accuracy: 1)
    }
}

final class PosterSceneTests: XCTestCase {
    func scene(_ family: WidgetFamily, _ edit: (inout PosterStyle) -> Void = { _ in }) -> (PosterScene, CGRect) {
        var style = PosterStyle()
        edit(&style)
        return (PosterScene(size: family.posterSize, style: style), CGRect(origin: .zero, size: family.posterSize))
    }

    func testSmallFillsTheWidget() {
        let (s, bounds) = scene(.systemSmall)
        XCTAssertTrue(s.fills)
        XCTAssertEqual(s.poster, bounds)
    }

    func testLargeIsOneTallPosterCenteredWithAllItsType() {
        let (s, bounds) = scene(.systemLarge)
        XCTAssertFalse(s.fills)
        XCTAssertNil(s.label)
        XCTAssertEqual(s.poster.width / s.poster.height, PosterScene.ratio, accuracy: 0.01)
        XCTAssertEqual(s.poster.midX, bounds.midX, accuracy: 1)
        XCTAssertTrue(bounds.insetBy(dx: 8, dy: 8).contains(s.poster))
        XCTAssertTrue(s.posterStyle.textInPoster)
        XCTAssertEqual(WallposterLayout(size: s.poster.size, style: s.posterStyle).lines.prefix(2), [.title, .artist])
    }

    func testWideSizesHangAPrintBesideAWallLabel() {
        for family in [WidgetFamily.systemMedium, .systemExtraLarge] {
            let (s, bounds) = scene(family)
            guard let label = s.label else { return XCTFail("\(family.title) has no label") }
            XCTAssertGreaterThan(s.poster.height, s.poster.width, "\(family.title) poster is portrait")
            XCTAssertFalse(s.posterStyle.textInPoster)
            XCTAssertEqual(WallposterLayout(size: s.poster.size, style: s.posterStyle).lines, [])
            XCTAssertFalse(label.intersects(s.poster))
            XCTAssertTrue(bounds.contains(label) && bounds.contains(s.poster))
            let type = WallposterLayout(label: label.size, lines: s.labelLines)
            XCTAssertEqual(type.lines, [.title, .artist, .album, .details], family.title)
            XCTAssertLessThanOrEqual(type.textHeight, label.height)
        }
    }

    func testFillLayoutAndArtworkOnlyKeepTheWholeWidget() {
        XCTAssertTrue(scene(.systemLarge) { $0.composition = .fill }.0.fills)
        XCTAssertTrue(scene(.systemExtraLarge) { $0.artworkOnly = true }.0.fills)
    }

    func testGalleryHasASlimMouldingAndAWiderMat() {
        let size = WidgetFamily.systemLarge.posterSize
        var flat = PosterStyle()
        flat.frameThickness = 12
        var gallery = flat
        gallery.frameStyle = .gallery
        let a = WallposterLayout(size: size, style: flat), b = WallposterLayout(size: size, style: gallery)
        XCTAssertLessThan(b.frame, a.frame)
        XCTAssertGreaterThan(b.padding, a.padding)
    }

    func testOlderDesignsGetThePortraitLayoutAndAFlatFrame() throws {
        let old = try JSONDecoder().decode(PosterDesign.self, from: Data(##"{"number":2,"frameHex":"#5C3D2B"}"##.utf8))
        XCTAssertEqual(old.composition, .portrait)
        XCTAssertEqual(old.frameStyle, .flat)
        XCTAssertFalse(old.glass)
        var d = PosterDesign()
        d.frameStyle = .framed
        d.glass = true
        XCTAssertEqual(d.summary, "Paper, Black framed frame, glass")
        let style = d.style
        XCTAssertEqual(style.frameStyle, .framed)
        XCTAssertTrue(style.glass)
    }
}
