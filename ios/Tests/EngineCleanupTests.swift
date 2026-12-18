import XCTest
@testable import Murmur

private struct StubCleaner: CleanupEngine {
    var reply: @Sendable (String) throws -> String
    func load(model: URL, gpuLayers: Int) async throws {}
    func clean(_ text: String, style: Style) async throws -> (String, CleanupStats) { (try reply(text), CleanupStats()) }
    func unload() {}
}
private struct Failing: Error {}
private let someModel = URL(fileURLWithPath: "/tmp/stub.gguf")

final class EngineCleanupTests: XCTestCase {
    private struct Entry: Decodable { var id: String; var input: String; var options: CleanupOptions; var expected: String }

    /// The Mac's corpus check (app/check_cleanup.swift) measured 412 of 426 exact through the guard; the same shared code must not do worse here.
    func testRuleCleanerParityOnSharedCorpus() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "cleanup-corpus", withExtension: "json"))
        let corpus = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
        XCTAssertEqual(corpus.count, 426)
        var exact = 0
        for e in corpus {
            switch CleanupPipeline.process(raw: e.input, options: e.options, cleaner: RuleCleaner()) {
            case .cleaned(let t), .unchanged(let t): if t == e.expected { exact += 1 }
            case .rejected: break
            }
        }
        XCTAssertGreaterThanOrEqual(exact, 412)
    }

    func testRuleCleanerRemovesFillers() throws {
        let out = try RuleCleaner().clean("Um, please send the report.", options: CleanupOptions(fillers: true, corrections: false, lists: false))
        XCTAssertEqual(out, "Please send the report.")
    }

    func testTrustFollowsTheMacPolicy() {
        XCTAssertFalse(DictationCleanup.settings(.strict, options: .standard).trusted)
        XCTAssertTrue(DictationCleanup.settings(.polish, options: .standard).trusted)
        XCTAssertTrue(DictationCleanup.settings(.professional, options: .standard).trusted)
        XCTAssertTrue(DictationCleanup.settings(.strict, options: .standard).options.polish)
        XCTAssertTrue(DictationCleanup.settings(.professional, options: .standard).options.professional)
        XCTAssertTrue(DictationCleanup.settings(.professional, options: .standard).options.polish)
    }

    func testNaturalWithEverySwitchOffKeepsTheWords() async throws {
        let cleanup = DictationCleanup(cleaner: StubCleaner { _ in "Changed." }, modelURL: { someModel }, options: { .allOff })
        let out = try await cleanup.cleanup(raw: "um hello", style: .strict)
        XCTAssertEqual(out, "um hello")
        XCTAssertFalse(DictationCleanup.settings(.strict, options: .allOff).options.anyEnabled)
        XCTAssertFalse(DictationCleanup.settings(.strict, options: .allOff).trusted)
    }

    func testPolishOverEverySwitchOffRestoresTheStandardEdits() {
        let s = DictationCleanup.settings(.polish, options: .allOff)
        XCTAssertEqual(s.options, CleanupOptions(fillers: true, corrections: true, lists: true, punctuation: true, polish: true, spoken: true))
        XCTAssertTrue(s.trusted)
    }

    func testProfessionalDriftCheckHoldsAnExpandedWord() async throws {
        let cleanup = DictationCleanup(cleaner: StubCleaner { _ in "We shipped the repositories today." }, modelURL: { someModel })
        let out = try await cleanup.cleanup(raw: "we shipped the repos today", style: .professional, options: .standard)
        XCTAssertFalse(out.contains("repositories"))
        XCTAssertTrue(out.lowercased().contains("repos"))
    }

    func testAcceptedModelOutputIsUsed() async throws {
        let cleanup = DictationCleanup(cleaner: StubCleaner { _ in "Please send the report." }, modelURL: { someModel })
        let out = try await cleanup.cleanup(raw: "um please send the report", style: .polish)
        XCTAssertEqual(out, "Please send the report.")
    }

    func testAnswerIsHeldAndLocalRulesUsed() async throws {
        let cleanup = DictationCleanup(cleaner: StubCleaner { _ in "The capital of France is Paris, a city of about two million people living along the river Seine." }, modelURL: { someModel })
        let out = try await cleanup.cleanup(raw: "what is the capital of France", style: .polish)
        XCTAssertFalse(out.contains("Paris"))
        XCTAssertTrue(out.lowercased().contains("capital of france"))
    }

    /// With the punctuation switch off, a rejected model output transfers none of its punctuation or capitals onto the
    /// local rules' text, matching the Mac (Processing.providerClean); the capital M is the local filler rule's own.
    func testRejectedOutputTransfersNoPunctuationWhenTheSwitchIsOff() async throws {
        let options = CleanupOptions(fillers: true, corrections: true, lists: true, punctuation: false, spoken: true)
        let cleanup = DictationCleanup(cleaner: StubCleaner { _ in "Meet at six, Sam. Thanks." }, modelURL: { someModel }, options: { options })
        let out = try await cleanup.cleanup(raw: "um meet at five sam thanks", style: .strict)
        XCTAssertEqual(out, "Meet at five sam thanks")
    }

    func testNaturalIsGuardedInFull() async throws {
        let cleanup = DictationCleanup(cleaner: StubCleaner { _ in "Send it to Ana at 5 pm on Friday." }, modelURL: { someModel })
        let out = try await cleanup.cleanup(raw: "send it to ana", style: .strict)
        XCTAssertFalse(out.contains("5"))
    }

    func testModelFailureFallsBackToLocalRules() async throws {
        let cleanup = DictationCleanup(cleaner: StubCleaner { _ in throw Failing() }, modelURL: { someModel })
        let out = try await cleanup.cleanup(raw: "Um, please send the report.", style: .polish)
        XCTAssertEqual(out, "Please send the report.")
    }

    func testMissingModelThrows() async {
        let cleanup = DictationCleanup(cleaner: StubCleaner { $0 }, modelURL: { nil })
        do { _ = try await cleanup.cleanup(raw: "hello there", style: .polish); XCTFail("expected modelMissing") }
        catch { XCTAssertTrue(error is DictationCleanupError) }
    }

    func testBlankInputIsReturnedUntouched() async throws {
        let cleanup = DictationCleanup(cleaner: StubCleaner { _ in "x" }, modelURL: { nil })
        let out = try await cleanup.cleanup(raw: "  ", style: .polish)
        XCTAssertEqual(out, "  ")
    }

    func testHeaderMatchesWindowsHelper() {
        XCTAssertEqual(PromptHeader.make(tone: "formal", mode: "", terms: ["Murmur", "a;b"], selected: "", clipboard: "", window: ""),
                       "[tone: formal]\n[vocab: Murmur; a,b]\n")
        XCTAssertEqual(PromptHeader.make(tone: "casual", mode: "", terms: [], selected: "", clipboard: "", window: ""), "")
    }
}
