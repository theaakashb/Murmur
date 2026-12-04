// AppController: what the welcome guide needs beyond the shared controller: its model downloads and the cleanup styles on the user's own sentence.
import AppKit

extension AppController {
    /// Starts the downloads the guide depends on, each through its normal flow (which still asks for consent): the speech model on a
    /// local route, then the local cleanup model, so Polish and Professional can be shown by page 3. A model already there or downloading is left alone.
    func startGuideDownloads() {
        if transcriptionRoute == .local, !requiredSpeechSlot.row.isReady, !requiredSpeechSlot.row.isWorking { downloadRequiredSpeechModel() }
        if cleanupModelUsable, !localSlot.row.isReady, !localSlot.row.isWorking { downloadLocalModel() }
    }
    /// Cleanup beyond Faithful and Natural exists only for English dictation, and only where a model can run.
    var cleanupModelUsable: Bool { chosenSpeechModel == .parakeetEnglish && localSlot.downloader != nil }

    /// The styles the guide can show now. Polish and Professional need the cleanup model to be ready.
    var guideStyles: [CleanupStyle] {
        guard chosenSpeechModel == .parakeetEnglish else { return [.faithful] }
        return localSlot.row.isReady ? CleanupStyle.allCases : [.faithful, .strict]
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
