import XCTest
@testable import Murmur

final class SharedStoreTests: XCTestCase {
    func testPendingRoundTrip() {
        let s = SharedStore(dir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        s.pending = DictationResult(raw: "one two", cleaned: "One two.", style: .polish)
        XCTAssertEqual(s.pending?.cleaned, "One two.")
        s.pending = nil
        XCTAssertNil(s.pending)
    }
}
