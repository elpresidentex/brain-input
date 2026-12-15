import AppKit
import BrainCore
import SwiftUI

// MARK: - Switching the microphone from the dictation indicator
// The pill has a microphone button while I dictate. When the live text shows it is listening to the wrong one
// (the laptop mic instead of the headset), I can switch right there, and the words already spoken stay in the take.

extension AppState {
    /// Picks a microphone (nil: the system default). Saved in the same pref as the menu bar and Settings, so they stay in
    /// sync. While recording, the take moves to the new device at once; if that fails, it goes back to the old one.
    func switchMic(to uid: String?) {
        let mics = MicDevices.shared
        let old = mics.selectedUID
        guard uid != old else { return }
        let name = Self.micName(uid)
        guard phase == .recording else {
            mics.select(uid)       // resets the warm engine for the next dictation, like the menu bar
            Log.write("microphone set to \(name) from the indicator")
            return
        }
        mics.select(uid)           // micDeviceChanged() leaves a running recording alone; the switch below moves it
        micNote = "Switching to \(name)…"
        let mic = self.mic
        let t0 = Date()
        Task {
            do {
                try await Task.detached { try mic.switchDevice() }.value     // a cold start blocks; keep the main actor free
                Log.write("microphone switched mid-dictation to \(name) in \(msSince(t0)) ms")
                if micNote == "Switching to \(name)…" { micNote = nil }
                if phase == .recording { muteOutput() }      // a headset going into call mode can change the output
            } catch {
                let oldName = Self.micName(old)
                Log.write("microphone switch to \(name) failed after \(msSince(t0)) ms: \(error); back to \(oldName)")
                mics.select(old)
                do {
                    try await Task.detached { try mic.switchDevice() }.value
                    showMicNote("Could not switch to \(name); still on \(oldName)")
                } catch {
                    Log.write("microphone recovery to \(oldName) failed: \(error)")
                    showMicNote("Microphone lost. Release to keep what was recorded")
                }
            }
        }
    }

    private func showMicNote(_ text: String) {
        micNote = text
        Task {
            try? await Task.sleep(for: .seconds(4))
            if micNote == text { micNote = nil }
        }
    }

    private static func micName(_ uid: String?) -> String {
        guard let uid else { return "System Default" }
        return MicDevices.shared.devices.first { $0.uid == uid }?.name ?? "the chosen microphone"
    }
}

/// The microphone button at the right end of the pill, which opens the list of inputs (the current one is ticked).
struct MicChip: View {
    @ObservedObject private var mics = MicDevices.shared
    @State private var hovering = false

    // Icons only, quiet and away from the live text, so it stays out of sight while reading; it brightens under the pointer.
    var body: some View {
        Button { MicPickerMenu.shared.show() } label: {
            HStack(spacing: 3) {
                Image(systemName: "mic").font(.system(size: 13))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(hovering ? 0.8 : 0.4))
            .frame(width: 28, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Switch microphone (now: \(mics.activeName))")
        .accessibilityLabel("Switch microphone, now \(mics.activeName)")
        .background(GeometryReader { g in Color.clear.preference(key: MicChipFrameKey.self, value: g.frame(in: .global)) })
    }
}

/// Where the chip sits in the indicator panel, so the otherwise click-through panel takes clicks there only.
struct MicChipFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { let n = nextValue(); if n != .zero { value = n } }
}

/// A plain NSMenu at the pointer: it tracks without activating Brain Input, so the app I dictate into keeps focus
/// and the text is pasted there (ClipboardPaster posts ⌘V to whatever app is in front).
@MainActor
final class MicPickerMenu: NSObject {
    static let shared = MicPickerMenu()

    func show() {
        let mics = MicDevices.shared
        mics.refresh()
        let menu = NSMenu()
        menu.autoenablesItems = false
        let defaultName = mics.defaultUID.flatMap { id in mics.devices.first { $0.uid == id }?.name }
        menu.addItem(item("System Default" + (defaultName.map { " (\($0))" } ?? ""), uid: nil, on: mics.selectedUID == nil))
        menu.addItem(.separator())
        for d in mics.devices { menu.addItem(item(d.name, uid: d.uid, on: mics.selectedUID == d.uid)) }
        if mics.selectedIsMissing {
            menu.addItem(.separator())
            let note = NSMenuItem(title: "Chosen microphone not connected; using the default", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func item(_ title: String, uid: String?, on: Bool) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
        i.target = self; i.representedObject = uid; i.state = on ? .on : .off
        return i
    }

    @objc private func pick(_ sender: NSMenuItem) {
        AppState.shared.switchMic(to: sender.representedObject as? String)
    }
}

/// Takes the first click even though the panel is never key, so one click on the chip opens the menu.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
