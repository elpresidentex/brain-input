import Foundation

// Decides, per keyboard event, whether an Esc belongs to the dictation or to the app in front. The app's event tap
// feeds every key event through it; kept here so it can be tested without a tap.

public struct EscapeGate {
    public enum Decision: Equatable {
        /// Not ours: the app in front gets it.
        case pass
        /// Ours, but nothing to do (the key-up, or auto-repeat of a held Esc).
        case swallow
        /// Ours, and it counts as one Esc press for the dictation.
        case press
    }

    public static let escKeyCode: Int64 = 53
    /// ⇧ ⌃ ⌥ ⌘ in CGEventFlags. Caps Lock and fn are left out: they should not stop Esc from cancelling.
    public static let modifierMask: UInt64 = 0x20000 | 0x40000 | 0x80000 | 0x100000

    /// An Esc key-down was swallowed and its key-up has not come yet. The key-up must be swallowed too, even if
    /// the dictation ended in between (the second Esc cancels it), or the app in front sees a lone key-up.
    public private(set) var holding = false

    public init() {}

    public mutating func handle(keyCode: Int64, isDown: Bool, isRepeat: Bool, flags: UInt64, active: Bool) -> Decision {
        guard keyCode == Self.escKeyCode else { return .pass }
        guard isDown else {
            defer { holding = false }
            return holding ? .swallow : .pass
        }
        // A held Esc repeats: it goes where its first press went, and never counts twice (arm, then cancel).
        if isRepeat { return holding ? .swallow : .pass }
        guard active, flags & Self.modifierMask == 0 else { holding = false; return .pass }
        holding = true
        return .press
    }
}
