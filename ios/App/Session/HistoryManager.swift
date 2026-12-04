import Foundation
import Combine

enum PhoneHistoryRetention: String, CaseIterable {
    case thirtyDays = "30-days", sixMonths = "six-months", forever
    var label: String {
        switch self { case .thirtyDays: "30 days"; case .sixMonths: "Six months"; case .forever: "Forever" }
    }
    func cutoff(now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .thirtyDays: now.addingTimeInterval(-30 * 86_400)
        case .sixMonths: calendar.date(byAdding: .month, value: -6, to: now)
        case .forever: nil
        }
    }
}

/// History Off keeps new entries in memory; existing saved history is left alone.
@MainActor final class HistoryManager: ObservableObject {
    static let shared = HistoryManager()
    @Published private(set) var error: String?
    private var session: [DictationResult] = []
    private let store: SharedStore
    private let defaults: UserDefaults
    init(store: SharedStore = SharedStore(), defaults: UserDefaults = .standard) {
        self.store = store; self.defaults = defaults
    }
    var isEnabled: Bool { defaults.object(forKey: "historyEnabled") == nil || defaults.bool(forKey: "historyEnabled") }
    var retention: PhoneHistoryRetention { PhoneHistoryRetention(rawValue: defaults.string(forKey: "historyRetention") ?? "") ?? .thirtyDays }
    private func loadChecked(now: Date = Date()) throws -> [DictationResult] {
        guard isEnabled else { return session }
        let saved = try store.readHistoryChecked()
        guard let cutoff = retention.cutoff(now: now) else { return saved }
        let kept = saved.filter { $0.at > cutoff }
        if kept.count != saved.count { try store.writeHistoryChecked(kept) }
        return kept
    }
    func load(now: Date = Date()) -> [DictationResult] {
        do { let items = try loadChecked(now: now); error = nil; return items }
        catch { self.error = "History could not be read or saved: \(error.localizedDescription)"; return [] }
    }
    func append(_ result: DictationResult) {
        do {
            if isEnabled { try store.writeHistoryChecked([result] + loadChecked()) }
            else { session.insert(result, at: 0) }
            error = nil
        } catch { self.error = "History could not be saved: \(error.localizedDescription)" }
    }
    @discardableResult func replace(_ result: DictationResult) -> Bool {
        do {
            if isEnabled {
                var items = try loadChecked()
                guard let index = items.firstIndex(where: { $0.id == result.id }) else { throw StoreError("That history entry is no longer available.") }
                items[index] = result; try store.writeHistoryChecked(items)
            } else {
                guard let index = session.firstIndex(where: { $0.id == result.id }) else { throw StoreError("That history entry is no longer available.") }
                session[index] = result
            }
            error = nil
            return true
        } catch { self.error = "History could not be saved: \(error.localizedDescription)"; return false }
    }
    func delete(ids: Set<UUID>) {
        do {
            if isEnabled { try store.writeHistoryChecked(loadChecked().filter { !ids.contains($0.id) }) }
            else { session.removeAll { ids.contains($0.id) } }
            error = nil
        } catch { self.error = "History could not be saved: \(error.localizedDescription)" }
    }
    func clear() {
        do { try store.writeHistoryChecked([]); session.removeAll(); error = nil }
        catch { self.error = "History could not be cleared: \(error.localizedDescription)" }
    }

}
