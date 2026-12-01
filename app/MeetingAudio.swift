import Foundation

/// Chunk audio waiting for transcription, in `retry-audio/meetings/<meeting id>/`, named
/// `<stream>-<start ms>.wav`. A chunk is deleted once its line is saved. What a crash or a failed
/// transcription leaves is retry audio: offered as "Finish transcript", gone after 24 hours.
enum MeetingAudio {
    static func folder(_ root: URL, meeting id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    static func name(_ stream: MeetingStream, start: Double) -> String { "\(stream.rawValue)-\(Int((start * 1000).rounded())).wav" }
    static func parse(_ url: URL) -> (stream: MeetingStream, start: Double)? {
        guard url.pathExtension == "wav" else { return nil }
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let stream = MeetingStream(rawValue: String(parts[0])), let ms = Int(parts[1]), ms >= 0 else { return nil }
        return (stream, Double(ms) / 1000)
    }
    static func leftovers(_ root: URL, meeting id: String) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder(root, meeting: id), includingPropertiesForKeys: nil)) ?? []
        return urls.filter { parse($0) != nil }.sorted { parse($0)!.start < parse($1)!.start }
    }
    /// Removes folders of meetings that no longer exist (or are not to be kept), chunk files older
    /// than 24 hours, and anything that is not a chunk. `keep` holds the meeting ids still on record.
    /// `active` (the meeting recording now, and any still transcribing) is never touched: its folder
    /// holds the chunker's file being written, and deleting it stopped both streams in the first live tests.
    /// Returns how many expired items could not be deleted; the next purge tries them again.
    @discardableResult static func purge(_ root: URL, keep: Set<String>, active: Set<String> = [], now: Date = Date()) -> Int {
        let fm = FileManager.default
        var failed = 0
        func remove(_ url: URL) { do { try fm.removeItem(at: url) } catch { failed += 1 } }
        for folder in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            if active.contains(folder.lastPathComponent) { continue }
            guard keep.contains(folder.lastPathComponent) else { remove(folder); continue }
            for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
                let created = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                if parse(file) == nil || now.timeIntervalSince(created) >= RetryWindow.lifetime || created > now { remove(file) }
            }
            if ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).isEmpty { remove(folder) }
        }
        return failed
    }
}
