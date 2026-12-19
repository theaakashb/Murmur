import XCTest
@testable import Murmur

private final class StubCleaner: CleanupEngine, @unchecked Sendable {
    var reply: @Sendable (String) throws -> String
    var loadError: Error?
    private let lock = NSLock()
    private var _loads = 0, _cleans = 0, _gpuLayers: [Int] = []
    var loads: Int { lock.lock(); defer { lock.unlock() }; return _loads }
    var cleans: Int { lock.lock(); defer { lock.unlock() }; return _cleans }
    var gpuLayers: [Int] { lock.lock(); defer { lock.unlock() }; return _gpuLayers }
    init(reply: @escaping @Sendable (String) throws -> String) { self.reply = reply }
    func load(model: URL, gpuLayers: Int) async throws {
        lock.lock(); _loads += 1; _gpuLayers.append(gpuLayers); lock.unlock()
        if let loadError { throw loadError }
    }
    func clean(_ text: String, style: Style) async throws -> (String, CleanupStats) {
        lock.lock(); _cleans += 1; lock.unlock()
        return (try reply(text), CleanupStats())
    }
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
        XCTAssertFalse(DictationCleanup.settings(.tidy, options: nil).trusted)
        XCTAssertFalse(DictationCleanup.settings(.strict, options: .standard).trusted)
        XCTAssertTrue(DictationCleanup.settings(.polish, options: .standard).trusted)
        XCTAssertTrue(DictationCleanup.settings(.professional, options: .standard).trusted)
        XCTAssertTrue(DictationCleanup.settings(.strict, options: .standard).options.polish)
        XCTAssertTrue(DictationCleanup.settings(.professional, options: .standard).options.professional)
        XCTAssertTrue(DictationCleanup.settings(.professional, options: .standard).options.polish)
    }

    /// Regression (follow-up 6): Tidy is every rule through the local rules alone — the cleanup model is never
    /// loaded, or even looked up, and the words are still cleaned.
    func testTidyAppliesEveryRuleWithoutEverLoadingTheModel() async throws {
        let cleaner = StubCleaner { _ in "Changed." }
        var modelLookups = 0
        let cleanup = DictationCleanup(cleaner: cleaner, modelURL: { modelLookups += 1; return someModel })
        let out = try await cleanup.cleanup(raw: "Um, please send the report.", style: .tidy)
        XCTAssertEqual(out, "Please send the report.", "Tidy did not apply the local rules")
        XCTAssertEqual(cleaner.loads, 0, "Tidy loaded the cleanup model")
        XCTAssertEqual(cleaner.cleans, 0, "Tidy ran the cleanup model")
        XCTAssertEqual(modelLookups, 0, "Tidy even looked for the cleanup model")
        await cleanup.warm(style: .tidy)
        XCTAssertEqual(cleaner.loads, 0, "warming a Tidy dictation loaded the cleanup model")
        XCTAssertEqual(DictationCleanup.settings(.tidy, options: nil).options, .standard, "Tidy does not run every rule")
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

    /// When the cleanup model is unavailable the local rules alone clean the text instead of failing the dictation.
    func testMissingModelFallsBackToLocalRules() async throws {
        let cleaner = StubCleaner { $0 }
        let cleanup = DictationCleanup(cleaner: cleaner, modelURL: { nil })
        let out = try await cleanup.cleanup(raw: "Um, please send the report.", style: .polish)
        XCTAssertEqual(out, "Please send the report.")
        XCTAssertEqual(cleaner.loads, 0)
        XCTAssertEqual(cleaner.cleans, 0)
    }

    /// A model that cannot load also falls back to the local rules, and the next call retries the load.
    func testLoadFailureFallsBackToLocalRules() async throws {
        let cleaner = StubCleaner { _ in "Please send the report." }
        cleaner.loadError = Failing()
        let cleanup = DictationCleanup(cleaner: cleaner, modelURL: { someModel })
        let out = try await cleanup.cleanup(raw: "Um, please send the report.", style: .polish)
        XCTAssertEqual(out, "Please send the report.")
        XCTAssertEqual(cleaner.loads, 1)
        XCTAssertEqual(cleaner.cleans, 0)
        cleaner.loadError = nil
        let cleaned = try await cleanup.cleanup(raw: "Um, please send the report.", style: .polish)
        XCTAssertEqual(cleaned, "Please send the report.")
        XCTAssertEqual(cleaner.loads, 2)
        XCTAssertEqual(cleaner.cleans, 1)
    }

    /// On a phone that cannot run the cleanup model, every style takes the local rules and the model is never looked for or loaded.
    func testUnsupportedPhoneNeverLooksForOrLoadsTheCleanupModel() async throws {
        let cleaner = StubCleaner { _ in "Changed." }
        var modelLookups = 0
        let cleanup = DictationCleanup(cleaner: cleaner, modelURL: { modelLookups += 1; return someModel }, supported: { false })
        let out = try await cleanup.cleanup(raw: "Um, please send the report.", style: .professional)
        XCTAssertEqual(out, "Please send the report.", "the local rules did not clean the text")
        XCTAssertEqual(cleaner.loads, 0, "an unsupported phone loaded the cleanup model")
        XCTAssertEqual(cleaner.cleans, 0)
        XCTAssertEqual(modelLookups, 0, "an unsupported phone even looked for the cleanup model")
        await cleanup.warm(style: .polish)
        XCTAssertEqual(cleaner.loads, 0, "warming on an unsupported phone loaded the cleanup model")
        let ready = await cleanup.prepareModel()
        XCTAssertFalse(ready)
        XCTAssertEqual(cleaner.loads, 0)
        XCTAssertEqual(modelLookups, 0)
    }

    /// The guide asks whether cleanup can run before previewing, so it can offer Tidy when it cannot.
    func testPrepareModelReportsUnavailableAndLoadsOnCPUWhenPresent() async {
        let missing = DictationCleanup(cleaner: StubCleaner { $0 }, modelURL: { nil })
        let available = await missing.prepareModel()
        XCTAssertFalse(available)

        let cleaner = StubCleaner { $0 }
        let present = DictationCleanup(cleaner: cleaner, modelURL: { someModel })
        let loaded = await present.prepareModel()
        XCTAssertTrue(loaded)
        XCTAssertEqual(cleaner.gpuLayers, [0])
    }

    /// Cleanup stays on CPU: the model loads with zero GPU layers (Metal fails in the background on the phone).
    func testCleanupLoadsOnCPU() async throws {
        let cleaner = StubCleaner { _ in "Please send the report." }
        let cleanup = DictationCleanup(cleaner: cleaner, modelURL: { someModel })
        let out = try await cleanup.cleanup(raw: "um please send the report", style: .polish)
        XCTAssertEqual(out, "Please send the report.")
        XCTAssertEqual(cleaner.gpuLayers, [0])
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
