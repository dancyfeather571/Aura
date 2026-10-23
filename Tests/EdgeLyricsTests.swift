import AppKit
import XCTest
@testable import Auralis

final class EdgeLyricsTests: XCTestCase {
    // MARK: Layout

    /// A main display, and a second one to its left at negative x, with a Dock-shortened visible area.
    private let main = CGRect(x: 0, y: 0, width: 1470, height: 923)
    private let secondary = CGRect(x: -1920, y: 120, width: 1920, height: 1040)

    func testBannerSitsAgainstTheChosenEdgeOfEachDisplay() {
        var e = EdgeLyricsSettings()
        for visible in [main, secondary] {
            e.edge = .right
            let right = EdgeLayout.windowFrame(e, visible: visible)
            XCTAssertEqual(right.maxX, visible.maxX, "flush with the right edge, so the banner leaves exactly there")
            XCTAssertEqual(right.width, e.width + EdgeLayout.inset)
            XCTAssertTrue(visible.contains(right))
            e.edge = .left
            let left = EdgeLayout.windowFrame(e, visible: visible)
            XCTAssertEqual(left.minX, visible.minX)
            XCTAssertTrue(visible.contains(left))
            let zone = EdgeLayout.zoneFrame(e, visible: visible)
            XCTAssertEqual(zone.minX, visible.minX)
            XCTAssertEqual(zone.midY, left.midY, accuracy: 1, "the reveal zone stays level with the banner")
        }
    }

    func testVerticalPositionAndOversizedBannersStayOnScreen() {
        var e = EdgeLyricsSettings()
        e.verticalPosition = 0
        XCTAssertEqual(EdgeLayout.windowFrame(e, visible: main).minY, main.minY + EdgeLayout.inset)
        e.verticalPosition = 1
        XCTAssertEqual(EdgeLayout.windowFrame(e, visible: main).maxY, main.maxY - EdgeLayout.inset, accuracy: 1)
        e.width = 5000
        e.height = 5000
        let small = CGRect(x: 0, y: 0, width: 400, height: 300)
        XCTAssertTrue(small.contains(EdgeLayout.windowFrame(e, visible: small)))
        XCTAssertEqual(EdgeLayout.travel(e, visible: small), 400 - EdgeLayout.inset, "slides exactly past the edge")
    }

    func testDisconnectedDisplayFallsBackToTheMainOne() {
        let screens = NSScreen.screens
        guard let first = screens.first else { return }
        XCTAssertEqual(EdgeLayout.screen(for: 0, in: screens), first)
        XCTAssertEqual(EdgeLayout.screen(for: 999_999, in: screens), first)
        if let other = screens.dropFirst().first {
            XCTAssertEqual(EdgeLayout.screen(for: ScreenGeometry.id(of: other), in: screens), other)
        }
    }

    // MARK: Swipe physics

    func testSwipingTowardTheEdgeHidesAndInwardShows() {
        var right = EdgeSwipe(edge: .right, travel: 330, offset: 0)
        right.move(200, at: 0)
        right.move(10, at: 0.2)
        XCTAssertEqual(right.offset, 210)
        XCTAssertTrue(right.endsHidden, "past halfway, slow: hides")
        var left = EdgeSwipe(edge: .left, travel: 330, offset: 0)
        left.move(-200, at: 0)
        XCTAssertEqual(left.offset, 200, "on the left edge, fingers moving left hide it")
        var reveal = EdgeSwipe(edge: .right, travel: 330, offset: 330)
        reveal.move(-250, at: 0)
        reveal.move(-5, at: 0.3)
        XCTAssertFalse(reveal.endsHidden)
    }

    func testFlicksDecideByDirectionAndOverpullResists() {
        var flick = EdgeSwipe(edge: .right, travel: 330, offset: 0)
        flick.move(10, at: 0)
        flick.move(30, at: 0.02)
        flick.move(30, at: 0.04)
        XCTAssertGreaterThan(flick.velocity, EdgeSwipe.flick)
        XCTAssertTrue(flick.endsHidden, "a quick short flick toward the edge still hides")
        var back = EdgeSwipe(edge: .left, travel: 330, offset: 300)
        back.move(10, at: 0)
        back.move(40, at: 0.02)
        back.move(40, at: 0.04)
        XCTAssertFalse(back.endsHidden, "a quick inward flick shows, even from almost hidden")
        var pull = EdgeSwipe(edge: .right, travel: 330, offset: 0)
        pull.move(-40, at: 0)
        XCTAssertEqual(pull.offset, -10, "pulling further in moves a quarter as far")
        pull.move(-400, at: 0.1)
        XCTAssertEqual(pull.offset, -EdgeSwipe.overpull, "and stops")
    }

    // MARK: Real events through the window

    private func controller(_ configure: (inout EdgeLyricsSettings) -> Void = { _ in }) -> (EdgeLyricsController, SettingsStore) {
        let defaults = UserDefaults(suiteName: "EdgeLyricsTests.\(UUID())")!
        let store = SettingsStore(defaults: defaults)
        store.settings.edgeLyrics.enabled = true
        configure(&store.settings.edgeLyrics)
        return (EdgeLyricsController(store: store, session: MusicSessionManager(providers: [])), store)
    }

    /// A trackpad scroll event, built the way the trackpad driver delivers one: continuous, with a phase.
    private func scroll(fingerDX: Double, dy: Double = 0, phase: Int64) -> NSEvent {
        let probe = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0)!)!
        // Natural scrolling: deltas follow the fingers; otherwise they're reversed.
        let dx = probe.isDirectionInvertedFromDevice ? fingerDX : -fingerDX
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        return NSEvent(cgEvent: event)!
    }

    private func swipe(_ host: NSView, fingerDX: Double, dy: Double = 0) {
        host.scrollWheel(with: scroll(fingerDX: 0, phase: 1)) // began
        for _ in 0..<10 { host.scrollWheel(with: scroll(fingerDX: fingerDX / 10, dy: dy / 10, phase: 2)) } // changed
        host.scrollWheel(with: scroll(fingerDX: 0, phase: 4)) // ended
    }

    func testTrackpadSwipeHidesAndRevealsOnTheRightEdge() {
        let (edge, store) = controller { $0.edge = .right }
        let event = scroll(fingerDX: 5, phase: 2)
        XCTAssertTrue(event.hasPreciseScrollingDeltas)
        XCTAssertEqual(EdgeSwipe.fingerDX(event), 5, accuracy: 0.01)
        swipe(edge.host, fingerDX: 300)
        XCTAssertTrue(store.settings.edgeLyrics.hidden, "swiping right over a right-edge banner hides it")
        XCTAssertEqual(edge.model.offset, edge.model.travel)
        swipe(edge.host, fingerDX: -300)
        XCTAssertFalse(store.settings.edgeLyrics.hidden, "swiping inward over the handle reveals it")
        XCTAssertEqual(edge.model.offset, 0)
    }

    func testTrackpadSwipeOnTheLeftEdgeIsMirrored() {
        let (edge, store) = controller { $0.edge = .left }
        swipe(edge.host, fingerDX: 300)
        XCTAssertFalse(store.settings.edgeLyrics.hidden, "swiping right (inward) on the left edge doesn't hide it")
        swipe(edge.host, fingerDX: -300)
        XCTAssertTrue(store.settings.edgeLyrics.hidden)
    }

    func testVerticalScrollsAndShortSwipesLeaveItAlone() {
        let (edge, store) = controller()
        swipe(edge.host, fingerDX: 20, dy: 200)
        XCTAssertFalse(store.settings.edgeLyrics.hidden, "a vertical scroll isn't a swipe")
        XCTAssertEqual(edge.model.offset, 0)
        swipe(edge.host, fingerDX: 60)
        XCTAssertFalse(store.settings.edgeLyrics.hidden, "a short slow swipe springs back")
        let (off, offStore) = controller { $0.gestures = false }
        swipe(off.host, fingerDX: 300)
        XCTAssertFalse(offStore.settings.edgeLyrics.hidden, "gestures off")
    }

    func testHiddenStateCollapsesToTheHandleAndRestoresAfterRestart() {
        let (edge, store) = controller()
        swipe(edge.host, fingerDX: 300)
        RunLoop.main.run(until: Date() + 1.5)
        XCTAssertTrue(edge.model.collapsed, "settled hidden: only the handle remains")
        XCTAssertEqual(edge.panel.frame, EdgeLayout.zoneFrame(store.settings.edgeLyrics, visible: NSScreen.screens[0].visibleFrame))
        // Restart with the same saved settings.
        let restarted = EdgeLyricsController(store: store, session: MusicSessionManager(providers: []))
        XCTAssertTrue(restarted.model.collapsed)
        XCTAssertEqual(restarted.panel.frame.size, edge.panel.frame.size)
        // A click on the handle brings it back.
        restarted.host.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                          windowNumber: restarted.panel.windowNumber, context: nil,
                                                          eventNumber: 0, clickCount: 1, pressure: 1)!)
        XCTAssertFalse(store.settings.edgeLyrics.hidden)
        XCTAssertFalse(restarted.model.collapsed)
        XCTAssertEqual(restarted.panel.frame.width, store.settings.edgeLyrics.width + EdgeLayout.inset)
    }

    // MARK: Reveal zone

    func testRevealZoneIsANarrowStripAroundTheHandleKeptOnScreen() {
        var e = EdgeLyricsSettings()
        e.revealZone = .handle
        XCTAssertEqual(EdgeLayout.zoneFrame(e, visible: main).size, EdgeLayout.handle, "the old handle-only target")
        for zone in [EdgeRevealZone.medium, .large] {
            e.revealZone = zone
            let frame = EdgeLayout.zoneFrame(e, visible: main)
            let banner = EdgeLayout.windowFrame(e, visible: main)
            XCTAssertGreaterThan(frame.width, EdgeLayout.handle.width)
            XCTAssertLessThanOrEqual(frame.width, 96, "never a large area of the screen")
            XCTAssertGreaterThan(frame.height, banner.height, "covers the whole height the banner was at, and some")
            XCTAssertEqual(frame.maxX, main.maxX)
        }
        e.verticalPosition = 1
        XCTAssertTrue(main.contains(EdgeLayout.zoneFrame(e, visible: main)), "clamped below the menu bar")
        e.verticalPosition = 0
        XCTAssertTrue(main.contains(EdgeLayout.zoneFrame(e, visible: main)), "and above the Dock")
    }

    func testHiddenRevealsOnlyOnInwardSwipesAnywhereInTheZone() {
        let (edge, store) = controller { $0.edge = .right; $0.hidden = true }
        XCTAssertTrue(edge.model.collapsed)
        let zone = edge.panel.frame
        swipe(edge.host, fingerDX: 300)
        XCTAssertTrue(store.settings.edgeLyrics.hidden, "an outward swipe while hidden does nothing")
        XCTAssertEqual(edge.panel.frame, zone, "and doesn't even open the window")
        swipe(edge.host, fingerDX: 30, dy: -300)
        XCTAssertTrue(store.settings.edgeLyrics.hidden, "nor does a vertical scroll")
        // Fingers going in partway: the window covers both zone and banner until the swipe settles.
        edge.host.scrollWheel(with: scroll(fingerDX: 0, phase: 1))
        edge.host.scrollWheel(with: scroll(fingerDX: -40, phase: 2))
        XCTAssertTrue(edge.panel.frame.contains(zone))
        XCTAssertGreaterThan(edge.panel.frame.width, zone.width)
        for _ in 0..<6 { edge.host.scrollWheel(with: scroll(fingerDX: -40, phase: 2)) }
        edge.host.scrollWheel(with: scroll(fingerDX: 0, phase: 4))
        XCTAssertFalse(store.settings.edgeLyrics.hidden)
        RunLoop.main.run(until: Date() + 1.5)
        XCTAssertEqual(edge.panel.frame, EdgeLayout.windowFrame(store.settings.edgeLyrics, visible: NSScreen.screens[0].visibleFrame),
                       "settled shown: back to just the banner")
    }

    // MARK: Pointer resize and move

    func testDraggingEdgesResizesAndTheBodyMoves() {
        var e = EdgeLyricsSettings()
        e.edge = .right
        let start = EdgeLayout.windowFrame(e, visible: main)
        let wider = EdgeLayout.dragged(e, grip: EdgeGrip(side: true), by: CGSize(width: -60, height: 30), visible: main)
        XCTAssertEqual(wider.width, e.width + 60, "dragging the inner side away from the edge widens it")
        XCTAssertEqual(wider.verticalPosition, e.verticalPosition, "a side drag doesn't move it")
        e.edge = .left
        XCTAssertEqual(EdgeLayout.dragged(e, grip: EdgeGrip(side: true), by: CGSize(width: -60, height: 0), visible: main).width, e.width - 60)
        let taller = EdgeLayout.dragged(e, grip: EdgeGrip(top: true), by: CGSize(width: 0, height: 50), visible: main)
        XCTAssertEqual(taller.height, e.height + 50)
        XCTAssertEqual(EdgeLayout.windowFrame(taller, visible: main).minY, start.minY, accuracy: 1, "the bottom stays put")
        let deeper = EdgeLayout.dragged(e, grip: EdgeGrip(bottom: true), by: CGSize(width: 0, height: -50), visible: main)
        XCTAssertEqual(EdgeLayout.windowFrame(deeper, visible: main).maxY, start.maxY, accuracy: 1, "the top stays put")
        let moved = EdgeLayout.dragged(e, grip: EdgeGrip(), by: CGSize(width: 200, height: -100), visible: main)
        XCTAssertEqual(EdgeLayout.windowFrame(moved, visible: main).minY, start.minY - 100, accuracy: 1)
        XCTAssertEqual(moved.width, e.width, "moving never resizes")
        let corner = EdgeLayout.grip(at: CGPoint(x: 2, y: 2), banner: CGRect(x: 0, y: 0, width: 320, height: 120), edge: .right)
        XCTAssertEqual(corner, EdgeGrip(side: true, bottom: true), "a corner resizes both ways")
        // Limits: the size ranges, the content's own height, and the screen.
        XCTAssertEqual(EdgeLayout.dragged(e, grip: EdgeGrip(side: true), by: CGSize(width: 5000, height: 0), visible: main).width,
                       main.width - EdgeLayout.inset * 2, "at most the whole screen")
        XCTAssertEqual(EdgeLayout.dragged(e, grip: EdgeGrip(top: true), by: CGSize(width: 0, height: -5000), visible: main).height,
                       EdgeLayout.minHeight(e))
        XCTAssertEqual(EdgeLayout.dragged(e, grip: EdgeGrip(), by: CGSize(width: 0, height: 5000), visible: main).verticalPosition, 1)
        XCTAssertEqual(EdgeLayout.dragged(e, grip: EdgeGrip(), by: CGSize(width: 0, height: -5000), visible: main).verticalPosition, 0)
    }

    func testPositionIsRelativeSoItSurvivesResolutionChanges() {
        var e = EdgeLyricsSettings()
        e.verticalPosition = 0.25
        for visible in [main, secondary, CGRect(x: 0, y: 0, width: 3008, height: 1667)] {
            let frame = EdgeLayout.windowFrame(e, visible: visible)
            XCTAssertEqual(EdgeLayout.position(minY: frame.minY, height: frame.height, visible: visible, current: 0), 0.25, accuracy: 0.01)
        }
    }

    func testContentNeverClips() {
        var e = EdgeLyricsSettings()
        e.height = EdgeLyricsSettings.heightRange.lowerBound
        e.fontSize = EdgeLyricsSettings.fontRange.upperBound
        XCTAssertGreaterThanOrEqual(EdgeLayout.bannerSize(e, visible: main).height, e.fontSize * 1.4 + 24, "one row of the sung line")
        // Artwork only when it fits whole; 44 points at the default size, larger in big banners.
        XCTAssertEqual(EdgeLayout.artworkSide(CGSize(width: 320, height: 120)), 44)
        XCTAssertEqual(EdgeLayout.artworkSide(CGSize(width: 320, height: 48)), 0)
        XCTAssertEqual(EdgeLayout.artworkSide(CGSize(width: 180, height: 120)), 0, "too narrow to leave the text room")
        XCTAssertLessThanOrEqual(EdgeLayout.artworkSide(CGSize(width: 1400, height: 880)), 180)
        XCTAssertGreaterThan(EdgeLayout.artworkSide(CGSize(width: 1400, height: 880)), 44)
        for size in [CGSize(width: 220, height: 60), CGSize(width: 600, height: 300), CGSize(width: 900, height: 52)] {
            XCTAssertLessThanOrEqual(EdgeLayout.artworkSide(size), size.height - 24)
        }
    }

    func testBannerCanGrowToTheWholeScreenAndOpenUnifiedPlayer() {
        var e = EdgeLyricsSettings()
        XCTAssertFalse(EdgeLayout.fillsScreen(e, visible: main))
        let full = EdgeLayout.dragged(e, grip: EdgeGrip(side: true, top: true), by: CGSize(width: -5000, height: 5000), visible: main)
        XCTAssertEqual(full.width, main.width - EdgeLayout.inset * 2)
        XCTAssertEqual(EdgeLayout.windowFrame(full, visible: main).maxY, main.maxY - EdgeLayout.inset, accuracy: 1)
        e = EdgeLayout.dragged(full, grip: EdgeGrip(bottom: true), by: CGSize(width: 0, height: -5000), visible: main)
        XCTAssertTrue(EdgeLayout.fillsScreen(e, visible: main))
        XCTAssertTrue(main.contains(EdgeLayout.windowFrame(e, visible: main)))
        // The same saved size on a smaller display is clamped to it, not off screen.
        let small = CGRect(x: 0, y: 0, width: 1024, height: 640)
        XCTAssertTrue(small.contains(EdgeLayout.windowFrame(e, visible: small)))
        XCTAssertTrue(EdgeLayout.fillsScreen(e, visible: small))
    }

    // MARK: Adaptive lines

    func testLinesFillTheRoomOnlyWithWholeLines() {
        let h: (Int) -> CGFloat = { _ in 20 }
        XCTAssertEqual(EdgeLyricFit.range(current: 5, count: 20, spacing: 10, available: 25, height: h), 5...5, "small: just the sung line")
        XCTAssertEqual(EdgeLyricFit.range(current: 5, count: 20, spacing: 10, available: 49, height: h), 5...5, "no half lines")
        XCTAssertEqual(EdgeLyricFit.range(current: 5, count: 20, spacing: 10, available: 50, height: h), 5...6, "next line first")
        XCTAssertEqual(EdgeLyricFit.range(current: 5, count: 20, spacing: 10, available: 80, height: h), 4...6)
        XCTAssertEqual(EdgeLyricFit.range(current: 5, count: 20, spacing: 10, available: 230, height: h), 2...9, "next, previous, next, …")
        XCTAssertEqual(EdgeLyricFit.range(current: 0, count: 3, spacing: 10, available: 1000, height: h), 0...2, "everything, when it all fits")
        XCTAssertEqual(EdgeLyricFit.range(current: -1, count: 3, spacing: 10, available: 50, height: h), -1...0, "before the first line: ♪, then it")
        // A tall (wrapped) next line that doesn't fit leaves room for the previous one.
        let wrapped: (Int) -> CGFloat = { $0 == 6 ? 60 : 20 }
        XCTAssertEqual(EdgeLyricFit.range(current: 5, count: 20, spacing: 10, available: 50, height: wrapped), 4...5)
    }

    func testLongLinesAreSetSmallerToFit() {
        var look = LyricLook(Settings(), artwork: nil, reduceMotion: false)
        look.size = 24
        let long = String(repeating: "a very long lyric line that goes on ", count: 6)
        let room = CGSize(width: 200, height: 70)
        let size = EdgeLyricFit.size(for: long, look: look, room: room)
        XCTAssertLessThan(size, 24)
        XCTAssertGreaterThanOrEqual(size, 12, "never below half the size")
        XCTAssertEqual(EdgeLyricFit.size(for: "Short", look: look, room: room), 24, "lines that fit keep their size")
        // More room, more lines: measured with the same layout the lines draw with.
        let lines = (0..<30).map { LyricLine(time: Double($0), text: "Line number \($0)") }
        func count(_ height: CGFloat) -> Int {
            EdgeLyricFit.shown(lines: lines, current: 10, look: look, room: CGSize(width: 300, height: height), others: true).range.count
        }
        XCTAssertEqual(count(40), 1)
        XCTAssertGreaterThan(count(200), 1)
        XCTAssertGreaterThan(count(800), count(200))
    }

    // MARK: Unified Player

    func testUnifiedPlayerSuspendsAndRestoresEdgeLyricsAsItWas() {
        let (edge, store) = controller { $0.hidden = true }
        let before = store.settings
        let frame = edge.panel.frame
        XCTAssertTrue(edge.panel.isVisible)
        edge.suspended = true
        XCTAssertFalse(edge.panel.isVisible)
        XCTAssertTrue(edge.model.suspended, "nothing renders behind the player")
        edge.suspended = false
        XCTAssertTrue(edge.panel.isVisible)
        XCTAssertEqual(edge.panel.frame, frame)
        XCTAssertTrue(edge.model.collapsed, "still hidden, as it was")
        XCTAssertEqual(store.settings, before, "no setting changes")
        let (off, _) = controller { $0.enabled = false }
        off.suspended = true
        off.suspended = false
        XCTAssertFalse(off.panel.isVisible, "a closed banner stays closed")
    }

    func testPointerDragOnTheBannerMovesItWithoutHiding() {
        let (edge, store) = controller { $0.edge = .right }
        let mid = CGPoint(x: edge.panel.frame.width / 2, y: edge.panel.frame.height / 2)
        edge.host.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: mid, modifierFlags: [], timestamp: 0,
                                                     windowNumber: edge.panel.windowNumber, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1)!)
        swipe(edge.host, fingerDX: 300)
        XCTAssertFalse(store.settings.edgeLyrics.hidden, "a swipe mid-drag doesn't hide it")
        edge.host.mouseUp(with: NSEvent.mouseEvent(with: .leftMouseUp, location: mid, modifierFlags: [], timestamp: 0,
                                                   windowNumber: edge.panel.windowNumber, context: nil,
                                                   eventNumber: 0, clickCount: 1, pressure: 0)!)
        swipe(edge.host, fingerDX: 300)
        XCTAssertTrue(store.settings.edgeLyrics.hidden, "after it, swipes work again")
    }

    func testOnlyPlayingTimedLyricsCountAsActivity() {
        let playing = PlaybackSnapshot(provider: .appleMusic, appName: "Music", title: "T", artist: nil, album: nil, isPlaying: true,
                                       duration: 100, elapsed: 1)
        var paused = playing
        paused.isPlaying = false
        let synced = LyricsState.synced([LyricLine(time: 0, text: "a")], source: "x")
        XCTAssertTrue(EdgeLyricsController.isActive(playing, synced))
        XCTAssertFalse(EdgeLyricsController.isActive(paused, synced))
        XCTAssertFalse(EdgeLyricsController.isActive(playing, .plain("a", source: "x")))
        XCTAssertFalse(EdgeLyricsController.isActive(nil, synced))
        XCTAssertTrue(EdgeLyricsController.isActive(playing, .loading), "a slow lookup isn't inactivity")
        XCTAssertFalse(EdgeLyricsController.isActive(paused, .loading))
    }

    func testSavedEdgeSettingsComeBackAndOlderSavesGetDefaults() {
        let partial = Settings.decode(try! JSONSerialization.data(withJSONObject: ["edgeLyrics": ["edge": "left", "width": 400]]))
        XCTAssertEqual(partial.edgeLyrics.edge, .left)
        XCTAssertEqual(partial.edgeLyrics.width, 400)
        XCTAssertEqual(partial.edgeLyrics.height, EdgeLyricsSettings().height, "keys it didn't have get defaults")
        var s = Settings()
        s.edgeLyrics = EdgeLyricsSettings(enabled: true, edge: .left, displayID: 7, width: 280, height: 90, cornerRadius: 12,
                                          verticalPosition: 0.3, backgroundOpacity: 0.5, blur: false, fontSize: 20, weight: .heavy,
                                          showArtwork: false, showNext: false, alwaysOnTop: false, gestures: false, revealZone: .large,
                                          dragToMove: false, autoHide: false,
                                          autoHideDelay: 45, hidden: true)
        XCTAssertEqual(Settings.decode(try! JSONEncoder().encode(s)).edgeLyrics, s.edgeLyrics)
        XCTAssertTrue(s.lyricsWanted, "Edge Lyrics alone is enough to look lyrics up")
    }
}
