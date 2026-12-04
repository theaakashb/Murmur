import XCTest
@testable import Murmur

final class SessionPaceTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    func testIdleWindows() {
        XCTAssertEqual(ListeningPace.idleWindow(.five), 300)
        XCTAssertEqual(ListeningPace.idleWindow(.fifteen), 900)
        XCTAssertNil(ListeningPace.idleWindow(.always))
        XCTAssertNil(ListeningPace.expiry(keep: .always, lastActivity: t0))
        XCTAssertEqual(ListeningPace.idleWindow(.off), 60)
    }

    func testExpiryAndRemaining() {
        let e = ListeningPace.expiry(keep: .five, lastActivity: t0)!
        XCTAssertEqual(e, t0.addingTimeInterval(300))
        XCTAssertEqual(ListeningPace.remaining(expiresAt: e, now: t0.addingTimeInterval(28)), 272)
        XCTAssertEqual(ListeningPace.remaining(expiresAt: e, now: t0.addingTimeInterval(999)), 0)
        XCTAssertFalse(ListeningPace.isExpired(expiresAt: e, now: t0.addingTimeInterval(299)))
        XCTAssertTrue(ListeningPace.isExpired(expiresAt: e, now: e))
    }

    func testOffEndsAfterOneDictation() {
        XCTAssertTrue(ListeningPace.endsAfterDictation(.off))
        XCTAssertFalse(ListeningPace.endsAfterDictation(.five))
    }

    func testLabel() {
        XCTAssertEqual(ListeningPace.label(272), "4:32")
        XCTAssertEqual(ListeningPace.label(271.2), "4:32")
        XCTAssertEqual(ListeningPace.label(0), "0:00")
        XCTAssertEqual(ListeningPace.label(3600), "60:00")
    }

    func testStoredDefaultsToFifteenAndRoundTrips() {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        XCTAssertEqual(KeepListening.stored(d), .fifteen)
        d.set(60, forKey: KeepListening.defaultsKey)   // the removed 60-minute choice falls back to the default
        XCTAssertEqual(KeepListening.stored(d), .fifteen)
        KeepListening.off.store(d)
        XCTAssertEqual(KeepListening.stored(d), .off)
        KeepListening.always.store(d)
        XCTAssertEqual(KeepListening.stored(d), .always)
    }
}
