import AppKit
import UserNotifications

/// Posts `ModelReady` notices. Permission is asked only when a notice is about to post, never at launch or when a download starts.
@MainActor final class ModelReadyNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// A click on the notice: bring Murmur forward, at the Settings pane the notice names, if any.
    var onOpen: (SettingsPane?) -> Void = { _ in }
    // Not available to a bare binary outside an app bundle.
    private var center: UNUserNotificationCenter? { Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil }

    func attach() { center?.delegate = self }

    func post(_ kind: ModelReady.Kind, model: String, shortcut: String) {
        guard let center else { return }
        center.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let action = ModelReady.noticeAction(permitted: status == .authorized || status == .provisional,
                                                     notDetermined: status == .notDetermined,
                                                     appActive: NSApp.isActive, hasKeyWindow: NSApp.keyWindow != nil,
                                                     guideOpen: WelcomeGuide.opensAtLaunch())
                guard action != .ignore else { return }
                let content = UNMutableNotificationContent()
                content.title = ModelReady.title; content.body = ModelReady.body(kind, model: model, shortcut: shortcut)
                let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
                if action == .post { center.add(request) }
                else { center.requestAuthorization(options: [.alert]) { granted, _ in if granted { center.add(request) } } }
            } }
        }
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
