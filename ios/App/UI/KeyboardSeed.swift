#if DEBUG
import UIKit

/// UI-test only (`-uitest -kbseed <state>`): writes the App Group files the real keyboard extension reads, so a UI test
/// can open the extension in a host app in a known state. States: `clear` (idle, Murmur off), `ready` (idle, ready in
/// the background), `recording` (a recording the keyboard adopts), `confirm-short` and `confirm-long` (a saved
/// dictation the keyboard offers with "Insert this dictation?"). `-goback` opens the go-back screen.
enum KeyboardSeed {
    static let shortText = "See you at noon."
    static let longText = "The order shipped this morning and should arrive on Thursday. The tracking page updates once a day, so the status may lag behind. If the box is damaged, take a photo before opening it and reply to this message with the order number. Returns are free for thirty days, and the label is in the box. Thank you for your patience while the warehouse caught up after the holiday rush."

    @MainActor static func applyFromLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        guard AppEnv.uitest else { return }
        // `-goback`: the screen shown after the keyboard opened Murmur.
        if args.contains("-goback") { ListeningSession.shared.cameFromKeyboard = true }
        // `-activitystate`: the Live Activity's content in one state, drawn with the Control Center switch on.
        if args.contains("-activitystate") { ColdStartFeature.setEnabled(true) }
        // `-homestate recording|processing|listening|off`: Home in a given session state without audio or models.
        if let i = args.firstIndex(of: "-homestate"), args.indices.contains(i + 1) {
            _ = ListeningSession.shared
            switch args[i + 1] {
            case "recording": ListeningSession.shared.debugUITestEnter(.dictating)
            case "processing": ListeningSession.shared.debugUITestEnter(.processing)
            case "listening": ListeningSession.shared.debugUITestEnter(.listening)
            default: ListeningSession.shared.debugUITestEnter(.off)
            }
        }
        // `-recordings N`: N recordings without text, newest first 4, 8, 12… seconds long, and an engine that gives them text.
        // `-notinhistory M`: the newest M of them did give their text, but History could not be saved.
        try? FileManager.default.removeItem(at: AppEnv.recordings)
        if let i = args.firstIndex(of: "-recordings"), args.indices.contains(i + 1), let count = Int(args[i + 1]) {
            let missing = args.firstIndex(of: "-notinhistory").flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil } ?? 0
            seedRecordings(count, notInHistory: missing)
            DictationPipelines.current = RecoveredPipeline()
        }
        guard let i = args.firstIndex(of: "-kbseed"), args.indices.contains(i + 1) else { return }
        // The session writes its own (off) state when it is created: create it first so the seed is what stays.
        _ = ListeningSession.shared
        apply(args[i + 1], store: SharedStore())
        // The keyboard shows Ready only while the app answers its ping: hold background time so it still can from there.
        if args[i + 1] == "ready" { DispatchQueue.main.async { _ = UIApplication.shared.beginBackgroundTask(expirationHandler: nil) } }
    }

    private struct RecoveredPipeline: DictationPipeline {
        func run(samples: [Float], style: Style) async throws -> DictationResult { DictationResult(raw: shortText, cleaned: shortText, style: style) }
    }

    @MainActor private static func seedRecordings(_ count: Int, notInHistory: Int) {
        let archive = RecordingArchive(directory: AppEnv.recordings)
        for n in 0..<count {
            guard let (id, file) = try? archive.create() else { continue }
            try? file.write(contentsOf: Data(count: (n + 1) * 4 * Int(MicCapture.sampleRate) * MemoryLayout<Float>.size))
            try? file.close()
            try? archive.markComplete(id)
            if n < notInHistory { try? archive.markNotInHistory(id) }
            try? FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(Double(-n) * 3_600)], ofItemAtPath: archive.path(id).path)
        }
        ListeningSession.shared.refreshRecovery()
    }

    static func apply(_ state: String, store: SharedStore, now: Date = Date()) {
        store.request = nil; store.pending = nil; store.failure = nil; store.command = nil; store.stopCommand = nil; store.waveform = nil
        var session = SessionState()
        session.style = store.session.style
        switch state {
        case "ready":
            session.listening = true; session.speechReadiness = .ready; session.updatedAt = now
        case "recording":
            let id = UUID()
            store.request = KeyboardRequest(id: id, field: nil)
            session.listening = true; session.dictating = true; session.request = id; session.speechReadiness = .ready; session.updatedAt = now
        case "confirm-short", "confirm-long":
            let id = UUID()
            store.request = KeyboardRequest(id: id, field: nil, goBack: true)
            let text = state == "confirm-short" ? shortText : longText
            var result = DictationResult(raw: text, cleaned: text, style: session.style)
            result.request = id; result.at = now
            store.pending = result
        default: break
        }
        store.session = session
    }
}
#endif
