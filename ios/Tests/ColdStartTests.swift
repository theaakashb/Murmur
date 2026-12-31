import AVFAudio
import UIKit
import XCTest
@testable import Murmur

private struct ColdPipeline: DictationPipeline {
    var cleaned = "Cold start."
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        DictationResult(raw: "cold start", cleaned: cleaned, style: style)
    }
}

private struct ColdSlowPipeline: DictationPipeline {
    var delay: UInt64
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        try await Task.sleep(nanoseconds: delay)
        return DictationResult(raw: "cold start", cleaned: "Cold start.", style: style)
    }
}

private struct ColdBrokenPipeline: DictationPipeline {
    struct Boom: Error {}
    func run(samples: [Float], style: Style) async throws -> DictationResult { throw Boom() }
}

/// Fake Live Activity that records what the session asked it to show, without ActivityKit.
/// Like the real controller it tracks whether an activity is on screen: updates after `end()` are ignored.
@MainActor
final class RecordingLiveActivity: LiveActivityDriving {
    private(set) var begins: [ListeningActivityAttributes.ContentState] = []
    private(set) var updates: [ListeningActivityAttributes.ContentState] = []
    private(set) var ignoredUpdates: [ListeningActivityAttributes.ContentState] = []
    private(set) var failures: [String] = []
    private(set) var ends = 0
    /// The activity on screen, as the real controller sees it: nil once ended.
    private(set) var active: ListeningActivityAttributes.ContentState?
    /// Failure notice on screen; a later begin/end clears it.
    private(set) var notice: String?
    var last: ListeningActivityAttributes.ContentState? { active ?? updates.last ?? begins.last }

    func begin(_ s: ListeningActivityAttributes.ContentState) {
        begins.append(s); active = s; notice = nil
    }
    /// Set to make every request fail, as ActivityKit does when iOS refuses the activity.
    var refuse = false
    /// Whether the microphone was open at each `ensureActive` call; the harness wires `microphoneOpen`.
    private(set) var requestsSawMicrophone: [Bool] = []
    var microphoneOpen: @MainActor () -> Bool = { false }
    /// Runs once the activity is up but before `ensureActive` returns: what else happened during the request.
    var duringRequest: (@MainActor () -> Void)?

    func ensureActive(_ s: ListeningActivityAttributes.ContentState) async -> Bool {
        requestsSawMicrophone.append(microphoneOpen())
        // Like ActivityKit, the activity is on screen only after a suspension: a caller that does not await this
        // returns before it exists, which is what build 1121 did.
        try? await Task.sleep(nanoseconds: 5_000_000)
        if refuse { return false }
        if active != nil { active = s; updates.append(s) } else { begin(s) }
        duringRequest?()
        return true
    }
    func update(_ s: ListeningActivityAttributes.ContentState) {
        guard active != nil else { ignoredUpdates.append(s); return }
        active = s; updates.append(s)
    }
    func fail(_ message: String) async {
        await Task.yield()
        failures.append(message); active = nil; notice = message
    }
    func end() { ends += 1; active = nil; notice = nil }
    private(set) var endsBeforeExit = 0
    func endBeforeExit() { endsBeforeExit += 1; active = nil; notice = nil }
}

private final class FailingAudio: SessionAudio {
    var onWriteFailure: (@Sendable () -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?
    var onLimit: (@Sendable () -> Void)?
    var onConfigChange: (@Sendable () -> Void)?
    func start() async throws { throw SessionError.micDenied }
    func restart() throws {}
    func stop() {}
    func beginCapture(file: FileHandle) {}
    func endCapture() -> (samples: [Float], writeFailed: Bool) { ([], false) }
}

private final class FlagSwitch { var on = true }

/// Fake background-time assertions: what was begun, what was ended, and the expiry handler iOS would call.
@MainActor
private final class BackgroundLedger {
    private(set) var begun: [String] = []
    private(set) var ended: [UIBackgroundTaskIdentifier] = []
    private(set) var expire: (@MainActor () -> Void)?
    var activity: BackgroundActivity {
        BackgroundActivity(begin: { [self] name, expired in
            begun.append(name); expire = expired
            return UIBackgroundTaskIdentifier(rawValue: begun.count)
        }, end: { [self] id in ended.append(id) })
    }
}

private final class Messages {
    var failures: [String] = []
    var notes: [String] = []
}

@MainActor
final class ColdStartTests: XCTestCase {
    private let speech = [Float](repeating: 0.1, count: 8_000)

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private struct Harness {
        let session: ListeningSession
        let store: SharedStore
        let archive: RecordingArchive
        let audio: FakeSessionAudio
        let live: RecordingLiveActivity
        let defaults: UserDefaults
    }

    private func makeSession(root: URL,
                             audio: (any SessionAudio)? = nil,
                             fakeAudio: FakeSessionAudio? = nil,
                             pipeline: @escaping () -> DictationPipeline? = { ColdPipeline() },
                             archive: RecordingArchive? = nil,
                             coldStart: @escaping () -> Bool = { true },
                             background: BackgroundActivity = .app) -> Harness {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = archive ?? RecordingArchive(directory: root.appendingPathComponent("audio"))
        let live = RecordingLiveActivity()
        let fake = fakeAudio ?? FakeSessionAudio()
        live.microphoneOpen = { [fake] in fake.started }
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: pipeline,
                                       audio: audio ?? fake, defaults: defaults, live: live, coldStartEnabled: coldStart,
                                       background: background)
        return Harness(session: session, store: store, archive: archive, audio: fake, live: live, defaults: defaults)
    }

    private func makeController(_ h: Harness,
                                enabled: Bool = true,
                                permission: AVAudioApplication.recordPermission = .granted,
                                modelState: SpeechModelState = .ready,
                                filesPresent: Bool = true,
                                activitiesEnabled: Bool = true) -> (ColdStartController, Messages) {
        let messages = Messages()
        let controller = ColdStartController(dependencies: .init(
            enabled: { enabled },
            micPermission: { permission },
            speechModelState: { modelState },
            liveActivitiesEnabled: { activitiesEnabled },
            begin: { try await h.session.beginColdStart() },
            showFailure: { messages.failures.append($0); await h.session.showFailureNotice($0) },
            noteError: { h.session.noteError($0); messages.notes.append($0) },
            speechFilesPresent: { filesPresent },
            state: { h.session.state },
            finishRecording: { try await h.session.finishControlRecording() },
            keepRecording: { try await h.session.keepControlRecording() }
        ))
        return (controller, messages)
    }

    /// Returns as soon as the condition holds. The limit only ends a test that would never finish: a slow machine can
    /// hold the main thread or the recovery scan for seconds.
    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 60) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func assertThrows(_ expected: ColdStartError, _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let error as ColdStartError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }

    // MARK: Flag and availability

    func testFlagIsOffByDefaultAndRoundTrips() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertFalse(ColdStartFeature.isEnabled(defaults))
        ColdStartFeature.setEnabled(true, defaults)
        XCTAssertTrue(ColdStartFeature.isEnabled(defaults))
        ColdStartFeature.setEnabled(false, defaults)
        XCTAssertFalse(ColdStartFeature.isEnabled(defaults))
    }

    /// The control stays tappable with the switch off, so a tap must explain itself: a short notice and a note on
    /// Home, and nothing recorded. A disabled control used to do nothing at all.
    func testSwitchedOffControlSaysWhyWithoutStartingCapture() async {
        let h = makeSession(root: tempDir(), coldStart: { false })
        let (controller, messages) = makeController(h, enabled: false)
        await assertThrows(.disabled) { try await controller.start() }
        XCTAssertEqual(h.session.state, .off)
        XCTAssertFalse(h.audio.started)
        XCTAssertTrue(h.live.begins.isEmpty, "no recording activity")
        XCTAssertNil(h.store.request)
        XCTAssertEqual(ColdStartError.disabled.message, "Turn on Control Center recording in Murmur Settings.")
        XCTAssertEqual(messages.failures, [ColdStartError.disabled.message])
        XCTAssertEqual(h.live.notice, ColdStartError.disabled.message, "requested before the intent returned")
        XCTAssertEqual(h.session.lastError, ColdStartError.disabled.message, "Home says it too")
        let p = ListeningActivityPresentation(state: .init(expiresAt: nil, dictating: false, failure: ColdStartError.disabled.message), coldStart: false)
        XCTAssertEqual(p.title, "Murmur couldn't record", "with the switch off the notice must not read as Murmur is ready")
        XCTAssertEqual(p.action, .none)
    }

    func testMicrophonePermissionMustAlreadyBeGranted() async {
        for (permission, expected) in [(AVAudioApplication.recordPermission.undetermined, ColdStartError.microphoneUndetermined),
                                       (AVAudioApplication.recordPermission.denied, ColdStartError.microphoneDenied)] {
            let h = makeSession(root: tempDir())
            let (controller, messages) = makeController(h, permission: permission)
            await assertThrows(expected) { try await controller.start() }
            XCTAssertEqual(h.session.state, .off)
            XCTAssertFalse(h.audio.started)
            XCTAssertEqual(messages.failures, [expected.message], "failure is shown in the Live Activity notice")
            XCTAssertEqual(messages.notes, [expected.message], "failure is kept for Home")
            XCTAssertEqual(h.session.lastError, expected.message)
        }
    }

    func testSpeechModelAndLiveActivitiesMustBeAvailable() async {
        do {
            let h = makeSession(root: tempDir())
            let (controller, messages) = makeController(h, modelState: .notDownloaded)
            await assertThrows(.speechModelMissing) { try await controller.start() }
            XCTAssertFalse(h.audio.started)
            XCTAssertEqual(messages.failures, [ColdStartError.speechModelMissing.message])
        }
        do {
            let h = makeSession(root: tempDir())
            let (controller, messages) = makeController(h, activitiesEnabled: false)
            await assertThrows(.liveActivitiesOff) { try await controller.start() }
            XCTAssertFalse(h.audio.started)
            XCTAssertEqual(messages.failures, [ColdStartError.liveActivitiesOff.message])
        }
    }

    /// Regression: a download in progress can already have files on disk, so the gate must follow the shared
    /// model's state, not file existence. Downloading and not downloaded are refused; preparing can wait on the load,
    /// an unloaded model reloads when the recording warms up, and a failed load is retried by `begin`.
    func testSpeechModelGateRejectsDownloadingAndNotDownloaded() async {
        XCTAssertFalse(ColdStartController.speechModelAvailable(.notDownloaded))
        XCTAssertFalse(ColdStartController.speechModelAvailable(.downloading(progress: nil)))
        XCTAssertFalse(ColdStartController.speechModelAvailable(.downloading(progress: 0.5)))
        XCTAssertTrue(ColdStartController.speechModelAvailable(.preparing))
        XCTAssertTrue(ColdStartController.speechModelAvailable(.ready))
        XCTAssertTrue(ColdStartController.speechModelAvailable(.unloaded))
        XCTAssertTrue(ColdStartController.speechModelAvailable(.failed("boom")))

        for state in [SpeechModelState.notDownloaded, .downloading(progress: nil), .downloading(progress: 0.9)] {
            let h = makeSession(root: tempDir())
            let (controller, messages) = makeController(h, modelState: state)
            await assertThrows(.speechModelMissing) { try await controller.start() }
            XCTAssertEqual(h.session.state, .off, "\(state) must not start capture")
            XCTAssertFalse(h.audio.started)
            XCTAssertEqual(messages.failures, [ColdStartError.speechModelMissing.message])
        }
        for state in [SpeechModelState.preparing, .ready, .unloaded, .failed("boom")] {
            let h = makeSession(root: tempDir())
            let (controller, _) = makeController(h, modelState: state)
            do { try await controller.start() } catch { XCTFail("\(state) should pass the gate, got \(error)") }
            XCTAssertEqual(h.session.state, .dictating)
            h.session.stop()
        }
    }

    /// Regression (follow-up 3): a failed download that left no files behind is gated like "not downloaded":
    /// nothing records, and the user is told to finish the download instead of getting a generic error afterwards.
    func testFailedDownloadWithNoFilesIsGatedLikeNotDownloaded() async {
        XCTAssertFalse(ColdStartController.speechModelAvailable(.failed("offline"), filesPresent: false))
        XCTAssertTrue(ColdStartController.speechModelAvailable(.failed("load"), filesPresent: true), "a failed load over files on disk is retried")

        let h = makeSession(root: tempDir())
        let (controller, messages) = makeController(h, modelState: .failed("The Internet connection appears to be offline."), filesPresent: false)
        await assertThrows(.speechModelMissing) { try await controller.start() }
        XCTAssertEqual(h.session.state, .off, "a phone with no speech model recorded first")
        XCTAssertFalse(h.audio.started)
        XCTAssertEqual(messages.failures, ["Open Murmur to finish downloading the speech model."])
        XCTAssertEqual(h.session.lastError, "Open Murmur to finish downloading the speech model.")
    }

    func testAudioStartFailureIsReportedAndShown() async {
        let root = tempDir()
        let h = makeSession(root: root, audio: FailingAudio())
        let (controller, messages) = makeController(h)
        await assertThrows(.startFailed("Microphone access is off. Turn it on in Settings.")) { try await controller.start() }
        XCTAssertEqual(h.session.state, .off)
        XCTAssertEqual(messages.failures, ["Microphone access is off. Turn it on in Settings."])
        XCTAssertEqual(messages.notes, ["Microphone access is off. Turn it on in Settings."])
        XCTAssertNil(h.store.request)
        XCTAssertEqual(h.live.begins.count, 1, "the activity comes up before the microphone is asked for")
        XCTAssertNil(h.live.active, "and goes when the microphone fails")
        XCTAssertEqual(h.live.notice, "Microphone access is off. Turn it on in Settings.")
    }

    func testArchiveFailureStopsTheSessionItStartedAndShowsTheFailure() async throws {
        let root = tempDir()
        // A file where the archive directory should be makes RecordingArchive.create() fail.
        let blocked = root.appendingPathComponent("blocked")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocked)
        let h = makeSession(root: root, archive: RecordingArchive(directory: blocked))
        let (controller, messages) = makeController(h)
        do {
            try await controller.start()
            XCTFail("expected start failure")
        } catch let error as ColdStartError {
            guard case .startFailed(let message) = error else { return XCTFail("unexpected \(error)") }
            XCTAssertTrue(message.hasPrefix("Could not save recording:"))
            XCTAssertEqual(messages.failures, [message])
        }
        XCTAssertEqual(h.session.state, .off)
        XCTAssertNil(h.store.request)
        XCTAssertFalse(h.audio.started)
        XCTAssertGreaterThanOrEqual(h.live.ends, 1)
        XCTAssertNil(h.live.active)
        XCTAssertEqual(h.live.notice, messages.failures.first, "the failure notice is requested after the session's end and stays up")
    }

    func testArchiveFailureWhileAlreadyListeningReplacesTheActivityWithAStayingNotice() async throws {
        let root = tempDir()
        let blocked = root.appendingPathComponent("blocked")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocked)
        let h = makeSession(root: root, archive: RecordingArchive(directory: blocked))
        try await h.session.start()
        XCTAssertNotNil(h.live.active)
        let (controller, messages) = makeController(h)
        do {
            try await controller.start()
            XCTFail("expected start failure")
        } catch let error as ColdStartError {
            guard case .startFailed(let message) = error else { return XCTFail("unexpected \(error)") }
            XCTAssertEqual(messages.failures, [message])
            XCTAssertEqual(h.live.notice, message, "the notice stays up instead of being ended right away")
        }
        XCTAssertEqual(h.session.state, .listening, "an already-listening session keeps listening")
        XCTAssertNil(h.live.active)
        XCTAssertNil(h.store.request)
        h.session.stop()
    }

    // MARK: Cold start and Live Activity

    func testColdStartRecordsForTheKeyboardAndKeepsTheActivityThroughRecordingAndProcessing() async throws {
        let h = makeSession(root: tempDir())
        let (controller, messages) = makeController(h)
        try await controller.start()

        XCTAssertEqual(h.session.state, .dictating)
        let req = try XCTUnwrap(h.store.request)
        XCTAssertNil(req.field, "the field is not known until the keyboard adopts the recording")
        XCTAssertEqual(h.store.session.request, req.id)
        XCTAssertTrue(h.store.session.dictating)
        XCTAssertTrue(h.store.session.listening)
        XCTAssertEqual(messages.failures, [])
        // The activity starts with the session and is updated to Recording; it is still alive.
        XCTAssertEqual(h.live.begins.count, 1)
        XCTAssertEqual(h.live.last?.dictating, true)
        XCTAssertEqual(h.live.last?.processing, false)
        XCTAssertEqual(h.live.ends, 0)

        h.audio.samples = speech
        h.session.finishDictation()
        XCTAssertEqual(h.session.state, .processing)
        XCTAssertEqual(h.live.last?.dictating, false)
        XCTAssertEqual(h.live.last?.processing, true)
        XCTAssertEqual(h.live.ends, 0, "activity must stay through processing")

        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.store.pending?.request, req.id)
        XCTAssertEqual(h.store.pending?.cleaned, "Cold start.")
        await waitUntil { h.live.ends > 0 }   // up to a second later: iOS may still be checking the tap
        XCTAssertEqual(h.live.ends, 1)
        h.session.stop()
    }

    func testColdStartWhenAlreadyListeningRecordsWithoutStartingASecondSession() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        XCTAssertEqual(h.session.state, .listening)
        let (controller, _) = makeController(h)
        try await controller.start()
        XCTAssertEqual(h.session.state, .dictating)
        XCTAssertEqual(h.live.begins.count, 1)
        XCTAssertEqual(h.live.last?.dictating, true)
        h.session.stop()
    }

    /// Regression: the first dictation ends the activity when it settles while listening stays on. A second
    /// Control tap in that window must start a new Live Activity, not update an ended one.
    func testSecondColdStartWithinKeepListeningWindowStartsANewActivity() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        try await controller.start()
        let first = try XCTUnwrap(h.store.request)
        XCTAssertEqual(h.live.begins.count, 1)
        XCTAssertNotNil(h.live.active)

        h.audio.samples = speech
        h.session.finishDictation()
        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.session.state, .listening, "keep listening stays on for 15 minutes")
        await waitUntil { h.live.active == nil }   // up to a second later: iOS may still be checking the tap
        XCTAssertNil(h.live.active, "the delivered dictation's activity ended")
        XCTAssertEqual(h.live.ends, 1)

        h.audio.samples = []
        try await controller.start()
        XCTAssertEqual(h.session.state, .dictating)
        XCTAssertNotNil(h.live.active, "a cold-start recording always has a Live Activity on screen")
        XCTAssertEqual(h.live.last?.dictating, true)
        XCTAssertEqual(h.live.begins.count, 2, "a new activity is started because none was active")
        let second = try XCTUnwrap(h.store.request)
        XCTAssertNotEqual(second.id, first.id)
        h.session.stop()
    }

    func testColdStartWhileRecordingFailsWithoutDisturbingTheRecording() async throws {
        let h = makeSession(root: tempDir())
        let (controller, messages) = makeController(h)
        try await controller.start()
        let first = try XCTUnwrap(h.store.request)
        await assertThrows(.alreadyRecording) { try await controller.start() }
        XCTAssertEqual(h.session.state, .dictating)
        XCTAssertEqual(h.store.request, first)
        XCTAssertTrue(messages.failures.isEmpty, "a second tap must not replace the recording's activity with a failure notice")
        XCTAssertTrue(messages.notes.isEmpty)
        h.session.stop()
    }

    // MARK: Live Activity ordering (build 1121: the app died right after every Control tap)

    /// Apple: an `AudioRecordingIntent` must start its Live Activity when recording begins, and a background app may
    /// start one only inside `perform()`. With the app killed, the activity must be on screen before the microphone
    /// opens and before `start()` (and so `perform()`) returns.
    func testControlStartFromAKilledAppPutsTheActivityUpBeforeTheMicrophoneAndBeforeReturning() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        try await controller.start()
        XCTAssertEqual(h.live.requestsSawMicrophone, [false], "the activity was requested after the microphone opened")
        XCTAssertEqual(h.live.active?.dictating, true, "start() returned before the Live Activity was on screen")
        XCTAssertEqual(h.live.begins.count, 1, "the session must not start a second, Ready activity over it")
        XCTAssertEqual(h.live.begins.first?.dictating, true, "the activity starts as Recording")
        XCTAssertEqual(h.session.state, .dictating)
        XCTAssertTrue(h.audio.capturing)
        h.session.stop()
    }

    /// With the app alive and ready (its earlier dictation's activity already ended), a tap gets an activity on
    /// screen before `start()` returns.
    func testControlStartWhileReadyPutsTheActivityUpBeforeReturning() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        h.live.end()   // a settled dictation ends the activity while listening stays on
        let (controller, _) = makeController(h)
        try await controller.start()
        XCTAssertEqual(h.live.active?.dictating, true, "start() returned before the Live Activity was on screen")
        XCTAssertEqual(h.live.begins.count, 2)
        XCTAssertEqual(h.session.state, .dictating)
        h.session.stop()
    }

    /// iOS refuses the activity: nothing records (it would be stopped anyway), the session is left as it was, and
    /// the user is told why in the thrown message and on Home. Killed app and ready app.
    func testRefusedLiveActivityStopsCleanlyWithAMessage() async throws {
        for appRunning in [false, true] {
            let h = makeSession(root: tempDir())
            if appRunning { try await h.session.start(); h.live.end() }
            h.live.refuse = true
            let (controller, messages) = makeController(h)
            await assertThrows(.liveActivityRefused) { try await controller.start() }
            XCTAssertEqual(h.session.state, appRunning ? .listening : .off, "app running \(appRunning)")
            XCTAssertEqual(h.audio.started, appRunning, "the microphone must not open for a refused start")
            XCTAssertFalse(h.audio.capturing)
            XCTAssertNil(h.store.request, "no request for the keyboard to adopt")
            XCTAssertFalse(h.store.session.dictating)
            XCTAssertEqual(messages.notes, [ColdStartError.liveActivityRefused.message])
            XCTAssertEqual(h.session.lastError, ColdStartError.liveActivityRefused.message)
            XCTAssertEqual(try h.archive.recordings(), [], "nothing was recorded")
            h.session.stop()
        }
    }

    /// Stay ready running out, or a Stop, while the activity is being requested ends that activity. Going on would
    /// record without one and return normally, which iOS answers by killing the app.
    func testStopWhileTheActivityIsRequestedRecordsNothing() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        h.live.end()
        h.live.duringRequest = { h.session.stop() }
        let (controller, _) = makeController(h)
        await assertThrows(.startFailed("Murmur stopped.")) { try await controller.start() }
        XCTAssertEqual(h.session.state, .off)
        XCTAssertFalse(h.audio.started, "the microphone must not reopen after a Stop")
        XCTAssertNil(h.live.active)
        XCTAssertNil(h.store.request)
        XCTAssertEqual(try h.archive.recordings(), [])
    }

    /// The switched-off control is tappable, so it can be tapped during a dictation: that dictation keeps its activity.
    func testSwitchedOffTapDuringADictationKeepsItsActivity() async throws {
        let h = makeSession(root: tempDir(), coldStart: { false })
        try await h.session.start()
        await h.session.beginForKeyboard()
        XCTAssertEqual(h.session.state, .dictating)
        let (controller, _) = makeController(h, enabled: false)
        await assertThrows(.disabled) { try await controller.start() }
        XCTAssertEqual(h.session.state, .dictating)
        XCTAssertEqual(h.live.active?.dictating, true)
        XCTAssertNil(h.live.notice, "a recording in flight must not read as \"Murmur couldn't record\"")
        h.session.stop()
    }

    /// The process can die mid-recording (as build 1121 did). The Control recording is in the archive like any
    /// other, so the next launch offers it on Home.
    func testAControlRecordingCutShortByACrashIsRecoverableOnTheNextLaunch() async throws {
        let root = tempDir()
        let h = makeSession(root: root)
        let (controller, _) = makeController(h)
        try await controller.start()
        let recording = try XCTUnwrap(try h.archive.recordings().first)
        XCTAssertTrue(h.archive.isIncomplete(recording))

        // A new process over the same files, with the old one never having finished or stopped.
        let relaunched = ListeningSession(store: SharedStore(dir: root.appendingPathComponent("shared")), archive: h.archive,
                                          copy: { _ in }, pipeline: { ColdPipeline() }, audio: FakeSessionAudio(),
                                          defaults: h.defaults, live: RecordingLiveActivity(), coldStartEnabled: { true },
                                          background: .app)
        await relaunched.recoveryScanned()
        XCTAssertEqual(relaunched.recoverable, [recording])
        h.session.stop()
    }

    // MARK: Keyboard adoption

    func testKeyboardAdoptsARecordingStartedFromTheControl() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        try await controller.start()
        let req = try XCTUnwrap(h.store.request)

        let model = KeyboardModel(coldStartEnabled: { true })
        let field = UUID()
        let host = FakeKeyboardHost(documentIdentifier: field)
        model.attach(host: host, store: h.store)

        XCTAssertEqual(model.phase, .talking)
        XCTAssertEqual(h.store.request?.id, req.id)
        XCTAssertEqual(h.store.request?.field, field)
        XCTAssertEqual(h.store.request?.adopted, true)

        h.audio.samples = speech
        h.store.command = KeyboardCommand(request: req.id, finish: true)
        h.session.keyboardCommand(finish: true)
        XCTAssertEqual(h.session.state, .processing)
        await waitUntil { h.store.pending?.request == req.id }
        model.resultReady()
        XCTAssertEqual(model.phase, .confirm)
        XCTAssertEqual(model.confirmationText, "Cold start.")
        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Cold start."])
        XCTAssertNil(h.store.pending)
        XCTAssertNil(h.store.request)
        h.session.acknowledgeDeliveries()
        await h.session.recoveryScanned()
        XCTAssertEqual(try h.archive.recordings(), [])
        h.session.stop()
    }

    func testKeyboardAdoptsARecordingThatFinishedWhileItWasClosed() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        try await controller.start()
        let req = try XCTUnwrap(h.store.request)
        h.audio.samples = speech
        h.session.finishDictation()
        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.store.pending?.request, req.id)
        XCTAssertNil(h.store.request?.field)

        let model = KeyboardModel(coldStartEnabled: { true })
        let field = UUID()
        let host = FakeKeyboardHost(documentIdentifier: field)
        model.attach(host: host, store: h.store)

        XCTAssertEqual(model.phase, .confirm)
        XCTAssertEqual(model.confirmationText, "Cold start.")
        XCTAssertEqual(h.store.request?.field, field)
        XCTAssertEqual(h.store.request?.adopted, true)
        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Cold start."])
        h.session.acknowledgeDeliveries()
        await h.session.recoveryScanned()
        XCTAssertEqual(try h.archive.recordings(), [])
        h.session.stop()
    }

    func testKeyboardWaitsForARecordingStillProcessingWhenItAttaches() async throws {
        let root = tempDir()
        let h = makeSession(root: root, pipeline: { ColdSlowPipeline(delay: 300_000_000) })
        let (controller, _) = makeController(h)
        try await controller.start()
        let req = try XCTUnwrap(h.store.request)
        h.audio.samples = speech
        h.session.finishDictation()
        XCTAssertEqual(h.session.state, .processing)

        let model = KeyboardModel(coldStartEnabled: { true })
        let field = UUID()
        let host = FakeKeyboardHost(documentIdentifier: field)
        model.attach(host: host, store: h.store)
        XCTAssertEqual(model.phase, .processing)
        XCTAssertEqual(h.store.request?.field, field)
        XCTAssertEqual(h.store.request?.adopted, true)

        await waitUntil { h.store.pending?.request == req.id }
        model.resultReady()
        XCTAssertEqual(model.phase, .confirm)
        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Cold start."])
        h.session.stop()
    }

    func testKeyboardShowsWhyAFieldlessRecordingFailed() async throws {
        let root = tempDir()
        let h = makeSession(root: root, pipeline: { ColdBrokenPipeline() })
        let (controller, _) = makeController(h)
        try await controller.start()
        h.audio.samples = speech
        h.session.finishDictation()
        await waitUntil { h.session.state != .processing }
        XCTAssertNotNil(h.store.pending?.failure)
        await h.session.recoveryScanned()
        XCTAssertEqual(h.session.recoverable.count, 1, "the failed recording stays recoverable on Home")

        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: h.store)
        guard case .failed = model.phase else { return XCTFail("expected failure panel, got \(model.phase)") }
        XCTAssertNil(h.store.pending)
        XCTAssertNil(h.store.request)
        h.session.stop()
    }

    /// Regression (follow-up 4): a failed cold-start dictation with no keyboard field adopted shows its failure in
    /// the Live Activity instead of the activity vanishing without a word.
    func testFailedColdStartDictationShowsTheFailureInTheLiveActivity() async throws {
        let h = makeSession(root: tempDir(), pipeline: { ColdBrokenPipeline() })
        let (controller, _) = makeController(h)
        try await controller.start()
        h.audio.samples = speech
        h.session.finishDictation()
        // The failure is posted after settle() ends the activity and the recovery scan suspends, so wait for the
        // notice itself rather than for the state change that precedes it.
        await waitUntil { h.live.failures.count == 1 }
        XCTAssertEqual(h.session.state, .listening)
        let message = try XCTUnwrap(h.session.lastError)
        XCTAssertEqual(h.live.failures, [message], "the Live Activity disappeared without showing the failure")
        XCTAssertEqual(h.live.notice, message, "the failure notice stays up after the session's activity ended")
        XCTAssertNil(h.live.active)
        h.session.stop()
    }

    /// A keyboard that adopted the recording shows the failure in its own panel, so the Live Activity stays quiet.
    func testFailedColdStartDictationAdoptedByTheKeyboardKeepsTheActivityQuiet() async throws {
        let ledger = BackgroundLedger()
        let h = makeSession(root: tempDir(), pipeline: { ColdBrokenPipeline() }, background: ledger.activity)
        let (controller, _) = makeController(h)
        try await controller.start()
        let model = KeyboardModel(coldStartEnabled: { true })
        let field = UUID()
        model.attach(host: FakeKeyboardHost(documentIdentifier: field), store: h.store)   // adopts: the field is known
        XCTAssertEqual(h.store.request?.field, field)
        h.audio.samples = speech
        h.session.finishDictation()
        // Wait until processing has returned, so a failure notice posted late would be seen by the check below.
        await waitUntil { !ledger.ended.isEmpty }
        XCTAssertEqual(ledger.ended.count, 1, "processing never returned")
        XCTAssertNotNil(h.session.lastError, "the dictation was expected to fail")
        if h.store.pending != nil { model.resultReady() }   // the result note may already have been handled
        guard case .failed = model.phase else { return XCTFail("the adopting keyboard did not show the failure, got \(model.phase)") }
        XCTAssertTrue(h.live.failures.isEmpty, "the keyboard is showing the failure itself; the activity must not duplicate it")
        h.session.stop()
    }

    /// Regression (review B1): with the switch off, a failed "Start recording now" dictation must not open a
    /// Live Activity. It ends as it did before the cold-start work.
    func testFailedStartRecordingNowWithFlagOffLeavesTheLiveActivityAlone() async throws {
        let ledger = BackgroundLedger()
        let h = makeSession(root: tempDir(), pipeline: { ColdBrokenPipeline() }, coldStart: { false },
                            background: ledger.activity)
        await h.session.beginForKeyboard()
        XCTAssertEqual(h.session.state, .dictating)
        let begins = h.live.begins.count
        h.audio.samples = speech
        h.session.finishDictation()
        // Wait until processing has returned, so a failure notice posted late would be seen by the check below.
        await waitUntil { !ledger.ended.isEmpty }
        XCTAssertEqual(ledger.ended.count, 1, "processing never returned")
        XCTAssertNotNil(h.session.lastError, "the dictation was expected to fail")
        XCTAssertTrue(h.live.failures.isEmpty, "flag off: the failure must not reach the Live Activity")
        XCTAssertNil(h.live.notice)
        XCTAssertNil(h.live.active, "the activity ends when the dictation settles, as before")
        XCTAssertEqual(h.live.begins.count, begins, "no new activity is started for the failure")
        h.session.stop()
    }

    /// With the switch on, only a Control cold start carries its failure to the Live Activity: a "Start recording
    /// now" dictation keeps the original behaviour, and a cold start whose switch was turned off meanwhile stays quiet.
    func testFailureNoticeWithFlagOnIsOnlyForColdStarts() async throws {
        do {
            let ledger = BackgroundLedger()
            let h = makeSession(root: tempDir(), pipeline: { ColdBrokenPipeline() }, coldStart: { true },
                                background: ledger.activity)
            await h.session.beginForKeyboard()
            h.audio.samples = speech
            h.session.finishDictation()
            // Wait until processing has returned, so a failure notice posted late would be seen by the check below.
            await waitUntil { !ledger.ended.isEmpty }
            XCTAssertEqual(ledger.ended.count, 1, "processing never returned")
            XCTAssertNotNil(h.session.lastError)
            XCTAssertTrue(h.live.failures.isEmpty, "Start recording now is not a cold start")
            XCTAssertNil(h.live.notice)
            h.session.stop()
        }
        do {
            let flag = FlagSwitch()
            let ledger = BackgroundLedger()
            let h = makeSession(root: tempDir(), pipeline: { ColdBrokenPipeline() }, coldStart: { flag.on },
                                background: ledger.activity)
            let (controller, _) = makeController(h)
            try await controller.start()
            flag.on = false
            h.audio.samples = speech
            h.session.finishDictation()
            // Wait until processing has returned, so a failure notice posted late would be seen by the check below.
            await waitUntil { !ledger.ended.isEmpty }
            XCTAssertEqual(ledger.ended.count, 1, "processing never returned")
            XCTAssertNotNil(h.session.lastError)
            XCTAssertTrue(h.live.failures.isEmpty, "the switch was turned off before the failure")
            h.session.stop()
        }
    }

    // MARK: Flag off: behaviour matches ios

    func testKeyboardWithFlagOffLeavesFieldlessProcessingAndFinishedRecordingsAlone() async throws {
        // Processing: the keyboard waits as it did before, rather than adopting the fieldless request.
        do {
            let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 300_000_000) })
            let (controller, _) = makeController(h)
            try await controller.start()
            h.audio.samples = speech
            h.session.finishDictation()
            XCTAssertEqual(h.session.state, .processing)
            let model = KeyboardModel(coldStartEnabled: { false })
            let host = FakeKeyboardHost(documentIdentifier: UUID())
            model.attach(host: host, store: h.store)
            XCTAssertEqual(model.phase, .keys, "flag off: a recording being processed is not adopted")
            XCTAssertNil(h.store.request?.field)
            XCTAssertNil(h.store.request?.adopted)
            h.session.stop()
        }
        // Finished while the keyboard was closed: no adoption, no insertion, result left for History.
        do {
            let h = makeSession(root: tempDir())
            let (controller, _) = makeController(h)
            try await controller.start()
            let req = try XCTUnwrap(h.store.request)
            h.audio.samples = speech
            h.session.finishDictation()
            await waitUntil { h.session.state != .processing }
            XCTAssertEqual(h.store.pending?.request, req.id)
            let model = KeyboardModel(coldStartEnabled: { false })
            let host = FakeKeyboardHost(documentIdentifier: UUID())
            model.attach(host: host, store: h.store)
            XCTAssertEqual(model.phase, .keys, "flag off: a finished fieldless result is not adopted")
            XCTAssertTrue(host.inserted.isEmpty)
            XCTAssertEqual(h.store.pending?.request, req.id)
            XCTAssertNil(h.store.request?.field)
            XCTAssertNil(h.store.readAck(request: req.id))
            h.session.stop()
        }
        // The existing "Start recording now" path still adopts a fieldless recording while it is dictating.
        do {
            let h = makeSession(root: tempDir())
            let (controller, _) = makeController(h)
            try await controller.start()
            let req = try XCTUnwrap(h.store.request)
            let model = KeyboardModel(coldStartEnabled: { false })
            let field = UUID()
            let host = FakeKeyboardHost(documentIdentifier: field)
            model.attach(host: host, store: h.store)
            XCTAssertEqual(model.phase, .talking)
            XCTAssertEqual(h.store.request?.field, field)
            XCTAssertEqual(h.store.request?.adopted, true)
            h.audio.samples = speech
            h.store.command = KeyboardCommand(request: req.id, finish: true)
            h.session.keyboardCommand(finish: true)
            await waitUntil { h.store.pending?.request == req.id }
            model.resultReady()
            XCTAssertEqual(model.phase, .confirm)
            model.confirmInsert()
            XCTAssertEqual(host.inserted, ["Cold start."])
            h.session.stop()
        }
    }

    // MARK: Delivery after Finish in the Live Activity

    /// Regression (phone, Control Center cold start): the keyboard showed "Tidying up", gave up with
    /// "Murmur stopped before answering. Check History." when the app's heartbeat went quiet, and the answer that
    /// landed afterwards was never offered while that panel was up. It must replace the failure.
    func testKeyboardOffersAColdStartAnswerThatLandsAfterItGaveUp() async throws {
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 300_000_000) })
        let (controller, _) = makeController(h)
        try await controller.start()
        let req = try XCTUnwrap(h.store.request)
        let model = KeyboardModel(coldStartEnabled: { true })
        let field = UUID()
        let host = FakeKeyboardHost(documentIdentifier: field)
        model.attach(host: host, store: h.store)
        XCTAssertEqual(model.phase, .talking)

        h.audio.samples = speech
        h.session.finishDictation()   // Finish in the Live Activity
        model.sessionChanged()
        XCTAssertEqual(model.phase, .processing)
        // The app went quiet for longer than the keyboard waits (suspended, blocked or slow): it gives up.
        model.checkProcessing(now: Date().addingTimeInterval(KeyboardModel.sessionFreshness + 1))
        XCTAssertEqual(model.phase, .failed("Murmur stopped before answering. Check History."))
        XCTAssertTrue(h.store.keyboardLog.contains("gave up on \(KeyboardModel.short(req.id))"), "the give-up is in the keyboard trace")
        XCTAssertTrue(h.store.keyboardLog.contains("heartbeat="), "the trace says which check failed")

        await waitUntil { h.store.pending?.request == req.id }
        model.resultReady()   // the app's result note
        XCTAssertEqual(model.phase, .confirm, "the late answer must replace the failure panel")
        XCTAssertEqual(model.confirmationText, "Cold start.")
        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Cold start."])
        XCTAssertNil(h.store.request)
        XCTAssertTrue(h.store.keyboardLog.contains("arrived after giving up"))
        h.session.stop()
    }

    /// The state note that follows a late delivery also brings the answer in, and only in the field that asked.
    func testLateAnswerAfterGivingUpComesInOnTheStateNoteOnlyForTheSameField() async throws {
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 300_000_000) })
        let (controller, _) = makeController(h)
        try await controller.start()
        let req = try XCTUnwrap(h.store.request)
        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: h.store)
        h.audio.samples = speech
        h.session.finishDictation()
        model.sessionChanged()
        model.checkProcessing(now: Date().addingTimeInterval(KeyboardModel.sessionFreshness + 1))
        guard case .failed = model.phase else { return XCTFail("expected the give-up panel, got \(model.phase)") }
        host.documentIdentifier = UUID()   // the user moved to another field before the answer landed

        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.store.pending?.request, req.id)
        model.sessionChanged()
        model.resultReady()
        guard case .failed = model.phase else { return XCTFail("never offered in another field, got \(model.phase)") }
        XCTAssertTrue(host.inserted.isEmpty)
        h.session.stop()
    }

    /// Off-phone reproduction of the reported flow with real clocks: Control start, keyboard adopts, Finish in the
    /// Live Activity, then processing that outlasts the keyboard's freshness window (a cold first model load). The
    /// session heartbeat must keep the keyboard waiting until the answer is offered.
    func testColdStartProcessingLongerThanTheFreshnessWindowStillReachesTheKeyboard() async throws {
        let delay = KeyboardModel.sessionFreshness + 1.5
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: UInt64(delay * 1_000_000_000)) })
        let (controller, _) = makeController(h)
        try await controller.start()
        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: h.store)
        XCTAssertEqual(model.phase, .talking)
        h.audio.samples = speech
        h.session.finishDictation()
        model.sessionChanged()
        XCTAssertEqual(model.phase, .processing)
        await waitUntil({
            if case .failed = model.phase { return true }
            if h.store.pending != nil { model.resultReady() }
            return model.phase == .confirm
        }, timeout: delay + 5)
        XCTAssertEqual(model.phase, .confirm, "the keyboard gave up while the app was still working: \(h.store.keyboardLog)")
        h.session.stop()
    }

    /// Processing holds background time from Finish until the answer is delivered, so a suspension in the
    /// background (where a cold start lives) cannot strand the request between the two.
    func testProcessingHoldsBackgroundTimeUntilTheAnswerIsDelivered() async throws {
        let ledger = BackgroundLedger()
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 200_000_000) }, background: ledger.activity)
        let (controller, _) = makeController(h)
        try await controller.start()
        let req = try XCTUnwrap(h.store.request)
        XCTAssertTrue(ledger.begun.isEmpty, "recording keeps the app alive through the microphone; no assertion yet")
        h.audio.samples = speech
        h.session.finishDictation()
        XCTAssertEqual(ledger.begun.count, 1)
        XCTAssertTrue(ledger.ended.isEmpty, "held while processing")
        await waitUntil { !ledger.ended.isEmpty }
        XCTAssertEqual(h.store.pending?.request, req.id, "released only after the answer was handed over")
        XCTAssertEqual(ledger.ended, [UIBackgroundTaskIdentifier(rawValue: 1)])
        h.session.stop()
    }

    /// When iOS runs out of background time the assertion is ended once, and not again when processing finishes.
    func testExpiredBackgroundTimeIsEndedOnce() async throws {
        let ledger = BackgroundLedger()
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 200_000_000) }, background: ledger.activity)
        let (controller, _) = makeController(h)
        try await controller.start()
        h.audio.samples = speech
        h.session.finishDictation()
        ledger.expire?()
        XCTAssertEqual(ledger.ended.count, 1)
        await waitUntil { h.session.state != .processing }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(ledger.ended.count, 1, "ended twice")
        h.session.stop()
    }

    /// The hold also ends when the session stops mid-processing and when processing fails.
    func testBackgroundTimeEndsOnStopAndOnFailure() async throws {
        let ledger = BackgroundLedger()
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 200_000_000) }, background: ledger.activity)
        let (controller, _) = makeController(h)
        try await controller.start()
        h.audio.samples = speech
        h.session.finishDictation()
        h.session.stop()
        await waitUntil { ledger.ended.count == 1 }
        XCTAssertEqual(ledger.ended, [UIBackgroundTaskIdentifier(rawValue: 1)], "stopped mid-processing")

        try await controller.start()
        h.audio.samples = [Float](repeating: 0.1, count: 100)   // too short: "Nothing heard"
        h.session.finishDictation()
        await waitUntil { ledger.ended.count == 2 }
        XCTAssertEqual(ledger.ended.last, UIBackgroundTaskIdentifier(rawValue: 2), "failed")
        h.session.stop()
    }

    // MARK: Live Activity presentation

    func testLiveActivityPresentationWithFlagOffMatchesOriginalDesign() {
        let future = Date().addingTimeInterval(60)
        let dictating = ListeningActivityAttributes.ContentState(expiresAt: nil, dictating: true, speechReadiness: .ready)
        let processing = ListeningActivityAttributes.ContentState(expiresAt: future, dictating: false, processing: true, speechReadiness: .ready)
        let listening = ListeningActivityAttributes.ContentState(expiresAt: future, dictating: false, speechReadiness: .ready)
        let failed = ListeningActivityAttributes.ContentState(expiresAt: nil, dictating: false, failure: "Microphone access is off.", speechReadiness: .unavailable)

        for (state, detail, compact) in [(dictating, ListeningActivityPresentation.Detail.recording, "mic.fill"),
                                         (processing, .listening, "waveform"),
                                         (listening, .listening, "waveform")] {
            let p = ListeningActivityPresentation(state: state, coldStart: false)
            XCTAssertEqual(p.title, "Murmur is ready")
            XCTAssertEqual(p.symbol, "waveform")
            XCTAssertEqual(p.compactSymbol, compact)
            XCTAssertEqual(p.action, .stop, "flag off: the activity always shows Stop, never Finish")
            XCTAssertEqual(p.detail, detail)
        }
        // A failure notice only ever comes from a Control tap, which now also explains a tap with the switch off.
        let off = ListeningActivityPresentation(state: failed, coldStart: false)
        XCTAssertEqual(off.title, "Murmur couldn't record")
        XCTAssertEqual(off.action, .none)
        XCTAssertEqual(off.detail, .failure("Microphone access is off."))

        let onDictating = ListeningActivityPresentation(state: dictating, coldStart: true)
        XCTAssertEqual(onDictating.title, "Murmur is recording")
        XCTAssertEqual(onDictating.symbol, "mic.fill")
        XCTAssertEqual(onDictating.action, .finish)
        XCTAssertEqual(onDictating.detail, .recording)
        let onProcessing = ListeningActivityPresentation(state: processing, coldStart: true)
        XCTAssertEqual(onProcessing.title, "Murmur is writing it down")
        XCTAssertEqual(onProcessing.compactSymbol, "ellipsis")
        XCTAssertEqual(onProcessing.action, .none, "no action while processing: a second tap must never reach Stop")
        XCTAssertEqual(onProcessing.detail, .processing)
        let onPausedProcessing = ListeningActivityPresentation(state: .init(expiresAt: nil, dictating: false, processing: true, paused: true), coldStart: true)
        XCTAssertEqual(onPausedProcessing.action, .none, "still no action while a paused dictation is processing")
        let onPausedRecording = ListeningActivityPresentation(state: .init(expiresAt: nil, dictating: true, paused: true), coldStart: true)
        XCTAssertEqual(onPausedRecording.action, .stop, "Stop stays available while a recording is paused")
        let onFailed = ListeningActivityPresentation(state: failed, coldStart: true)
        XCTAssertEqual(onFailed.title, "Murmur couldn't record")
        XCTAssertEqual(onFailed.symbol, "exclamationmark.triangle")
        XCTAssertEqual(onFailed.action, .none)
        XCTAssertEqual(onFailed.detail, .failure("Microphone access is off."))
        XCTAssertFalse(FinishDictationIntent.isDiscoverable, "the prototype Finish intent is hidden from Shortcuts")
    }

    // MARK: Control toggle: on starts, off finishes and delivers

    /// The control is a stateful toggle: on starts a recording (Live Activity up before the microphone and before
    /// returning), off finishes it, the activity stays up through processing with no action, and the text is delivered.
    func testControlToggleStartsAndFinishesWithItsTextDelivered() async throws {
        let h = makeSession(root: tempDir())
        let (controller, messages) = makeController(h)
        try await controller.setRecording(true)
        XCTAssertEqual(h.session.state, .dictating)
        let req = try XCTUnwrap(h.store.request)
        XCTAssertNil(req.field)
        XCTAssertEqual(h.live.active?.dictating, true, "the Live Activity is up before perform() returns")
        h.audio.samples = speech
        try await controller.setRecording(false)
        XCTAssertEqual(h.session.state, .processing, "off finishes the recording and starts processing")
        XCTAssertEqual(h.live.active?.processing, true, "the activity stays up through processing")
        let p = ListeningActivityPresentation(state: try XCTUnwrap(h.live.active), coldStart: true)
        XCTAssertEqual(p.action, .none, "no Stop where Finish was while processing")
        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.store.pending?.request, req.id)
        XCTAssertEqual(h.store.pending?.cleaned, "Cold start.")
        XCTAssertNil(h.store.pending?.failure)
        XCTAssertTrue(messages.failures.isEmpty)
        XCTAssertEqual(h.session.state, .listening, "stay ready stays on")
        h.session.stop()
    }

    /// Double and repeated taps never lose the dictation: the off tap finishes it once, and taps while processing
    /// leave it to deliver.
    func testRepeatedOffTapsNeverLoseTheDictation() async throws {
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 150_000_000) })
        let (controller, _) = makeController(h)
        try await controller.setRecording(true)
        let req = try XCTUnwrap(h.store.request)
        h.audio.samples = speech
        try await controller.setRecording(false)
        XCTAssertEqual(h.session.state, .processing)
        try await controller.setRecording(false)   // a third tap while processing
        try await controller.setRecording(false)
        XCTAssertEqual(h.session.state, .processing, "taps while processing must not abort it")
        await waitUntilDelivery(h, req)
        XCTAssertEqual(h.store.pending?.cleaned, "Cold start.")
        XCTAssertNil(h.store.pending?.failure, "the dictation was lost to a repeated tap")
        XCTAssertEqual(h.store.history.filter { $0.request == req.id }.count, 1, "delivered exactly once")
        h.session.stop()
    }

    /// A recording started from anywhere else (Home, the keyboard) puts the control on; an on tap while it records
    /// leaves it alone, and the off tap finishes and delivers it.
    func testToggleOnWhileAlreadyRecordingStaysOnAndLeavesTheRecordingAlone() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        await h.session.beginDictation(source: .app)
        XCTAssertEqual(h.session.state, .dictating)
        let (controller, messages) = makeController(h)
        try await controller.setRecording(true)
        XCTAssertEqual(h.session.state, .dictating, "an on tap must not restart or disturb a running recording")
        XCTAssertTrue(messages.failures.isEmpty)
        h.audio.samples = speech
        try await controller.setRecording(false)
        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.session.lastResult?.cleaned, "Cold start.", "an app dictation delivers to the clipboard as usual")
        XCTAssertNil(h.session.lastError)
        h.session.stop()
    }

    func testToggleOnWhileProcessingIsRefusedWithoutDisturbingTheDelivery() async throws {
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 150_000_000) })
        let (controller, _) = makeController(h)
        try await controller.setRecording(true)
        let req = try XCTUnwrap(h.store.request)
        h.audio.samples = speech
        h.session.finishDictation()
        await assertThrows(.alreadyRecording) { try await controller.setRecording(true) }
        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.store.pending?.request, req.id)
        XCTAssertEqual(h.store.pending?.cleaned, "Cold start.")
        h.session.stop()
    }

    // MARK: The stop path never returns with audio active and no Live Activity

    /// A keyboard-started recording in the listening window has no Live Activity (the previous one ended on
    /// delivery). The toggle's off tap must put one up before returning: an `AudioRecordingIntent` that returns
    /// with an active audio session and no Live Activity ends the app.
    func testToggleOffKeepsALiveActivityUpWhenTheRecordingHadNone() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        h.live.end()
        let req = UUID()
        h.store.request = KeyboardRequest(id: req, field: UUID())
        await h.session.beginDictation(source: .keyboard)
        XCTAssertEqual(h.session.state, .dictating)
        XCTAssertNil(h.live.active)
        h.audio.samples = speech
        let (controller, _) = makeController(h)
        try await controller.setRecording(false)
        XCTAssertNotNil(h.live.active, "the activity is up before the intent returns")
        XCTAssertEqual(h.session.state, .processing)
        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.store.pending?.request, req)
        h.session.stop()
    }

    /// A stale off tap (the recording ended just before the tap landed) leaves listening alone and still makes
    /// sure an activity is on screen before returning.
    func testToggleOffWhileListeningEnsuresAnActivityBeforeReturning() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        h.live.end()
        let (controller, _) = makeController(h)
        try await controller.setRecording(false)
        XCTAssertEqual(h.session.state, .listening, "a stale off tap does not stop listening")
        XCTAssertNotNil(h.live.active)
        h.session.stop()
    }

    /// When iOS refuses an activity the off tap still finishes the recording; the intent throws instead of returning
    /// normally, because a thrown error skips the check, and the text is delivered.
    func testToggleOffWhenIOSRefusesAnActivityStillFinishesAndDelivers() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        h.live.end()
        let req = UUID()
        h.store.request = KeyboardRequest(id: req, field: UUID())
        await h.session.beginDictation(source: .keyboard)
        h.live.refuse = true
        h.audio.samples = speech
        let (controller, _) = makeController(h)
        await assertThrows(.liveActivityHidden) { try await controller.setRecording(false) }
        XCTAssertNotEqual(h.session.state, .dictating, "the tap meant stop")
        await waitUntil { h.session.state == .listening }
        XCTAssertEqual(h.store.pending?.request, req)
        XCTAssertEqual(h.store.pending?.cleaned, "Cold start.")
    }

    /// With nothing recording, a refused activity stops listening so the audio session is off before returning.
    func testToggleOffWhileListeningStopsListeningWhenNoActivityCanBeShown() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        h.live.end()
        h.live.refuse = true
        let (controller, _) = makeController(h)
        try await controller.setRecording(false)
        XCTAssertEqual(h.session.state, .off)
        XCTAssertFalse(h.audio.started)
    }

    /// A recording keeps processing while an activity is refused: the throw keeps the app alive and the text delivers.
    func testToggleOffDuringProcessingWhenActivityIsRefusedStillDelivers() async throws {
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 150_000_000) })
        let (controller, _) = makeController(h)
        try await controller.setRecording(true)
        let req = try XCTUnwrap(h.store.request)
        h.audio.samples = speech
        h.session.finishDictation()
        h.live.refuse = true
        await assertThrows(.liveActivityHidden) { try await controller.setRecording(false) }
        XCTAssertEqual(h.session.state, .processing)
        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.store.pending?.request, req.id)
        XCTAssertEqual(h.store.pending?.cleaned, "Cold start.")
        h.session.stop()
    }

    // MARK: Stop (Live Activity) finishes and delivers first, then stops

    func testStopDuringRecordingFinishesAndDeliversThenStops() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        try await controller.setRecording(true)
        let req = try XCTUnwrap(h.store.request)
        h.audio.samples = speech
        h.session.stopStayingReady()
        XCTAssertEqual(h.session.state, .processing, "Stop finishes the recording instead of discarding it")
        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.store.pending?.request, req.id)
        XCTAssertEqual(h.store.pending?.cleaned, "Cold start.")
        XCTAssertNil(h.store.pending?.failure)
        XCTAssertEqual(h.session.state, .off, "and then the session stops")
    }

    func testStopDuringProcessingWaitsForTheDeliveryThenStops() async throws {
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 150_000_000) })
        let (controller, _) = makeController(h)
        try await controller.setRecording(true)
        let req = try XCTUnwrap(h.store.request)
        h.audio.samples = speech
        h.session.finishDictation()
        h.session.stopStayingReady()
        XCTAssertEqual(h.session.state, .processing)
        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.store.pending?.request, req.id)
        XCTAssertEqual(h.store.pending?.cleaned, "Cold start.")
        XCTAssertNil(h.store.pending?.failure, "Stop during processing aborted the dictation")
        XCTAssertEqual(h.session.state, .off)
    }

    func testStopWhileIdleStillStopsAtOnce() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        h.session.stopStayingReady()
        XCTAssertEqual(h.session.state, .off)
        XCTAssertFalse(h.audio.started)
    }

    // MARK: The control's value and reloads

    func testControlIsOnOnlyWhileAHeartbeatFreshRecordingIsRunning() {
        var s = SessionState(); s.dictating = true; s.updatedAt = Date()
        XCTAssertTrue(ColdStartFeature.isRecording(s))
        XCTAssertFalse(ColdStartFeature.isRecording(s, now: Date().addingTimeInterval(ColdStartFeature.heartbeatFreshness + 1)), "a stale heartbeat is not believed")
        s.updatedAt = nil
        XCTAssertFalse(ColdStartFeature.isRecording(s), "no heartbeat, not believed")
        s = SessionState(); s.listening = true; s.updatedAt = Date()
        XCTAssertFalse(ColdStartFeature.isRecording(s), "idle listening is off")
    }

    func testControlReloadsWhenRecordingStartsAndEndsAndNotOnIdleTicks() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let audio = FakeSessionAudio()
        var reloads: [Bool] = []
        let session = ListeningSession(store: store, archive: RecordingArchive(directory: root.appendingPathComponent("audio")),
                                       copy: { _ in }, pipeline: { ColdPipeline() }, audio: audio, defaults: defaults,
                                       live: RecordingLiveActivity(), coldStartEnabled: { true },
                                       reloadControl: { reloads.append(store.session.dictating) })
        addTeardownBlock { @MainActor in session.stop() }
        let controller = ColdStartController(dependencies: .init(
            enabled: { true }, micPermission: { .granted }, speechModelState: { .ready }, liveActivitiesEnabled: { true },
            begin: { try await session.beginColdStart() }, showFailure: { await session.showFailureNotice($0) },
            noteError: { session.noteError($0) }, state: { session.state },
            finishRecording: { try await session.finishControlRecording() }))
        try await controller.setRecording(true)
        XCTAssertEqual(reloads, [true], "the control turns on when recording starts")
        audio.samples = speech
        try await controller.setRecording(false)
        XCTAssertEqual(reloads, [true, false], "and off when the recording ends")
        await waitUntil { session.state != .processing }
        session.tick(now: Date().addingTimeInterval(1))
        XCTAssertEqual(reloads, [true, false], "idle ticks and settling do not reload the control")
        // A keyboard recording turns it on and cancelling turns it off too.
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        XCTAssertEqual(reloads, [true, false, true])
        session.cancelDictation()
        XCTAssertEqual(reloads, [true, false, true, false])
        session.stop()
    }

    func testToggleIntentCarriesTheNewValue() {
        XCTAssertTrue(ColdStartToggleIntent(value: true).value)
        XCTAssertFalse(ColdStartToggleIntent(value: false).value)
        XCTAssertFalse(ColdStartToggleIntent.openAppWhenRun)
    }

    // MARK: Cancel of a cold start (the iOS check right after perform() returns)

    /// A Control start that opened the session ends with its canceled recording: audio off and no activity, so an
    /// active audio session can never outlive the start intent without its Live Activity.
    func testCancelOfAColdStartThatStartedTheSessionStopsIt() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        try await controller.setRecording(true)
        XCTAssertEqual(h.session.state, .dictating)
        h.session.cancelDictation()
        XCTAssertEqual(h.session.state, .off)
        XCTAssertFalse(h.audio.started)
        XCTAssertNil(h.live.active)
    }

    func testCancelOfAColdStartOnAReadySessionLeavesItListening() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        let (controller, _) = makeController(h)
        try await controller.setRecording(true)
        h.session.cancelDictation()
        XCTAssertEqual(h.session.state, .listening, "the user's own session stays ready")
        XCTAssertEqual(h.live.active?.dictating, false, "the activity stays up, showing Ready, rather than ending with the audio on")
        XCTAssertEqual(h.live.ends, 0)
        h.session.stop()
    }

    // MARK: The keyboard's trace for a recording it did not adopt

    /// A fieldless request that is present and not adopted now always says why in the keyboard trace: flag off,
    /// stale heartbeat, or a keyboard busy with another request.
    func testKeyboardLogsWhyAFieldlessRecordingWasNotAdopted() async throws {
        do {
            let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 300_000_000) })
            let (controller, _) = makeController(h)
            try await controller.start()
            h.audio.samples = speech
            h.session.finishDictation()
            XCTAssertEqual(h.session.state, .processing)
            let model = KeyboardModel(coldStartEnabled: { false })
            model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: h.store)
            XCTAssertEqual(model.phase, .keys)
            XCTAssertTrue(h.store.keyboardLog.contains("not adopted "), h.store.keyboardLog)
            XCTAssertTrue(h.store.keyboardLog.contains("Control Center recording is off"), h.store.keyboardLog)
            h.session.stop()
        }
        do {
            let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 300_000_000) })
            let (controller, _) = makeController(h)
            try await controller.start()
            let req = try XCTUnwrap(h.store.request)
            h.audio.samples = speech
            h.session.finishDictation()
            var s = h.store.session
            s.updatedAt = Date().addingTimeInterval(-30)
            h.store.session = s
            let model = KeyboardModel(coldStartEnabled: { true })
            model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: h.store)
            XCTAssertEqual(model.phase, .keys)
            XCTAssertTrue(h.store.keyboardLog.contains("not adopted \(KeyboardModel.short(req.id)): session heartbeat stale"), h.store.keyboardLog)
            h.session.stop()
        }
    }

    /// A Control recording that starts while the keyboard is still showing an earlier dictation's confirm panel is
    /// adopted the moment Insert returns the keyboard to idle.
    func testKeyboardAdoptsANewControlRecordingAfterFinishingAnEarlierOne() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        try await controller.start()
        let first = try XCTUnwrap(h.store.request)
        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: h.store)
        XCTAssertEqual(model.phase, .talking)
        h.audio.samples = speech
        h.session.finishDictation()
        await waitUntil { h.store.pending?.request == first.id }
        model.resultReady()
        XCTAssertEqual(model.phase, .confirm)
        try await controller.start()   // a second Control recording while the confirm panel is up
        let second = try XCTUnwrap(h.store.request)
        XCTAssertNotEqual(second.id, first.id)
        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Cold start."])
        XCTAssertEqual(model.phase, .talking, "\(h.store.keyboardLog)")
        XCTAssertEqual(h.store.request?.id, second.id)
        XCTAssertEqual(h.store.request?.adopted, true)
        h.session.stop()
    }

    // MARK: No path returns to iOS with audio active and no Live Activity

    /// iOS checks right after `perform()` returns: audio active with no Live Activity ends the app.
    private func assertSafeForIOS(_ h: Harness, for seconds: TimeInterval = 0.15, _ what: String, file: StaticString = #filePath, line: UInt = #line) async {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if h.audio.started, h.live.active == nil { XCTFail("\(what): audio active with no Live Activity (session \(h.session.state))", file: file, line: line); return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        } while Date() < end
    }

    /// The control can show off during a keyboard recording (its value was read during a heartbeat gap). That recording
    /// may have no Live Activity, so an on tap must put one up before returning.
    func testToggleOnDuringARecordingWithNoLiveActivityPutsOneUp() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        h.live.end()
        h.store.request = KeyboardRequest(id: UUID(), field: UUID())
        await h.session.beginDictation(source: .keyboard)
        XCTAssertNil(h.live.active)
        let (controller, _) = makeController(h)
        try await controller.setRecording(true)
        await assertSafeForIOS(h, "on while recording")
        XCTAssertEqual(h.session.state, .dictating)
        XCTAssertEqual(h.live.active?.dictating, true)
    }

    func testToggleOnDuringARecordingThrowsWhenIOSRefusesAnActivity() async throws {
        let h = makeSession(root: tempDir())
        try await h.session.start()
        h.live.end()
        await h.session.beginDictation(source: .app)
        h.live.refuse = true
        let (controller, _) = makeController(h)
        await assertThrows(.liveActivityHidden) { try await controller.setRecording(true) }
        XCTAssertEqual(h.session.state, .dictating, "the recording carries on")
    }

    /// On then off within a third of a second: "Nothing heard" comes back at once, while iOS is still checking the taps.
    func testAQuickDoubleTapKeepsTheLiveActivityUntilIOSHasChecked() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        try await controller.setRecording(true)
        h.audio.samples = [Float](repeating: 0, count: 100)
        try await controller.setRecording(false)
        await assertSafeForIOS(h, "quick double tap")
        await waitUntil { h.session.state == .listening }
        XCTAssertEqual(h.session.lastError, "Nothing heard. Try again.")
        await waitUntil { h.live.failures == ["Nothing heard. Try again."] }
        XCTAssertEqual(h.live.failures, ["Nothing heard. Try again."], "the failure notice still comes, after the check")
    }

    /// The text is delivered while an off tap is still waiting for the Live Activity.
    func testOffTapWhileTheTextIsBeingDeliveredKeepsTheLiveActivity() async throws {
        let h = makeSession(root: tempDir(), pipeline: { ColdSlowPipeline(delay: 1_000_000) })
        let (controller, _) = makeController(h)
        try await controller.setRecording(true)
        let req = try XCTUnwrap(h.store.request)
        h.audio.samples = speech
        h.session.finishDictation()
        try await controller.setRecording(false)
        await assertSafeForIOS(h, "off while delivering")
        await waitUntil { h.session.state == .listening }
        XCTAssertEqual(h.store.pending?.request, req.id)
        await waitUntil { h.live.active == nil }
        XCTAssertNil(h.live.active, "and the activity still goes once iOS has checked")
    }

    // MARK: The control's value after a heartbeat gap

    /// While the app was blocked the control may have been read as off: the first tick after the gap reloads it.
    func testControlReloadsAfterAHeartbeatGapWhileRecording() async throws {
        let root = tempDir(), store = SharedStore(dir: root.appendingPathComponent("shared"))
        var reloads = 0
        let session = ListeningSession(store: store, archive: RecordingArchive(directory: root.appendingPathComponent("audio")),
                                       copy: { _ in }, pipeline: { ColdPipeline() }, audio: FakeSessionAudio(),
                                       defaults: UserDefaults(suiteName: UUID().uuidString)!, live: RecordingLiveActivity(),
                                       coldStartEnabled: { true }, reloadControl: { reloads += 1 })
        addTeardownBlock { @MainActor in session.stop() }
        await session.beginDictation(source: .app)
        XCTAssertEqual(reloads, 1)
        let now = Date()
        session.tick(now: now)
        session.tick(now: now.addingTimeInterval(1))
        XCTAssertEqual(reloads, 1)
        session.tick(now: now.addingTimeInterval(8))
        XCTAssertEqual(reloads, 2, "a control read as off during the gap is put right")
    }

    // MARK: A keyboard that missed the start note

    /// The keyboard stays on screen under Control Center, so it never reappears; if the one state note is lost, the
    /// waveform notes (ten a second while recording) still bring the recording in.
    func testAVisibleKeyboardThatMissedTheStartNoteAdoptsOnTheNextLevel() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())   // the model holds it weakly
        defer { withExtendedLifetime(host) {} }
        model.attach(host: host, store: h.store)
        try await controller.setRecording(true)   // no sessionChanged(): the note never arrived
        h.session.micLevel(0.4)
        model.levelChanged()
        XCTAssertEqual(model.phase, .talking, h.store.keyboardLog)
        XCTAssertTrue(h.store.keyboardLog.contains("adopted "), h.store.keyboardLog)
        XCTAssertEqual(h.store.request?.adopted, true)
    }

    /// The record button during a Control recording shows that recording with Finish and Cancel, not "already recording".
    func testTheRecordButtonShowsARunningControlRecordingInsteadOfRefusing() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: h.store)
        try await controller.setRecording(true)
        let id = try XCTUnwrap(h.store.request?.id)
        model.micTapped()
        XCTAssertEqual(model.phase, .talking, h.store.keyboardLog)
        XCTAssertEqual(h.store.request?.id, id, "no second request")
        h.audio.samples = speech
        model.finishTapped()
        h.session.keyboardCommand(finish: true)
        await waitUntil { h.store.pending?.request == id }
        model.resultReady()
        XCTAssertEqual(model.phase, .confirm)
        XCTAssertTrue(host.inserted.isEmpty, "never inserted without asking")
    }

    /// Cancel on Home during a recording a keyboard is showing: the keyboard says so instead of "Murmur stopped".
    func testCancelOnHomeTellsTheKeyboardShowingTheRecording() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())   // the model holds it weakly
        defer { withExtendedLifetime(host) {} }
        model.attach(host: host, store: h.store)
        try await controller.setRecording(true)
        model.sessionChanged()
        XCTAssertEqual(model.phase, .talking)
        h.session.cancelDictation()
        model.sessionChanged()
        model.resultReady()
        XCTAssertEqual(model.phase, .failed("Recording canceled."), h.store.keyboardLog)
        await h.session.recoveryScanned()
        XCTAssertTrue(h.session.recoverable.isEmpty)
    }

    /// The confirm panel's text was replaced by a newer Control recording's: Insert must not type the wrong one, and
    /// the newer one is offered next.
    func testInsertAfterANewerRecordingReplacedTheTextOffersTheNewerOne() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        try await controller.start()
        model.attach(host: host, store: h.store)
        for _ in 0..<2 {
            h.audio.samples = speech
            let id = try XCTUnwrap(h.store.request?.id)
            h.session.finishDictation()
            await waitUntil { h.store.pending?.request == id && h.session.state == .listening }
            model.resultReady()
            XCTAssertEqual(model.phase, .confirm)
            if h.store.history.count < 2 { try await controller.start() }
        }
        model.confirmInsert()
        XCTAssertTrue(host.inserted.isEmpty, "the first text is gone from the panel; nothing is typed unasked")
        XCTAssertEqual(model.phase, .confirm, "the newer one asks: \(h.store.keyboardLog)")
        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Cold start."])
    }

    private func waitUntilDelivery(_ h: Harness, _ req: KeyboardRequest, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil { h.session.state != .processing }
        XCTAssertEqual(h.store.pending?.request, req.id, file: file, line: line)
    }
}
