import Foundation

// Adapted from VoiceInk (GPL-3.0): Infrastructure/SystemIntegration/Lifecycle/UserSessionInputPolicy.swift.
// A global shortcut must not start a dictation from the lock screen, the login window or a session switched away
// from (fast user switching). The app passes in CGSessionCopyCurrentDictionary(); kept here so it can be tested.

public enum SessionPolicy {
    // String values of kCGSessionOnConsoleKey and kCGSessionLoginDoneKey; the lock key has no public constant.
    static let onConsoleKey = "kCGSSessionOnConsoleKey"
    static let loginDoneKey = "kCGSessionLoginDoneKey"
    static let screenLockedKey = "CGSSessionScreenIsLocked"

    /// True only for a logged-in session that is on the console and not locked. No dictionary (no session) is false.
    public static func allowsShortcuts(sessionProperties: [String: Any]?) -> Bool {
        guard let p = sessionProperties else { return false }
        guard bool(p[onConsoleKey]) == true, bool(p[loginDoneKey]) == true else { return false }
        return bool(p[screenLockedKey]) != true
    }

    private static func bool(_ v: Any?) -> Bool? { (v as? Bool) ?? (v as? NSNumber)?.boolValue }
}
