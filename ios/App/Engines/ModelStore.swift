import CryptoKit
import FluidAudio
import Foundation

enum ModelID: CaseIterable { case murmurCleanupQ8, lfmStockQ4 }

enum ModelStoreError: Error { case badStatus(Int), checksumMismatch, unsupported }

/// Downloads the cleanup GGUFs into Application Support, verified against the pinned SHA-256, and the speech model.
@MainActor final class ModelStore: ObservableObject {
    // Read from any context; it is only handed out, and every mutation runs on the main actor.
    static let shared = ModelStore()

    struct Pin { let repo: String, revision: String, file: String, sha256: String
        var url: URL { URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(file)")! } }

    /// Revisions and digests come from the Hugging Face API (metadata only).
    nonisolated static let pins: [ModelID: Pin] = [
        .murmurCleanupQ8: Pin(repo: "clouddevaakash/murmur-cleanup-1.2b-gguf", revision: "d31cf657a996e4fe3e43168f697ad259ae62e474",
                              file: "murmur-cleanup-1.2b-Q8_0.gguf", sha256: "6909965c4a8ff8ab72c9439d35ca5ae395e9fdabad703853dc536ba230882a22"),
        .lfmStockQ4: Pin(repo: "LiquidAI/LFM2.5-1.2B-Instruct-GGUF", revision: "8ed288026e23958ad9dfa92d53ed773a8eee7125",
                         file: "LFM2.5-1.2B-Instruct-Q4_K_M.gguf", sha256: "b1b3de114215d9507409a662a501a631095a479a419584e8a2ded6304b19b4f5"),
    ]

    /// 0...1 while a download runs, absent otherwise.
    @Published var progress: [ModelID: Double] = [:]

    private nonisolated let directory: URL
    private let cleanupSupported: () -> Bool

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory),
         cleanupSupported: @escaping () -> Bool = { CleanupModelSupport.isSupported }) {
        self.directory = directory
        self.cleanupSupported = cleanupSupported
    }

    private nonisolated func path(_ id: ModelID) -> URL { directory.appending(path: Self.pins[id]!.file) }

    /// The verified file, or nil when it is not downloaded. Files are moved into place only after the digest matched.
    nonisolated func localURL(_ id: ModelID) -> URL? {
        let url = path(id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func download(_ id: ModelID) async throws {
        // A phone that cannot run the cleanup model downloads no cleanup GGUF, whatever screen asks (Diagnostics included).
        if !cleanupSupported() { throw ModelStoreError.unsupported }
        let pin = Self.pins[id]!
        progress[id] = 0
        defer { progress[id] = nil }
        let (temp, response) = try await URLSession.shared.download(from: pin.url, delegate: Progress { [weak self] fraction in
            Task { @MainActor in self?.progress[id] = fraction }
        })
        defer { try? FileManager.default.removeItem(at: temp) }
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw ModelStoreError.badStatus(status) }
        guard try await Task.detached(priority: .utility, operation: { try Self.sha256(of: temp) }).value == pin.sha256 else { throw ModelStoreError.checksumMismatch }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = path(id)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temp, to: target)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var excluded = target; try excluded.setResourceValues(values)
    }

    /// Parakeet TDT v3 is fetched and cached by FluidAudio; `SpeechModel` owns its readiness state.
    func downloadParakeet(onProgress: @escaping @MainActor (Double?) -> Void = { _ in }) async throws {
        try await AsrModels.download(version: .v3) { p in
            Task { @MainActor in onProgress(p.fractionCompleted) }
        }
    }

    func delete(_ id: ModelID) { try? FileManager.default.removeItem(at: path(id)) }

    /// On a phone that cannot run the cleanup model, removes any cleanup GGUF an earlier build downloaded: it could
    /// never be used or deleted from Settings there, and nothing may load it.
    func removeUnsupportedModels() {
        guard !cleanupSupported() else { return }
        for id in ModelID.allCases { delete(id) }
    }

    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private final class Progress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let report: @Sendable (Double) -> Void
        init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten written: Int64, totalBytesExpectedToWrite total: Int64) {
            if total > 0 { report(Double(written) / Double(total)) }
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}
