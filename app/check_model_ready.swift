import Foundation

@main struct ModelReadyChecks {
    static func main() {
        precondition(ModelReady.body(.speech, model: "Parakeet", shortcut: "Right ⌥") == "Parakeet finished downloading. Hold Right ⌥ to start dictating.")
        precondition(ModelReady.body(.cleanup, model: "Qwen", shortcut: "Right ⌥") == "Qwen finished downloading. Cleanup is on.")
        precondition(ModelReady.updateBody(models: ["Murmur Cleanup 1.2B"]) == "This version of Murmur uses a new Murmur Cleanup 1.2B. Click to download it in Settings.")
        precondition(ModelReady.updateBody(models: ["A", "B"]).contains("new A and B."))
        precondition(ModelReady.updateBody(models: ["A", "B", "C"]).contains("new A, B and C."))
        // (permitted, notDetermined, appActive, hasKeyWindow, guideShowing) -> action. Permission is asked lazily, only when a notice would post.
        let actions: [(Bool, Bool, Bool, Bool, Bool, ModelReady.NoticeAction)] = [
            (true, false, false, false, false, .post), (true, false, true, false, false, .post), (true, false, false, true, false, .post),
            (true, false, true, true, false, .ignore),          // the user is looking at Murmur
            (true, false, false, false, true, .post),           // already permitted: a background finish still posts during the guide
            (false, true, false, false, false, .askThenPost),   // background finish: ask now, post if granted
            (false, true, true, false, false, .askThenPost),    // guide unfinished but not on screen (e.g. Settings download after Finish Later): ask
            (false, true, true, true, false, .ignore),          // never ask while the user is looking at Murmur
            (false, true, false, false, true, .deferred),       // guide on screen, user in another app or System Settings: hold the notice
            (false, true, true, false, true, .deferred),
            (false, true, true, true, true, .ignore),           // the user is looking at the guide, which shows readiness
            (false, false, false, false, false, .ignore),       // denied or dismissed: stay silent
            (false, false, true, true, false, .ignore)
        ]
        for a in actions {
            let got = ModelReady.noticeAction(permitted: a.0, notDetermined: a.1, appActive: a.2, hasKeyWindow: a.3, guideShowing: a.4)
            precondition(got == a.5, "\(a) -> \(got)")
        }
        // A notice deferred while the guide is on screen is held and released when the guide closes.
        do {
            let cleanup = ModelReady.Notice(kind: .cleanup, model: "Murmur Cleanup 1.2B", shortcut: "Right ⌥")
            var gate = ModelReady.NoticeGate()
            let held = gate.arrive(cleanup, permitted: false, notDetermined: true, appActive: false, hasKeyWindow: false, guideShowing: true)
            precondition(held == .deferred && gate.pending == [cleanup], "guide on screen holds the notice")
            // Finish Later / Finish closes the guide while the user is still in Murmur: the held notice is asked now.
            let released = gate.guideClosed(permitted: false, notDetermined: true)
            precondition(released.count == 1 && released[0].notice == cleanup && released[0].action == .askThenPost && gate.pending.isEmpty,
                         "closing the guide asks for permission and posts the held notice")
            // Already permitted when the guide closes: post without asking.
            precondition(gate.arrive(cleanup, permitted: true, notDetermined: false, appActive: false, hasKeyWindow: false, guideShowing: true) == .post, "permitted notices are not held")
            _ = gate.arrive(cleanup, permitted: false, notDetermined: true, appActive: false, hasKeyWindow: false, guideShowing: true)
            let posted = gate.guideClosed(permitted: true, notDetermined: false)
            precondition(posted.count == 1 && posted[0].action == .post, "a held notice posts when permission was granted meanwhile")
            // Settings-started download with the guide unfinished but closed: not held, asks right away.
            let direct = gate.arrive(cleanup, permitted: false, notDetermined: true, appActive: false, hasKeyWindow: false, guideShowing: false)
            precondition(direct == .askThenPost && gate.pending.isEmpty, "unfinished guide not on screen never holds a notice")
            // Denied while the guide was showing: the held notice stays silent when the guide closes.
            _ = gate.arrive(cleanup, permitted: false, notDetermined: true, appActive: false, hasKeyWindow: false, guideShowing: true)
            precondition(gate.guideClosed(permitted: false, notDetermined: false).isEmpty && gate.pending.isEmpty, "a denied held notice is dropped")
        }
        // The notifier gates on the guide actually being on screen, holds deferred notices and flushes them when the guide closes.
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let notifier = try! String(contentsOf: dir.appendingPathComponent("ModelReadyNotifier.swift"), encoding: .utf8)
        precondition(notifier.contains("guideShowing: self.guideShowing()") && !notifier.contains("opensAtLaunch"), "the notifier asks about the guide on screen, not whether it was finished")
        precondition(notifier.contains("func guideClosed()") && notifier.contains("gate.guideClosed("), "the notifier releases held notices when the guide closes")
        let settings = try! String(contentsOf: dir.appendingPathComponent("SettingsView.swift"), encoding: .utf8)
        let main = try! String(contentsOf: dir.appendingPathComponent("main.swift"), encoding: .utf8)
        precondition(settings.contains("controller.setGuideShowing(screen == .setup)") && settings.contains("controller.setGuideShowing(showGuide)"), "the Settings window reports when the guide screen is on")
        precondition(main.contains("controller.guideShowing && window.isVisible && !window.isMiniaturized"), "the guide only counts while its window is on screen")
        precondition(main.contains("windowWillClose") && main.contains("windowDidMiniaturize"), "closing or minimizing the window releases held notices")
        // A download start never asks for notifications: the flow only announces a finished download.
        let flow = try! String(contentsOf: dir.appendingPathComponent("ModelFlow.swift"), encoding: .utf8)
        let models = try! String(contentsOf: dir.appendingPathComponent("Controller+Models.swift"), encoding: .utf8)
        precondition(!flow.contains("requestPermission") && !flow.contains("requestAuthorization") && !flow.contains("ask:"), "ModelFlow does not ask for notification permission")
        precondition(!models.contains("requestPermission"), "Controller+Models does not ask for notification permission when a download starts")
        print("Model ready checks passed: 5 texts, \(actions.count) notice actions, deferred notice gate.")
    }
}
