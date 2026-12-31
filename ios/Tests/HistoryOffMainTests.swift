import XCTest
@testable import Murmur

private struct EchoPipeline: DictationPipeline {
    var ran: ManagedFlag? = nil
    func run(samples: [Float], style: Style) async throws -> DictationResult {
        ran?.value = true
        return DictationResult(raw: "test", cleaned: "Test.", style: style)
    }
}

/// History writes run on one serial queue off the main thread; recovery scans too. These pin ordering, durability,
/// the Insights cache and the delivery guarantees that depend on them.
@MainActor final class HistoryOffMainTests: XCTestCase {
    private func temp() -> (SharedStore, UserDefaults, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "history-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(PhoneHistoryRetention.forever.rawValue, forKey: "historyRetention")
        addTeardownBlock { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        return (SharedStore(dir: dir), defaults, dir)
    }
    private func entry(_ i: Int) -> DictationResult { DictationResult(raw: "row \(i)", cleaned: "Row \(i).", style: .polish) }

    /// Appends queued back to back from the main thread, and from tasks racing each other, all land on disk once each,
    /// newest first in the order they were asked for.
    func testConcurrentAppendsKeepOrderAndLoseNothing() async throws {
        let (store, defaults, _) = temp()
        let history = HistoryManager(store: store, defaults: defaults)
        let rows = (0..<200).map(entry)
        // Fire-and-forget, as a caller that does not wait would: the queue keeps call order.
        for r in rows[0..<100] { history.enqueue({ items in items.insert(r, at: 0) }) }
        // Racing tasks: each append is durable when it returns, whatever order the tasks run in.
        await withTaskGroup(of: Bool.self) { group in
            for r in rows[100..<200] { group.addTask { await history.append(r) } }
            for await ok in group { XCTAssertTrue(ok) }
        }
        await history.drain()
        let disk = try store.readHistoryChecked()
        XCTAssertEqual(disk.count, 200)
        XCTAssertEqual(Set(disk.map(\.id)).count, 200, "an entry was written twice")
        // The first hundred were queued in order before any task ran: they sit oldest-last, in order.
        XCTAssertEqual(Array(disk.suffix(100)).map(\.id), rows[0..<100].reversed().map(\.id))
        XCTAssertEqual(history.entries.map(\.id), disk.map(\.id), "published list differs from disk")
        // A fresh reader (the next launch) sees the same list.
        let relaunched = HistoryManager(store: store, defaults: defaults)
        let reread = await relaunched.load()
        XCTAssertEqual(reread.map(\.id), disk.map(\.id))
    }

    /// An append is on disk when it returns, so a crash right after cannot lose it; awaited appends keep their order.
    func testAppendIsDurableWhenItReturns() async throws {
        let (store, defaults, _) = temp()
        let history = HistoryManager(store: store, defaults: defaults)
        for i in 0..<20 {
            let r = entry(i)
            let ok = await history.append(r)
            XCTAssertTrue(ok)
            XCTAssertEqual(try store.readHistoryChecked().first?.id, r.id, "returned before the write reached disk")
        }
        XCTAssertEqual(try store.readHistoryChecked().map(\.raw), (0..<20).reversed().map { "row \($0)" })
    }

    /// Writes are atomic: a reader polling the file while appends run never sees a partial file.
    func testReadersNeverSeeAPartialFile() async throws {
        let (store, defaults, dir) = temp()
        let history = HistoryManager(store: store, defaults: defaults)
        try store.writeHistoryChecked(HistoryBenchTests.rows(2_000))
        let url = dir.appendingPathComponent("history.json")
        let stop = ManagedFlag()
        let reader = Task.detached { () -> (reads: Int, bad: Int) in
            var reads = 0, bad = 0
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            while !stop.value {
                if let data = try? Data(contentsOf: url) {
                    reads += 1
                    if (try? decoder.decode([DictationResult].self, from: data)) == nil { bad += 1 }
                }
            }
            return (reads, bad)
        }
        for i in 0..<30 { _ = await history.append(entry(i)) }
        stop.value = true
        let seen = await reader.value
        XCTAssertGreaterThan(seen.reads, 0)
        XCTAssertEqual(seen.bad, 0, "a reader saw a half-written history.json")
        XCTAssertEqual(try store.readHistoryChecked().count, 2_030)
    }

    /// A failed write changes neither the file nor the cached list; the next write starts from what is on disk.
    func testFailedWriteLeavesFileAndCacheUnchanged() async throws {
        let (store, defaults, dir) = temp()
        let history = HistoryManager(store: store, defaults: defaults)
        let first = entry(1)
        _ = await history.append(first)
        let url = dir.appendingPathComponent("history.json")
        let before = try Data(contentsOf: url)
        // A directory where the atomic write's rename lands makes the write fail.
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let failed = await history.append(entry(2))
        XCTAssertFalse(failed)
        XCTAssertNotNil(history.error)
        try FileManager.default.removeItem(at: url)
        try before.write(to: url)
        let third = entry(3)
        _ = await history.append(third)
        XCTAssertEqual(try store.readHistoryChecked().map(\.id), [third.id, first.id], "the failed entry leaked into a later write")
        XCTAssertNil(history.error)
    }

    /// The same result (one recording's ID) is added once, however often it is appended.
    func testAppendingTheSameResultTwiceAddsOneEntry() async throws {
        let (store, defaults, _) = temp()
        let history = HistoryManager(store: store, defaults: defaults)
        let r = entry(1)
        _ = await history.append(r)
        _ = await history.append(r)
        XCTAssertEqual(try store.readHistoryChecked().map(\.id), [r.id])
    }

    /// Insights are computed once per change, off the main thread, and follow appends, deletes, edits,
    /// History being switched off and Clear.
    func testInsightsCacheFollowsEveryChange() async throws {
        let (store, defaults, _) = temp()
        let history = HistoryManager(store: store, defaults: defaults)
        func dictations() -> Int? { if case .stats(let s)? = history.insights { return s.dictations }; return nil }
        history.refresh(); await history.drain()
        XCTAssertEqual(history.insights, .empty)
        let a = entry(1), b = entry(2)
        _ = await history.append(a); await history.drain()
        XCTAssertEqual(dictations(), 1)
        _ = await history.append(b); await history.drain()
        XCTAssertEqual(dictations(), 2)
        XCTAssertEqual(history.insights, HistoryFile.insights([b, a]), "cached Insights differ from a fresh computation")
        var edited = b; edited.cleaned = "Row two, now with more words in it."
        _ = await history.replace(edited); await history.drain()
        XCTAssertEqual(history.insights, HistoryFile.insights([edited, a]))
        history.delete(ids: [a.id]); await history.drain()
        XCTAssertEqual(dictations(), 1)
        defaults.set(false, forKey: "historyEnabled")
        history.refresh()
        XCTAssertEqual(history.insights, .historyOff)
        defaults.set(true, forKey: "historyEnabled")
        history.refresh(); await history.drain()
        XCTAssertEqual(dictations(), 1)
        history.clear(); await history.drain()
        XCTAssertEqual(history.insights, .empty)
        XCTAssertTrue(history.entries.isEmpty)
    }

    /// Retention applies when History is read off the main thread, and the pruned list is written back.
    func testRetentionAppliesOnTheBackgroundRead() async throws {
        let (store, defaults, _) = temp()
        defaults.set(PhoneHistoryRetention.thirtyDays.rawValue, forKey: "historyRetention")
        var old = entry(1); old.at = Date().addingTimeInterval(-40 * 86_400)
        let recent = entry(2)
        try store.writeHistoryChecked([recent, old])
        let history = HistoryManager(store: store, defaults: defaults)
        history.refresh(); await history.drain()
        XCTAssertEqual(history.entries.map(\.id), [recent.id])
        XCTAssertEqual(try store.readHistoryChecked().map(\.id), [recent.id])
    }

    /// The recovery scan runs off the main thread: refreshRecovery returns before it publishes, and it publishes the newest scan.
    func testRecoveryScanRunsOffTheMainThread() async throws {
        let (store, defaults, dir) = temp()
        let archive = RecordingArchive(directory: dir.appendingPathComponent("audio"))
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { nil }, audio: FakeSessionAudio(), defaults: defaults, live: RecordingLiveActivity())
        await session.recoveryScanned()
        XCTAssertEqual(session.recoverable, [])
        var threads: [Bool] = []
        RecoveryScan.onRun = { onMain in DispatchQueue.main.async { threads.append(onMain) } }
        defer { RecoveryScan.onRun = nil }
        let (id, handle) = try archive.create(); try handle.close()
        session.refreshRecovery()
        XCTAssertEqual(session.recoverable, [], "the scan ran on the main thread inside refreshRecovery")
        await session.recoveryScanned()
        XCTAssertEqual(session.recoverable, [id])
        XCTAssertEqual(threads, [false], "the scan ran on the main thread")
        // Two scans asked for back to back: the later one wins.
        try archive.discard(id)
        session.refreshRecovery(); session.refreshRecovery()
        await session.recoveryScanned()
        XCTAssertEqual(session.recoverable, [])
    }

    /// Launch does one scan off the main thread, not two on it, and still releases acknowledged audio.
    func testLaunchReleasesAcknowledgedAudioWithOneScan() async throws {
        let (store, defaults, dir) = temp()
        let archive = RecordingArchive(directory: dir.appendingPathComponent("audio"))
        let (acked, one) = try archive.create(); try one.close(); try archive.markComplete(acked)
        let (saved, two) = try archive.create(); try two.close(); try archive.markComplete(saved)
        let request = UUID()
        store.writeDeliveryRecord(DeliveryAck(request: request, result: acked))
        store.writeAck(DeliveryAck(request: request, result: acked))
        var scans = 0
        RecoveryScan.onRun = { _ in DispatchQueue.main.async { scans += 1 } }
        defer { RecoveryScan.onRun = nil }
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { nil }, audio: FakeSessionAudio(), defaults: defaults, live: RecordingLiveActivity())
        await session.recoveryScanned()
        XCTAssertEqual(try archive.recordings(), [saved])
        XCTAssertEqual(session.recoverable, [saved])
        XCTAssertEqual(scans, 1)
    }

    /// Recover adds exactly one History entry, and a second Recover of the same audio adds none.
    func testRecoverAddsExactlyOneHistoryEntry() async throws {
        let (store, defaults, dir) = temp()
        let archive = RecordingArchive(directory: dir.appendingPathComponent("audio"))
        let history = HistoryManager(store: store, defaults: defaults)
        let session = ListeningSession(store: store, archive: archive, history: history, copy: { _ in }, pipeline: { EchoPipeline() },
                                       audio: FakeSessionAudio(), defaults: defaults, live: RecordingLiveActivity())
        let (id, handle) = try archive.create()
        let samples = [Float](repeating: 0.1, count: 8_000)
        try samples.withUnsafeBufferPointer { try handle.write(contentsOf: Data(buffer: $0)) }
        try handle.close(); try archive.markComplete(id)
        // Run twice, as a double tap racing the scan could: the entry keeps the recording's ID, so it is added once.
        await session.process(samples: samples, source: .app, recording: id)
        await session.process(samples: samples, source: .app, recording: id)
        XCTAssertEqual(try store.readHistoryChecked().map(\.id), [id])
        XCTAssertEqual(try archive.recordings(), [])
        XCTAssertEqual(session.recoverable, [])
    }

    /// Recover refuses audio that already produced keyboard text, even when Home's list is stale.
    func testRecoverRefusesAudioThatAlreadyDelivered() async throws {
        let (store, defaults, dir) = temp()
        let archive = RecordingArchive(directory: dir.appendingPathComponent("audio"))
        let history = HistoryManager(store: store, defaults: defaults)
        let session = ListeningSession(store: store, archive: archive, history: history, copy: { _ in }, pipeline: { EchoPipeline() },
                                       audio: FakeSessionAudio(), defaults: defaults, live: RecordingLiveActivity())
        let (id, handle) = try archive.create(); try handle.close(); try archive.markComplete(id)
        store.writeDeliveryRecord(DeliveryAck(request: UUID(), result: id))
        session.retryRecording(id)
        XCTAssertEqual(session.state, .off, "Recover re-ran audio that already produced text")
        await history.drain()
        XCTAssertEqual(try store.readHistoryChecked(), [])
    }

    /// History that cannot be saved keeps an in-app dictation's audio, so Recover can still add the entry.
    func testUnsavedHistoryKeepsTheAudio() async throws {
        let (store, defaults, dir) = temp()
        try Data("not valid json".utf8).write(to: dir.appendingPathComponent("history.json"))
        let archive = RecordingArchive(directory: dir.appendingPathComponent("audio"))
        let history = HistoryManager(store: store, defaults: defaults)
        var copied: [String] = []
        let session = ListeningSession(store: store, archive: archive, history: history, copy: { copied.append($0) }, pipeline: { EchoPipeline() },
                                       audio: FakeSessionAudio(), defaults: defaults, live: RecordingLiveActivity())
        let (id, handle) = try archive.create(); try handle.close(); try archive.markComplete(id)
        await session.process(samples: [Float](repeating: 0.1, count: 8_000), source: .app, recording: id)
        XCTAssertEqual(copied, ["Test."])
        XCTAssertNotNil(history.error)
        XCTAssertEqual(try archive.recordings(), [id])
        XCTAssertEqual(session.recoverable, [id])
    }

    /// Stopped while History is being written: nothing reaches the keyboard as a result, the audio stays recoverable,
    /// History holds the entry once, and Recover afterwards adds no second entry.
    func testStopDuringTheHistoryWriteKeepsAudioAndOneEntry() async throws {
        let (store, defaults, dir) = temp()
        KeepListening.fifteen.store(defaults)
        let archive = RecordingArchive(directory: dir.appendingPathComponent("audio"))
        let history = HistoryManager(store: store, defaults: defaults)
        let audio = FakeSessionAudio(); audio.samples = [Float](repeating: 0.1, count: 8_000)
        let ran = ManagedFlag()
        let session = ListeningSession(store: store, archive: archive, history: history, copy: { _ in }, pipeline: { EchoPipeline(ran: ran) },
                                       audio: audio, defaults: defaults, live: RecordingLiveActivity())
        try await session.start()
        let request = UUID()
        store.request = KeyboardRequest(id: request, field: UUID())
        await session.beginDictation(source: .keyboard)
        let recording = try XCTUnwrap(try archive.recordings().first)
        // Hold the History queue so the dictation's write waits behind it.
        let gate = DispatchSemaphore(value: 0)
        history.enqueue({ _ in gate.wait() })
        session.finishDictation()
        // The pipeline has returned; the append is queued in the same main-thread turn that resumes after it.
        let deadline0 = Date().addingTimeInterval(5)
        while !ran.value, Date() < deadline0 { try await Task.sleep(nanoseconds: 5_000_000) }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(store.pending, "delivered before the History write finished")
        session.stop()
        gate.signal()
        await history.drain()
        await session.recoveryScanned()
        XCTAssertEqual(store.pending?.request, request)
        XCTAssertEqual(store.pending?.failure, "Murmur stopped.", "a result was delivered after Stop")
        XCTAssertNil(store.readDeliveryRecord(recording: recording))
        XCTAssertEqual(try archive.recordings(), [recording], "audio lost when stopped during the History write")
        XCTAssertEqual(session.recoverable, [recording])
        XCTAssertEqual(try store.readHistoryChecked().map(\.id), [recording])

        // The fake capture writes no audio: put the samples in the file Recover reads.
        try [Float](repeating: 0.1, count: 8_000).withUnsafeBufferPointer { try Data(buffer: $0).write(to: archive.path(recording)) }
        session.retryRecording(recording)
        let deadline = Date().addingTimeInterval(5)
        while session.state == .processing, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(try store.readHistoryChecked().map(\.id), [recording], "Recover added a second History entry")
        XCTAssertEqual(try archive.recordings(), [])
        await session.recoveryScanned()
        XCTAssertEqual(session.recoverable, [])
    }

    /// A keyboard result whose History entry could not be saved is still delivered, but its audio is not tied to the
    /// request: the keyboard's acknowledgement cannot release it, and Home offers it for Recover.
    func testUnsavedHistoryKeepsKeyboardAudioForRecover() async throws {
        let (store, defaults, dir) = temp()
        try Data("not valid json".utf8).write(to: dir.appendingPathComponent("history.json"))
        let archive = RecordingArchive(directory: dir.appendingPathComponent("audio"))
        let history = HistoryManager(store: store, defaults: defaults)
        let session = ListeningSession(store: store, archive: archive, history: history, copy: { _ in }, pipeline: { EchoPipeline() },
                                       audio: FakeSessionAudio(), defaults: defaults, live: RecordingLiveActivity())
        let (id, handle) = try archive.create(); try handle.close(); try archive.markComplete(id)
        let request = UUID()
        await session.process(samples: [Float](repeating: 0.1, count: 8_000), source: .keyboard, recording: id, request: request)
        XCTAssertEqual(store.pending?.cleaned, "Test.")
        XCTAssertNil(store.readDeliveryRecord(recording: id))
        store.writeAck(DeliveryAck(request: request, result: id))
        session.acknowledgeDeliveries()
        await session.recoveryScanned()
        XCTAssertEqual(try archive.recordings(), [id])
        XCTAssertEqual(session.recoverable, [id])
    }

    /// A dictation that was delivered while History could not be saved is not "without text", also after a relaunch,
    /// and Recover adds its missing entry once History works again.
    func testDeliveredButUnsavedDictationIsNotCountedAsWithoutText() async throws {
        for source in [DictationSource.app, .keyboard] {
            let (store, defaults, dir) = temp()
            let historyFile = dir.appendingPathComponent("history.json")
            try Data("not valid json".utf8).write(to: historyFile)
            let archive = RecordingArchive(directory: dir.appendingPathComponent("audio"))
            let samples = [Float](repeating: 0.1, count: 8_000)
            func record() throws -> UUID {
                let (id, handle) = try archive.create()
                try samples.withUnsafeBufferPointer { try handle.write(contentsOf: Data(buffer: $0)) }
                try handle.close(); try archive.markComplete(id)
                return id
            }
            func launch(_ pipeline: DictationPipeline?) -> ListeningSession {
                ListeningSession(store: store, archive: archive, history: HistoryManager(store: store, defaults: defaults), copy: { _ in },
                                 pipeline: { pipeline }, audio: FakeSessionAudio(), defaults: defaults, live: RecordingLiveActivity())
            }
            func line(_ s: ListeningSession) -> String { RecordingsWording.line(s.recoverable, notInHistory: s.notInHistory) }

            let delivered = try record()
            let first = launch(EchoPipeline())
            await first.process(samples: samples, source: source, recording: delivered, request: source == .keyboard ? UUID() : nil)
            XCTAssertEqual(first.lastResult?.cleaned, "Test.")
            XCTAssertEqual(first.recoverable, [delivered])
            XCTAssertEqual(line(first), "1 dictation not in History")

            let failed = try record()   // no engine: this one really has no text
            let second = launch(nil)
            await second.process(samples: samples, source: source, recording: failed, request: source == .keyboard ? UUID() : nil)
            XCTAssertEqual(Set(second.recoverable), [delivered, failed])
            XCTAssertEqual(line(second), "1 recording without text, 1 not in History")
            XCTAssertEqual(Set(second.savedRecordings().filter(\.notInHistory).map(\.id)), [delivered])

            try FileManager.default.removeItem(at: historyFile)
            let third = launch(EchoPipeline())
            await third.recoveryScanned()
            third.retryRecording(delivered)
            let deadline = Date().addingTimeInterval(5)
            while third.state == .processing, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            await third.recoveryScanned()
            XCTAssertEqual(try store.readHistoryChecked().map(\.id), [delivered])
            XCTAssertEqual(third.recoverable, [failed])
            XCTAssertEqual(line(third), "1 recording without text")
            XCTAssertFalse(archive.isNotInHistory(delivered), "the mark outlived its recording")
        }
    }

    /// The recording being captured is not offered for recovery while it is still being recorded.
    func testRecordingInProgressIsNotOfferedForRecovery() async throws {
        let (store, defaults, dir) = temp()
        KeepListening.fifteen.store(defaults)
        let archive = RecordingArchive(directory: dir.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = [Float](repeating: 0.1, count: 8_000)
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { EchoPipeline() },
                                       audio: audio, defaults: defaults, live: RecordingLiveActivity())
        await session.beginDictation(source: .app)
        await session.recoveryScanned()
        XCTAssertEqual(try archive.recordings().count, 1)
        XCTAssertEqual(session.recoverable, [])
        session.stop()   // aborted: no text, so now it is offered
        await session.recoveryScanned()
        XCTAssertEqual(session.recoverable.count, 1)
        XCTAssertEqual(session.recoverable, try archive.recordings())
    }

    /// Regression: a late or repeated start note for the request already in flight is not a second start, so the app
    /// never answers that request's own dictation with "busy". Processing now spans the History write, so such a note can land in it.
    func testRepeatedStartNoteDoesNotFailTheRequestInFlight() async throws {
        let (store, defaults, dir) = temp()
        KeepListening.fifteen.store(defaults)
        let archive = RecordingArchive(directory: dir.appendingPathComponent("audio"))
        let audio = FakeSessionAudio(); audio.samples = [Float](repeating: 0.1, count: 8_000)
        let session = ListeningSession(store: store, archive: archive, copy: { _ in }, pipeline: { EchoPipeline() }, audio: audio, defaults: defaults, live: RecordingLiveActivity())
        try await session.start()
        let request = UUID()
        store.request = KeyboardRequest(id: request, field: UUID())
        await session.beginDictation(source: .keyboard)
        XCTAssertEqual(session.state, .dictating)
        Darwin.post(Murmur.Note.startDictation)   // the same request's note, arriving late
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(session.state, .dictating)
        XCTAssertNil(store.pending, "the request in flight was answered busy")
        XCTAssertNil(store.failure)
        session.finishDictation()
        let deadline = Date().addingTimeInterval(5)
        while session.state == .processing, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(store.pending?.request, request)
        XCTAssertEqual(store.pending?.cleaned, "Test.")
        session.stop()
    }
}

/// A flag a detached reader can poll.
final class ManagedFlag: @unchecked Sendable {
    private let lock = NSLock(); private var flag = false
    var value: Bool { get { lock.withLock { flag } } set { lock.withLock { flag = newValue } } }
}
