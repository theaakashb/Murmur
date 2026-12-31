import Combine
import UIKit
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
    var writeFailed = false
    private(set) var started = false
    private(set) var capturing = false

    func start() async throws { started = true }
    func restart() throws {}
    func stop() { started = false; capturing = false }
    func beginCapture(file: FileHandle) { capturing = true }
    func endCapture() -> (samples: [Float], writeFailed: Bool) {
        capturing = false
        let s = samples; samples = []
        return (s, writeFailed)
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
        ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { FixedPipeline() }, audio: audio, defaults: defaults, live: RecordingLiveActivity())
    }

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// Regression: with Keep listening = Off, a keyboard dictation that reached the live recording state and finished
    /// must deliver its text; ending the session after success must not tell the keyboard "Murmur stopped.".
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
        XCTAssertEqual(store.pending?.failure, "Murmur stopped.")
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
        await session.recoveryScanned()
        XCTAssertEqual(try archive.recordings(), [recording])
        store.writeAck(DeliveryAck(request: req, result: UUID()))
        session.acknowledgeDeliveries()
        await session.recoveryScanned()
        XCTAssertEqual(try archive.recordings(), [recording])

        store.writeAck(DeliveryAck(request: req, result: recording))
        session.acknowledgeDeliveries()
        await session.recoveryScanned()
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

    /// A go-back session whose keyboard request was written by "Start recording now", with listening on.
    private func goBackSession(pipeline: @escaping () -> DictationPipeline = { FixedPipeline() }) async throws
        -> (ListeningSession, SharedStore, UUID) {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: pipeline, audio: audio, defaults: defaults, live: RecordingLiveActivity())
        var s = store.session; s.listening = true; store.session = s
        await session.beginForKeyboard()
        let req = try XCTUnwrap(store.request)
        XCTAssertEqual(req.goBack, true, "the go-back screen marks its request")
        XCTAssertNil(req.field)
        XCTAssertEqual(session.state, .dictating)
        return (session, store, req.id)
    }

    /// The real order: the user taps Stop on the go-back screen while still in Murmur, the dictation finishes, and only then
    /// does the keyboard reconnect in their field. With the Control Center switch pinned off or on, the keyboard asks once
    /// and inserts once; a second tap, a late keyboard Finish and a second attach add nothing.
    func testGoBackStopThenKeyboardReconnectsInsertsOnce() async throws {
        for switchOn in [false, true] {
            let (session, store, req) = try await goBackSession()
            session.finishDictation()   // Stop, with no keyboard attached
            session.finishDictation()   // a second tap while writing it down is a no-op
            await waitUntil { session.state != .processing }
            XCTAssertNil(session.lastError)
            XCTAssertEqual(store.pending?.request, req)
            XCTAssertEqual(store.pending?.cleaned, "Test.")

            // A late Finish from the keyboard for the same request cannot deliver a second result.
            store.command = KeyboardCommand(request: req, finish: true)
            session.keyboardCommand(finish: true)
            await waitUntil { session.state != .processing }
            XCTAssertEqual(store.history.filter { $0.request == req }.count, 1, "switch \(switchOn): saved once")

            // Back in the field: the keyboard reconnects, adopts the finished result and asks before inserting.
            let field = UUID()
            let model = KeyboardModel(coldStartEnabled: { switchOn })
            let host = FakeKeyboardHost(documentIdentifier: field)
            model.attach(host: host, store: store)
            XCTAssertEqual(model.phase, .confirm, "switch \(switchOn): the keyboard asks first")
            XCTAssertEqual(store.request?.field, field)
            XCTAssertTrue(host.inserted.isEmpty, "nothing goes in before the user confirms")
            model.confirmInsert()
            XCTAssertEqual(host.inserted, ["Test."], "switch \(switchOn): inserted exactly once")
            XCTAssertNil(store.pending)
            XCTAssertNil(store.request)
            XCTAssertNotNil(store.readAck(request: req))

            // Coming back to the field again, or with a new keyboard instance, inserts nothing more.
            model.attach(host: host, store: store)
            let again = KeyboardModel(coldStartEnabled: { switchOn })
            again.attach(host: host, store: store)
            XCTAssertEqual(host.inserted, ["Test."])
            XCTAssertEqual(store.history.filter { $0.request == req }.count, 1)
            session.stop()
        }
    }

    /// The user taps Stop and returns while the dictation is still being written down: with the switch pinned off, the
    /// keyboard waits for the go-back result, asks, and inserts it once, into the field the keyboard last opened in.
    func testGoBackStopKeyboardReconnectsWhileProcessingWithSwitchOff() async throws {
        let (session, store, req) = try await goBackSession(pipeline: { SlowPipeline(delay: 300_000_000) })
        session.finishDictation()
        XCTAssertEqual(session.state, .processing)

        let field = UUID()
        let model = KeyboardModel(coldStartEnabled: { false })
        let host = FakeKeyboardHost(documentIdentifier: field)
        model.attach(host: host, store: store)
        XCTAssertEqual(model.phase, .processing, "the keyboard waits for the go-back result")
        XCTAssertEqual(store.request?.field, field)
        XCTAssertEqual(store.request?.adopted, true)

        // A keyboard that opens later in another field (the same extension after a lock, or a new one) takes it over;
        // it still asks first, and the text goes in once.
        let other = FakeKeyboardHost(documentIdentifier: UUID())
        let otherModel = KeyboardModel(coldStartEnabled: { false })
        otherModel.attach(host: other, store: store)
        XCTAssertEqual(otherModel.phase, .processing)
        XCTAssertEqual(store.request?.field, other.documentIdentifier)

        await waitUntil { session.state != .processing }
        XCTAssertEqual(store.pending?.request, req)
        otherModel.resultReady()
        XCTAssertEqual(otherModel.phase, .confirm)
        XCTAssertTrue(other.inserted.isEmpty, "never inserted without asking")
        otherModel.confirmInsert()
        model.resultReady()
        if model.phase == .confirm { model.confirmInsert() }
        XCTAssertEqual(other.inserted, ["Test."])
        XCTAssertTrue(host.inserted.isEmpty, "inserted once")
        XCTAssertNil(store.pending)
        XCTAssertEqual(store.history.filter { $0.request == req }.count, 1)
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
        await session.recoveryScanned()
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
        await session.recoveryScanned()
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
                             audio: FakeSessionAudio(), defaults: defaults, live: RecordingLiveActivity())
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
                                       audio: audio, defaults: defaults, deliveryLifetime: 0.1, live: RecordingLiveActivity())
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
        // The note waits in failure.json, unless this keyboard already read it from the result note while the app finished up.
        if store.failure != nil {
            XCTAssertEqual(store.failure?.request, req2)
            XCTAssertEqual(store.failure?.failure, "Nothing heard. Try again.")
        } else {
            XCTAssertEqual(model.phase, .failed("Nothing heard. Try again."), "the failure note was lost")
        }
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
        await session.recoveryScanned()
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
        await session.recoveryScanned()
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
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { nil }, audio: audio, defaults: defaults, live: RecordingLiveActivity())
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        let recording = try XCTUnwrap(try archive.recordings().first)
        XCTAssertEqual(try archive.recordings(), [recording], "speech lost after an engine failure")
        await session.recoveryScanned()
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
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { BrokenPipeline() }, audio: audio, defaults: defaults, live: RecordingLiveActivity())
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await session.beginDictation(source: .keyboard)
        session.finishDictation()
        await waitUntil { session.state != .processing }
        let recording = try XCTUnwrap(try archive.recordings().first)
        XCTAssertEqual(try archive.recordings(), [recording], "speech lost after an engine error")
        await session.recoveryScanned()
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
        await session.recoveryScanned()
        XCTAssertEqual(session.recoverable, [recording])
    }

    /// One way for a recording to end, in a fresh session that hears nothing in it. Returns what is left of it.
    private func leftover(samples count: Int, writeFailed: Bool = false, end: (ListeningSession, FakeSessionAudio) -> Void) async throws -> (files: [String], session: ListeningSession) {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = [Float](repeating: 0, count: count); audio.writeFailed = writeFailed
        let session = ListeningSession(store: SharedStore(dir: root.appendingPathComponent("shared")), archive: archive, copy: { _ in },
                                       pipeline: { FixedPipeline(cleaned: "") }, audio: audio, defaults: defaults, live: RecordingLiveActivity())
        await session.beginDictation(source: .app)
        XCTAssertEqual(try archive.recordings().count, 1)
        end(session, audio)
        await waitUntil { session.state == .off || session.state == .listening }
        await session.recoveryScanned()
        return (try FileManager.default.contentsOfDirectory(atPath: archive.directory.path), session)
    }

    /// Under 0.3 s there is nothing to turn into text: the audio is deleted as the recording ends, however it ends.
    func testRecordingUnderTheMinimumLeavesNoFileAndNothingToRecover() async throws {
        let finished = try await leftover(samples: 4_799) { session, _ in session.finishDictation() }
        XCTAssertEqual(finished.files, [])
        XCTAssertEqual(finished.session.recoverable, [])
        XCTAssertEqual(finished.session.lastError, "Nothing heard. Try again.")
        let stopped = try await leftover(samples: 4_799) { session, _ in session.stop() }
        XCTAssertEqual(stopped.files, [])
        XCTAssertEqual(stopped.session.recoverable, [])
        finished.session.stop()
    }

    /// Exactly 0.3 s is kept when it gave no text, whether it was finished or the session stopped.
    func testRecordingOfTheMinimumWithoutTextIsKept() async throws {
        let finished = try await leftover(samples: 4_800) { session, _ in session.finishDictation() }
        XCTAssertEqual(finished.files.count, 1)
        XCTAssertEqual(finished.session.recoverable.count, 1)
        XCTAssertEqual(finished.session.lastError, "Nothing heard. Try again.")
        let stopped = try await leftover(samples: 4_800) { session, _ in session.stop() }
        XCTAssertEqual(stopped.files.count, 1)
        XCTAssertEqual(stopped.session.recoverable.count, 1)
        finished.session.stop()
    }

    /// A failed disk write under 0.3 s leaves nothing to recover, so nothing asks for that or blocks the next recording.
    /// At 0.3 s the memory copy is kept and Home asks to recover it, as before.
    func testFailedWriteKeepsOnlyRecordingsLongEnoughToRecover() async throws {
        for end in [{ (s: ListeningSession, _: FakeSessionAudio) in s.stop() }, { (_: ListeningSession, a: FakeSessionAudio) in a.onWriteFailure?() }] {
            let short = try await leftover(samples: 4_799, writeFailed: true, end: { end($0, $1) })
            XCTAssertEqual(short.files, [])
            XCTAssertNil(short.session.volatileRecording)
            XCTAssertFalse(short.session.lastError?.contains("Recover") == true, short.session.lastError ?? "")
            let kept = try await leftover(samples: 4_800, writeFailed: true, end: { end($0, $1) })
            XCTAssertEqual(kept.session.volatileRecording?.samples.count, 4_800)
            XCTAssertEqual(kept.session.recoverable.count, 1)
            XCTAssertEqual(kept.session.lastError, "Recording could not be saved. Recover it before closing Murmur; the saved file may be incomplete.")
        }
    }

    /// A short file found by a scan stays: it may have just begun. Home lists the time and length, newest first.
    func testScanKeepsShortFilesAndListsNewestFirst() async throws {
        let root = tempDir()
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let now = Date(timeIntervalSince1970: (Date().timeIntervalSince1970).rounded())
        var ids: [UUID] = []
        for (samples, age) in [(100, 60.0), (32_000, 0), (1_160_000, 30)] {
            let (id, file) = try archive.create()
            try file.write(contentsOf: Data(count: samples * 4)); try file.close()
            if age > 0 { try archive.markComplete(id) }
            try FileManager.default.setAttributes([.creationDate: now.addingTimeInterval(-age)], ofItemAtPath: archive.path(id).path)
            ids.append(id)
        }
        let session = session(store: SharedStore(dir: root.appendingPathComponent("shared")), archive: archive, audio: FakeSessionAudio(),
                              defaults: UserDefaults(suiteName: UUID().uuidString)!)
        await session.recoveryScanned()
        let listed = session.savedRecordings()
        XCTAssertEqual(listed.map(\.id), [ids[1], ids[2], ids[0]])
        XCTAssertEqual(listed.map(\.at), [0, -30, -60].map { now.addingTimeInterval($0) })
        XCTAssertEqual(listed.map(\.incomplete), [true, false, false])
        XCTAssertEqual(listed.map { RecordingsWording.length($0.seconds) }, ["2 seconds", "1 minute, 13 seconds", "Under 1 second"])
        XCTAssertEqual([1, 3].map(RecordingsWording.line), ["1 recording without text", "3 recordings without text"])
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
                                     audio: audio, defaults: defaults, live: RecordingLiveActivity())
        store.request = KeyboardRequest(id: UUID(), field: UUID())
        await first.beginDictation(source: .keyboard)
        first.finishDictation()
        XCTAssertEqual(first.state, .processing)
        let recording = try XCTUnwrap(try archive.recordings().first)
        XCTAssertNil(store.readDeliveryRecord(recording: recording), "the delivery record must exist only once text is delivered")

        let relaunched = session(store: store, archive: archive, audio: FakeSessionAudio(), defaults: defaults)   // what the next launch sees
        await relaunched.recoveryScanned()
        XCTAssertEqual(relaunched.recoverable, [recording], "undelivered keyboard audio hidden from recovery after a kill")
        relaunched.expirePending(now: Date().addingTimeInterval(DeliveryContract.pendingLifetime + 1))
        XCTAssertEqual(try archive.recordings(), [recording], "undelivered keyboard audio deleted 300 s after a kill")
        await relaunched.recoveryScanned()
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
                                       audio: audio, defaults: defaults, live: RecordingLiveActivity())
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
        let live = try XCTUnwrap(store.request)
        let model = KeyboardModel()
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: store)
        model.micTapped()
        // A keyboard opening now takes over the live request (a lock may have torn the first one down) and waits for it.
        XCTAssertEqual(model.phase, .processing, "second tap replaced a live request during processing: \(store.keyboardLog)")
        XCTAssertEqual(store.request?.id, live.id, "second tap replaced a live request during processing: \(store.keyboardLog)")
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
    func testLegacyAcknowledgementFilesAreCleaned() async throws {
        let root = tempDir()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { nil }, defaults: defaults, live: RecordingLiveActivity())
        await session.recoveryScanned()   // the launch scan would release the acknowledged recording written below
        let live = try addRecording(archive), req = UUID()
        store.writeDeliveryRecord(DeliveryAck(request: req, result: live))
        store.writeAck(DeliveryAck(request: req, result: live))
        let legacyID = UUID()
        let legacy = store.dir.appendingPathComponent("delivered-\(legacyID.uuidString).json")
        try Data("\"\(legacyID.uuidString)\"".utf8).write(to: legacy)

        session.refreshRecovery()
        await session.recoveryScanned()
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        XCTAssertNotNil(store.readAck(request: req))

        session.acknowledgeDeliveries()
        await session.recoveryScanned()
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
        XCTAssertEqual(model.phase, .starting)

        model.micTapped()
        XCTAssertEqual(store.request, first)
        XCTAssertEqual(model.phase, .starting)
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
        XCTAssertEqual(model.phase, .starting)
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
        XCTAssertEqual(model.phase, .starting)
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

    /// Regression: reading the Control Center switch can wait seconds on the system. A heartbeat that was fresh when
    /// the session was read must not count as stale after that wait, and a go-back request never needs the switch.
    func testASlowSwitchReadDoesNotMakeAFreshHeartbeatStale() {
        for goBack in [true, false] {
            let store = tempStore()
            let req = KeyboardRequest(id: UUID(), field: nil, goBack: goBack)
            store.request = req
            var s = SessionState(); s.listening = true; s.request = req.id
            // Whole seconds, as the file keeps them: 1 to 2 s old now, past the 5 s limit after the wait.
            s.updatedAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 1)
            store.session = s
            var reads = 0
            let model = KeyboardModel(coldStartEnabled: { reads += 1; Thread.sleep(forTimeInterval: 4.1); return true })
            let host = FakeKeyboardHost(documentIdentifier: UUID())
            model.attach(host: host, store: store)
            XCTAssertEqual(model.phase, .processing, "goBack \(goBack): \(store.keyboardLog)")
            XCTAssertEqual(reads, goBack ? 0 : 1, "goBack \(goBack)")
        }
    }

    /// Regression: a Control Center recording that starts while the keyboard waits for the switch keeps its request,
    /// and is taken over by its own state note.
    func testARecordingStartedDuringASlowSwitchReadKeepsItsRequest() {
        let store = tempStore()
        let old = KeyboardRequest(id: UUID(), field: nil), newer = KeyboardRequest(id: UUID(), field: nil)
        store.request = old
        var s = SessionState(); s.listening = true; s.request = old.id; s.updatedAt = Date()
        store.session = s
        var reads = 0
        let model = KeyboardModel(coldStartEnabled: { reads += 1; store.request = newer; return true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: store)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(store.request?.id, newer.id, store.keyboardLog)
        XCTAssertNil(store.request?.field, store.keyboardLog)
        XCTAssertEqual(model.phase, .keys, store.keyboardLog)
        s.request = newer.id; s.dictating = true; s.updatedAt = Date(); store.session = s
        model.sessionChanged()
        XCTAssertEqual(model.phase, .talking, store.keyboardLog)
        XCTAssertEqual(store.request?.id, newer.id)
        XCTAssertEqual(store.request?.field, host.documentIdentifier)
    }

    /// The same wait on the way to a saved text: a recording that finished without a field, and one that another
    /// field took over.
    func testARecordingStartedWhileSavedTextIsOfferedKeepsItsRequest() {
        for field in [nil, UUID()] {
            let store = tempStore()
            var old = KeyboardRequest(id: UUID(), field: field)
            if field != nil { old.adopted = true }
            let newer = KeyboardRequest(id: UUID(), field: nil)
            store.request = old
            var answer = DictationResult(raw: "saved words", cleaned: "Saved words.", style: .polish)
            answer.request = old.id
            store.pending = answer
            var reads = 0
            let model = KeyboardModel(coldStartEnabled: { reads += 1; store.request = newer; return true })
            let host = FakeKeyboardHost(documentIdentifier: UUID())
            model.attach(host: host, store: store)
            XCTAssertEqual(reads, 1, "field \(field != nil)")
            XCTAssertEqual(store.request?.id, newer.id, "field \(field != nil): \(store.keyboardLog)")
            XCTAssertNil(store.request?.field, "field \(field != nil): \(store.keyboardLog)")
            XCTAssertEqual(model.phase, .keys, "field \(field != nil): \(store.keyboardLog)")
        }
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

/// Holds a dictation in processing until the test releases it, so a command can arrive mid-flight.
private actor GatedPipeline: DictationPipeline {
    private var started = false
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run(samples: [Float], style: Style) async throws -> DictationResult {
        started = true
        if !released { await withCheckedContinuation { waiters.append($0) } }
        return DictationResult(raw: "test", cleaned: "Test.", style: style)
    }

    func waitUntilStarted() async {
        while !started { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func release() {
        released = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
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

/// The globe key follows the host's needsInputModeSwitchKey, read through `any KeyboardHost`.
final class GlobeKeyTests: XCTestCase {
    private final class GlobeHost: KeyboardHost {
        let hasFullAccess = false
        let needsInputModeSwitchKey = true
        let documentIdentifier: UUID? = UUID()
        let contextBeforeInput: String? = nil
        func insertText(_ text: String) {}
        func deleteBackward() {}
        func nextKeyboard() {}
        func openContainingApp(_ url: URL, completion: @escaping (Bool) -> Void) { completion(false) }
    }

    @MainActor func testGlobeKeyFollowsTheHost() {
        let model = KeyboardModel(cleanupSupported: { true })
        model.attach(host: GlobeHost(), store: nil)
        XCTAssertTrue(model.needsInputModeSwitchKey)
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: nil)
        XCTAssertFalse(model.needsInputModeSwitchKey)
    }

    /// Like the system keyboards, every touch on the globe key goes to handleInputModeList(from:with:): a tap switches
    /// keyboards and a long press shows the keyboard list.
    @MainActor func testGlobeKeySendsTouchesToTheInputModeList() {
        let controller = UIInputViewController()
        let key = GlobeKey.Button(type: .system)
        var fallbacks = 0
        GlobeKey.wire(key, controller: controller) { fallbacks += 1 }
        let list = NSStringFromSelector(#selector(UIInputViewController.handleInputModeList(from:with:)))
        for event: UIControl.Event in [.touchDown, .touchDragInside, .touchUpInside, .touchUpOutside, .touchCancel] {
            XCTAssertEqual(key.actions(forTarget: controller, forControlEvent: event), [list], "event \(event.rawValue)")
        }
        key.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(fallbacks, 0, "the controller handles taps, not the fallback")

        // Without a controller (the UI-test harness) a tap still does something, and rewiring drops the old target.
        GlobeKey.wire(key, controller: nil) { fallbacks += 1 }
        XCTAssertFalse(key.allTargets.contains(AnyHashable(controller)), "the old controller target is gone")
        key.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(fallbacks, 1)
        // VoiceOver activation switches keyboards too.
        XCTAssertTrue(key.accessibilityActivate())
        XCTAssertEqual(fallbacks, 2)
    }

    /// The filled Finish circle and Stop chip keep at least 3:1 against the keyboard background in both appearances,
    /// and their glyph or label at least 4.5:1 against the fill.
    func testFinishAndStopContrast() {
        func luminance(_ c: UIColor) -> CGFloat {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            func lin(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        }
        func ratio(_ x: UIColor, _ y: UIColor) -> CGFloat {
            let (a, b) = (luminance(x), luminance(y))
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let fill = KeyboardInk.fill.resolvedColor(with: traits), ink = KeyboardInk.onFill.resolvedColor(with: traits)
            // systemGray5 is the keyboard background in the screenshot harness.
            let background = UIColor.systemGray5.resolvedColor(with: traits)
            XCTAssertGreaterThanOrEqual(ratio(fill, background), 3, "fill against the background, style \(style.rawValue)")
            XCTAssertGreaterThanOrEqual(ratio(ink, fill), 4.5, "glyph against the fill, style \(style.rawValue)")
        }
    }
}

/// Listening state, time left and Stop on every surface; the keyboard's start confirmation, quick Finish and
/// re-reads that replace the old 90 s stale wait.
@MainActor
final class ListeningStateTests: XCTestCase {
    private let speech = [Float](repeating: 0.1, count: 8_000)

    private struct Rig {
        let store: SharedStore, archive: RecordingArchive, audio: FakeSessionAudio, defaults: UserDefaults, session: ListeningSession
    }

    private func rig(_ keep: KeepListening, pipeline: @escaping () -> DictationPipeline? = { FixedPipeline() }) -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        keep.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: pipeline, audio: audio, defaults: defaults, live: RecordingLiveActivity())
        addTeardownBlock { @MainActor in session.stop() }
        return Rig(store: store, archive: archive, audio: audio, defaults: defaults, session: session)
    }

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func tempStore() -> SharedStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return SharedStore(dir: dir)
    }

    // MARK: Keep listening changes

    func testChangedLimitAppliesToTheRunningSessionAtOnce() async throws {
        let r = rig(.always)
        try await r.session.start()
        XCTAssertNil(r.store.session.expiresAt)

        KeepListening.five.store(r.defaults)
        r.session.applyKeepListening()
        let five = try XCTUnwrap(r.store.session.expiresAt)
        XCTAssertEqual(five.timeIntervalSinceNow, 300, accuracy: 2)

        // Off while idle no longer leaves the session without a deadline: it waits its one minute.
        KeepListening.off.store(r.defaults)
        r.session.applyKeepListening()
        XCTAssertEqual(try XCTUnwrap(r.store.session.expiresAt).timeIntervalSinceNow, 60, accuracy: 2)

        KeepListening.always.store(r.defaults)
        r.session.applyKeepListening()
        XCTAssertNil(r.store.session.expiresAt)
    }

    func testChangedLimitIsPickedUpByTheSessionTickToo() async throws {
        let r = rig(.always)
        try await r.session.start()
        KeepListening.five.store(r.defaults)   // written by something other than the Settings screen
        await waitUntil({ r.store.session.expiresAt != nil }, timeout: 3)
        XCTAssertEqual(try XCTUnwrap(r.store.session.expiresAt).timeIntervalSinceNow, 300, accuracy: 3)
    }

    func testLimitChangedToOffDuringADictationEndsListeningAfterDelivery() async throws {
        let r = rig(.fifteen)
        let req = UUID()
        r.store.request = KeyboardRequest(id: req, field: UUID())
        await r.session.beginDictation(source: .keyboard)
        KeepListening.off.store(r.defaults)
        r.session.applyKeepListening()   // in flight: nothing changes until it settles
        XCTAssertEqual(r.session.state, .dictating)
        r.session.finishDictation()
        await waitUntil { r.session.state != .processing }
        XCTAssertEqual(r.session.state, .off)
        XCTAssertEqual(r.store.pending?.request, req)
        XCTAssertNil(r.store.pending?.failure)
    }

    // MARK: Stop from each surface

    /// Home's Stop button and the Live Activity's Stop intent both call stop().
    func testHomeStopEndsListening() async throws {
        let r = rig(.fifteen)
        await r.session.startListening()
        XCTAssertEqual(r.session.state, .listening)
        XCTAssertTrue(r.store.session.listening)
        r.session.stop()
        XCTAssertEqual(r.session.state, .off)
        XCTAssertFalse(r.store.session.listening)
        XCTAssertNil(r.store.session.expiresAt)
        XCTAssertFalse(r.audio.started)
    }

    func testHomeStartListeningStartsTheSession() async {
        let r = rig(.fifteen)
        await r.session.startListening()
        XCTAssertEqual(r.session.state, .listening)
        XCTAssertTrue(r.audio.started)
        XCTAssertEqual(try XCTUnwrap(r.store.session.expiresAt).timeIntervalSinceNow, 900, accuracy: 2)
    }

    /// Idle listening used to publish a hidden time-left value every second, left over from the Live Activity
    /// countdown. The 1-second timer now only ends the session on time: a tick publishes nothing, the Live
    /// Activity is untouched, and the session still stops at its deadline.
    func testIdleTicksPublishNothingAndStillEndOnTime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.five.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let live = RecordingLiveActivity()
        let session = ListeningSession(store: store, archive: RecordingArchive(directory: root.appendingPathComponent("audio")),
                                       copy: { _ in }, pipeline: { FixedPipeline() }, audio: FakeSessionAudio(),
                                       defaults: defaults, live: live)
        addTeardownBlock { @MainActor in session.stop() }
        try await session.start()
        let expiry = try XCTUnwrap(store.session.expiresAt)
        XCTAssertEqual(live.begins.count, 1)
        XCTAssertTrue(live.updates.isEmpty)

        // Real 1-second timer ticks while idle leave the Live Activity alone.
        try await Task.sleep(nanoseconds: 2_300_000_000)
        XCTAssertTrue(live.updates.isEmpty, "idle ticks must not update the Live Activity")
        XCTAssertEqual(session.state, .listening)

        // A tick before the deadline publishes nothing (no time-left value) and keeps the session on.
        var changes = 0
        let token = session.objectWillChange.sink { changes += 1 }
        defer { token.cancel() }
        session.tick(now: Date().addingTimeInterval(1))
        XCTAssertEqual(changes, 0, "an idle tick must not publish a time-left value")
        XCTAssertTrue(live.updates.isEmpty)
        XCTAssertEqual(session.state, .listening)

        // The timer still ends the session at its deadline.
        session.tick(now: expiry.addingTimeInterval(1))
        XCTAssertEqual(session.state, .off, "the timer still ends the session at its deadline")
        XCTAssertEqual(live.ends, 1)
        XCTAssertFalse(store.session.listening)
    }

    func testKeyboardStopEndsIdleListening() async throws {
        let r = rig(.fifteen)
        try await r.session.start()
        let model = KeyboardModel()
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        await waitUntil { model.listening }   // the app answers the liveness ping the keyboard sends on appearing
        XCTAssertTrue(model.listening)
        XCTAssertEqual(try XCTUnwrap(model.listeningUntil).timeIntervalSinceNow, 900, accuracy: 2)

        model.statusTapped()
        XCTAssertEqual(model.phase, .status)
        model.stopListeningTapped()
        XCTAssertEqual(model.phase, .keys)
        XCTAssertNotNil(r.store.stopCommand)
        r.session.keyboardStopListening()   // what the stop note runs
        XCTAssertEqual(r.session.state, .off)
        XCTAssertNil(r.store.stopCommand)
        model.sessionChanged()
        XCTAssertFalse(model.listening)
    }

    func testKeyboardStopDuringADictationStopsAfterDelivery() async throws {
        let r = rig(.fifteen)
        let req = UUID()
        r.store.request = KeyboardRequest(id: req, field: UUID())
        await r.session.beginDictation(source: .keyboard)
        r.store.stopCommand = StopCommand()
        r.session.keyboardStopListening()
        XCTAssertEqual(r.session.state, .dictating, "Stop listening aborted a dictation in flight")
        r.session.finishDictation()
        await waitUntil { r.session.state != .processing }
        XCTAssertEqual(r.session.state, .off)
        XCTAssertEqual(r.store.pending?.cleaned, "Test.")
        XCTAssertNil(r.store.pending?.failure, "a deferred stop told the keyboard it stopped")
    }

    /// Listening is off, the user taps Recover on a saved recording, and taps Stop listening from the keyboard
    /// while recovery runs. That Stop must not carry over and end the next session's first dictation.
    func testKeyboardStopDuringRecoveryWhileOffDoesNotEndTheNextSession() async throws {
        let gate = GatedPipeline()
        let r = rig(.fifteen, pipeline: { gate })
        let (id, handle) = try r.archive.create()
        try speech.withUnsafeBufferPointer { try handle.write(contentsOf: Data(buffer: $0)) }
        try handle.close()
        r.session.retainFailedRecording(id: id, samples: speech)
        r.session.retryRecording(id)
        XCTAssertEqual(r.session.state, .processing)
        await gate.waitUntilStarted()
        r.store.stopCommand = StopCommand()
        r.session.keyboardStopListening()   // the keyboard shows the On chip while recovery runs
        await gate.release()
        await waitUntil { r.session.state == .off }
        XCTAssertEqual(r.session.state, .off)

        try await r.session.start()
        let req = UUID()
        r.store.request = KeyboardRequest(id: req, field: UUID())
        await r.session.beginDictation(source: .keyboard)
        r.session.finishDictation()
        await waitUntil { r.session.state != .processing }
        XCTAssertEqual(r.session.state, .listening)
        XCTAssertTrue(r.store.session.listening)
    }

    func testStaleKeyboardStopCommandIsIgnored() async throws {
        let r = rig(.fifteen)
        try await r.session.start()
        var c = StopCommand(); c.at = Date().addingTimeInterval(-10)
        r.store.stopCommand = c
        r.session.keyboardStopListening()
        XCTAssertEqual(r.session.state, .listening)
        XCTAssertNil(r.store.stopCommand)
    }

    func testKeyboardShowsNoListeningChipForAnExpiredSession() {
        let store = tempStore()
        var s = SessionState(); s.listening = true; s.expiresAt = Date().addingTimeInterval(-1); store.session = s
        let model = KeyboardModel()
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: store)
        XCTAssertFalse(model.listening)
        model.statusTapped()
        XCTAssertEqual(model.phase, .keys)
    }

    // MARK: Start confirmation and quick Finish

    func testMicTapShowsStartingUntilTheAppConfirmsCapture() async {
        let r = rig(.fifteen)
        try? await r.session.start()
        let model = KeyboardModel()
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        model.micTapped()
        XCTAssertEqual(model.phase, .starting)
        await r.session.beginDictation(source: .keyboard)
        model.sessionChanged()
        XCTAssertEqual(model.phase, .talking)
    }

    /// The state note was missed: the start timeout re-reads session.json and finds the capture instead of opening Murmur.
    func testStartTimeoutRereadsStateBeforeGivingUp() async {
        let r = rig(.fifteen)
        try? await r.session.start()
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel()
        model.attach(host: host, store: r.store)
        model.micTapped()
        await r.session.beginDictation(source: .keyboard)
        model.checkStart()
        XCTAssertEqual(model.phase, .talking)
        XCTAssertTrue(host.opened.isEmpty)
    }

    /// A stale "listening" flag (app killed): nothing confirms capture, so the keyboard cancels and opens Murmur.
    func testStaleListeningFlagOpensMurmurAfterTheStartTimeout() {
        let store = tempStore()
        var s = SessionState(); s.listening = true; store.session = s
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel()
        model.attach(host: host, store: store)
        model.micTapped()
        let req = store.request?.id
        model.checkStart()
        XCTAssertEqual(host.opened, [URL(string: "murmur://listen")!])
        XCTAssertEqual(store.command, KeyboardCommand(request: req!, finish: false).with(at: store.command?.at))
        XCTAssertEqual(model.phase, .off)   // the fake host cannot open apps
    }

    /// Regression: a quick Finish on a stale flag used to skip the start check and spin for 90 s.
    func testQuickFinishOnAStaleFlagOpensMurmurInsteadOfWaiting() {
        let store = tempStore()
        var s = SessionState(); s.listening = true; store.session = s
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel()
        model.attach(host: host, store: store)
        model.micTapped()
        model.finishTapped()
        XCTAssertEqual(model.phase, .starting)
        XCTAssertTrue(model.finishQueued)
        XCTAssertNil(store.command, "finish sent before the app confirmed capture")
        model.checkStart()
        XCTAssertNotEqual(model.phase, .processing)
        XCTAssertEqual(host.opened.count, 1)
    }

    /// A quick Finish on a live session is held until capture is confirmed, then sent and answered.
    func testQuickFinishIsSentOnceCaptureIsConfirmed() async throws {
        let r = rig(.fifteen)
        try await r.session.start()
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel()
        model.attach(host: host, store: r.store)
        model.micTapped()
        let req = try XCTUnwrap(r.store.request?.id)
        model.finishTapped()
        XCTAssertNil(r.store.command)

        await r.session.beginDictation(source: .keyboard)
        model.sessionChanged()
        XCTAssertEqual(model.phase, .processing)
        XCTAssertEqual(r.store.command?.request, req)
        XCTAssertEqual(r.store.command?.finish, true)
        r.session.keyboardCommand(finish: true)
        await waitUntil { r.session.state == .listening }
        model.resultReady()
        XCTAssertEqual(host.inserted, ["Test."])
    }

    // MARK: Processing re-reads

    private func processing(_ store: SharedStore) -> (KeyboardModel, FakeKeyboardHost, UUID) {
        var s = SessionState(); s.listening = true; store.session = s
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel()
        model.attach(host: host, store: store)
        model.micTapped()
        let req = store.request!.id
        s.dictating = true; s.request = req; s.updatedAt = Date(); store.session = s
        model.sessionChanged()
        model.finishTapped()
        s.dictating = false; s.updatedAt = Date(); store.session = s   // the app is processing this request
        return (model, host, req)
    }

    func testProcessingKeepsWaitingWhileTheAppWorksOnTheRequest() {
        let store = tempStore()
        let (model, _, _) = processing(store)
        XCTAssertEqual(model.phase, .processing)
        model.checkProcessing()
        XCTAssertEqual(model.phase, .processing)
    }

    /// After the keyboard gave up, a late answer for its own request is offered with a confirmation, never typed
    /// straight in (the user may have typed it meanwhile), and an answer older than the pending lifetime is not offered.
    func testLateAnswerAfterGivingUpAsksFirstAndOnlyWhileFresh() {
        let store = tempStore()
        let (model, host, req) = processing(store)
        model.checkProcessing(now: Date().addingTimeInterval(KeyboardModel.sessionFreshness + 1))
        guard case .failed = model.phase else { return XCTFail("expected the give-up panel, got \(model.phase)") }

        var stale = DictationResult(raw: "late", cleaned: "Late.", style: .polish)
        stale.request = req; stale.at = Date().addingTimeInterval(-DeliveryContract.pendingLifetime - 1)
        store.pending = stale
        model.resultReady()
        guard case .failed = model.phase else { return XCTFail("an expired answer is not offered, got \(model.phase)") }

        var late = DictationResult(raw: "late", cleaned: "Late.", style: .polish)
        late.request = req
        store.pending = late
        model.resultReady()
        XCTAssertEqual(model.phase, .confirm)
        XCTAssertTrue(host.inserted.isEmpty)
        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Late."])
        XCTAssertNil(store.request)
    }

    func testProcessingGivesUpAsSoonAsTheHeartbeatGoesStale() {
        let store = tempStore()
        let (model, _, _) = processing(store)
        model.checkProcessing(now: Date().addingTimeInterval(KeyboardModel.sessionFreshness + 1))
        XCTAssertEqual(model.phase, .failed("Murmur stopped before answering. Check History."))
    }

    func testProcessingGivesUpWhenTheAppDropsTheRequest() {
        let store = tempStore()
        let (model, _, _) = processing(store)
        var s = store.session; s.request = nil; s.updatedAt = Date(); store.session = s   // stopped or moved on, no answer
        model.checkProcessing()
        XCTAssertEqual(model.phase, .failed("Murmur stopped before answering. Check History."))
    }

    func testProcessingRereadFindsAnAnswerWhoseNoteWasMissed() {
        let store = tempStore()
        let (model, host, req) = processing(store)
        var result = DictationResult(raw: "hello", cleaned: "Hello.", style: .polish)
        result.request = req
        store.pending = result
        var s = store.session; s.request = nil; store.session = s
        model.checkProcessing()
        XCTAssertEqual(host.inserted, ["Hello."])
    }
}

private extension KeyboardCommand {
    func with(at: Date?) -> KeyboardCommand { var c = self; if let at { c.at = at }; return c }
}
