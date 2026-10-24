import Carbon.HIToolbox
import XCTest
@testable import Auralis

final class ShortcutTests: XCTestCase {
    private func shortcut(_ key: Int, _ modifiers: Int, _ display: String) -> Shortcut {
        Shortcut(keyCode: UInt32(key), modifiers: UInt32(modifiers), display: display)
    }

    func testSystemShortcutsAreRecognized() {
        XCTAssertEqual(shortcut(kVK_ANSI_M, cmdKey, "⌘M").systemConflict, "Minimize")
        XCTAssertEqual(shortcut(kVK_ANSI_Q, cmdKey, "⌘Q").systemConflict, "Quit")
        XCTAssertEqual(shortcut(kVK_ANSI_F, cmdKey | controlKey, "⌃⌘F").systemConflict, "Full Screen")
        XCTAssertEqual(shortcut(kVK_ANSI_4, cmdKey | shiftKey, "⇧⌘4").systemConflict, "Screenshot")
    }

    func testFreeCombinationsAreAllowed() {
        XCTAssertNil(Shortcut.default.systemConflict) // ⌃⌥M
        XCTAssertNil(shortcut(kVK_ANSI_M, cmdKey | shiftKey, "⇧⌘M").systemConflict)
        XCTAssertNil(shortcut(kVK_ANSI_L, cmdKey | optionKey, "⌥⌘L").systemConflict)
    }

    /// A saved ⌘M stays saved but isn't taken from macOS, and the reason is reported.
    func testConflictingShortcutIsNotRegistered() {
        let manager = GlobalShortcutManager()
        manager.register(shortcut(kVK_ANSI_M, cmdKey, "⌘M"))
        XCTAssertNotNil(manager.error)
        XCTAssertTrue(manager.error?.contains("Minimize") == true)
        manager.register(nil)
        XCTAssertNil(manager.error)
    }
}
