import Foundation

/// Raw 16 kHz mono Float32 recordings remain in private app storage until delivered or discarded.
final class RecordingArchive {
    static let appDirectory = URL.applicationSupportDirectory.appendingPathComponent("Recordings", isDirectory: true)
    let directory: URL
    init(directory: URL = RecordingArchive.appDirectory) {
        self.directory = directory
    }
    func create() throws -> (UUID, FileHandle) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID(), url = path(id)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            try Data().write(to: marker(id), options: .atomic)
            return (id, try FileHandle(forWritingTo: url))
        } catch {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: marker(id))
            throw error
        }
    }
    private func marker(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString).appendingPathExtension("incomplete") }
    func isIncomplete(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: marker(id).path) }
    func markComplete(_ id: UUID) throws {
        if isIncomplete(id) { try FileManager.default.removeItem(at: marker(id)) }
    }
    private func historyMarker(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString).appendingPathExtension("not-in-history") }
    /// The recording's text was handed over, but its History entry could not be written: the audio stays so Recover can add it.
    func isNotInHistory(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: historyMarker(id).path) }
    func markNotInHistory(_ id: UUID) throws { try Data().write(to: historyMarker(id)) }
    func path(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString).appendingPathExtension("pcm") }
    func recordings() throws -> [UUID] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "pcm" }.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
    }
    func samples(_ id: UUID) throws -> [Float] {
        let data = try Data(contentsOf: path(id))
        let usableBytes = data.count - data.count % MemoryLayout<Float>.size
        guard usableBytes == data.count || isIncomplete(id) else { throw CocoaError(.fileReadCorruptFile) }
        return data.withUnsafeBytes { bytes in
            stride(from: 0, to: usableBytes, by: MemoryLayout<Float>.size).map { bytes.loadUnaligned(fromByteOffset: $0, as: Float.self) }
        }
    }
    /// When a recording began and how many samples its file holds, without reading the audio.
    func info(_ id: UUID) -> (at: Date, samples: Int)? {
        guard let file = try? FileManager.default.attributesOfItem(atPath: path(id).path),
              let at = file[.creationDate] as? Date, let bytes = file[.size] as? Int else { return nil }
        return (at, bytes / MemoryLayout<Float>.size)
    }
    /// Removes recordings last written before `cutoff`.
    func purge(olderThan cutoff: Date) throws {
        for id in try recordings() {
            let modified = (try? FileManager.default.attributesOfItem(atPath: path(id).path)[.modificationDate] as? Date) ?? nil
            if let modified, modified < cutoff { try discard(id) }
        }
    }
    func discard(_ id: UUID) throws {
        try FileManager.default.removeItem(at: path(id))
        try? FileManager.default.removeItem(at: historyMarker(id))
        try markComplete(id)
    }
}
