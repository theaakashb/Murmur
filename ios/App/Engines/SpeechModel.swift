import Combine
import FluidAudio
import Foundation

enum SpeechModelError: Error { case notDownloaded }

/// Where the speech model is: files downloading, loading into memory (preparing), or ready to transcribe.
/// `unloaded` is a model that was ready and was freed under memory pressure: it reloads on the next use.
enum SpeechModelState: Equatable {
    case notDownloaded
    case downloading(progress: Double?)
    case preparing
    case ready
    case unloaded
    case failed(String)

    /// What the keyboard, Home and the Live Activity may claim: only a loaded model is ready.
    var readiness: SpeechReadiness {
        switch self {
        case .ready: return .ready
        case .preparing, .downloading: return .loading
        case .notDownloaded, .unloaded, .failed: return .unavailable
        }
    }
}

/// The one speech-model loader shared by the guide and the live pipeline: one Parakeet manager and one load in flight.
/// Memory relief never cancels a load or pulls the model out from under a transcription: an unload asked for while
/// a transcription is running or waiting on the load waits until the last one finishes.
actor SpeechModelLoader {
    private let transcriber: Transcriber
    private var loading: Task<Void, Error>?
    private var loaded = false
    private var transcribing = 0   // transcriptions in flight, including those still waiting on the load
    private var unloadPending = false

    init(transcriber: Transcriber = ParakeetTranscriber()) { self.transcriber = transcriber }

    /// Whether the model is in memory right now; `prepare` re-checks this before announcing ready, because a
    /// memory-pressure unload can free the model right after a load finishes.
    var isLoaded: Bool { loaded }

    /// Loads the model once; concurrent callers share the same load, and a failed load can be retried.
    func prepare() async throws {
        if loaded { return }
        if loading == nil {
            let transcriber = self.transcriber
            loading = Task {
                try await transcriber.load()
                loaded = true
                unloadIfIdle()   // relief asked for during a warm-up with nobody waiting to transcribe
            }
        }
        do { try await loading?.value } catch { loading = nil; unloadIfIdle(); throw error }
    }

    func transcribe(_ samples: [Float]) async throws -> String {
        hold()
        defer { release() }
        try await prepare()
        return try await transcriber.transcribe(samples)
    }

    /// Marks a transcription as in flight from before it waits on the load, so a pending unload waits for it.
    func hold() { transcribing += 1 }
    func release() { transcribing -= 1; unloadIfIdle() }

    /// Frees the loaded model under memory pressure; the next transcription loads it again. Deferred while a
    /// transcription is in flight or a load is running, so a dictation never fails because memory was relieved.
    /// Never waits: returns true when nothing is loaded any more, false when the free was deferred.
    @discardableResult
    func unload() -> Bool {
        unloadPending = true
        unloadIfIdle()
        return !loaded
    }

    private func unloadIfIdle() {
        guard unloadPending, transcribing == 0, loaded || loading == nil else { return }
        unloadPending = false
        guard loaded else { return }
        loaded = false
        loading = nil
        transcriber.unload()
    }
}

/// One speech model for the whole app: its readiness (downloading, preparing, ready) and the loader the guide,
/// Settings and the live pipeline share. File presence is not ready: the first load after install took 23 s.
@MainActor
final class SpeechModel: ObservableObject {
    static let shared = SpeechModel()

    @Published private(set) var state: SpeechModelState
    let loader: SpeechModelLoader
    private let filesPresent: () -> Bool
    private let removeFiles: () throws -> Void
    private let downloader: @MainActor (_ progress: @escaping @MainActor (Double?) -> Void) async throws -> Void
    private var preparing: Task<Void, Error>?
    private var retrying = false

    init(loader: SpeechModelLoader = SpeechModelLoader(),
         filesPresent: @escaping () -> Bool = { AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory()) },
         removeFiles: @escaping () throws -> Void = { try FileManager.default.removeItem(at: AsrModels.defaultCacheDirectory()) },
         downloader: @escaping @MainActor (_ progress: @escaping @MainActor (Double?) -> Void) async throws -> Void = { progress in
             try await ModelStore.shared.downloadParakeet(onProgress: progress)
             NeuralEngineCache.stored().noteWarm()   // the download ends by loading each part on the Neural Engine
         }) {
        self.loader = loader
        self.filesPresent = filesPresent
        self.removeFiles = removeFiles
        self.downloader = downloader
        let present = filesPresent()
        state = present ? .preparing : .notDownloaded
        if present { startPreparing() }
    }

    /// Downloads the model when it is not on disk, then starts preparing it while other downloads continue.
    func downloadIfNeeded() async throws {
        guard !filesPresent() else { startPreparing(); return }
        set(.downloading(progress: 0))
        do {
            try await downloader { [weak self] p in self?.set(.downloading(progress: p)) }
        } catch is CancellationError {
            set(filesPresent() ? .preparing : .notDownloaded)
            throw CancellationError()
        } catch {
            set(.failed(error.localizedDescription))
            throw error
        }
        set(.preparing)
        startPreparing()
    }

    /// The user asked for the download again. Files on disk get one more load, and only when that fails too are they
    /// taken for damaged and replaced. Nothing else deletes them: a refused load says nothing about the files.
    func retryDownload() async throws {
        if retrying { return }
        if case .downloading = state { return }
        retrying = true   // a second tap must not delete what the first one downloads
        defer { retrying = false }
        if filesPresent() {
            do { return try await prepare() } catch {
                guard case .failed = state, !(error is CancellationError) else { throw error }
                try removeFiles()
            }
        }
        try await downloadIfNeeded()
    }

    /// Loads the model into memory. Concurrent callers share one load.
    func prepare() async throws {
        if case .downloading = state { throw SpeechModelError.notDownloaded }   // partial files are not a model to load
        guard filesPresent() else { set(.notDownloaded); throw SpeechModelError.notDownloaded }
        if state == .ready, await loader.isLoaded { return }
        set(.preparing)
        let task: Task<Void, Error>
        if let preparing {
            task = preparing
        } else {
            let loader = self.loader
            task = Task { try await loader.prepare() }
            preparing = task
        }
        do {
            try await task.value
            // Memory relief can free the model in the moment the load finishes: readiness follows the loader,
            // so a freed model shows as unloaded instead of promising a ready one, and the next use loads again.
            if await loader.isLoaded { set(.ready) } else { preparing = nil; set(.unloaded) }
        } catch {
            preparing = nil
            // Another caller of this same load may already be downloading the files again.
            if case .downloading = state {} else { set(.failed(error.localizedDescription)) }
            throw error
        }
    }

    private func set(_ s: SpeechModelState) { if state != s { state = s } }

    /// Starts preparing without waiting, so the UI shows preparing while the cleanup model downloads.
    func startPreparing() {
        guard preparing == nil, state != .ready else { return }
        Task { try? await self.prepare() }
    }

    /// Holds the loader from before the wait on the load, so memory relief cannot unload the model under this dictation.
    func transcribe(_ samples: [Float]) async throws -> String {
        await loader.hold()
        do {
            try await prepare()
            let text = try await loader.transcribe(samples)
            await loader.release()
            await noteIfFreed()
            return text
        } catch {
            await loader.release()
            await noteIfFreed()
            throw error
        }
    }

    /// Frees the speech model under critical memory pressure, after any dictation in flight. Readiness then says
    /// unloaded, and the reload starts when listening begins or a dictation starts (`warm`), not after the user
    /// has finished talking. A free deferred behind a dictation is reported when that dictation releases the loader.
    func unload() async {
        if await loader.unload() { markUnloaded() }
    }

    /// A deferred unload runs when the last transcription releases the loader: readiness follows it.
    private func noteIfFreed() async {
        if state == .ready, !(await loader.isLoaded) { markUnloaded() }
    }

    /// The finished load task is dropped too, so the next `prepare` starts a new load instead of reusing it.
    private func markUnloaded() {
        guard state == .ready else { return }
        preparing = nil
        set(.unloaded)
    }

    /// Whether the model's files are on disk. A failed download that left none is gated like not downloaded.
    var hasFiles: Bool { filesPresent() }
}
