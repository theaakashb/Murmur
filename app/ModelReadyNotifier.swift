import AppKit
import UserNotifications

/// Posts `ModelReady` notices. A download notice asks for permission when it is about to post, never when the
/// download starts; the update notice after an app update still asks at launch. A notice held back because
/// the welcome guide is on screen posts when the guide closes.
@MainActor final class ModelReadyNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// A click on the notice: bring Murmur forward, at the Settings pane the notice names, if any.
    var onOpen: (SettingsPane?) -> Void = { _ in }
    /// Whether the welcome guide is on screen right now (its window visible on the setup screen).
    var guideShowing: () -> Bool = { false }
    private var gate = ModelReady.NoticeGate()
    // Not available to a bare binary outside an app bundle.
    private var center: UNUserNotificationCenter? { Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil }

    func attach() { center?.delegate = self }

    func post(_ kind: ModelReady.Kind, model: String, shortcut: String) {
        guard let center else { return }
        center.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let action = self.gate.arrive(ModelReady.Notice(kind: kind, model: model, shortcut: shortcut),
                                              permitted: status == .authorized || status == .provisional,
                                              notDetermined: status == .notDetermined,
                                              appActive: NSApp.isActive, hasKeyWindow: NSApp.keyWindow != nil,
                                              guideShowing: self.guideShowing())
                guard action == .post || action == .askThenPost else { return }
                self.deliver(ModelReady.Notice(kind: kind, model: model, shortcut: shortcut), action: action, center: center)
            } }
        }
    }

    /// The guide left the screen: post the notices it held back, asking first if permission is still undecided.
    func guideClosed() {
        guard let center, !gate.pending.isEmpty else { return }
        center.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated {
                for (notice, action) in self.gate.guideClosed(permitted: status == .authorized || status == .provisional,
                                                              notDetermined: status == .notDetermined) {
                    self.deliver(notice, action: action, center: center)
                }
            } }
        }
    }

    private func deliver(_ notice: ModelReady.Notice, action: ModelReady.NoticeAction, center: UNUserNotificationCenter) {
        let content = UNMutableNotificationContent()
        content.title = ModelReady.title; content.body = ModelReady.body(notice.kind, model: notice.model, shortcut: notice.shortcut)
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        if action == .post { center.add(request) }
        else { center.requestAuthorization(options: [.alert]) { granted, _ in if granted { center.add(request) } } }
    }

    /// Asks for permission if needed, then posts even while a Murmur window is open: the launch window does not show the model row.
    func postUpdate(models: [String], pane: SettingsPane) {
        guard let center else { return }
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = ModelReady.updateTitle; content.body = ModelReady.updateBody(models: models)
            content.userInfo = ["pane": pane.rawValue]
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let pane = (response.notification.request.content.userInfo["pane"] as? Int).flatMap(SettingsPane.init(rawValue:))
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onOpen(pane) }; done() }
    }
    // Murmur can be active with no key window; still show the banner then.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner])
    }
}
