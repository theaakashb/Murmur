import XCTest
@testable import Murmur

@MainActor final class HistoryManagerTests: XCTestCase {
    func testHistoryOffKeepsNewEntriesOnlyInMemory() {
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
        history.append(temporary)
        XCTAssertEqual(history.load().map(\.id), [temporary.id])
        XCTAssertEqual(store.history.map(\.id), [saved.id])
        history.clear()
        XCTAssertTrue(history.load().isEmpty)
        XCTAssertTrue(store.history.isEmpty)
    }

    func testRetentionRemovesOnlyExpiredEntries() {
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
        XCTAssertEqual(history.load(now: now).map(\.id), [recent.id])
        XCTAssertEqual(store.history.map(\.id), [recent.id])
    }
    func testUnreadableHistoryIsNotOverwrittenByAppend() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "history-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(dir: dir)
        let url = dir.appendingPathComponent("history.json")
        let damaged = Data("not valid json".utf8)
        try damaged.write(to: url)
        let history = HistoryManager(store: store, defaults: defaults)
        history.append(DictationResult(raw: "sample", cleaned: "Sample", style: .polish))
        XCTAssertNotNil(history.error)
        XCTAssertEqual(try Data(contentsOf: url), damaged)
    }

}
