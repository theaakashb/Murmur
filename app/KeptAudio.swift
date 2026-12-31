import Foundation

/// The audio of meetings started with "Keep meeting audio" on: one owner-only file per meeting in
/// `meeting-audio/`, both streams mixed, so a transcript time is also the place in the file.
/// `<id>.wav` while recording; after Stop it is compressed to `<id>.m4a`. A quit in between leaves the
/// WAV, which plays too and is compressed at the next launch. The file lives as long as its meeting,
/// or as long as the damaged meeting file in `unreadable/`.
enum KeptAudio {
    /// Part of both on-screen texts: the app does not list a damaged meeting, and the size limit never removes one.
    static let damaged = "If Murmur can no longer read a meeting, its audio stays until History’s retention period ends, or until Delete All Data."
    static let explanation = "Off: audio is deleted once it is transcribed. On: each meeting you start from now on keeps its audio on this Mac, about 14 MB an hour, for as long as the meeting itself: until you delete either one, or History’s retention period or size limit removes the meeting. \(damaged) Let participants know. Murmur’s own backups do not include audio."

    static func wav(_ root: URL, meeting id: String) -> URL { root.appendingPathComponent(id + ".wav") }
    static func compressed(_ root: URL, meeting id: String) -> URL { root.appendingPathComponent(id + ".m4a") }
    /// The compressed file while it is being written.
    static func partial(_ root: URL, meeting id: String) -> URL { root.appendingPathComponent(id + ".partial.m4a") }

    /// The file to play: the compressed one once it is complete.
    static func file(_ root: URL, meeting id: String) -> URL? {
        [compressed(root, meeting: id), wav(root, meeting: id)].first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func files(_ root: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    }
    private static func meeting(_ url: URL) -> String { String(url.lastPathComponent.prefix { $0 != "." }) }

    /// Bytes on disk by meeting id.
    static func sizes(_ root: URL) -> [String: Int64] {
        files(root).reduce(into: [:]) { $0[meeting($1), default: 0] += Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    static func uncompressed(_ root: URL) -> Set<String> { Set(files(root).filter { $0.pathExtension == "wav" }.map(meeting)) }

    static func replaceWAV(_ root: URL, meeting id: String) throws {
        let fm = FileManager.default, partial = Self.partial(root, meeting: id), done = compressed(root, meeting: id)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partial.path)
        try? fm.removeItem(at: done)
        try fm.moveItem(at: partial, to: done)
        try fm.removeItem(at: wav(root, meeting: id))
    }
    static func delete(_ root: URL, meeting id: String) throws {
        for url in files(root) where meeting(url) == id { try FileManager.default.removeItem(at: url) }
    }
    /// Deletes everything that does not belong to a meeting in `keep`, which must be every meeting on record.
    /// Returns how many files could not be deleted; the next purge tries them again.
    static func purge(_ root: URL, keep: Set<String>) -> Int {
        files(root).filter { !keep.contains(meeting($0)) }.reduce(0) { failed, url in
            do { try FileManager.default.removeItem(at: url); return failed } catch { return failed + 1 }
        }
    }
}
