import UIKit
import XCTest
@testable import Murmur

private struct MatrixPipeline: DictationPipeline {
    var delay: UInt64 = 0
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        return DictationResult(raw: "matrix", cleaned: "Matrix.", style: style)
    }
}

/// Every Control Center flow end to end through the real session and keyboard model: from a killed app and from a
/// running one, with the keyboard open before the tap or opened after it, finished from the Live Activity or from the
/// keyboard, with and without the keyboard view reappearing, and with "Stay ready for" Off or 15 minutes. Each one
/// must end with the keyboard asking before it inserts the text once, and with the keyboard trace saying what it did.
@MainActor
final class ColdStartMatrixTests: XCTestCase {
    private let speech = [Float](repeating: 0.1, count: 8_000)

    private struct Rig {
        let store: SharedStore, audio: FakeSessionAudio, session: ListeningSession, controller: ColdStartController
    }

    private func rig(keep: KeepListening) -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        keep.store(defaults)
        let store = SharedStore(dir: root.appendingPathComponent("shared"))
        let audio = FakeSessionAudio()
        let session = ListeningSession(store: store, archive: RecordingArchive(directory: root.appendingPathComponent("audio")),
                                       copy: { _ in }, pipeline: { MatrixPipeline(delay: 50_000_000) }, audio: audio,
                                       defaults: defaults, live: RecordingLiveActivity(), coldStartEnabled: { true },
                                       postNote: { _ in })
        addTeardownBlock { @MainActor in session.stop() }
        let controller = ColdStartController(dependencies: .init(
            enabled: { true }, micPermission: { .granted }, speechModelState: { .ready }, liveActivitiesEnabled: { true },
            begin: { try await session.beginColdStart() }, showFailure: { await session.showFailureNotice($0) },
            noteError: { session.noteError($0) }, state: { session.state },
            finishRecording: { try await session.finishControlRecording() }, keepRecording: { try await session.keepControlRecording() }))
        return Rig(store: store, audio: audio, session: session, controller: controller)
    }

    private func waitForOffer(_ r: Rig, _ model: KeyboardModel) async {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if case .failed = model.phase { return }
            model.checkProcessing()
            if r.store.pending != nil { model.resultReady() }
            if model.phase == .confirm { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func flow(keep: KeepListening, keyboardFirst: Bool, finishInActivity: Bool, appRunning: Bool, reappears: Bool,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
        let label = "keep \(keep), keyboard first \(keyboardFirst), Live Activity Finish \(finishInActivity), app running \(appRunning), view reappears \(reappears)"
        let r = rig(keep: keep)
        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())

        if appRunning {
            // An earlier cold start delivered and inserted: the app is running (ready, or off again with Stay ready Off).
            try await r.controller.start()
            r.audio.samples = speech
            r.session.finishDictation()
            let deadline = Date().addingTimeInterval(5)
            while r.store.pending == nil && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
            model.attach(host: host, store: r.store)
            XCTAssertEqual(model.phase, .confirm, label, file: file, line: line)
            model.confirmInsert()
            model.detach(host: host)
            host.inserted = []; host.contextBeforeInput = nil
        }

        if keyboardFirst { model.attach(host: host, store: r.store) }
        try await r.controller.start()
        let req = try XCTUnwrap(r.store.request?.id, label, file: file, line: line)
        XCTAssertEqual(r.session.state, .dictating, label, file: file, line: line)
        if keyboardFirst { model.sessionChanged() }   // the state note while the keyboard is up
        if reappears || !keyboardFirst {
            if keyboardFirst { model.detach(host: host) }   // Control Center covered the keyboard
            model.attach(host: host, store: r.store)
        }
        XCTAssertEqual(model.phase, .talking, label, file: file, line: line)

        r.audio.samples = speech
        if finishInActivity {
            r.session.finishDictation()
        } else {
            model.finishTapped()
            r.session.keyboardCommand(finish: true)
        }
        model.sessionChanged()
        XCTAssertEqual(model.phase, .processing, label, file: file, line: line)
        await waitForOffer(r, model)
        XCTAssertEqual(model.phase, .confirm, "\(label)\n\(r.store.keyboardLog)", file: file, line: line)
        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Matrix."], label, file: file, line: line)
        XCTAssertNil(r.store.request, label, file: file, line: line)
        let log = r.store.keyboardLog
        XCTAssertTrue(log.contains("adopted \(KeyboardModel.short(req)) while recording"), "\(label)\n\(log)", file: file, line: line)
        XCTAssertTrue(log.contains("inserted \(KeyboardModel.short(req))"), "\(label)\n\(log)", file: file, line: line)
    }

    func testEveryControlCenterFlowEndsWithTheKeyboardOfferingTheTextOnce() async throws {
        for keep in [KeepListening.off, .fifteen] {
            for keyboardFirst in [false, true] {
                for finishInActivity in [true, false] {
                    for appRunning in [false, true] {
                        for reappears in [false, true] where keyboardFirst || !reappears {
                            try await flow(keep: keep, keyboardFirst: keyboardFirst, finishInActivity: finishInActivity,
                                           appRunning: appRunning, reappears: reappears)
                        }
                    }
                }
            }
        }
    }

    /// The keyboard trace names each step a phone test needs to tell apart: adopted after it finished, and an answer
    /// that arrived while the keyboard was closed (not shown then, offered when it reopens).
    func testKeyboardTraceSaysWhenAnAnswerArrivedWhileItWasClosed() async throws {
        let r = rig(keep: .fifteen)
        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        try await r.controller.start()
        let req = try XCTUnwrap(r.store.request?.id)
        model.attach(host: host, store: r.store)
        XCTAssertEqual(model.phase, .talking)
        model.detach(host: host)   // the user went to the Lock Screen to tap Finish
        r.audio.samples = speech
        r.session.finishDictation()
        model.sessionChanged()
        let deadline = Date().addingTimeInterval(5)
        while r.store.pending == nil && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        model.resultReady()   // the app's result note, while the keyboard is closed
        XCTAssertEqual(model.phase, .keys)
        XCTAssertTrue(r.store.keyboardLog.contains("answer for \(KeyboardModel.short(req)) not shown: keyboard closed"), r.store.keyboardLog)
        model.attach(host: host, store: r.store)
        XCTAssertEqual(model.phase, .confirm, r.store.keyboardLog)
        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Matrix."])
        XCTAssertTrue(r.store.keyboardLog.contains("inserted \(KeyboardModel.short(req))"))
    }

    /// The control toggle end to end: on starts, the keyboard adopts, off finishes and delivers once, and repeated
    /// off taps while processing change nothing.
    func testControlToggleOnThenOffDeliversOnceToTheAdoptingKeyboard() async throws {
        let r = rig(keep: .fifteen)
        let model = KeyboardModel(coldStartEnabled: { true })
        let host = FakeKeyboardHost(documentIdentifier: UUID())
        model.attach(host: host, store: r.store)
        try await r.controller.setRecording(true)
        let id = try XCTUnwrap(r.store.request?.id)
        model.sessionChanged()
        XCTAssertEqual(model.phase, .talking)
        r.audio.samples = speech
        try await r.controller.setRecording(false)
        try await r.controller.setRecording(false)   // a repeated tap while processing
        model.sessionChanged()
        XCTAssertEqual(model.phase, .processing)
        await waitForOffer(r, model)
        XCTAssertEqual(model.phase, .confirm, r.store.keyboardLog)
        model.confirmInsert()
        XCTAssertEqual(host.inserted, ["Matrix."])
        XCTAssertNil(r.store.request)
        XCTAssertTrue(r.store.keyboardLog.contains("inserted \(KeyboardModel.short(id))"), r.store.keyboardLog)
        XCTAssertEqual(r.store.history.filter { $0.cleaned == "Matrix." }.count, 1, "delivered exactly once")
    }

    /// The previous Control recording ended in a failure panel ("Nothing heard"). The next Control tap must be taken
    /// by the same keyboard, whether it stayed on screen or reappeared, not leave the old failure up while it records.
    func testAKeyboardStillShowingAFailureAdoptsTheNextControlRecording() async throws {
        for reappears in [false, true] {
            let r = rig(keep: .fifteen)
            let model = KeyboardModel(coldStartEnabled: { true })
            let host = FakeKeyboardHost(documentIdentifier: UUID())
            model.attach(host: host, store: r.store)
            try await r.controller.start()
            model.sessionChanged()
            XCTAssertEqual(model.phase, .talking)
            r.session.finishDictation()   // no audio: "Nothing heard. Try again."
            model.sessionChanged()
            let deadline = Date().addingTimeInterval(5)
            while r.store.pending == nil && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
            model.resultReady()
            guard case .failed = model.phase else { return XCTFail("expected the failure panel, got \(model.phase)") }

            try await r.controller.start()
            let req = try XCTUnwrap(r.store.request?.id)
            if reappears { model.detach(host: host); model.attach(host: host, store: r.store) } else { model.sessionChanged() }
            XCTAssertEqual(model.phase, .talking, "reappears \(reappears)\n\(r.store.keyboardLog)")
            r.audio.samples = speech
            r.session.finishDictation()
            model.sessionChanged()
            await waitForOffer(r, model)
            XCTAssertEqual(model.phase, .confirm, "reappears \(reappears)\n\(r.store.keyboardLog)")
            model.confirmInsert()
            XCTAssertEqual(host.inserted, ["Matrix."])
            XCTAssertTrue(r.store.keyboardLog.contains("inserted \(KeyboardModel.short(req))"))
        }
    }
}
