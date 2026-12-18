import XCTest
@testable import Murmur

private struct FixedPipeline: DictationPipeline {
    var cleaned = "Test."
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        DictationResult(raw: "test", cleaned: cleaned, style: style)
    }
}

private struct SlowPipeline: DictationPipeline {
    var delay: UInt64 = 0
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        return DictationResult(raw: "test", cleaned: "Test.", style: style)
    }
}

private struct BrokenPipeline: DictationPipeline {
    struct Boom: Error {}
    func run(samples: [Float], style: Style) async throws -> DictationResult { throw Boom() }
}

/// Fake capture for entering the live recording state without hardware audio.
@MainActor
final class FakeSessionAudio: SessionAudio {
    var onWriteFailure: (@Sendable () -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?
    var onLimit: (@Sendable () -> Void)?
    var onConfigChange: (@Sendable () -> Void)?
    var samples: [Float] = []
    private(set) var started = false
    private(set) var capturing = false

    func start() async throws { started = true }
    func restart() throws {}
    func stop() { started = false; capturing = false }
    func beginCapture(file: FileHandle) { capturing = true }
    func endCapture() -> (samples: [Float], writeFailed: Bool) {
        capturing = false
        let s = samples; samples = []
        return (s, false)
    }
}

@MainActor
final class DeliveryReliabilityTests: XCTestCase {
    private let speech = [Float](repeating: 0.1, count: 8_000)

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func session(store: SharedStore, archive: RecordingArchive, audio: FakeSessionAudio, defaults: UserDefaults) -> ListeningSession {
        ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { FixedPipeline() }, audio: audio, defaults: defaults)
    }

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// Regression: with Keep listening = Off, a keyboard dictation that reached the live recording state and finished
    /// must deliver its text; ending the session after success must not tell the keyboard "Listening stopped.".
    func testOffEndsLiveKeyboardDictationWithoutOverwritingTheDeliveredResult() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.off.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio()
        audio.samples = speech
        let req = UUID()
        store.request = KeyboardRequest(id: req, field: UUID())
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)

        await session.beginDictation(source: .keyboard)
        XCTAssertEqual(session.state, .dictating)
        XCTAssertEqual(store.session.request, req)

        session.finishDictation()
        XCTAssertEqual(session.state, .processing)
        await waitUntil { session.state != .processing }

        XCTAssertEqual(session.state, .off)
        XCTAssertNil(session.lastError)
        XCTAssertEqual(store.pending?.request, req)
        XCTAssertEqual(store.pending?.cleaned, "Test.")
        XCTAssertNil(store.pending?.failure)
        XCTAssertEqual(store.history.first?.cleaned, "Test.")
    }

    /// Keep listening on: the session stays listening and still delivers the text with its request ID.
    func testOnEndsLiveKeyboardDictationInListeningStateWithDeliveredResult() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio()
        audio.samples = speech
        let req = UUID()
        store.request = KeyboardRequest(id: req, field: UUID())
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)

        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }

        XCTAssertEqual(session.state, .listening)
        XCTAssertEqual(store.pending?.request, req)
        XCTAssertEqual(store.pending?.cleaned, "Test.")
        XCTAssertNil(store.pending?.failure)
        XCTAssertNil(store.session.request)
        session.stop()
    }

    /// Aborting a live keyboard dictation still tells that request the session stopped.
    func testStopDuringLiveKeyboardDictationReportsListeningStopped() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio()
        let req = UUID()
        store.request = KeyboardRequest(id: req, field: UUID())
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)

        await session.beginDictation(source: .keyboard)
        XCTAssertEqual(session.state, .dictating)
        session.stop()

        XCTAssertEqual(session.state, .off)
        XCTAssertEqual(store.pending?.request, req)
        XCTAssertEqual(store.pending?.failure, "Listening stopped.")
    }

    /// A delivered keyboard result keeps its recording until the matching request/result acknowledgement arrives.
    func testKeyboardRecordingIsReleasedOnlyByMatchingAcknowledgement() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio()
        audio.samples = speech
        let req = UUID()
        store.request = KeyboardRequest(id: req, field: UUID())
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)

        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }

        let recording = try XCTUnwrap(store.pending?.id)
        XCTAssertEqual(try archive.recordings(), [recording])
        let record = try XCTUnwrap(store.readDeliveryRecord(recording: recording))
        XCTAssertEqual(record, DeliveryAck(request: req, result: recording))

        // An acknowledgement for another request, or naming another result, releases nothing.
        store.writeAck(DeliveryAck(request: UUID(), result: recording))
        session.acknowledgeDeliveries()
        XCTAssertEqual(try archive.recordings(), [recording])
        store.writeAck(DeliveryAck(request: req, result: UUID()))
        session.acknowledgeDeliveries()
        XCTAssertEqual(try archive.recordings(), [recording])

        store.writeAck(DeliveryAck(request: req, result: recording))
        session.acknowledgeDeliveries()
        XCTAssertEqual(try archive.recordings(), [])
        XCTAssertNil(store.readDeliveryRecord(recording: recording))
        session.stop()
    }

    /// Finish and cancel commands act only when they name the request the session is recording for the keyboard.
    func testKeyboardCommandIsBoundToItsRequestID() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio()
        audio.samples = speech
        let req = UUID()
        store.request = KeyboardRequest(id: req, field: UUID())
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)

        await session.beginDictation(source: .keyboard)
        store.command = KeyboardCommand(request: UUID(), finish: true)
        session.keyboardCommand(finish: true)
        XCTAssertEqual(session.state, .dictating)

        store.command = KeyboardCommand(request: req, finish: false)
        session.keyboardCommand(finish: true)
        XCTAssertEqual(session.state, .dictating)

        store.command = KeyboardCommand(request: req, finish: true)
        session.keyboardCommand(finish: true)
        XCTAssertEqual(session.state, .processing)
        await waitUntil { session.state != .processing }
        XCTAssertEqual(session.state, .listening)
        XCTAssertEqual(store.pending?.cleaned, "Test.")
        XCTAssertEqual(store.pending?.request, req)
        session.stop()
    }

    /// Unclaimed pending text and its keyboard recovery copy both expire after the bounded window.
    func testUnclaimedPendingTextAndRecoveryCopyExpireTogether() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio()
        audio.samples = speech
        let req = UUID()
        store.request = KeyboardRequest(id: req, field: UUID())
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)

        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        let recording = try XCTUnwrap(store.pending?.id)
        XCTAssertEqual(try archive.recordings(), [recording])

        session.expirePending(now: Date().addingTimeInterval(DeliveryContract.pendingLifetime + 1))
        XCTAssertNil(store.pending)
        XCTAssertNil(store.request)
        XCTAssertEqual(try archive.recordings(), [])
        XCTAssertNil(store.readDeliveryRecord(recording: recording))
        session.stop()
    }

    private func addRecording(_ archive: RecordingArchive) throws -> UUID {
        let (id, handle) = try archive.create()
        try handle.close()
        try archive.markComplete(id)
        return id
    }

    private func backdateDeliveryRecord(_ recording: UUID, store: SharedStore, by seconds: TimeInterval) throws {
        let url = store.dir.appendingPathComponent(DeliveryContract.recordName(recording))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: url.path)
    }

    /// Regression: switching fields while talking must send the request-bound finish command the app requires,
    /// otherwise the app ignores the bare finish note and keeps recording.
    func testFieldSwitchWhileTalkingSendsRequestBoundFinishCommand() async {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        var s = store.session; s.listening = true; store.session = s
        let model = KeyboardModel()
        let h1 = FakeKeyboardHost(documentIdentifier: UUID()); model.attach(host: h1, store: store)
        model.micTapped()
        guard let req = store.request?.id else { return XCTFail("no request written") }
        await session.beginDictation(source: .keyboard)
        XCTAssertEqual(session.state, .dictating)
        model.sessionChanged()

        let h2 = FakeKeyboardHost(documentIdentifier: UUID()); model.attach(host: h2, store: store)
        XCTAssertEqual(store.command?.request, req)
        XCTAssertEqual(store.command?.finish, true)
        session.keyboardCommand(finish: true)
        XCTAssertNotEqual(session.state, .dictating, "app keeps recording after the user left the field")
        await waitUntil { session.state != .processing }
        XCTAssertEqual(store.pending?.request, req)
        XCTAssertEqual(store.pending?.cleaned, "Test.")
        session.stop()
    }

    /// Regression: Discard in the keyboard's Insert/Discard panel must release the retained recording.
    func testKeyboardDiscardReleasesRetainedRecording() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        await session.beginForKeyboard()
        XCTAssertEqual(session.state, .dictating)
        let model = KeyboardModel()
        let h = FakeKeyboardHost(documentIdentifier: UUID()); model.attach(host: h, store: store)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        model.resultReady()
        XCTAssertEqual(model.phase, .confirm)

        model.confirmDiscard()
        session.acknowledgeDeliveries()
        XCTAssertEqual(try archive.recordings(), [], "audio kept after the user discarded the dictation")
        XCTAssertNil(store.pending)
        session.stop()
    }

    /// Regression: the keyboard clears expired pending text itself, so the app must still release the retained audio.
    func testKeyboardSideExpiryReleasesRetainedRecording() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        var p = try XCTUnwrap(store.pending)
        p.at = Date().addingTimeInterval(-(DeliveryContract.pendingLifetime + 1))
        store.pending = p

        let model = KeyboardModel()
        let h = FakeKeyboardHost(documentIdentifier: UUID()); model.attach(host: h, store: store)   // drops expired text
        XCTAssertNil(store.pending)
        session.expirePending()
        session.acknowledgeDeliveries()
        XCTAssertEqual(try archive.recordings(), [], "audio outlives the 300 s window")
        session.stop()
    }

    /// Regression: even if pending.json is gone (keyboard cleared it), a delivery record older than the
    /// lifetime is expired when the app launches.
    func testExpiredDeliveryRecordReleasesRecordingAtLaunch() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        let recording = try XCTUnwrap(store.pending?.id)
        store.pending = nil
        store.request = nil
        try backdateDeliveryRecord(recording, store: store, by: DeliveryContract.pendingLifetime + 1)

        _ = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { FixedPipeline() },
                             audio: FakeSessionAudio(), defaults: defaults)
        XCTAssertEqual(try archive.recordings(), [], "expired keyboard audio survived app launch")
        XCTAssertNil(store.readDeliveryRecord(recording: recording))
        session.stop()
    }

    /// Regression: the 300 s expiry must fire even when Keep listening = Off stopped the listening timer.
    func testKeyboardRecordingExpiresWithKeepListeningOff() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.off.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let req = UUID()
        store.request = KeyboardRequest(id: req, field: UUID())
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { FixedPipeline() },
                                       audio: audio, defaults: defaults, deliveryLifetime: 0.1)
        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        XCTAssertEqual(session.state, .off)
        XCTAssertEqual(try archive.recordings().count, 1)

        await waitUntil { (try? archive.recordings())?.isEmpty == true }
        XCTAssertEqual(try archive.recordings(), [], "audio not released on its own expiry clock with Keep listening Off")
    }

    /// Regression: a newer result overwrites pending.json; the previous result's recording must be released.
    func testNewerResultReleasesPreviousKeyboardRecording() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        let first = try addRecording(archive)
        let req1 = UUID(), req2 = UUID()

        await session.process(samples: speech, source: .keyboard, recording: first, request: req1)
        XCTAssertEqual(try archive.recordings(), [first])
        XCTAssertNotNil(store.readDeliveryRecord(recording: first))
        let second = try addRecording(archive)
        await session.process(samples: speech, source: .keyboard, recording: second, request: req2)

        XCTAssertEqual(store.pending?.request, req2)
        XCTAssertEqual(try archive.recordings(), [second])
        XCTAssertNil(store.readDeliveryRecord(recording: first))
        session.stop()
    }

    /// Regression: a failure note for a newer request must not replace, or delete the audio of, an older
    /// delivered result still waiting for its field. Only a newer delivered result may replace it.
    func testFailureNoteDoesNotReplaceOlderDeliveredResult() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        let first = try addRecording(archive)
        await session.process(samples: speech, source: .keyboard, recording: first, request: UUID())
        let delivered = try XCTUnwrap(store.pending)

        // Another field asks for a dictation.
        var s = store.session; s.listening = true; store.session = s
        let model = KeyboardModel()
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: store)
        model.micTapped()
        let req2 = try XCTUnwrap(store.request?.id)

        let second = try addRecording(archive)
        await session.process(samples: [0.1], source: .keyboard, recording: second, request: req2)   // too short: "Nothing heard"

        XCTAssertEqual(store.pending, delivered, "a failure note replaced a delivered result still waiting for its field")
        XCTAssertEqual(store.failure?.request, req2)
        XCTAssertEqual(store.failure?.failure, "Nothing heard. Try again.")
        XCTAssertTrue(try archive.recordings().contains(first), "a failure note deleted the audio of an older delivered result")
        XCTAssertNotNil(store.readDeliveryRecord(recording: first))

        // The keyboard waiting for the failed request reads its note without touching the older result.
        model.resultReady()
        XCTAssertEqual(model.phase, .failed("Nothing heard. Try again."))
        XCTAssertNil(store.failure)
        XCTAssertEqual(store.pending, delivered)

        // A newer delivered result still replaces the older one and releases its audio.
        let third = try addRecording(archive)
        await session.process(samples: speech, source: .keyboard, recording: third, request: UUID())
        XCTAssertFalse(try archive.recordings().contains(first))
        session.stop()
    }

    /// Regression: retained keyboard audio awaiting an acknowledgement must not appear as "Saved recording"
    /// on Home or be re-run by Recover into a duplicate History entry.
    func testRetainedKeyboardRecordingIsNotOfferedForRecovery() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        let recording = try XCTUnwrap(store.pending?.id)

        XCTAssertEqual(try archive.recordings(), [recording])
        XCTAssertFalse(session.recoverable.contains(recording))
        session.stop()
    }

    /// Regression: aborting a keyboard dictation (listening stopped mid-dictation: another app took the mic,
    /// a route failed, the user switched off) delivered no text, so the audio must stay recoverable on Home.
    func testAbortedKeyboardDictationKeepsItsAudioForRecovery() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        let recording = try XCTUnwrap(try archive.recordings().first)
        session.stop()
        XCTAssertEqual(try archive.recordings(), [recording], "speech lost when listening stopped mid-dictation")
        XCTAssertEqual(session.recoverable, [recording])
    }

    /// Regression: a keyboard dictation whose engine is not ready delivered no text, so its audio stays recoverable.
    func testFailedKeyboardDictationKeepsItsAudioForRecovery() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { nil }, audio: audio, defaults: defaults)
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        let recording = try XCTUnwrap(try archive.recordings().first)
        XCTAssertEqual(try archive.recordings(), [recording], "speech lost after an engine failure")
        XCTAssertEqual(session.recoverable, [recording])
        XCTAssertEqual(store.pending?.failure, "The dictation engine is not ready.")
        session.stop()
    }

    /// Regression: a pipeline error on a keyboard dictation delivered no text, so its audio stays recoverable.
    func testEngineErrorKeepsKeyboardAudioForRecovery() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { BrokenPipeline() }, audio: audio, defaults: defaults)
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        let recording = try XCTUnwrap(try archive.recordings().first)
        XCTAssertEqual(try archive.recordings(), [recording], "speech lost after an engine error")
        XCTAssertEqual(session.recoverable, [recording])
        XCTAssertNotNil(store.pending?.failure)
        session.stop()
    }

    /// Regression: a disk write failure mid keyboard dictation keeps the memory copy and asks the user to recover it,
    /// so what the message promises must actually be recoverable.
    func testWriteFailureDuringKeyboardDictationKeepsTheMemoryCopy() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        let recording = try XCTUnwrap(try archive.recordings().first)
        audio.onWriteFailure?()
        await waitUntil { session.state == .off }
        XCTAssertEqual(session.state, .off)
        XCTAssertTrue(session.lastError?.contains("Recover") == true)
        XCTAssertEqual(session.volatileRecording?.id, recording, "the UI says Recover it, but nothing was kept")
        XCTAssertEqual(session.recoverable, [recording])
    }

    /// Regression: the app killed while processing a keyboard dictation must leave the audio recoverable on relaunch,
    /// not hidden from Home and not deleted 300 s later.
    func testKilledWhileProcessingKeyboardDictationIsRecoverableOnRelaunch() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let first = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { SlowPipeline(delay: 60_000_000_000) },
                                     audio: audio, defaults: defaults)
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await first.beginDictation(source: .keyboard)
        first.finishDictation()
        XCTAssertEqual(first.state, .processing)
        let recording = try XCTUnwrap(try archive.recordings().first)
        XCTAssertNil(store.readDeliveryRecord(recording: recording), "the delivery record must exist only once text is delivered")

        let relaunched = session(store: store, archive: archive, audio: FakeSessionAudio(), defaults: defaults)   // what the next launch sees
        XCTAssertEqual(relaunched.recoverable, [recording], "undelivered keyboard audio hidden from recovery after a kill")
        relaunched.expirePending(now: Date().addingTimeInterval(DeliveryContract.pendingLifetime + 1))
        XCTAssertEqual(try archive.recordings(), [recording], "undelivered keyboard audio deleted 300 s after a kill")
        XCTAssertEqual(relaunched.recoverable, [recording])
        first.stop()
    }

    /// Regression: with listening idle there is no request for the keyboard to check against the heartbeat,
    /// so the 1 s tick must not rewrite session.json.
    func testIdleListeningDoesNotRewriteSessionFile() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.always.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio()
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        try await session.start()
        XCTAssertEqual(session.state, .listening)
        let url = store.dir.appendingPathComponent("session.json")
        func mtime() -> Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
        try await Task.sleep(nanoseconds: 300_000_000)
        let before = try XCTUnwrap(mtime())
        try await Task.sleep(nanoseconds: 2_200_000_000)
        XCTAssertEqual(mtime(), before, "session.json rewritten every second while idle listening")
        session.stop()
    }

    /// Regression: the heartbeat must stay fresh while processing, or a second keyboard treats the app as dead
    /// and replaces a live in-flight request.
    func testHeartbeatStaysFreshWhileProcessing() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { SlowPipeline(delay: 9_000_000_000) },
                                       audio: audio, defaults: defaults)
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        XCTAssertEqual(session.state, .processing)
        var worst: TimeInterval = 0
        // Sample past the freshness limit: with the heartbeat off, updatedAt would be ~7 s old by the last sample.
        for _ in 0..<14 {
            try await Task.sleep(nanoseconds: 500_000_000)
            worst = max(worst, Date().timeIntervalSince(try XCTUnwrap(store.session.updatedAt)))
        }
        XCTAssertEqual(session.state, .processing)
        XCTAssertLessThan(worst, KeyboardModel.sessionFreshness, "heartbeat went stale while processing")
        let model = KeyboardModel()
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: store)
        model.micTapped()
        XCTAssertEqual(model.phase, .failed("Murmur is already recording."), "second tap replaced a live request during processing")
        session.stop()
    }

    /// Regression: a quiet dictation with no level callbacks must keep the heartbeat fresh too.
    func testHeartbeatStaysFreshWhileDictating() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio()
        let session = session(store: store, archive: archive, audio: audio, defaults: defaults)
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        XCTAssertEqual(session.state, .dictating)
        var worst: TimeInterval = 0
        // Sample past the freshness limit: with the heartbeat off, updatedAt would be ~7 s old by the last sample.
        for _ in 0..<14 {
            try await Task.sleep(nanoseconds: 500_000_000)
            worst = max(worst, Date().timeIntervalSince(try XCTUnwrap(store.session.updatedAt)))
        }
        XCTAssertEqual(session.state, .dictating)
        XCTAssertLessThan(worst, KeyboardModel.sessionFreshness, "heartbeat went stale during a quiet dictation")
        session.stop()
    }

    /// Regression: acknowledgement files from older builds (`delivered-<recording>.json`, a bare string)
    /// are swept without touching a live acknowledgement.
    func testLegacyAcknowledgementFilesAreCleaned() throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { nil }, defaults: defaults)
        let live = try addRecording(archive), req = UUID()
        store.writeDeliveryRecord(DeliveryAck(request: req, result: live))
        store.writeAck(DeliveryAck(request: req, result: live))
        let legacyID = UUID()
        let legacy = store.dir.appendingPathComponent("delivered-\(legacyID.uuidString).json")
        try Data("\"\(legacyID.uuidString)\"".utf8).write(to: legacy)

        session.refreshRecovery()
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertNotNil(store.readAck(request: req))

        session.acknowledgeDeliveries()
        XCTAssertEqual(try archive.recordings(), [])
    }
}

@MainActor
final class KeyboardDeliveryTests: XCTestCase {
    private func tempStore() -> SharedStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return SharedStore(dir: dir)
    }

    private func listeningSession(_ store: SharedStore) {
        var s = SessionState(); s.listening = true; store.session = s
    }

    func testSecondTapDoesNotReplaceInFlightRequest() {
        let store = tempStore(); listeningSession(store)
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel()
        model.attach(host: host, store: store)

        model.micTapped()
        let first = store.request
        XCTAssertNotNil(first)
        XCTAssertEqual(model.phase, .talking)

        model.micTapped()
        XCTAssertEqual(store.request, first)
        XCTAssertEqual(model.phase, .talking)
    }

    func testResultIsNotInsertedIntoAnotherFieldAndRecoversInTheRequestingField() {
        let store = tempStore(); listeningSession(store)
        let fieldA = UUID(), fieldB = UUID()
        let host = FakeKeyboardHost(documentIdentifier: fieldA)
        let model = KeyboardModel()
        model.attach(host: host, store: store)
        model.micTapped()
        let req = store.request!

        var result = DictationResult(raw: "hello", cleaned: "Hello.", style: .polish)
        result.request = req.id
        store.pending = result
        host.documentIdentifier = fieldB
        model.resultReady()

        XCTAssertTrue(host.inserted.isEmpty)
        XCTAssertNil(store.readAck(request: req.id))
        XCTAssertEqual(store.pending?.cleaned, "Hello.")

        // Back in the field that asked: the pending result is recovered and acknowledged.
        host.documentIdentifier = fieldA
        model.sessionChanged()
        XCTAssertEqual(host.inserted, ["Hello."])
        XCTAssertNil(store.pending)
        XCTAssertEqual(store.readAck(request: req.id), DeliveryAck(request: req.id, result: result.id))
    }

    func testExtensionRestartKeepsPendingResultAndInsertsIntoRequestingField() {
        let store = tempStore(); listeningSession(store)
        let field = UUID()
        let oldHost = FakeKeyboardHost(documentIdentifier: field)
        let oldModel = KeyboardModel()
        oldModel.attach(host: oldHost, store: store)
        oldModel.micTapped()
        let req = store.request!

        var result = DictationResult(raw: "hello", cleaned: "Hello.", style: .polish)
        result.request = req.id
        store.pending = result

        // A fresh extension process attaches with no in-memory request.
        let host = FakeKeyboardHost(documentIdentifier: field)
        let fresh = KeyboardModel()
        fresh.attach(host: host, store: store)

        XCTAssertEqual(host.inserted, ["Hello."])
        XCTAssertNil(store.pending)
        XCTAssertNil(store.request)
        XCTAssertEqual(store.readAck(request: req.id), DeliveryAck(request: req.id, result: result.id))
    }

    func testExtensionRestartKeepsPendingResultForAnotherField() {
        let store = tempStore(); listeningSession(store)
        let fieldA = UUID(), fieldB = UUID()
        let oldHost = FakeKeyboardHost(documentIdentifier: fieldA)
        let oldModel = KeyboardModel()
        oldModel.attach(host: oldHost, store: store)
        oldModel.micTapped()
        let req = store.request!
        var result = DictationResult(raw: "hello", cleaned: "Hello.", style: .polish)
        result.request = req.id
        store.pending = result

        let host = FakeKeyboardHost(documentIdentifier: fieldB)
        let fresh = KeyboardModel()
        fresh.attach(host: host, store: store)

        XCTAssertTrue(host.inserted.isEmpty)
        XCTAssertEqual(store.pending?.cleaned, "Hello.")
        XCTAssertNil(store.readAck(request: req.id))
    }

    func testAdoptedFieldlessRequestRequiresConfirmationBeforeInserting() {
        let store = tempStore()
        let field = UUID()
        let req = KeyboardRequest(id: UUID(), field: nil)
        var s = SessionState(); s.listening = true; s.dictating = true; s.request = req.id
        store.session = s; store.request = req
        let host = FakeKeyboardHost(documentIdentifier: field)
        let model = KeyboardModel()
        model.attach(host: host, store: store)
        XCTAssertEqual(model.phase, .talking)
        XCTAssertEqual(store.request?.field, field)
        XCTAssertEqual(store.request?.adopted, true)

        var result = DictationResult(raw: "hello", cleaned: "Hello.", style: .polish)
        result.request = req.id
        store.pending = result
        model.resultReady()

        XCTAssertEqual(model.phase, .confirm)
        XCTAssertTrue(host.inserted.isEmpty)
        XCTAssertNil(store.readAck(request: req.id))

        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Hello."])
        XCTAssertEqual(store.readAck(request: req.id), DeliveryAck(request: req.id, result: result.id))
        XCTAssertNil(store.pending)
    }

    /// Regression: a stale session request (app killed mid-dictation) must not dead-end the mic button.
    func testStaleSessionRequestAfterAppKilledDoesNotDeadEndMic() {
        let store = tempStore()
        var s = SessionState(); s.listening = true; s.request = UUID()
        s.updatedAt = Date().addingTimeInterval(-(KeyboardModel.sessionFreshness + 1))
        store.session = s
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel()
        model.attach(host: host, store: store)
        model.micTapped()
        XCTAssertNotEqual(model.phase, .failed("Murmur is already recording."))
        XCTAssertEqual(model.phase, .talking)
    }

    /// A session file without a heartbeat (older build or never persisted) is treated as stale, not live.
    func testSessionRequestWithoutHeartbeatDoesNotDeadEndMic() {
        let store = tempStore()
        var s = SessionState(); s.listening = true; s.request = UUID()
        store.session = s
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel()
        model.attach(host: host, store: store)
        model.micTapped()
        XCTAssertNotEqual(model.phase, .failed("Murmur is already recording."))
        XCTAssertEqual(model.phase, .talking)
    }

    /// A fresh heartbeat from a live app still blocks a second keyboard's request.
    func testFreshSessionRequestStillBlocksAnotherKeyboard() {
        let store = tempStore()
        var s = SessionState(); s.listening = true; s.request = UUID(); s.updatedAt = Date()
        store.session = s
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel()
        model.attach(host: host, store: store)
        model.micTapped()
        XCTAssertEqual(model.phase, .failed("Murmur is already recording."))
    }

    /// Regression: Undo restores the raw words with the same leading space it removes.
    func testUndoRestoresRawWordsWithLeadingSpace() {
        let store = tempStore(); listeningSession(store)
        let host = FakeKeyboardHost(documentIdentifier: UUID()); host.contextBeforeInput = "Hi"
        let model = KeyboardModel()
        model.attach(host: host, store: store)
        model.micTapped()
        var r = DictationResult(raw: "hello", cleaned: "Hello.", style: .polish)
        r.request = store.request!.id
        store.pending = r
        model.resultReady()
        XCTAssertEqual(host.contextBeforeInput, "Hi Hello.")
        model.undoTapped()
        XCTAssertEqual(host.contextBeforeInput, "Hi hello")
    }

    func testConfirmDoesNotInsertAfterFieldChanges() {
        let store = tempStore()
        let fieldA = UUID(), fieldB = UUID()
        let req = KeyboardRequest(id: UUID(), field: nil)
        var s = SessionState(); s.listening = true; s.dictating = true; s.request = req.id
        store.session = s; store.request = req
        let host = FakeKeyboardHost(documentIdentifier: fieldA)
        let model = KeyboardModel()
        model.attach(host: host, store: store)

        var result = DictationResult(raw: "hello", cleaned: "Hello.", style: .polish)
        result.request = req.id
        store.pending = result
        model.resultReady()
        XCTAssertEqual(model.phase, .confirm)

        host.documentIdentifier = fieldB
        model.confirmInsert()
        XCTAssertTrue(host.inserted.isEmpty)
        XCTAssertEqual(store.pending?.cleaned, "Hello.")
        XCTAssertNil(store.readAck(request: req.id))
    }
}

@MainActor
final class FakeKeyboardHost: KeyboardHost {
    var hasFullAccess = true
    var documentIdentifier: UUID?
    var contextBeforeInput: String?
    var inserted: [String] = []
    var opened: [URL] = []
    init(documentIdentifier: UUID?) { self.documentIdentifier = documentIdentifier }
    func insertText(_ text: String) { inserted.append(text); contextBeforeInput = (contextBeforeInput ?? "") + text }
    func deleteBackward() { if var c = contextBeforeInput, !c.isEmpty { c.removeLast(); contextBeforeInput = c } }
    func nextKeyboard() {}
    func openContainingApp(_ url: URL, completion: @escaping (Bool) -> Void) { opened.append(url); completion(false) }
}
