import Foundation

/// Pages 2 and 3 of the guide: what was heard and how each style reads it. Memory only; nothing here is saved or sent to History.
struct GuidePreviewState: Equatable {
    enum Capture: Equatable { case idle, recording, transcribing, heard(String), nothingHeard, sample }
    enum Preview: Equatable { case loading, ready(String), failed }

    /// The styles that need the cleanup model, in the order page 3 offers them after Tidy.
    static let modelStyles: [Style] = [.strict, .polish, .professional]

    private(set) var capture = Capture.idle
    private(set) var seconds = 0.0
    private(set) var previews: [Style: Preview] = [:]

    var isSample: Bool { capture != .idle && heardText == nil }
    var heardText: String? { if case .heard(let t) = capture { t } else { nil } }
    /// The first dictation as Tidy writes it (the local rules, never the cleanup model): the result page 2 shows.
    var tidyText: String? { heardText.map(GuidePreviews.tidy) }
    /// The pace card shows only for a usable dictation.
    var pace: GuidePace? { heardText.map { GuidePace(text: $0, seconds: seconds) } }
    var isBusy: Bool { capture == .recording || capture == .transcribing }

    mutating func startRecording() { capture = .recording; previews = [:] }
    mutating func stopRecording() { if capture == .recording { capture = .transcribing } }
    mutating func finish(text: String, seconds: Double) {
        if WelcomeGuide.isUsable(text: text, seconds: seconds) { capture = .heard(text.trimmingCharacters(in: .whitespacesAndNewlines)); self.seconds = seconds }
        else { capture = .nothingHeard }
    }
    mutating func failTranscription() { capture = .nothingHeard }
    mutating func useSample() { capture = .sample; previews = [:] }
    /// Discards a recording or transcription in progress (leaving the guide's recording page by any route).
    mutating func cancelRecording() { if isBusy { capture = .idle } }

    /// The rule styles are ready at once; the model styles wait for the cleanup model.
    mutating func begin(rules: [Style: String]) {
        for style in Style.allCases { previews[style] = rules[style].map(Preview.ready) ?? .loading }
    }
    mutating func set(_ style: Style, _ text: String?) { previews[style] = text.map(Preview.ready) ?? .failed }

    func preview(_ style: Style) -> Preview { previews[style] ?? .loading }
    var styleCount: Int { previews.values.filter { if case .ready = $0 { true } else { false } }.count }
    var header: String { GuideText.voiceShort(sample: heardText == nil, styles: max(styleCount, 1)) }

    /// The styles page 3 offers. Tidy always works; Natural, Polish and Professional only while the cleanup model is
    /// ready or on its way, and a style whose preview failed on this phone is left out. Tidy alone when the model is unavailable.
    func offeredStyles(cleanupAvailable: Bool) -> [Style] {
        guard cleanupAvailable else { return [.tidy] }
        return [.tidy] + Self.modelStyles.filter { preview($0) != .failed }
    }

    /// The style page 3 leaves saved: the current one while page 3 offers it and the cleanup model is ready; Tidy while
    /// the model is still downloading or when a style could not run, so the guide never ends on a style this phone
    /// cannot run yet. The user can switch once the model is ready.
    func savedStyle(_ current: Style, offered: [Style], cleanupReady: Bool) -> Style {
        offered.contains(current) && (cleanupReady || !current.needsModel) ? current : .tidy
    }

    /// The one status line page 3 may show: why only Tidy is offered (this phone cannot run the model, or the model is
    /// not there yet), the waiting line while the cleanup model downloads, or which styles could not run.
    func notice(cleanupReady: Bool, cleanupDownloading: Bool, cleanupPercent: Int?, cleanupSupported: Bool = true) -> String? {
        guard cleanupSupported else { return GuideText.tidyOnlyDevice }
        let failed = Self.modelStyles.filter { preview($0) == .failed }
        if !cleanupReady && !cleanupDownloading { return GuideText.tidyOnly }
        if failed.count == Self.modelStyles.count { return GuideText.tidyOnlyFailed }
        if !failed.isEmpty { return GuideText.previewFailed }
        if !cleanupReady, Self.modelStyles.contains(where: { preview($0) == .loading }) { return GuideText.cleanupWaiting(cleanupPercent) }
        return nil
    }
    /// The page 2 line under the sentence after a try.
    var captureNotice: String? { capture == .nothingHeard ? GuideText.nothingHeard : nil }
}

/// Page 2's readiness: whether "Start dictating" can be tapped and what the page says while it cannot. Every state that
/// is not ready either shows progress or names the way on (retry, Settings, or the sample sentence), so the page has no dead end.
struct GuideReadiness: Equatable {
    enum Kind: Equatable { case waiting, ready, blocked }
    let kind: Kind
    let line: String
    /// Download progress 0 to 1 while waiting; nil while waiting means an indeterminate spinner.
    var progress: Double? = nil
    /// Whether the page offers "Retry download".
    var canRetry = false

    var canStart: Bool { kind == .ready }

    /// - Parameters:
    ///   - mic: nil while iOS has not answered the microphone prompt.
    ///   - downloading: the guide's download task is running.
    ///   - downloadError: the guide's last download error ("Download cancelled." included).
    static func of(_ state: SpeechModelState, mic: Bool?, downloading: Bool, downloadError: String?) -> GuideReadiness {
        if mic == false { return GuideReadiness(kind: .blocked, line: GuideText.micDeniedPhone) }
        if mic == nil { return GuideReadiness(kind: .waiting, line: GuideText.micWaiting) }
        switch state {
        case .ready, .unloaded:
            // A model freed under memory pressure reloads while the user talks (GuideRecorder.start warms it).
            return GuideReadiness(kind: .ready, line: GuideText.speechReady)
        case .preparing:
            return GuideReadiness(kind: .waiting, line: GuideText.speechPreparing)
        case .downloading(let progress):
            return GuideReadiness(kind: .waiting, line: GuideText.speechDownloading(progress.map { Int(($0 * 100).rounded()) }), progress: progress ?? 0)
        case .failed:
            // A failed load can happen while the cleanup model still downloads: the retry then reloads the speech model alone.
            return GuideReadiness(kind: .blocked, line: GuideText.speechStopped, canRetry: true)
        case .notDownloaded:
            if downloading { return GuideReadiness(kind: .waiting, line: GuideText.speechDownloading(0), progress: 0) }
            return GuideReadiness(kind: .blocked, line: downloadError == nil ? GuideText.speechNotYet : GuideText.speechStopped, canRetry: true)
        }
    }
}
