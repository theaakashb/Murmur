import Foundation

@main struct ModelReadyChecks {
    static func main() {
        precondition(ModelReady.body(.speech, model: "Parakeet", shortcut: "Right ⌥") == "Parakeet finished downloading. Hold Right ⌥ to start dictating.")
        precondition(ModelReady.body(.cleanup, model: "Qwen", shortcut: "Right ⌥") == "Qwen finished downloading. Cleanup is on.")
        precondition(ModelReady.updateBody(models: ["Murmur Cleanup 1.2B"]) == "This version of Murmur uses a new Murmur Cleanup 1.2B. Click to download it in Settings.")
        precondition(ModelReady.updateBody(models: ["A", "B"]).contains("new A and B."))
        precondition(ModelReady.updateBody(models: ["A", "B", "C"]).contains("new A, B and C."))
        // (permitted, appActive, hasKeyWindow) -> posts
        let cases: [(Bool, Bool, Bool, Bool)] = [
            (true, false, false, true), (true, false, true, true), (true, true, false, true),
            (true, true, true, false),   // the user is looking at Murmur
            (false, false, false, false)  // permission denied or not granted
        ]
        for c in cases { precondition(ModelReady.shouldPost(permitted: c.0, appActive: c.1, hasKeyWindow: c.2) == c.3, "\(c)") }
        // (permitted, notDetermined, appActive, hasKeyWindow) -> action. Permission is asked lazily, only when a notice would post.
        let actions: [(Bool, Bool, Bool, Bool, ModelReady.NoticeAction)] = [
            (true, false, false, false, .post), (true, false, true, false, .post), (true, false, false, true, .post),
            (true, false, true, true, .ignore),         // the user is looking at Murmur
            (false, true, false, false, .askThenPost),  // background finish: ask now, post if granted
            (false, true, true, false, .askThenPost),
            (false, true, true, true, .ignore),         // never ask while the user is looking at Murmur
            (false, false, false, false, .ignore),      // denied or dismissed: stay silent
            (false, false, true, true, .ignore)
        ]
        for a in actions {
            let got = ModelReady.noticeAction(permitted: a.0, notDetermined: a.1, appActive: a.2, hasKeyWindow: a.3)
            precondition(got == a.4, "\(a) -> \(got)")
        }
        // A download start never asks for notifications: the flow only announces a finished download.
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let flow = try! String(contentsOf: dir.appendingPathComponent("ModelFlow.swift"), encoding: .utf8)
        let models = try! String(contentsOf: dir.appendingPathComponent("Controller+Models.swift"), encoding: .utf8)
        precondition(!flow.contains("requestPermission") && !flow.contains("requestAuthorization") && !flow.contains("ask:"), "ModelFlow does not ask for notification permission")
        precondition(!models.contains("requestPermission"), "Controller+Models does not ask for notification permission when a download starts")
        print("Model ready checks passed: 5 texts, \(cases.count) posting decisions, \(actions.count) notice actions.")
    }
}
