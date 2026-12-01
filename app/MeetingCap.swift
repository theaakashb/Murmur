import Foundation

/// The 50 MB History cap counts meetings (they live inside the History folder), so they join the
/// same oldest-first list as dictations. Otherwise meetings over the cap would drop every dictation.
struct CappedHistoryItem: RetainedHistoryItem {
    let id: String
    let recordedAt: Date
    let isMeeting: Bool
}

enum MeetingCap {
    @discardableResult
    static func enforce(entries: [(id: String, recordedAt: Date)], meetings: [Meeting], historyDirectory: URL, meetingStore: MeetingStore,
                        retention: HistoryRetention, capBytes: Int64 = HistoryCap.defaultCapBytes,
                        deleteEntry: (String) throws -> Void) throws -> HistoryCapResult<CappedHistoryItem> {
        var sizes: [String: Int64] = [:]
        for entry in entries {
            sizes[entry.id] = ((try? FileManager.default.attributesOfItem(atPath: historyDirectory.appendingPathComponent(entry.id + ".json").path))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        for meeting in meetings { sizes[meeting.id] = meetingStore.size(meeting.id) }
        let items = entries.map { CappedHistoryItem(id: $0.id, recordedAt: $0.recordedAt, isMeeting: false) }
            + meetings.map { CappedHistoryItem(id: $0.id, recordedAt: $0.recordedAt, isMeeting: true) }
        let other = max(0, try HistoryCap.usage(directory: historyDirectory) - sizes.values.reduce(0, +))
        let result = HistoryCap.plan(entries: items, sizes: sizes, otherBytes: other, retention: retention, capBytes: capBytes)
        for item in result.dropped { if item.isMeeting { try meetingStore.delete(item.id) } else { try deleteEntry(item.id) } }
        return result
    }
}
