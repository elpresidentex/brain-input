import XCTest
@testable import BrainCore

final class FillerCleanupTests: XCTestCase {
    func testEnglishFillersGoAndSentencesStayCapitalized() {
        XCTAssertEqual(FillerCleanup.remove(from: "Hello, this is the new version. Um this seems interesting. Uh once you have data, tell me."),
                       "Hello, this is the new version. This seems interesting. Once you have data, tell me.")
        XCTAssertEqual(FillerCleanup.remove(from: "I think, um, we should ship it."), "I think, we should ship it.")
        XCTAssertEqual(FillerCleanup.remove(from: "Uh"), "")
    }

    func testGermanKeepsUmAsAWord() {
        XCTAssertEqual(FillerCleanup.remove(from: "Der Umsatz ist um acht Prozent gestiegen, ähm, das ist gut.", language: "de"),
                       "Der Umsatz ist um acht Prozent gestiegen, das ist gut.")
        // No language from the engine: detected from the text.
        XCTAssertEqual(FillerCleanup.remove(from: "Wir treffen uns um zehn Uhr, äh, im Büro."), "Wir treffen uns um zehn Uhr, im Büro.")
    }

    func testCodeAndQuotedWordsAreLeftAlone() {
        XCTAssertEqual(FillerCleanup.remove(from: "Run `um --help` now."), "Run `um --help` now.")
        XCTAssertEqual(FillerCleanup.remove(from: "The word is \"um\"."), "The word is \"um\".")
    }
}

final class SpeechSpansTests: XCTestCase {
    func testJoinAndMapTimesBack() {
        let samples = (0..<64_000).map { Float($0) }
        let spans = SpeechSpans([32_000..<48_000, 8_000..<16_000])          // unsorted on purpose
        let joined = spans.join(samples)
        XCTAssertEqual(joined.count, 8_000 + SpeechSpans.gapSamples + 16_000)
        XCTAssertEqual(joined.first, 8_000); XCTAssertEqual(joined.last, 47_999)
        XCTAssertEqual(spans.originalTime(0), 0.5, accuracy: 1e-9)          // start of the first span
        let secondStart = Double(8_000 + SpeechSpans.gapSamples) / 16_000
        XCTAssertEqual(spans.originalTime(secondStart + 0.25), 2.25, accuracy: 1e-9)
        XCTAssertEqual(spans.originalTime(0.51), 2.0, accuracy: 1e-9, "inside the gap: the next span starts at 2 s")
    }
}
