// AppController: what the welcome guide needs beyond the shared controller: its model downloads and the cleanup styles on the user's own sentence.
import AppKit

extension AppController {
    /// Starts the downloads the guide depends on: the speech model on a local route, then the local cleanup model, so Polish and
    /// Professional can be shown by page 3. Called only after the first page's Continue, which accepts the Terms and model licences, so
    /// these two skip the download sheet; every other download still asks. A model already there or downloading is left alone.
    /// `resumingCancelled` is false when the guide merely reopens: a download the user cancelled stays cancelled until they press Resume.
    func startGuideDownloads(resumingCancelled: Bool = true) {
        guard WelcomeGuide.termsAccepted() else { return }
        func wanted(_ slot: ModelSlot) -> Bool {
            if case .failed(.cancelled) = slot.status, !resumingCancelled { return false }
            return !slot.row.isReady && !slot.row.isWorking
        }
        if transcriptionRoute == .local, wanted(requiredSpeechSlot) { downloadRequiredSpeechModel(confirmed: true) }
        if cleanupModelUsable, wanted(localSlot) { downloadLocalModel(confirmed: true) }
    }
    /// What the guide will still download on this route, from the manifests' real sizes; nil when nothing is left. Models already
    /// there, a cloud speech route and a Custom Provider cleanup route add nothing.
    var guideDownloadBytes: Int64? { guideBytes(speechPending: !requiredSpeechSlot.row.isReady, cleanupPending: !localSlot.row.isReady) }
    /// The same rule for the states the guide shows (the fixtures pass theirs).
    func guideBytes(speechPending: Bool, cleanupPending: Bool) -> Int64? {
        var total: Int64 = 0
        if transcriptionRoute == .local, speechPending, let size = requiredSpeechSlot.downloader?.downloadSize { total += size }
        if cleanupModelUsable, cleanupPending, let size = localSlot.downloader?.downloadSize { total += size }
        return total > 0 ? total : nil
    }
    /// Stops the guide's downloads; Start or Resume continues from the files already downloaded.
    func cancelGuideDownloads() {
        if requiredSpeechSlot.row.isWorking { requiredSpeechSlot.downloader?.cancel() }
        if localSlot.row.isWorking { localSlot.downloader?.cancel() }
    }
    /// Cleanup beyond Natural's rules exists only for English dictation, and only where a model can run.
    var cleanupModelUsable: Bool { chosenSpeechModel == .parakeetEnglish && cleanupChoice != .customAPI && localSlot.downloader != nil }

    /// The styles page 3 can show now, on the user's own cleanup route. Local rules and the local model offer Polish and Professional once
    /// the model is ready; a Custom Provider offers all four and says so when it cannot preview them. Apple's model is a writing-mode
    /// engine here, not a cleanup route, so it adds none.
    var guideStyles: [CleanupStyle] {
        guard chosenSpeechModel == .parakeetEnglish else { return [.strict] }
        return localSlot.row.isReady || cleanupChoice == .customAPI ? CleanupStyle.allCases : [.strict]
    }

    /// Page 3's choice. Cleanup runs only for English dictation, so with any other speech model Natural keeps every switch off; in English it starts them from the standard edits.
    func applyGuideStyle(_ style: CleanupStyle) {
        if chosenSpeechModel != .parakeetEnglish { turnCleanupSwitchesOff() }
        else if !cleanupOptions.anyEnabled { for flag in CleanupOptions.Flag.toggles { self[keyPath: flag.global] = true } }
        cleanupStyle = style
    }

    /// `raw` as `style` writes it, through the same processing and guard as a dictation, on the user's own route; nil when that route
    /// cannot produce it (no key, offline, model missing). The sentence goes only to a Custom Provider the user has set up and chosen,
    /// never to any other. Never changes a setting.
    func guidePreview(_ raw: String, style: CleanupStyle) async -> String? {
        guard let processing, chosenSpeechModel == .parakeetEnglish else { return raw }
        let options = CleanupOptions(fillers: true, corrections: true, lists: true, punctuation: true, polish: style.needsModel, professional: style == .professional, spoken: true)
        var providers = CleanupProviders()
        if style.needsModel {
            if cleanupChoice == .customAPI {
                let plan = routePlan(appliedRoutes, cleanupSendsText: true)
                guard plan.refusal == nil, let cleaner = plan.cleaner else { return nil }
                providers = CleanupProviders(route: .custom, custom: cleaner)
            } else {
                guard localSlot.row.isReady else { return nil }
                providers = CleanupProviders(route: .custom, custom: LocalModelCleanupProvider())
            }
        }
        let result = await processing.processAsync(raw, style: DictationStyle(options: options), providers: providers)
        if style.needsModel, result.providerError != nil || result.fallback != nil { return nil }
        if case .insert(let text) = result.outcome, !text.isEmpty { return text }
        return style.needsModel ? nil : raw
    }
}
