import Foundation

// Owner-only private JSON file IO shared by the dictionary, cues, learning and the controller. Throws `StoreError`.

/// A message-carrying error shared by the dictionary, cue, learning and private-file stores; the controller shows its text.
struct StoreError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Owner-only private JSON files with atomic replacement, using FileManager only.
/// The containing directory is 0700, so the short interval before the file's own 0600
/// attribute is applied is not readable by other users.
enum PrivateFiles {
    static func prepareDirectory(_ url: URL) throws {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: url.path) {
            guard attrs[.type] as? FileAttributeType == .typeDirectory else {
                throw StoreError("Private storage requires a real directory")
            }
        } else {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    /// Creates a new empty file that must not exist and is not followed through a link, owner-only from the first byte.
    /// The open descriptor, or nil when it cannot be created.
    static func createExclusive(_ url: URL) -> Int32? {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        return fd >= 0 ? fd : nil
    }

    static func write(_ data: Data, to url: URL) throws {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           attrs[.type] as? FileAttributeType != .typeRegular {
            throw StoreError("Private file is not a regular file")
        }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// nil when the file does not exist yet.
    static func read(_ url: URL) throws -> Data? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        guard attrs[.type] as? FileAttributeType == .typeRegular else {
            throw StoreError("Private file is not a regular file")
        }
        return try Data(contentsOf: url)
    }
}

/// A store's JSON file: a `version` field (always 1) beside the store's own keys.
protocol VersionedFormat: Codable { var version: Int { get } }

extension PrivateFiles {
    /// The decoded file, nil when it does not exist yet; throws `unsupported` for any version but 1.
    static func readVersioned<T: VersionedFormat>(_ type: T.Type, in directory: URL, file: URL, unsupported: String) throws -> T? {
        try prepareDirectory(directory)
        guard let data = try read(file) else { return nil }
        let decoded = try JSONDecoder().decode(T.self, from: data)
        guard decoded.version == 1 else { throw StoreError(unsupported) }
        return decoded
    }

    static func writeVersioned<T: VersionedFormat>(_ value: T, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try write(try encoder.encode(value), to: file)
    }
}
