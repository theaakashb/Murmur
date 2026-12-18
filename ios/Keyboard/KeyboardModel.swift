import SwiftUI
import UIKit

extension Style {
    var chipTitle: String {
        switch self { case .strict: return "Natural"; case .polish: return "Polish"; case .professional: return "Professional" }
    }
}

/// The field the keyboard types into, so the model can be driven by a fake host in tests.
@MainActor
protocol KeyboardHost: AnyObject {
    var hasFullAccess: Bool { get }
    var documentIdentifier: UUID? { get }
    var contextBeforeInput: String? { get }
    func insertText(_ text: String)
    func deleteBackward()
    func nextKeyboard()
    func openContainingApp(_ url: URL, completion: @escaping (Bool) -> Void)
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

    enum Phase: Equatable { case keys, talking, processing, confirm, off, setup, failed(String) }
    struct Undo { var typed: String; var rawTyped: String }

    @Published var phase = Phase.keys
    @Published var symbols = false
    @Published var style = Style.polish
    @Published var levels = [Float](repeating: 0, count: 7)
    @Published var undo: Undo?
    @Published var hasFullAccess = false
    @Published var confirmationText = ""
    private(set) var startedAt = Date()

    private weak var host: (any KeyboardHost)?
    private var store: SharedStore?
    private var awaiting = false
    private var confirmed = false              // the user confirmed inserting into a field the keyboard adopted
    private var request: KeyboardRequest?   // survives detach: the text goes in only if the user comes back to the same field
    private var timeout: DispatchWorkItem?
    static let processingTimeout: TimeInterval = 90
    /// How old the app's session heartbeat may be before a request in session.json is treated as abandoned.
    static let sessionFreshness: TimeInterval = 5
    private var sawDictating = false

    init() {
        Darwin.observe(Murmur.Note.stateChanged) { [weak self] in Task { @MainActor in self?.sessionChanged() } }
        Darwin.observe(Murmur.Note.resultReady) { [weak self] in Task { @MainActor in self?.resultReady() } }
    }

    func attach(_ c: UIInputViewController) {
        attach(host: c, store: c.hasFullAccess ? SharedStore() : nil)
    }

    /// Internal seam: tests attach a fake host and an isolated store instead of the App Group container.
    func attach(host: any KeyboardHost, store injected: SharedStore?) {
        self.host = host
        hasFullAccess = host.hasFullAccess
        // Without Full Access the App Group container is unavailable: never touch the store.
        store = injected
        // Tell the app (onboarding) the keyboard loaded. Needs the container, which may be missing without Full Access.
        if let store {
            store.write(KeyboardSeen(seen: true, fullAccess: hasFullAccess), "keyboard.json")
        } else if let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Murmur.appGroup) {
            SharedStore(dir: dir).write(KeyboardSeen(seen: true, fullAccess: hasFullAccess), "keyboard.json")
        }
        if let s = store?.session, phase == .keys { style = s.style }
        if phase == .setup, hasFullAccess { phase = .keys }
        if awaiting, let r = request {
            if r.field == host.documentIdentifier { resultReady() }   // same field: insert if the answer is already there
            else {
                // Other field: finish the app's recording for this request, then forget it here.
                if phase == .talking, let store {
                    store.command = KeyboardCommand(request: r.id, finish: true)
                    Darwin.post(Murmur.Note.finishDictation)
                }
                forget()                                               // it stays in History only
            }
        }
        adopt()
        recoverPending()
    }

    func detach(_ c: UIInputViewController) {
        guard let h = host, (h as AnyObject) === c else { return }
        host = nil   // a dictation in flight keeps going; attach() decides what to do with its text
    }

    private func forget() {
        awaiting = false; confirmed = false; request = nil; timeout?.cancel(); timeout = nil
        phase = .keys
    }

    /// The app answered nothing in time: say so instead of spinning.
    private func armTimeout() {
        timeout?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.awaiting, case .processing = self.phase else { return }
            if self.store?.pending?.request == self.request?.id { self.resultReady(); return }
            self.awaiting = false; self.request = nil
            self.phase = .failed("Murmur did not answer. Check History.")
        }
        timeout = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.processingTimeout, execute: w)
    }

    // MARK: Mic and panel

    func micTapped() {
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
                Haptics.warn(); phase = .failed("Murmur is already recording."); return
            }
        }
        let req = KeyboardRequest(id: UUID(), field: host?.documentIdentifier)
        request = req; store.request = req
        awaiting = true; confirmed = false; sawDictating = false; startedAt = Date()
        levels = [Float](repeating: 0, count: 7)
        phase = .talking; undo = nil
        Haptics.medium()
        Darwin.post(Murmur.Note.startDictation)
        // The app may have been killed while the file still says "listening".
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.awaiting, self.phase == .talking, !self.sawDictating else { return }
            if let store = self.store, let req = self.request { store.command = KeyboardCommand(request: req.id, finish: false) }
            Darwin.post(Murmur.Note.cancelDictation)
            self.forget(); self.openApp()   // same as a tap with listening off: open Murmur, not a dead-end panel
        }
    }

    /// Hop: open only our own containing app, only on this explicit tap, via the public UIApplication.open reached through the responder chain.
    /// App Review 4.4.1 risk: keyboards must not launch other apps; reviewers may read this as a violation.
    /// The no-hop alternative is the "Listening is off. Open Murmur to start." panel alone (set phase = .off here instead of opening).
    private func openApp() {
        guard let url = URL(string: "\(Murmur.urlScheme)://listen"), let host else { phase = .off; Haptics.warn(); return }
        host.openContainingApp(url) { [weak self] ok in
            guard !ok else { return }
            self?.phase = .off; Haptics.warn()
        }
    }

    func finishTapped() {
        guard let store, let req = request else { return }
        store.command = KeyboardCommand(request: req.id, finish: true)
        Haptics.medium(); Darwin.post(Murmur.Note.finishDictation); phase = .processing; armTimeout()
    }
    func cancelTapped() {
        if let store, let req = request { store.command = KeyboardCommand(request: req.id, finish: false) }
        Haptics.light(); Darwin.post(Murmur.Note.cancelDictation); forget()
    }
    func dismissPanel() { Haptics.light(); forget() }

    func setStyle(_ s: Style) {
        style = s
        guard let store else { return }
        var v = store.session; v.style = s; store.session = v
    }

    func sessionChanged() {
        guard let s = store?.session else { return }
        switch phase {
        case .talking:
            if s.dictating, s.request != request?.id { forget(); phase = .failed("Murmur is already recording."); return }
            if s.dictating { sawDictating = true }
            if sawDictating, !s.listening { forget(); return }
            if sawDictating, !s.dictating { phase = .processing; armTimeout(); return }
            levels.removeFirst(); levels.append(s.level)
        case .keys: style = s.style; adopt(); recoverPending()
        case .off: adopt(); recoverPending()
        default: break
        }
    }

    /// A recording the user started in the app, or from a system Control, with no field known yet:
    /// show it here and put its text in this field.
    private func adopt() {
        guard !awaiting, let store, let host, let field = host.documentIdentifier, phase == .keys || phase == .off else { return }
        let s = store.session
        guard var r = store.request, r.field == nil, s.request == r.id else { return }
        if !s.dictating {
            // Recording already finished and is processing: wait for its result like a request the keyboard started.
            guard let seen = s.updatedAt, Date().timeIntervalSince(seen) < Self.sessionFreshness else { return }
        }
        r.field = field
        r.adopted = true   // the target field was not known when recording started: ask before inserting
        request = r; store.request = r
        awaiting = true; confirmed = false; sawDictating = true; startedAt = r.at
        levels = [Float](repeating: 0, count: 7)
        undo = nil
        if s.dictating { phase = .talking } else { phase = .processing; armTimeout() }
    }

    /// A result that arrived while this extension was not alive (or for a field the user has come back to):
    /// insert it only into the document that asked, while it is still fresh.
    private func recoverPending() {
        guard !awaiting, let store, let host, phase == .keys || phase == .off else { return }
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
            if r.failure != nil {
                // A recording started from a system Control that produced no text: show why, then forget its request.
                request = req; awaiting = true; confirmed = false; phase = .processing
                resultReady()
                if store.request?.id == req.id { store.request = nil }
                return
            }
            // A recording started from a system Control while no field was known: adopt this field and ask before inserting.
            guard let field = host.documentIdentifier else { return }
            req.field = field; req.adopted = true
            store.request = req
        }
        guard let field = req.field, field == host.documentIdentifier else { return }   // other field: leave it until it expires
        request = req; awaiting = true; confirmed = false
        phase = .processing
        resultReady()
    }

    func resultReady() {
        guard awaiting, let store, let r = store.pending, r.request == request?.id else {
            if !awaiting { recoverPending() }
            return
        }
        if let f = r.failure { forget(); phase = .failed(f); store.pending = nil; return }
        guard let host, let req = request, let field = req.field, field == host.documentIdentifier else {
            // The field changed: never insert into a different document. The text stays in History and the pending result until it expires.
            forget()
            return
        }
        if req.adopted == true, !confirmed { confirmationText = r.cleaned; phase = .confirm; return }
        insert(r, request: req, store: store)
    }

    /// Confirms insertion of a result whose target field the keyboard adopted without knowing it at the start.
    func confirmInsert() {
        guard let store, let r = store.pending, r.request == request?.id, let req = request, let host, req.field == host.documentIdentifier else {
            forget(); return
        }
        if let f = r.failure { forget(); phase = .failed(f); store.pending = nil; return }
        confirmed = true
        insert(r, request: req, store: store)
    }

    func confirmDiscard() {
        guard let store else { forget(); return }
        if let req = request {
            if let p = store.pending, p.request == req.id {
                // Discard is a release too: tell the app the retained recording can go.
                store.writeAck(DeliveryAck(request: req.id, result: p.id))
                store.pending = nil
                Darwin.post(Murmur.Note.resultDelivered)
            }
            if store.request?.id == req.id { store.request = nil }
        }
        forget()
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
        forget()
        Darwin.post(Murmur.Note.resultDelivered)
        Haptics.success()
    }

    // MARK: Typing

    func type(_ s: String) { undo = nil; host?.insertText(s) }
    func backspace() { undo = nil; host?.deleteBackward() }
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
