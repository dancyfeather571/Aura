import XCTest
@testable import Auralis

final class MiniPlayerTests: XCTestCase {
    /// The margin the shadow is drawn in passes clicks to the window underneath; the content takes them, and so
    /// does the Dock companion's grab ring.
    func testOnlyTheContentTakesClicks() {
        let store = SettingsStore(defaults: UserDefaults(suiteName: "MiniPlayerTests.\(UUID())")!)
        let session = MusicSessionManager(providers: [])
        let mini = ArtworkWidgetController(store: store, session: session)
        let f = mini.panel.frame
        mini.updateClickRegion(at: NSPoint(x: f.midX, y: f.midY))
        XCTAssertFalse(mini.panel.ignoresMouseEvents, "content")
        mini.updateClickRegion(at: NSPoint(x: f.minX + mini.margin - 2, y: f.midY))
        XCTAssertTrue(mini.panel.ignoresMouseEvents, "shadow margin")
        mini.updateClickRegion(at: NSPoint(x: f.midX, y: f.maxY - mini.margin - 2))
        XCTAssertFalse(mini.panel.ignoresMouseEvents, "just inside the content")
        store.settings.artwork.clickThrough = true
        mini.updateClickRegion(at: NSPoint(x: f.midX, y: f.midY))
        XCTAssertTrue(mini.panel.ignoresMouseEvents, "click-through still passes everything")

        let dock = DockWidgetController(store: store, session: session)
        let d = dock.panel.frame
        dock.updateClickRegion(at: NSPoint(x: d.minX + dock.margin - 2, y: d.midY))
        XCTAssertFalse(dock.panel.ignoresMouseEvents, "grab ring")
        dock.updateClickRegion(at: NSPoint(x: d.minX + 2, y: d.midY))
        XCTAssertTrue(dock.panel.ignoresMouseEvents, "outside the ring")
    }

    func testSavedArtworkWidgetSettingsBecomeSquareMiniPlayerUnchanged() {
        let old = try! JSONSerialization.data(withJSONObject: ["artworkSize": 379, "textPlacement": "below",
                                                               "artwork": ["cornerRadius": 24, "enabled": true]])
        var s = Settings.decode(old)
        XCTAssertEqual(s.miniLayout, .square)
        XCTAssertEqual(s.artwork.cornerRadius, 24)
        // Square keeps the original artwork widget's geometry.
        XCTAssertEqual(MiniPlayerMetrics(s).size, CGSize(width: 379, height: 379 + Typography(s, side: 379).belowHeight))
        s.textPlacement = .hidden
        XCTAssertEqual(MiniPlayerMetrics(s).size, CGSize(width: 379, height: 379))
    }

    func testEveryLayoutHasDistinctPositiveGeometryAcrossSizes() {
        for size in [Settings.artworkSizeRange.lowerBound, 240, Settings.artworkSizeRange.upperBound] {
            var s = Settings()
            s.artworkSize = size
            var seen: [MiniPlayerLayout: CGSize] = [:]
            for layout in MiniPlayerLayout.allCases {
                s.miniLayout = layout
                let m = MiniPlayerMetrics(s)
                XCTAssertGreaterThan(m.size.width, 0)
                XCTAssertGreaterThan(m.size.height, 0)
                XCTAssertLessThanOrEqual(m.art, min(m.size.width, m.size.height), "\(layout) artwork fits")
                seen[layout] = m.size
            }
            XCTAssertGreaterThan(seen[.horizontal]!.width, seen[.horizontal]!.height)
            XCTAssertLessThan(seen[.horizontalSlim]!.height, seen[.horizontal]!.height)
            XCTAssertGreaterThan(seen[.vertical]!.height, seen[.rounded]!.height)
        }
    }

    func testControlsNeverShrinksLayoutsThatReserveControlSpace() {
        var s = Settings()
        for layout in [MiniPlayerLayout.vertical, .minimal, .simple] {
            s.miniLayout = layout
            s.controlsMode = .hover
            let with = MiniPlayerMetrics(s).size
            s.controlsMode = .never
            let without = MiniPlayerMetrics(s).size
            XCTAssertTrue(without.width < with.width || without.height < with.height, "\(layout)")
        }
    }

    func testDiscPartsSplitTheSpinningPrint() throws {
        for style in [DockTileStyle.cd, .vinyl] {
            let parts = try XCTUnwrap(DockTileRenderer.discParts(style, artwork: nil, pixels: 128))
            XCTAssertEqual(parts.under.width, 128)
            XCTAssertEqual(parts.print.width, 128)
        }
        XCTAssertNil(DockTileRenderer.discParts(.square, artwork: nil, pixels: 128))
    }
}
