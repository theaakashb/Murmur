import Foundation

// Deterministic checks for AppleCleanup.swift: availability gating, the route wiring, and the
// local-rules fallback through ProcessingCoordinator. A fake status and model replace
// FoundationModels, so this runs without Apple Intelligence (and on Linux).

private var failures = 0
private var passes = 0
private func check(_ condition: Bool, _ label: String, line: Int = #line) {
    if condition { passes += 1 } else { failures += 1; print("FAIL [line \(line)]: \(label)") }
}

/// Counts model calls and the words of each prompt's transcript.
private final class FakeModel: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [Int] = []
    let reply: @Sendable (String) throws -> String
    init(_ reply: @escaping @Sendable (String) throws -> String) { self.reply = reply }
    var calls: [Int] { lock.withLock { _calls } }
    func generate(_ m: CleanupMessages) throws -> String {
        let text = m.user.split(separator: "\n").drop { !$0.hasPrefix("<transcript-") }.dropFirst().prefix { !$0.hasPrefix("</transcript-") }.joined(separator: "\n")
        lock.withLock { _calls.append(text.split(whereSeparator: \.isWhitespace).count) }
        return try reply(text)
    }
}

private func provider(_ status: OnDeviceModelUnavailable?, _ model: FakeModel) -> AppleCleanupProvider {
    var p = AppleCleanupProvider()
    p.status = { status }
    p.generate = { try model.generate($0) }
    return p
}

@main struct AppleCleanupChecks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-apple-\(UUID())")
        let suite = "murmur-apple-check-\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { print("FAIL: no defaults suite"); exit(1) }
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }

        // Apple Intelligence is no cleanup route; its provider remains for meeting notes.
        let messages = Set([OnDeviceModelUnavailable.deviceNotEligible, .appleIntelligenceOff, .modelNotReady].map(\.userMessage))
        check(messages.count == 3 && messages.allSatisfy { $0.contains("Apple Intelligence") }, "three distinct availability messages")

        let p = try ProcessingCoordinator(directory: root, defaults: defaults)
        var providers = CleanupProviders(route: .custom)
        var settings = p.settings; settings.options = .standard; settings.options.polish = true
        try p.update(settings, persist: false)
        let raw = "um so we should ship it on friday"
        let local = (p.process(raw)).outcome

        // Unavailable: never calls the model, falls back to local rules, names the reason.
        for reason in [OnDeviceModelUnavailable.deviceNotEligible, .appleIntelligenceOff, .modelNotReady] {
            let model = FakeModel { $0 }
            providers.custom = provider(reason, model)
            let result2 = await p.processAsync(raw, providers: providers)
            let out = result2.outcome
            check(model.calls.isEmpty, "\(reason): model not called")
            check(out == local, "\(reason): local rules output: \(out)")
            check(result2.providerError == .modelUnavailable(.appleIntelligence, reason), "\(reason): error recorded")
            check(result2.providerError?.userMessage == reason.userMessage, "\(reason): message shown")
            check(result2.fallback == .cleanerFailed, "\(reason): fallback logged")
        }

        // A generation error falls back the same way.
        providers.custom = provider(nil, FakeModel { _ in throw ProviderError.contentBlocked(.appleIntelligence) })
        let result3 = await p.processAsync(raw, providers: providers)
        check(result3.outcome == local && result3.providerError == .contentBlocked(.appleIntelligence), "generation error: local rules")

        // Available: the model's output passes the guard and is inserted.
        providers.custom = provider(nil, FakeModel { _ in "So we should ship it on Friday." })
        let result4 = await p.processAsync(raw, providers: providers)
        check(result4.outcome == .insert("So we should ship it on Friday.") && result4.fallback == nil, "good output inserted")

        // An answer instead of cleanup is rejected by the guard and never inserted.
        providers.custom = provider(nil, FakeModel { _ in "Sure! Friday works. Here is a plan for the launch." })
        let result5 = await p.processAsync(raw, providers: providers)
        if case .insert(let text) = result5.outcome {
            check(!text.contains("Sure") && !text.contains("plan") && result5.fallback != nil, "guard rejects an answer: \(text)")
            check(result5.providerError == nil, "a rejection is not a provider error")
        } else { check(false, "always inserts") }

        // Long text is cleaned in sections that fit the context window.
        let sentence = "we reviewed the plan and agreed on the next steps for the team."
        let long = Array(repeating: sentence, count: 60).joined(separator: " ")
        let echo = FakeModel { $0 }
        providers.custom = provider(nil, echo)
        _ = (await p.processAsync(long, providers: providers)).outcome
        check(echo.calls.count > 1 && echo.calls.allSatisfy { $0 <= 600 }, "long text split into sections: \(echo.calls)")
        let short = FakeModel { $0 }
        providers.custom = provider(nil, short)
        _ = (await p.processAsync(raw, providers: providers)).outcome
        check(short.calls.count == 1, "short text is one request")

        print("\(passes) checks passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }
}
