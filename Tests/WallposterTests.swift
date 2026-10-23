import WidgetKit
import XCTest
@testable import Auralis

final class WallposterTests: XCTestCase {
    func layout(_ width: CGFloat, _ height: CGFloat, _ edit: (inout PosterStyle) -> Void = { _ in }) -> WallposterLayout {
        var style = PosterStyle()
        edit(&style)
        return WallposterLayout(size: CGSize(width: width, height: height), style: style)
    }

    func layout(_ family: WidgetFamily, _ edit: (inout PosterStyle) -> Void = { _ in }) -> WallposterLayout {
        layout(family.posterSize.width, family.posterSize.height, edit)
    }

    func testThePosterIsTheWidgetFromEdgeToEdge() {
        for family in WidgetFamily.posterFamilies {
            let l = layout(family)
            let size = family.posterSize
            XCTAssertEqual(l.paper.width + l.frame * 2, size.width, family.title)
            XCTAssertEqual(l.paper.height + l.frame * 2, size.height, family.title)
            XCTAssertEqual(l.frame, PosterStyle().frameThickness, "The frame is the outermost band: \(family.title)")
        }
    }

    func testLargeAndSmallSetTheDetailsBeneathFullWidthArtwork() {
        for family in [WidgetFamily.systemSmall, .systemLarge] {
            let l = layout(family)
            XCTAssertFalse(l.beside, family.title)
            XCTAssertEqual(l.art.width, l.paper.width - l.padding * 2, "Artwork spans the paper: \(family.title)")
            XCTAssertGreaterThan(l.info.minY, l.art.maxY, family.title)
            XCTAssertEqual(l.lines.prefix(2), [.title, .artist], family.title)
        }
        XCTAssertEqual(layout(.systemLarge).lines, [.title, .artist, .rule, .album, .details])
    }

    func testPortraitKeepsTheCoverSquareWithTheDetailsCenteredBeneath() throws {
        guard #available(macOS 27.0, *) else { throw XCTSkip("Portrait widgets need macOS 27") }
        XCTAssertTrue(WidgetFamily.posterFamilies.contains(.systemExtraLargePortrait))
        let portrait = layout(.systemExtraLargePortrait)
        XCTAssertEqual(WidgetFamily.systemExtraLargePortrait.posterSize, CGSize(width: 344, height: 704))
        XCTAssertTrue(portrait.portrait)
        XCTAssertFalse(portrait.beside)
        XCTAssertEqual(portrait.art.width, portrait.art.height, "the cover isn't cropped to a tall shape")
        XCTAssertEqual(portrait.art.width, portrait.paper.width - portrait.padding * 2, "and spans the paper")
        // Centered in the room the cover leaves: the space above the details is the space below plus the gap after the cover.
        let above = portrait.info.minY - portrait.art.maxY, below = portrait.paper.height - portrait.padding - portrait.info.maxY
        XCTAssertGreaterThan(below, 100, "the details aren't pushed against the cover or the bottom")
        XCTAssertEqual(above - below, max(6, (portrait.padding * 0.8).rounded()), accuracy: 0.5, "details centered in the room under the cover")
        XCTAssertEqual(portrait.lines, [.title, .artist, .rule, .album, .details])
        XCTAssertGreaterThan(portrait.titleSize, layout(.systemLarge).titleSize, "a size bigger with the room to spare")
        for family in [WidgetFamily.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge] {
            XCTAssertFalse(layout(family).portrait, "\(family.title) is laid out as before")
        }
    }

    func testWideSizesPutTheDetailsBesideUnlessAskedForBelow() {
        for family in [WidgetFamily.systemMedium, .systemExtraLarge] {
            let fitted = layout(family)
            XCTAssertTrue(fitted.beside, family.title)
            XCTAssertEqual(fitted.art.width, fitted.art.height, "Square cover beside: \(family.title)")
            let below = layout(family) { $0.infoPlacement = .below }
            XCTAssertFalse(below.beside, family.title)
            XCTAssertEqual(below.art.width, below.paper.width - below.padding * 2)
            XCTAssertEqual(below.lines.prefix(2), [.title, .artist], family.title)
        }
    }

    func testEverythingFitsOnThePaper() {
        let sizes = WidgetFamily.posterFamilies.map(\.posterSize) + [CGSize(width: 140, height: 140), CGSize(width: 900, height: 160)]
        for size in sizes {
            for edit: (inout PosterStyle) -> Void in [{ _ in }, { $0.infoPlacement = .below }, { $0.frameThickness = 24; $0.infoSize = 1; $0.textScale = 1.3 },
                                                      { $0.frameStyle = .gallery; $0.infoSize = 0 }] {
                let l = layout(size.width, size.height, edit)
                let paper = CGRect(origin: .zero, size: l.paper)
                XCTAssertTrue(paper.insetBy(dx: -0.5, dy: -0.5).contains(l.art), "\(size) art \(l.art)")
                XCTAssertTrue(paper.insetBy(dx: -0.5, dy: -0.5).contains(l.info), "\(size) info \(l.info)")
                XCTAssertFalse(l.art.intersects(l.info), "\(size)")
                XCTAssertLessThanOrEqual(l.textHeight, l.info.height + 0.5, "\(size)")
                XCTAssertGreaterThanOrEqual(l.titleSize, WallposterLayout.minTitle)
            }
        }
    }

    func testExtraLinesGoBeforeTheTitleShrinks() {
        let tight = layout(.systemLarge) { $0.infoSize = 0 }, roomy = layout(.systemLarge) { $0.infoSize = 1 }
        XCTAssertLessThanOrEqual(tight.lines.count, roomy.lines.count)
        XCTAssertEqual(tight.lines.prefix(2), [.title, .artist])
        XCTAssertGreaterThanOrEqual(tight.titleSize, 14, "Title stays prominent; extras went first")
        XCTAssertGreaterThan(layout(.systemLarge) { $0.textScale = 1.3 }.titleSize, layout(.systemLarge) { $0.textScale = 0.8 }.titleSize)
    }

    func testOptionalLinesAndSeparatorCanBeTurnedOff() {
        XCTAssertEqual(layout(.systemLarge) { $0.showAlbum = false; $0.showDetails = false }.lines, [.title, .artist])
        XCTAssertEqual(layout(.systemLarge) { $0.showRule = false }.lines, [.title, .artist, .album, .details])
    }

    func testFrameOffAndGalleryMat() {
        XCTAssertEqual(layout(.systemLarge) { $0.frame = false }.frame, 0)
        let flat = layout(.systemLarge) { $0.frameThickness = 12 }, gallery = layout(.systemLarge) { $0.frameThickness = 12; $0.frameStyle = .gallery }
        XCTAssertLessThan(gallery.frame, flat.frame)
        XCTAssertGreaterThan(gallery.padding, flat.padding)
    }

    func testArtworkOnlyIsJustTheCover() {
        let l = layout(364, 170) { $0.artworkOnly = true }
        XCTAssertEqual(l.art, CGRect(x: 0, y: 0, width: 364, height: 170))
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

final class PosterDesignStyleTests: XCTestCase {
    func testOlderDesignsKeepTheirLookAndGetTheNewDefaults() throws {
        let old = try JSONDecoder().decode(PosterDesign.self, from: Data(##"{"number":2,"frameHex":"#5C3D2B","composition":"portrait","shadow":0.7}"##.utf8))
        XCTAssertEqual(old.frameHex, "#5C3D2B")
        XCTAssertEqual(old.infoPlacement, .fitted)
        XCTAssertEqual(old.infoSize, 0.5)
        XCTAssertTrue(old.showRule)
        var d = PosterDesign()
        d.frameStyle = .framed
        d.glass = true
        d.infoPlacement = .below
        d.textScale = 1.2
        XCTAssertEqual(d.summary, "Paper, Black framed frame, glass")
        let style = d.style
        XCTAssertEqual(style.frameStyle, .framed)
        XCTAssertTrue(style.glass)
        XCTAssertEqual(style.infoPlacement, .below)
        XCTAssertEqual(style.textScale, 1.2)
    }
}
