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

    /// The stay-ready note must stay truthful: the microphone is open (orange dot) and only a 0.5 s pre-roll is kept.
    func testStayReadyNoteDoesNotClaimTheMicIsOff() {
        let note = SettingsCopy.stayReadyNote
        XCTAssertTrue(note.contains("microphone stays open"))
        XCTAssertTrue(note.contains("orange dot"))
        XCTAssertTrue(note.contains("half second"))
        for claim in ["microphone is off", "mic is off", "not listening", "never uses the microphone"] {
            XCTAssertFalse(note.lowercased().contains(claim), claim)
        }
    }

    /// Idle-ready Live Activity says "ready", never "listening", and shows no countdown even with a deadline;
    /// recording is only claimed while dictating.
    func testLiveActivityCallsIdleReady() {
        var s = ListeningActivityAttributes.ContentState(expiresAt: Date().addingTimeInterval(300), dictating: false, speechReadiness: .ready)
        for coldStart in [false, true] {
            let p = ListeningActivityPresentation(state: s, coldStart: coldStart)
            XCTAssertEqual(p.title, "Murmur is ready")
            XCTAssertEqual(p.detail, .listening, "a deadline must not bring the countdown back")
            XCTAssertEqual(p.action, .stop)
            XCTAssertEqual(p.compactSymbol, "waveform")
            XCTAssertNotEqual(p.compactSymbol, "ear", "no ear icon: idle is ready, not listening")
        }
        s.dictating = true
        let recording = ListeningActivityPresentation(state: s, coldStart: false)
        XCTAssertEqual(recording.detail, .recording)
        XCTAssertNotEqual(recording.compactSymbol, "waveform", "recording stays distinct from ready")
    }
}
