import AVFoundation
import XCTest
@testable import Murmur

private struct LockPipeline: DictationPipeline {
    var delay: UInt64 = 0
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        return DictationResult(raw: "said before the lock", cleaned: "Said before the lock.", style: style)
    }
}

/// The phone is locked mid-dictation started from the keyboard, with listening on. Each test runs in the real order:
/// the keyboard starts the dictation, the phone locks (the keyboard's view goes away and the audio session is
/// interrupted while the phone sleeps), the app saves the dictation, then the keyboard opens again.
@MainActor
final class LockInsertTests: XCTestCase {
    private let speech = [Float](repeating: 0.1, count: 8_000)

    private struct Rig {
        let store: SharedStore, archive: RecordingArchive, audio: FakeSessionAudio, session: ListeningSession
    }

    private func rig(delay: UInt64 = 0) async throws -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        KeepListening.fifteen.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let archive = RecordingArchive(directory: root.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = speech
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { LockPipeline(delay: delay) },
                                       audio: audio, defaults: defaults, live: RecordingLiveActivity())
        addTeardownBlock { @MainActor in session.stop() }
        try await session.start()
        return Rig(store: store, archive: archive, audio: audio, session: session)
    }

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// The keyboard's record-button tap, confirmed by the app: the keyboard shows Listening for its own request.
    private func startFromKeyboard(_ r: Rig, model: KeyboardModel, host: FakeKeyboardHost) async throws -> UUID {
        model.attach(host: host, store: r.store)
        model.micTapped()
        let req = try XCTUnwrap(r.store.request?.id)
        await r.session.beginDictation(source: .keyboard)
        model.sessionChanged()
        XCTAssertEqual(model.phase, .talking)
        XCTAssertEqual(r.store.session.request, req)
        return req
    }

    /// The phone locks: the keyboard's view goes away, and the audio session is interrupted while it sleeps and resumes
    /// after. The app keeps the dictation through it (Paused), as it does for any interruption that resumes.
    private func lockPhone(_ r: Rig, model: KeyboardModel, host: FakeKeyboardHost) async {
        model.detach(host: host)
        post(.began)
        await waitUntil { r.session.interrupted }
        XCTAssertEqual(r.session.state, .dictating, "the sleep keeps the dictation")
        post(.ended, options: .shouldResume)
        await waitUntil { !r.session.interrupted }
    }

    /// The lock tore the keyboard extension down: its model, and everything it remembered, is gone.
    private func tearDownExtension(_ model: inout KeyboardModel?, file: StaticString = #filePath, line: UInt = #line) {
        weak var gone = model
        model = nil
        XCTAssertNil(gone, "the old keyboard is still alive", file: file, line: line)
    }

    private func post(_ type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions = []) {
        var info: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
        if type == .ended { info[AVAudioSessionInterruptionOptionKey] = options.rawValue }
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: info)
    }

    /// Inserted once, acknowledged like any delivery, one History entry, and the recording the app kept for the keyboard
    /// released by that acknowledgement, so it never shows up for Recover.
    private func assertDeliveredOnce(_ r: Rig, req: UUID, host: FakeKeyboardHost, file: StaticString = #filePath, line: UInt = #line) async {
        XCTAssertEqual(host.inserted, ["Said before the lock."], "inserted once", file: file, line: line)
        XCTAssertNil(r.store.pending, file: file, line: line)
        XCTAssertNil(r.store.request, file: file, line: line)
        await assertReleased(r, req: req, file: file, line: line)
    }

    private func assertReleased(_ r: Rig, req: UUID, file: StaticString = #filePath, line: UInt = #line) async {
        let entries = r.store.history.filter { $0.request == req }
        XCTAssertEqual(entries.count, 1, "no second History entry", file: file, line: line)
        guard let recording = entries.first?.id else { return }
        r.session.acknowledgeDeliveries()
        await waitUntil { r.store.readDeliveryRecord(recording: recording) == nil }
        await r.session.recoveryScanned()
        XCTAssertNil(r.store.readDeliveryRecord(recording: recording), "the keyboard's acknowledgement released it", file: file, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: r.archive.path(recording).path), file: file, line: line)
        XCTAssertFalse(r.session.recoverable.contains(recording), file: file, line: line)
    }

    // MARK: Saved while locked

    /// The reported flow: the app saved the dictation while the phone was locked, and the keyboard opens again as a fresh
    /// extension in a field with a new identifier. It offers the saved text with a preview, asks, and inserts it once.
    func testDictationSavedWhileLockedIsOfferedOnceWhenTheKeyboardReopens() async throws {
        let r = try await rig()
        let field = UUID()
        let host = FakeKeyboardHost(documentIdentifier: field)
        var first: KeyboardModel? = KeyboardModel(coldStartEnabled: { false })
        let req = try await startFromKeyboard(r, model: first!, host: host)
        await lockPhone(r, model: first!, host: host)
        tearDownExtension(&first)

        // The app saves it while the keyboard is gone.
        r.session.finishDictation()
        await waitUntil { r.session.state == .listening }
        XCTAssertEqual(r.store.history.filter { $0.request == req }.count, 1)
        XCTAssertEqual(r.store.pending?.request, req)

        // Unlocked: the extension was torn down, and the text field comes back under a new identifier.
        let back = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel(coldStartEnabled: { false })
        model.attach(host: back, store: r.store)
        XCTAssertEqual(model.phase, .confirm, "the saved dictation is offered")
        XCTAssertEqual(model.confirmationText, "Said before the lock.", "with its preview")
        XCTAssertTrue(back.inserted.isEmpty, "never inserted without asking")
        XCTAssertTrue(r.store.keyboardLog.contains("reopened with \(KeyboardModel.short(req))"))

        model.confirmInsert()
        XCTAssertEqual(back.inserted, ["Said before the lock."])
        XCTAssertEqual(model.phase, .keys)

        // Opening the keyboard again, here or in a new extension, offers nothing more.
        model.attach(host: back, store: r.store)
        XCTAssertEqual(model.phase, .keys)
        let again = KeyboardModel(coldStartEnabled: { false })
        again.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        XCTAssertEqual(again.phase, .keys)
        await assertDeliveredOnce(r, req: req, host: back)
    }

    /// Discard in the offer releases the saved text like any Discard; History keeps its one entry.
    func testDiscardingTheOfferReleasesItAndKeepsHistory() async throws {
        let r = try await rig()
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        var first: KeyboardModel? = KeyboardModel(coldStartEnabled: { false })
        let req = try await startFromKeyboard(r, model: first!, host: host)
        await lockPhone(r, model: first!, host: host)
        tearDownExtension(&first)
        r.session.finishDictation()
        await waitUntil { r.session.state == .listening }

        let back = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel(coldStartEnabled: { false })
        model.attach(host: back, store: r.store)
        XCTAssertEqual(model.phase, .confirm)
        model.confirmDiscard()
        XCTAssertTrue(back.inserted.isEmpty)
        XCTAssertNil(r.store.pending)
        XCTAssertNil(r.store.request)
        await assertReleased(r, req: req)
        let again = KeyboardModel(coldStartEnabled: { false })
        again.attach(host: back, store: r.store)
        XCTAssertEqual(again.phase, .keys)
    }

    /// Only recent text is offered: past the 300 s lifetime it is released, not offered.
    func testSavedDictationOlderThanTheLifetimeIsNotOffered() async throws {
        let r = try await rig()
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        var first: KeyboardModel? = KeyboardModel(coldStartEnabled: { false })
        let req = try await startFromKeyboard(r, model: first!, host: host)
        await lockPhone(r, model: first!, host: host)
        tearDownExtension(&first)
        r.session.finishDictation()
        await waitUntil { r.session.state == .listening }
        var old = try XCTUnwrap(r.store.pending)
        old.at = Date().addingTimeInterval(-(DeliveryContract.pendingLifetime + 1))
        r.store.pending = old

        let back = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel(coldStartEnabled: { false })
        model.attach(host: back, store: r.store)
        XCTAssertEqual(model.phase, .keys)
        XCTAssertTrue(back.inserted.isEmpty)
        XCTAssertNil(r.store.pending, "expired text is released")
        await assertReleased(r, req: req)
    }

    /// A failure note for the interrupted request is not offered in another field.
    func testFailureForTheInterruptedRequestIsNotOfferedElsewhere() async throws {
        let r = try await rig()
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        var first: KeyboardModel? = KeyboardModel(coldStartEnabled: { false })
        _ = try await startFromKeyboard(r, model: first!, host: host)
        await lockPhone(r, model: first!, host: host)
        tearDownExtension(&first)
        r.audio.samples = []   // nothing heard
        r.session.finishDictation()
        await waitUntil { r.session.state == .listening }
        XCTAssertNotNil(r.store.pending?.failure)

        let model = KeyboardModel(coldStartEnabled: { false })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        XCTAssertEqual(model.phase, .keys)
    }

    // MARK: Still in flight after the lock (the stale "already recording")

    /// The extension was torn down by the lock while the app kept recording. Before, the fresh keyboard showed its keys and
    /// the mic answered "Murmur is already recording." until the app stopped on its own. Now it picks the recording up.
    func testFreshKeyboardAfterTheLockPicksUpTheRecordingInsteadOfAlreadyRecording() async throws {
        let r = try await rig()
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        var first: KeyboardModel? = KeyboardModel(coldStartEnabled: { false })
        let req = try await startFromKeyboard(r, model: first!, host: host)
        await lockPhone(r, model: first!, host: host)
        tearDownExtension(&first)
        XCTAssertEqual(r.session.state, .dictating, "the app is still recording for the keyboard")

        let back = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel(coldStartEnabled: { false })
        model.attach(host: back, store: r.store)
        XCTAssertEqual(model.phase, .talking, "the keyboard shows the recording it lost track of")
        model.micTapped()
        XCTAssertEqual(model.phase, .talking, "never \"already recording\" for its own dictation")
        XCTAssertEqual(r.store.request?.id, req)
        XCTAssertEqual(r.store.request?.field, back.documentIdentifier)
        XCTAssertEqual(r.store.request?.adopted, true)

        model.finishTapped()
        XCTAssertEqual(model.phase, .processing)
        r.session.keyboardCommand(finish: true)
        await waitUntil { r.store.pending?.request == req }
        model.resultReady()
        XCTAssertEqual(model.phase, .confirm)
        model.confirmInsert()
        await assertDeliveredOnce(r, req: req, host: back)
    }

    /// The same extension survived the lock but the field came back under a new identifier: the keyboard finishes the
    /// recording, waits for it, and offers it here. A record-button tap meanwhile never says "already recording".
    func testSameKeyboardInANewFieldFinishesAndOffersTheRecording() async throws {
        let r = try await rig(delay: 200_000_000)
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel(coldStartEnabled: { false })
        let req = try await startFromKeyboard(r, model: model, host: host)
        await lockPhone(r, model: model, host: host)

        host.documentIdentifier = UUID()
        model.attach(host: host, store: r.store)
        XCTAssertEqual(model.phase, .processing)
        XCTAssertEqual(r.store.command?.request, req)
        XCTAssertEqual(r.store.command?.finish, true)
        r.session.keyboardCommand(finish: true)
        XCTAssertEqual(r.session.state, .processing)
        model.micTapped()
        XCTAssertEqual(model.phase, .processing, "never \"already recording\" while its own dictation is written down")

        await waitUntil { r.store.pending?.request == req }
        model.resultReady()
        XCTAssertEqual(model.phase, .confirm)
        XCTAssertEqual(model.confirmationText, "Said before the lock.")
        model.confirmInsert()
        await assertDeliveredOnce(r, req: req, host: host)
    }

    /// The stale state itself: a keyboard already showing its keys (it opened before the app wrote the request back, or the
    /// user dismissed the panel) taps the mic while the app records its lost request. It picks it up instead of refusing.
    func testMicTapOnALostKeyboardRequestPicksItUp() async throws {
        let r = try await rig()
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        let first = KeyboardModel(coldStartEnabled: { false })
        let req = try await startFromKeyboard(r, model: first, host: host)
        first.dismissPanel()   // the keyboard no longer tracks it; the app still records it
        XCTAssertEqual(first.phase, .keys)
        first.micTapped()
        XCTAssertEqual(first.phase, .talking)
        XCTAssertEqual(r.store.request?.id, req)
    }

    /// "Murmur is already recording." stays for a recording that is not a keyboard request this keyboard can take.
    func testAlreadyRecordingStaysForSomeoneElsesRecording() async throws {
        let r = try await rig()
        r.store.request = KeyboardRequest(id: UUID(), field: UUID())
        await r.session.beginDictation(source: .keyboard)
        r.store.request = KeyboardRequest(id: UUID(), field: UUID())   // request.json no longer names the recording
        let model = KeyboardModel(coldStartEnabled: { false })
        model.attach(host: FakeKeyboardHost(documentIdentifier: UUID()), store: r.store)
        XCTAssertEqual(model.phase, .keys)
        model.micTapped()
        XCTAssertEqual(model.phase, .failed("Murmur is already recording."))
    }

    /// A Control Center recording the keyboard adopted while it was recording is not the keyboard's own: with the switch
    /// off, another field never takes it after it finished, as before.
    func testAdoptedControlRecordingWithTheSwitchOffIsNotTakenInAnotherField() async throws {
        let r = try await rig()
        let control = KeyboardRequest(id: UUID(), field: nil)
        r.store.request = control
        await r.session.beginDictation(source: .keyboard)
        let field = UUID()
        let host = FakeKeyboardHost(documentIdentifier: field)
        let model = KeyboardModel(coldStartEnabled: { false })
        model.attach(host: host, store: r.store)
        XCTAssertEqual(model.phase, .talking, "adopted while recording, as before")
        XCTAssertEqual(r.store.request?.adopted, true)

        model.detach(host: host)
        host.documentIdentifier = UUID()
        model.attach(host: host, store: r.store)
        XCTAssertEqual(model.phase, .keys)
        XCTAssertEqual(r.store.request?.field, field, "not moved to the new field")
        XCTAssertNil(r.store.request?.goBack)
        r.session.keyboardCommand(finish: true)
        await waitUntil { r.store.pending?.request == control.id }

        let other = KeyboardModel(coldStartEnabled: { false })
        let back = FakeKeyboardHost(documentIdentifier: UUID())
        other.attach(host: back, store: r.store)
        XCTAssertEqual(other.phase, .keys)
        XCTAssertTrue(back.inserted.isEmpty)
        XCTAssertEqual(r.store.pending?.request, control.id, "left for History and expiry")
    }

    /// The reopened keyboard waits, the app goes quiet past the freshness window, and the keyboard gives up; the answer
    /// that lands afterwards is still offered through the late-answer path, asking first.
    func testReopenedKeyboardStillOffersAnAnswerThatLandsAfterItGaveUp() async throws {
        let r = try await rig(delay: 300_000_000)
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        var first: KeyboardModel? = KeyboardModel(coldStartEnabled: { false })
        let req = try await startFromKeyboard(r, model: first!, host: host)
        await lockPhone(r, model: first!, host: host)
        tearDownExtension(&first)
        r.session.finishDictation()
        XCTAssertEqual(r.session.state, .processing)

        let back = FakeKeyboardHost(documentIdentifier: UUID())
        let model = KeyboardModel(coldStartEnabled: { false })
        model.attach(host: back, store: r.store)
        XCTAssertEqual(model.phase, .processing)
        model.checkProcessing(now: Date().addingTimeInterval(KeyboardModel.sessionFreshness + 1))
        XCTAssertEqual(model.phase, .failed("Murmur stopped before answering. Check History."))

        await waitUntil { r.store.pending?.request == req }
        model.resultReady()
        XCTAssertEqual(model.phase, .confirm)
        model.confirmInsert()
        await assertDeliveredOnce(r, req: req, host: back)
    }
}
