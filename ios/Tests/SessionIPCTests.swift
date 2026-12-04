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
        let session = ListeningSession(store: s, copy: { copied = $0 }, pipeline: { FakePipeline() })
        await session.process(samples: speech, source: .keyboard)
        XCTAssertEqual(s.pending?.cleaned, "Hello there.")
        XCTAssertEqual(s.history.count, 1)
        XCTAssertNil(copied)
        XCTAssertEqual(session.lastResult?.cleaned, "Hello there.")
    }

    func testAppResultGoesToClipboardAndHistoryNotPending() async {
        let s = store(); var copied: String?
        let session = ListeningSession(store: s, copy: { copied = $0 }, pipeline: { FakePipeline() })
        await session.process(samples: speech, source: .app)
        XCTAssertEqual(copied, "Hello there.")
        XCTAssertNil(s.pending)
        XCTAssertEqual(s.history.count, 1)
    }

    func testTooShortOrEmptyResultSavesNothing() async {
        let s = store()
        let session = ListeningSession(store: s, copy: { _ in }, pipeline: { FakePipeline(cleaned: "  ") })
        await session.process(samples: [0.1], source: .keyboard)
        await session.process(samples: speech, source: .keyboard)
        XCTAssertTrue(s.history.isEmpty)
        XCTAssertNil(s.pending)
        XCTAssertEqual(session.lastError, "Nothing heard. Try again.")
    }

    func testMissingPipelineReportsError() async {
        let session = ListeningSession(store: store(), copy: { _ in }, pipeline: { nil })
        await session.process(samples: speech, source: .app)
        XCTAssertNotNil(session.lastError)
    }

    func testInitClearsStaleListeningFlag() {
        let s = store()
        var v = SessionState(); v.listening = true; v.dictating = true; s.session = v
        _ = ListeningSession(store: s, copy: { _ in }, pipeline: { nil })
        XCTAssertFalse(s.session.listening)
        XCTAssertFalse(s.session.dictating)
    }
}
