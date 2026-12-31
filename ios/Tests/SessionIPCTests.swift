import XCTest
@testable import Murmur

private struct FakePipeline: DictationPipeline {
    var cleaned = "Hello there."
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        DictationResult(raw: "hello there", cleaned: cleaned, style: style)
    }
}

@MainActor
final class SessionIPCTests: XCTestCase {
    private func store() -> SharedStore { SharedStore(dir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) }
    private let speech = [Float](repeating: 0.1, count: 8_000)

    func testKeyboardResultGoesToPendingAndHistoryNotClipboard() async {
        let s = store(); var copied: String?
        let session = ListeningSession(store: s, copy: { copied = $0 }, pipeline: { FakePipeline() }, live: RecordingLiveActivity())
        await session.process(samples: speech, source: .keyboard)
        XCTAssertEqual(s.pending?.cleaned, "Hello there.")
        XCTAssertEqual(s.history.count, 1)
        XCTAssertNil(copied)
        XCTAssertEqual(session.lastResult?.cleaned, "Hello there.")
    }

    func testAppResultGoesToClipboardAndHistoryNotPending() async {
        let s = store(); var copied: String?
        let session = ListeningSession(store: s, copy: { copied = $0 }, pipeline: { FakePipeline() }, live: RecordingLiveActivity())
        await session.process(samples: speech, source: .app)
        XCTAssertEqual(copied, "Hello there.")
        XCTAssertNil(s.pending)
        XCTAssertEqual(s.history.count, 1)
    }

    func testTooShortOrEmptyResultSavesNothing() async {
        let s = store()
        let session = ListeningSession(store: s, copy: { _ in }, pipeline: { FakePipeline(cleaned: "  ") }, live: RecordingLiveActivity())
        await session.process(samples: [0.1], source: .keyboard)
        await session.process(samples: speech, source: .keyboard)
        XCTAssertTrue(s.history.isEmpty)
        XCTAssertNil(s.pending)
        XCTAssertEqual(session.lastError, "Nothing heard. Try again.")
    }

    func testMissingPipelineReportsError() async {
        let session = ListeningSession(store: store(), copy: { _ in }, pipeline: { nil }, live: RecordingLiveActivity())
        await session.process(samples: speech, source: .app)
        XCTAssertNotNil(session.lastError)
    }

    func testKeyboardResultCarriesRequestIDAndFailureIsReported() async {
        let s = store(); let req = UUID()
        let session = ListeningSession(store: s, copy: { _ in }, pipeline: { FakePipeline() }, live: RecordingLiveActivity())
        await session.process(samples: speech, source: .keyboard, request: req)
        XCTAssertEqual(s.pending?.request, req)
        let bad = ListeningSession(store: s, copy: { _ in }, pipeline: { nil }, live: RecordingLiveActivity())
        await bad.process(samples: speech, source: .keyboard, request: req)
        XCTAssertEqual(s.pending?.request, req)
        XCTAssertNotNil(s.pending?.failure)
    }

    func testStopDuringProcessingDropsTheOldResult() async {
        let s = store()
        let session = ListeningSession(store: s, copy: { _ in }, pipeline: { SlowPipeline() }, live: RecordingLiveActivity())
        let t = Task { await session.process(samples: speech, source: .keyboard, request: UUID()) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        session.stop()
        await t.value
        XCTAssertNil(s.pending)
        XCTAssertTrue(s.history.isEmpty)
    }

    func testUnreadPendingExpires() {
        let s = store()
        let session = ListeningSession(store: s, copy: { _ in }, pipeline: { nil }, live: RecordingLiveActivity())
        s.pending = DictationResult(raw: "a", cleaned: "A", style: .polish)
        session.expirePending(now: Date())
        XCTAssertNotNil(s.pending)
        session.expirePending(now: Date().addingTimeInterval(400))
        XCTAssertNil(s.pending)
    }

    func testInitClearsStaleListeningFlag() {
        let s = store()
        var v = SessionState(); v.listening = true; v.dictating = true; s.session = v
        _ = ListeningSession(store: s, copy: { _ in }, pipeline: { nil }, live: RecordingLiveActivity())
        XCTAssertFalse(s.session.listening)
        XCTAssertFalse(s.session.dictating)
    }
}

@MainActor
final class RecordingRecoveryTests: XCTestCase {
    func testFailedProcessingKeepsAudioForRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let (id, handle) = try archive.create()
        let samples = [Float](repeating: 0.1, count: 8_000)
        try samples.withUnsafeBufferPointer { try handle.write(contentsOf: Data(buffer: $0)) }
        try handle.close()
        let session = ListeningSession(store: SharedStore(dir: root.appendingPathComponent("shared")), archive: archive, copy: { _ in }, pipeline: { nil }, live: RecordingLiveActivity())
        await session.process(samples: samples, source: .app, recording: id)
        XCTAssertEqual(try archive.samples(id), samples)
        XCTAssertNotNil(session.lastError)
    }
    func testKeyboardAcknowledgementRemovesOnlyDeliveredRecording() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let (delivered, one) = try archive.create(); try one.close()
        let (other, two) = try archive.create(); try two.close()
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { nil }, live: RecordingLiveActivity())
        let request = UUID()
        store.writeDeliveryRecord(DeliveryAck(request: request, result: delivered))
        // An acknowledgement that names another result or another request releases nothing.
        store.writeAck(DeliveryAck(request: request, result: other))
        session.acknowledgeDeliveries()
        await session.recoveryScanned()
        XCTAssertEqual(Set(try archive.recordings()), Set([delivered, other]))
        store.writeAck(DeliveryAck(request: UUID(), result: delivered))
        session.acknowledgeDeliveries()
        await session.recoveryScanned()
        XCTAssertEqual(Set(try archive.recordings()), Set([delivered, other]))
        store.writeAck(DeliveryAck(request: request, result: delivered))
        session.acknowledgeDeliveries()
        await session.recoveryScanned()
        XCTAssertEqual(Set(try archive.recordings()), Set([other]))
        XCTAssertNil(store.readDeliveryRecord(recording: delivered))
        XCTAssertNil(store.readAck(request: request))
    }

    func testFailedWriteRecoveryUsesFullMemoryInsteadOfPartialFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let (id, handle) = try archive.create()
        try handle.write(contentsOf: Data([0, 0, 0, 0])); try handle.close()
        let delivered = expectation(description: "recovered")
        let samples = [Float](repeating: 0.1, count: 8_000)
        let session = ListeningSession(store: SharedStore(dir: root.appendingPathComponent("shared")), archive: archive, copy: { _ in delivered.fulfill() }, pipeline: { SampleCheckingPipeline(expected: samples) }, live: RecordingLiveActivity())
        session.retainFailedRecording(id: id, samples: samples)
        session.retryRecording(id)
        await fulfillment(of: [delivered], timeout: 5)
        XCTAssertNil(session.volatileRecording)
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path(id).path))
    }

}

private struct SlowPipeline: DictationPipeline {
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        try await Task.sleep(nanoseconds: 300_000_000)   // ignores cancellation on purpose via the catch below
        return DictationResult(raw: "old", cleaned: "Old.", style: style)
    }
}

private struct SampleCheckingPipeline: DictationPipeline {
    let expected: [Float]
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        XCTAssertEqual(samples, expected)
        return DictationResult(raw: "sample", cleaned: "Sample.", style: style)
    }
}
