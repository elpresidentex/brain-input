import XCTest
@testable import BrainCore

final class EscapeGateTests: XCTestCase {
    private let esc = EscapeGate.escKeyCode
    private let cmd: UInt64 = 0x100000

    func testIdleEscPassesThrough() {
        var g = EscapeGate()
        XCTAssertEqual(g.handle(keyCode: esc, isDown: true, isRepeat: false, flags: 0, active: false), .pass)
        XCTAssertEqual(g.handle(keyCode: esc, isDown: false, isRepeat: false, flags: 0, active: false), .pass)
        XCTAssertFalse(g.holding)
    }

    func testActiveEscIsSwallowedDownAndUp() {
        var g = EscapeGate()
        XCTAssertEqual(g.handle(keyCode: esc, isDown: true, isRepeat: false, flags: 0, active: true), .press)
        XCTAssertTrue(g.holding)
        XCTAssertEqual(g.handle(keyCode: esc, isDown: false, isRepeat: false, flags: 0, active: true), .swallow)
        XCTAssertFalse(g.holding)
    }

    func testKeyUpAfterCancelIsStillSwallowed() {
        var g = EscapeGate()
        XCTAssertEqual(g.handle(keyCode: esc, isDown: true, isRepeat: false, flags: 0, active: true), .press)
        // The press cancelled the dictation before the key came up.
        XCTAssertEqual(g.handle(keyCode: esc, isDown: false, isRepeat: false, flags: 0, active: false), .swallow)
        XCTAssertEqual(g.handle(keyCode: esc, isDown: true, isRepeat: false, flags: 0, active: false), .pass)
    }

    func testRepeatsFollowTheFirstPressAndNeverCountAgain() {
        var g = EscapeGate()
        XCTAssertEqual(g.handle(keyCode: esc, isDown: true, isRepeat: false, flags: 0, active: true), .press)
        XCTAssertEqual(g.handle(keyCode: esc, isDown: true, isRepeat: true, flags: 0, active: true), .swallow)
        XCTAssertEqual(g.handle(keyCode: esc, isDown: true, isRepeat: true, flags: 0, active: false), .swallow)
        var idle = EscapeGate()
        XCTAssertEqual(idle.handle(keyCode: esc, isDown: true, isRepeat: false, flags: 0, active: false), .pass)
        XCTAssertEqual(idle.handle(keyCode: esc, isDown: true, isRepeat: true, flags: 0, active: true), .pass)
        XCTAssertEqual(idle.handle(keyCode: esc, isDown: false, isRepeat: false, flags: 0, active: true), .pass)
    }

    func testEscWithModifiersPasses() {
        var g = EscapeGate()
        XCTAssertEqual(g.handle(keyCode: esc, isDown: true, isRepeat: false, flags: cmd, active: true), .pass)
        XCTAssertEqual(g.handle(keyCode: esc, isDown: false, isRepeat: false, flags: cmd, active: true), .pass)
        for m: UInt64 in [0x20000, 0x40000, 0x80000] {
            XCTAssertEqual(g.handle(keyCode: esc, isDown: true, isRepeat: false, flags: m, active: true), .pass)
        }
        // Caps Lock (0x10000) and fn (0x800000) do not count as modifiers.
        XCTAssertEqual(g.handle(keyCode: esc, isDown: true, isRepeat: false, flags: 0x10000 | 0x800000, active: true), .press)
    }

    func testOtherKeysPass() {
        var g = EscapeGate()
        XCTAssertEqual(g.handle(keyCode: 0, isDown: true, isRepeat: false, flags: 0, active: true), .pass)
        XCTAssertEqual(g.handle(keyCode: 36, isDown: false, isRepeat: false, flags: 0, active: true), .pass)
    }
}
