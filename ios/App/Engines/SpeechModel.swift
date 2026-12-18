import Combine
import FluidAudio
import Foundation

enum SpeechModelError: Error { case notDownloaded }

/// Where the speech model is: files downloading, loading into memory (preparing), or ready to transcribe.
enum SpeechModelState: Equatable {
    case notDownloaded
    case downloading(progress: Double?)
    case preparing
    case ready
    case failed(String)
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
    func unload() {
        unloadPending = true
        unloadIfIdle()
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
    private let downloader: @MainActor (_ progress: @escaping @MainActor (Double?) -> Void) async throws -> Void
    private var preparing: Task<Void, Error>?

    init(loader: SpeechModelLoader = SpeechModelLoader(),
         filesPresent: @escaping () -> Bool = { AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory()) },
         downloader: @escaping @MainActor (_ progress: @escaping @MainActor (Double?) -> Void) async throws -> Void = { progress in
             try await ModelStore.shared.downloadParakeet(onProgress: progress)
         }) {
        self.loader = loader
        self.filesPresent = filesPresent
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

    /// Loads the model into memory. Concurrent callers share one load.
    func prepare() async throws {
        guard filesPresent() else { set(.notDownloaded); throw SpeechModelError.notDownloaded }
        if case .downloading = state { throw SpeechModelError.notDownloaded }   // partial files are not a model to load
        if state == .ready { return }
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
            set(.ready)
        } catch {
            preparing = nil
            set(.failed(error.localizedDescription))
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
            return text
        } catch {
            await loader.release()
            throw error
        }
    }

    /// Frees the speech model under critical memory pressure, after any dictation in flight. Readiness is unchanged:
    /// the next transcription reloads it.
    func unload() async { await loader.unload() }
}
