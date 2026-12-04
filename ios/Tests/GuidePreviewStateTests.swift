import XCTest
@testable import Murmur

final class GuidePreviewStateTests: XCTestCase {
    func testRecordingFlowToHeardAndPace() {
        var s = GuidePreviewState()
        s.startRecording(); XCTAssertTrue(s.isBusy)
        s.stopRecording(); XCTAssertEqual(s.capture, .transcribing)
        s.finish(text: " one two three four five ", seconds: 2)
        XCTAssertEqual(s.heardText, "one two three four five")
        XCTAssertTrue(s.pace?.isWin == true)
        XCTAssertFalse(s.isBusy)
    }

    func testNothingHeardAndSample() {
        var s = GuidePreviewState()
        s.startRecording(); s.stopRecording(); s.finish(text: "  ", seconds: 3)
        XCTAssertEqual(s.capture, .nothingHeard)
        XCTAssertEqual(s.captureNotice, GuideText.nothingHeard)
        s.startRecording(); s.stopRecording(); s.finish(text: "hello", seconds: 0)
        XCTAssertEqual(s.capture, .nothingHeard)
        s.useSample()
        XCTAssertTrue(s.isSample); XCTAssertNil(s.pace); XCTAssertNil(s.captureNotice)
    }

    func testRuleStylesReadyModelStylesWaitThenFail() {
        var s = GuidePreviewState()
        s.finish(text: "um hello there", seconds: 2)
        s.begin(rules: [.faithful: "um hello there", .strict: "Hello there."])
        XCTAssertEqual(s.preview(.strict), .ready("Hello there."))
        XCTAssertEqual(s.preview(.polish), .loading)
        XCTAssertEqual(s.header, GuideText.voiceShort(sample: false, styles: 2))
        XCTAssertEqual(s.notice(cleanupReady: false, cleanupPercent: 40), GuideText.cleanupWaiting(40))
        XCTAssertNil(s.notice(cleanupReady: true, cleanupPercent: nil))
        s.set(.polish, "Hello there."); s.set(.professional, nil)
        XCTAssertEqual(s.preview(.professional), .failed)
        XCTAssertEqual(s.notice(cleanupReady: true, cleanupPercent: nil), GuideText.previewFailed)
        XCTAssertEqual(s.styleCount, 3)
    }

    func testSampleShowsFourWays() {
        var s = GuidePreviewState()
        s.useSample()
        s.begin(rules: Dictionary(uniqueKeysWithValues: zip(Style.allCases, ["a", "b", "c", "d"])))
        XCTAssertEqual(s.header, GuideText.voiceShort(sample: true, styles: 4))
        XCTAssertNil(s.notice(cleanupReady: false, cleanupPercent: nil))
    }

    func testInstantRulesDropFillers() {
        let r = GuidePreviews.instant("um let's meet at noon")
        XCTAssertEqual(r[.faithful], "um let's meet at noon")
        XCTAssertFalse(r[.strict]!.lowercased().hasPrefix("um"))
    }
}
