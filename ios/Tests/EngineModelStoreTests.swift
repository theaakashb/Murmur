import XCTest
@testable import Murmur

final class EngineModelStoreTests: XCTestCase {
    func testPinsAreFullyPinned() {
        for id in ModelID.allCases {
            let pin = ModelStore.pins[id]!
            XCTAssertEqual(pin.sha256.count, 64)
            XCTAssertEqual(pin.revision.count, 40)
            XCTAssertTrue(pin.url.absoluteString.contains("/resolve/\(pin.revision)/"))
        }
    }

    func testSHA256OfKnownBytes() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try ModelStore.sha256(of: file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @MainActor func testLocalURLOnlyWhenPresent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ModelStore(directory: dir)
        XCTAssertNil(store.localURL(.murmurCleanupQ8))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: dir.appendingPathComponent(ModelStore.pins[.murmurCleanupQ8]!.file))
        XCTAssertNotNil(store.localURL(.murmurCleanupQ8))
    }
}
