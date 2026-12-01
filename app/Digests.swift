import Foundation
import CryptoKit

// The one place that owns the pin rule: SHA-256 of the bytes, or git-blob SHA-1 over "blob <size>\0" + bytes.

enum ModelHashAlgorithm: Equatable {
    /// Plain SHA-256 of the file bytes (Hugging Face LFS `sha256`).
    case sha256
    /// SHA-1 of `"blob <size>\0" + bytes` (the `git_blob_sha1` field in the pins).
    case blobSHA1
}

/// Computes file digests. Injected so tests can count calls or simulate failures.
protocol FileHasher {
    /// Returns the lowercase hex digest. Must read in bounded chunks and throw
    /// `ModelDownloadError.cancelled` promptly once `isCancelled()` returns true.
    func hexDigest(of file: URL, algorithm: ModelHashAlgorithm, isCancelled: () -> Bool) throws -> String
}

/// Default hasher: streams the file in 1 MiB chunks through CryptoKit.
struct StreamingFileHasher: FileHasher {
    var chunkSize = 1 << 20

    func hexDigest(of file: URL, algorithm: ModelHashAlgorithm, isCancelled: () -> Bool) throws -> String {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file) } catch { throw ModelDownloadError.fileSystem }
        defer { try? handle.close() }
        switch algorithm {
        case .sha256:
            return try digest(SHA256(), prefix: nil, handle, isCancelled)
        case .blobSHA1:
            guard let size = fileSize(file) else { throw ModelDownloadError.fileSystem }
            // SHA-1 only matches the blob IDs Hugging Face publishes for non-LFS files; it is not a security boundary.
            return try digest(Insecure.SHA1(), prefix: Data("blob \(size)\0".utf8), handle, isCancelled)
        }
    }

    private func digest<H: HashFunction>(_ start: H, prefix: Data?, _ handle: FileHandle, _ isCancelled: () -> Bool) throws -> String {
        var hash = start
        if let prefix { hash.update(data: prefix) }
        while true {
            if isCancelled() { throw ModelDownloadError.cancelled }
            let chunk: Data
            do { chunk = try handle.read(upToCount: chunkSize) ?? Data() } catch { throw ModelDownloadError.fileSystem }
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

func fileSize(_ url: URL) -> Int64? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
          (attrs[.type] as? FileAttributeType) == .typeRegular else { return nil }
    return (attrs[.size] as? NSNumber)?.int64Value
}
