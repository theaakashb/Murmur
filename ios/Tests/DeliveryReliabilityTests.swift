import XCTest
@testable import Murmur

private struct FixedPipeline: DictationPipeline {
    var cleaned = "Test."
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        DictationResult(raw: "test", cleaned: cleaned, style: style)
    }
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
