// AppController: what the welcome guide needs beyond the shared controller: its model downloads and the cleanup styles on the user's own sentence.
import AppKit

extension AppController {
    /// Starts the downloads the guide depends on: the speech model on a local route, then the local cleanup model, so Polish and
    /// Professional can be shown by page 3. Called only after the first page's Continue, which accepts the Terms and model licences, so
    /// these two skip the download sheet; every other download still asks. A model already there or downloading is left alone.
    func startGuideDownloads() {
        guard WelcomeGuide.termsAccepted() else { return }
        if transcriptionRoute == .local, !requiredSpeechSlot.row.isReady, !requiredSpeechSlot.row.isWorking { downloadRequiredSpeechModel(confirmed: true) }
        if cleanupModelUsable, !localSlot.row.isReady, !localSlot.row.isWorking { downloadLocalModel(confirmed: true) }
    }
    /// Cleanup beyond Faithful and Natural exists only for English dictation, and only where a model can run.
    var cleanupModelUsable: Bool { chosenSpeechModel == .parakeetEnglish && cleanupChoice != .customAPI && localSlot.downloader != nil }

    /// The styles the guide can show now. Polish and Professional need the cleanup model to be ready.
    var guideStyles: [CleanupStyle] {
        guard chosenSpeechModel == .parakeetEnglish else { return [.faithful] }
        // On a Custom Provider route the model styles run there, so they are offered without the local model.
        return localSlot.row.isReady || cleanupChoice == .customAPI ? CleanupStyle.allCases : [.faithful, .strict]
    }

    /// `raw` as `style` writes it, through the same processing and guard as a dictation. Never changes a setting.
    func guidePreview(_ raw: String, style: CleanupStyle) async -> String {
        guard let processing, style != .faithful else { return raw }
        let options = CleanupOptions(fillers: true, corrections: true, lists: true, punctuation: true, polish: style.needsModel, professional: style == .professional, spoken: true)
        var providers = CleanupProviders()
        // The previews run only on this Mac; a Custom Provider never sees the sentence from the guide.
        if style.needsModel { providers = CleanupProviders(route: .custom, custom: LocalModelCleanupProvider()) }
        let result = await processing.processAsync(raw, style: DictationStyle(options: options), providers: providers)
        if case .insert(let text) = result.outcome, !text.isEmpty { return text }
        return raw
    }
}
