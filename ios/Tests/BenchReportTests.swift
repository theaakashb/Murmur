import XCTest
@testable import Murmur

final class BenchReportTests: XCTestCase {
    func testJSONRoundTripKeepsErrorsAndValues() throws {
        var r = BenchReport(device: "iPhone0,0", ios: "26.0", build: "1 (1)", date: Date(timeIntervalSince1970: 0), phase: "background", sessionAliveSec: 42)
        r.entries = [BenchEntry(name: "a", values: ["rtf": 0.1]), BenchEntry(name: "metal", error: "no device")]
        XCTAssertEqual(try BenchReport.decode(r.json()), r)
    }
    func testTableListsErrorsAndSortedMetrics() {
        var r = BenchReport(device: "d", ios: "26", build: "b", date: Date(), phase: "foreground")
        r.entries = [BenchEntry(name: "x", values: ["b": 2, "a": 1]), BenchEntry(name: "y", error: "boom")]
        XCTAssertTrue(r.table().contains("x: a=1.00 b=2.00"))
        XCTAssertTrue(r.table().contains("y: ERROR boom"))
    }
    func testMath() {
        XCTAssertEqual(BenchMath.rtf(processing: 1, audio: 4), 0.25)
        XCTAssertEqual(BenchMath.rtf(processing: 1, audio: 0), 0)
        XCTAssertEqual(BenchMath.median([3, 1, 2]), 2)
        XCTAssertEqual(BenchMath.median([1, 2, 3, 4]), 2.5)
        XCTAssertEqual(BenchMath.mb(1_048_576), 1)
    }
}
