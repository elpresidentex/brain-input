import XCTest
@testable import BrainCore

final class SessionPolicyTests: XCTestCase {
    func testActiveSessionAllowsShortcuts() {
        XCTAssertTrue(SessionPolicy.allowsShortcuts(sessionProperties: ["kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": NSNumber(value: true)]))
    }
    func testLockedOrInactiveSessionBlocksShortcuts() {
        XCTAssertFalse(SessionPolicy.allowsShortcuts(sessionProperties: nil))
        XCTAssertFalse(SessionPolicy.allowsShortcuts(sessionProperties: ["kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": true, "CGSSessionScreenIsLocked": true]))
        XCTAssertFalse(SessionPolicy.allowsShortcuts(sessionProperties: ["kCGSSessionOnConsoleKey": false, "kCGSessionLoginDoneKey": true]))
        XCTAssertFalse(SessionPolicy.allowsShortcuts(sessionProperties: ["kCGSSessionOnConsoleKey": true]))
    }
}
