// AppController: the glue between the app and meetings (configuration, notes, starting a meeting).
import AppKit

extension AppController {
    // MARK: Meeting notes

    /// Meetings are stored in `history/meetings`, their chunk audio in `retry-audio/meetings` and kept audio in
    /// `meeting-audio`, so History's retention and Delete All Data cover them. They transcribe on this Mac only.
    func configureMeetings(_ locations: MurmurDataLocations) {
        let recorder = meetingRecorder
        // Without the helper and manifest (the UI fixture, or a build without them) the recorder cannot transcribe.
        var local: MeetingRecorder.LocalTranscription?
        if environment.runsHelper, let runtime = helperRuntime {
            // Each chunk reads the meeting model now: a change applies from the next chunk.
            let helperFor: @MainActor (AppController) -> (URL, DictationLanguages.LocalModel, WarmRunner)? = { controller in
                let model = controller.meetingSpeechModel
                guard let path = controller.speechModelPath(for: model) else { return nil }
                return (URL(fileURLWithPath: path), model, model == controller.requiredSpeechModel ? controller.warm : controller.meetingWarm)
            }
            local = .init(
                transcribe: { [weak self] url, done in
                    // The pump calls this from helper queues; settings are read on the main thread.
                    DispatchQueue.main.async {
                    guard let self, let (models, model, warm) = helperFor(self) else { done(nil); return }
                    runtime.launch(models: models, model: model, qos: .utility) { launch in
                        guard let launch else { done(nil); return }
                        warm.transcribe(url, helper: runtime.helper, launch: launch) { done(HelperWire.Answer(line: $0)?.text) }
                    }
                    }
                },
                transcribeTimed: { [weak self] url, done in
                    // The pump calls this from helper queues; settings are read on the main thread.
                    DispatchQueue.main.async {
                    guard let self, let (models, model, warm) = helperFor(self) else { done(nil); return }
                    runtime.launch(models: models, model: model, qos: .utility) { launch in
                        guard let launch else { done(nil); return }
                        // Only Parakeet English gives word times; the multilingual models give whole lines, assigned like cloud lines.
                        guard model == .parakeetEnglish else {
                            warm.transcribe(url, helper: runtime.helper, launch: launch) { line in done(HelperWire.Answer(line: line)?.text.map { ChunkText(text: $0) }) }
                            return
                        }
                        warm.transcribeTimed(url, helper: runtime.helper, launch: launch) { line in
                            let answer = HelperWire.Answer(line: line)
                            guard let text = answer?.text else { done(nil); return }
                            done(ChunkText(text: text, words: answer?.words))
                        }
                    }
                    }
                },
                helper: runtime.helper)
        }
        recorder.wire(.init(
            store: try? MeetingStore(directory: locations.meetings),
            audioRoot: locations.meetingAudio,
            keptAudio: (locations.keptAudio, { [weak self] in self?.keepMeetingAudio ?? false }),
            persists: appliedHistoryMode.persistsTranscripts,
            applyDictionary: { [weak self] text in self?.processing?.dictionary.apply(to: text) ?? text },
            notesRoute: { [weak self] in self?.meetingNotesRoute },
            notesWriter: { [weak self] meeting, kind in
                guard let self else { throw NotesFailure.failed("Murmur is closing.") }
                return try await self.writeMeetingNotes(meeting, kind: kind)
            },
            verifySpeakerModel: speakerSettings.verifyModel,
            local: local))
        recorder.onLiveChange = { [weak self] in self?.updateMenu?(); self?.meetingPanelChanged?() }
        recorder.onNotesChoiceNeeded = { [weak self] in self?.screenRequest = .meetings; self?.openSettings?() }
        recorder.onNotesConsentNeeded = { [weak self] id, kind in
            guard let self, let meeting = self.meetingRecorder.meetings.first(where: { $0.id == id }) else { return }
            let body = MeetingConsent.body(transcription: meeting.transcribedBy == nil ? .local : .custom, notes: .customAPI)
            self.meetingConsent.show(source: meeting.source, body: body) { [weak self] acknowledged in
                if acknowledged { self?.meetingRecorder.notesConsentGiven(id, kind: kind) }
            }
        }
        speakerSettings.attach(recorder, runsHelper: environment.runsHelper, downloadsModels: environment.downloadsModels) { [weak self] in self?.isBusy ?? true }
    }
    /// The disclosure, volume and cost note for Cloud, or nil when no Custom Provider transcriber is configured.
    var meetingCustomNote: (disclosure: String, note: String)? {
        var routes = routeSettings; routes.transcription = .custom
        let plan = RoutePlan.make(routes, cleanupSendsText: false) { _ in nil }
        // Meetings send no dictionary terms, so the meeting disclosure never names dictionary spellings.
        guard let transcriber = plan.transcriber, !transcriber.meetingDisclosure.staysOnThisMac else { return nil }
        let disclosure = transcriber.meetingDisclosure
        return (disclosure.summary, MeetingRoute.customNote(provider: disclosure.provider.displayName, host: disclosure.destinationHost))
    }

    /// The applied routes with transcription on this Mac and cleanup on a notes route's provider, for meeting notes.
    private func notesRoutes(_ choice: CleanupChoice) -> RouteSettings {
        var routes = appliedRoutes; routes.transcription = .local; routes.cleanup = choice
        return routes
    }
    /// Stands in for a key where only the disclosure is built (Settings must not read the Keychain).
    private static let disclosureOnlyKey = APIKey("disclosure-only")

    /// The notes route's provider, built from the applied settings and the Keychain like cleanup's,
    /// or why it cannot run. Never falls back to another route.
    func meetingNotesProvider(_ route: MeetingNotesRoute) -> (provider: CleanupProvider?, refusal: String?) {
        switch route {
        case .none: return (nil, "Meeting notes are off. Choose a notes route in Settings → Meetings.")
        case .appleIntelligence:
            let apple = AppleCleanupProvider()
            return apple.status().map { (nil, $0.userMessage) } ?? (apple, nil)
        case .customAPI: break
        }
        let plan = routePlan(notesRoutes(.customAPI), cleanupSendsText: true)
        guard let cleaner = plan.cleaner else { return (nil, (plan.refusal ?? "\(route.label) is not set up.") + " Set it up under Advanced in Settings → Cleanup.") }
        // A whole meeting takes longer than a dictation: allow the longest wait each route permits.
        return (cleaner.forMeetingNotes(), nil)
    }

    /// Why a notes route cannot run, for Settings. Checks only that a key exists, so rendering never
    /// reads the Keychain; the key is read when notes are written.
    func meetingNotesSetupProblem(_ route: MeetingNotesRoute) -> String? {
        switch route {
        case .none: return nil
        case .appleIntelligence: return AppleCleanupProvider().status()?.userMessage
        case .customAPI:
            let plan = RoutePlan.make(notesRoutes(.customAPI), cleanupSendsText: true) { self.credentials.exists($0) ? Self.disclosureOnlyKey : nil }
            return plan.cleaner == nil ? (plan.refusal ?? "\(route.label) is not set up.") + " Set it up under Advanced in Settings → Cleanup." : nil
        }
    }

    /// Who receives the transcript on a notes route, for Settings and the first-Stop question.
    func meetingNotesDisclosure(_ route: MeetingNotesRoute) -> String {
        guard route == .customAPI else { return MeetingNotesRoute.disclosure(route, host: nil, local: true, retention: nil, audioToCustom: meetingTranscription == .custom) }
        let disclosure = RoutePlan.make(notesRoutes(.customAPI), cleanupSendsText: true) { _ in Self.disclosureOnlyKey }.stages.first
        let local = disclosure?.staysOnThisMac ?? false
        let warning = disclosure?.warning.map { " " + $0 } ?? ""
        return MeetingNotesRoute.disclosure(route, host: disclosure?.destinationHost, local: local, retention: (disclosure?.retentionNote ?? "") + warning, audioToCustom: meetingTranscription == .custom)
    }

    // MARK: Meeting languages and model

    /// The saved meeting languages, or the dictation languages until they are saved.
    var effectiveMeetingLanguages: [String] { meetingLanguages.isEmpty ? dictationLanguages : meetingLanguages }
    /// The smallest on-device model that covers every meeting language (the same rule as dictation).
    var meetingSpeechModel: DictationLanguages.LocalModel { DictationLanguages(codes: Set(effectiveMeetingLanguages))?.localModel ?? .parakeetEnglish }
    var meetingSpeechSlot: ModelSlot { self[keyPath: speechModelSlot(for: meetingSpeechModel)] }
    var meetingSpeechReady: Bool { meetingSpeechModel == .parakeetEnglish ? modelSlot.row.isReady : meetingSpeechSlot.row.isReady }


    /// Settings → Meetings → Advanced: one switch sends both meeting transcription and notes to the Custom Provider.
    var meetingsUseCustomProvider: Bool {
        get { meetingTranscription == .custom || meetingNotesRoute == .customAPI }
        set {
            meetingTranscription = newValue ? .custom : .local
            meetingNotesRoute = newValue ? .customAPI : (AppleSystemModel.status() == nil ? .appleIntelligence : MeetingNotesRoute.none)
        }
    }

    /// Writes notes for a finished meeting on the route chosen now.
    func writeMeetingNotes(_ meeting: Meeting, kind: NotesKind = .meeting) async throws -> MeetingNotesWriter.Outcome {
        let route = meetingNotesRoute ?? .none
        let built = meetingNotesProvider(route)
        guard let provider = built.provider else { throw NotesFailure.failed(built.refusal ?? "Notes could not be written.") }
        let name = route == .appleIntelligence ? "Apple Intelligence (on-device)" : provider.id.displayName
        let structured = route == .appleIntelligence
        return try await MeetingNotesWriter.write(meeting, route: route, routeName: name, structured: structured, kind: kind) { system, user in
            do { return structured ? try await AppleSystemModel.notes(system: system, user: user, kind: kind) : try await provider.cleanup(CleanupMessages(system: system, user: user)) }
            catch ProviderError.payloadTooLarge, ProviderError.outputTruncated { throw NotesFailure.tooLarge }
            catch let error as ProviderError { throw NotesFailure.failed(error.userMessage) }
            catch { throw NotesFailure.failed("Notes could not be written.") }
        }
    }

    /// Start from the Meetings page, Home or the menu bar. Meetings need the local model.
    func startMeeting(_ source: MeetingSource) {
        var custom: MeetingTranscriber?
        if meetingTranscription == .custom {
            // The configured Custom Provider transcriber with its existing key; an unconfigured one refuses, never falls back.
            var routes = appliedRoutes; routes.transcription = .custom
            let plan = routePlan(routes, cleanupSendsText: false)
            guard let provider = plan.transcriber else {
                meetingRecorder.message = (plan.refusal ?? "The cloud transcriber is not set up.") + " Set it up under Advanced in Settings → Transcription, or turn off the Custom Provider in Settings → Meetings."
                screenRequest = .meetings; openSettings?(); return
            }
            custom = MeetingTranscriber(name: provider.id.displayName) { url, done in
                Task {
                    switch await ProviderTranscription.run(provider: provider, audioFile: url) {
                    case .transcript(let text): done(.text(text))
                    case .noSpeech: done(.noSpeech)
                    case .failed, .cancelled: done(.failed)
                    }
                }
            }
        } else if !meetingSpeechReady {
            meetingRecorder.message = "Meetings transcribe on this Mac. Download \(meetingSpeechSlot.facts.displayName) in Settings → Meetings first."
            screenRequest = .meetings; openSettings?(); return
        }
        switch meetingRecorder.start(source, custom: custom) {
        case .started: break
        case .needsConsent(let pending):
            let sends = MeetingConsent.sendsToCustom(transcription: meetingTranscription, notes: meetingNotesRoute), keeps = meetingRecorder.keepsAudio
            meetingConsent.show(source: pending, body: MeetingConsent.body(transcription: meetingTranscription, notes: meetingNotesRoute, keepsAudio: keeps)) { [weak self] acknowledged in
                guard let self else { return }
                self.meetingRecorder.consentPending = nil
                if acknowledged { MeetingConsent.acknowledge(.standard, custom: sends, keepsAudio: keeps); self.startMeeting(pending) }
            }
        case .alreadyRecording, .failed:
            screenRequest = .meetings; openSettings?()
        }
    }
}
