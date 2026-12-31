import Foundation

/// The file work behind Home's recovery list, run off the main thread on one serial queue.
/// Scans run in the order they were asked for, so the last one asked for sees every change made before it.
/// Holds only a directory value and the archive, whose sole state is its directory.
struct RecoveryScan: @unchecked Sendable {
    let store: SharedStore
    let archive: RecordingArchive

    struct Result { var all: [UUID] = []; var recoverable: [UUID] = []; var notInHistory: Set<UUID> = []; var error: String? }
    /// Test seam: told, for each scan, whether it ran on the main thread.
    static var onRun: ((Bool) -> Void)?

    /// Applies History retention to the archive, lists recordings, and leaves out the ones kept only for a keyboard
    /// delivery acknowledgement (they already produced their text). Sweeps delivery files whose recording is gone.
    func run(retentionCutoff: Date?) -> Result {
        Self.onRun?(Thread.isMainThread)
        var result = Result()
        if let cutoff = retentionCutoff { try? archive.purge(olderThan: cutoff) }
        do { result.all = try archive.recordings() } catch { result.error = error.localizedDescription }
        result.recoverable = result.all.filter { store.readDeliveryRecord(recording: $0) == nil }
        result.notInHistory = Set(result.recoverable.filter(archive.isNotInHistory))
        purgeDeliveryFiles(keeping: result.all)
        return result
    }

    /// Recordings whose delivery the keyboard acknowledged for that exact request and result.
    func acknowledged() -> [UUID] {
        ((try? archive.recordings()) ?? []).filter { id in
            guard let record = store.readDeliveryRecord(recording: id), let ack = store.readAck(request: record.request) else { return false }
            return ack.request == record.request && ack.result == id
        }
    }

    /// Delivery records and acknowledgements for recordings that no longer exist are removed, along with
    /// acknowledgement files left behind by older builds (`delivered-<recording>.json` holding a bare string).
    /// A recording created after the listing is checked on disk again before its record is removed.
    private func purgeDeliveryFiles(keeping ids: [UUID]) {
        let keep = Set(ids)
        let files = (try? FileManager.default.contentsOfDirectory(at: store.dir, includingPropertiesForKeys: nil)) ?? []
        var liveRequests = Set<UUID>()
        for url in files where url.lastPathComponent.hasPrefix("delivery-") && url.pathExtension == "json" {
            let name = url.lastPathComponent
            let idString = String(name.dropFirst("delivery-".count).dropLast(".json".count))
            let id = UUID(uuidString: idString)
            if let id, let record = store.readDeliveryRecord(recording: id),
               keep.contains(id) || FileManager.default.fileExists(atPath: archive.path(id).path) {
                liveRequests.insert(record.request)
                continue
            }
            if let id, let record = store.readDeliveryRecord(recording: id) {
                try? FileManager.default.removeItem(at: store.dir.appendingPathComponent(DeliveryContract.ackName(record.request)))
            }
            try? FileManager.default.removeItem(at: url)
        }
        for url in files where url.lastPathComponent.hasPrefix("delivered-") && url.pathExtension == "json" {
            let name = url.lastPathComponent
            let idString = String(name.dropFirst("delivered-".count).dropLast(".json".count))
            guard let request = UUID(uuidString: idString), liveRequests.contains(request) else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
        }
    }
}
