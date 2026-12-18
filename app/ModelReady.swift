import Foundation

/// The "Murmur is ready" notice after a model download: when it posts and what it says.
enum ModelReady {
    enum Kind: Equatable { case speech, cleanup }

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

    /// What to do with a notice now that a model finished: post it, ask for permission first, stay silent,
    /// or hold it while the welcome guide is on screen.
    enum NoticeAction: Equatable { case ignore, post, askThenPost, deferred }
    /// A notice posts only while the user is not looking at Murmur. A download notice asks for permission at
    /// that moment, never when the download starts; a previous denial stays silent. While the welcome guide
    /// is on screen the ask is held back: the guide sends people to other apps and System Settings and
    /// already shows model readiness, so a prompt there would land mid-onboarding.
    static func noticeAction(permitted: Bool, notDetermined: Bool, appActive: Bool, hasKeyWindow: Bool, guideShowing: Bool) -> NoticeAction {
        guard !(appActive && hasKeyWindow) else { return .ignore }
        if permitted { return .post }
        guard notDetermined else { return .ignore }
        return guideShowing ? .deferred : .askThenPost
    }

    /// A notice that finished while the welcome guide was on screen, waiting for the guide to close.
    struct Notice: Equatable { let kind: Kind; let model: String; let shortcut: String }

    /// Holds notices that arrive while the guide is on screen and releases them when it closes.
    struct NoticeGate {
        private(set) var pending: [Notice] = []

        /// Records a finished download and says what to do now.
        mutating func arrive(_ notice: Notice, permitted: Bool, notDetermined: Bool, appActive: Bool, hasKeyWindow: Bool, guideShowing: Bool) -> NoticeAction {
            let action = ModelReady.noticeAction(permitted: permitted, notDetermined: notDetermined, appActive: appActive, hasKeyWindow: hasKeyWindow, guideShowing: guideShowing)
            if action == .deferred { pending.append(notice) }
            return action
        }

        /// After the guide leaves the screen: the notices that waited post now, asking first if permission is
        /// still undecided. The user may be looking at Murmur at that moment, so the guide is the only gate.
        mutating func guideClosed(permitted: Bool, notDetermined: Bool) -> [(notice: Notice, action: NoticeAction)] {
            let waiting = pending
            pending = []
            return waiting.compactMap { notice in
                let action = ModelReady.noticeAction(permitted: permitted, notDetermined: notDetermined, appActive: false, hasKeyWindow: false, guideShowing: false)
                return action == .ignore ? nil : (notice, action)
            }
        }
    }
}
