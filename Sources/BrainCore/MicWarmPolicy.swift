import Foundation

// How long the microphone stays open after a dictation. A warm microphone makes the next dictation start at once and
// keeps the first words, but a Bluetooth headset stays in call mode while it is open: music sounds bad, or stays muted
// with "Mute while dictating". So when audio was playing as I started, I give the sound back right away instead.

public enum MicWarmPolicy {
    /// The choices offered in Settings, in seconds; 0 is off.
    public static let choices = [0, 5, 15, 30]
    public static let defaultSeconds = 15

    /// The warm time for one dictation: the setting, or 0 when audio was playing and I asked to release the mic then.
    public static func effectiveSeconds(setting: Int, releaseWhenAudioPlaying: Bool, audioWasPlaying: Bool) -> Double {
        if releaseWhenAudioPlaying && audioWasPlaying { return 0 }
        return Double(max(0, setting))
    }

    /// When to unmute after a dictation. A Bluetooth headset leaves call mode only once the microphone is released, and
    /// takes about a second to switch back; restoring earlier would let that switch be heard.
    public static func restoreDelay(bluetooth: Bool, warmSeconds: Double) -> Double {
        bluetooth ? max(0, warmSeconds) + 1 : 0
    }
}
