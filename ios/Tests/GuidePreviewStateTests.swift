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
        s.begin(rules: GuidePreviews.instant("um hello there"))
        XCTAssertEqual(s.preview(.tidy), .ready(GuidePreviews.tidy("um hello there")))
        XCTAssertEqual(s.preview(.strict), .loading, "Natural needs the cleanup model")
        XCTAssertEqual(s.preview(.polish), .loading)
        XCTAssertEqual(s.header, GuideText.voiceShort(sample: false, styles: 1))
        XCTAssertEqual(s.notice(cleanupReady: false, cleanupDownloading: true, cleanupPercent: 40), GuideText.cleanupWaiting(40))
        XCTAssertNil(s.notice(cleanupReady: true, cleanupDownloading: false, cleanupPercent: nil))
        s.set(.strict, "Hello there."); s.set(.polish, "Hello there."); s.set(.professional, nil)
        XCTAssertEqual(s.preview(.professional), .failed)
        XCTAssertEqual(s.notice(cleanupReady: true, cleanupDownloading: false, cleanupPercent: nil), GuideText.previewFailed)
        XCTAssertEqual(s.styleCount, 3)
    }

    func testFourStylesInMacOrderWithTidy() {
        XCTAssertEqual(Style.allCases, [.tidy, .strict, .polish, .professional])
        XCTAssertEqual(Style.allCases.map(\.label), ["Tidy", "Natural", "Polish", "Professional"])
        XCTAssertEqual(GuideText.tone.count, Style.allCases.count)
        XCTAssertEqual(GuidePreviewState.modelStyles, [.strict, .polish, .professional])
    }

    func testSampleShowsEveryStyleOnlyWithTheCleanupModel() {
        let use = GuideText.use("messages")
        var s = GuidePreviewState()
        s.useSample()
        s.begin(rules: GuidePreviews.sample(use, cleanupReady: true))
        XCTAssertEqual(s.header, GuideText.voiceShort(sample: true, styles: 4))
        XCTAssertEqual(s.offeredStyles(cleanupAvailable: true), Style.allCases)
        XCTAssertNil(s.notice(cleanupReady: true, cleanupDownloading: false, cleanupPercent: nil))
        XCTAssertEqual(s.preview(.professional), .ready(use.samples[3]))

        s.useSample()
        s.begin(rules: GuidePreviews.sample(use, cleanupReady: false))
        XCTAssertEqual(Set(GuidePreviews.sample(use, cleanupReady: false).keys), [.tidy], "no written-out model style without the model")
        XCTAssertEqual(s.offeredStyles(cleanupAvailable: false), [.tidy])
        XCTAssertEqual(s.notice(cleanupReady: false, cleanupDownloading: false, cleanupPercent: nil), GuideText.tidyOnly)
    }

    /// Page 2's sentence to read aloud: each pick's raw sample, with the fillers Tidy removes, so the first result shows a change.
    func testSampleSentenceToReadAloudHasFillersThatTidyRemoves() {
        for use in GuideText.uses {
            let sentence = use.samples[0]
            XCTAssertFalse(sentence.isEmpty)
            let lower = sentence.lowercased()
            XCTAssertTrue(["um", "uh", "like"].contains { lower.contains($0) }, "\(use.key) sample has a filler to tidy")
            let tidy = GuidePreviews.tidy(sentence)
            XCTAssertNotEqual(tidy, sentence, "Tidy changes \(use.key)'s sample")
            XCTAssertFalse(tidy.lowercased().hasPrefix("um") || tidy.lowercased().hasPrefix("uh"), tidy)
        }
        XCTAssertEqual(GuideText.use(nil).key, "messages", "no pick still has a sentence to read")
    }

    /// The first dictation is written in Tidy: page 2 shows the rules' output for exactly what was heard.
    func testFirstDictationResultIsShownInTidy() {
        var s = GuidePreviewState()
        XCTAssertNil(s.tidyText)
        s.startRecording()
        XCTAssertNil(s.tidyText, "nothing to show while recording")
        s.stopRecording()
        s.finish(text: "Um, hey Sam, uh, can you start without me?", seconds: 3)
        XCTAssertEqual(s.tidyText, GuidePreviews.tidy("Um, hey Sam, uh, can you start without me?"))
        XCTAssertFalse(s.tidyText!.lowercased().contains("um,"), s.tidyText!)
        s.useSample()
        XCTAssertNil(s.tidyText, "a sample is not shown as the user's result")
    }

    func testOfferedStylesTidyAloneWithoutTheModelAndFailedStylesDropped() {
        var s = GuidePreviewState()
        s.finish(text: "um hello there", seconds: 2)
        s.begin(rules: GuidePreviews.instant("um hello there"))
        XCTAssertEqual(s.offeredStyles(cleanupAvailable: false), [.tidy])
        XCTAssertEqual(s.offeredStyles(cleanupAvailable: true), Style.allCases, "loading styles show while the model is on its way")
        s.set(.professional, nil)
        XCTAssertEqual(s.offeredStyles(cleanupAvailable: true), [.tidy, .strict, .polish])
        s.set(.strict, nil); s.set(.polish, nil)
        XCTAssertEqual(s.offeredStyles(cleanupAvailable: true), [.tidy])
        XCTAssertEqual(s.notice(cleanupReady: true, cleanupDownloading: false, cleanupPercent: nil), GuideText.tidyOnlyFailed)
    }

    func testSavedStyleFallsBackToTidyWhenNotOffered() {
        let s = GuidePreviewState()
        XCTAssertEqual(s.savedStyle(.polish, offered: [.tidy], cleanupReady: true), .tidy)
        XCTAssertEqual(s.savedStyle(.professional, offered: Style.allCases, cleanupReady: true), .professional)
        XCTAssertEqual(s.savedStyle(.tidy, offered: [.tidy], cleanupReady: true), .tidy)
    }

    /// Owner decision (2026-12-19): while the cleanup model is still downloading or failed to load, the style step
    /// saves Tidy instead of keeping the stored default Polish. The user can switch once the model is ready.
    @MainActor func testSavedStyleIsTidyWhileTheCleanupModelIsNotReady() {
        var s = GuidePreviewState()
        s.useSample()
        s.begin(rules: GuidePreviews.sample(GuideText.use("email"), cleanupReady: false))
        // The model styles are still offered while the download runs, but the model is not ready yet.
        let downloading = s.offeredStyles(cleanupAvailable: true)
        XCTAssertEqual(downloading, Style.allCases)
        XCTAssertEqual(s.savedStyle(.polish, offered: downloading, cleanupReady: false), .tidy, "a still-downloading model saved the stored default Polish")
        XCTAssertEqual(s.savedStyle(.professional, offered: downloading, cleanupReady: false), .tidy)
        XCTAssertEqual(s.savedStyle(.tidy, offered: downloading, cleanupReady: false), .tidy)
        // Once ready, the stored style stands.
        XCTAssertEqual(s.savedStyle(.polish, offered: downloading, cleanupReady: true), .polish)
        // A model that failed to load is not offered, so Tidy is saved even though the file is present.
        s.set(.strict, nil); s.set(.polish, nil); s.set(.professional, nil)
        XCTAssertEqual(s.savedStyle(.polish, offered: s.offeredStyles(cleanupAvailable: true), cleanupReady: true), .tidy)

        // The choice lands in the shared session the keyboard and pipeline read.
        let suite = "guide-style-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        let voice = VoicePreference(store: store, defaults: defaults)
        voice.select(.polish)
        voice.select(s.savedStyle(voice.style, offered: downloading, cleanupReady: false))
        XCTAssertEqual(store.session.style, .tidy, "a stored Polish survived the style step while the model was still downloading")
        XCTAssertEqual(VoicePreference(store: store, defaults: defaults).style, .tidy)
    }

    /// A phone that cannot run the cleanup model is offered Tidy alone and told why, never the download line.
    func testUnsupportedPhoneOffersTidyAloneWithTheDeviceReason() {
        var s = GuidePreviewState()
        s.useSample()
        s.begin(rules: GuidePreviews.sample(GuideText.use("messages"), cleanupReady: false))
        XCTAssertEqual(s.offeredStyles(cleanupAvailable: false), [.tidy])
        XCTAssertEqual(s.notice(cleanupReady: false, cleanupDownloading: false, cleanupPercent: nil, cleanupSupported: false), GuideText.tidyOnlyDevice)
        XCTAssertEqual(s.savedStyle(.polish, offered: [.tidy], cleanupReady: false), .tidy)
    }

    func testInstantRulesAreTidyOnly() {
        let r = GuidePreviews.instant("um let's meet at noon")
        XCTAssertEqual(Set(r.keys), [.tidy])
        XCTAssertFalse(r[.tidy]!.lowercased().hasPrefix("um"))
    }

    // MARK: Readiness gating on page 2

    func testReadinessGatesStartUntilTheSpeechModelIsReady() {
        let micAsked = GuideReadiness.of(.ready, mic: nil, downloading: false, downloadError: nil)
        XCTAssertFalse(micAsked.canStart); XCTAssertEqual(micAsked.line, GuideText.micWaiting)
        let denied = GuideReadiness.of(.ready, mic: false, downloading: false, downloadError: nil)
        XCTAssertEqual(denied.kind, .blocked); XCTAssertEqual(denied.line, GuideText.micDeniedPhone)

        let downloading = GuideReadiness.of(.downloading(progress: 0.42), mic: true, downloading: true, downloadError: nil)
        XCTAssertFalse(downloading.canStart)
        XCTAssertEqual(downloading.kind, .waiting)
        XCTAssertEqual(downloading.progress, 0.42)
        XCTAssertEqual(downloading.line, GuideText.speechDownloading(42))

        let preparing = GuideReadiness.of(.preparing, mic: true, downloading: true, downloadError: nil)
        XCTAssertFalse(preparing.canStart)
        XCTAssertEqual(preparing.kind, .waiting)
        XCTAssertNil(preparing.progress, "preparing has no percentage: a spinner")
        XCTAssertEqual(preparing.line, GuideText.speechPreparing)

        XCTAssertTrue(GuideReadiness.of(.ready, mic: true, downloading: true, downloadError: nil).canStart)
        XCTAssertTrue(GuideReadiness.of(.unloaded, mic: true, downloading: false, downloadError: nil).canStart, "a freed model reloads on Start")
    }

    /// No dead end: every state that cannot start either shows progress, offers a retry, or names Settings.
    func testReadinessNeverDeadEnds() {
        let states: [SpeechModelState] = [.notDownloaded, .downloading(progress: nil), .downloading(progress: 0.5), .preparing, .ready, .unloaded, .failed("x")]
        for state in states {
            for downloading in [false, true] {
                for error in [nil, "Download cancelled."] as [String?] {
                    let r = GuideReadiness.of(state, mic: true, downloading: downloading, downloadError: error)
                    XCTAssertTrue(r.canStart || r.kind == .waiting || r.canRetry, "\(state) downloading=\(downloading) error=\(String(describing: error)) dead-ends")
                }
            }
        }
        let stopped = GuideReadiness.of(.notDownloaded, mic: true, downloading: false, downloadError: "Download cancelled.")
        XCTAssertEqual(stopped.kind, .blocked); XCTAssertTrue(stopped.canRetry); XCTAssertEqual(stopped.line, GuideText.speechStopped)
        XCTAssertTrue(GuideReadiness.of(.failed("offline"), mic: true, downloading: false, downloadError: nil).canRetry)
    }

    /// The pick on page 3 lands in the shared session the keyboard and the pipeline read; a style the phone cannot run becomes Tidy.
    @MainActor func testStyleChoiceIsSavedToTheSharedSession() {
        let suite = "guide-style-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        let voice = VoicePreference(store: store, defaults: defaults)
        var s = GuidePreviewState()
        s.useSample()
        s.begin(rules: GuidePreviews.sample(GuideText.use("email"), cleanupReady: true))
        voice.select(s.savedStyle(.professional, offered: s.offeredStyles(cleanupAvailable: true), cleanupReady: true))
        XCTAssertEqual(store.session.style, .professional)
        XCTAssertEqual(VoicePreference(store: store, defaults: defaults).style, .professional, "the pick survives a relaunch")

        s.useSample()
        s.begin(rules: GuidePreviews.sample(GuideText.use("email"), cleanupReady: false))
        voice.select(s.savedStyle(voice.style, offered: s.offeredStyles(cleanupAvailable: false), cleanupReady: false))
        XCTAssertEqual(store.session.style, .tidy, "without the cleanup model the guide saves Tidy")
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
