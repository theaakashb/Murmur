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

    func testCancelRecordingDiscardsOnlyBusyStates() {
        var s = GuidePreviewState()
        s.startRecording()
        s.cancelRecording()
        XCTAssertEqual(s.capture, .idle)
        XCTAssertFalse(s.isBusy)
        s.startRecording(); s.stopRecording()
        XCTAssertEqual(s.capture, .transcribing)
        s.cancelRecording()
        XCTAssertEqual(s.capture, .idle)
        s.finish(text: "one two three four five", seconds: 2)
        s.cancelRecording()
        XCTAssertEqual(s.heardText, "one two three four five", "a finished dictation stays")
        s.useSample()
        s.cancelRecording()
        XCTAssertTrue(s.isSample, "a sample stays")
    }

    func testRuleStylesReadyModelStylesWaitThenFail() {
        var s = GuidePreviewState()
        s.finish(text: "um hello there", seconds: 2)
        s.begin(rules: [.strict: "Hello there."])
        XCTAssertEqual(s.preview(.strict), .ready("Hello there."))
        XCTAssertEqual(s.preview(.tidy), .loading)
        XCTAssertEqual(s.preview(.polish), .loading)
        XCTAssertEqual(s.header, GuideText.voiceShort(sample: false, styles: 1))
        XCTAssertEqual(s.notice(cleanupReady: false, cleanupPercent: 40), GuideText.cleanupWaiting(40))
        XCTAssertNil(s.notice(cleanupReady: true, cleanupPercent: nil))
        s.set(.polish, "Hello there."); s.set(.professional, nil)
        XCTAssertEqual(s.preview(.professional), .failed)
        XCTAssertEqual(s.notice(cleanupReady: true, cleanupPercent: nil), GuideText.previewFailed)
        XCTAssertEqual(s.styleCount, 2)
    }

    func testFourStylesInMacOrderWithTidy() {
        XCTAssertEqual(Style.allCases, [.tidy, .strict, .polish, .professional])
        XCTAssertEqual(Style.allCases.map(\.label), ["Tidy", "Natural", "Polish", "Professional"])
        XCTAssertEqual(GuideText.tone.count, Style.allCases.count)
    }

    func testSampleShowsEveryStyle() {
        var s = GuidePreviewState()
        s.useSample()
        s.begin(rules: [.tidy: "a", .strict: "a", .polish: "b", .professional: "c"])
        XCTAssertEqual(s.header, GuideText.voiceShort(sample: true, styles: 4))
        XCTAssertNil(s.notice(cleanupReady: false, cleanupPercent: nil))
    }

    func testInstantRulesDropFillersForTidyAndNatural() {
        let r = GuidePreviews.instant("um let's meet at noon")
        XCTAssertEqual(Set(r.keys), [.tidy, .strict])
        XCTAssertFalse(r[.strict]!.lowercased().hasPrefix("um"))
        XCTAssertEqual(r[.tidy], r[.strict], "without the cleanup model Tidy and Natural read the same")
    }

    func testWaitForCleanupModelReturnsWhenReadyOrNotDownloading() async throws {
        var sleeps = 0
        let sleep: (Duration) async throws -> Void = { _ in sleeps += 1 }
        try await GuidePreviews.waitForCleanupModel(ready: { true }, downloading: { true }, sleep: sleep)
        try await GuidePreviews.waitForCleanupModel(ready: { false }, downloading: { false }, sleep: sleep)
        XCTAssertEqual(sleeps, 0)
    }

    /// Leaving the guide cancels the preview task: the wait ends at once instead of spinning on a swallowed sleep error.
    func testWaitForCleanupModelStopsWhenCancelledWithoutSpinning() async {
        var sleeps = 0
        let task = Task {
            try await GuidePreviews.waitForCleanupModel(ready: { false }, downloading: { true }, sleep: { _ in
                sleeps += 1
                try await Task.sleep(for: .milliseconds(500))
            })
        }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let result = await task.result
        switch result {
        case .failure(let error): XCTAssertTrue(error is CancellationError, "cancelled wait throws CancellationError, got \(error)")
        case .success: XCTFail("a cancelled wait must not report success")
        }
        XCTAssertEqual(sleeps, 1, "the wait stops on the first cancelled sleep instead of looping")
    }

    /// Cancellation before the preview loop starts leaves every preview untouched.
    func testModelPreviewDoesNothingWhenCancelled() async {
        let task = Task { await GuidePreviews.model("um hello", style: .polish) }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
    }
}
