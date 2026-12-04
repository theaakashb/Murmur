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

    enum Phase { case keys, talking, processing, off, setup }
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
    }

    func detach(_ c: UIInputViewController) {
        guard controller === c else { return }
        controller = nil
        awaiting = false
        phase = .keys
    }

    // MARK: Mic and panel

    func micTapped() {
        guard let store, hasFullAccess else { phase = .setup; return }
        let s = store.session
        guard s.listening, s.expiresAt.map({ $0 > Date() }) ?? true else { openApp(); return }
        awaiting = true; sawDictating = false; startedAt = Date()
        levels = [Float](repeating: 0, count: 7)
        phase = .talking; undo = nil
        Haptics.medium()
        Darwin.post(Murmur.Note.startDictation)
        // The app may have been killed while the file still says "listening".
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.awaiting, self.phase == .talking, !self.sawDictating else { return }
            Darwin.post(Murmur.Note.cancelDictation)
            self.awaiting = false; self.phase = .off
        }
    }

    /// Hop: open only our own containing app, only on this explicit tap, via the public UIApplication.open reached through the responder chain.
    /// App Review 4.4.1 risk: keyboards must not launch other apps; reviewers may read this as a violation.
    /// The no-hop alternative is the "Listening is off. Open Murmur to start." panel alone (set phase = .off here instead of opening).
    private func openApp() {
        var r: UIResponder? = controller
        while let n = r?.next, !(n is UIApplication) { r = n }
        guard let app = r?.next as? UIApplication, let url = URL(string: "\(Murmur.urlScheme)://listen") else { phase = .off; Haptics.warn(); return }
        app.open(url, options: [:]) { [weak self] ok in
            DispatchQueue.main.async { if !ok { self?.phase = .off; Haptics.warn() } }
        }
    }

    func finishTapped() { Haptics.medium(); Darwin.post(Murmur.Note.finishDictation); phase = .processing }
    func cancelTapped() { Haptics.light(); Darwin.post(Murmur.Note.cancelDictation); awaiting = false; phase = .keys }
    func dismissPanel() { Haptics.light(); awaiting = false; phase = .keys }

    func setStyle(_ s: Style) {
        style = s
        guard let store else { return }
        var v = store.session; v.style = s; store.session = v
    }

    private func sessionChanged() {
        guard let s = store?.session else { return }
        switch phase {
        case .talking:
            if s.dictating { sawDictating = true }
            if sawDictating, !s.listening { awaiting = false; phase = .keys; return }
            if sawDictating, !s.dictating { phase = .processing; return }
            levels.removeFirst(); levels.append(s.level)
        case .keys: style = s.style
        default: break
        }
    }

    private func resultReady() {
        guard awaiting, var store, let r = store.pending, let proxy = controller?.textDocumentProxy else { return }
        awaiting = false
        let lead = (proxy.documentContextBeforeInput?.last).map { $0.isWhitespace ? "" : " " } ?? ""
        proxy.insertText(lead + r.cleaned)
        undo = Undo(typed: lead + r.cleaned, rawTyped: lead + r.raw)
        store.write(r.id.uuidString, "delivered-\(r.id.uuidString).json")
        store.pending = nil
        Darwin.post(Murmur.Note.resultDelivered)
        phase = .keys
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
