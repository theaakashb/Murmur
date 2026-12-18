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
        s.begin(rules: [.strict: "Hello there."])
        XCTAssertEqual(s.preview(.strict), .ready("Hello there."))
        XCTAssertEqual(s.preview(.polish), .loading)
        XCTAssertEqual(s.header, GuideText.voiceShort(sample: false, styles: 1))
        XCTAssertEqual(s.notice(cleanupReady: false, cleanupPercent: 40), GuideText.cleanupWaiting(40))
        XCTAssertNil(s.notice(cleanupReady: true, cleanupPercent: nil))
        s.set(.polish, "Hello there."); s.set(.professional, nil)
        XCTAssertEqual(s.preview(.professional), .failed)
        XCTAssertEqual(s.notice(cleanupReady: true, cleanupPercent: nil), GuideText.previewFailed)
        XCTAssertEqual(s.styleCount, 2)
    }

    func testThreeStylesWithoutFaithful() {
        XCTAssertEqual(Style.allCases, [.strict, .polish, .professional])
        XCTAssertEqual(Style.allCases.map(\.label), ["Natural", "Polish", "Professional"])
        XCTAssertEqual(GuideText.tone.count, Style.allCases.count)
    }

    func testSampleShowsThreeWays() {
        var s = GuidePreviewState()
        s.useSample()
        s.begin(rules: Dictionary(uniqueKeysWithValues: zip(Style.allCases, ["a", "b", "c"])))
        XCTAssertEqual(s.header, GuideText.voiceShort(sample: true, styles: 3))
        XCTAssertNil(s.notice(cleanupReady: false, cleanupPercent: nil))
    }

    func testInstantRulesDropFillers() {
        let r = GuidePreviews.instant("um let's meet at noon")
        XCTAssertEqual(Set(r.keys), [.strict])
        XCTAssertFalse(r[.strict]!.lowercased().hasPrefix("um"))
    }
}
