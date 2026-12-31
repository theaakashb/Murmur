import XCTest
@testable import Murmur

/// The keyboard's space, delete and return keys and its style picker.
@MainActor
final class KeyboardKeysTests: XCTestCase {
    private func store() -> SharedStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return SharedStore(dir: dir)
    }

    func testSpaceAndReturnTypeIntoTheField() {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: store())
        model.type(" ")
        model.type("\n")
        XCTAssertEqual(host.inserted, [" ", "\n"])
    }

    func testDeleteRemovesOneCharacterPerTap() {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        host.contextBeforeInput = "abc"
        model.attach(host: host, store: store())
        model.deleteDown(delay: 10, interval: 10)
        model.deleteUp()
        XCTAssertEqual(host.contextBeforeInput, "ab")
        model.backspace()   // VoiceOver's activation
        XCTAssertEqual(host.contextBeforeInput, "a")
    }

    func testDeleteRepeatsWhileHeldAndStopsOnRelease() async throws {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        host.contextBeforeInput = String(repeating: "x", count: 200)
        model.attach(host: host, store: store())
        model.deleteDown(delay: 0.05, interval: 0.01)
        model.deleteDown(delay: 0.05, interval: 0.01)   // a second touch-down while held starts no second repeater
        try await Task.sleep(nanoseconds: 300_000_000)
        model.deleteUp()
        let afterRelease = host.contextBeforeInput?.count ?? 0
        XCTAssertLessThan(afterRelease, 200 - 3, "held delete repeats")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(host.contextBeforeInput?.count, afterRelease, "release stops the repeat")
    }

    func testDetachStopsARepeatingDelete() async throws {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        host.contextBeforeInput = String(repeating: "x", count: 100)
        model.attach(host: host, store: store())
        model.deleteDown(delay: 0.02, interval: 0.01)
        model.detach(host: host)
        let left = host.contextBeforeInput?.count
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(host.contextBeforeInput?.count, left)
    }

    func testStylePickerOffersFourStylesAndSavesThePick() {
        let s = store()
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: s)
        XCTAssertEqual(model.availableStyles.map(\.chipTitle), ["Tidy", "Natural", "Polish", "Professional"])
        model.setStyle(.professional)
        XCTAssertEqual(model.style, .professional)
        XCTAssertEqual(s.session.style, .professional, "the next dictation uses the pick")
    }

    func testStylePickerIsTidyAloneWithoutCleanupSupport() {
        let s = store()
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { false })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: s)
        XCTAssertEqual(model.availableStyles, [.tidy])
        model.setStyle(.polish)
        XCTAssertEqual(model.style, .tidy)
        XCTAssertEqual(s.session.style, .tidy)
    }

    func testRecordTapStopsARepeatingDelete() async throws {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        host.contextBeforeInput = String(repeating: "x", count: 100)
        model.attach(host: host, store: store())
        model.deleteDown(delay: 0.02, interval: 0.01)
        model.micTapped()
        let left = host.contextBeforeInput?.count
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(host.contextBeforeInput?.count, left)
    }

    /// A model attached to a field with 100 characters and a delete already held in it.
    private func heldDelete() async throws -> (KeyboardModel, FakeKeyboardHost, SharedStore, UUID) {
        let s = store(), field = UUID()
        let model = KeyboardModel(coldStartEnabled: { true }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: field)
        host.contextBeforeInput = String(repeating: "x", count: 100)
        model.attach(host: host, store: s)
        model.deleteDown(delay: 0.02, interval: 0.01)
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertLessThan(host.contextBeforeInput?.count ?? 0, 99, "the held delete repeats")
        return (model, host, s, field)
    }

    private func assertNoMoreDeletes(_ host: FakeKeyboardHost, _ why: String) async throws {
        let left = host.contextBeforeInput
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(host.contextBeforeInput, left, why)
    }

    /// A recording started elsewhere (Control Center) is adopted while delete is held.
    func testAnAdoptedRecordingStopsARepeatingDelete() async throws {
        let (model, host, s, _) = try await heldDelete()
        let id = UUID()
        s.request = KeyboardRequest(id: id, field: nil)
        var state = SessionState(); state.listening = true; state.dictating = true; state.request = id; state.updatedAt = Date()
        s.session = state
        model.sessionChanged()
        XCTAssertEqual(model.phase, .talking)
        try await assertNoMoreDeletes(host, "no deletes under a dictation")
    }

    /// Text that arrives and goes straight in while delete is held is not deleted again.
    func testInsertedTextIsNotEatenByAHeldDelete() async throws {
        let (model, host, s, field) = try await heldDelete()
        let id = UUID()
        s.request = KeyboardRequest(id: id, field: field)
        var result = DictationResult(raw: "test", cleaned: "Test.", style: .tidy)
        result.request = id
        s.pending = result
        model.resultReady()
        XCTAssertEqual(model.phase, .keys)
        XCTAssertEqual(host.contextBeforeInput?.hasSuffix("Test."), true)
        try await assertNoMoreDeletes(host, "the inserted dictation stays whole")
    }

    func testAnotherFieldOrHostStopsARepeatingDelete() async throws {
        let (_, sameHost, _, _) = try await heldDelete()
        sameHost.documentIdentifier = UUID()
        try await assertNoMoreDeletes(sameHost, "a delete held in one field never deletes in another")

        let (model, _, s, _) = try await heldDelete()
        let next = FakeKeyboardHost(documentIdentifier: UUID())
        next.contextBeforeInput = "keep me"
        model.attach(host: next, store: s)
        try await assertNoMoreDeletes(next, "nor in another host")
        XCTAssertEqual(next.contextBeforeInput, "keep me")
    }

    func testKeysDoNothingOutsideTheIdleScreen() {
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        host.contextBeforeInput = "abc"
        model.attach(host: host, store: store())
        for phase in [KeyboardModel.Phase.starting, .talking, .processing, .confirm] {
            model.phase = phase
            model.type(" "); model.backspace(); model.deleteDown(); model.deleteUp()
        }
        XCTAssertEqual(host.contextBeforeInput, "abc")
    }

    /// The pick made on the keyboard reaches the app's pipeline, and the app's own writes keep it.
    func testStylePickedOnTheKeyboardIsUsedByTheNextDictation() async throws {
        let s = store()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let audio = FakeSessionAudio(); audio.samples = [Float](repeating: 0.1, count: 8_000)
        let archive = RecordingArchive(directory: s.dir.appendingPathComponent("audio"))
        let session = ListeningSession(store: s, archive: archive, copy: { _ in }, pipeline: { StylePipeline() }, audio: audio, defaults: defaults, live: RecordingLiveActivity())
        try await session.start()
        let model = KeyboardModel(coldStartEnabled: { false }, cleanupSupported: { true })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: s)
        model.setStyle(.professional)
        XCTAssertTrue(s.session.listening, "the pick leaves the app's session state alone")
        await session.beginForKeyboard()
        XCTAssertEqual(s.session.style, .professional, "the app's write keeps the pick")
        session.finishDictation()
        let deadline = Date().addingTimeInterval(5)
        while session.state == .processing, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(s.pending?.cleaned, "professional", "the pipeline ran in the picked style")
        session.stop()
    }
}

private struct StylePipeline: DictationPipeline {
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        DictationResult(raw: "test", cleaned: style.rawValue, style: style)
    }
}
