import XCTest
@testable import BrainCore

private final class FakeOutputs: OutputDevices {
    var current: String? = "airpods"
    var muted: [String: Bool] = ["airpods": false, "speakers": false]
    var running: Set<String> = []
    func defaultOutputUID() -> String? { current }
    func isMuted(_ uid: String) -> Bool? { muted[uid] }
    func setMuted(_ value: Bool, _ uid: String) -> Bool {
        guard muted[uid] != nil else { return false }
        muted[uid] = value
        return true
    }
    func isRunning(_ uid: String) -> Bool? { muted[uid] == nil ? nil : running.contains(uid) }
}

@MainActor
final class OutputMuteTests: XCTestCase {
    private let outputs = FakeOutputs()
    private var store: UserDefaults!
    private var suite = ""

    private func session() -> OutputMuteSession {
        if store == nil { suite = "OutputMuteTests-\(UUID().uuidString)"; store = UserDefaults(suiteName: suite) }
        return OutputMuteSession(devices: outputs, store: store)
    }

    override func tearDown() async throws { store?.removePersistentDomain(forName: suite) }

    func testMutesAndRestores() {
        let s = session()
        s.mute()
        XCTAssertEqual(outputs.muted["airpods"], true)
        s.restore()
        XCTAssertEqual(outputs.muted["airpods"], false)
        XCTAssertTrue(s.owned.isEmpty)
    }

    func testLeavesAMuteItDidNotSet() {
        outputs.muted["airpods"] = true
        let s = session()
        s.mute(); s.restore()
        XCTAssertEqual(outputs.muted["airpods"], true)
    }

    func testRestoresEveryDeviceMutedAcrossAnOutputChange() {
        let s = session()
        s.mute()
        outputs.current = "speakers"
        s.mute()
        s.restore()
        XCTAssertEqual(outputs.muted, ["airpods": false, "speakers": false])
    }

    func testNewDictationDropsThePendingRestore() async throws {
        let s = session()
        s.mute()
        s.restore(after: 0.05)
        s.mute()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(outputs.muted["airpods"], true)
        s.restore(after: 0.05)
        XCTAssertEqual(outputs.muted["airpods"], true)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(outputs.muted["airpods"], false)
    }

    func testGoneDeviceIsRetriedByTheNextLaunch() {
        let s = session()
        s.mute()
        outputs.muted["airpods"] = nil
        s.restore()
        XCTAssertEqual(s.owned, ["airpods"])
        outputs.muted["airpods"] = true
        session().restore()
        XCTAssertEqual(outputs.muted["airpods"], false)
    }

    func testOutputIsPlayingFollowsTheDefaultDevice() {
        let s = session()
        XCTAssertFalse(s.outputIsPlaying())
        outputs.running = ["speakers"]
        XCTAssertFalse(s.outputIsPlaying())
        outputs.current = "speakers"
        XCTAssertTrue(s.outputIsPlaying())
        s.mute()
        XCTAssertTrue(s.outputIsPlaying(), "muting does not stop playback")
        outputs.current = nil
        XCTAssertFalse(s.outputIsPlaying())
    }
}
