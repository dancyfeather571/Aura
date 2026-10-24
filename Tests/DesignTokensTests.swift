import SwiftUI
import XCTest
@testable import Auralis

final class DesignTokensTests: XCTestCase {
    /// Content inset inside a rounded shape keeps concentric corners, never a negative radius.
    func testInnerCornersAreConcentric() {
        XCTAssertEqual(Radius.inner(14, padding: 8), 6, "the Dock Companion's default thumbnail")
        XCTAssertEqual(Radius.inner(0, padding: 6), 0, "a square companion keeps a square thumbnail")
        XCTAssertEqual(Radius.inner(4, padding: 8, minimum: 3), 3)
    }

    func testIncreaseContrastStrengthensSecondaryText() {
        XCTAssertGreaterThan(Ink.secondary(.increased), Ink.secondary(.standard))
        XCTAssertGreaterThan(Ink.tertiary(.increased), Ink.tertiary(.standard))
        XCTAssertEqual(Ink.secondary(.standard), 0.75, "the fullscreen layouts' existing look")
    }
}
