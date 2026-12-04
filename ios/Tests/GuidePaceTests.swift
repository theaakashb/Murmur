import XCTest
@testable import Murmur

final class GuidePaceTests: XCTestCase {
    func testPhoneAverageAndSampleCannotClaimPersonalWin() {
        let pace = GuidePace(text: "One two three four five", seconds: 2)
        XCTAssertEqual(pace.wpm, 36.2, accuracy: 0.001)
        XCTAssertTrue(pace.isWin)
        XCTAssertFalse(pace.isWin(sample: true))
    }

    func testGuideProgressPersistsDetailsAndChoices() {
        let suite = "guide-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var progress = WelcomeGuide.Progress()
        progress.uses = ["messages"]
        progress.more = true
        WelcomeGuide.save(progress, defaults)
        WelcomeGuide.acceptTerms(defaults)
        WelcomeGuide.save(.voice, defaults)
        XCTAssertEqual(WelcomeGuide.startPage(defaults), .voice)
        XCTAssertEqual(WelcomeGuide.progress(defaults), progress)
    }
}
