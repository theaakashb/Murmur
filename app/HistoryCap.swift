import Foundation

// History features beyond time-based expiry (which stays in History.swift's HistoryStore):
// a size cap, a history-off mode, leftover diagnostic recordings and the retry window.
// Foundation only; it does not depend on History.swift (which declares `HistoryEntry: RetainedHistoryItem`),
// so it builds in Linux checks.

struct RetentionError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// The stored retention values and the one date rule for them; an unknown stored value reads as 30 days (`Prefs.retention`).
enum HistoryRetention: String, CaseIterable, Codable {
    case thirtyDays = "30-days"
    case sixMonths = "six-months"
    case forever

    var label: String {
        switch self {
        case .thirtyDays: return "30 days"
        case .sixMonths: return "Six months"
        case .forever: return "Forever"
        }
    }

    /// Entries recorded at or before this date expire; nil for Forever.
    func cutoff(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .forever: return nil
        case .thirtyDays: return now.addingTimeInterval(-30 * 86400)
        case .sixMonths: return calendar.date(byAdding: .month, value: -6, to: now)
        }
    }
}

/// The history fields the cap needs. HistoryEntry already has both.
protocol RetainedHistoryItem {
    var id: String { get }
    var recordedAt: Date { get }
}

enum HistoryCapStatus: Equatable {
    case withinCap(usedBytes: Int64, capBytes: Int64)
    /// Forever retention only: at or above `HistoryCap.warningFraction` of the cap.
    case approachingCap(usedBytes: Int64, capBytes: Int64)
    /// Forever retention (never dropped), or a finite policy whose newest entry alone exceeds the cap.
    case overCap(usedBytes: Int64, capBytes: Int64)

    var usedBytes: Int64 {
        switch self {
        case .withinCap(let used, _), .approachingCap(let used, _), .overCap(let used, _): return used
        }
    }

    var warning: String? {
        switch self {
        case .withinCap: return nil
        case .approachingCap(let used, let cap):
            return "History uses \(HistoryCap.megabytes(used)) of \(HistoryCap.megabytes(cap)). With Forever retention, Murmur does not remove old entries. Delete entries you no longer need."
        case .overCap(let used, let cap):
            return "History uses \(HistoryCap.megabytes(used)), above the \(HistoryCap.megabytes(cap)) limit. With Forever retention, Murmur does not remove old entries. Delete entries or choose a shorter retention period."
        }
    }
}

struct HistoryCapResult<Item> {
    let status: HistoryCapStatus
    /// Entries dropped, oldest first.
    let dropped: [Item]
}

enum HistoryCap {
    /// 50 MB, counted as 50 × 1024 × 1024 bytes.
    static let defaultCapBytes: Int64 = 50 * 1024 * 1024
    static let warningFraction = 0.9

    static func megabytes(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    /// Bytes of a regular file, or nil for anything else, a link included. `lstat` alone: the cap sizes every entry after each
    /// dictation, and `attributesOfItem` also looks up owner names and extended attributes.
    private static func regularSize(_ info: stat) -> Int64? { info.st_mode & S_IFMT == S_IFREG ? Int64(info.st_size) : nil }
    static func fileSize(_ path: String) -> Int64? {
        var info = stat()
        return lstat(path, &info) == 0 ? regularSize(info) : nil
    }

    /// Bytes of history files, including quarantined data; symbolic links are not followed.
    static func usage(directory: URL) throws -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for name in try fm.contentsOfDirectory(atPath: directory.path) {
            // Diagnostic recordings are not transcripts: they expire after 7 days on their own, and counting
            // them would make the cap delete transcript History to make room for audio it cannot remove.
            if name == DiagnosticRecordings.folderName { continue }
            var info = stat()
            guard lstat(directory.path + "/" + name, &info) == 0 else { throw RetentionError("Cannot read history size") }
            if info.st_mode & S_IFMT == S_IFDIR { total += try usage(directory: directory.appendingPathComponent(name)); continue }
            total += regularSize(info) ?? 0
        }
        return total
    }

    /// Pure plan. Finite retention drops oldest entries until usage fits, always keeping the newest
    /// entry (it may be the only copy of a just-failed insertion). Forever never drops; it warns.
    static func plan<Item: RetainedHistoryItem>(entries: [Item], sizes: [String: Int64], otherBytes: Int64 = 0,
                                                retention: HistoryRetention,
                                                capBytes: Int64 = defaultCapBytes) -> HistoryCapResult<Item> {
        var used = otherBytes + entries.reduce(0) { $0 + (sizes[$1.id] ?? 0) }
        if retention == .forever {
            let status: HistoryCapStatus
            if used > capBytes { status = .overCap(usedBytes: used, capBytes: capBytes) }
            else if Double(used) >= Double(capBytes) * warningFraction { status = .approachingCap(usedBytes: used, capBytes: capBytes) }
            else { status = .withinCap(usedBytes: used, capBytes: capBytes) }
            return HistoryCapResult(status: status, dropped: [])
        }
        let oldestFirst = entries.sorted { $0.recordedAt < $1.recordedAt }
        var dropped: [Item] = []
        for item in oldestFirst.dropLast() where used > capBytes {
            used -= sizes[item.id] ?? 0
            dropped.append(item)
        }
        let status: HistoryCapStatus = used > capBytes ? .overCap(usedBytes: used, capBytes: capBytes)
                                                       : .withinCap(usedBytes: used, capBytes: capBytes)
        return HistoryCapResult(status: status, dropped: dropped)
    }

    /// Measures `<id>.json` files in `directory`, then deletes the planned entries through `delete`
    /// (pass `HistoryStore.delete`). Stops at the first failed deletion and rethrows.
    @discardableResult
    static func enforce<Item: RetainedHistoryItem>(entries: [Item], directory: URL, retention: HistoryRetention,
                                                   capBytes: Int64 = defaultCapBytes,
                                                   delete: (Item) throws -> Void) throws -> HistoryCapResult<Item> {
        let sizes = try entrySizes(entries, directory: directory)
        let other = max(0, try usage(directory: directory) - sizes.values.reduce(0, +))
        let result = plan(entries: entries, sizes: sizes, otherBytes: other, retention: retention, capBytes: capBytes)
        for item in result.dropped { try delete(item) }
        return result
    }

    private static func entrySizes<Item: RetainedHistoryItem>(_ entries: [Item], directory: URL) throws -> [String: Int64] {
        var sizes: [String: Int64] = [:]
        for item in entries {
            guard UUID(uuidString: item.id) != nil else { throw RetentionError("Invalid history identifier") }
            sizes[item.id] = fileSize(directory.path + "/" + item.id + ".json")
        }
        return sizes
    }
}

/// Recordings kept by earlier versions (the removed "Keep recordings for diagnostics" setting) live in
/// `history/recordings`, linked from their History entry by file name, and are purged after 7 days.
enum DiagnosticRecordings {
    static let lifetime: TimeInterval = 7 * 24 * 60 * 60
    static let folderName = "recordings"
    static func directory(inHistory history: URL) -> URL { history.appendingPathComponent(folderName, isDirectory: true) }

    /// Removes recordings older than `lifetime`.
    static func purge(history: URL, now: Date = Date()) throws {
        let folder = directory(inHistory: history)
        guard !FileLinks.isLink(folder), let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files where file.pathExtension == "wav" && !FileLinks.isLink(file) {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if now.timeIntervalSince(modified) >= lifetime || modified > now { try FileManager.default.removeItem(at: file) }
        }
    }
}

/// Purge and restore never follow links: a restored backup could aim one outside Murmur's storage.
enum FileLinks {
    static func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }
}

/// The 24-hour retry-audio window: how long audio left for retry or speaker separation
/// stays. User text that names the window is built from `text`.
enum RetryWindow {
    static let lifetime: TimeInterval = 24 * 60 * 60
    static let text = "\(Int(lifetime / 3600)) hours"
}

/// History-off keeps results only in memory for the running session.
enum HistoryMode: String, Codable {
    case on, off

    var persistsTranscripts: Bool { self == .on }

    static let offDisclosure = "With history off, Murmur does not save transcript history to disk. If insertion fails and Murmur quits or stops unexpectedly, that text cannot be recovered. Retry audio can still remain for up to \(RetryWindow.text), and learning can still save spellings in your dictionary. Turning history off does not delete existing history; delete it separately."
}
