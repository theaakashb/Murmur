import Foundation

@main struct ModelReadyChecks {
    static func main() {
        precondition(ModelReady.body(.speech, model: "Parakeet", shortcut: "Right ⌥") == "Parakeet finished downloading. Hold Right ⌥ to start dictating.")
        precondition(ModelReady.body(.cleanup, model: "Qwen", shortcut: "Right ⌥") == "Qwen finished downloading. Cleanup is on.")
        precondition(ModelReady.updateBody(models: ["Murmur Cleanup 1.2B"]) == "This version of Murmur uses a new Murmur Cleanup 1.2B. Click to download it in Settings.")
        precondition(ModelReady.updateBody(models: ["A", "B"]).contains("new A and B."))
        precondition(ModelReady.updateBody(models: ["A", "B", "C"]).contains("new A, B and C."))
        // (permitted, notDetermined, appActive, hasKeyWindow, guideOpen) -> action. Permission is asked lazily, only when a notice would post.
        let actions: [(Bool, Bool, Bool, Bool, Bool, ModelReady.NoticeAction)] = [
            (true, false, false, false, false, .post), (true, false, true, false, false, .post), (true, false, false, true, false, .post),
            (true, false, true, true, false, .ignore),          // the user is looking at Murmur
            (true, false, false, false, true, .post),           // already permitted: a background finish still posts during the guide
            (false, true, false, false, false, .askThenPost),   // background finish: ask now, post if granted
            (false, true, true, false, false, .askThenPost),
            (false, true, true, true, false, .ignore),          // never ask while the user is looking at Murmur
            (false, true, false, false, true, .ignore),         // never ask mid-guide: the user may be in another app or System Settings
            (false, true, true, false, true, .ignore),
            (false, false, false, false, false, .ignore),       // denied or dismissed: stay silent
            (false, false, true, true, false, .ignore)
        ]
        for a in actions {
            let got = ModelReady.noticeAction(permitted: a.0, notDetermined: a.1, appActive: a.2, hasKeyWindow: a.3, guideOpen: a.4)
            precondition(got == a.5, "\(a) -> \(got)")
        }
        // The notifier passes the guide state from WelcomeGuide.opensAtLaunch(), so the guide test covers real state.
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let notifier = try! String(contentsOf: dir.appendingPathComponent("ModelReadyNotifier.swift"), encoding: .utf8)
        precondition(notifier.contains("guideOpen: WelcomeGuide.opensAtLaunch()"), "the notifier skips the ask while the welcome guide is unfinished")
        // A download start never asks for notifications: the flow only announces a finished download.
        let flow = try! String(contentsOf: dir.appendingPathComponent("ModelFlow.swift"), encoding: .utf8)
        let models = try! String(contentsOf: dir.appendingPathComponent("Controller+Models.swift"), encoding: .utf8)
        precondition(!flow.contains("requestPermission") && !flow.contains("requestAuthorization") && !flow.contains("ask:"), "ModelFlow does not ask for notification permission")
        precondition(!models.contains("requestPermission"), "Controller+Models does not ask for notification permission when a download starts")
        print("Model ready checks passed: 5 texts, \(actions.count) notice actions.")
    }
}
