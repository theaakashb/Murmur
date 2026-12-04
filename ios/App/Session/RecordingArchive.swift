import Foundation

/// Raw 16 kHz mono Float32 recordings remain in private app storage until delivered or discarded.
final class RecordingArchive {
    let directory: URL
    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("Recordings", isDirectory: true)) {
        self.directory = directory
    }
    func create() throws -> (UUID, FileHandle) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID(), url = path(id)
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return (id, try FileHandle(forWritingTo: url))
    }
    func path(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString).appendingPathExtension("pcm") }
    func recordings() throws -> [UUID] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "pcm" }.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
    }
    func samples(_ id: UUID) throws -> [Float] {
        let data = try Data(contentsOf: path(id))
        guard data.count % MemoryLayout<Float>.size == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: MemoryLayout<Float>.size).map { bytes.loadUnaligned(fromByteOffset: $0, as: Float.self) }
        }
    }
    func discard(_ id: UUID) throws { try FileManager.default.removeItem(at: path(id)) }
}
