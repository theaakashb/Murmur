import Foundation

/// Pages 2 and 3 of the guide: what was heard and how each style reads it. Memory only; nothing here is saved or sent to History.
struct GuidePreviewState: Equatable {
    enum Capture: Equatable { case idle, recording, transcribing, heard(String), nothingHeard, sample }
    enum Preview: Equatable { case loading, ready(String), failed }

    private(set) var capture = Capture.idle
    private(set) var seconds = 0.0
    private(set) var previews: [Style: Preview] = [:]

    var isSample: Bool { capture != .idle && heardText == nil }
    var heardText: String? { if case .heard(let t) = capture { t } else { nil } }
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

    /// The one status line page 3 may show: the waiting line while the cleanup model downloads, the failure line when a preview failed.
    func notice(cleanupReady: Bool, cleanupPercent: Int?) -> String? {
        let modelStyles: [Style] = [.polish, .professional]
        if modelStyles.contains(where: { preview($0) == .failed }) { return GuideText.previewFailed }
        if !cleanupReady, modelStyles.contains(where: { preview($0) == .loading }) { return GuideText.cleanupWaiting(cleanupPercent) }
        return nil
    }
    /// The page 2 line under the mic after a try.
    var captureNotice: String? { capture == .nothingHeard ? GuideText.nothingHeard : nil }
}
