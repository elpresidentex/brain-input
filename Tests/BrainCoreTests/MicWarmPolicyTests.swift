import XCTest
@testable import BrainCore

final class MicWarmPolicyTests: XCTestCase {
    func testUsesTheSettingWhenNothingPlays() {
        XCTAssertEqual(MicWarmPolicy.effectiveSeconds(setting: 15, releaseWhenAudioPlaying: true, audioWasPlaying: false), 15)
        XCTAssertEqual(MicWarmPolicy.effectiveSeconds(setting: 30, releaseWhenAudioPlaying: false, audioWasPlaying: false), 30)
    }

    func testReleasesAtOnceWhenAudioWasPlaying() {
        XCTAssertEqual(MicWarmPolicy.effectiveSeconds(setting: 15, releaseWhenAudioPlaying: true, audioWasPlaying: true), 0)
    }

    func testKeepsWarmWhenReleasePrefIsOff() {
        XCTAssertEqual(MicWarmPolicy.effectiveSeconds(setting: 5, releaseWhenAudioPlaying: false, audioWasPlaying: true), 5)
    }

    func testOffStaysOff() {
        XCTAssertEqual(MicWarmPolicy.effectiveSeconds(setting: 0, releaseWhenAudioPlaying: false, audioWasPlaying: false), 0)
        XCTAssertEqual(MicWarmPolicy.effectiveSeconds(setting: -3, releaseWhenAudioPlaying: false, audioWasPlaying: false), 0)
    }

    func testRestoreDelayFollowsTheWarmTime() {
        XCTAssertEqual(MicWarmPolicy.restoreDelay(bluetooth: true, warmSeconds: 15), 16)
        XCTAssertEqual(MicWarmPolicy.restoreDelay(bluetooth: true, warmSeconds: 0), 1)
        XCTAssertEqual(MicWarmPolicy.restoreDelay(bluetooth: false, warmSeconds: 30), 0)
    }

    func testDefaultIsAChoice() {
        XCTAssertTrue(MicWarmPolicy.choices.contains(MicWarmPolicy.defaultSeconds))
    }
}
