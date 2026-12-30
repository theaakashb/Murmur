import Foundation

/// One JSON file per meeting in `history/meetings/`, owner-only, written atomically. Inside the
/// History folder, so Delete All Data removes it with History.
struct MeetingStore {
    let directory: URL
    init(directory: URL) throws {
        self.directory = directory
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: directory.path) {
            guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw RetentionError("Meetings require a real directory") }
        } else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }
    private func file(_ id: String) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw RetentionError("Invalid meeting identifier") }
        return directory.appendingPathComponent(id + ".json")
    }
    func save(_ meeting: Meeting) throws {
        let url = try file(meeting.id)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path), attrs[.type] as? FileAttributeType != .typeRegular {
            throw RetentionError("Meeting file is not a regular file")
        }
        try JSONEncoder().encode(meeting).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    /// Newest first. A file that cannot be read moves to `unreadable/` (still expiring by date) so one
    /// damaged meeting cannot hide the rest. Its new name starts with the meeting's id, which `ids()` reads back.
    func meetings() throws -> [Meeting] {
        var found: [Meeting] = []
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey]) where url.pathExtension == "json" {
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
            if let meeting = try? JSONDecoder().decode(Meeting.self, from: Data(contentsOf: url)),
               UUID(uuidString: meeting.id) != nil, url.lastPathComponent == meeting.id + ".json" {
                found.append(meeting); continue
            }
            try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let id = url.deletingPathExtension().lastPathComponent
            let name = (UUID(uuidString: id) == nil ? "" : id + ".") + UUID().uuidString + ".json"
            try FileManager.default.moveItem(at: url, to: unreadable.appendingPathComponent(name))
        }
        return found.sorted { $0.recordedAt > $1.recordedAt }
    }
    var unreadable: URL { directory.appendingPathComponent("unreadable", isDirectory: true) }
    /// Every meeting on disk, the damaged ones in `unreadable/` included, without reading the files.
    func ids() throws -> Set<String> {
        let fm = FileManager.default
        var files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        if !FileLinks.isLink(unreadable), fm.fileExists(atPath: unreadable.path) { files += try fm.contentsOfDirectory(at: unreadable, includingPropertiesForKeys: nil) }
        return Set(files.filter { $0.pathExtension == "json" }.map { String($0.lastPathComponent.prefix { $0 != "." }) })
    }
    func exists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: directory.appendingPathComponent(id + ".json").path) }
    func delete(_ id: String) throws { try FileManager.default.removeItem(at: try file(id)) }
    func size(_ id: String) -> Int64 {
        ((try? file(id)).flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber })?.int64Value ?? 0
    }
    /// Damaged files still hold meeting text, so they expire by their modification date.
    func purgeUnreadable(cutoff: Date) throws {
        let files = FileLinks.isLink(unreadable) ? [] : (try? FileManager.default.contentsOfDirectory(at: unreadable, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in files where !FileLinks.isLink(url) && ((try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture) <= cutoff {
            try FileManager.default.removeItem(at: url)
        }
    }
}
