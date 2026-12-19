import Foundation
import Combine

enum PhoneHistoryRetention: String, CaseIterable {
    case oneDay = "1-day", thirtyDays = "30-days", sixMonths = "six-months", forever
    var label: String {
        switch self {
        case .oneDay: "1 day"; case .thirtyDays: "30 days"; case .sixMonths: "Six months"; case .forever: "Forever"
        }
    }
    func cutoff(now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .oneDay: now.addingTimeInterval(-86_400)
        case .thirtyDays: now.addingTimeInterval(-30 * 86_400)
        case .sixMonths: calendar.date(byAdding: .month, value: -6, to: now)
        case .forever: nil
        }
    }
}

/// Owns history.json on one serial queue: every read and write runs there, in the order it was asked for.
/// The decoded list is cached after the first read, so an append encodes and writes but never decodes again.
/// Each write is atomic (temporary file, then rename), so a crash leaves either the old or the new file, never half of one.
/// A change is applied to the cache only after its write succeeded; an unreadable file is never overwritten except by Clear.
final class HistoryFile: @unchecked Sendable {
    private let store: SharedStore
    private let queue = DispatchQueue(label: "cc.clouddev.murmur.history", qos: .userInitiated)
    private var cache: [DictationResult]?   // touched only on `queue`
    init(store: SharedStore) { self.store = store }

    /// Runs `change` on the queue against the retained, retention-filtered list and writes the result when it differs.
    /// `replacing` skips the read (Clear), so a damaged file can still be emptied.
    func perform(cutoff: Date?, replacing: Bool = false, _ change: @escaping (inout [DictationResult]) throws -> Void,
                 done: @escaping (Result<[DictationResult], Error>) -> Void) {
        queue.async { [self] in
            do {
                let saved = replacing ? [] : try (cache ?? store.readHistoryChecked())
                var items = cutoff.map { c in saved.filter { $0.at > c } } ?? saved
                try change(&items)
                if replacing || items != saved { try store.writeHistoryChecked(items) }
                cache = items
                done(.success(items))
            } catch { done(.failure(error)) }
        }
    }

    /// Waits for every change asked for so far to finish. For tests and measurements.
    func drain() async { await withCheckedContinuation { c in queue.async { c.resume() } } }

    static func insights(_ items: [DictationResult], historyOn: Bool = true, now: Date = Date()) -> Insights {
        let rows = items.map { InsightsItem(recordedAt: $0.at, rawText: $0.raw, finalText: $0.cleaned, seconds: nil, app: nil) }
        return Insights.compute(rows, historyOn: historyOn, now: now, calendar: .current)
    }
}

/// History for the app. Disk work runs off the main thread through `HistoryFile`; the main thread only publishes
/// the newest list. Insights are computed off the main thread once per change (coalesced), instead of on every Home redraw,
/// and never hold up a write.
/// History Off keeps new entries in memory; existing saved history is left alone.
@MainActor final class HistoryManager: ObservableObject {
    static let shared = HistoryManager()
    @Published private(set) var error: String?
    /// Newest first: the last list read or written. Empty until the first read finishes (`loaded`).
    @Published private(set) var entries: [DictationResult] = []
    /// False until History has been read once, so views do not flash "Nothing yet" while the first read runs.
    @Published private(set) var loaded = false
    /// Insights for `entries`, recomputed off the main thread after each change or refresh (Home refreshes on appear,
    /// so a new day's streak shows). Nil until first computed.
    @Published private(set) var insights: Insights?
    private var session: [DictationResult] = []
    private let insightsQueue = DispatchQueue(label: "cc.clouddev.murmur.insights", qos: .userInitiated)
    private var insightsRunning = false, insightsStale = false
    private let file: HistoryFile
    private let defaults: UserDefaults
    init(store: SharedStore = SharedStore(), defaults: UserDefaults = .standard) {
        self.file = HistoryFile(store: store); self.defaults = defaults
    }
    var isEnabled: Bool { defaults.object(forKey: "historyEnabled") == nil || defaults.bool(forKey: "historyEnabled") }
    var retention: PhoneHistoryRetention { PhoneHistoryRetention(rawValue: defaults.string(forKey: "historyRetention") ?? "") ?? .thirtyDays }

    /// Queues a change and returns at once; `done` runs on the main thread after the write, in the order changes were queued.
    func enqueue(now: Date = Date(), replacing: Bool = false, failure: String = "History could not be saved",
                 _ change: @escaping (inout [DictationResult]) throws -> Void, done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        let cutoff = retention.cutoff(now: now)
        file.perform(cutoff: cutoff, replacing: replacing, change) { result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let items):
                        if self.isEnabled { self.entries = items; self.loaded = true; self.updateInsights() }
                        self.error = nil
                        done(true)
                    case .failure(let error):
                        self.error = "\(failure): \(error.localizedDescription)"
                        self.loaded = true
                        if self.insights == nil { self.insights = self.isEnabled ? .empty : .historyOff }
                        done(false)
                    }
                }
            }
        }
    }

    private func run(now: Date = Date(), replacing: Bool = false, failure: String = "History could not be saved",
                        _ body: @escaping (inout [DictationResult]) throws -> Void) async -> Bool {
        await withCheckedContinuation { c in enqueue(now: now, replacing: replacing, failure: failure, body) { c.resume(returning: $0) } }
    }

    /// One computation at a time; changes that arrive meanwhile are folded into one more run with the newest list.
    private func updateInsights() {
        guard !insightsRunning else { insightsStale = true; return }
        insightsRunning = true
        nonisolated(unsafe) let items = entries   // an immutable copy, handed to one queue
        insightsQueue.async {
            let computed = HistoryFile.insights(items)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.insightsRunning = false
                    if self.isEnabled { self.insights = computed }
                    if self.insightsStale { self.insightsStale = false; self.updateInsights() }
                }
            }
        }
    }

    private func publishSession() {
        entries = session; insights = .historyOff; loaded = true; error = nil
    }

    /// Re-reads History off the main thread (retention applies) and republishes it with fresh Insights.
    /// Cheap after the first read: the decoded list is cached.
    func refresh(now: Date = Date()) {
        guard isEnabled else { publishSession(); return }
        enqueue(now: now, failure: "History could not be read or saved", { _ in })
    }

    /// The current list, after every queued change has finished.
    func load(now: Date = Date()) async -> [DictationResult] {
        guard isEnabled else { publishSession(); return session }
        let ok = await run(now: now, failure: "History could not be read or saved") { _ in }
        return ok ? entries : []
    }

    /// Adds a result once: an entry with the same ID (the recording's) is never added twice.
    /// Returns after the entry is on disk (History on) or in memory (History off).
    @discardableResult func append(_ result: DictationResult) async -> Bool {
        guard isEnabled else {
            if !session.contains(where: { $0.id == result.id }) { session.insert(result, at: 0) }
            publishSession(); return true
        }
        return await run { items in
            if !items.contains(where: { $0.id == result.id }) { items.insert(result, at: 0) }
        }
    }

    @discardableResult func replace(_ result: DictationResult) async -> Bool {
        guard isEnabled else {
            guard let index = session.firstIndex(where: { $0.id == result.id }) else {
                error = "History could not be saved: That history entry is no longer available."; return false
            }
            session[index] = result; publishSession(); return true
        }
        return await run { items in
            guard let index = items.firstIndex(where: { $0.id == result.id }) else { throw StoreError("That history entry is no longer available.") }
            items[index] = result
        }
    }

    func delete(ids: Set<UUID>) {
        guard isEnabled else { session.removeAll { ids.contains($0.id) }; publishSession(); return }
        enqueue({ items in items.removeAll { ids.contains($0.id) } })
    }

    func clear() {
        session.removeAll()
        if !isEnabled { publishSession() }
        enqueue(replacing: true, failure: "History could not be cleared", { items in items = [] })
    }

    /// Waits for every queued change and the Insights that follow it. For tests and measurements.
    func drain() async {
        await file.drain()
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        while insightsRunning { await withCheckedContinuation { c in insightsQueue.async { DispatchQueue.main.async { c.resume() } } } }
    }
}
