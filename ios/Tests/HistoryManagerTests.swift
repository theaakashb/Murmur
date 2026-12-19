import XCTest
@testable import Murmur

@MainActor final class HistoryManagerTests: XCTestCase {
    func testHistoryOffKeepsNewEntriesOnlyInMemory() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "history-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        let saved = DictationResult(raw: "saved", cleaned: "Saved", style: .polish)
        store.history = [saved]
        defaults.set(false, forKey: "historyEnabled")
        let history = HistoryManager(store: store, defaults: defaults)
        let temporary = DictationResult(raw: "temporary", cleaned: "Temporary", style: .polish)
        await history.append(temporary)
        let loaded = await history.load()
        XCTAssertEqual(loaded.map(\.id), [temporary.id])
        XCTAssertEqual(store.history.map(\.id), [saved.id])
        history.clear()
        let cleared = await history.load()
        await history.drain()
        XCTAssertTrue(cleared.isEmpty)
        XCTAssertTrue(store.history.isEmpty)
    }

    func testRetentionRemovesOnlyExpiredEntries() async {
        let now = Date(timeIntervalSince1970: 5_000_000)
        let cutoff = PhoneHistoryRetention.thirtyDays.cutoff(now: now)!
        XCTAssertEqual(now.timeIntervalSince(cutoff), 30 * 86_400, accuracy: 0.01)
        XCTAssertNil(PhoneHistoryRetention.forever.cutoff(now: now))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "history-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        var expired = DictationResult(raw: "old", cleaned: "Old", style: .polish)
        var recent = DictationResult(raw: "new", cleaned: "New", style: .polish)
        expired.at = cutoff; recent.at = now
        store.history = [recent, expired]
        let history = HistoryManager(store: store, defaults: defaults)
        let kept = await history.load(now: now)
        XCTAssertEqual(kept.map(\.id), [recent.id])
        XCTAssertEqual(store.history.map(\.id), [recent.id])
    }
    /// "1 day" is the shortest choice: its cutoff is 24 hours back and pruning drops anything older.
    func testOneDayRetentionCutoffAndPruning() async {
        let now = Date(timeIntervalSince1970: 5_000_000)
        let cutoff = PhoneHistoryRetention.oneDay.cutoff(now: now)!
        XCTAssertEqual(now.timeIntervalSince(cutoff), 86_400, accuracy: 0.01)
        XCTAssertEqual(PhoneHistoryRetention.allCases.first, .oneDay, "1 day is the shortest choice")
        XCTAssertEqual(PhoneHistoryRetention.oneDay.label, "1 day")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "history-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        var twoDaysOld = DictationResult(raw: "old", cleaned: "Old", style: .polish); twoDaysOld.at = now.addingTimeInterval(-2 * 86_400)
        var exactlyADay = DictationResult(raw: "edge", cleaned: "Edge", style: .polish); exactlyADay.at = cutoff
        var aDayAgo = DictationResult(raw: "kept", cleaned: "Kept", style: .polish); aDayAgo.at = cutoff.addingTimeInterval(1)
        var fresh = DictationResult(raw: "new", cleaned: "New", style: .polish); fresh.at = now
        store.history = [fresh, aDayAgo, exactlyADay, twoDaysOld]
        defaults.set(PhoneHistoryRetention.oneDay.rawValue, forKey: "historyRetention")
        let history = HistoryManager(store: store, defaults: defaults)
        XCTAssertEqual(history.retention, .oneDay)
        let kept = await history.load(now: now)
        XCTAssertEqual(kept.map(\.id), [fresh.id, aDayAgo.id])
        XCTAssertEqual(store.history.map(\.id), [fresh.id, aDayAgo.id])
    }

    /// Existing saved choices keep their meaning when the shorter option is added, and an unknown one still falls back to 30 days.
    func testExistingRetentionValuesKeepTheirMeaning() async {
        XCTAssertEqual(PhoneHistoryRetention.allCases.map(\.label), ["1 day", "30 days", "Six months", "Forever"])
        let suite = "history-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = HistoryManager(store: SharedStore(dir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)), defaults: defaults)
        XCTAssertEqual(history.retention, .thirtyDays, "no saved choice keeps the 30-day default")
        for (stored, expected) in [("30-days", PhoneHistoryRetention.thirtyDays), ("six-months", .sixMonths), ("forever", .forever), ("1-day", .oneDay)] {
            defaults.set(stored, forKey: "historyRetention")
            XCTAssertEqual(history.retention, expected, "stored \(stored)")
        }
        defaults.set("60-minutes", forKey: "historyRetention")
        XCTAssertEqual(history.retention, .thirtyDays, "an unknown value falls back to 30 days")
    }

    /// Choosing 1 day prunes existing entries older than a day the next time History is read.
    func testSwitchingToADayPrunesOlderEntries() async {
        let now = Date(timeIntervalSince1970: 5_000_000)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "history-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        var weekOld = DictationResult(raw: "week", cleaned: "Week", style: .polish); weekOld.at = now.addingTimeInterval(-7 * 86_400)
        var today = DictationResult(raw: "today", cleaned: "Today", style: .polish); today.at = now.addingTimeInterval(-3_600)
        store.history = [today, weekOld]
        defaults.set(PhoneHistoryRetention.thirtyDays.rawValue, forKey: "historyRetention")
        let history = HistoryManager(store: store, defaults: defaults)
        let before = await history.load(now: now)
        XCTAssertEqual(before.map(\.id), [today.id, weekOld.id])
        defaults.set(PhoneHistoryRetention.oneDay.rawValue, forKey: "historyRetention")
        let after = await history.load(now: now)
        XCTAssertEqual(after.map(\.id), [today.id])
        XCTAssertEqual(store.history.map(\.id), [today.id])
    }

    func testUnreadableHistoryIsNotOverwrittenByAppend() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "history-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        let url = dir.appendingPathComponent("history.json")
        let damaged = Data("not valid json".utf8)
        try damaged.write(to: url)
        let history = HistoryManager(store: store, defaults: defaults)
        let saved = await history.append(DictationResult(raw: "sample", cleaned: "Sample", style: .polish))
        XCTAssertFalse(saved)
        XCTAssertNotNil(history.error)
        XCTAssertEqual(try Data(contentsOf: url), damaged)
    }

}
