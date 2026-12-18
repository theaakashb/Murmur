import XCTest
@testable import Murmur

/// Startup and insert timings for History at 100 / 1,000 / 5,000 synthetic rows (45 synthetic words in raw and cleaned).
/// Synthetic text only. Prints HISTORY_BENCH lines; the numbers go in the pull request, not into assertions.
///
/// - startup: build the manager, ask for History and Insights. `main` is the time the main thread is held;
///   `ready` is until the list and its Insights are published (a cold read: a fresh manager has no cache).
/// - insert: append one entry. `main` is the time the main thread is held; `durable` is until the entry is on disk.
@MainActor final class HistoryBenchTests: XCTestCase {
    static func rows(_ n: Int) -> [DictationResult] {
        let words = (0..<45).map { "word\($0 % 17)" }.joined(separator: " ")
        let start = Date()
        return (0..<n).map { i in
            var r = DictationResult(raw: words, cleaned: words + ".", style: .polish)
            r.at = start.addingTimeInterval(-Double(i) * 60)
            return r
        }
    }
    static func median(_ v: [Double]) -> Double { let s = v.sorted(); return s[s.count / 2] }
    static func ms(_ since: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - since) * 1000 }

    func testTimings() async throws {
        for n in [100, 1_000, 5_000] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let suite = "bench-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(PhoneHistoryRetention.forever.rawValue, forKey: "historyRetention")
            defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
            let store = SharedStore(dir: dir)
            try store.writeHistoryChecked(Self.rows(n))
            var startupMain: [Double] = [], startupReady: [Double] = [], insertMain: [Double] = [], insertDurable: [Double] = []
            for _ in 0..<7 {
                let t0 = CFAbsoluteTimeGetCurrent()
                let manager = HistoryManager(store: store, defaults: defaults)
                manager.refresh()
                startupMain.append(Self.ms(t0))
                await manager.drain()
                startupReady.append(Self.ms(t0))
                XCTAssertFalse(manager.entries.isEmpty)
                guard case .stats? = manager.insights else { return XCTFail("no Insights") }

                let r = DictationResult(raw: "bench", cleaned: "Bench.", style: .polish)
                let t1 = CFAbsoluteTimeGetCurrent()
                var mainMs = 0.0
                let ok: Bool = await withCheckedContinuation { c in
                    manager.enqueue({ items in items.insert(r, at: 0) }) { c.resume(returning: $0) }
                    mainMs = Self.ms(t1)
                }
                insertDurable.append(Self.ms(t1))
                insertMain.append(mainMs)
                XCTAssertTrue(ok)
            }
            print(String(format: "HISTORY_BENCH after rows=%d startup_main_ms=%.2f startup_ready_ms=%.1f insert_main_ms=%.2f insert_durable_ms=%.1f",
                         n, Self.median(startupMain), Self.median(startupReady), Self.median(insertMain), Self.median(insertDurable)))
        }
    }
}
