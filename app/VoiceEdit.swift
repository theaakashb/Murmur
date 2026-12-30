// AppController: voice edit. Select text, press ⌃⌥E, say how to change it, and the selection is replaced.
// Explicit action only: the selection and the instruction go to an engine only from this chord, never from dictation.
import AppKit
import ApplicationServices
import Carbon
import Carbon.HIToolbox
import os

/// What one voice edit holds from the chord to the result: the engine, the field and the selection as it was.
struct VoiceEditSession {
    let engineName: String
    /// Where the text goes: "this Mac" or a host. Shown in the bubble.
    let destination: String
    let onDevice: Bool
    let target: FocusSnapshot
    let selection: String
    let run: @Sendable (_ selection: String, _ instruction: String) async throws -> String
    var generation = UUID()
}

extension AppController {
    /// Why the dictation shortcut can't be this key: it is the separate voice edit shortcut.
    func voiceEditConflict(keyCode: Int64, modifiers: CGEventFlags) -> String? {
        guard let edit = VoiceEditTrigger(stored: voiceEditShortcut).separateShortcut, edit.matches(keyCode: keyCode, modifiers: modifiers) else { return nil }
        return "That is your voice edit shortcut. Pick another key."
    }

    /// The separate shortcut was pressed on a selection (the tap captured it): starts a voice edit, or finishes the one listening.
    func voiceEditPressed() {
        guard sessionAvailable, let listener else { return }
        if voiceEdit != nil, listener.machine.state == .listening { stopRecording(); return }
        guard listener.machine.state == .idle, !isBusy else { return }
        switch voiceEditSession() {
        case .failure(let refusal): setPhase(.error, refusal.message, blockedApp: refusal.blockedApp)
        case .success(let edit):
            pendingVoiceEdit = edit
            voiceEditPressedAt = ProcessInfo.processInfo.systemUptime
            listener.emit(listener.machine.startToggled())
            pendingVoiceEdit = nil
            if listener.machine.state != .listening { voiceEdit = nil }
        }
    }
    /// The separate shortcut went to the app in front, because no selection was readable there. In an app Murmur may not control
    /// that is always so: say it, with the way to allow the app. Anywhere else the key was the app's own, so nothing is shown.
    /// A card the user can still act on stays: text to copy, Undo for a canceled recording, or the changes cleanup made.
    func voiceEditPassedThrough() {
        guard sessionAvailable, !isBusy, pasteFailure == nil, modeRecovery == nil, !undo.isOpen, blockedAppInFront != nil,
              case .failure(let refusal) = voiceEditSession(), let app = refusal.blockedApp else { return }
        setPhase(.error, refusal.message, blockedApp: app)
    }
    /// A hold finishes on release; a quick tap stays latched until the next press, as with the dictation key.
    func voiceEditReleased() {
        guard voiceEdit != nil, let listener, listener.machine.state == .listening,
              ProcessInfo.processInfo.systemUptime - voiceEditPressedAt >= listener.machine.holdThreshold else { return }
        stopRecording()
    }

    /// The dictation key was pressed: with "same key" and a readable selection this recording is a voice edit, started by
    /// the normal start. Nil means dictate as before; a refusal that must not dictate over the selection is returned to show.
    func voiceEditForDictationKey() -> Result<VoiceEditSession, VoiceEditRefusal>? {
        guard VoiceEditTrigger(stored: voiceEditShortcut).usesDictationKey else { return nil }
        switch voiceEditSession() {
        case .success(let edit): return .success(edit)
        case .failure(let refusal): return refusal.dictates ? nil : .failure(refusal)
        }
    }

    /// `dictates`: nothing to edit here (no readable selection, no engine), so the dictation key dictates as it always did.
    /// A selection that is too long is not that: dictating would overwrite it, so it is refused instead.
    /// `blockedApp`: the refusal is macOS not allowing Murmur in that app.
    struct VoiceEditRefusal: Error { let message: String; var dictates = false; var blockedApp: AccessibilityBlockedApp? = nil }

    /// The bubble shows the first sentence, so it says why; the window shows it all.
    nonisolated static func voiceEditBlockedMessage(_ app: AccessibilityBlockedApp) -> String {
        guard app.bundleID != nil else {
            return "Voice edit needs access to all apps to work in \(app.name). macOS cannot allow \(app.name) by itself: allow all apps in System Settings → Privacy & Security → Accessibility."
        }
        return "Murmur is not allowed to control \(app.name). Choose Allow to use voice edit there, or allow it in System Settings → Privacy & Security → Accessibility."
    }

    /// The chosen engine and the current selection, or the one line that says why not. Makes no call and records nothing.
    func voiceEditSession() -> Result<VoiceEditSession, VoiceEditRefusal> {
        func no(_ message: String, dictates: Bool = true) -> Result<VoiceEditSession, VoiceEditRefusal> { .failure(VoiceEditRefusal(message: message, dictates: dictates)) }
        guard !IsSecureEventInputEnabled() else { return no("Voice edit is unavailable while Secure Input is active.") }
        let routes = appliedRoutes
        let key: (ProviderID) -> APIKey? = { try? CustomAPIKeyBinding.readKey(for: $0, routes: routes, defaults: .standard, credentials: self.credentials) }
        let engine: AIEngine
        switch voiceEditEngine(routes) {
        case .success(let chosen): engine = chosen
        case .failure(let refusal): return .failure(refusal)
        }
        if let app = blockedAppInFront { return .failure(VoiceEditRefusal(message: Self.voiceEditBlockedMessage(app), dictates: true, blockedApp: app)) }
        guard let target = try? captureFocus() else { return no("Select some text first.") }
        if target.secure { return no("Voice edit does not work in password fields.") }
        if target.pid == getpid() { return no("Voice edit works on text in other apps.") }
        guard let selection = focusedSelectedText(target.element), !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return no("Select some text first. Murmur could not read a selection in this app.")
        }
        let name = engine == .appleIntelligence ? "Apple Intelligence" : "your Custom Provider"
        let provider = engine.provider(routes: routes, key: key)
        let cap = (provider?.shape ?? (engine == .appleIntelligence ? AppleCleanupProvider().shape : CleanupShape())).selectionLimit
        guard selection.count <= cap else { return no("The selection is too long for \(name) (\(cap) characters at most). Select less.", dictates: false) }
        guard let provider else { return no("Voice edit is not set up. Check AI features in Settings.") }
        let onDevice = provider.disclosure.staysOnThisMac
        return .success(VoiceEditSession(engineName: name, destination: onDevice ? "this Mac" : provider.disclosure.destinationHost, onDevice: onDevice, target: target, selection: selection,
                                         run: { try await provider.cleanup(EditPrompt.build(selection: $0, instruction: $1)) }))
    }

    /// An engine is set up, so the voice-edit tip never leads someone to dictate over their selection instead.
    var voiceEditReady: Bool {
        if case .success = voiceEditEngine(appliedRoutes) { return true }
        return false
    }

    /// Voice edit is on (not Off). When off, the dictation key always dictates and the tip stays hidden.
    var voiceEditEnabled: Bool { VoiceEditTrigger(stored: voiceEditShortcut).isOn }

    /// Voice edit is on and has an engine, so the voice-edit tip may be queued or shown.
    var voiceEditTipAvailable: Bool { voiceEditEnabled && voiceEditReady }

    /// The engine the cleanup choice has, or the line that says why voice edit cannot use one. Both read the applied route, the one in force.
    private func voiceEditEngine(_ routes: RouteSettings) -> Result<AIEngine, VoiceEditRefusal> {
        guard let engine = AIEngine.derive(cleanup: routes.cleanup) else { return .failure(VoiceEditRefusal(message: "Voice edit needs Apple Intelligence (macOS 26) or a Custom Provider.", dictates: true)) }
        if let reason = engine.unavailableReason(routes: routes) {
            return .failure(VoiceEditRefusal(message: "\(reason) Voice edit works with Apple Intelligence (macOS 26) or your own API key.", dictates: true))
        }
        return .success(engine)
    }

    /// The instruction transcript is in, saved like a dictation: one engine call, then a verified replace or a Copy card.
    func runVoiceEdit(_ edit: VoiceEditSession, instruction: String, entry: HistoryEntry, store: HistoryRouter<HistoryEntry>, done: @escaping () -> Void) {
        let words = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        func stop(_ message: String) { voiceEdit = nil; setPhase(.error, message); done() }
        guard !words.isEmpty else { stop("No instruction was heard. The selection was not changed."); return }
        tips.voiceEditUsed()
        guard words.count <= EditPrompt.instructionLimit else { stop("That instruction is too long. The selection was not changed."); return }
        var saved = entry; saved.writingModeName = "Voice edit"; try? store.save(saved)
        let token = edit.generation, selection = edit.selection, run = edit.run
        requestStage = .cleanup; requestDone = done
        providerRequest.start({ () async -> Result<String, Error> in
            do { return .success(try await run(selection, words)) } catch { return .failure(error) }
        }) { [weak self] result in
            guard let self, self.generation == token else { return }
            self.requestStage = nil; self.requestDone = nil; self.voiceEdit = nil
            self.finishVoiceEdit(edit, instruction: words, result: result, entry: entry, store: store)
            done()
        }
        setPhase(.processing, edit.onDevice ? "Editing on this Mac…" : "Editing with \(edit.engineName) (\(edit.destination))…", showsMessage: true)
    }

    /// The card's "⌃⌘V pastes it too" line is true because the card's text is the last dictation.
    private func showEditCard(_ phase: Phase, _ message: String, text: String, title: String) {
        lastDictationText = text
        setPhase(phase, message, pasteFailure: PasteFailure(entryID: nil, text: text, title: title))
    }

    private func finishVoiceEdit(_ edit: VoiceEditSession, instruction: String, result: Result<String, Error>, entry: HistoryEntry, store: HistoryRouter<HistoryEntry>) {
        switch result {
        case .failure(let error):
            let failure = error as? ProviderError
            let reason: String
            switch failure {
            case .contentBlocked?: reason = "\(edit.engineName) declined this text."
            case .payloadTooLarge?: reason = "The selection is too long for \(edit.engineName)."
            case .cancelled?: return
            case let other?: reason = other.userMessage
            case nil: reason = "The edit failed."
            }
            setPhase(.error, "\(reason) The selection was not changed.")
        case .success(let output):
            switch EditCheck.verdict(selection: edit.selection, instruction: instruction, output: output) {
            case .unchanged: setPhase(.ready, "No change. The selection already fits that.", quick: true)
            case .refused(let why):
                showEditCard(.error, "\(why) The selection was not changed.", text: output, title: "Edit not applied")
            case .apply(let text):
                if replaceVoiceEditSelection(edit, with: text) {
                    var saved = entry.with(finalText: text, status: .edited); saved.editOriginal = edit.selection; try? store.save(saved)
                    // The original stays in memory only: Copy here, or ⌘Z in the app.
                    showEditCard(.ready, "Edited with \(edit.engineName). ⌘Z in the app undoes it.", text: edit.selection, title: "Original selection")
                } else {
                    showEditCard(.error, "The text changed while editing, so nothing was replaced.", text: text, title: "Edit not applied")
                }
            }
        }
    }

    /// Replaces only if the same field still holds the same value with the same text selected; never types over anything else.
    private func replaceVoiceEditSelection(_ edit: VoiceEditSession, with text: String) -> Bool {
        guard let current = try? captureFocus(), current.pid == edit.target.pid, CFEqual(current.element, edit.target.element), current.readableText,
              current.value == edit.target.value, current.selection?.location == edit.target.selection?.location, current.selection?.length == edit.target.selection?.length,
              focusedSelectedText(current.element) == edit.selection else { return false }
        watchTick(ending: true)
        let result = insertText(text, into: current)
        timingLog.notice("voice-edit status=\(result.status.rawValue, privacy: .public) detail=\(result.detail, privacy: .public)")
        return result.status != .failed
    }
}

/// Tap thread, called at the key-down of the separate shortcut: is a non-empty selection readable in the focused field?
func editSelectionReadable() -> Bool {
    if IsSecureEventInputEnabled() { return false }
    let system = AXUIElementCreateSystemWide()
    // The key waits for this answer. A timeout on the system-wide element applies to every call the app makes, so it goes back
    // to the default (0) at once: a slow app needs longer than this to answer a paste.
    AXUIElementSetMessagingTimeout(system, 0.15)
    let field = axElement(system, kAXFocusedUIElementAttribute)
    AXUIElementSetMessagingTimeout(system, 0)
    guard let focused = field else { return false }
    AXUIElementSetMessagingTimeout(focused, 0.15)
    return EditTrigger.capturesKey(secureInput: false, selection: focusedSelectedText(focused))
}
