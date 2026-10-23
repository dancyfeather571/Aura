import XCTest
@testable import Auralis

final class DesktopWidgetTests: XCTestCase {
    private let a = SavedPlacement(displayID: 1, left: 100, top: 50)
    private let b = SavedPlacement(displayID: 3, left: 400, top: 300)

    func testEachModeKeepsItsOwnPositionAndSize() {
        var s = Settings()
        s.artwork.placement = a
        s.artworkSize = 200
        s.setMiniMode(.desktop)
        XCTAssertEqual(s.artwork.placement, a, "a first visit starts where the Mini Player is")
        XCTAssertEqual(s.artworkSize, 200)
        s.artwork.placement = b
        s.artworkSize = 320
        s.setMiniMode(.floating)
        XCTAssertEqual(s.artwork.placement, a)
        XCTAssertEqual(s.artworkSize, 200)
        s.setMiniMode(.desktop)
        XCTAssertEqual(s.artwork.placement, b)
        XCTAssertEqual(s.artworkSize, 320)
        s.setMiniMode(.desktop)
        XCTAssertEqual(s.artwork.placement, b, "choosing the current mode changes nothing")
    }

    func testFloatingByDefaultAndOldSettingsCarryOver() {
        let old = try! JSONSerialization.data(withJSONObject: ["artworkSize": 150, "theme": "light"])
        let s = Settings.decode(old)
        XCTAssertEqual(s.miniMode, .floating)
        XCTAssertEqual(s.artworkSize, 150)
        XCTAssertFalse(s.miniUsesSystemLook)
    }

    func testDesktopWidgetSitsBetweenDesktopIconsAndAppWindows() {
        let icons = Int(CGWindowLevelForKey(.desktopIconWindow))
        XCTAssertGreaterThan(WidgetWindowController.desktopLevel.rawValue, icons)
        XCTAssertLessThan(WidgetWindowController.desktopLevel.rawValue, NSWindow.Level.normal.rawValue)
    }
}

final class DesktopGridTests: XCTestCase {
    /// The real desktop measured during development: built-in display 1470 × 956, menu bar 33, Finder icons of 76 pt
    /// at text size 10 and grid spacing 1: SOLUS and the Applications stack at the top of the rightmost column.
    private let visible = CGRect(x: 0, y: 62, width: 1470, height: 861)
    private let options = FinderDesktopOptions(["IconViewSettings": ["iconSize": 76, "textSize": 10, "gridSpacing": 1,
                                                                     "labelOnBottom": 1, "showItemInfo": 1]])
    private let icons = [CGRect(x: 1380, y: 956 - 41 - 76, width: 76, height: 76), CGRect(x: 1380, y: 956 - 161 - 76, width: 76, height: 76)]

    func testReadsFinderViewOptions() {
        XCTAssertEqual(options.iconSize, 76)
        XCTAssertEqual(options.textSize, 10)
        XCTAssertTrue(options.showItemInfo)
        XCTAssertEqual(FinderDesktopOptions(nil), FinderDesktopOptions(), "missing preferences keep Finder's defaults")
    }

    func testEstimatedPitchMatchesTheMeasuredDesktopAndMeasurementWins() {
        XCTAssertEqual(DesktopGrid.estimatedPitch(options), CGSize(width: 104, height: 120))
        XCTAssertEqual(DesktopGrid.pitch(options, icons: icons).height, 120)
        let spread = [icons[0], icons[0].offsetBy(dx: 0, dy: -130)]
        XCTAssertEqual(DesktopGrid.pitch(options, icons: spread).height, 130)
    }

    func testDefaultGridLinesUpWithFinderIcons() {
        let empty = DesktopGrid(options: options, pitch: CGSize(width: 104, height: 120), visible: visible, icons: [])
        let solus = CGPoint(x: icons[0].midX, y: icons[0].midY)
        XCTAssertEqual(empty.center(DesktopGrid.Cell(column: 0, row: 0)), solus, "Finder's first cell, top right")
        XCTAssertTrue(empty.isValid(DesktopGrid.Cell(column: 0, row: 0)))
        XCTAssertFalse(empty.isValid(DesktopGrid.Cell(column: 1, row: 0)), "off the right edge")
    }

    func testKeepsItsCellUnlessFinderTakesItThenMovesToTheNearest() {
        let grid = DesktopGrid(options: options, pitch: CGSize(width: 104, height: 120), visible: visible, icons: icons)
        let taken = grid.occupied(by: icons)
        XCTAssertEqual(taken, [DesktopGrid.Cell(column: 0, row: 0), DesktopGrid.Cell(column: 0, row: 1)])
        let free = DesktopGrid.Cell(column: -3, row: 2)
        XCTAssertEqual(grid.place(preferred: free, occupied: taken), free, "a free cell is never changed")
        XCTAssertEqual(grid.place(preferred: DesktopGrid.Cell(column: 0, row: 1), occupied: taken), DesktopGrid.Cell(column: -1, row: 1),
                       "the nearest free cell: columns are closer together (104) than rows (120)")
        XCTAssertEqual(grid.place(preferred: DesktopGrid.Cell(column: 2, row: 0), occupied: taken), DesktopGrid.Cell(column: -1, row: 0),
                       "off-screen comes back to the closest cell that fits")
    }

    func testItemFrameRoundTripsThroughIconCenter() {
        let grid = DesktopGrid(options: options, pitch: CGSize(width: 104, height: 120), visible: visible, icons: icons)
        let c = DesktopGrid.Cell(column: -2, row: 3)
        XCTAssertEqual(grid.cell(nearest: grid.iconCenter(inItem: grid.itemFrame(c))), c)
        var right = options
        right.labelOnBottom = false
        let side = DesktopGrid(options: right, pitch: DesktopGrid.estimatedPitch(right), visible: visible, icons: [])
        XCTAssertEqual(side.cell(nearest: side.iconCenter(inItem: side.itemFrame(c))), c)
    }

    func testDesktopOnlyOffersArtworkAndDiscLayouts() {
        XCTAssertEqual(MiniPlayerLayout.desktopLayouts, [.square, .rounded, .cd, .spinningCD, .vinyl, .spinningVinyl])
        var s = Settings()
        s.miniDesktopLayout = .horizontal
        XCTAssertEqual(s.desktopLayout, .spinningCD)
        s.miniLayout = .horizontal
        s.setMiniMode(.desktop)
        XCTAssertEqual(s.miniLayout, .horizontal, "Floating keeps its own layout")
        XCTAssertEqual(s.miniDesktopControls, .hover)
        s.miniDesktopControls = .never
        XCTAssertEqual(s.controlsMode, Settings().controlsMode, "each mode has its own controls setting")
    }
}
