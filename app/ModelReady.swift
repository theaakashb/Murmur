import Foundation

/// The "Murmur is ready" notice after a model download: when it posts and what it says.
enum ModelReady {
    enum Kind { case speech, cleanup }

    static let title = "Murmur is ready"

    static func body(_ kind: Kind, model: String, shortcut: String) -> String {
        switch kind {
        case .speech: return "\(model) finished downloading. Hold \(shortcut) to start dictating."
        case .cleanup: return "\(model) finished downloading. Cleanup is on."
        }
    }

    static let updateTitle = "Model update available"
    /// The model's Settings row after such an update, until the new model is downloaded.
    static let updateRowMessage = "This update uses a newer model. Download it to replace the old one; the old one is deleted once the new one is verified."

    /// After an app update that pins new models the user had installed: they must download them again.
    static func updateBody(models: [String]) -> String {
        let names = models.count < 3 ? models.joined(separator: " and ") : models.dropLast().joined(separator: ", ") + " and " + models.last!
        return "This version of Murmur uses a new \(names). Click to download it in Settings."
    }

    /// What to do with a notice now that a model finished: post it, ask for permission first, or stay silent.
    enum NoticeAction: Equatable { case ignore, post, askThenPost }
    /// A notice posts only while the user is not looking at Murmur. Permission is asked at that moment
    /// and never at launch or when a download starts; a previous denial stays silent. While the welcome
    /// guide is unfinished the ask is skipped: the guide sends people to other apps and System Settings
    /// and already shows model readiness, so a prompt there would land mid-onboarding.
    static func noticeAction(permitted: Bool, notDetermined: Bool, appActive: Bool, hasKeyWindow: Bool, guideOpen: Bool) -> NoticeAction {
        guard !(appActive && hasKeyWindow) else { return .ignore }
        if permitted { return .post }
        return notDetermined && !guideOpen ? .askThenPost : .ignore
    }
}
