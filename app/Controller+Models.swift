// AppController: downloading and removing the transcription, dictionary, live-words and local cleanup models.
import AppKit

extension AppController {
    // MARK: Model download

    /// The shared flow for one model; the transcription, dictionary and live-words models refuse while dictating.
    private func flow(_ slot: ReferenceWritableKeyPath<AppController, ModelSlot>, gated: Bool = true, ready: ModelReady.Kind? = nil) -> ModelFlow<AppController> {
        var flow = ModelFlow(owner: self, slot: slot)
        if let ready, environment.sendsNotifications {
            flow.notify = (ask: { [weak self] in self?.readyNotifier.requestPermission() }, announce: { [weak self] in
                guard let self else { return }
                self.readyNotifier.post(ready, model: self[keyPath: slot].facts.displayName, shortcut: self.shortcutName)
            })
        }
        if gated {
            flow.downloadGate = { [weak self] in self.flatMap { ModelGate.downloadRefusal(isBusy: $0.isBusy, downloadsEnabled: $0.environment.downloadsModels, downloading: $0[keyPath: slot].inFlight) } }
            flow.removeGate = { [weak self] in self.flatMap { ModelGate.removeRefusal(isBusy: $0.isBusy, downloadsEnabled: $0.environment.downloadsModels, downloading: $0[keyPath: slot].inFlight) } }
        }
        return flow
    }

    /// A speech or dictionary model's removal: the helpers stop first, releasing their open model files before they are deleted.
    private func removeFlow(_ slot: ReferenceWritableKeyPath<AppController, ModelSlot>) -> ModelFlow<AppController> {
        var flow = flow(slot)
        flow.release = { [weak self] go in self?.warm.stopNow(); self?.meetingWarm.stopNow(); go() }
        return flow
    }

    func downloadModel() { downloadModel(confirmed: false) }
    func downloadModel(confirmed: Bool) {
        var flow = flow(\.modelSlot, ready: .speech)
        flow.didDownload = { [weak self] result in
            if case .success = result, let self, let target = self.modelSlot.downloader?.target {
                self.modelDirectory = target.path
                UserDefaults.standard[Prefs.modelDirectory] = target.path
            }
        }
        flow.download(confirmed: confirmed)
    }
    func downloadDictionaryModel() {
        var flow = flow(\.dictionarySlot)
        flow.willDownload = { [weak self] in self?.dictionarySupportFailed = false }
        flow.didDownload = { [weak self] _ in self?.prewarm() } // Compiles the new model now, not on the next dictation.
        flow.download()
    }
    func removeDictionaryModel() {
        var flow = removeFlow(\.dictionarySlot)
        flow.didRemove = { [weak self] in self?.dictionarySupportFailed = false; self?.prewarm() }
        flow.remove()
    }
    func downloadLocalModel() { downloadLocalModel(confirmed: false) }
    func downloadLocalModel(confirmed: Bool) {
        var flow = flow(\.localSlot, gated: false, ready: .cleanup)
        flow.didDownload = { _ in Task { await LocalCleanupRunner.shared.shutdown() } }
        flow.download(confirmed: confirmed)
    }
    func removeLocalModel() {
        var flow = flow(\.localSlot, gated: false)
        flow.release = { go in
            Task {
                await LocalCleanupRunner.shared.shutdown() // Release the model files before deleting them.
                await MainActor.run { go() }
            }
        }
        flow.remove()
    }
    // MARK: Live words

    /// Checks the live folder's hashes once per launch, then loads the model once with no audio, so
    /// its first compile (about 10 s) happens now rather than in a recording. Off the main thread.
    func prepareLiveWords() {
        guard environment.runsHelper, !liveWordsVerified, !preparingLiveWords, liveWordsSlot.row.isReady, let folder = liveWordsSlot.downloader?.target,
              let helper = BundledModels.helper, let manifest = BundledModels.pins else { return }
        preparingLiveWords = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard (try? ModelVerificationCache.shared.verify(folder, manifest: manifest, model: .liveWords)) != nil else {
                DispatchQueue.main.async { self?.preparingLiveWords = false; self?.liveWordsSlot.message = "Live words failed verification. Remove them and download again." }
                return
            }
            let compile = Process(); compile.executableURL = helper; compile.arguments = [folder.path, HelperWire.stream, String(AudioFormat.sampleRate)]
            compile.standardInput = FileHandle.nullDevice; compile.standardOutput = FileHandle.nullDevice; compile.standardError = FileHandle.nullDevice
            if (try? compile.run()) != nil { compile.waitUntilExit() }
            DispatchQueue.main.async { self?.preparingLiveWords = false; self?.liveWordsVerified = true }
        }
    }
    func startLiveWords() {
        stopLiveWords()
        guard LiveWordsFacts.starts(enabled: liveWords, ready: liveWordsVerified, customTranscription: dictation.transcriber != nil, onCustom: liveWordsOnCustom),
              environment.runsHelper, let capture, let rate = capture.recordingFormat?.sampleRate,
              let helper = BundledModels.helper, let folder = liveWordsSlot.downloader?.target else { return }
        let token = generation
        meter.liveText = ""
        guard let stream = LiveStream(helper: helper, folder: folder, sampleRate: rate, onText: { [weak self] text in
            guard let self, self.generation == token, self.live != nil else { return }
            self.meter.liveText = text
        }) else { return }
        live = stream
        capture.setTee { stream.feed($0) }
        bubble.show(phase: phase, message: message, screen: dictation.screen)
    }
    /// Keeps the last text up until the Processing bubble replaces it; the next start clears it.
    func stopLiveWords() {
        capture?.setTee(nil)
        live?.stop(); live = nil
    }
    func downloadLiveWords() {
        var flow = flow(\.liveWordsSlot)
        flow.willDownload = { [weak self] in self?.liveWordsVerified = false }
        flow.didDownload = { [weak self] _ in self?.prepareLiveWords() }
        flow.download()
    }
    func removeLiveWords() {
        var flow = flow(\.liveWordsSlot)
        flow.didRemove = { [weak self] in self?.liveWordsVerified = false }
        flow.remove()
    }
    /// Once per app build: models whose old version is still on disk but whose pinned version is not installed.
    func announceModelUpdates() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        // The Cleanup pane shows the local model's row only while it is the chosen cleanup.
        let outdated = modelSlots.filter { !self[keyPath: $0].retiredFolders(home: home).isEmpty && self[keyPath: $0].status != .ready
            && ($0 != \.localSlot || cleanupChoice == .localModel) }
        guard !outdated.isEmpty, UserDefaults.standard[Prefs.modelUpdateNoticeBuild] != build else { return }
        UserDefaults.standard[Prefs.modelUpdateNoticeBuild] = build
        let pane: SettingsPane = outdated.contains(\.localSlot) ? .cleanup : outdated.contains(\.dictionarySlot) ? .dictionary
            : outdated == [\.liveWordsSlot] ? .recording : .transcription
        readyNotifier.postUpdate(models: outdated.map { self[keyPath: $0].facts.displayName }, pane: pane)
    }
    func useDefaultModelDirectory() { if let downloader = modelSlot.downloader { modelDirectory = downloader.target.path } }
}

extension AppController {
    func speechModelSlot(for model: DictationLanguages.LocalModel) -> ReferenceWritableKeyPath<AppController, ModelSlot> {
        switch model {
        case .parakeetEnglish: return \.modelSlot
        case .parakeetTDT: return \.tdtSlot
        case .whisperTurbo: return \.whisperSlot
        }
    }

    var speechModelDownloading: Bool { modelSlot.inFlight || tdtSlot.inFlight || whisperSlot.inFlight }

    var chosenSpeechModel: DictationLanguages.LocalModel {
        DictationLanguages(codes: Set(dictationLanguages))?.localModel ?? .parakeetEnglish
    }
    var requiredSpeechModel: DictationLanguages.LocalModel {
        transcriptionRoute == .local ? chosenSpeechModel : .parakeetEnglish
    }
    /// Dictation needs the local speech model only on the local route; the welcome guide and the Finish Setup banner both read this.
    var speechModelSatisfied: Bool { transcriptionRoute != .local || requiredSpeechSlot.row.isReady }
    var requiredSpeechSlot: ModelSlot { self[keyPath: speechModelSlot(for: requiredSpeechModel)] }

    func speechModelPath(for model: DictationLanguages.LocalModel) -> String? {
        model == .parakeetEnglish ? modelDirectory : self[keyPath: speechModelSlot(for: model)].downloader?.target.path
    }

    func downloadRequiredSpeechModel() { downloadRequiredSpeechModel(confirmed: false) }
    func downloadRequiredSpeechModel(confirmed: Bool) {
        let model = requiredSpeechModel
        if model == .parakeetEnglish { downloadModel(confirmed: confirmed); return }
        var flow = flow(speechModelSlot(for: model), ready: .speech)
        flow.didDownload = { [weak self] result in
            if case .success = result, self?.requiredSpeechModel == model { self?.prewarm() }
        }
        flow.download(confirmed: confirmed)
    }

    func cancelRequiredSpeechModel() { requiredSpeechSlot.downloader?.cancel() }
    /// The meeting languages' model (Settings → Meetings), downloaded like dictation's.
    func downloadMeetingSpeechModel() { downloadSpeechModel(meetingSpeechModel) }
    /// Meetings setup downloads the model for languages it has not saved yet.
    func downloadSpeechModel(_ model: DictationLanguages.LocalModel) {
        if model == .parakeetEnglish { downloadModel() } else { flow(speechModelSlot(for: model)).download() }
    }
    func removeMeetingSpeechModel() { removeFlow(speechModelSlot(for: meetingSpeechModel)).remove() }

    func removeRequiredSpeechModel() { removeFlow(speechModelSlot(for: requiredSpeechModel)).remove() }

    /// Whether dictation can use this model now. English may live in a folder the user chose, so its files are checked there.
    func speechModelReady(_ model: DictationLanguages.LocalModel) -> Bool {
        model == .parakeetEnglish ? modelFilesAvailable() : self[keyPath: speechModelSlot(for: model)].row.isReady
    }
    /// Whether this model's own download is running; a custom English folder is not what the English slot downloads.
    func speechModelInFlight(_ model: DictationLanguages.LocalModel) -> Bool {
        self[keyPath: speechModelSlot(for: model)].inFlight && (model != .parakeetEnglish || !usesCustomModelFolder)
    }
}
