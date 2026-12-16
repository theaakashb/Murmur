import Foundation

// Managed local cleanup: the Murmur Cleanup 1.2B model (an LFM2.5-1.2B-Instruct fine-tune, LFM Open License v1.0, pinned in artifact-pins.json) run by the bundled
// LocalCleanupRunner helper over stdin/stdout. No network is used for inference and no transcript is logged. The model has
// one fixed prompt, so this provider reads the typed `CleanupInput` (or `PresetInput`) and ignores the built prompt text:
// the helper turns the raw terms and screen context into the header lines (PromptHeader.swift), rewrite presets go as `[mode:]`,
// and custom instructions are not followed.

enum LocalCleanupIdentity {
    static let modelName = "Murmur Cleanup 1.2B"
    static let helperName = "LocalCleanupRunner"
    static let repository = "clouddevaakash/murmur-cleanup-1.2b"
    /// The first 7 characters of the pinned revision (artifact-pins.json).
    static let revision = "af5bdb6"
    /// Recorded in History: the pinned repository and revision.
    static let modelID = "\(repository)@\(revision)"
    /// Every release's folder starts with this; the current one is `directory`.
    static let folderPrefix = "murmur-cleanup-1.2b"
    /// Raise with every new pinned revision so the older folder is retired.
    static let folderRevision = 1
    /// The replaced Murmur Cleanup 2B's folders (the base name or `-r<N>`, any N) are all retired.
    static let replacedFolderPrefix = "murmur-cleanup-2b"
    /// A stable app-owned location, not a user setting.
    static func directory(home: URL) -> URL {
        modelsFolder(home: home).appendingPathComponent("\(folderPrefix)-r\(folderRevision)")
    }
    static func modelsFolder(home: URL) -> URL { home.appendingPathComponent("Library/Application Support/Dictation/Models") }
    /// Earlier releases' folders in the app's own Models folder (never a chosen one): only directories named exactly the base name or
    /// `-r<N>` with N below the current revision, every Murmur Cleanup 2B folder of that shape, and the old model. Anything else is never touched.
    static func retiredFolders(home: URL) -> [URL] {
        let models = modelsFolder(home: home)
        func revision(_ name: String, _ prefix: String) -> Int? {
            if name == prefix { return 0 }
            let marker = "\(prefix)-r"
            guard name.hasPrefix(marker), let revision = Int(name.dropFirst(marker.count)), revision >= 0, name == "\(marker)\(revision)" else { return nil }
            return revision
        }
        let older = ((try? FileManager.default.contentsOfDirectory(atPath: models.path)) ?? []).filter { name in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: models.appendingPathComponent(name).path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
            if revision(name, replacedFolderPrefix) != nil { return true }
            return (revision(name, folderPrefix) ?? .max) < folderRevision
        }.sorted()
        return (older + ["vedu-scribe-0.8b"]).map { models.appendingPathComponent($0) }
    }
}

struct LocalCleanupRequest: Equatable, Sendable {
    var text: String
    /// "formal" for Professional (the model's `[tone: formal]` header), otherwise "casual".
    var tone: String
    var terms: [String]
    /// "email", "notes" or "prompt" for a rewrite preset; empty for cleanup.
    var mode = ""
    /// Empty for none or for a preset.
    var screen = ScreenContext()
}

/// Longest input accepted by one request; the helper also checks the token count.
let localCleanupMaximumCharacters = 4_000

struct LocalModelCleanupProvider: CleanupProvider {
    let id = ProviderID.localModel
    /// Nil when the model and helper are installed.
    var status: @Sendable () -> OnDeviceModelUnavailable? = { LocalCleanupRunner.installedStatus() }
    var generate: @Sendable (LocalCleanupRequest) async throws -> String = { try await LocalCleanupRunner.shared.clean($0) }
    var modelID: String? { LocalCleanupIdentity.modelID }
    /// One fixed prompt: screen context and presets go as header lines; style notes are not followed.
    var shape: CleanupShape { CleanupShape(sectionTarget: 150, keepsCorrectionsAttached: true, fixedPrompt: true, checksProfessional: true, naturalIsModelPass: true) }
    var disclosure: DataDisclosure {
        DataDisclosure(provider: id, stage: .cleanup, destinationHost: "\(LocalCleanupIdentity.modelName), downloaded to this Mac", leavesDevice: [],
                       staysOnDevice: ["the transcript"], retentionNote: "")
    }

    func cleanup(_ messages: CleanupMessages) async throws -> String {
        if let preset = messages.preset {
            if let reason = status() { throw ProviderError.modelUnavailable(id, reason) }
            guard preset.transcript.count <= localCleanupMaximumCharacters else { throw ProviderError.payloadTooLarge(id, limitBytes: nil) }
            let mode = switch preset.kind { case .aiPrompt: "prompt"; case .email: "email"; case .notes: "notes" }
            return try await generate(LocalCleanupRequest(text: preset.transcript, tone: "casual", terms: preset.terms, mode: mode))
        }
        // Meeting notes and voice edits carry no typed input: this model cannot follow them, so they are refused, not approximated.
        guard let input = messages.input else { throw ProviderError.invalidConfiguration(id) }
        if let reason = status() { throw ProviderError.modelUnavailable(id, reason) }
        guard input.raw.count <= localCleanupMaximumCharacters else { throw ProviderError.payloadTooLarge(id, limitBytes: nil) }
        return try await generate(LocalCleanupRequest(text: input.raw, tone: input.options.professional ? "formal" : "casual", terms: input.terms,
                                                      screen: input.context ?? ScreenContext()))
    }

    func validate() async throws { if let reason = status() { throw ProviderError.modelUnavailable(id, reason) } }

    func prewarm() { if status() == nil { Task { await LocalCleanupRunner.shared.warm() } } }
}

/// One helper process, one request at a time, a fresh chat per request inside it. Cancelling or timing out ends only this
/// child; the next request starts a new one. It also exits when idle, on memory pressure and at quit.
actor LocalCleanupRunner {
    static let shared = LocalCleanupRunner()
    static var modelDirectory = LocalCleanupIdentity.directory(home: FileManager.default.homeDirectoryForCurrentUser)
    /// Full pinned-checksum check of the installed files, set by the app; nil (checks) skips it.
    nonisolated(unsafe) static var verifier: (@Sendable () -> Bool)?
    static var helperURL: URL? = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(LocalCleanupIdentity.helperName)

    static func installedStatus() -> OnDeviceModelUnavailable? {
        guard let helper = helperURL, FileManager.default.isExecutableFile(atPath: helper.path),
              FileManager.default.fileExists(atPath: modelDirectory.appendingPathComponent("model.safetensors").path) else { return .modelNotDownloaded }
        return nil
    }

    private let executable: URL?, directory: URL
    private let startupSeconds: TimeInterval, requestSeconds: TimeInterval, idleSeconds: TimeInterval
    private var process: Process?
    private var input: FileHandle?
    private var generation = 0
    private var queue: [String] = []
    private var exited = true
    private var waiter: CheckedContinuation<String?, Never>?
    private var busy = false
    private var owner: UUID?
    private var waiting: [(ticket: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private var verified = false
    private var evictWhenFree = false
    private var nextID = 1
    private var idleTask: Task<Void, Never>?
    private var pressure: DispatchSourceMemoryPressure?

    init(executable: URL? = LocalCleanupRunner.helperURL, directory: URL = LocalCleanupRunner.modelDirectory,
         startupSeconds: TimeInterval = 60, requestSeconds: TimeInterval = 30, idleSeconds: TimeInterval = 300) {
        self.executable = executable; self.directory = directory
        self.startupSeconds = startupSeconds; self.requestSeconds = requestSeconds; self.idleSeconds = idleSeconds
    }

    func clean(_ request: LocalCleanupRequest) async throws -> String {
        let id = ProviderID.localModel, ticket = UUID()
        // Cancelling a queued request removes only that request; cancelling the active one ends only its own child.
        let acquired = await withTaskCancellationHandler { await acquire(ticket) } onCancel: { Task { await self.cancel(ticket) } }
        guard acquired else { throw ProviderError.cancelled }
        defer { release() }
        if Task.isCancelled { throw ProviderError.cancelled }
        idleTask?.cancel()
        if !verified {
            // Verified once per launch of the app, off this actor's queue; remove/download resets it (shutdown).
            let check = Self.verifier
            let ok = await Task.detached { check?() ?? true }.value
            guard ok else { throw ProviderError.modelUnavailable(id, .modelDamaged) }
            verified = true
            if Task.isCancelled { throw ProviderError.cancelled }
        }
        let reply = await withTaskCancellationHandler { await roundTrip(request) } onCancel: { Task { await self.cancel(ticket) } }
        scheduleIdle()
        if Task.isCancelled { terminate(); throw ProviderError.cancelled }
        switch reply {
        case .text(let text): return text
        case .tooLong: throw ProviderError.payloadTooLarge(id, limitBytes: nil)
        case .timeout: throw ProviderError.timeout(id)
        case .failed: throw ProviderError.malformedResponse(id)
        case .notReady: throw ProviderError.modelUnavailable(id, .loadFailed)
        }
    }

    /// Verifies the files and loads the model ahead of the first request (route selected, dictation started), so that
    /// cost is not inside a dictation. Does nothing while a request runs or when the model is not installed.
    func warm() async {
        guard !busy, Self.installedStatus() == nil, await acquire(UUID()) else { return }
        defer { release() }
        idleTask?.cancel()
        if !verified {
            let check = Self.verifier
            guard await Task.detached(operation: { check?() ?? true }).value else { return }
            verified = true
        }
        if process == nil, launch() { if await nextLine(timeout: startupSeconds) == nil { terminate() } }
        scheduleIdle()
    }

    /// Ends the helper (idle, memory pressure, quit). Safe at any time; an in-flight request fails and falls back.
    func shutdown() { idleTask?.cancel(); verified = false; terminate() }


    private enum Reply { case text(String), tooLong, timeout, failed, notReady }
    private struct Hello: Decodable { var ready: Bool }

    private func acquire(_ ticket: UUID) async -> Bool {
        if Task.isCancelled { return false }
        if !busy { busy = true; owner = ticket; return true }
        return await withCheckedContinuation { waiting.append((ticket, $0)) }
    }
    private func release() {
        if waiting.isEmpty {
            busy = false; owner = nil
            if evictWhenFree { evictWhenFree = false; terminate() }
        } else { let next = waiting.removeFirst(); owner = next.ticket; next.continuation.resume(returning: true) }
    }
    private func cancel(_ ticket: UUID) {
        if owner == ticket { terminate() }
        else if let index = waiting.firstIndex(where: { $0.ticket == ticket }) { waiting.remove(at: index).continuation.resume(returning: false) }
    }

    private func roundTrip(_ request: LocalCleanupRequest) async -> Reply {
        if process == nil {
            guard launch() else { return .failed }
            guard let hello = await nextLine(timeout: startupSeconds) else { terminate(); return .timeout }
            guard (try? JSONDecoder().decode(Hello.self, from: Data(hello.utf8)))?.ready == true else { terminate(); return .notReady }
        }
        let id = nextID; nextID += 1
        let body: [String: Any] = ["id": id, "text": request.text, "tone": request.tone, "terms": request.terms, "mode": request.mode,
                                  "screen": ["selected": request.screen.selected, "clipboard": request.screen.clipboard, "window": request.screen.window]]
        guard let data = try? JSONSerialization.data(withJSONObject: body), let input else { terminate(); return .failed }
        do { try input.write(contentsOf: data + Data("\n".utf8)) } catch { terminate(); return .failed }
        guard let line = await nextLine(timeout: requestSeconds) else { terminate(); return .timeout }
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], object["id"] as? Int == id else { terminate(); return .failed }
        if let text = object["text"] as? String { return .text(text) }
        return (object["error"] as? String) == "too-long" ? .tooLong : .failed
    }

    private func launch() -> Bool {
        guard let executable else { return false }
        let task = Process(), inPipe = Pipe(), outPipe = Pipe()
        task.executableURL = executable; task.arguments = [directory.path]
        task.environment = ["PATH": "/usr/bin:/bin", "HF_HUB_OFFLINE": "1"]
        task.standardInput = inPipe; task.standardOutput = outPipe; task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return false }
        generation += 1; let mine = generation
        process = task; input = inPipe.fileHandleForWriting; queue = []; exited = false
        Task.detached { [weak self] in
            do { for try await line in outPipe.fileHandleForReading.bytes.lines { await self?.deliver(line, generation: mine) } } catch {}
            await self?.ended(generation: mine)
        }
        if pressure == nil {
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global())
            source.setEventHandler { [weak self] in Task { await self?.pressureEvent() } }
            source.resume(); pressure = source
        }
        return true
    }

    /// Memory pressure frees the model now if idle, or as soon as the request in flight finishes.
    private func pressureEvent() { if busy { evictWhenFree = true } else { terminate() } }

    private func deliver(_ line: String, generation mine: Int) {
        guard mine == generation else { return }
        // A reply this large is not ours; stop rather than buffer without bound.
        guard line.utf8.count <= 200_000 else { terminate(); return }
        if let waiter { self.waiter = nil; waiter.resume(returning: line) } else { queue.append(line) }
    }

    private func ended(generation mine: Int) {
        guard mine == generation else { return }
        exited = true; process = nil; input = nil
        if let waiter { self.waiter = nil; waiter.resume(returning: nil) }
    }

    private func nextLine(timeout: TimeInterval) async -> String? {
        if !queue.isEmpty { return queue.removeFirst() }
        if exited { return nil }
        let mine = generation
        let timer = Task { try? await Task.sleep(for: .seconds(timeout)); if !Task.isCancelled { self.timedOut(generation: mine) } }
        defer { timer.cancel() }
        return await withCheckedContinuation { waiter = $0 }
    }

    private func timedOut(generation mine: Int) { if mine == generation { terminate() } }

    private func terminate() {
        process?.terminate()
        process = nil; input = nil; exited = true; generation += 1; queue = []
        if let waiter { self.waiter = nil; waiter.resume(returning: nil) }
    }

    private func scheduleIdle() {
        idleTask?.cancel()
        let seconds = idleSeconds
        idleTask = Task { try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { await self.idleExpired() } }
    }
    private func idleExpired() { if !busy { terminate() } }
}
