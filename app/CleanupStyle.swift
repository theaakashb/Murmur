import Foundation

// The cleanup style and permission list that Settings, the controller and the welcome guide share (no view code).

/// How much cleanup does: Tidy runs only rules on this Mac, Natural runs rules (or the Local model's one cleanup), Polish and Professional
/// need an AI model. Users choose only a style; every style runs all five edits (`CleanupStyle.options`).
enum CleanupStyle: CaseIterable {
    case tidy, strict, polish, professional
    var label: String {
        switch self { case .tidy: "Tidy"; case .strict: "Natural"; case .polish: "Polish"; case .professional: "Professional" }
    }
    var needsModel: Bool { self == .polish || self == .professional }
    init(_ o: CleanupOptions) { self = !o.usesRoute ? .tidy : o.professional ? .professional : o.polish ? .polish : .strict }
    /// A label saved by an older build (the welcome guide's progress): Faithful is now Tidy.
    init?(label: String?) {
        guard let style = label == "Faithful" ? .tidy : CleanupStyle.allCases.first(where: { $0.label == label }) else { return nil }
        self = style
    }
    /// The options this style runs: every edit on, plus its level.
    var options: CleanupOptions { CleanupOptions(punctuation: true, polish: needsModel, professional: self == .professional, spoken: true, tidy: self == .tidy) }
    var help: String {
        switch self {
        case .tidy: "Removes fillers, applies clear spoken corrections and formats lists, punctuation and spoken numbers, with rules on this Mac and never a model: “Let’s meet Thursday at the cafe.”"
        case .strict: "Removes fillers and applies clear spoken corrections, otherwise keeping your wording: “Let’s meet Thursday at the cafe.”"
        case .polish: "Also resolves backtracks and false starts, and fixes small grammar slips, keeping your voice: “Let’s meet Thursday at the cafe.”"
        case .professional: "Rewrites into clear, professional writing of what you meant: “Let’s meet on Thursday at the café.”"
        }
    }
}

/// The three macOS permissions dictation needs; Settings, Home and the welcome guide list them the same way.
enum Permission: CaseIterable {
    case microphone, accessibility, inputMonitoring
    var title: String {
        switch self { case .microphone: "Microphone"; case .accessibility: "Accessibility"; case .inputMonitoring: "Input Monitoring" }
    }
}

