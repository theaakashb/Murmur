// The documented `--test-audio` developer probe (app/README.md): runs the production pipeline on a synthetic file.
import AppKit

extension AppController {
    // Explicit developer check of the production pipeline, using a synthetic file
    // and an exact disposable destination. Never enabled during ordinary launch.
    func checkSavedAudio(_ audio: URL, expectedApp: String, completion: @escaping () -> Void) {
        // Canvas editors (Google Docs) expose no focused field; the frontmost app must still match.
        let focused = try? captureFocus()
        guard sessionAvailable, modelFilesAvailable(), let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == expectedApp, front.processIdentifier != getpid(), focused?.secure != true,
              focused == nil || focused?.pid == front.processIdentifier else {
            fputs("app-check=refused destination-or-model-unavailable\n", stderr); completion(); return
        }
        guard !isBusy, let retry else { completion(); return }
        let ownedAudio: URL
        do { ownedAudio = try copyProbeAudio(audio, into: retry) } catch {
            fputs("app-check=refused audio-copy-failed\n", stderr); completion(); return
        }
        // The probe is local only: it never sends audio or text to a provider.
        if let processing {
            var local = processing.settings; local.route = .local
            do { try processing.update(local, persist: false) }
            catch { fputs("app-check=refused local-settings-failed\n", stderr); completion(); return }
        }
        processing?.customCleaner = nil; processing?.engineCleaner = nil
        var probe = DictationSession(languages: .english, transcriber: nil)
        probe.destination = focused; probe.leadingSpace = intelligentLeadingSpace; probe.modelDirectory = modelDirectory
        probe.screen = screenForDestination(focused)
        dictation = probe; generation = UUID(); recoveryEntryID = nil
        transcribe(ownedAudio) { [weak self] in
            print("app-check=complete state=\(self?.phase.rawValue ?? "unknown")")
            fflush(stdout)
            // Stay up through the correction window so the probe can exercise learning.
            @MainActor func waitForWatch() {
                guard let self, self.watch != nil else { print("app-check=watch-ended"); fflush(stdout); completion(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { waitForWatch() } }
            }
            waitForWatch()
        }
    }
}

// Probe inputs belong to the caller; only the private copy follows retry cleanup.
func copyProbeAudio(_ audio: URL, into retry: RetryAudio) throws -> URL {
    let ownedAudio = try retry.create()
    do {
        let input = try FileHandle(forReadingFrom: audio)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: ownedAudio)
        defer { try? output.close() }
        while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty { try output.write(contentsOf: data) }
        try output.synchronize()
        return ownedAudio
    } catch { try? retry.delete(ownedAudio); throw error }
}
