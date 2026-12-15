import Foundation

// "Mute while dictating". The idea and the rule that a mute I did not set is never lifted come from VoiceInk (GPL-3.0):
// Infrastructure/SystemIntegration/Media/MediaController.swift. The CoreAudio side is in the app; this part is the
// bookkeeping, kept here so it can be tested.

/// The output devices, addressed by UID because a Bluetooth device can get a new numeric ID when it changes mode.
public protocol OutputDevices {
    func defaultOutputUID() -> String?
    /// nil when the device is gone or has no mute switch.
    func isMuted(_ uid: String) -> Bool?
    func setMuted(_ muted: Bool, _ uid: String) -> Bool
    /// True when some process is playing through the device (muted or not); nil when the device is gone.
    func isRunning(_ uid: String) -> Bool?
}

@MainActor
public final class OutputMuteSession {
    public static let storeKey = "mutedOutputUIDs"

    private let devices: any OutputDevices
    private let store: UserDefaults
    private var pending: Task<Void, Never>?

    public init(devices: any OutputDevices, store: UserDefaults = .standard) {
        self.devices = devices
        self.store = store
    }

    /// The devices I muted and still have to unmute. Stored, so the next launch can unmute them after a crash.
    public private(set) var owned: Set<String> {
        get { Set(store.stringArray(forKey: Self.storeKey) ?? []) }
        set { if newValue.isEmpty { store.removeObject(forKey: Self.storeKey) } else { store.set(Array(newValue), forKey: Self.storeKey) } }
    }

    /// True when audio is playing on the default output. Asked before mute(), which does not stop the playback.
    public func outputIsPlaying() -> Bool {
        guard let uid = devices.defaultOutputUID() else { return false }
        return devices.isRunning(uid) ?? false
    }

    /// Mutes the default output. Safe to call again after the microphone is up, when the output may have changed.
    /// A pending unmute is dropped, so a dictation started right after another one stays quiet.
    public func mute() {
        pending?.cancel(); pending = nil
        guard let uid = devices.defaultOutputUID(), devices.isMuted(uid) == false else { return }
        if devices.setMuted(true, uid) { owned.insert(uid) }
    }

    public func restore(after delay: TimeInterval = 0) {
        pending?.cancel(); pending = nil
        guard delay > 0 else { restoreNow(); return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.restoreNow()
        }
    }

    /// A device that cannot be unmuted right now (unplugged, AirPods back in the case) stays owned and is retried on the
    /// next restore or launch.
    private func restoreNow() {
        for uid in owned where devices.setMuted(false, uid) { owned.remove(uid) }
    }
}
