import XCTest
@testable import Murmur

final class RecordingArchiveTests: XCTestCase {
    func testRecordingSurvivesReopeningUntilDiscarded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = RecordingArchive(directory: dir)
        let (id, file) = try archive.create()
        let samples: [Float] = [0.1, -0.2, 0.3]
        try samples.withUnsafeBufferPointer { try file.write(contentsOf: Data(buffer: $0)) }
        try file.close()
        let reopened = RecordingArchive(directory: dir)
        XCTAssertEqual(try reopened.recordings(), [id])
        XCTAssertEqual(try reopened.samples(id), samples)
        try reopened.discard(id)
        XCTAssertTrue(try reopened.recordings().isEmpty)
    }

    func testCorruptRecordingIsNotDiscarded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = RecordingArchive(directory: dir)
        let (id, file) = try archive.create()
        try file.write(contentsOf: Data([1]))
        try file.close()
        XCTAssertThrowsError(try archive.samples(id))
        XCTAssertEqual(try archive.recordings(), [id])
    }
}
