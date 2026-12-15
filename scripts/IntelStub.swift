// The Intel (x86_64) half of the BrainInput executable. Brain Input runs only on Apple Silicon, but an arm64-only app
// makes macOS show its generic "not supported on this Mac" dialog on Intel, which tells users nothing (a 2018 Intel
// MacBook Pro user took it for a bug). macOS runs this slice instead on an Intel Mac: it says why, and quits.
// Built by scripts/build-app.sh with swiftc and merged into the app's executable with lipo. Not part of the package.
import AppKit

let german = Locale.preferredLanguages.first?.hasPrefix("de") == true
let title = german ? "Brain Input braucht einen Mac mit Apple-Chip" : "Brain Input needs a Mac with Apple silicon"
let body = german
    ? "Dieser Mac hat einen Intel-Prozessor. Brain Input läuft nur auf Macs mit Apple-Chip (M1 oder neuer) und macOS 15 oder neuer. "
      + "Eine Intel-Version gibt es nicht.\n\nWelchen Chip dein Mac hat, siehst du unter  > Über diesen Mac."
    : "This Mac has an Intel processor. Brain Input runs only on Macs with Apple silicon (M1 or newer) and macOS 15 or newer. "
      + "There is no Intel version.\n\nTo see which chip your Mac has, choose  > About This Mac."

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.activate(ignoringOtherApps: true)
let alert = NSAlert()
alert.alertStyle = .warning
alert.messageText = title
alert.informativeText = body
alert.addButton(withTitle: german ? "Beenden" : "Quit")
alert.addButton(withTitle: german ? "Unterstützte Macs" : "Supported Macs")
if alert.runModal() == .alertSecondButtonReturn, let url = URL(string: "https://brain-input.vercel.app/#faq") {
    NSWorkspace.shared.open(url)
}
exit(0)
