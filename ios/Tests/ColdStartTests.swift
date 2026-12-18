import AVFAudio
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
@MainActor
final class RecordingLiveActivity: LiveActivityDriving {
    private(set) var begins: [ListeningActivityAttributes.ContentState] = []
    private(set) var updates: [ListeningActivityAttributes.ContentState] = []
    private(set) var failures: [String] = []
    private(set) var ends = 0
    var last: ListeningActivityAttributes.ContentState? { updates.last ?? begins.last }

    func begin(_ s: ListeningActivityAttributes.ContentState) { begins.append(s) }
    func update(_ s: ListeningActivityAttributes.ContentState) { updates.append(s) }
    func fail(_ message: String) { failures.append(message) }
    func end() { ends += 1 }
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
                             archive: RecordingArchive? = nil) -> Harness {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = archive ?? RecordingArchive(directory: root.appendingPathComponent("audio"))
        let live = RecordingLiveActivity()
        let fake = fakeAudio ?? FakeSessionAudio()
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: pipeline,
                                       audio: audio ?? fake, defaults: defaults, live: live)
        return Harness(session: session, store: store, archive: archive, audio: fake, live: live, defaults: defaults)
    }

    private func makeController(_ h: Harness,
                                enabled: Bool = true,
                                permission: AVAudioApplication.recordPermission = .granted,
                                modelReady: Bool = true,
                                activitiesEnabled: Bool = true) -> (ColdStartController, Messages) {
        let messages = Messages()
        let controller = ColdStartController(dependencies: .init(
            enabled: { enabled },
            micPermission: { permission },
            speechModelReady: { modelReady },
            liveActivitiesEnabled: { activitiesEnabled },
            begin: { try await h.session.beginColdStart() },
            showFailure: { messages.failures.append($0) },
            noteError: { h.session.noteError($0); messages.notes.append($0) }
        ))
        return (controller, messages)
    }

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 5) async {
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

    func testDisabledFlagFailsVisiblyWithoutStartingCapture() async {
        let h = makeSession(root: tempDir())
        let (controller, messages) = makeController(h, enabled: false)
        await assertThrows(.disabled) { try await controller.start() }
        XCTAssertEqual(h.session.state, .off)
        XCTAssertFalse(h.audio.started)
        XCTAssertTrue(h.live.begins.isEmpty)
        XCTAssertTrue(messages.failures.isEmpty, "a disabled control does not pop a failure notice")
        XCTAssertEqual(ColdStartError.disabled.message, "Turn on Control Center recording in Murmur Settings.")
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
            let (controller, messages) = makeController(h, modelReady: false)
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

    func testAudioStartFailureIsReportedAndShown() async {
        let root = tempDir()
        let h = makeSession(root: root, audio: FailingAudio())
        let (controller, messages) = makeController(h)
        await assertThrows(.startFailed("Microphone access is off. Turn it on in Settings.")) { try await controller.start() }
        XCTAssertEqual(h.session.state, .off)
        XCTAssertEqual(messages.failures, ["Microphone access is off. Turn it on in Settings."])
        XCTAssertEqual(messages.notes, ["Microphone access is off. Turn it on in Settings."])
        XCTAssertNil(h.store.request)
        XCTAssertTrue(h.live.begins.isEmpty, "no activity was started for a capture that never began")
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

    // MARK: Keyboard adoption

    func testKeyboardAdoptsARecordingStartedFromTheControl() async throws {
        let h = makeSession(root: tempDir())
        let (controller, _) = makeController(h)
        try await controller.start()
        let req = try XCTUnwrap(h.store.request)

        let model = KeyboardModel()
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

        let model = KeyboardModel()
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

        let model = KeyboardModel()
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

        let model = KeyboardModel()
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: h.store)
        guard case .failed = model.phase else { return XCTFail("expected failure panel, got \(model.phase)") }
        XCTAssertNil(h.store.pending)
        XCTAssertNil(h.store.request)
        h.session.stop()
    }
}
