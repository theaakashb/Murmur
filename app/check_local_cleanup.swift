import Foundation

// Checks for LocalCleanup.swift: the provider's request, the helper client (a fake helper script stands in for the model:
// ready line, one reply per request, serialized, one child, timeouts, cancellation) and the guard through ProcessingCoordinator.

private var failures = 0
private var passes = 0
private func check(_ condition: Bool, _ label: String, line: Int = #line) {
    if condition { passes += 1 } else { failures += 1; print("FAIL [line \(line)]: \(label)") }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [LocalCleanupRequest] = []
    var requests: [LocalCleanupRequest] { lock.withLock { _requests } }
    func add(_ r: LocalCleanupRequest) { lock.withLock { _requests.append(r) } }
}

private func provider(_ recorder: Recorder, status: OnDeviceModelUnavailable? = nil, _ reply: @escaping @Sendable (String) -> String) -> LocalModelCleanupProvider {
    var p = LocalModelCleanupProvider()
    p.status = { status }
    p.generate = { recorder.add($0); return reply($0.text) }
    return p
}

private func script(_ body: String, in dir: URL, name: String) throws -> URL {
    let url = dir.appendingPathComponent(name)
    try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

private func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

@main struct LocalCleanupChecks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-local-cleanup-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "murmur-local-cleanup-check-\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { print("FAIL: no defaults suite"); exit(1) }
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }

        // Retired folders: only directories named the base name or -r<N> below the current revision, every Murmur Cleanup 2B folder of
        // that shape (any N), and the old model; everything else stays.
        let models = LocalCleanupIdentity.modelsFolder(home: root)
        let current = LocalCleanupIdentity.directory(home: root)
        let higher = (LocalCleanupIdentity.folderRevision + 1...LocalCleanupIdentity.folderRevision + 9).map { "murmur-cleanup-1.2b-r\($0)" }
        let keptDirectories = [current.lastPathComponent, "murmur-cleanup-1.2b-lite", "\(current.lastPathComponent) copy", "murmur-cleanup-2b-lite",
                               "murmur-cleanup-2b-r6 copy", "parakeet-other", "my-murmur-cleanup-2b", "my-murmur-cleanup-1.2b",
                               "murmur-cleanup-2b-r-1", "murmur-cleanup-1.2b-r-1", "murmur-cleanup-2b-r+3", "murmur-cleanup-1.2b-r00"] + higher
        let lower = (0..<LocalCleanupIdentity.folderRevision).map { "murmur-cleanup-1.2b-r\($0)" }
        let expectedRetired = ["murmur-cleanup-1.2b", "murmur-cleanup-2b", "murmur-cleanup-2b-r2", "murmur-cleanup-2b-r6", "murmur-cleanup-2b-r10",
                               "vedu-scribe-0.8b"] + lower
        for name in keptDirectories + expectedRetired {
            try FileManager.default.createDirectory(at: models.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        FileManager.default.createFile(atPath: models.appendingPathComponent("murmur-cleanup-2b-r6.zip").path, contents: Data())
        FileManager.default.createFile(atPath: models.appendingPathComponent("murmur-cleanup-2b-r4").path, contents: Data())
        FileManager.default.createFile(atPath: models.appendingPathComponent("murmur-cleanup-1.2b-r0.zip").path, contents: Data())
        let retired = LocalCleanupIdentity.retiredFolders(home: root).map(\.lastPathComponent)
        check(Set(retired) == Set(expectedRetired),
              "the 1.2B base folder and lower revisions, every 2B folder and the old model retire; the current and newer revisions, -lite, copies, signed or padded revisions, files and unrelated folders stay: \(retired)")
        // The pinned revision in artifact-pins.json is the one recorded in History.
        let pinsURL = URL(fileURLWithPath: "module-one/models/artifact-pins.json")
        if let data = FileManager.default.contents(atPath: pinsURL.path),
           let pins = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let entry = (pins["models"] as? [String: Any])?[LocalCleanupIdentity.repository] as? [String: Any], let revision = entry["revision"] as? String {
            check(revision.hasPrefix(LocalCleanupIdentity.revision), "LocalCleanupIdentity.revision matches artifact-pins.json")
        } else { check(false, "run from repository root: the cleanup model's pin was not found in artifact-pins.json") }

        // Provider: typed input only, never the built prompt; refusals are content-free.
        let rec = Recorder()
        var pro = CleanupOptions.standard; pro.professional = true; pro.polish = true
        let terms = (1...15).map { "Term\($0)" }
        let built = CleanupPrompt.build(transcript: "hello there", options: pro, dictionaryTerms: terms, context: ScreenContext(selected: "SECRET-SCREEN-TEXT", clipboard: "", window: ""), instructions: "STYLE-NOTE")
        _ = try await provider(rec) { $0 }.cleanup(built)
        check(rec.requests.count == 1 && rec.requests[0].text == "hello there" && rec.requests[0].tone == "formal", "Professional reaches this Mac's model as the formal tone: the request is the typed transcript, never the built prompt")
        check(rec.requests[0].terms == terms, "the request carries the relevant terms; the helper caps them")
        let casual = CleanupPrompt.build(transcript: "hello there", options: .standard)
        _ = try await provider(rec) { $0 }.cleanup(casual)
        check(rec.requests[1].tone == "casual", "other styles use the default tone")
        check(rec.requests[0].screen.selected == "SECRET-SCREEN-TEXT" && rec.requests[0].mode == "" && rec.requests[1].screen.isEmpty, "screen context reaches the helper, only when given")
        // Header text the model receives, frozen from the app/helper pair before the helper took over all formatting.
        func header(_ tone: String, _ mode: String, _ terms: [String], _ screen: ScreenContext = ScreenContext()) -> String {
            PromptHeader.make(tone: tone, mode: mode, terms: terms, selected: screen.selected, clipboard: screen.clipboard, window: screen.window)
        }
        check(header("formal", "", ["Alpha", "b;c", "d\ne"], ScreenContext(selected: " a\n b ", clipboard: "", window: "[x]")) == "[tone: formal]\n[vocab: Alpha; b,c; d e]\n[screen: a b | (x)]\n", "terms and screen text are escaped and flattened in selected, clipboard, window order")
        check(header("casual", "", terms) == "[vocab: Term1; Term2; Term3; Term4; Term5; Term6; Term7; Term8; Term9; Term10; Term11; Term12]\n", "at most 12 terms")
        check(header("casual", "email", ["Dana"]) == "[mode: email]\n[vocab: Dana]\n" && header("formal", "notes", [], ScreenContext(selected: "ignored [x]")) == "[tone: formal]\n[mode: notes]\n", "a preset takes no screen text")
        check(header("casual", "", [], ScreenContext(selected: String(repeating: "y", count: 500), clipboard: "z", window: "w")) == "[screen: " + String(repeating: "y", count: 400) + "]\n", "screen text is capped at 400 characters")
        check(header("casual", "", [], ScreenContext(selected: "   \n ")) == "" && header("casual", "", []) == "", "no terms and no screen text give no header")
        _ = try await provider(rec) { $0 }.cleanup(TransformPrompt.build(.email, transcript: "email dana saying the deck is ready", dictionaryTerms: ["Dana"]))
        check(rec.requests[2].mode == "email" && rec.requests[2].text == "email dana saying the deck is ready" && rec.requests[2].tone == "casual"
              && rec.requests[2].terms == ["Dana"] && rec.requests[2].screen.isEmpty, "a rewrite preset reaches the model as [mode:], with no screen text")
        _ = try await provider(rec) { $0 }.cleanup(TransformPrompt.build(.aiPrompt, transcript: "ask it to fix the login bug"))
        check(rec.requests[3].mode == "prompt", "the AI-prompt preset is the model's prompt mode")
        do { _ = try await provider(rec) { $0 }.cleanup(CleanupMessages(system: "rewrite", user: "x")); check(false, "untyped messages must be refused") }
        catch { check(error as? ProviderError == .invalidConfiguration(.localModel), "messages without typed input (meeting notes, voice edits) are refused") }
        do { _ = try await provider(rec, status: .modelNotDownloaded) { $0 }.cleanup(casual); check(false, "missing model must throw") }
        catch { check(error as? ProviderError == .modelUnavailable(.localModel, .modelNotDownloaded), "a missing model is reported, never downloaded") }
        do { _ = try await provider(rec) { $0 }.cleanup(CleanupPrompt.build(transcript: String(repeating: "word ", count: 1_000), options: .standard)); check(false, "long input must throw") }
        catch { check(error as? ProviderError == .payloadTooLarge(.localModel, limitBytes: nil), "oversized input is refused before the helper") }
        check(provider(rec) { $0 }.disclosure.staysOnThisMac && LocalModelCleanupProvider().id.rawValue == "local-model", "stays on this Mac, own provider ID")

        // Helper client with a fake helper: one child reused, replies matched, nothing carried over.
        let echo = try script("""
        echo $$ > "$1/pid"
        echo '{"ready":true}'
        while read line; do
          id=$(echo "$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
          case "$line" in
            *toolong*) echo "{\\"id\\":$id,\\"error\\":\\"too-long\\"}";;
            *hang*) sleep 30;;
            *slow*) sleep 1; echo "{\\"id\\":$id,\\"text\\":\\"reply $$\\"}";;
            *broken*) echo "{\\"id\\":$id,\\"error\\":\\"failed\\"}";;
            *) echo "{\\"id\\":$id,\\"text\\":\\"reply $$\\"}";;
          esac
        done
        """, in: root, name: "echo.sh")
        let runner = LocalCleanupRunner(executable: echo, directory: root, startupSeconds: 10, requestSeconds: 1.5, idleSeconds: 60)
        let first = try await runner.clean(LocalCleanupRequest(text: "one", tone: "casual", terms: []))
        let second = try await runner.clean(LocalCleanupRequest(text: "two", tone: "formal", terms: ["A"]))
        check(first == second && first.hasPrefix("reply "), "consecutive requests reuse one warm helper")
        let both = try await withThrowingTaskGroup(of: String.self) { group in
            for text in ["a", "b", "c"] { group.addTask { try await runner.clean(LocalCleanupRequest(text: text, tone: "casual", terms: [])) } }
            var out: [String] = []; for try await r in group { out.append(r) }; return out
        }
        check(both.count == 3 && Set(both).count == 1, "concurrent requests are serialized on the one helper")
        do { _ = try await runner.clean(LocalCleanupRequest(text: "toolong", tone: "casual", terms: [])); check(false, "too-long must throw") }
        catch { check(error as? ProviderError == .payloadTooLarge(.localModel, limitBytes: nil), "a too-long reply becomes payloadTooLarge (local rules fallback)") }
        do { _ = try await runner.clean(LocalCleanupRequest(text: "broken", tone: "casual", terms: [])); check(false, "failed must throw") }
        catch { check(error as? ProviderError == .malformedResponse(.localModel), "a helper failure becomes a provider error") }
        let pid1 = Int32(try String(contentsOf: root.appendingPathComponent("pid")).trimmingCharacters(in: .whitespacesAndNewlines))!
        check(alive(pid1), "helper still alive after errors it reported")
        // Deadline: a hung request ends only this child; the next request starts a fresh one.
        do { _ = try await runner.clean(LocalCleanupRequest(text: "hang", tone: "casual", terms: [])); check(false, "hang must time out") }
        catch { check(error as? ProviderError == .timeout(.localModel), "a hung request times out") }
        try await Task.sleep(for: .milliseconds(300))
        check(!alive(pid1), "the timed-out child was terminated")
        let third = try await runner.clean(LocalCleanupRequest(text: "after", tone: "casual", terms: []))
        let pid2 = Int32(try String(contentsOf: root.appendingPathComponent("pid")).trimmingCharacters(in: .whitespacesAndNewlines))!
        check(pid2 != pid1 && third == "reply \(pid2)", "a fresh helper serves the next request")
        // Cancellation terminates the child and reports cancelled.
        let task = Task { try await runner.clean(LocalCleanupRequest(text: "hang", tone: "casual", terms: [])) }
        try await Task.sleep(for: .milliseconds(300)); task.cancel()
        do { _ = try await task.value; check(false, "cancel must throw") } catch { check(error as? ProviderError == .cancelled, "cancellation reports cancelled: \(error)") }
        try await Task.sleep(for: .milliseconds(300))
        check(!alive(pid2), "the cancelled child was terminated")
        await runner.shutdown()
        // Cancelling a queued request must not touch the active one.
        let active = Task { try await runner.clean(LocalCleanupRequest(text: "slow", tone: "casual", terms: [])) }
        try await Task.sleep(for: .milliseconds(250))
        let queued = Task { try await runner.clean(LocalCleanupRequest(text: "queued", tone: "casual", terms: [])) }
        try await Task.sleep(for: .milliseconds(250)); queued.cancel()
        do { _ = try await queued.value; check(false, "queued cancel must throw") } catch { check(error as? ProviderError == .cancelled, "a queued request cancels alone") }
        let finished = try? await active.value
        check(finished?.hasPrefix("reply ") == true, "the active request was not terminated by a queued cancel: \(String(describing: finished))")
        // Damaged files: the first launch is refused when the pinned checksums fail, and nothing starts.
        LocalCleanupRunner.verifier = { false }
        let damaged = LocalCleanupRunner(executable: echo, directory: root)
        do { _ = try await damaged.clean(LocalCleanupRequest(text: "x", tone: "casual", terms: [])); check(false, "damaged model must throw") }
        catch { check(error as? ProviderError == .modelUnavailable(.localModel, .modelDamaged), "unverified model files are refused") }
        LocalCleanupRunner.verifier = nil
        // Missing helper: a content-free failure, no crash.
        let missing = LocalCleanupRunner(executable: root.appendingPathComponent("nope"), directory: root)
        do { _ = try await missing.clean(LocalCleanupRequest(text: "x", tone: "casual", terms: [])); check(false, "missing helper must throw") }
        catch { check(error as? ProviderError == .malformedResponse(.localModel), "a helper that cannot start fails cleanly") }
        await runner.shutdown()
        // A helper that starts but reports ready:false failed to load: not a timeout.
        let notReady = try script("echo '{\"ready\":false}'\nread line", in: root, name: "notready.sh")
        let loadFail = LocalCleanupRunner(executable: notReady, directory: root, startupSeconds: 10, requestSeconds: 1.5, idleSeconds: 60)
        do { _ = try await loadFail.clean(LocalCleanupRequest(text: "x", tone: "casual", terms: [])); check(false, "ready:false must throw") }
        catch { check(error as? ProviderError == .modelUnavailable(.localModel, .loadFailed), "ready:false reports a failed load, not a timeout")
        check(ProviderError.modelUnavailable(.localModel, .loadFailed).disposition == .preserveRetryLater && ProviderError.modelUnavailable(.localModel, .modelDamaged).disposition == .preserveNeedsChange,
              "a failed load is retried later; only verified-damaged files need a change")
        check(!OnDeviceModelUnavailable.loadFailed.userMessage.contains("damaged"), "the failed-load message does not claim damage") }
        // Idle unload.
        let idle = LocalCleanupRunner(executable: echo, directory: root, startupSeconds: 10, requestSeconds: 5, idleSeconds: 0.5)
        _ = try await idle.clean(LocalCleanupRequest(text: "x", tone: "casual", terms: []))
        let idlePid = Int32(try String(contentsOf: root.appendingPathComponent("pid")).trimmingCharacters(in: .whitespacesAndNewlines))!
        try await Task.sleep(for: .seconds(1.2))
        check(!alive(idlePid), "an idle helper exits and releases the model")

        // Guard through the pipeline: Natural keeps the full guard although Polish and Professional are trusted.
        let p = try ProcessingCoordinator(directory: root.appendingPathComponent("p"), defaults: defaults)
        var providers = CleanupProviders(route: .custom)
        var settings = p.settings; settings.options = .standard
        try p.update(settings, persist: false)
        let deadlineRaw = "can you send me the report by 5 the quarterly one not the monthly one"
        let deadlineDropped = "Can you send me the quarterly report, not the monthly one?"
        providers.custom = provider(rec) { _ in deadlineDropped }
        let dropped = await p.processAsync(deadlineRaw, providers: providers)
        if case .insert(let text) = dropped.outcome { check(text.contains("5"), "a model output that drops the deadline is not inserted: \(text)") } else { check(false, "inserts") }
        check(dropped.fallback != nil && dropped.cleanupPath != .modelAccepted, "dropped deadline is recorded as a rejection")
        // Polish and Professional are trusted: a rewrite only the full guard rejects is accepted.
        settings.options.polish = true; settings.options.professional = true; try p.update(settings, persist: false)
        providers.custom = provider(rec) { _ in "Are you free later?" }
        let trusted = await p.processAsync("um hi are you free later", providers: providers)
        check(trusted.outcome == .insert("Are you free later?") && trusted.cleanupPath == .modelAccepted, "Professional on the Local model is trusted")
        providers.custom = provider(rec) { _ in "Can you send me the report by 5, the quarterly one, not the monthly one?" }
        let ok = await p.processAsync(deadlineRaw, providers: providers)
        check(ok.fallback == nil && ok.promptHash == "local-fixed", "an all-off output is accepted and the fixed prompt is recorded")

        // Professional on the Local model is still held to the drift check: an expansion falls back to the spoken words with the model's punctuation.
        providers.custom = provider(rec) { _ in "We merged the PRs into the two repositories." }
        let drift = await p.processAsync("we merged the PRs into the two repos", providers: providers)
        check(drift.outcome == .insert("We merged the PRs into the two repos") && drift.fallback == .insertedWords && drift.cleanupPath != .modelAccepted,
              "a rejected Professional expansion falls back to the spoken words: \(drift.outcome)")
        providers.custom = provider(rec) { _ in "Call Ann." }
        let repair = await p.processAsync("Call Bob. Scratch that. Call Ann.", providers: providers)
        check(repair.outcome == .insert("Call Ann.") && repair.fallback == nil, "a stand-alone repair cue is accepted: \(repair.outcome)")

        // "dot net" / "dot com" after an ordinary word stay words in every style, and the model's ".NET" is accepted;
        // a correction cue may take back a file name as it takes back a person's name.
        let natural = CleanupOptions.standard, polish = { var o = CleanupOptions.standard; o.polish = true; return o }(), professional = { var o = polish; o.professional = true; return o }()
        for (style, options) in [("Natural", natural), ("Polish", polish), ("Professional", professional)] {
            settings.options = options; try p.update(settings, persist: false)
            for raw in ["we use dot net core for the backend", "I love dot net", "our team uses dot net", "I adore dot net", "we are hiring dot net developers", "she is a senior dot net engineer", "I mean dot com"] {
                guard case .insert(let text) = p.process(raw).outcome else { check(false, "\(style): inserts \(raw)"); continue }
                check(!text.contains(".net") && !text.contains(".com"), "\(style): \(raw) stays words: \(text)")
            }
            for (raw, want) in [("visit cedar dot com", "cedar.com"), ("cedar dot io slash docs is live", "cedar.io/docs")] {
                if case .insert(let text) = p.process(raw).outcome { check(text.contains(want), "\(style): \(raw) -> \(text)") } else { check(false, "inserts") }
            }
            for (raw, out) in [("we use dot net core for the backend", "We use .NET Core for the backend."), ("our team uses dot net", "Our team uses .NET."), ("I adore dot net", "I adore .NET.")] {
                providers.custom = provider(rec) { _ in out }
                let net = await p.processAsync(raw, providers: providers)
                check(net.outcome == .insert(out) && net.fallback == nil, "\(style): the model's .NET is accepted: \(net.outcome)")
            }
            // Natural keeps the full guard, which holds any rewording, as on main.
            guard style != "Natural" else { continue }
            for (raw, out) in [("run check dot sh, no wait, run config dot sh", "Run config.sh."), ("open check dot sh, actually open config dot sh", "Open config.sh."),
                               ("send the report to sam, no wait, to alex", "Send the report to Alex.")] {
                providers.custom = provider(rec) { _ in out }
                let r = await p.processAsync(raw, providers: providers)
                check(r.outcome == .insert(out) && r.fallback == nil, "\(style): a trusted repair of \(raw) is accepted: \(r.outcome)")
            }
            providers.custom = provider(rec) { _ in "Run Check.sh, no wait, run config.sh." }
            let recased = await p.processAsync("run check dot sh, no wait, run config dot sh", providers: providers)
            check(recased.outcome == .insert("Run check.sh, no wait, run config.sh."), "\(style): a recased name before a cue gets its case back: \(recased.outcome)")
        }
        settings.options.polish = true; settings.options.professional = true; try p.update(settings, persist: false)

        // Polish: trusted, so the dropped negation below is held only by the truncation check.
        settings.options.professional = false; try p.update(settings, persist: false)
        let fridayRaw = "Priya and I were thinking we could ship on Friday, actually no, on Monday"
        providers.custom = provider(rec) { _ in "Priya and I were thinking we could ship on Monday." }
        let friday = await p.processAsync(fridayRaw, providers: providers)
        check(friday.outcome == .insert("Priya and I were thinking we could ship on Monday.") && friday.fallback == nil, "the correct \"actually no\" repair is accepted")
        let notRaw = "please do not send the contract today"
        providers.custom = provider(rec) { _ in "Please send the contract today." }
        let negation = await p.processAsync(notRaw, providers: providers)
        if case .insert(let text) = negation.outcome { check(text.lowercased().contains("not"), "a dropped negation is not inserted: \(text)") } else { check(false, "inserts") }
        providers.custom = provider(rec) { _ in "Thanks, Shreya Raman. Send 42.50 dollars." }
        let names = await p.processAsync("thanks shreya raman send 42.50 dollars", providers: providers)
        check(names.fallback == nil, "names and numbers kept pass")
        var tones = LocalModelCleanupProvider(); tones.status = { nil }
        tones.generate = { _ in "Please send the contract today." }
        providers.custom = tones
        let refusedTwice = await p.processAsync(notRaw, providers: providers)
        check(refusedTwice.fallback != nil && refusedTwice.cleanupPath != .modelAccepted, "a refused answer falls back with no second try")
        // A rewrite preset runs on the Local model itself as [mode: email], not on the AI engine.
        var preset = WritingMode(); preset.transform = .email
        let presetRec = Recorder()
        providers.custom = provider(presetRec) { _ in "Hi team, ship Friday, no, Monday." }
        let presetResult = await p.processAsync("ship friday no monday", style: DictationStyle(mode: preset, settings: p.settings), providers: providers)
        check(presetRec.requests.first?.mode == "email" && presetRec.requests.count == 1 && presetRec.requests[0].text == "ship friday no monday" && presetResult.engine == nil,
              "a rewrite preset reaches the Local model once as [mode: email], typed transcript only (\(presetRec.requests.count) requests)")
        check(presetResult.outcome == .insert("Hi team, ship Friday, no, Monday.") && presetResult.fallback == nil, "the accepted rewrite is inserted: \(presetResult.outcome)")

        // Long input is split at sentence ends and a repair stays with the sentence it repairs.
        let filler = "we reviewed the plan and agreed on the next steps for the team."
        let longText = Array(repeating: filler, count: 14).joined(separator: " ") + " We ship on Friday. Actually no, on Monday. " + Array(repeating: filler, count: 14).joined(separator: " ")
        let sections = CleanupSections.split(longText, target: 150, keepingCorrectionsAttached: true)
        check(sections.count > 1 && sections.allSatisfy { !$0.hasPrefix("Actually no") }, "a correction is never cut from its antecedent")
        check(sections.joined(separator: " ") == longText, "splitting loses no text")
        func opens(_ sentence: String) -> Bool { sentence.range(of: CleanupLexicon.correctionOpening, options: [.regularExpression, .caseInsensitive]) != nil }
        check(CleanupLexicon.cuePatterns.allSatisfy { opens($0.0.joined(separator: " ") + " Monday.") } && opens("Or rather Monday.") && opens("Instead, Monday."), "every rule-engine cue keeps its sentence attached")
        check(!opens("Nobody came.") && !opens("Sorrysome text.") && !opens("We ship on Friday."), "ordinary sentences are still cut freely")
        // Unsplittable oversized input falls back to local rules instead of truncating.
        let huge = Array(repeating: "word", count: 3_000).joined(separator: " ")
        var helperLimit = LocalModelCleanupProvider(); helperLimit.status = { nil }; helperLimit.generate = { _ in throw ProviderError.payloadTooLarge(.localModel, limitBytes: nil) }
        providers.custom = helperLimit
        let tooBig = await p.processAsync(huge, providers: providers)
        if case .insert(let text) = tooBig.outcome { check(text.split(separator: " ").count >= 3_000, "oversized text is kept in full by the rules fallback") } else { check(false, "inserts") }
        check(tooBig.providerError == .payloadTooLarge(.localModel, limitBytes: nil) && tooBig.fallback == .cleanerFailed, "the fallback and its reason are recorded")

        print("\(passes) checks passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }
}
