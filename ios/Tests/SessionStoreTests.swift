import XCTest
@testable import Murmur

final class SessionStoreTests: XCTestCase {
    func testSessionIsSharedAcrossStoreInstances() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = SharedStore(dir: dir)
        let reader = SharedStore(dir: dir)
        var state = SessionState()
        state.listening = true
        state.dictating = true
        state.style = .professional
        writer.session = state
        XCTAssertEqual(reader.session, state)
    }

    func testHistoryKeepsNewestTwoHundredEntries() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var store = SharedStore(dir: dir)
        for index in 0..<205 {
            store.append(DictationResult(raw: "Sample \(index)", cleaned: "Sample \(index)", style: .strict))
        }
        XCTAssertEqual(store.history.count, 200)
        XCTAssertEqual(store.history.first?.raw, "Sample 204")
        XCTAssertEqual(store.history.last?.raw, "Sample 5")
    }
}
