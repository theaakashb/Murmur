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

    func testStylesAreReadyAtOnceAndLiveOutputReplacesThem() {
        let use = GuideText.use("messages")
        var s = GuidePreviewState()
        s.begin(rules: GuidePreviews.sample(use))
        XCTAssertEqual(s.preview(.tidy), .ready(GuidePreviews.tidy(use.samples[0])))
        XCTAssertEqual(s.preview(.strict), .ready(use.samples[1]), "Natural shows the prewritten sample without the model")
        XCTAssertEqual(s.preview(.polish), .ready(use.samples[2]))
        XCTAssertEqual(s.preview(.professional), .ready(use.samples[3]))
        // Live cleanup-model output replaces one style when the model is ready.
        s.set(.polish, "Live Polish output.")
        XCTAssertEqual(s.preview(.polish), .ready("Live Polish output."))
        XCTAssertEqual(s.preview(.strict), .ready(use.samples[1]), "styles without live output keep the prewritten sample")
        s.set(.professional, nil)
        XCTAssertEqual(s.preview(.professional), .failed)
    }

    func testFourStylesInMacOrderWithTidy() {
        XCTAssertEqual(Style.allCases, [.tidy, .strict, .polish, .professional])
        XCTAssertEqual(Style.allCases.map(\.label), ["Tidy", "Natural", "Polish", "Professional"])
        XCTAssertEqual(GuideText.tone.count, Style.allCases.count)
        XCTAssertEqual(GuidePreviewState.modelStyles, [.strict, .polish, .professional])
    }

    /// Owner decision (2026-12-19): the style step shows every style's output for the sample sentence at once from the
    /// prewritten samples, with no cleanup model downloaded. Live model output is only an extra once the model is ready.
    func testSampleShowsEveryStyleWithoutTheCleanupModel() {
        let use = GuideText.use("messages")
        let styles = GuidePreviews.sample(use)
        XCTAssertEqual(Set(styles.keys), Set(Style.allCases))
        XCTAssertEqual(styles[.tidy], GuidePreviews.tidy(use.samples[0]))
        XCTAssertEqual(styles[.strict], use.samples[1])
        XCTAssertEqual(styles[.polish], use.samples[2])
        XCTAssertEqual(styles[.professional], use.samples[3])
        for other in GuideText.uses {
            let all = GuidePreviews.sample(other)
            XCTAssertEqual(Set(all.keys), Set(Style.allCases), "\(other.key) has all four styles")
            XCTAssertNotNil(all[.tidy]); XCTAssertNotNil(all[.strict]); XCTAssertNotNil(all[.polish]); XCTAssertNotNil(all[.professional])
            XCTAssertEqual(Set(all.values).count, Style.allCases.count, "\(other.key): no two styles read the same")
        }
        // Tidy's output for the sample reads as clean English (no stray punctuation around a removed filler).
        XCTAssertEqual(GuidePreviews.tidy(use.samples[0]), "Hey Sam, so I’m running like ten minutes late, no wait, fifteen, can you start without me?")
        XCTAssertEqual(GuidePreviews.tidy(GuideText.use("email").samples[0]), "Thanks, so I read the proposal and I think it’s good, I mean mostly good, can we talk Thursday?")
        XCTAssertEqual(GuidePreviews.tidy(GuideText.use("notes").samples[0]), "Idea, what if the onboarding just asks two questions, no wait, one question first?")
        XCTAssertEqual(GuidePreviews.tidy(GuideText.use("prompts").samples[0]), "Can you look at the login bug, the one where the session expires late, I mean early, and find the cause.")
        var s = GuidePreviewState()
        s.useSample()
        s.begin(rules: styles)
        XCTAssertEqual(s.offeredStyles(cleanupSupported: true), Style.allCases)
        XCTAssertEqual(s.preview(.professional), .ready(use.samples[3]))
        XCTAssertEqual(s.offeredStyles(cleanupSupported: false), [.tidy], "a phone below the memory gate still offers Tidy alone")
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

    /// The sample sentences and every other piece of iOS guide copy are generic: the old sample's name is gone.
    func testNoNameInIOSGuideCopy() {
        let oldName = "pri" + "ya" // split so a search of ios/ for the name finds nothing
        var copy: [String] = []
        for use in GuideText.uses {
            copy += [use.key, use.name, use.pain, use.sub, use.to] + use.samples + use.apps
        }
        copy += GuideText.steps + GuideText.phases + GuideText.tone + GuideText.sendSteps
        copy += [GuideText.pickTitle, GuideText.pickShort, GuideText.pickMore, GuideText.sayTitle, GuideText.readShort,
                 GuideText.readLabel, GuideText.tidyWillWrite, GuideText.tidyLabel, GuideText.sayMorePhone,
                 GuideText.voiceTitle, GuideText.voiceShort, GuideText.voiceMore, GuideText.tidyOnlyDevice,
                 GuideText.keyboardTitle, GuideText.keyboardShort, GuideText.keyboardMore,
                 GuideText.sendTitle, GuideText.sendShort, GuideText.sendMore, GuideText.doneTitle, GuideText.doneShort,
                 GuideText.sampleMore, GuideText.nothingHeard, GuideText.continueWithSample]
        for text in copy { XCTAssertFalse(text.localizedCaseInsensitiveContains(oldName), "found the old name in: \(text)") }
        XCTAssertEqual(GuideText.use("email").to, "Reply to an email")
    }

    /// The keyboard has one centred record button, no mic key: the copy that tells people what to tap names it.
    func testCopyNamesTheRecordButton() {
        let prompt = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String
        XCTAssertNotNil(prompt, "the microphone permission prompt")
        let copy = GuideText.sendSteps + [GuideText.sendMore, SettingsCopy.stayReadyNote, prompt ?? ""]
        for text in copy { XCTAssertNil(text.range(of: #"\bthe mic\b"#, options: [.regularExpression, .caseInsensitive]), "still says the mic: \(text)") }
        XCTAssertTrue(GuideText.sendSteps.contains("Tap the record button on the Murmur keyboard."))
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

    func testOfferedStylesTidyAloneOnlyOnAPhoneThatCannotRunTheModel() {
        var s = GuidePreviewState()
        s.begin(rules: GuidePreviews.sample(GuideText.use("messages")))
        XCTAssertEqual(s.offeredStyles(cleanupSupported: true), Style.allCases, "all four styles are offered without the cleanup model downloaded")
        XCTAssertEqual(s.offeredStyles(cleanupSupported: false), [.tidy], "the memory gate keeps Tidy alone")
    }

    func testSavedStyleFallsBackToTidyWhenNotOffered() {
        let s = GuidePreviewState()
        XCTAssertEqual(s.savedStyle(.polish, offered: [.tidy], cleanupReady: true), .tidy)
        XCTAssertEqual(s.savedStyle(.professional, offered: Style.allCases, cleanupReady: true), .professional)
        XCTAssertEqual(s.savedStyle(.tidy, offered: [.tidy], cleanupReady: false), .tidy)
    }

    /// Owner decision: Continue without a tap saves Tidy while the cleanup model is not ready, never a silent Polish;
    /// a style the user tapped is saved as tapped even while the model downloads.
    @MainActor func testSavedStyleIsTidyUntappedAndThePickWhenTapped() {
        let suite = "guide-style-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        let voice = VoicePreference(store: store, defaults: defaults, cleanupSupported: true)
        XCTAssertEqual(voice.style, .polish, "a fresh install defaults to Polish")
        var s = GuidePreviewState()
        s.useSample()
        s.begin(rules: GuidePreviews.sample(GuideText.use("email")))
        let offered = s.offeredStyles(cleanupSupported: true)
        voice.select(s.savedStyle(voice.style, offered: offered, cleanupReady: false))
        XCTAssertEqual(store.session.style, .tidy, "Continue without a tap saves Tidy while the model is not ready")
        XCTAssertEqual(s.savedStyle(.polish, offered: offered, cleanupReady: true), .polish, "with the model ready the stored style stands")
        s.tap(.professional)
        voice.select(s.savedStyle(voice.style, offered: offered, cleanupReady: false))
        XCTAssertEqual(store.session.style, .professional, "a tapped style is saved even while the cleanup model downloads")
        XCTAssertEqual(VoicePreference(store: store, defaults: defaults, cleanupSupported: true).style, .professional)
        XCTAssertEqual(s.savedStyle(.professional, offered: s.offeredStyles(cleanupSupported: false), cleanupReady: false), .tidy,
                       "a phone that cannot run the model saves Tidy whatever was tapped")
    }

    /// A phone that cannot run the cleanup model is offered Tidy alone and told why.
    func testUnsupportedPhoneOffersTidyAloneWithTheDeviceReason() {
        var s = GuidePreviewState()
        s.useSample()
        s.begin(rules: GuidePreviews.sample(GuideText.use("messages")))
        XCTAssertEqual(s.offeredStyles(cleanupSupported: false), [.tidy])
        XCTAssertTrue(GuideText.tidyOnlyDevice.contains("enough memory"))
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
        s.begin(rules: GuidePreviews.sample(GuideText.use("email")))
        s.tap(.professional)
        voice.select(s.savedStyle(voice.style, offered: s.offeredStyles(cleanupSupported: true), cleanupReady: false))
        XCTAssertEqual(store.session.style, .professional)
        XCTAssertEqual(VoicePreference(store: store, defaults: defaults).style, .professional, "the pick survives a relaunch")

        // A phone that cannot run the cleanup model offers Tidy alone, so the guide saves Tidy.
        voice.select(s.savedStyle(voice.style, offered: s.offeredStyles(cleanupSupported: false), cleanupReady: false))
        XCTAssertEqual(store.session.style, .tidy, "a phone that cannot run the model saves Tidy")
    }

    /// Cancellation before the preview loop starts leaves every preview untouched.
    func testModelPreviewDoesNothingWhenCancelled() async {
        let task = Task { await GuidePreviews.model("um hello", style: .polish) }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
    }
}
