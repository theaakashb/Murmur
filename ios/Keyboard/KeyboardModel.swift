import SwiftUI
import UIKit

extension Style {
    var chipTitle: String {
        switch self { case .faithful: return "Word for word"; case .strict: return "Strict"; case .polish: return "Tidied up"; case .professional: return "Professional" }
    }
}

/// Keyboard state. One instance per process so Darwin observers are registered once.
@MainActor
final class KeyboardModel: ObservableObject {
    static let shared = KeyboardModel()

    enum Phase: Equatable { case keys, talking, processing, off, setup, failed(String) }
    struct Undo { var typed: String; var rawTyped: String }

    @Published var phase = Phase.keys
    @Published var symbols = false
    @Published var style = Style.polish
    @Published var levels = [Float](repeating: 0, count: 7)
    @Published var undo: Undo?
    @Published var hasFullAccess = false
    private(set) var startedAt = Date()

    private weak var controller: UIInputViewController?
    private var store: SharedStore?
    private var awaiting = false
    private var request: KeyboardRequest?   // survives detach: the text goes in only if the user comes back to the same field
    private var timeout: DispatchWorkItem?
    static let processingTimeout: TimeInterval = 90
    private var sawDictating = false

    private init() {
        Darwin.observe(Murmur.Note.stateChanged) { Task { @MainActor in KeyboardModel.shared.sessionChanged() } }
        Darwin.observe(Murmur.Note.resultReady) { Task { @MainActor in KeyboardModel.shared.resultReady() } }
    }

    func attach(_ c: UIInputViewController) {
        controller = c
        hasFullAccess = c.hasFullAccess
        // Without Full Access the App Group container is unavailable: never touch the store.
        store = hasFullAccess ? SharedStore() : nil
        // Tell the app (onboarding) the keyboard loaded. Needs the container, which may be missing without Full Access.
        if let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Murmur.appGroup) {
            SharedStore(dir: dir).write(KeyboardSeen(seen: true, fullAccess: hasFullAccess), "keyboard.json")
        }
        if let s = store?.session, phase == .keys { style = s.style }
        if phase == .setup, hasFullAccess { phase = .keys }
        if awaiting, let r = request {
            if r.field == c.textDocumentProxy.documentIdentifier { resultReady() }   // same field: insert if the answer is already there
            else { if phase == .talking { Darwin.post(Murmur.Note.finishDictation) }; forget() }                                                          // other field: it stays in History only
        }
        adopt()
        if !awaiting, var s = store, s.pending != nil { s.pending = nil }              // never leave dictation text lying around
    }

    func detach(_ c: UIInputViewController) {
        guard controller === c else { return }
        controller = nil   // a dictation in flight keeps going; attach() decides what to do with its text
    }

    private func forget() {
        awaiting = false; request = nil; timeout?.cancel(); timeout = nil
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
        let s = store.session
        guard s.listening, s.expiresAt.map({ $0 > Date() }) ?? true else { openApp(); return }
        let req = KeyboardRequest(id: UUID(), field: controller?.textDocumentProxy.documentIdentifier)
        request = req; store.request = req
        awaiting = true; sawDictating = false; startedAt = Date()
        levels = [Float](repeating: 0, count: 7)
        phase = .talking; undo = nil
        Haptics.medium()
        Darwin.post(Murmur.Note.startDictation)
        // The app may have been killed while the file still says "listening".
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.awaiting, self.phase == .talking, !self.sawDictating else { return }
            Darwin.post(Murmur.Note.cancelDictation)
            self.forget(); self.openApp()   // same as a tap with listening off: open Murmur, not a dead-end panel
        }
    }

    /// Hop: open only our own containing app, only on this explicit tap, via the public UIApplication.open reached through the responder chain.
    /// App Review 4.4.1 risk: keyboards must not launch other apps; reviewers may read this as a violation.
    /// The no-hop alternative is the "Listening is off. Open Murmur to start." panel alone (set phase = .off here instead of opening).
    private func openApp() {
        var r: UIResponder? = controller
        while let n = r, !(n is UIApplication) { r = n.next }
        guard let app = r as? UIApplication, let url = URL(string: "\(Murmur.urlScheme)://listen") else { phase = .off; Haptics.warn(); return }
        app.open(url, options: [:]) { [weak self] ok in
            DispatchQueue.main.async { if !ok { self?.phase = .off; Haptics.warn() } }
        }
    }

    func finishTapped() { Haptics.medium(); Darwin.post(Murmur.Note.finishDictation); phase = .processing; armTimeout() }
    func cancelTapped() { Haptics.light(); Darwin.post(Murmur.Note.cancelDictation); forget() }
    func dismissPanel() { Haptics.light(); forget() }

    func setStyle(_ s: Style) {
        style = s
        guard let store else { return }
        var v = store.session; v.style = s; store.session = v
    }

    private func sessionChanged() {
        guard let s = store?.session else { return }
        switch phase {
        case .talking:
            if s.dictating, s.request != request?.id { forget(); phase = .failed("Murmur is already recording."); return }
            if s.dictating { sawDictating = true }
            if sawDictating, !s.listening { forget(); return }
            if sawDictating, !s.dictating { phase = .processing; armTimeout(); return }
            levels.removeFirst(); levels.append(s.level)
        case .keys: style = s.style; adopt()
        case .off: adopt()
        default: break
        }
    }

    /// A recording the user started in the app after the hop: show it here and put its text in this field.
    private func adopt() {
        guard !awaiting, let store, let c = controller, phase == .keys || phase == .off else { return }
        let s = store.session
        guard s.dictating, var r = store.request, r.field == nil, s.request == r.id else { return }
        r.field = c.textDocumentProxy.documentIdentifier
        request = r; store.request = r
        awaiting = true; sawDictating = true; startedAt = r.at
        levels = [Float](repeating: 0, count: 7)
        phase = .talking; undo = nil
    }

    private func resultReady() {
        guard awaiting, var store, let r = store.pending, r.request == request?.id, let proxy = controller?.textDocumentProxy else { return }
        if let f = r.failure { forget(); phase = .failed(f); store.pending = nil; return }
        forget()
        let lead = (proxy.documentContextBeforeInput?.last).map { $0.isWhitespace ? "" : " " } ?? ""
        proxy.insertText(lead + r.cleaned)
        undo = Undo(typed: lead + r.cleaned, rawTyped: lead + r.raw)
        store.write(r.id.uuidString, "delivered-\(r.id.uuidString).json")
        store.pending = nil
        Darwin.post(Murmur.Note.resultDelivered)
        Haptics.success()
    }

    // MARK: Typing

    func type(_ s: String) { undo = nil; controller?.textDocumentProxy.insertText(s) }
    func backspace() { undo = nil; controller?.textDocumentProxy.deleteBackward() }
    func nextKeyboard() { controller?.advanceToNextInputMode() }

    func undoTapped() {
        guard let u = undo, let p = controller?.textDocumentProxy, p.documentContextBeforeInput?.hasSuffix(u.typed) == true else { undo = nil; return }
        for _ in u.typed { p.deleteBackward() }
        p.insertText(u.rawTyped)
        undo = nil
        Haptics.light()
    }

    func refreshUndo() {
        guard let u = undo else { return }
        if controller?.textDocumentProxy.documentContextBeforeInput?.hasSuffix(u.typed) != true { undo = nil }
    }
}

struct KeyboardSeen: Codable { var seen: Bool; var fullAccess: Bool }

enum Haptics {
    static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func medium() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warn() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}
