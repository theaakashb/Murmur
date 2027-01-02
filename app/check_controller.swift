import CryptoKit
import Foundation
import AppKit
import ApplicationServices
import AVFoundation
import Carbon.HIToolbox

@main struct ControllerChecks {
    // The app's insertion helpers.
    static func runInsertionChecks() {
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("chromium-check-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: fixture) }
        let helper = fixture.appendingPathComponent("Contents/Frameworks/X Framework.framework/Versions/1/Helpers/X (Renderer).app")
        try? FileManager.default.createDirectory(at: helper, withIntermediateDirectories: true)
        assert(bundleHasChromiumHelpers(fixture) && !bundleHasChromiumHelpers(fixture.appendingPathComponent("Contents")))
        assert(readbackMatches("Hi there.", "Hi\u{00A0}there.\n") && readbackMatches(" a b", "a\u{200B} b"))
        assert(!readbackMatches("Hi there.", "Hi there. Hi there.") && !readbackMatches("ab", nil) && !readbackMatches(nil, "ab"))
        let element = AXUIElementCreateApplication(123)
        func destination(pid: pid_t = 123, bundleID: String = "com.apple.TextEdit", value: String = "abc",
                         selection: CFRange = CFRange(location: 3, length: 0), secure: Bool = false) -> FocusSnapshot {
            FocusSnapshot(element: element, pid: pid, bundleID: bundleID, role: kAXTextFieldRole,
                          subrole: "unknown", value: value, selection: selection, secure: secure, browserTypeUnknown: false)
        }
        assert(sameDestination(destination(), destination()))
        assert(!sameDestination(destination(), destination(pid: 124)))
        assert(!sameDestination(destination(), destination(bundleID: "other")))
        assert(!sameDestination(destination(), destination(value: "abcd")))
        assert(!sameDestination(destination(), destination(selection: CFRange(location: 2, length: 0))))
        assert(!sameDestination(destination(), destination(secure: true)))
        assert(insertionTextRole(kAXTextFieldRole))
        assert(insertionTextRole(kAXTextAreaRole))
        assert(!insertionTextRole("AXWebArea"))
        assert(!insertionTextRole("AXDocument"))
        assert(!insertionTextRole("AXComboBox"))
        assert(clipboardOwnershipVerified(expectedCount: 4, beforeCount: 4, afterCount: 4, expectedToken: "ours", actualToken: "ours"))
        assert(!clipboardOwnershipVerified(expectedCount: 4, beforeCount: 4, afterCount: 4, expectedToken: "ours", actualToken: "other"))
        assert(!clipboardOwnershipVerified(expectedCount: 4, beforeCount: 4, afterCount: 4, expectedToken: "ours", actualToken: nil))
        assert(!clipboardOwnershipVerified(expectedCount: 4, beforeCount: 5, afterCount: 5, expectedToken: "ours", actualToken: "ours"))
        assert(!clipboardOwnershipVerified(expectedCount: 4, beforeCount: 4, afterCount: 5, expectedToken: "ours", actualToken: "ours"))
        assert(insertionReadbackVerified(expected: "text", actual: "text", sameField: true, browserTypeUnknown: false))
        assert(!insertionReadbackVerified(expected: "text", actual: "text", sameField: true, browserTypeUnknown: true))
        assert(!insertionReadbackVerified(expected: "text", actual: "text", sameField: false, browserTypeUnknown: false))
        assert(!insertionReadbackVerified(expected: "text", actual: "old", sameField: true, browserTypeUnknown: false))
        assert(!insertionReadbackVerified(expected: nil, actual: nil, sameField: true, browserTypeUnknown: false))
        assert(expectedInsertedValue("A😀B", selection: CFRange(location: 1, length: 2), text: "X") == "AXB")
        assert(expectedInsertedValue("A😀B", selection: CFRange(location: 2, length: 0), text: "X") == nil)
        assert(expectedInsertedValue("abc", selection: CFRange(location: 3, length: 0), text: "!") == "abc!")
        assert(expectedInsertedValue("abc", selection: CFRange(location: 4, length: 0), text: "x") == nil)
        assert(expectedInsertedValue("abc", selection: CFRange(location: 2, length: Int.max), text: "x") == nil)
        assert(expectedInsertedValue(nil, selection: CFRange(location: 0, length: 0), text: "x") == nil)
    }

    static func main() throws {
        let settingsSuite = "murmur-check-controller-\(UUID())"
        useOwnSettings(UserDefaults(suiteName: settingsSuite)!)
        defer { UserDefaults.standard.removePersistentDomain(forName: settingsSuite) }
        runInsertionChecks()
        // A 14-inch notched display (points): 1512x982 with a 32 pt band and a 200 pt notch, and a display without one.
        let notched = BubbleGeometry(screenFrame: NSRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: NSRect(x: 0, y: 0, width: 1512, height: 950),
                                     left: NSRect(x: 0, y: 950, width: 656, height: 32), right: NSRect(x: 856, y: 950, width: 656, height: 32), notchHeight: 32)
        let leftDock = notched.leftDockFrame(visible: 72, height: 32)!, rightDock = notched.rightDockFrame(width: liveDockWidth)!
        precondition(rightDock.minX == leftDock.maxX && rightDock.maxX == 856 + liveDockWidth, "the meeting indicator runs under the notch from where the dictation indicator ends")
        precondition(rightDock.maxY == 982 && rightDock.height == 32 && leftDock.maxY == rightDock.maxY && leftDock.height == rightDock.height, "both indicators fill the menu-bar band")
        precondition(!leftDock.intersects(rightDock), "the meeting indicator does not overlap the dictation indicator")
        precondition(leftDock.minX == 584, "the dictation indicator docks 72 pt left of the notch")
        let flat = BubbleGeometry(screenFrame: NSRect(x: 0, y: 0, width: 1920, height: 1080), visibleFrame: NSRect(x: 0, y: 0, width: 1920, height: 1055), left: nil, right: nil, notchHeight: 25)
        precondition(flat.rightDockFrame(width: liveDockWidth) == nil && flat.leftDockFrame(visible: 72, height: 25) == nil, "no notch means not docked")
        let field = "Dear Sam, ship it. Thanks"
        precondition(AppController.recoveryRangeIsIntact(value: field, range: NSRange(location: 10, length: 8), inserted: "ship it."), "recovery range holds the inserted text")
        precondition(!AppController.recoveryRangeIsIntact(value: field, range: NSRange(location: 9, length: 8), inserted: "ship it."), "a shifted range refuses")
        precondition(!AppController.recoveryRangeIsIntact(value: "short", range: NSRange(location: 3, length: 8), inserted: "ship it."), "a range past the end refuses")
        let a = AXUIElementCreateApplication(getpid()), b = AXUIElementCreateApplication(getpid() + 10000)
        let identity = LearningFocusIdentity(field: a, window: a)
        precondition(identity.matches(LearningFocusIdentity(field: a, window: a)))
        precondition(!identity.matches(LearningFocusIdentity(field: b, window: a)), "field departure refuses")
        precondition(!identity.matches(LearningFocusIdentity(field: a, window: b)), "window departure refuses")
        precondition(!identity.matches(LearningFocusIdentity(field: nil, window: a)), "lost identity refuses")
        precondition(!identity.matches(LearningFocusIdentity(field: a, window: a, secure: true)), "secure metadata refuses")
        for size in [256 * 1024, 4 * 1024 * 1024 + 1] {
            let producer = Process(), pipe = Pipe()
            producer.executableURL = URL(fileURLWithPath: "/usr/bin/head")
            producer.arguments = ["-c", "\(size)", "/dev/zero"]; producer.standardOutput = pipe
            try producer.run(); try pipe.fileHandleForWriting.close()
            do {
                let data = try readHelperOutput(pipe.fileHandleForReading)
                precondition(size == data.count && size < 4 * 1024 * 1024, "stdout larger than pipe capacity drains without a file")
            } catch {
                precondition(size > 4 * 1024 * 1024, "oversized helper output refuses")
                if producer.isRunning { kill(producer.processIdentifier, SIGKILL) }
            }
            producer.waitUntilExit(); try pipe.fileHandleForReading.close()
        }
        // Keys the correction watch follows: shifted letters keep their case even when a synthetic
        // event carries only the Shift flag; Cmd chords are not edits it can follow.
        func key(_ code: CGKeyCode, _ text: String, _ flags: CGEventFlags) -> KeystrokeSpan.Key {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
            event.flags = flags
            let units = Array(text.utf16); event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            return AppController.watchedKey(event)
        }
        precondition(key(0, "a", .maskShift) == .text("A") && key(0, "A", .maskShift) == .text("A") && key(0, "a", []) == .text("a"))
        precondition(key(18, "!", .maskShift) == .text("!") && key(0, "a", .maskCommand) == .other && key(36, "\r", .maskCommand) == .other)
        precondition(key(6, "z", .maskCommand) == .undo && key(6, "Z", [.maskCommand, .maskShift]) == .undo && key(13, "z", .maskCommand) == .undo)
        precondition(key(8, "c", .maskCommand) == .noEdit && key(9, "v", .maskCommand) == .other && key(8, "\u{3}", .maskControl) == .other)
        precondition(key(126, "\u{F700}", []) == .jump && key(123, "\u{F702}", .maskCommand) == .jump && key(36, "\r", []) == .text("\r"))
        precondition(key(123, "", [.maskAlternate, .maskShift]) == .left(word: true, extend: true) && key(51, "", .maskAlternate) == .backspace(word: true))
        // A field that reads as nothing until the paste is in: the key watch moves to reading it.
        let box = AXUIElementCreateApplication(getpid()), other = AXUIElementCreateSystemWide()
        func showing(_ value: String?, _ element: AXUIElement, secure: Bool = false) -> FocusSnapshot {
            FocusSnapshot(element: element, pid: 7, bundleID: "test", role: kAXTextFieldRole, subrole: "", value: value, selection: CFRange(location: 0, length: 0), secure: secure, browserTypeUnknown: false)
        }
        let typing = AppController.Watch(observation: DictationObservation(value: "Call Acme", insertedRange: NSRange(location: 0, length: 9), now: 5)!, pid: 7, field: nil,
                                         keyFocus: LearningFocusIdentity(field: box, window: nil), keys: KeystrokeSpan("Call Acme"), current: "Call Acme", entryID: "1", route: "keys")
        let reading = AppController.reading(typing, in: showing("Hi. Call\u{00A0}Acme now", box))
        precondition(reading?.keys == nil && reading?.route == "ax" && reading?.observation.sessionID == typing.observation.sessionID && reading?.observation.start == 5)
        var followed = reading!.observation
        followed.observe(value: "Hi. Call Akme now", now: 6, sameFocusedField: true, readableNonsecure: true)
        precondition(followed.edited == "Call Akme", "a fix made with the mouse or a paste is read, not guessed")
        for miss in [showing(nil, box), showing("", box), showing("Call Acme, Call Acme", box), showing("Call Akme", box), showing("Call Acme", other), showing("Call Acme", box, secure: true)] {
            precondition(AppController.reading(typing, in: miss) == nil)
        }
        var left = typing; left.keys?.depart()
        precondition(AppController.reading(left, in: showing("Call Acme", box)) == nil, "a sent message is not read again")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("caller.wav")
        let bytes = Data(repeating: 42, count: 1024 * 1024 + 7)
        try bytes.write(to: original)
        let retry = try RetryAudio(directory: folder.appendingPathComponent("retry"))
        let owned = try copyProbeAudio(original, into: retry)
        precondition(owned != original && owned.deletingLastPathComponent().path == retry.directory.path)
        let copied = try Data(contentsOf: owned)
        precondition(copied == bytes)
        let attrs = try FileManager.default.attributesOfItem(atPath: owned.path)
        precondition((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try retry.delete(owned)
        let preserved = try Data(contentsOf: original)
        precondition(preserved == bytes)
        do {
            _ = try copyProbeAudio(folder.appendingPathComponent("missing.wav"), into: retry)
            preconditionFailure("Missing probe input accepted")
        } catch { }
        let remaining = try FileManager.default.contentsOfDirectory(atPath: retry.directory.path)
        precondition(remaining.isEmpty)
        try MainActor.assumeIsolated { try checkDismissal() }
        // Settle once the accepted reading has been stable for 2 s, never before, never without one.
        precondition(!AppController.settlesEarly(pending: true, changedAt: 10, now: 11.9))
        precondition(AppController.settlesEarly(pending: true, changedAt: 10, now: 12))
        precondition(!AppController.settlesEarly(pending: false, changedAt: 10, now: 30), "rejected or already settled reading waits for the window")
        // Undo keeps a canceled recording as 16 kHz mono samples.
        let undoAudio = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-undo-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: undoAudio) }
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
            let file = try AVAudioFile(forWriting: undoAudio, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!; buffer.frameLength = 48_000
            for i in 0..<48_000 { buffer.floatChannelData![0][i] = sin(Float(i) * 0.05) * 0.5 }
            try file.write(from: buffer)
        }
        let held = AppController.samples16k(undoAudio) ?? []
        // The resampler drops under 20 ms at the edges, well inside the 0.2 s release tail.
        precondition(abs(held.count - 16_000) < 500 && held.contains { abs($0) > 0.3 }, "a second at 48 kHz becomes about 16,000 samples")
        precondition(AppController.samples16k(URL(fileURLWithPath: "/nonexistent.wav")) == nil, "an unreadable file holds nothing")
        print("Controller probe ownership checks passed (multi-buffer copy, private mode, original preserved, failed-copy cleanup).")
    }
    /// Every run of this binary shares the "controller" settings, so a second run would change them under this one: `.standard` becomes `own`.
    static func useOwnSettings(_ own: UserDefaults) {
        let standard: @convention(block) (AnyObject) -> UserDefaults = { _ in own }
        method_setImplementation(class_getClassMethod(UserDefaults.self, #selector(getter: UserDefaults.standard))!, imp_implementationWithBlock(standard))
    }
    @MainActor static func checkDismissal() throws {
        let warning = AppController(environment: .fixture())
        warning.recordCleanup(outcome: .localRules, fallback: .cleanerFailed)
        precondition(warning.cleanupWarning)
        warning.recordCleanup(outcome: .localRules, fallback: .unexplainedDeletion)
        precondition(warning.cleanupWarning)
        warning.recordCleanup(outcome: .modelAccepted, fallback: nil)
        precondition(!warning.cleanupWarning)
        warning.recordCleanup(outcome: .localRules, fallback: .cleanerFailed)
        warning.recordCleanup(outcome: .localRoute, fallback: nil)
        precondition(!warning.cleanupWarning)
        warning.recordCleanup(outcome: .localRules, fallback: .cleanerFailed)
        warning.recordCleanup(outcome: .off, fallback: nil)
        precondition(warning.cleanupWarning)
        warning.recordCleanup(outcome: .modelAccepted, fallback: nil)
        warning.recordCleanup(outcome: .localRules, fallback: .answerPattern, error: .quota(.customAPI))
        precondition(warning.cleanupWarning)
        for phase in [Phase.listening, .processing, .error] { precondition(showsFloatingIndicator(phase: phase)) }
        for phase in [Phase.saved, .ready] { precondition(!showsFloatingIndicator(phase: phase)) }
        func spaced(_ text: String, _ value: String?, _ location: Int, _ length: Int = 0, _ enabled: Bool = true) -> String {
            textWithLeadingSpace(text, value: value, selection: CFRange(location: location, length: length), enabled: enabled)
        }
        precondition(spaced("world", "Hello", 5) == " world")
        precondition(spaced("word", "HelloWorld", 5) == "word")
        precondition(spaced("Next", "Done.", 5) == " Next")
        precondition(spaced("world", "Hello ", 6) == "world")
        precondition(spaced("world", "Hello\n", 6) == "world")
        precondition(spaced(" world", "Hello", 5) == " world")
        precondition(spaced(", yes", "Hello", 5) == ", yes")
        precondition(spaced("word", "(", 1) == "word")
        precondition(spaced("word", "", 0) == "word")
        precondition(spaced("word", nil, 3) == "word")
        precondition(spaced("word", "Hello", 2, 3) == "word")
        precondition(spaced("world", "Hello", 5, 0, false) == "world")
        precondition(spaced("word", "😀", 1) == "word")
        precondition(spaced("word", "😀", 2) == " word")
        precondition(spaced("word", "Hello", 99) == "word")
        _ = NSApplication.shared
        let manager = FileManager.default
        let controller = AppController(environment: .fixture())
        defer { controller.shutdown() }
        controller.cleanupStyle = .tidy
        controller.cleanupChoice = .localModel
        controller.cleanupStyle = .polish
        precondition(controller.cleanupChoice == .localModel && controller.cleanupPolish && !controller.cleanupProfessional,
                     "Polish runs on the Local model")
        controller.cleanupChoice = .customAPI
        controller.cleanupStyle = .strict
        precondition(controller.cleanupChoice == .customAPI && !controller.cleanupPolish && !controller.cleanupProfessional,
                     "Strict remembers the AI provider without using it")
        // Tidy: every edit on, no model level, and the stored route left for the other styles.
        controller.cleanupStyle = .tidy
        precondition(controller.cleanupStyle == .tidy && controller.cleanupChoice == .customAPI && controller.cleanupOptions == CleanupOptions(punctuation: true, spoken: true, tidy: true)
                     && !controller.cleanupOptions.usesRoute, "Tidy turns every edit on, keeps the route and never uses it")
        controller.cleanupStyle = .professional
        precondition(controller.cleanupStyle == .professional && !controller.cleanupTidy && controller.cleanupOptions.anyEnabled, "a model style over Tidy leaves Tidy")
        controller.cleanupStyle = .strict
        // Tidy at dictation start: no cleanup provider is built, so no model loads and an unconfigured Custom Provider does not refuse.
        controller.cleanupStyle = .tidy
        precondition(!controller.cleanupOptions.usesRoute && controller.routePlan(controller.appliedRoutes, cleanupSendsText: controller.cleanupOptions.usesRoute).cleaner == nil, "Tidy builds no cleanup provider")
        // Writing modes still rewrite under Tidy. The cleanup route's provider is built for an enabled rewrite mode (the Local model rewrites
        // presets itself), never for plain Tidy dictation, and a provider that is not set up never refuses the dictation.
        let keptModes = controller.writingModes, keptChoice = controller.cleanupChoice, keptModel = controller.customAPIModel, keptURL = controller.customAPIBaseURL
        controller.cleanupChoice = .customAPI; controller.customAPIBaseURL = "http://localhost:11434/v1"; controller.customAPIModel = "m"; controller.cleanupStyle = .tidy; controller.applySettings()
        precondition(controller.appliedRoutes.cleanup == .customAPI && controller.processing?.settings.options.tidy == true, "Tidy on a Custom Provider route is applied")
        controller.writingModes = []
        precondition(controller.dictationPlan(sendsCleanup: true).cleaner == nil, "plain Tidy dictation builds no cleanup provider")
        controller.writingModes = WritingMode.presets
        precondition(controller.dictationPlan(sendsCleanup: true).cleaner != nil, "an enabled preset inheriting Tidy still gets the provider for its rewrite")
        precondition(controller.dictationPlan(sendsCleanup: false).cleaner == nil, "a voice edit or other language builds none")
        controller.writingModes = WritingMode.presets.map { var m = $0; m.enabled = false; return m }
        precondition(controller.dictationPlan(sendsCleanup: true).cleaner == nil, "disabled presets build none")
        controller.writingModes = WritingMode.presets; controller.customAPIModel = ""; controller.applySettings()
        precondition(controller.routePlan(controller.appliedRoutes, cleanupSendsText: true).refusal != nil, "a Custom Provider with no model is not set up")
        precondition(controller.dictationPlan(sendsCleanup: true).refusal == nil, "a rewrite mode never makes an unset Custom Provider refuse Tidy dictation")
        controller.cleanupChoice = .localModel; controller.applySettings()
        let keptLocal = controller.localSlot.status
        if !controller.localSlot.row.isReady {
            precondition(controller.dictationPlan(sendsCleanup: true).cleaner == nil, "before the Local model is downloaded the presets stay on the engine, as on the removed Local rules route")
        }
        if controller.localSlot.downloader != nil {
            controller.localSlot.status = .ready
            precondition(controller.dictationPlan(sendsCleanup: true).cleaner is LocalModelCleanupProvider, "once ready, the Local model rewrites a preset inheriting Tidy")
            controller.localSlot.status = keptLocal
        }
        controller.customAPIBaseURL = keptURL
        controller.writingModes = keptModes; controller.cleanupChoice = keptChoice; controller.customAPIModel = keptModel; controller.applySettings()
        controller.cleanupStyle = .strict
        controller.dictationLanguages = ["en"]; controller.meetingLanguages = []
        precondition(controller.effectiveMeetingLanguages == ["en"] && controller.meetingSpeechModel == .parakeetEnglish, "unsaved meeting languages follow dictation")
        controller.meetingLanguages = ["en", "hi"]
        precondition(controller.meetingSpeechModel == .whisperTurbo && controller.dictationLanguages == ["en"], "meeting languages pick their own model, apart from dictation")
        controller.meetingsUseCustomProvider = true
        precondition(controller.meetingTranscription == .custom && controller.meetingNotesRoute == .customAPI, "one switch sends meeting transcription and notes to the Custom Provider")
        controller.meetingsUseCustomProvider = false
        precondition(controller.meetingTranscription == .local && controller.meetingNotesRoute != .customAPI, "turning it off returns both to this Mac")
        controller.meetingLanguages = []
        controller.cleanupStyle = .professional
        precondition(controller.cleanupChoice == .customAPI && controller.cleanupProfessional,
                     "Professional restores the chosen provider")

        // The welcome guide: History, Insights, closing mid-dictation, and cleanup previews on the user's own route.
        guard let guideStore = controller.records else { preconditionFailure("the fixture has private storage") }
        func ran<T>(_ work: @escaping () async -> T) -> T {
            var out: T?; Task { @MainActor in out = await work() }
            while out == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return out!
        }
        func insights() throws -> (entries: Int, words: Int, stats: Insights) {
            let all = try guideStore.entries()
            let items = all.map { InsightsItem(recordedAt: $0.recordedAt, rawText: $0.rawText, finalText: $0.finalText, seconds: $0.seconds, app: $0.app) }
            let result = Insights.compute(items, historyOn: controller.appliedHistoryMode == .on, now: Date(), calendar: .current)
            if case .stats(let stats) = result { return (all.count, stats.words, result) }
            return (all.count, 0, result)
        }
        func guideEntry(_ raw: String, _ final: String? = nil) -> HistoryEntry {
            var e = HistoryEntry(id: UUID().uuidString, recordedAt: Date(), rawText: raw, finalText: final ?? raw, insertionStatus: InsertionStatus.savedNotInserted.rawValue)
            e.seconds = 4; return e
        }
        controller.murmurIsFrontmost = { true }
        controller.setupShowing = true
        let listener = ShortcutListener(binding: ShortcutBinding(stored: controller.shortcut), onAction: { action, done in controller.handle(action, done: done) })
        controller.listener = listener
        controller.skipStartGates = true
        controller.captureFake = (start: { try Data([1]).write(to: $0) }, stop: { true })
        controller.session.releaseTail = 0
        var heldDone: (() -> Void)?
        controller.processFake = { _, done in heldDone = done }
        var attemptsBefore = 0, historyBefore = 0
        func baseline() throws { attemptsBefore = controller.insertionAttempts; historyBefore = try guideStore.entries().count }
        func startDictation(guideOpen: Bool, murmurFront: Bool) {
            controller.setupShowing = guideOpen; controller.murmurIsFrontmost = { murmurFront }
            _ = listener.machine.startToggled(); controller.handle(.start, done: {})
            precondition(controller.session.state == .listening && controller.phase == .listening, "a dictation is recording: \(controller.session.state) \(controller.phase) \(controller.message)")
        }
        func finishDictation() {
            _ = listener.machine.finish(); controller.handle(.finish, done: {})
            precondition(controller.session.state == .processing && controller.phase == .processing && heldDone != nil, "the dictation is processing")
        }
        func release() { heldDone?(); heldDone = nil; listener.machine.processingFinished(); precondition(controller.session.state == .idle, "the session is idle again") }
        func closedClean(_ why: String) throws {
            precondition(controller.session.state == .idle && !controller.isBusy, "\(why): recording stopped, not busy (\(controller.phase))")
            precondition(controller.lastDictationText == nil && controller.setupResult == nil && controller.insertionAttempts == attemptsBefore, "\(why): nothing delivered or inserted")
            let now = try guideStore.entries().count
            precondition(now == historyBefore, "\(why): History is unchanged")
        }
        // A real dictation in the guide: complete() itself saves the processed text, and it counts in Insights (History on).
        let spoken = guideEntry("synthetic guide words here")
        let base = try insights()
        startDictation(guideOpen: true, murmurFront: true); finishDictation()
        controller.complete(ProcessingResult(outcome: .insert("Synthetic guide words here."), cleanupPath: .off), entry: spoken, store: guideStore, done: {})
        let afterSpoken = try insights()
        precondition(controller.setupResult?.text == "Synthetic guide words here." && controller.lastDictationText == "Synthetic guide words here.", "the guide shows the dictation")
        let savedFinal = try guideStore.entries().first { $0.id == spoken.id }?.finalText
        precondition(afterSpoken.entries == base.entries + 1 && afterSpoken.words == base.words + 4 && savedFinal == "Synthetic guide words here.",
                     "a real guide dictation is saved to History by complete() and counted in Insights")
        // History off, set on the controller: the same dictation is kept in memory only and Insights counts nothing.
        release()
        controller.appliedHistoryMode = .off; guideStore.persistsTranscripts = false
        startDictation(guideOpen: true, murmurFront: true); finishDictation()
        let offEntry = guideEntry("synthetic memory only words", "Synthetic memory only words.")
        controller.complete(ProcessingResult(outcome: .insert("Synthetic memory only words!"), cleanupPath: .off), entry: offEntry, store: guideStore, done: {})
        precondition(guideStore.sessionOnlyIDs.contains(offEntry.id), "with History off the guide dictation stays in memory")
        let offStats = try insights().stats
        precondition(offStats == .historyOff, "with History off Insights counts nothing")
        release(); controller.setPhase(.ready, "")
        controller.appliedHistoryMode = .on; guideStore.persistsTranscripts = true
        // The sample sentence: the guide's own sample path touches no History, Insights or controller state.
        let beforeSample = try insights()
        controller.setupResult = nil; controller.lastDictationText = nil
        var sampleState = GuideState(); sampleState.takeSample(GuideText.uses[0])
        precondition(sampleState.sample && sampleState.heard && sampleState.text == GuideText.uses[0].samples[0], "the sample fills the guide")
        for style in CleanupStyle.allCases { _ = ran { await controller.guidePreview(sampleState.text, style: style) } }
        let afterSample = try insights()
        precondition(afterSample.entries == beforeSample.entries && afterSample.words == beforeSample.words && controller.setupResult == nil && controller.lastDictationText == nil, "the sample sentence is never saved or counted")
        precondition(GuidePace(text: sampleState.text, seconds: sampleState.seconds, ownWPM: nil).isWin(sample: sampleState.sample) == false, "a sample is never a win")
        // Closing the guide. Every dictation below starts through controller.handle(.start), so who owns it is decided by the real start code:
        // a guide dictation starts while the guide is open and Murmur is frontmost; a shortcut dictation into another app does not.
        controller.setupResult = nil; controller.lastDictationText = nil
        // 1. A guide dictation, recording, closed: canceled; nothing inserted or kept.
        try baseline()
        startDictation(guideOpen: true, murmurFront: true)
        precondition(controller.guideOwnsDictation, "a dictation started in the guide is the guide's")
        controller.abandonSetupDictation()
        try closedClean("closing a guide dictation while recording")
        // 2. A shortcut dictation into another app while the guide is open (the page 4 wait): closing leaves it recording, then it completes,
        //    inserts and is saved as normal.
        startDictation(guideOpen: true, murmurFront: false)
        precondition(!controller.guideOwnsDictation, "a shortcut dictation into another app is not the guide's")
        // A start that finds the session busy (even with Murmur frontmost) must not hand the running dictation to the guide.
        controller.murmurIsFrontmost = { true }; controller.handle(.start, done: {}); controller.murmurIsFrontmost = { false }
        precondition(!controller.guideOwnsDictation && controller.session.state == .listening, "a start while recording keeps the dictation's owner")
        controller.abandonSetupDictation()
        precondition(controller.session.state == .listening, "closing the guide leaves a shortcut dictation recording")
        finishDictation()
        controller.abandonSetupDictation()
        precondition(controller.setupDiscard == nil, "closing the guide does not mark a shortcut dictation for discard")
        let realEntry = guideEntry("synthetic real words here")
        try guideStore.save(realEntry)
        controller.setupShowing = false
        controller.insertionOverride = { _ in InsertionResult(status: .verified, detail: "synthetic", snapshot: nil) }
        controller.complete(ProcessingResult(outcome: .insert("Synthetic real words here."), cleanupPath: .off), entry: realEntry, store: guideStore, done: {})
        let realSaved = try guideStore.entries().first { $0.id == realEntry.id }
        precondition(controller.insertionAttempts == 1 && controller.lastDictationText == "Synthetic real words here." && realSaved?.finalText == "Synthetic real words here.", "a shortcut dictation completes, inserts and is saved after the guide closes")
        precondition(controller.watch == nil && controller.keyTap == nil, "a check never follows the keys typed on this Mac")
        controller.insertionOverride = nil; release(); controller.setPhase(.ready, "")
        controller.setupResult = nil; controller.lastDictationText = nil
        // 3. A guide dictation, processing, closed: complete() and deliver() both stop before any insert, and its entry is deleted.
        for stage in ["deliver", "complete"] {
            startDictation(guideOpen: true, murmurFront: true); finishDictation()
            let closed = guideEntry("synthetic closed mid dictation")
            try guideStore.save(closed)
            try baseline(); historyBefore -= 1
            controller.abandonSetupDictation()
            precondition(controller.setupDiscard == controller.generation, "closing marks that dictation for discard")
            if stage == "deliver" { controller.deliver(closed, store: guideStore, token: controller.generation, done: {}) }
            else { controller.complete(ProcessingResult(outcome: .insert(closed.finalText), cleanupPath: .off), entry: closed, store: guideStore, done: {}) }
            release(); try closedClean("closing a guide dictation while transcribing (\(stage))")
        }
        // 4. The race: a guide dictation closed mid-processing, then a shortcut dictation starts; the discard mark belongs to the first
        //    dictation's generation and must not delete or block the second.
        startDictation(guideOpen: true, murmurFront: true); finishDictation()
        controller.abandonSetupDictation()
        let firstGeneration = controller.setupDiscard
        precondition(firstGeneration != nil, "the guide dictation is marked")
        release()
        startDictation(guideOpen: false, murmurFront: false)
        precondition(!controller.guideOwnsDictation && controller.setupDiscard == nil && controller.generation != firstGeneration, "a new dictation clears the old mark and is not the guide's")
        finishDictation()
        let second = guideEntry("synthetic second dictation words")
        try guideStore.save(second)
        controller.insertionOverride = { _ in InsertionResult(status: .verified, detail: "synthetic", snapshot: nil) }
        let attemptsRace = controller.insertionAttempts
        controller.complete(ProcessingResult(outcome: .insert("Synthetic second dictation words."), cleanupPath: .off), entry: second, store: guideStore, done: {})
        let secondSaved = try guideStore.entries().first { $0.id == second.id }
        precondition(controller.insertionAttempts == attemptsRace + 1 && secondSaved != nil, "the shortcut dictation after a closed guide dictation is inserted and saved")
        controller.insertionOverride = nil; release(); controller.setPhase(.ready, "")
        // 4b. A stale mark (the generation moved on) never discards another dictation's entry.
        startDictation(guideOpen: true, murmurFront: true); finishDictation()
        controller.abandonSetupDictation()
        controller.generation = UUID()
        let survivor = guideEntry("synthetic survivor words")
        try guideStore.save(survivor)
        precondition(!controller.discardIfAbandoned(survivor, store: guideStore), "a mark for an older generation discards nothing")
        let survived = try guideStore.entries().contains { $0.id == survivor.id }
        precondition(survived, "the other dictation's entry is kept")
        release(); controller.setPhase(.ready, ""); controller.setupResult = nil; controller.lastDictationText = nil
        // 6a. The guide's mark clears when its dictation ends or is canceled, so a later dictation is never cancelled by closing the guide.
        startDictation(guideOpen: true, murmurFront: true)
        controller.abandonSetupDictation()
        precondition(controller.guideDictation == nil, "ownership clears when the guide's recording is canceled")
        startDictation(guideOpen: true, murmurFront: true); finishDictation()
        let ended = guideEntry("synthetic ended guide words")
        try guideStore.save(ended)
        controller.complete(ProcessingResult(outcome: .insert(ended.finalText), cleanupPath: .off), entry: ended, store: guideStore, done: {})
        precondition(controller.guideDictation == nil && !controller.guideOwnsDictation, "ownership clears when the guide's dictation ends")
        release()
        controller.setPhase(.processing, "a later dictation, for example a History retry")
        controller.abandonSetupDictation()
        precondition(controller.setupDiscard == nil, "closing the guide never touches a later dictation")
        controller.setPhase(.ready, ""); controller.setupResult = nil; controller.lastDictationText = nil
        // 6b. Try Again or Start cannot stop a shortcut recording, and cannot take over a busy session.
        startDictation(guideOpen: true, murmurFront: false)
        controller.toggleSetupDictation()
        precondition(controller.session.state == .listening, "the guide's button cannot stop a shortcut recording")
        finishDictation()
        let busyGeneration = controller.generation
        controller.toggleSetupDictation()
        precondition(controller.session.state == .processing && controller.generation == busyGeneration && !controller.guideOwnsDictation, "the guide's button cannot start or take over while busy")
        release(); controller.setPhase(.ready, "")
        // 6c. A shortcut dictation is never diverted into the guide, even when Murmur is frontmost as it completes.
        startDictation(guideOpen: true, murmurFront: false); finishDictation()
        controller.murmurIsFrontmost = { true }
        let diverted = guideEntry("synthetic shortcut words")
        try guideStore.save(diverted)
        controller.insertionOverride = { _ in InsertionResult(status: .verified, detail: "synthetic", snapshot: nil) }
        let attemptsDiverted = controller.insertionAttempts
        controller.complete(ProcessingResult(outcome: .insert("Synthetic shortcut words."), cleanupPath: .off), entry: diverted, store: guideStore, done: {})
        precondition(controller.setupResult == nil && controller.insertionAttempts == attemptsDiverted + 1 && controller.lastDictationText == "Synthetic shortcut words.", "a shortcut dictation is inserted, not shown in the guide")
        controller.insertionOverride = nil; release(); controller.setPhase(.ready, ""); controller.setupResult = nil; controller.lastDictationText = nil
        // 5. The provider-active branch: a cloud cleanup in flight when the guide closes is canceled and its saved transcript deleted.
        startDictation(guideOpen: true, murmurFront: true); finishDictation()
        let inFlight = guideEntry("synthetic cloud words")
        try guideStore.save(inFlight)
        try baseline(); historyBefore -= 1
        controller.recoveryEntryID = inFlight.id; controller.requestStage = .cleanup; controller.requestDone = {}
        controller.providerRequest.start({ try? await Task.sleep(nanoseconds: 5_000_000_000); return 0 }, deliver: { _ in })
        controller.abandonSetupDictation()
        precondition(!controller.providerRequest.isActive && controller.setupDiscard == nil, "closing cancels the provider request")
        release(); try closedClean("closing during a cloud request")
        controller.captureFake = nil; controller.processFake = nil; controller.skipStartGates = false; controller.listener = nil
        controller.setPhase(.ready, ""); controller.setupShowing = false; controller.murmurIsFrontmost = { true }
        // The user's own cleanup route: local rules offer two styles until the model is ready; a Custom Provider never previews
        // without a configured provider, so the sentence goes nowhere.
        controller.cleanupChoice = .localModel
        precondition(controller.guideStyles == [.tidy] && !controller.localSlot.row.isReady, "without model-based cleanup the guide offers Tidy")
        precondition(ran { await controller.guidePreview("um hello there", style: .polish) } == nil, "the local model styles need the local model")
        let tidyPreview = ran { await controller.guidePreview("um hello there", style: .tidy) }
        precondition(tidyPreview != nil && tidyPreview?.lowercased().contains("um") == false, "Tidy previews the rule-cleaned sentence without a model")
        // Each use's stored Tidy sample is what Tidy's rules really write.
        for use in GuideText.uses {
            precondition(ProcessingCoordinator.localRules(use.samples[0], terms: [], options: CleanupStyle.tidy.options).text == use.samples[1], "the stored Tidy sample is the rules' output: \(use.key)")
        }
        // The rules drop the commas around a filler inside a sentence, so the notes sample keeps its filler at the start.
        precondition(GuideText.use("notes").samples[1] == "Idea, what if the onboarding just asks two questions, no wait, one question first?", "the Tidy notes sample keeps its commas and the spoken correction, which Natural resolves")
        // Without English dictation nothing is cleaned: Tidy is the only offer and previews the words as spoken.
        let keptLanguages = controller.dictationLanguages
        controller.dictationLanguages = ["hi"]
        precondition(controller.guideStyles == [.tidy] && ran { await controller.guidePreview("um hello there", style: .tidy) } == "um hello there", "other languages preview Tidy as spoken")
        controller.dictationLanguages = keptLanguages
        controller.cleanupStyle = .strict
        controller.applyGuideStyle(.tidy)
        precondition(controller.cleanupStyle == .tidy && controller.cleanupOptions == CleanupStyle.tidy.options, "the guide's Tidy sets Tidy with every edit on")
        controller.cleanupChoice = .localModel
        precondition(!controller.cleanupModelUsable || controller.guideStyles == [.tidy], "the local model route offers Tidy until its model is ready")
        // Local model route with its model ready offers all three styles (where the build has the manifest); Apple is not a cleanup route on Mac,
        // and a configured Custom Provider cannot be previewed here without sending text over the network, so no seam is used for it.
        if controller.localSlot.downloader != nil {
            controller.cleanupChoice = .localModel
            let keptStatus = controller.localSlot.status
            controller.localSlot.status = .ready
            precondition(controller.guideStyles == CleanupStyle.allCases && controller.guideBytes(speechPending: false, cleanupPending: false) == nil, "the local model route offers all four styles once ready, with nothing left to download")
            controller.localSlot.status = keptStatus
        }
        controller.cleanupChoice = .customAPI
        precondition(!controller.cleanupModelUsable, "no local cleanup model download on a Custom Provider route")
        precondition(controller.guideStyles == CleanupStyle.allCases, "a Custom Provider offers its own styles")
        precondition(ran { await controller.guidePreview("um hello there", style: .polish) } == nil, "an unconfigured Custom Provider produces no preview and sends nothing")
        // The size line: the manifests' real sizes, only for what this route will download.
        controller.cleanupChoice = .localModel
        let speechSize = controller.requiredSpeechSlot.downloader?.downloadSize, cleanupSize = controller.localSlot.downloader?.downloadSize
        if controller.transcriptionRoute == .local, let speechSize, !controller.requiredSpeechSlot.row.isReady {
            precondition(controller.guideDownloadBytes == speechSize + (controller.cleanupModelUsable && !controller.localSlot.row.isReady ? cleanupSize ?? 0 : 0), "the size line adds the speech and cleanup manifests")
        }
        controller.cleanupChoice = .customAPI
        precondition(controller.guideDownloadBytes == (controller.transcriptionRoute == .local && !controller.requiredSpeechSlot.row.isReady ? speechSize : nil), "no cleanup bytes on a Custom Provider route")
        controller.cleanupChoice = .localModel

        guard let storage = controller.dataDirectory else { preconditionFailure("Preview storage missing") }
        let retry = try RetryAudio(directory: storage.appendingPathComponent("retry-audio"))
        let recovery = try retry.create()
        try Data([1, 2, 3]).write(to: recovery)
        let entry = HistoryEntry(id: UUID().uuidString, recordedAt: Date(), rawText: "retained", finalText: "retained", insertionStatus: InsertionStatus.savedNotInserted.rawValue)
        controller.history = [entry]; controller.recoveryEntryID = entry.id
        controller.lastDictationText = entry.finalText
        for status in [InsertionResult.Status.verified, .unverified] {
            controller.setPhase(.processing, "Processing synthetic dictation")
            controller.showInsertionResult(InsertionResult(status: status, detail: "synthetic", snapshot: nil), entryID: entry.id, text: entry.finalText)
            precondition(controller.pasteFailure == nil, "a posted paste shows no card")
            precondition(controller.phase == .ready && !controller.hasStatusToShow, "posted pastes finish quietly regardless of read-back")
            precondition(controller.lastDictationText == entry.finalText, "paste-last remains available after delivery")
            let posted = entry.with(finalText: entry.finalText, status: InsertionStatus(status))
            precondition(posted.statusLabel == nil && posted.statusNote == nil && !posted.needsAttention, "unreadable fields do not trigger the attention filter")
        }
        controller.showInsertionResult(InsertionResult(status: .failed, detail: "synthetic", snapshot: nil), entryID: entry.id, text: entry.finalText)
        precondition(controller.phase == .error && controller.message.contains("⌃⌘V") && controller.lastDictationText == entry.finalText)
        precondition(controller.pasteFailure == AppController.PasteFailure(entryID: entry.id, text: entry.finalText), "a failed paste shows the text card")
        precondition(controller.pasteFailure?.title == "Couldn’t paste here", "a failed paste (app quit, focus moved, secure field, Secure Input) is titled as a failure")
        // macOS 27.3 per-app Accessibility: an app the user has not allowed refuses the paste; the card names it and offers Allow.
        let blocked = AccessibilityBlockedApp(bundleID: "com.example.Editor", name: "Editor")
        var refused = InsertionResult(status: .failed, detail: "Accessibility is not allowed for com.example.Editor; no paste attempted", snapshot: nil)
        refused.blockedApp = blocked
        controller.showInsertionResult(refused, entryID: entry.id, text: entry.finalText)
        precondition(controller.phase == .error && controller.message == AppController.blockedAppMessage(blocked) && controller.message.contains("Privacy & Security → Accessibility"))
        precondition(controller.pasteFailure == AppController.PasteFailure(entryID: entry.id, text: entry.finalText, title: "Not allowed in Editor") && controller.blockedApp == blocked && blocked.actionTitle == "Allow", "a refused app gets the text card with Allow")
        controller.requestAccessibility(for: blocked) // the check environment never prompts
        controller.showInsertionResult(InsertionResult(status: .failed, detail: "synthetic", snapshot: nil), entryID: entry.id, text: entry.finalText)
        precondition(controller.pasteFailure != nil && controller.blockedApp == nil, "other failures offer no Allow")
        // An app without a bundle ID cannot be allowed by itself: the same card says so and points to System Settings.
        let noID = accessibilityBlocked(bundleID: nil, name: "Tool", allowed: false)!
        precondition(noID == AccessibilityBlockedApp(bundleID: nil, name: "Tool") && accessibilityBlocked(bundleID: "", name: "Tool", allowed: false) == noID, "an app without a bundle ID is still named as refused")
        precondition(accessibilityBlocked(bundleID: nil, name: nil, allowed: false)?.name == "this app" && accessibilityBlocked(bundleID: "com.example.Editor", name: "Editor", allowed: true) == nil)
        refused.blockedApp = noID
        controller.showInsertionResult(refused, entryID: entry.id, text: entry.finalText)
        precondition(controller.pasteFailure?.title == "Not allowed in Tool" && controller.blockedApp == noID && noID.actionTitle == "Open Settings", "an app without a bundle ID gets the card with Open Settings")
        precondition(controller.message.contains("cannot allow Tool by itself") && controller.message.contains("allow all apps in System Settings") && !controller.message.contains("choose Allow"))
        controller.requestAccessibility(for: noID)
        // Some apps allowed: the report says so, and Home's Start Dictation is on once the shortcut runs. Setup still asks for all apps.
        let keptListener = controller.listener
        for (access, listening, starts) in [(AccessibilityAccess.allowed, false, true), (.someApps, true, true), (.someApps, false, false), (.needed, true, false)] {
            controller.accessibilityOverride = (access, nil)
            controller.listener = listening ? ShortcutListener(binding: .rightOption) { _, _ in } : nil
            precondition(controller.accessibilityStartsDictation == starts, "Start Dictation with \(access.rawValue), shortcut running: \(listening)")
            precondition(controller.accessibilityAuthorized == (access == .allowed) && controller.diagnostics().accessibility == access.rawValue)
            controller.refreshPermissions()
            precondition(controller.permissionsSummary.contains("Accessibility: \(access.rawValue) ·"), "Settings and the report use the same words")
        }
        controller.listener = keptListener
        // Voice edit in an app that is not allowed names the app and offers the way out; the dictation key still dictates there.
        let keptRoutes = controller.appliedRoutes, keptTrigger = controller.voiceEditShortcut
        controller.appliedRoutes.cleanup = .customAPI; controller.appliedRoutes.customAPIBaseURL = "http://localhost:11434/v1"; controller.appliedRoutes.customAPIModel = "m"
        controller.voiceEditShortcut = EditTrigger.sameKey
        for app in [blocked, noID] {
            controller.setPhase(.ready, controller.idleMessage)
            controller.accessibilityOverride = (.someApps, app)
            controller.voiceEditPassedThrough()
            precondition(controller.phase == .error && controller.message == AppController.voiceEditBlockedMessage(app) && controller.blockedApp == app && controller.pasteFailure == nil, "voice edit names the app: \(controller.message)")
            precondition(controller.message.components(separatedBy: ". ")[0].hasSuffix(app.name) && controller.message.contains("Privacy & Security → Accessibility"), "the bubble's one sentence says why")
            precondition(controller.voiceEditForDictationKey() == nil, "the dictation key dictates in an app that is not allowed")
        }
        controller.showInsertionResult(refused, entryID: entry.id, text: entry.finalText)
        controller.voiceEditPassedThrough()
        precondition(controller.pasteFailure?.text == entry.finalText, "a card still holding text to copy stays")
        controller.setPhase(.ready, controller.idleMessage)
        controller.modeRecovery = AppController.ModeRecovery(entryID: "check", raw: "", inserted: "", changes: 1, anchor: nil)
        controller.voiceEditPassedThrough()
        precondition(controller.phase == .ready && controller.modeRecovery != nil, "the card that offers the raw words stays")
        controller.modeRecovery = nil
        controller.undo.hold(AppController.Canceled(session: DictationSession(), samples: [0]))
        controller.voiceEditPassedThrough()
        precondition(controller.undo.isOpen && controller.phase == .ready, "Undo for a canceled recording stays")
        controller.undo.discard()
        controller.appliedRoutes.customAPIModel = ""
        controller.voiceEditPassedThrough()
        precondition(controller.blockedApp == nil && controller.phase == .ready, "without an engine the key stays the app's own")
        controller.appliedRoutes.customAPIModel = "m"
        controller.accessibilityOverride = (.someApps, nil)
        controller.voiceEditPassedThrough()
        precondition(controller.phase == .ready && controller.blockedApp == nil, "in an allowed app a key without a selection stays the app's own")
        controller.accessibilityOverride = nil; controller.appliedRoutes = keptRoutes; controller.voiceEditShortcut = keptTrigger
        controller.setPhase(.error, "Another failure")
        precondition(controller.pasteFailure == nil, "any later status replaces the card")
        // Paths where Murmur deliberately did not paste also show the card.
        controller.showNotPasted(.insertionOff, saved: "Saved.", entryID: entry.id, text: entry.finalText)
        precondition(controller.phase == .saved && controller.message.contains("⌃⌘V") && controller.pasteFailure == AppController.PasteFailure(entryID: entry.id, text: entry.finalText, title: "Saved, not pasted"), "insertion off: Saved, with the card")
        controller.showNotPasted(.unsaved, saved: "Saved.", entryID: entry.id, text: entry.finalText)
        precondition(controller.phase == .error && controller.pasteFailure?.text == entry.finalText && controller.message.contains("nothing was pasted"), "text that could not be saved first: not pasted, with the card")
        controller.showInsertionResult(InsertionResult(status: .unverified, detail: "clipboard paste into an unreadable field", snapshot: nil), entryID: entry.id, text: entry.finalText)
        precondition(controller.pasteFailure == nil && controller.phase == .ready, "an unconfirmed paste (Electron, no readable field) stays quiet")
        controller.setupResult = AppController.SetupResult(text: entry.finalText, raw: entry.finalText, seconds: 4)
        controller.deleteEntry(entry)
        precondition(controller.lastDictationText == entry.finalText && controller.recoveryEntryID == entry.id, "failed deletion preserves recovery")
        let historyStore = try HistoryStore(directory: storage.appendingPathComponent("history"))
        try historyStore.save(entry)
        controller.deleteEntry(entry)
        precondition(controller.lastDictationText == nil && controller.setupResult == nil && controller.recoveryEntryID == nil, "deleting the transcript clears recovery buffers")
        controller.history = [entry]; controller.recoveryEntryID = entry.id
        controller.shortcut = "fn"; controller.phase = .error
        controller.dismissStatus()
        precondition(controller.phase == .ready && !controller.message.contains("Right Option"))
        precondition(controller.history.first?.id == entry.id && controller.recoveryEntryID == entry.id)
        precondition(controller.hasRecoveryAudio && manager.fileExists(atPath: recovery.path))
        controller.phase = .processing; controller.message = "busy"
        controller.dismissStatus()
        precondition(controller.phase == .processing && controller.message == "busy")
        precondition(controller.history.first?.id == entry.id && manager.fileExists(atPath: recovery.path))
        // Any folder change (Use Default, a finished download) is applied and saved, not only Choose Folder.
        controller.phase = .ready
        controller.modelDirectory = "/tmp/murmur-check-folder-\(UUID().uuidString)"
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        precondition(UserDefaults.standard.string(forKey: "modelDirectory") == controller.modelDirectory, "a model folder change is saved without an Apply button")
        UserDefaults.standard.removeObject(forKey: "modelDirectory")
        // "No speech" clears itself after 2 s; a status that replaced it in the meantime stays.
        controller.phase = .ready
        controller.setPhase(.error, "No speech was detected. Check your microphone and try again.", quick: true)
        RunLoop.main.run(until: Date().addingTimeInterval(2.3))
        precondition(controller.phase == .ready, "no-speech popup dismisses itself")
        controller.setPhase(.error, "No speech was detected. Check your microphone and try again.", quick: true)
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        controller.setPhase(.error, "Transcription failed. Audio is saved for retry for up to \(RetryWindow.text).")
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        precondition(controller.phase == .error && controller.message.hasPrefix("Transcription failed"), "a newer error is not dismissed")
        controller.history = [entry]; controller.recoveryEntryID = entry.id
        controller.setPhase(.saved, "Saved in History. Press ⌃⌘V to paste it where your cursor is.")
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        precondition(controller.phase == .saved, "saved notice stays visible before five seconds")
        RunLoop.main.run(until: Date().addingTimeInterval(2.8))
        precondition(controller.phase == .ready, "saved notice dismisses after five seconds")
        precondition(controller.history.first?.id == entry.id && manager.fileExists(atPath: recovery.path), "automatic dismissal preserves recovery")
        controller.setPhase(.saved, "Older saved notice")
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        controller.setPhase(.saved, "Newer saved notice")
        RunLoop.main.run(until: Date().addingTimeInterval(2.8))
        precondition(controller.phase == .saved && controller.message == "Newer saved notice", "an old timer cannot dismiss a newer saved notice")
        controller.setPhase(.saved, "Inserted.")
        RunLoop.main.run(until: Date().addingTimeInterval(5.3))
        precondition(!controller.hasStatusToShow, "inserted notice dismisses after five seconds")
        controller.setPhase(.error, "Transcription failed. Audio is saved for retry for up to \(RetryWindow.text).")
        RunLoop.main.run(until: Date().addingTimeInterval(5.3))
        precondition(controller.phase == .error, "an error stays readable past five seconds")
        RunLoop.main.run(until: Date().addingTimeInterval(3))
        precondition(!controller.hasStatusToShow, "an error notice dismisses after eight seconds")
        controller.phase = .saved
        // The check binary has no bundled artifact-pins.json: the model row offers nothing and refuses quietly, without an alert.
        precondition(controller.modelSlot.row.actions.isEmpty && !controller.usesCustomModelFolder)
        controller.downloadModel()
        precondition(controller.modelSlot.message == ModelDownloadError.invalidManifest.userMessage && controller.phase == .saved)
        // Routes and keys: nothing to cancel while idle; preview keeps keys in memory and publishes only presence.
        precondition(!controller.canCancelRequest)
        controller.cancelProviderRequest()
        precondition(controller.phase == .saved)
        controller.customAPIBaseURL = "http://localhost:11434/v1"
        precondition(!controller.saveKey(.customCleanup, "sk bad 99") && controller.keyMessages[.customCleanup] == KeyText.invalid && !controller.savedKeys.contains(.customCleanup))
        precondition(controller.saveKey(.customCleanup, "test-key-123") && controller.savedKeys.contains(.customCleanup) && controller.keyMessages[.customCleanup] == KeyText.saved)
        controller.removeKey(.customCleanup)
        precondition(!controller.savedKeys.contains(.customCleanup))
        controller.customTranscriptionAPIBaseURL = "https://first.example/v1"
        precondition(controller.saveKey(.customTranscription, "synthetic-transcription-key") && !controller.customAPIKeyNeedsConfirmation(.customTranscription))
        controller.customTranscriptionAPIBaseURL = "https://second.example/v1"
        precondition(controller.customAPIKeyNeedsConfirmation(.customTranscription), "changed transcription destination needs its own confirmation")
        controller.validateKey(.customTranscription)
        precondition(controller.keyMessages[.customTranscription] == CredentialError.destinationMismatch.description, "transcription validation refuses an unconfirmed destination without HTTP")
        controller.customAPIBaseURL = "https://cleanup.example/v1"
        precondition(controller.saveKey(.customCleanup, "synthetic-cleanup-key") && !controller.customAPIKeyNeedsConfirmation(.customCleanup))
        controller.removeKey(.customTranscription)
        precondition(controller.savedKeys.contains(.customCleanup) && !controller.savedKeys.contains(.customTranscription), "removing transcription key keeps cleanup key")
        controller.removeKey(.customCleanup)
        // The learning lexicon is the shipped word list; a check runs outside the bundle, so point it at the file.
        EnglishLexicon.location = URL(fileURLWithPath: "windows/shared/lexicon/english-scowl-60.txt.gz")
        EnglishLexicon.namesLocation = URL(fileURLWithPath: "windows/shared/lexicon/english-names-60.txt.gz")
        precondition(isCommonEnglishWord("lunch") && isCommonEnglishWord("launch") && !isCommonEnglishWord("akmeq"))
        // With the real lexicon: one History edit learns the replacement, the notice's Undo
        // removes and tombstones it, and an ordinary-word swap is never learned.
        let edited = HistoryEntry(id: UUID().uuidString, recordedAt: Date(), rawText: "Ask Acme today", finalText: "Ask Acme today", insertionStatus: InsertionStatus.savedNotInserted.rawValue)
        controller.history = [edited]
        precondition(controller.editEntryText(edited, to: "Ask Akme today"), "history edit saves")
        guard let akme = controller.dictionaryEntries.first(where: { $0.source == .learned && $0.preferred == "Akme" }) else { preconditionFailure("one history edit learns") }
        precondition(akme.variants == ["Acme"], "one history edit adds the misheard form")
        controller.undoLearned(akme.id)
        precondition(!controller.dictionaryEntries.contains { $0.source == .learned } && controller.blockedWords == [.spelling("akme")], "notice Undo removes and tombstones")
        let lunch = HistoryEntry(id: UUID().uuidString, recordedAt: Date(), rawText: "Go to lunch", finalText: "Go to lunch", insertionStatus: InsertionStatus.savedNotInserted.rawValue)
        controller.history = [lunch]
        precondition(controller.editEntryText(lunch, to: "Go to launch") && !controller.dictionaryEntries.contains { $0.source == .learned }, "ordinary-word swap not learned")
        controller.history = []
        let keptRoute = controller.transcriptionRoute
        controller.transcriptionRoute = .custom
        precondition(controller.speechModelSatisfied, "a custom transcription route needs no local speech model")
        controller.transcriptionRoute = keptRoute
        controller.lastDictationText = "held synthetic text"; controller.setupResult = AppController.SetupResult(text: "setup synthetic text", raw: "setup synthetic raw", seconds: 3)
        let chunk = storage.appendingPathComponent("chunks/abandoned.wav")
        try Data([4, 5, 6]).write(to: chunk)
        let dismissedKey = Prefs.dismissedSuggestions.key, keptDismissed = UserDefaults.standard.object(forKey: dismissedKey)
        UserDefaults.standard[Prefs.dismissedSuggestions] = ["synthetic"]
        let leftoverKeys = [ProfessionalHint.stateKey, CallDetectionSettings.neverKey, MeetingConsent.key, MeetingConsent.customKey, MeetingConsent.audioKey], keptLeftovers = leftoverKeys.map { UserDefaults.standard.object(forKey: $0) }
        leftoverKeys.forEach { UserDefaults.standard.set("synthetic", forKey: $0) }
        CallDetectionSettings.addNever("synthetic.app", .standard); controller.callOffers.reloadNever()
        precondition(controller.callOffers.never.contains("synthetic.app"), "the never list is loaded")
        controller.phase = .processing
        controller.deleteConfirmedData()
        precondition(UserDefaults.standard[Prefs.dismissedSuggestions] == ["synthetic"], "busy wipe keeps dismissed suggestions")
        precondition(controller.lastDictationText != nil && controller.setupResult != nil && manager.fileExists(atPath: recovery.path), "busy wipe refuses")
        controller.phase = .ready
        controller.deleteConfirmedData()
        precondition(controller.lastDictationText == nil && controller.setupResult == nil, "wipe clears paste and setup buffers")
        precondition(UserDefaults.standard.object(forKey: dismissedKey) == nil, "wipe removes the words of dismissed dictionary suggestions")
        if let keptDismissed { UserDefaults.standard.set(keptDismissed, forKey: dismissedKey) }
        precondition(leftoverKeys.allSatisfy { UserDefaults.standard.object(forKey: $0) == nil }, "wipe removes the Professional hint state, the never-detect-calls list and the meeting consent")
        precondition(controller.callOffers.never.isEmpty && MeetingConsent.needed(.standard, custom: true), "wipe refreshes the shown never list and asks meeting consent again")
        for (key, kept) in zip(leftoverKeys, keptLeftovers) { if let kept { UserDefaults.standard.set(kept, forKey: key) } }
        // DataBackup spells the consent keys as literals; this ties them to MeetingConsent.
        let restoreSuite = "murmur-check-restore-\(UUID())", restored = UserDefaults(suiteName: restoreSuite)!
        defer { restored.removePersistentDomain(forName: restoreSuite) }
        let consents = [MeetingConsent.key: MeetingConsent.version, MeetingConsent.customKey: MeetingConsent.version, MeetingConsent.audioKey: MeetingConsent.version]
        restored.setPersistentDomain(DataBackup.merged(backup: consents.merging([Prefs.keepMeetingAudio.key: 1]) { mine, _ in mine }, current: [:]), forName: restoreSuite)
        precondition(restored[Prefs.keepMeetingAudio] && MeetingConsent.needed(restored), "a restored backup brings no meeting consent")
        restored.setPersistentDomain(DataBackup.merged(backup: [Prefs.keepMeetingAudio.key: true], current: consents), forName: restoreSuite)
        precondition(!MeetingConsent.needed(restored, custom: true) && MeetingConsent.needed(restored, keepsAudio: true), "after a restore only kept meeting audio is asked again")
        let invalidRetentionSuite = "murmur-check-retention-\(UUID())"
        let invalidRetention = UserDefaults(suiteName: invalidRetentionSuite)!
        defer { invalidRetention.removePersistentDomain(forName: invalidRetentionSuite) }
        invalidRetention.set("invalid", forKey: Prefs.retention.key)
        precondition(invalidRetention[Prefs.retention] == .thirtyDays, "an unknown stored retention reads as 30 days")
        // Voice edit shortcut: same-key default, Off and a separate shortcut persist; an unknown stored value keeps the default.
        let voiceEditSuite = "murmur-check-voice-edit-\(UUID())"
        let voiceEditDefaults = UserDefaults(suiteName: voiceEditSuite)!
        defer { voiceEditDefaults.removePersistentDomain(forName: voiceEditSuite) }
        let keptVoiceEdit = controller.voiceEditShortcut
        defer { controller.voiceEditShortcut = keptVoiceEdit }
        precondition(voiceEditDefaults[Prefs.voiceEditShortcut] == EditTrigger.sameKey, "voice edit defaults to the dictation key when text is selected")
        controller.voiceEditShortcut = EditTrigger.off
        controller.saveSettings(to: voiceEditDefaults)
        precondition(voiceEditDefaults[Prefs.voiceEditShortcut] == EditTrigger.off, "Off persists")
        controller.voiceEditShortcut = EditTrigger.sameKey
        controller.loadSettings(from: voiceEditDefaults)
        precondition(controller.voiceEditShortcut == EditTrigger.off && !controller.voiceEditEnabled && !controller.voiceEditTipAvailable, "Off reloads, turns voice edit off and keeps the tip hidden")
        precondition(controller.voiceEditConflict(keyCode: Int64(kVK_ANSI_E), modifiers: .maskControl) == nil, "with Off, no key conflicts with voice edit")
        precondition(TipPresenter.voiceEditHow(controller).isEmpty, "with Off, the tip advertises nothing")
        let separateEdit = CustomShortcut(keyCode: Int64(kVK_ANSI_E), modifiers: .maskControl, key: "E")
        controller.voiceEditShortcut = separateEdit.stored
        controller.saveSettings(to: voiceEditDefaults)
        precondition(voiceEditDefaults[Prefs.voiceEditShortcut] == separateEdit.stored, "a separate shortcut persists")
        controller.voiceEditShortcut = EditTrigger.sameKey
        controller.loadSettings(from: voiceEditDefaults)
        precondition(controller.voiceEditShortcut == separateEdit.stored && controller.voiceEditEnabled, "a separate shortcut reloads with voice edit on")
        precondition(controller.voiceEditConflict(keyCode: Int64(kVK_ANSI_E), modifiers: .maskControl) != nil, "the dictation shortcut cannot reuse the separate voice edit shortcut")
        precondition(controller.voiceEditConflict(keyCode: Int64(kVK_ANSI_R), modifiers: .maskControl) == nil, "another key is no conflict")
        precondition(TipPresenter.voiceEditHow(controller).contains(separateEdit.label), "the separate-shortcut tip names the recorded key")
        controller.voiceEditShortcut = EditTrigger.sameKey
        precondition(controller.voiceEditEnabled && TipPresenter.voiceEditHow(controller).contains(controller.shortcutName), "the same-key tip names the dictation key")
        voiceEditDefaults.set("old-or-unknown", forKey: Prefs.voiceEditShortcut.key)
        controller.loadSettings(from: voiceEditDefaults)
        precondition(controller.voiceEditShortcut == "old-or-unknown" && controller.voiceEditEnabled && TipPresenter.voiceEditHow(controller).contains(controller.shortcutName), "an unknown stored value falls back to the default")
        controller.voiceEditShortcut = keptVoiceEdit
        // Migration: saved cleanup switches become a style, and the switches themselves are ignored from then on.
        func migrated(_ stored: [CleanupOptions.Flag: Bool], route: CleanupChoice = .localModel) -> (CleanupStyle, CleanupOptions) {
            let suite = "murmur-check-migrate-\(UUID())", defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            for (flag, value) in stored { defaults.set(value, forKey: flag.setting.key) }
            controller.loadSettings(from: defaults); controller.cleanupChoice = route
            let style = controller.cleanupStyle, options = controller.cleanupOptions
            // A coordinator loading the same defaults agrees.
            precondition(ProcessingSettings.load(from: defaults).options == options, "processing loads the same migrated options")
            return (style, options)
        }
        let allOff = Dictionary(uniqueKeysWithValues: CleanupOptions.Flag.toggles.map { ($0, false) })
        precondition(migrated(allOff) == (.tidy, CleanupStyle.tidy.options), "every switch off (the old Faithful) becomes Tidy")
        precondition(migrated(allOff.merging([.polish: true, .professional: true]) { $1 }) == (.tidy, CleanupStyle.tidy.options), "every switch off becomes Tidy even with a stored model level")
        precondition(CleanupPipeline.process(raw: "Um, call acme, no, I mean Bob.", options: CleanupStyle.tidy.options, cleaner: RuleCleaner()) != .unchanged("Um, call acme, no, I mean Bob."), "migrated Tidy runs the rules")
        precondition(migrated([:]) == (.strict, CleanupStyle.strict.options), "defaults stay Natural")
        precondition(migrated([.fillers: false, .punctuation: false]) == (.strict, CleanupStyle.strict.options), "Natural with some switches off stays Natural, every edit on")
        precondition(migrated([.polish: true, .lists: false, .spoken: false]) == (.polish, CleanupStyle.polish.options), "Polish stays Polish, every edit on")
        precondition(migrated([.polish: true, .professional: true, .corrections: false]) == (.professional, CleanupStyle.professional.options), "Professional stays Professional, every edit on")
        precondition(migrated([.tidy: true, .fillers: false]) == (.tidy, CleanupStyle.tidy.options), "Tidy stays Tidy")
        precondition(migrated([.fillers: false, .corrections: false, .lists: false, .punctuation: false, .spoken: true]) == (.strict, CleanupStyle.strict.options), "one switch on keeps the style")
        // Writing modes with their own switches migrate the same way; "Same as Cleanup" stays nil.
        let modesSuite = "murmur-check-migrate-modes-\(UUID())", modesDefaults = UserDefaults(suiteName: modesSuite)!
        defer { modesDefaults.removePersistentDomain(forName: modesSuite) }
        let oldModes = [WritingMode(name: "faithful", options: .allOff), WritingMode(name: "natural", options: CleanupOptions(fillers: false)),
                        WritingMode(name: "polish", options: CleanupOptions(lists: false, polish: true)), WritingMode(name: "pro", options: CleanupOptions(punctuation: false, professional: true)),
                        WritingMode(name: "inherit")]
        WritingModes.save(oldModes, to: modesDefaults); modesDefaults.set(true, forKey: WritingModes.presetsSeededKey)
        let loaded = WritingModes.load(from: modesDefaults)
        precondition(loaded.map { $0.options.map { CleanupStyle($0) } } == [.tidy, .strict, .polish, .professional, nil], "each mode keeps its style; an all-off mode becomes Tidy")
        precondition(loaded.compactMap(\.options) == [CleanupStyle.tidy, .strict, .polish, .professional].map(\.options), "a mode's stored switches are ignored")
        precondition(CleanupStyle(label: "Faithful") == .tidy && CleanupStyle(label: "Natural") == .strict && CleanupStyle(label: "Tidy") == .tidy && CleanupStyle(label: nil) == nil, "a saved Faithful label (the guide's progress) restores as Tidy")
        precondition(controller.history.isEmpty && !controller.hasRecoveryAudio && !manager.fileExists(atPath: recovery.path), "wipe refreshes empty storage")
        precondition(!manager.fileExists(atPath: chunk.path), "wipe removes abandoned chunk audio")
        controller.pasteLastDictation()
        precondition(controller.lastDictationText == nil, "deleted text cannot be pasted later")
        print("Controller dismissal checks passed (idle recovery, configured shortcut, busy exclusion, history/audio preservation).")
        try warmRunnerChecks()
        try chunkChecks()
        try liveStreamChecks()
    }

    /// Live words with fake helpers: text reaches the app, closing stdin ends a helper,
    /// and one that never reads neither blocks capture nor outlives stop() by more than its watchdog.
    @MainActor static func liveStreamChecks() throws {
        signal(SIGPIPE, SIG_IGN)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func script(_ name: String, _ body: String) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url
        }
        func helpers() -> Int32 {
            let ps = Process(); ps.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); ps.arguments = ["-f", dir.path]
            ps.standardOutput = FileHandle.nullDevice; try? ps.run(); ps.waitUntilExit(); return ps.terminationStatus
        }
        func pump(_ seconds: Double, until: () -> Bool = { false }) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end && !until() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!; buffer.frameLength = 1024
        var text = ""
        let reader = try script("reader", "echo '{\"partial\":\"Synthetic words\"}'\ncat > /dev/null\n")
        guard let stream = LiveStream(helper: reader, folder: dir, sampleRate: 48_000, onText: { text = $0 }) else { preconditionFailure("live helper starts") }
        for _ in 0..<20 { stream.feed(buffer) }
        pump(10) { text == "Synthetic words" }
        precondition(text == "Synthetic words", "the helper's partial text reaches the app")
        stream.stop(); stream.stop()
        pump(8) { helpers() != 0 }
        precondition(helpers() != 0, "closing stdin ends a reading helper")
        let stuck = try script("stuck", "sleep 30\n")
        guard let blocked = LiveStream(helper: stuck, folder: dir, sampleRate: 48_000, onText: { _ in }) else { preconditionFailure("stuck helper starts") }
        let fed = Date()
        for _ in 0..<2_000 { blocked.feed(buffer) }
        precondition(Date().timeIntervalSince(fed) < 3, "feeding a helper that never reads does not block capture")
        blocked.stop()
        pump(10) { helpers() != 0 }
        precondition(helpers() != 0, "a helper that never reads is terminated within the watchdog")
        print("Live words checks passed (text, exit on stdin close, no blocking, watchdog).")
    }

    /// A fake helper speaks the --serve protocol: ready line, one answer per path, "die" exits.
    static func warmRunnerChecks() throws {
        signal(SIGPIPE, SIG_IGN)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("warm-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let helper = dir.appendingPathComponent("helper"), starts = dir.appendingPathComponent("starts")
        try "#!/bin/sh\necho \"start $*\" >> '\(starts.path)'\ncase \"$*\" in *--ctc*) echo '{\"ready\":true,\"vocabulary_error\":true}';; *) echo '{\"ready\":true}';; esac\nwhile read p; do [ \"$p\" = \"$(dirname \"$p\")/die\" ] && exit 1; [ \"$p\" = \"$(dirname \"$p\")/hang\" ] && exec sleep 30; echo \"{\\\"text\\\":\\\"$(basename \"$p\")\\\"}\"; done\n"
            .write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let runner = WarmRunner(), models = dir
        var dictionaryStatus: Bool?
        runner.onDictionaryStatus = { dictionaryStatus = $0 }
        func ask(_ name: String, key: String = "k1", dictionary: [String] = []) -> String? {
            let done = DispatchSemaphore(value: 0); var answer: String?
            runner.transcribe(dir.appendingPathComponent(name), helper: helper, launch: HelperLaunch(models: models, dictionaryArguments: dictionary, key: key)) { line in
                answer = line.flatMap { (try? JSONSerialization.jsonObject(with: $0) as? [String: Any])?["text"] as? String }; done.signal()
            }
            done.wait(); return answer
        }
        func launches() -> Int { ((try? String(contentsOf: starts, encoding: .utf8)) ?? "").split(separator: "\n").count }
        precondition(ask("a.wav") == "a.wav" && ask("b.wav") == "b.wav" && launches() == 1, "warm helper answers repeatedly from one launch")
        precondition(ask("die") == nil, "a helper that dies answers nil so the caller falls back")
        precondition(ask("c.wav") == "c.wav" && launches() == 2, "the next request restarts the helper")
        precondition(ask("d.wav", key: "k2") == "d.wav" && launches() == 3, "a new model fingerprint restarts the helper")
        precondition(dictionaryStatus == nil, "no dictionary status without dictionary arguments")
        precondition(ask("e.wav", key: "k3", dictionary: ["--ctc", "/c", "--vocabulary", "/v"]) == "e.wav" && launches() == 4, "dictionary arguments restart the helper")
        let lastStart = ((try? String(contentsOf: starts, encoding: .utf8)) ?? "").split(separator: "\n").last ?? ""
        precondition(lastStart == "start \(models.path) --serve --ctc /c --vocabulary /v", "helper receives the dictionary arguments")
        precondition(dictionaryStatus == true, "a helper that could not load dictionary support is reported")
        runner.stopNow()
        let stuck = WarmRunner(answerTimeout: 1), asked = Date(), gaveUp = DispatchSemaphore(value: 0); var late: Data?
        stuck.transcribe(dir.appendingPathComponent("hang"), helper: helper, launch: HelperLaunch(models: models, dictionaryArguments: [], key: "k1")) { late = $0; gaveUp.signal() }
        precondition(gaveUp.wait(timeout: .now() + 20) == .success && late == nil && Date().timeIntervalSince(asked) < 15, "a helper that stops answering is given up after the answer timeout")
        stuck.stopNow()
        try helperLaunchChecks(dir)
        print("Warm runner checks passed (one launch, fallback on death or hang, restart, model change).")
    }

    /// HelperLaunch.make: dictionary arguments only with a verified dictionary model and a vocabulary.
    static func helperLaunchChecks(_ dir: URL) throws {
        let models = dir.appendingPathComponent("unified"), ctc = dir.appendingPathComponent("ctc")
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ctc, withIntermediateDirectories: true)
        let weights = Data("weights".utf8), encoder = Data("encoder".utf8)
        try weights.write(to: models.appendingPathComponent("w")); try encoder.write(to: ctc.appendingPathComponent("e"))
        func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
        let manifest = dir.appendingPathComponent("pins.json")
        try JSONSerialization.data(withJSONObject: ["models": [
            ModelFacts.batch.repository: ["revision": String(repeating: "a", count: 40), "files": [["rfilename": "w", "size": weights.count, "lfs": ["sha256": sha(weights)]]], "batch_files": ["w"]],
            ModelFacts.dictionary.repository: ["revision": String(repeating: "b", count: 40), "files": [["rfilename": "e", "size": encoder.count, "lfs": ["sha256": sha(encoder)]]], "batch_files": ["e"]]]]).write(to: manifest)
        let vocabulary = dir.appendingPathComponent("vocabulary.json")
        let plain = HelperLaunch.make(models: models, manifest: manifest, vocabulary: vocabulary, dictionaryModel: ctc)
        precondition(plain?.dictionaryArguments == [], "no vocabulary file: no dictionary arguments")
        try Data(#"{"terms":[{"text":"Kubernetes"}]}"#.utf8).write(to: vocabulary)
        let boosted = HelperLaunch.make(models: models, manifest: manifest, vocabulary: vocabulary, dictionaryModel: ctc)
        precondition(boosted?.dictionaryArguments == ["--ctc", ctc.path, "--vocabulary", vocabulary.path] && boosted?.key != plain?.key, "verified model and vocabulary: dictionary arguments and a new key")
        try Data(#"{"terms":[{"text":"Kubectl"}]}"#.utf8).write(to: vocabulary)
        precondition(HelperLaunch.make(models: models, manifest: manifest, vocabulary: vocabulary, dictionaryModel: ctc)?.key != boosted?.key, "a dictionary edit changes the key")
        try Data("tampered".utf8).write(to: ctc.appendingPathComponent("e"))
        precondition(HelperLaunch.make(models: models, manifest: manifest, vocabulary: vocabulary, dictionaryModel: ctc)?.dictionaryArguments == [], "an unverified dictionary model is not used, and transcription still runs")
        print("Helper launch checks passed (dictionary arguments only when verified, key follows the dictionary).")
    }

    /// Cut picker, join rule, ⌃⌘C match and ChunkJob, without audio hardware or the model.
    static func chunkChecks() throws {
        // 100 buffers of 0.1 s at rate 10 (1 frame each): loud except a quiet stretch at 13–14 s.
        let rate = 10.0
        var buffers = Array(repeating: (1, 1.0), count: 200)
        for i in 130..<133 { buffers[i] = (1, 0.0) }
        for i in 50..<53 { buffers[i] = (1, 0.0) }   // 5 s: quieter but before target - slack
        let cut = Chunker.quietestCut(buffers, rate: rate)
        precondition((130...133).contains(cut), "cuts in the quiet stretch inside 10–20 s, not the earlier one (got \(cut))")
        precondition(Chunker.quietestCut(Array(repeating: (1, 1.0), count: 200), rate: rate) >= 100, "no pause still cuts inside the window")
        precondition(Chunker.join(["Hello there", "General Kenobi."], sentenceEnds: [true, false]) == "Hello there. General Kenobi.", "a sentence pause adds a period")
        precondition(Chunker.join(["we were going", "I think to the store."], sentenceEnds: [false, false]) == "we were going I think to the store.", "a capital without a sentence pause adds nothing")
        precondition(Chunker.join(["Done.", " ", "Next one?", "Yes"], sentenceEnds: [true, true, true, false]) == "Done. Next one? Yes")
        precondition(Chunker.join(["It works.", "The next one."], sentenceEnds: [false, false]) == "It works. The next one.", "a model period survives a short pause")
        precondition(Chunker.join(["appears in the.", "Windows and doors."], sentenceEnds: [true, false]) == "appears in the Windows and doors.", "no sentence ends on 'the', even at a long pause; names keep capitals")
        precondition(Chunker.join(["to value", "The mysterious qualities"], sentenceEnds: [false, false]) == "to value the mysterious qualities")
        precondition(Chunker.join(["It works.", "The next one."], sentenceEnds: [true, false]) == "It works. The next one.", "a sentence pause keeps the period and capital")
        precondition(Chunker.join(["It works.", "Finally done."], sentenceEnds: [false, false]) == "It works. Finally done.", "a period stays unless the next word is lowercased")
        precondition(Chunker.join(["I think so.", "The plan works."], sentenceEnds: [true, false]) == "I think so. The plan works.", "'so' can end a sentence")
        precondition(Chunker.join(["Wait...", "So what?"], sentenceEnds: [false, false]) == "Wait... so what?", "an ellipsis stays")
        // Pause length: 10 frames at rate 10 per buffer; quiet run of 5 buffers around the cut.
        let shape = (0..<20).map { (10, (8...12).contains($0) ? 0.0 : 1.0) }
        precondition(abs(Chunker.pauseLength(shape, at: 10, rate: 10) - 5) < 1e-9, "pause spans the whole quiet run")
        precondition(Chunker.pauseLength(shape, at: 2, rate: 10) == 0, "a loud cut has no pause")
        precondition(ReservedChord(keyCode: 8, flags: [.maskControl, .maskCommand]) == .copy)
        precondition(ReservedChord(keyCode: 8, flags: [.maskControl, .maskCommand, .maskNumericPad]) == .copy)
        precondition(ReservedChord(keyCode: 8, flags: [.maskCommand]) != .copy)
        precondition(ReservedChord(keyCode: 8, flags: [.maskControl, .maskCommand, .maskShift]) != .copy)
        precondition(ReservedChord(keyCode: 9, flags: [.maskControl, .maskCommand]) == .paste)
        precondition(ReservedChord(keyCode: 9, flags: [.maskCommand]) != .paste, "plain ⌘V is never taken")
        precondition(ReservedChord(keyCode: 6, flags: [.maskControl, .maskCommand]) == .revert && ReservedChord(keyCode: 6, flags: [.maskCommand]) != .revert, "plain ⌘Z is never taken")
        precondition(CustomShortcut.refusal(keyCode: 6, modifiers: [.maskControl, .maskCommand]) != nil, "⌃⌘Z cannot be the dictation shortcut")
        precondition(AppController.replacementCounts(.verified) && !AppController.replacementCounts(.unverified) && !AppController.replacementCounts(.failed), "only a verified paste counts as replaced")
        let caret = AppController.caretAfter(CFRange(location: 4, length: 5))
        precondition(caret.location == 9 && caret.length == 0, "a failed paste leaves no selected span")
        let range = NSRange(location: 4, length: 5)
        precondition(AppController.recoveryRangeIsIntact(value: "abc Hello def", range: range, inserted: "Hello"))
        precondition(!AppController.recoveryRangeIsIntact(value: "abc Hellp def", range: range, inserted: "Hello"), "an edited span is never reverted")
        precondition(!AppController.recoveryRangeIsIntact(value: "abc", range: range, inserted: "Hello"), "a shortened field is never reverted")
        precondition(AppController.routeLabel(transcription: "local", cleanup: "local-rules", outcome: .localRoute) == "Heard and cleaned: Local")
        precondition(AppController.routeLabel(transcription: "local", cleanup: "customAPI", outcome: .modelAccepted) == "Heard: Local · Cleaned: Custom Provider")
        precondition(AppController.routeLabel(transcription: "customAPI", cleanup: "customAPI", outcome: .localRules) == "Heard: Custom Provider · Cleaned: sent to Custom Provider, local rules used")
        precondition(AppController.routeLabel(transcription: "local", cleanup: "customAPI", outcome: .off) == "Heard: Local", "cleanup off sends nothing")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chunks-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func file(_ name: String) throws -> URL { let url = dir.appendingPathComponent(name); try Data().write(to: url); return url }
        /// `answers`: chunk text, or for a boundary clip a raw JSON answer.
        func run(_ events: [Chunker.Event], answers: [String: String?]) -> String?? {
            let job = ChunkJob { url, boundary, done in
                let text = answers[url.lastPathComponent] ?? nil
                DispatchQueue.global().async { done(text.map { Data((boundary ? $0 : "{\"text\":\"\($0)\"}").utf8) }) }
            }
            events.forEach(job.receive)
            guard job.isEnded else { return .none }
            let got = DispatchSemaphore(value: 0); var answer: String?
            job.result { answer = $0; got.signal() }
            got.wait(); return .some(answer)
        }
        let a = try file("a.wav"), b = try file("b.wav")
        precondition(run([.chunk(a, last: false, sentenceEnd: false), .chunk(b, last: true, sentenceEnd: false)], answers: ["a.wav": "One two", "b.wav": "three."]) == .some("One two three."), "chunks join in order")
        precondition(!FileManager.default.fileExists(atPath: a.path) && !FileManager.default.fileExists(atPath: b.path), "chunk files are deleted once read")
        let c = try file("c.wav"), d = try file("d.wav")
        precondition(run([.chunk(c, last: false, sentenceEnd: false), .chunk(d, last: true, sentenceEnd: false)], answers: ["c.wav": "fine"]) == .some(nil), "a failed chunk answers nil for the WAV fallback")
        let e = try file("e.wav")
        precondition(run([.chunk(e, last: false, sentenceEnd: false), .end], answers: ["e.wav": "Only"]) == .some("Only"), "an empty last chunk still ends")
        precondition(run([.failed], answers: [:]) == .some(nil), "chunking failure answers nil")
        let f = try file("f.wav")
        precondition(run([.chunk(f, last: false, sentenceEnd: false)], answers: ["f.wav": "x"]) == .none, "no end yet: not ready, caller uses the WAV")
        // One chunk at a time: after the first failure, queued chunks are dropped unsent.
        var sent: [String] = []
        let sendLock = NSLock()
        let serial = ChunkJob { url, _, done in
            sendLock.withLock { sent.append(url.lastPathComponent) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { done(nil) }
        }
        let h = try file("h.wav"), i = try file("i.wav"), j = try file("j.wav")
        [Chunker.Event.chunk(h, last: false, sentenceEnd: false), .chunk(i, last: false, sentenceEnd: false), .chunk(j, last: true, sentenceEnd: false)].forEach(serial.receive)
        let gotSerial = DispatchSemaphore(value: 0); var serialAnswer: String? = "unset"
        serial.result { serialAnswer = $0; gotSerial.signal() }
        gotSerial.wait(); Thread.sleep(forTimeInterval: 0.2)
        precondition(serialAnswer == nil && sendLock.withLock({ sent }) == ["h.wav"], "only the first chunk was sent: \(sent)")
        precondition(![h, i, j].contains { FileManager.default.fileExists(atPath: $0.path) }, "dropped chunk files are deleted")
        let discarded = ChunkJob { _, _, done in done(nil) }
        discarded.discard()
        let g = try file("g.wav")
        discarded.receive(.chunk(g, last: true, sentenceEnd: false))
        precondition(!FileManager.default.fileExists(atPath: g.path), "a discarded job deletes later chunks unread")
        // Dictionary terms split by a cut: repaired from the boundary clip's replacements.
        precondition(Chunker.repair(tail: "Route calls through open.", head: "Router, then deploy.", from: "open router", to: "OpenRouter")! == ("Route calls through OpenRouter,", "then deploy."), "two-word term split by a cut")
        precondition(Chunker.repair(tail: "Deploy it to Cooper.", head: "Netties today.", from: "coopernetties", to: "Kubernetes")! == ("Deploy it to Kubernetes", "today."), "one word split mid-word")
        precondition(Chunker.repair(tail: "Ask about it.", head: "Then go.", from: "open router", to: "OpenRouter") == nil, "a replacement that does not cross the cut is ignored")
        precondition(Chunker.repair(tail: "", head: "open router", from: "open router", to: "OpenRouter") == nil, "empty side never traps")
        let k = try file("k.wav"), kb = try file("kb.wav"), l = try file("l.wav")
        precondition(run([.chunk(k, last: false, sentenceEnd: false), .boundary(kb), .chunk(l, last: true, sentenceEnd: false)],
                         answers: ["k.wav": "Route calls through open.", "kb.wav": #"{"replacements":[{"from":"open router","to":"OpenRouter"}]}"#, "l.wav": "Router, then deploy."])
                  == .some("Route calls through OpenRouter, then deploy."), "boundary repair joins the term")
        let m = try file("m.wav"), mb = try file("mb.wav"), n = try file("n.wav")
        precondition(run([.chunk(m, last: false, sentenceEnd: false), .boundary(mb), .chunk(n, last: true, sentenceEnd: false)], answers: ["m.wav": "One two", "n.wav": "three."])
                  == .some("One two three."), "a failed boundary only skips its repair")
        precondition(![k, kb, l, m, mb, n].contains { FileManager.default.fileExists(atPath: $0.path) }, "boundary clips are deleted once read")
        print("Chunk checks passed (quiet cut, pause length, join rule, copy chord, ordered join, one-at-a-time with drop on failure, failure fallback, cleanup, boundary repair).")
    }
}
