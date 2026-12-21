import SwiftUI
import UIKit

extension Style {
    var chipTitle: String {
        switch self { case .tidy: return "Tidy"; case .strict: return "Natural"; case .polish: return "Polish"; case .professional: return "Professional" }
    }
}

/// The field the keyboard types into, so the model can be driven by a fake host in tests.
@MainActor
protocol KeyboardHost: AnyObject {
    var hasFullAccess: Bool { get }
    /// UIInputViewController's own property; a requirement so `any KeyboardHost` dispatches to it, not to the default.
    var needsInputModeSwitchKey: Bool { get }
    var documentIdentifier: UUID? { get }
    var contextBeforeInput: String? { get }
    func insertText(_ text: String)
    func deleteBackward()
    func nextKeyboard()
    func openContainingApp(_ url: URL, completion: @escaping (Bool) -> Void)
}

extension KeyboardHost {
    /// Test hosts need no input-mode switch.
    var needsInputModeSwitchKey: Bool { false }
}

extension UIInputViewController: KeyboardHost {
    var documentIdentifier: UUID? { textDocumentProxy.documentIdentifier }
    var contextBeforeInput: String? { textDocumentProxy.documentContextBeforeInput }
    func insertText(_ text: String) { textDocumentProxy.insertText(text) }
    func deleteBackward() { textDocumentProxy.deleteBackward() }
    func nextKeyboard() { advanceToNextInputMode() }
    func openContainingApp(_ url: URL, completion: @escaping (Bool) -> Void) {
        var r: UIResponder? = self
        while let n = r, !(n is UIApplication) { r = n.next }
        guard let app = r as? UIApplication else { completion(false); return }
        app.open(url, options: [:]) { ok in DispatchQueue.main.async { completion(ok) } }
    }
}

/// Keyboard state. One instance per process so Darwin observers are registered once.
@MainActor
final class KeyboardModel: ObservableObject {
    static let shared = KeyboardModel()

    /// `starting` waits for the app to confirm real capture for this request before the panel says Listening.
    /// `status` is the listening panel behind the top bar's time-left chip, with Stop listening.
    enum Phase: Equatable { case keys, starting, talking, processing, confirm, off, setup, status, failed(String) }
    struct Undo { var typed: String; var rawTyped: String }

    /// Leaving the idle screen stops a held delete at once, so it never eats into a dictation or its inserted text.
    @Published var phase = Phase.keys { didSet { if phase != .keys { deleteUp() } } }
    @Published var style = Style.polish
    @Published var levels = [Float](repeating: 0, count: 7)
    @Published var undo: Undo?
    @Published var hasFullAccess = false
    @Published var needsInputModeSwitchKey = false
    @Published var confirmationText = ""
    /// Whether the app's session is listening (and the app answered the liveness ping), and until when (nil: until the
    /// user turns it off), as session.json says.
    @Published var listening = false
    @Published var listeningUntil: Date?
    /// Whether the speech model is loaded: the chip and status panel say "Ready" only when it is `.ready`.
    @Published var speechReadiness: SpeechReadiness = .unavailable
    /// Finish was tapped before the app confirmed capture: it is sent the moment capture is confirmed.
    @Published private(set) var finishQueued = false
    private(set) var startedAt = Date()

    private weak var host: (any KeyboardHost)?
    /// The real controller, for the globe key's `handleInputModeList(from:with:)`; nil under a test host.
    private(set) weak var inputController: UIInputViewController?
    private var store: SharedStore?
    /// A stand-in field identity for a host that reports no `documentIdentifier` (some do on iOS 27). It lasts only
    /// for this keyboard appearance: when the keyboard goes, the request is handed back as fieldless so the next
    /// appearance can adopt it again. The insert is still confirmed first, so nothing goes into the wrong field silently.
    private var appearanceField: UUID?
    /// The field this keyboard appearance is typing into, or nil while detached.
    private var field: UUID? {
        guard host != nil else { return nil }
        if let id = host?.documentIdentifier { return id }
        if appearanceField == nil { appearanceField = UUID() }
        return appearanceField
    }
    /// Whether the request targets the field this keyboard is typing in now. A host with no documentIdentifier cannot
    /// be checked across appearances, so a request adopted there stays fieldless and matches while this keyboard is
    /// attached; the user still confirms before it is inserted.
    private func targetsCurrentField(_ req: KeyboardRequest) -> Bool {
        if let id = host?.documentIdentifier { return req.field == id }
        guard host != nil else { return false }
        return req.field == nil || req.field == appearanceField
    }
    /// The last "not adopted" reason written to the keyboard trace, so a repeated state note does not repeat it.
    private var lastAdoptionBlock: String?
    private var awaiting = false
    private var confirmed = false              // the user confirmed inserting into a field the keyboard adopted
    private var request: KeyboardRequest?   // survives detach: the text goes in only if the user comes back to the same field
    private var gaveUp: UUID?               // the request the failure panel is about; its late answer is still offered
    private var timeout: DispatchWorkItem?
    private var processingDeadline = Date.distantFuture
    /// Last resort only: while processing, the keyboard re-reads the app's state every second and gives up as soon as
    /// the app is no longer working on this request.
    static let processingTimeout: TimeInterval = 90
    /// How long the app has to confirm capture after a record-button tap before the keyboard re-reads state and opens Murmur.
    static let startTimeout: TimeInterval = 1
    /// How old the app's session heartbeat may be before a request in session.json is treated as abandoned.
    static let sessionFreshness: TimeInterval = 5
    /// How long the app has to answer the liveness ping when the keyboard appears before the session file is trusted
    /// no more: a killed app leaves "listening" on disk, but cannot answer.
    static let pingTimeout: TimeInterval = 0.8
    private var alive: Bool?                  // nil until the app answers (or misses) the ping sent on appearance
    private var pingID: UUID?                 // the ping still waiting for its answer
    private var lastPingID: UUID?             // the ping this appearance sent; a late pong within freshness still counts
    private var pingTimeoutWork: DispatchWorkItem?
    private var appearedAt = Date()           // a state note counts as a sign of life only for a file written since then
    private let sendPing: (SharedStore, AppPing) -> Void
    private var sawDictating = false
    /// Whether the Control Center cold-start prototype is on (App Group setting). Only then does the keyboard
    /// adopt a fieldless recording while it is processing or after it finished.
    private let coldStartEnabled: () -> Bool
    /// Whether this phone can run the cleanup model; when it cannot, the chip offers Tidy alone.
    private let cleanupSupported: () -> Bool

    var availableStyles: [Style] { Style.offered(cleanupSupported: cleanupSupported()) }

    init(coldStartEnabled: @escaping () -> Bool = { ColdStartFeature.isEnabled() },
         cleanupSupported: @escaping () -> Bool = { CleanupModelSupport.isSupported },
         sendPing: @escaping (SharedStore, AppPing) -> Void = { store, ping in
             store.ping = ping
             Darwin.post(Murmur.Note.ping)
         }) {
        self.coldStartEnabled = coldStartEnabled
        self.cleanupSupported = cleanupSupported
        self.sendPing = sendPing
        if !cleanupSupported() { style = .tidy }
        Darwin.observe(Murmur.Note.stateChanged) { [weak self] in Task { @MainActor in self?.sessionChanged() } }
        Darwin.observe(Murmur.Note.levelChanged) { [weak self] in Task { @MainActor in self?.levelChanged() } }
        Darwin.observe(Murmur.Note.resultReady) { [weak self] in Task { @MainActor in self?.resultReady() } }
        Darwin.observe(Murmur.Note.pong) { [weak self] in Task { @MainActor in self?.pongArrived() } }
    }

    func attach(_ c: UIInputViewController) {
        inputController = c
        attach(host: c, store: c.hasFullAccess ? SharedStore() : nil)
    }

    /// Internal seam: tests attach a fake host and an isolated store instead of the App Group container.
    func attach(host: any KeyboardHost, store injected: SharedStore?) {
        deleteUp()   // a delete held in the last field never carries over to this one
        if self.host !== host { appearanceField = nil }   // a new appearance: a stand-in field never carries over
        self.host = host
        hasFullAccess = host.hasFullAccess
        needsInputModeSwitchKey = host.needsInputModeSwitchKey
        // Without Full Access the App Group container is unavailable: never touch the store.
        store = injected
        // Tell the app (onboarding) the keyboard loaded. Needs the container, which may be missing without Full Access.
        if let store {
            store.write(KeyboardSeen(seen: true, fullAccess: hasFullAccess), "keyboard.json")
        } else if let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Murmur.appGroup) {
            SharedStore(dir: dir).write(KeyboardSeen(seen: true, fullAccess: hasFullAccess), "keyboard.json")
        }
        if !cleanupSupported() { style = .tidy }
        if phase == .status { phase = .keys }   // left open last time: it must not speak for an app not yet checked
        if let s = store?.session {
            if phase == .keys { style = cleanupSupported() ? s.style : .tidy }
            sessionAppeared(s)
        }
        if phase == .setup, hasFullAccess { phase = .keys }
        var cancelled = false, finishing = false
        if awaiting, let r = request {
            if targetsCurrentField(r) { resultReady() }   // same field: insert if the answer is already there
            else if phase == .starting {
                // Unconfirmed capture has nothing worth keeping: cancel it rather than finish it.
                if let store { store.command = KeyboardCommand(request: r.id, finish: false) }
                Darwin.post(Murmur.Note.cancelDictation)
                forget(); cancelled = true
            } else {
                // Other field, or the same one under a new identifier after the phone was locked: finish a recording in
                // flight, then offer its text here, asking first (`reclaimInterrupted`).
                if phase == .talking, let store {
                    store.command = KeyboardCommand(request: r.id, finish: true)
                    Darwin.post(Murmur.Note.finishDictation)
                    finishing = true
                }
                forget()
            }
        }
        adopt()
        if !cancelled { reclaimInterrupted(finishing: finishing) }
        recoverPending()
    }

    /// The keyboard opened again without its own request in hand: the phone was locked or slept mid-dictation (the
    /// extension was torn down, or the field came back under a new identifier), or the user moved to another field.
    /// A keyboard request the app is still recording or processing, or whose text the app saved but nobody inserted
    /// and is still fresh, gets the go-back screen's mark: no field, `goBack`. The usual adopt and recovery paths then
    /// take it into this field, ask before inserting, insert it once, and let it expire with the other unclaimed text.
    /// Reads only the shared request, session and pending answer, never History.
    private func reclaimInterrupted(finishing: Bool = false, now: Date = Date()) {
        guard !awaiting, let store, let host, let field = self.field else { return }
        switch phase { case .keys, .off, .failed: break; default: return }
        guard let r = store.request, let asked = r.field else { return }   // fieldless requests have their own paths
        // A fieldless recording this keyboard adopted (Control Center, app cold start) keeps its own rule: with the switch
        // off it is never taken while processing or after it finished, unless the go-back screen started it.
        guard r.adopted != true || r.goBack == true || coldStartEnabled() else { return }
        let s = store.session
        let fresh = s.updatedAt.map { now.timeIntervalSince($0) < Self.sessionFreshness } ?? false
        let inFlight = s.listening && s.request == r.id && fresh
        let saved = store.pending.map { $0.request == r.id && $0.failure == nil && now.timeIntervalSince($0.at) <= DeliveryContract.pendingLifetime } ?? false
        // Saved text for the field that asked goes in through `recoverPending` as before.
        guard inFlight || (saved && asked != field) else { return }
        var marked = r
        marked.field = nil; marked.adopted = nil; marked.goBack = true
        store.request = marked
        store.appendKeyboardLog("reopened with \(Self.short(r.id)) \(inFlight ? (s.dictating && !finishing ? "recording" : "processing") : "saved, not inserted"): offered")
        gaveUp = nil; phase = .keys
        adopt()
        if finishing, phase == .talking { phase = .processing; armTimeout() }   // Finish already went out
        recoverPending()
    }

    func detach(_ c: UIInputViewController) { detach(host: c) }

    /// Internal seam: the view went away (another app, or the phone was locked). Tests detach their fake host.
    func detach(host c: any KeyboardHost) {
        guard let h = host, h === c else { return }
        deleteUp()
        host = nil   // a dictation in flight keeps going; attach() decides what to do with its text
        // A host with no documentIdentifier gave this appearance a stand-in field. Requests adopted there stay
        // fieldless in the store, so the next appearance adopts the recording again instead of losing its text.
        appearanceField = nil
    }

    private func forget() {
        awaiting = false; confirmed = false; request = nil; timeout?.cancel(); timeout = nil; finishQueued = false; gaveUp = nil
        phase = .keys
    }

    private func readListening(_ s: SessionState) {
        let live = s.listening && (s.expiresAt.map { $0 > Date() } ?? true) && alive == true
        listening = live
        listeningUntil = live ? s.expiresAt : nil
        speechReadiness = s.speechReadiness ?? .unavailable
    }

    /// The keyboard appeared: never trust a session file on its own, because an app killed without cleanup leaves
    /// "listening" and "ready" on disk until expiry. Ask the app to answer a ping; until it does, nothing says Ready.
    private func sessionAppeared(_ s: SessionState) {
        pingTimeoutWork?.cancel(); pingTimeoutWork = nil; pingID = nil; lastPingID = nil; alive = nil
        appearedAt = Date()
        readListening(s)
        let live = s.listening && (s.expiresAt.map { $0 > Date() } ?? true)
        guard live, let store else { return }
        let ping = AppPing()
        pingID = ping.id
        lastPingID = ping.id
        sendPing(store, ping)
        let w = DispatchWorkItem { [weak self] in self?.pingMissed(ping.id) }
        pingTimeoutWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pingTimeout, execute: w)
    }

    /// The app answered the ping: it is running, so the session file's listening and readiness can be shown.
    /// A late answer still counts within freshness: a busy or briefly suspended app may answer after the timeout.
    func pongArrived(now: Date = Date()) {
        guard let id = lastPingID, let store, let pong = store.pong, pong.id == id,
              now.timeIntervalSince(pong.at) < Self.sessionFreshness else { return }
        pingTimeoutWork?.cancel(); pingTimeoutWork = nil; pingID = nil
        alive = true
        readListening(store.session)
        // The answer is the app's sign of life; if the state note that started a recording was lost while this
        // keyboard was suspended, the session file read now still brings the recording in.
        switch phase {
        case .keys, .off, .failed: adopt(); recoverPending()
        default: break
        }
    }

    /// No answer in time: the app is gone or slow, so nothing says Ready. Only the chip follows this: a tap still asks
    /// the app to record and lets `checkStart` decide, so a slow app is never treated as dead.
    func pingMissed(_ id: UUID) {
        pongArrived()   // the answer may be on disk with its note late or lost
        guard pingID == id else { return }
        pingTimeoutWork = nil; pingID = nil
        alive = false
        if let s = store?.session { readListening(s) }
    }

    /// Waiting for the answer: re-read the app's state every second instead of spinning for the whole timeout.
    private func armTimeout() {
        processingDeadline = Date().addingTimeInterval(Self.processingTimeout)
        scheduleProcessingCheck()
    }

    private func scheduleProcessingCheck() {
        timeout?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.checkProcessing() }
        timeout = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
    }

    /// The answer is there: show it. The app is still working on this request with a fresh heartbeat: keep waiting.
    /// Otherwise (killed, stopped, moved on, or past the last-resort deadline) say so now.
    func checkProcessing(now: Date = Date()) {
        guard awaiting, phase == .processing, let store, let req = request else { return }
        if Self.answer(store, for: req.id) != nil { resultReady(); return }
        let s = store.session
        let fresh = s.updatedAt.map { now.timeIntervalSince($0) < Self.sessionFreshness } ?? false
        let working = s.listening && s.request == req.id && fresh
        if working && now < processingDeadline { scheduleProcessingCheck(); return }
        // The app writes the answer before it clears the request: read once more so a delivery that landed
        // between the two reads is not reported as lost.
        if Self.answer(store, for: req.id) != nil { resultReady(); return }
        // Which check failed, for the phone trace: a stale heartbeat (the app was suspended, blocked or killed) reads
        // differently from a session that ended or moved on to another request.
        let age = s.updatedAt.map { String(format: "%.1fs", now.timeIntervalSince($0)) } ?? "none"
        store.appendKeyboardLog("gave up on \(Self.short(req.id)): listening=\(s.listening) request=\(s.request.map(Self.short) ?? "none") heartbeat=\(age) adopted=\(req.adopted == true) waited=\(String(format: "%.1fs", now.timeIntervalSince(startedAt)))")
        // The request stays in the shared store: an answer that lands after this is still offered (`recoverPending`).
        awaiting = false; request = nil; timeout?.cancel(); timeout = nil; gaveUp = req.id
        phase = .failed(working ? "Murmur did not answer. Check History." : "Murmur stopped before answering. Check History.")
    }

    static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    /// The app is recording for this request: only now does the panel say Listening. A Finish tapped meanwhile goes out now.
    private func confirmCapture() {
        sawDictating = true; startedAt = Date(); phase = .talking
        if finishQueued { finishQueued = false; finishTapped() }
    }

    /// No confirmation within the start timeout. Re-read state first: the app may have started and its note got lost.
    /// Otherwise the session file was stale (app killed): cancel and open Murmur, Finish queued or not.
    func checkStart() {
        guard awaiting, phase == .starting, !sawDictating else { return }
        if let s = store?.session, s.dictating, s.request == request?.id { confirmCapture(); return }
        if let store, let req = request { store.command = KeyboardCommand(request: req.id, finish: false) }
        Darwin.post(Murmur.Note.cancelDictation)
        forget(); openApp()   // same as a tap with listening off: open Murmur, not a dead-end panel
    }

    // MARK: Mic and panel

    func micTapped() {
        deleteUp()   // never keep deleting under a dictation
        guard let store, hasFullAccess else { phase = .setup; return }
        guard !awaiting else { return }   // a second tap never replaces an in-flight request
        let s = store.session
        guard s.listening, s.expiresAt.map({ $0 > Date() }) ?? true else { openApp(); return }
        // Another keyboard's request is still being recorded or processed: leave it alone.
        // A session file whose heartbeat is stale belongs to an app that was killed mid-dictation:
        // fall through to the start + watchdog path, which opens Murmur instead of dead-ending the mic.
        if s.request != nil {
            let lastSeen = s.updatedAt ?? store.request?.at
            if let lastSeen, Date().timeIntervalSince(lastSeen) < Self.sessionFreshness {
                // This keyboard's own dictation that it lost track of (the phone was locked mid-dictation): show it here.
                reclaimInterrupted()
                if awaiting { return }
                Haptics.warn(); phase = .failed("Murmur is already recording."); return
            }
        }
        let req = KeyboardRequest(id: UUID(), field: field)
        request = req; store.request = req
        awaiting = true; confirmed = false; sawDictating = false; finishQueued = false; startedAt = Date()
        levels = [Float](repeating: 0, count: 7)
        phase = .starting; undo = nil
        Haptics.medium()
        Darwin.post(Murmur.Note.startDictation)
        // The app may have been killed while the file still says "listening".
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startTimeout) { [weak self] in self?.checkStart() }
    }

    /// Hop: open only our own containing app, only on this explicit tap, via the public UIApplication.open reached through the responder chain.
    /// App Review 4.4.1 risk: keyboards must not launch other apps; reviewers may read this as a violation.
    /// The no-hop alternative is the "Murmur isn't ready in the background. Open Murmur to start." panel alone (set phase = .off here instead of opening).
    private func openApp() {
        guard let url = URL(string: "\(Murmur.urlScheme)://listen"), let host else { phase = .off; Haptics.warn(); return }
        host.openContainingApp(url) { [weak self] ok in
            guard !ok else { return }
            self?.phase = .off; Haptics.warn()
        }
    }

    func finishTapped() {
        guard let store, let req = request else { return }
        if phase == .starting {
            finishQueued = true; Haptics.medium()
            store.appendKeyboardLog("finish tapped \(Self.short(req.id)): queued until the app confirms capture")
            return   // sent once the app confirms capture
        }
        store.appendKeyboardLog("finish tapped \(Self.short(req.id)) (\(phase == .talking ? "recording" : "\(phase)"))")
        store.command = KeyboardCommand(request: req.id, finish: true)
        Haptics.medium(); Darwin.post(Murmur.Note.finishDictation); phase = .processing; armTimeout()
    }
    func cancelTapped() {
        if let store, let req = request {
            store.appendKeyboardLog("cancel tapped \(Self.short(req.id)) (\(phase))")
            store.command = KeyboardCommand(request: req.id, finish: false)
        }
        Haptics.light(); Darwin.post(Murmur.Note.cancelDictation); forget(); adopt()
    }
    func dismissPanel() { Haptics.light(); forget(); adopt() }

    /// The top bar's time-left chip: show the listening panel with Stop listening.
    func statusTapped() { guard listening, !awaiting else { return }; phase = .status }

    /// Ends the app's listening session. Idle, it stops at once; a dictation in flight delivers first.
    func stopListeningTapped() {
        guard let store else { return }
        store.stopCommand = StopCommand()
        Darwin.post(Murmur.Note.stopListening)
        listening = false; listeningUntil = nil
        Haptics.light(); forget()
    }

    func setStyle(_ s: Style) {
        let picked = cleanupSupported() ? s : .tidy
        style = picked
        guard let store else { return }
        var v = store.session; v.style = picked; store.session = v
    }

    func sessionChanged() {
        guard let s = store?.session else { return }
        // A note can be a replay: iOS holds notes for a suspended keyboard, so one from an app that has since died can
        // arrive after the keyboard reappears. Only a file written since then (whole seconds on disk) proves the app
        // is running; otherwise the ping decides.
        if let written = s.updatedAt, written >= appearedAt.addingTimeInterval(-1) {
            pingTimeoutWork?.cancel(); pingTimeoutWork = nil; pingID = nil
            alive = true
        }
        readListening(s)
        switch phase {
        case .starting:
            if s.dictating, s.request == request?.id { confirmCapture(); return }
            if s.dictating { forget(); phase = .failed("Murmur is already recording."); return }
        case .status: if !listening { forget() }
        case .talking:
            if s.dictating, s.request != request?.id { forget(); phase = .failed("Murmur is already recording."); return }
            if s.dictating { sawDictating = true }
            if sawDictating, !s.listening { forget(); return }
            if sawDictating, !s.dictating { phase = .processing; armTimeout(); return }
        case .keys: style = cleanupSupported() ? s.style : .tidy; adopt(); recoverPending()
        case .off: adopt(); recoverPending()
        case .failed: recoverPending(); adopt()   // a late answer, or the next Control recording, replaces the failure
        default: break
        }
    }

    /// Waveform samples arrive on their own note and file, apart from control state changes.
    /// A missing file, or a level older than a few seconds (its write was lost), leaves the waveform as it was.
    /// The file's time is ISO 8601 to the whole second, so the window allows for that truncation.
    func levelChanged(now: Date = Date()) {
        guard phase == .talking, let store, let w = store.waveform, now.timeIntervalSince(w.at) < 3 else { return }
        levels.removeFirst(); levels.append(w.level)
    }

    /// A recording the user started in the app, or from a system Control, with no field known yet:
    /// show it here and put its text in this field.
    private func adopt() {
        guard let store else { return }   // no Full Access: the store, and so the trace, is unavailable
        let s = store.session
        guard var r = store.request, r.field == nil else { clearAdoptionBlock(); return }
        guard s.request == r.id else {
            // The session is not working on this fieldless request (yet). If an answer is waiting, recoverPending
            // offers it; anything else is a stale file, not something to adopt.
            if Self.answer(store, for: r.id) == nil {
                noteAdoptionBlock("session is not on this request (listening=\(s.listening) dictating=\(s.dictating) request=\(s.request.map(Self.short) ?? "none"))", id: r.id, store: store)
            }
            return
        }
        if let reason = adoptionBlock(store: store, s: s, r: r) {
            noteAdoptionBlock(reason, id: r.id, store: store)
            return
        }
        clearAdoptionBlock()
        guard field != nil else { return }
        // The target field was not known when recording started: ask before inserting. A host that gives no
        // documentIdentifier keeps the request fieldless, so a later keyboard appearance can adopt it again.
        if let id = host?.documentIdentifier { r.field = id }
        r.adopted = true
        request = r; store.request = r
        awaiting = true; confirmed = false; sawDictating = true; startedAt = r.at; gaveUp = nil
        levels = [Float](repeating: 0, count: 7)
        undo = nil
        if s.dictating { phase = .talking } else { phase = .processing; armTimeout() }
        let noDocumentID = host?.documentIdentifier == nil ? " (no document id)" : ""
        store.appendKeyboardLog("adopted \(Self.short(r.id)) while \(s.dictating ? "recording" : "processing")\(r.goBack == true ? " (go-back)" : "")\(noDocumentID)")
    }

    /// Why the fieldless request the session is working on is not being adopted right now, or nil when it can be.
    /// Every reason goes into the keyboard trace, so a phone log says which check held the recording back.
    private func adoptionBlock(store: SharedStore, s: SessionState, r: KeyboardRequest) -> String? {
        if awaiting { return "busy with \(request.map { Self.short($0.id) } ?? "another request")" }
        // Over a failure panel too: an earlier dictation's failure must not keep this keyboard from the next recording.
        switch phase {
        case .keys, .off, .failed: break
        default: return "keyboard showing \(phase)"
        }
        if host == nil { return "keyboard closed" }
        if field == nil { return "no field" }
        if !s.dictating {
            // A Control-started recording that already finished and is processing: wait for its result like a
            // request the keyboard started. With the prototype off, only a recording in flight is adopted,
            // unless the go-back screen started it for the keyboard the user is returning to.
            guard coldStartEnabled() || r.goBack == true else { return "Control Center recording is off" }
            guard let seen = s.updatedAt else { return "no session heartbeat" }
            let age = Date().timeIntervalSince(seen)
            guard age < Self.sessionFreshness else { return String(format: "session heartbeat stale %.1fs", age) }
        }
        return nil
    }

    /// Writes a "not adopted" line once per distinct reason and request: state notes repeat while the reason stays.
    private func noteAdoptionBlock(_ reason: String, id: UUID, store: SharedStore) {
        let key = "\(reason)|\(id.uuidString)"
        guard lastAdoptionBlock != key else { return }
        lastAdoptionBlock = key
        store.appendKeyboardLog("not adopted \(Self.short(id)): \(reason)")
    }

    private func clearAdoptionBlock() { lastAdoptionBlock = nil }

    /// A result that arrived while this extension was not alive (or for a field the user has come back to):
    /// insert it only into the document that asked, while it is still fresh. Also runs over a failure panel: when the
    /// keyboard gave up on a request (the app went quiet) and its answer lands afterwards, the answer is offered
    /// instead of leaving "Check History" on screen.
    private func recoverPending() {
        guard !awaiting, let store, let host else { return }
        if case .failed = phase {
            // Only the request this keyboard gave up on, only in the field that asked, only once its answer is there,
            // and only while that answer is still fresh.
            guard let id = gaveUp, var req = store.request, req.id == id, let answer = Self.answer(store, for: id),
                  Date().timeIntervalSince(answer.at) <= DeliveryContract.pendingLifetime,
                  targetsCurrentField(req) else { return }
            store.appendKeyboardLog("answer for \(Self.short(id)) arrived after giving up: offered")
            gaveUp = nil
            // The user was told it failed and may have typed it meanwhile: always ask before inserting a late answer.
            req.adopted = true
            request = req; awaiting = true; confirmed = false
            phase = .processing
            resultReady()
            return
        }
        guard phase == .keys || phase == .off else { return }
        guard let r = store.pending, var req = store.request, r.request == req.id else { return }
        guard Date().timeIntervalSince(r.at) <= DeliveryContract.pendingLifetime else {
            // Expired: release the app's recovery copy the same way a delivery acknowledgement does.
            store.writeAck(DeliveryAck(request: req.id, result: r.id))
            store.pending = nil
            if store.request?.id == req.id { store.request = nil }
            Darwin.post(Murmur.Note.resultDelivered)
            return
        }
        if req.field == nil {
            // Adopting a fieldless result after the fact belongs to the Control Center prototype; with the flag
            // off a fieldless request is left alone, as before, unless the go-back screen started it.
            guard coldStartEnabled() || req.goBack == true else {
                noteAdoptionBlock("Control Center recording is off", id: req.id, store: store)
                return
            }
            if r.failure != nil {
                // A recording started from a system Control or the go-back screen that produced no text: show why, then forget its request.
                request = req; awaiting = true; confirmed = false; phase = .processing
                resultReady()
                if store.request?.id == req.id { store.request = nil }
                return
            }
            // A recording started from a system Control or the go-back screen while no field was known: adopt this field and ask before inserting.
            guard field != nil else { return }
            clearAdoptionBlock()
            if let id = host.documentIdentifier { req.field = id }
            req.adopted = true
            store.request = req
            let noDocumentID = host.documentIdentifier == nil ? " (no document id)" : ""
            store.appendKeyboardLog("adopted \(Self.short(req.id)) after it finished\(req.goBack == true ? " (go-back)" : "")\(noDocumentID)")
        }
        guard targetsCurrentField(req) else { return }   // other field: leave it until it expires
        request = req; awaiting = true; confirmed = false
        phase = .processing
        resultReady()
    }

    /// The app's answer for a request: a delivered result in pending.json, or a failure note it kept apart in
    /// failure.json because pending.json still holds an older delivered result waiting for its field.
    static func answer(_ store: SharedStore, for id: UUID?) -> DictationResult? {
        guard let id else { return nil }
        if let p = store.pending, p.request == id { return p }
        if let f = store.failure, f.request == id { return f }
        return nil
    }

    /// A failure note is read once; clearing it never touches another request's delivered result.
    private func showFailure(_ r: DictationResult, _ why: String, store: SharedStore) {
        if store.pending?.id == r.id { store.pending = nil }
        if store.failure?.id == r.id { store.failure = nil }
        store.appendKeyboardLog("failure for \(r.request.map(Self.short) ?? "none") shown: \(why)")
        forget(); phase = .failed(why)
        adopt()   // a Control recording that started meanwhile is shown over the failure, as on a state note
    }

    func resultReady() {
        guard awaiting, let store, let r = Self.answer(store, for: request?.id) else {
            if !awaiting { recoverPending() }
            return
        }
        if let f = r.failure { showFailure(r, f, store: store); return }
        guard let host, let req = request, targetsCurrentField(req) else {
            // The field changed: never insert into a different document. The text stays in History and the pending result until it expires.
            store.appendKeyboardLog("answer for \((request?.id).map(Self.short) ?? "none") not shown: \(host == nil ? "keyboard closed" : "field changed")")
            forget()
            adopt()   // a Control recording running now can still be shown and controlled here
            return
        }
        if req.adopted == true, !confirmed { confirmationText = r.cleaned; phase = .confirm; return }
        insert(r, request: req, store: store)
    }

    /// Confirms insertion of a result whose target field the keyboard adopted without knowing it at the start.
    func confirmInsert() {
        guard let store, let r = Self.answer(store, for: request?.id), let req = request, let host, targetsCurrentField(req) else {
            forget(); return
        }
        if let f = r.failure { showFailure(r, f, store: store); return }
        confirmed = true
        insert(r, request: req, store: store)
    }

    func confirmDiscard() {
        guard let store else { forget(); return }
        if let req = request {
            store.appendKeyboardLog("discarded \(Self.short(req.id))")
            if let p = store.pending, p.request == req.id {
                // Discard is a release too: tell the app the retained recording can go.
                store.writeAck(DeliveryAck(request: req.id, result: p.id))
                store.pending = nil
                Darwin.post(Murmur.Note.resultDelivered)
            }
            if store.request?.id == req.id { store.request = nil }
        }
        forget()
        adopt()   // the next Control recording, if one started meanwhile
    }

    private func insert(_ r: DictationResult, request req: KeyboardRequest, store: SharedStore) {
        guard let host else { return }
        let lead = (host.contextBeforeInput?.last).map { $0.isWhitespace ? "" : " " } ?? ""
        host.insertText(lead + r.cleaned)
        undo = Undo(typed: lead + r.cleaned, rawTyped: lead + r.raw)
        // Acknowledge the immutable request/result pair so the app can release its recovery copy.
        store.writeAck(DeliveryAck(request: req.id, result: r.id))
        store.pending = nil
        if store.request?.id == req.id { store.request = nil }
        store.appendKeyboardLog("inserted \(Self.short(req.id))")
        forget()
        Darwin.post(Murmur.Note.resultDelivered)
        Haptics.success()
        adopt()   // a Control recording that started while this one was being delivered is shown now
    }

    // MARK: Keys

    /// The keys work on the idle screen only, whoever calls them (VoiceOver included).
    func type(_ s: String) { guard phase == .keys else { return }; undo = nil; host?.insertText(s) }
    func backspace() { guard phase == .keys else { return }; undo = nil; host?.deleteBackward() }

    private var deleteRepeat: Task<Void, Never>?
    /// Delete key down: one character now, then one every `interval` after `delay` until `deleteUp()`, like the
    /// system delete key. It also ends on its own when the keyboard loses its field or moves to another one.
    func deleteDown(delay: TimeInterval = 0.4, interval: TimeInterval = 0.08) {
        guard deleteRepeat == nil, phase == .keys else { return }
        let field = self.field
        backspace()
        deleteRepeat = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            while !Task.isCancelled, let self, self.field == field {
                self.backspace()
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }
    func deleteUp() { deleteRepeat?.cancel(); deleteRepeat = nil }

    // MARK: Host

    func nextKeyboard() { host?.nextKeyboard() }

    func undoTapped() {
        guard let u = undo, let host, host.contextBeforeInput?.hasSuffix(u.typed) == true else { undo = nil; return }
        for _ in u.typed { host.deleteBackward() }
        host.insertText(u.rawTyped)
        undo = nil
        Haptics.light()
    }

    func refreshUndo() {
        guard let u = undo else { return }
        if host?.contextBeforeInput?.hasSuffix(u.typed) != true { undo = nil }
    }
}

struct KeyboardSeen: Codable { var seen: Bool; var fullAccess: Bool }

enum Haptics {
    static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func medium() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warn() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}
