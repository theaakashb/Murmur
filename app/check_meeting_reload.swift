// A meetings store that cannot be read must not cost any meeting its kept audio, and Custom notes wait for their consent.
import Foundation

nonisolated(unsafe) var failures = 0
func check(_ condition: @autoclosure () throws -> Bool, _ name: String) {
    if (try? condition()) == true { print("ok   \(name)") } else { failures += 1; print("FAIL \(name)") }
}

@main enum MeetingReloadChecks {
    @MainActor static func main() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("murmur-meeting-reload-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let dir = base.appendingPathComponent("history/meetings", isDirectory: true)
        let store = try MeetingStore(directory: dir)
        let audioRoot = base.appendingPathComponent("retry-audio/meetings", isDirectory: true)
        let keptRoot = base.appendingPathComponent("meeting-audio", isDirectory: true)
        /// A meeting's kept audio, as if already compressed.
        func keep(_ id: String) throws -> URL {
            try fm.createDirectory(at: keptRoot, withIntermediateDirectories: true)
            let url = KeptAudio.compressed(keptRoot, meeting: id)
            try Data([1]).write(to: url)
            return url
        }

        var meeting = Meeting(id: UUID().uuidString, recordedAt: Date(), source: MeetingSource(name: "Zoom", bundleID: "us.zoom.xos"))
        meeting.finished = true
        try store.save(meeting)
        let chunk = MeetingAudio.folder(audioRoot, meeting: meeting.id).appendingPathComponent(MeetingAudio.name(.me, start: 0))
        try fm.createDirectory(at: chunk.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: chunk)
        let audio = try keep(meeting.id)

        let recorder = MeetingRecorder(defaults: UserDefaults(suiteName: "murmur-meeting-reload-\(UUID().uuidString)")!)
        recorder.wire(.init(store: store, audioRoot: audioRoot, keptAudio: (keptRoot, { false }), persists: true, applyDictionary: { $0 }, notesRoute: { nil },
                            notesWriter: { _, _ in throw NotesFailure.failed("unused") }, verifySpeakerModel: { false },
                            local: .init(transcribe: { _, done in done(nil) }, transcribeTimed: { _, done in done(nil) }, helper: base)))
        check(recorder.meetings.map(\.id) == [meeting.id] && fm.fileExists(atPath: chunk.path) && recorder.kept == [meeting.id: 1], "a readable store keeps the meeting and its audio")

        // The store directory becomes a plain file: reading it fails.
        try fm.removeItem(at: dir)
        try Data().write(to: dir)
        check((try? store.meetings()) == nil, "the stand-in store cannot be read")
        recorder.reload()
        check(fm.fileExists(atPath: chunk.path) && fm.fileExists(atPath: audio.path), "a failed read leaves the kept audio in place")
        check(recorder.meetings.map(\.id) == [meeting.id], "a failed read keeps the meetings already loaded")

        // A successful read that finds no meetings does purge.
        try fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        recorder.reload()
        check(recorder.meetings.isEmpty && !fm.fileExists(atPath: chunk.path) && !fm.fileExists(atPath: audio.path) && recorder.kept.isEmpty, "a successful read of no meetings still purges audio")

        // A launch whose first read fails: the recorder holds no meetings, yet nothing may be purged against that.
        let kept = Meeting(id: UUID().uuidString, recordedAt: Date(), source: MeetingSource(name: "Zoom", bundleID: "us.zoom.xos"))
        let chunk2 = MeetingAudio.folder(audioRoot, meeting: kept.id).appendingPathComponent(MeetingAudio.name(.me, start: 0))
        try fm.createDirectory(at: chunk2.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: chunk2)
        let audio2 = try keep(kept.id)
        try fm.removeItem(at: dir)
        try Data().write(to: dir)
        let launch = MeetingRecorder(defaults: UserDefaults(suiteName: "murmur-meeting-reload-\(UUID().uuidString)")!)
        launch.wire(.init(store: store, audioRoot: audioRoot, keptAudio: (keptRoot, { false }), persists: true, applyDictionary: { $0 }, notesRoute: { nil },
                          notesWriter: { _, _ in throw NotesFailure.failed("unused") }, verifySpeakerModel: { false },
                          local: .init(transcribe: { _, done in done(nil) }, transcribeTimed: { _, done in done(nil) }, helper: base)))
        check(launch.loadFailed && launch.meetings.isEmpty, "a failed first read is remembered")
        launch.purge(cutoff: nil)
        launch.purge(cutoff: Date())
        check(fm.fileExists(atPath: chunk2.path) && fm.fileExists(atPath: audio2.path), "purging after a failed first read keeps every meeting's audio")
        try fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        launch.reload()
        check(!launch.loadFailed && !fm.fileExists(atPath: chunk2.path), "the next successful read clears the failure and purges again")

        // With History off the saved meetings are not in memory: their kept audio stays, and only audio without a meeting on disk goes
        // (a restored backup with History off leaves such audio). Without a readable store nothing is deleted.
        try store.save(kept)
        let saved = try keep(kept.id)
        for (store, persists) in [(store, false), (nil, true)] as [(MeetingStore?, Bool)] {
            let off = MeetingRecorder(defaults: UserDefaults(suiteName: "murmur-meeting-reload-\(UUID().uuidString)")!)
            off.wire(.init(store: store, audioRoot: audioRoot, keptAudio: (keptRoot, { true }), persists: persists, applyDictionary: { $0 }, notesRoute: { nil },
                           notesWriter: { _, _ in throw NotesFailure.failed("unused") }, verifySpeakerModel: { false }, local: nil))
            let orphan = try keep(UUID().uuidString)
            off.purge(cutoff: Date().addingTimeInterval(-30 * 86400))
            check(fm.fileExists(atPath: saved.path) && !off.keepsAudio, persists ? "without a store no kept audio is deleted or added" : "with History off a saved meeting's audio stays and none is added")
            check(fm.fileExists(atPath: orphan.path) == persists, persists ? "without a store audio without a meeting stays too" : "with History off audio without a meeting on disk is deleted")
            if !persists {
                try fm.removeItem(at: dir); try Data().write(to: dir)
                off.purge(cutoff: Date())
                check(fm.fileExists(atPath: saved.path), "with History off and an unreadable store no kept audio is deleted")
                try fm.removeItem(at: dir); try fm.createDirectory(at: dir, withIntermediateDirectories: true); try store?.save(kept)
            }
        }
        try store.delete(kept.id)

        // With History off saved meetings still expire on their date, with their kept audio: after a restart, when `meetings` does
        // not list them, and when History was turned off since the launch. Turning it off deletes nothing.
        let month = Date().addingTimeInterval(-30 * 86400)
        for restarted in [true, false] {
            func save(days: Double, wav: Bool = false) throws -> (id: String, files: [URL]) {
                var meeting = Meeting(id: UUID().uuidString, recordedAt: Date().addingTimeInterval(-days * 86400), source: MeetingSource(name: "Zoom", bundleID: "us.zoom.xos"))
                meeting.finished = true
                try store.save(meeting)
                let audio = try keep(meeting.id)
                // What a crash leaves is still uncompressed.
                if wav { try fm.moveItem(at: audio, to: KeptAudio.wav(keptRoot, meeting: meeting.id)) }
                return (meeting.id, [dir.appendingPathComponent(meeting.id + ".json"), wav ? KeptAudio.wav(keptRoot, meeting: meeting.id) : audio])
            }
            func present(_ files: [URL]) -> Int { files.filter { fm.fileExists(atPath: $0.path) }.count }
            // Only after a restart: with History on, launching compresses a WAV, and this one is no real audio.
            let old = try save(days: 40), crashed = try save(days: 40, wav: restarted), recent = try save(days: 1)
            let off = MeetingRecorder(defaults: UserDefaults(suiteName: "murmur-meeting-expiry-\(UUID().uuidString)")!)
            off.wire(.init(store: store, audioRoot: audioRoot, keptAudio: (keptRoot, { true }), persists: !restarted, applyDictionary: { $0 }, notesRoute: { nil },
                           notesWriter: { _, _ in throw NotesFailure.failed("unused") }, verifySpeakerModel: { false }, local: nil))
            if !restarted { off.persists = false; off.reload() }
            let name = restarted ? "after a restart with History off" : "after turning History off"
            off.purge(cutoff: nil)
            check(off.meetings.isEmpty == restarted && present(old.files + crashed.files + recent.files) == 6, "\(name) saved meetings and their audio stay until they expire")
            check(try off.expired(cutoff: month) == [old.id, crashed.id], "\(name) the expired meetings are counted before they are deleted")
            off.purge(cutoff: month)
            check(present(old.files + crashed.files) == 0, "\(name) expired meetings and their audio are deleted")
            check(present(recent.files) == 2, "\(name) a recent meeting and its audio stay")
            check(try off.expired(cutoff: month).isEmpty, "\(name) deleted meetings are not counted again")
            try store.delete(recent.id)
        }

        // Deleting a meeting deletes its file with History off too, or it is back when History is turned on again.
        do {
            func save() throws -> Meeting {
                var meeting = Meeting(id: UUID().uuidString, recordedAt: Date(), source: .microphoneOnly)
                meeting.finished = true
                try store.save(meeting)
                return meeting
            }
            let listed = try save(), other = try save()
            // History was turned off while this one recorded: what was saved before that is still a live record.
            let recording = Meeting(id: UUID().uuidString, recordedAt: Date(), source: .microphoneOnly)
            let recorder = MeetingRecorder(defaults: UserDefaults(suiteName: "murmur-meeting-delete-\(UUID().uuidString)")!)
            recorder.wire(.init(store: store, audioRoot: audioRoot, keptAudio: (keptRoot, { false }), persists: true, applyDictionary: { $0 }, notesRoute: { nil },
                                notesWriter: { _, _ in throw NotesFailure.failed("unused") }, verifySpeakerModel: { false }, local: nil))
            try store.save(recording)
            recorder.live = recording
            recorder.persists = false; recorder.reload()
            check(try store.ids().isSuperset(of: [listed.id, other.id, recording.id]), "turning History off deletes no meeting")
            recorder.stop()
            check(Set(recorder.meetings.map(\.id)).isSuperset(of: [listed.id, other.id, recording.id]), "the saved meetings and the one just stopped are listed with History off")
            recorder.delete(listed.id)
            check(!store.exists(listed.id) && store.exists(other.id), "with History off deleting a saved meeting deletes its file, and only its file")
            check(recorder.delete([recording.id]).isEmpty && !store.exists(recording.id), "with History off deleting a meeting deletes what was saved while History was on")
            recorder.persists = true; recorder.reload()
            check(recorder.meetings.map(\.id) == [other.id], "deleted meetings do not come back when History is turned on")
            try store.delete(other.id)
        }

        // A damaged meeting file moves to `unreadable/`; its kept audio stays until that file expires, also after a restart.
        // With History off the file is moved when the expiry reads the dates, not on the reload.
        for persists in [true, false] {
            let name = persists ? "with History on" : "with History off"
            func launch() -> MeetingRecorder {
                let recorder = MeetingRecorder(defaults: UserDefaults(suiteName: "murmur-meeting-damaged-\(UUID().uuidString)")!)
                recorder.wire(.init(store: store, audioRoot: audioRoot, keptAudio: (keptRoot, { true }), persists: persists, applyDictionary: { $0 }, notesRoute: { nil },
                                    notesWriter: { _, _ in throw NotesFailure.failed("unused") }, verifySpeakerModel: { false }, local: nil))
                return recorder
            }
            func aside(_ id: String) -> [URL] {
                ((try? fm.contentsOfDirectory(at: store.unreadable, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix(id) }
            }
            var meeting = Meeting(id: UUID().uuidString, recordedAt: Date(), source: .microphoneOnly)
            meeting.finished = true
            try store.save(meeting)
            let id = meeting.id, file = dir.appendingPathComponent(id + ".json"), audio = try keep(id)
            let recorder = launch()
            // The same meeting damaged twice (a restored backup) must not stop the store from loading.
            for round in 1...2 {
                try Data("not json".utf8).write(to: file)
                recorder.reload(); recorder.purge(cutoff: month)
                check(!recorder.loadFailed && !fm.fileExists(atPath: file.path) && aside(id).count == round && fm.fileExists(atPath: audio.path),
                      "\(name) a meeting file damaged \(round == 1 ? "once" : "twice") is moved aside and its kept audio stays")
            }
            let restarted = launch()
            restarted.purge(cutoff: month)
            check(fm.fileExists(atPath: audio.path), "\(name) the kept audio of a damaged meeting stays after a restart")
            for url in aside(id) { try fm.setAttributes([.modificationDate: month.addingTimeInterval(-86400)], ofItemAtPath: url.path) }
            restarted.purge(cutoff: month)
            check(aside(id).isEmpty && !fm.fileExists(atPath: audio.path), "\(name) an expired damaged meeting file takes its kept audio with it")
        }

        // Custom notes chosen after the meeting's start consent (at the first Stop, or in Settings mid-meeting) send nothing until consent.
        var spoken = Meeting(id: UUID().uuidString, recordedAt: Date(), source: MeetingSource(name: "Zoom", bundleID: "us.zoom.xos"))
        spoken.finished = true
        spoken.lines = [MeetingLine(id: 0, stream: .me, start: 0, end: 1, text: "Synthetic line.")]
        try store.save(spoken)
        let consentDefaults = UserDefaults(suiteName: "murmur-meeting-consent-\(UUID().uuidString)")!
        MeetingConsent.acknowledge(consentDefaults)  // the start consent for local transcription and notes only
        var route: MeetingNotesRoute? = nil
        var asked: [String] = []
        let notes = MeetingRecorder(defaults: consentDefaults)
        notes.wire(.init(store: store, audioRoot: audioRoot, keptAudio: (keptRoot, { false }), persists: true, applyDictionary: { $0 }, notesRoute: { route },
                         notesWriter: { _, _ in throw NotesFailure.failed("unused") }, verifySpeakerModel: { false },
                         local: .init(transcribe: { _, done in done(nil) }, transcribeTimed: { _, done in done(nil) }, helper: base)))
        notes.onNotesConsentNeeded = { id, _ in asked.append(id) }
        notes.notesChoicePending = spoken.id
        route = .customAPI
        notes.notesRouteChosen(.customAPI)
        check(asked == [spoken.id] && !notes.notesWriting.contains(spoken.id), "choosing Custom notes at the first Stop asks for consent and sends nothing")
        notes.writeNotes(spoken.id)
        check(asked == [spoken.id, spoken.id] && !notes.notesWriting.contains(spoken.id), "a route switched to Custom mid-meeting asks for consent and sends nothing")
        notes.notesConsentGiven(spoken.id, kind: .meeting)
        check(!MeetingConsent.needed(consentDefaults, custom: true) && notes.notesWriting.contains(spoken.id), "after consent the notes are written")
        route = .appleIntelligence
        let local = MeetingRecorder(defaults: UserDefaults(suiteName: "murmur-meeting-consent-\(UUID().uuidString)")!)
        local.wire(.init(store: store, audioRoot: audioRoot, keptAudio: (keptRoot, { false }), persists: true, applyDictionary: { $0 }, notesRoute: { route },
                         notesWriter: { _, _ in throw NotesFailure.failed("unused") }, verifySpeakerModel: { false },
                         local: .init(transcribe: { _, done in done(nil) }, transcribeTimed: { _, done in done(nil) }, helper: base)))
        local.onNotesConsentNeeded = { _, _ in check(false, "on-device notes never ask for the Custom consent") }
        local.writeNotes(spoken.id)
        check(local.notesWriting.contains(spoken.id), "on-device notes are written without the Custom consent")
        if failures > 0 { print("\(failures) FAILED"); exit(1) }
        print("all meeting reload checks passed")
    }
}
