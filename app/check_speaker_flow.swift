// Speaker separation through the real MeetingRecorder: a stand-in helper
// script answers like `ModelBench --diarize`. No capture, no models, no network.
import AppKit
import AVFoundation
import Foundation

nonisolated(unsafe) var failures = 0
func check(_ condition: @autoclosure () throws -> Bool, _ name: String) {
    if (try? condition()) == true { print("ok   \(name)") } else { failures += 1; print("FAIL \(name)") }
}

@MainActor func spin(until done: () -> Bool, seconds: Double = 10) {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
}

@main enum SpeakerFlowChecks {
    @MainActor static func main() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("murmur-speaker-flow-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let models = base.appendingPathComponent("models", isDirectory: true)
        try fm.createDirectory(at: models, withIntermediateDirectories: true)
        let helper = base.appendingPathComponent("helper")
        try "#!/bin/sh\n[ \"$2\" = --diarize ] && [ -f \"$3\" ] && echo '{\"segments\":[{\"speaker\":\"x\",\"start\":0,\"end\":5},{\"speaker\":\"y\",\"start\":5,\"end\":10}]}'\n"
            .write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let store = try MeetingStore(directory: base.appendingPathComponent("history/meetings"))
        let audioRoot = base.appendingPathComponent("retry-audio/meetings", isDirectory: true)
        let speakerRoot = base.appendingPathComponent("retry-audio/speakers", isDirectory: true)

        /// A recorder's one wiring; each check passes only what it exercises.
        func wiring(store: MeetingStore? = nil, audioRoot: URL? = nil, keptAudio: (root: URL, on: () -> Bool)? = nil, transcribe: @escaping (URL, @escaping (String?) -> Void) -> Void = { _, done in done(nil) },
                    notesRoute: @escaping () -> MeetingNotesRoute? = { nil },
                    notesWriter: @escaping (Meeting, NotesKind) async throws -> MeetingNotesWriter.Outcome = { _, _ in throw NotesFailure.failed("unused") },
                    verify: @escaping () -> Bool = { false }) -> MeetingRecorder.Wiring {
            .init(store: store, audioRoot: audioRoot, keptAudio: keptAudio, persists: true, applyDictionary: { $0 }, notesRoute: notesRoute, notesWriter: notesWriter, verifySpeakerModel: verify,
                  local: .init(transcribe: transcribe, transcribeTimed: { _, done in done(nil) }, helper: helper))
        }

        /// A finished meeting waiting for separation, with its kept call audio.
        func pending(days: Double = 0, audio: Bool = true) throws -> Meeting {
            var meeting = Meeting(id: UUID().uuidString, recordedAt: Date().addingTimeInterval(-days * 86400), source: MeetingSource(name: "Zoom", bundleID: "us.zoom.xos"))
            meeting.speakers = SpeakerSeparation(state: .pending, threshold: MeetingSpeakers.threshold)
            meeting.insert(stream: .them, start: 0, end: 5, text: "First voice.")
            meeting.insert(stream: .them, start: 5, end: 10, text: "Second voice.")
            meeting.finished = true
            try store.save(meeting)
            if audio { try SpeakerAudio.write([Int16](repeating: 1, count: 160_000), at: 0, to: SpeakerAudio.file(speakerRoot, meeting: meeting.id)) }
            return meeting
        }
        func kept(_ m: Meeting) -> Bool { fm.fileExists(atPath: SpeakerAudio.file(speakerRoot, meeting: m.id).path) }

        let roomDefaults = UserDefaults(suiteName: "murmur-room-setting-\(UUID().uuidString)")!
        let roomSettings = SpeakerModelSettings(defaults: roomDefaults)
        check(!roomSettings.separateRoom, "microphone retention is off by default")
        roomSettings.separateRoom = true
        check(SpeakerModelSettings(defaults: roomDefaults).separateRoom, "room separation opt-in persists")

        let flowDefaults = UserDefaults(suiteName: "murmur-speaker-flow-\(UUID().uuidString)")!
        MeetingConsent.acknowledge(flowDefaults, custom: true)  // given at start, as the notes route is the Custom Provider
        let recorder = MeetingRecorder(defaults: flowDefaults)
        check(!recorder.hasPendingUpdateWork, "idle meetings allow application updates")
        // Notes are written by the real writer; the stand-in model records what it was sent.
        var prompts: [String: String] = [:], states: [String: SpeakerSeparation.State?] = [:]
        let writer: (Meeting, NotesKind) async throws -> MeetingNotesWriter.Outcome = { meeting, _ in
            states[meeting.id] = meeting.speakers?.state
            return try await MeetingNotesWriter.write(meeting, route: .customAPI, routeName: "Stand-in") { _, user in
                prompts[meeting.id] = user; return "POINT | L1 | First voice"
            }
        }
        func notes(_ m: Meeting) -> MeetingNotes? { recorder.meetings.first { $0.id == m.id }?.notes }

        // Without the model yet (still verifying at launch), a pending meeting waits with its audio.
        let waiting = try pending()
        recorder.wire(wiring(store: store, audioRoot: audioRoot, notesRoute: { .customAPI }, notesWriter: writer, verify: { true }))
        check(recorder.meetings.first { $0.id == waiting.id }?.speakers?.state == .pending && kept(waiting), "without the model, separation waits and the audio stays")
        recorder.writeNotes(waiting.id)
        spin(until: { false }, seconds: 0.3)
        check(states[waiting.id] == nil && !recorder.notesWriting.contains(waiting.id) && notes(waiting) == nil, "no notes while speakers wait to be separated, even on Write Notes")

        var room = Meeting(id: UUID().uuidString, recordedAt: Date(), source: .microphoneOnly)
        room.speakers = SpeakerSeparation(state: .pending, threshold: MeetingSpeakers.threshold)
        room.insert(stream: .me, start: 0, end: 5, text: "First voice.")
        room.insert(stream: .me, start: 5, end: 10, text: "Second voice.")
        room.finished = true
        try store.save(room)
        try SpeakerAudio.write([Int16](repeating: 1, count: 160_000), at: 0, to: SpeakerAudio.file(speakerRoot, meeting: room.id))

        // With the model: separation runs, labels apply and saved, the audio is deleted.
        recorder.configureSpeakers(.init(model: models))
        recorder.reload()
        check(recorder.hasPendingUpdateWork, "speaker separation postpones application updates after Stop")
        spin { recorder.meetings.first { $0.id == waiting.id }?.speakers?.state != .pending }
        let done = recorder.meetings.first { $0.id == waiting.id }
        check(done?.speakers?.state == .done && done?.lines.map(\.speaker) == [1, 2], "the helper's segments label the lines")
        check(!kept(waiting), "the call audio is deleted once diarization finishes")
        spin { recorder.meetings.first { $0.id == room.id }?.speakers?.state != .pending }
        let roomDone = recorder.meetings.first { $0.id == room.id }
        check(roomDone?.lines.map(\.speaker) == [1, 2] && roomDone?.lines.allSatisfy { $0.stream == .me } == true, "room audio labels microphone lines")
        check(!kept(room), "room audio is deleted after separation")
        spin { notes(room) != nil }
        check(prompts[room.id]?.contains("[L1 Speaker 1 0:00]") == true, "room speaker labels reach notes")
        spin { notes(done!) != nil }
        check(states[waiting.id] == .done && prompts[waiting.id]?.contains("[L1 Speaker 1 0:00] First voice.") == true && prompts[waiting.id]?.contains("[L2 Speaker 2 0:05]") == true && notes(waiting)?.keyPoints.count == 1, "notes are written after separation, with speaker labels")
        check(!recorder.hasPendingUpdateWork, "application updates resume after separation and notes finish")
        recorder.writeNotes(waiting.id)
        check(recorder.hasPendingUpdateWork, "writing notes postpones application updates after Stop")
        spin { !recorder.hasPendingUpdateWork }
        check(!recorder.hasPendingUpdateWork && !recorder.notesWriting.contains(waiting.id), "application updates resume after rewritten notes finish")
        check((try store.meetings().first { $0.id == waiting.id })?.lines.map(\.speaker) == [1, 2], "the labels are saved with the meeting")
        recorder.renameSpeaker(2, to: "Priya", in: waiting.id)
        check((try store.meetings().first { $0.id == waiting.id })?.speakers?.names[2] == "Priya", "a rename is saved")

        // A missing kept file fails cleanly (Them labels kept).
        let missing = try pending(audio: false)
        recorder.reload()
        spin { recorder.meetings.first { $0.id == missing.id }?.speakers?.state != .pending }
        check(recorder.meetings.first { $0.id == missing.id }?.speakers?.state == .failed, "no kept audio: separation fails, the transcript stays")
        spin { notes(missing) != nil }
        check(states[missing.id] == .failed && prompts[missing.id]?.contains("[L1 Them 0:00]") == true, "after a failed separation, notes are written with Me and Them")

        // Skip, delete and retention each remove the audio. Without a model nothing runs, so each acts on a waiting meeting.
        recorder.configureSpeakers(.init())
        let skipped = try pending(), deleted = try pending(), expired = try pending(days: 40)
        recorder.reload()
        recorder.skipSeparation(skipped.id)
        check(recorder.meetings.first { $0.id == skipped.id }?.speakers?.state == .skipped && !kept(skipped), "Skip marks the meeting and deletes its audio")
        spin { notes(skipped) != nil }
        check(states[skipped.id] == .skipped && prompts[skipped.id]?.contains("[L2 Them 0:05]") == true && states[deleted.id] == nil, "Skip writes the notes then, with Them; meetings still waiting have none")
        recorder.delete(deleted.id)
        check(!kept(deleted) && recorder.meetings.allSatisfy { $0.id != deleted.id }, "deleting a meeting deletes its kept audio")
        recorder.purge(cutoff: Date().addingTimeInterval(-30 * 86400))
        check(!kept(expired) && recorder.meetings.allSatisfy { $0.id != expired.id }, "retention deletes the meeting and its kept audio")
        check(try store.meetings().allSatisfy { $0.id != expired.id }, "retention removes the record, with its speaker names, from disk")
        let beforeForever = Set(recorder.meetings.map(\.id))
        recorder.purge(cutoff: nil)
        let onDisk = Set(try store.meetings().map(\.id))
        check(Set(recorder.meetings.map(\.id)) == beforeForever && onDisk.isSuperset(of: beforeForever), "Forever expires nothing")

        let bulkA = try pending(), bulkB = try pending()
        recorder.reload()
        check(recorder.delete(Set([bulkA.id, bulkB.id])).isEmpty, "bulk deletion reports success")
        check(!kept(bulkA) && !kept(bulkB) && recorder.meetings.allSatisfy { $0.id != bulkA.id && $0.id != bulkB.id }, "bulk deletion removes only selected meetings and retained audio")
        check(try store.meetings().contains { $0.id == skipped.id }, "bulk deletion preserves unselected meetings")
        check(try store.meetings().allSatisfy { $0.id != bulkA.id && $0.id != bulkB.id }, "bulk deletion removes selected records from disk")
        check(recorder.delete(Set<String>()).isEmpty, "empty bulk deletion is harmless")
        let liveCheck = MeetingRecorder()
        liveCheck.wire(wiring())
        liveCheck.showFixture([waiting], live: waiting)
        check(liveCheck.hasPendingUpdateWork, "live recording postpones application updates")
        check(liveCheck.delete(Set([waiting.id])) == [waiting.id] && liveCheck.live?.id == waiting.id && liveCheck.meetings.count == 1, "bulk deletion refuses a live meeting and returns its ID")

        let recovering = try pending(audio: false)
        let recoveryFolder = MeetingAudio.folder(audioRoot, meeting: recovering.id)
        try fm.createDirectory(at: recoveryFolder, withIntermediateDirectories: true)
        try Data().write(to: recoveryFolder.appendingPathComponent(MeetingAudio.name(.me, start: 0)))
        let recoveryCheck = MeetingRecorder()
        var finishTranscription: ((String?) -> Void)?
        recoveryCheck.wire(wiring(store: store, audioRoot: audioRoot, transcribe: { _, done in finishTranscription = done }))
        recoveryCheck.finishLeftovers(recovering.id)
        check(recoveryCheck.live == nil && recoveryCheck.hasPendingUpdateWork, "final transcription postpones updates without a live meeting")
        spin { finishTranscription != nil }
        finishTranscription?("Recovered final words.")
        spin { !recoveryCheck.hasPendingUpdateWork }
        check(!recoveryCheck.hasPendingUpdateWork && recoveryCheck.finishing.isEmpty, "application updates resume after final transcription completes")

        // Force the store's identifier validation to refuse deletion without touching user files.
        let refused = Meeting(id: "../invalid", recordedAt: Date(), source: .microphoneOnly)
        try Data().write(to: store.directory.deletingLastPathComponent().appendingPathComponent("invalid.json"))
        let failureCheck = MeetingRecorder()
        failureCheck.wire(wiring(store: store))
        failureCheck.showFixture([refused], live: nil, separating: [refused.id])
        check(failureCheck.delete(Set([refused.id])) == [refused.id] && failureCheck.message != nil, "failed bulk deletion returns the remaining ID and reports an error")
        check(failureCheck.separating.contains(refused.id), "failed record deletion does not discard background state")

        // Turning the switch off (or removing the model) skips finished meetings still waiting.
        let abandoned = try pending()
        recorder.reload()
        check(kept(abandoned), "still waiting while separation is wanted")
        recorder.configureSpeakers(.init(wanted: false))
        check(recorder.meetings.first { $0.id == abandoned.id }?.speakers?.state == .skipped && !kept(abandoned), "switch off: waiting meetings are skipped and their audio deleted")

        // Delete All Data stops everything.
        recorder.discardAll()
        check(recorder.separating.isEmpty && recorder.meetings.isEmpty, "Delete All Data forgets separations")

        var saved = waiting
        saved.finished = true
        saved.speakers = nil
        saved.notes = MeetingNotes(summary: "Original meeting", route: "fixture", writtenAt: Date())
        saved.lectureNotes = MeetingNotes(summary: "Original lecture", route: "fixture", writtenAt: Date())
        let preservation = MeetingRecorder()
        preservation.wire(wiring(notesWriter: { _, kind in
            check(kind == .lecture, "recorder forwards lecture selection")
            throw NotesFailure.failed("Synthetic failure")
        }))
        preservation.showFixture([saved], live: nil)
        preservation.writeNotes(saved.id, kind: .lecture)
        spin(until: { !preservation.notesWriting.contains(saved.id) })
        check(preservation.notesProblem[saved.id]?.contains("Synthetic failure") == true, "lecture failure is reported")
        check(preservation.meetings.first?.notes == saved.notes && preservation.meetings.first?.lectureNotes == saved.lectureNotes, "failed lecture generation preserves both note sets")

        // A save that fails is shown and kept in memory, then written by the next tick once the folder allows it.
        let fullStore = try MeetingStore(directory: base.appendingPathComponent("full/meetings"))
        let unsavedCheck = MeetingRecorder()
        unsavedCheck.wire(wiring(store: fullStore))
        var lost = Meeting(id: UUID().uuidString, recordedAt: Date(), source: .microphoneOnly)
        lost.insert(stream: .me, start: 0, end: 3, text: "Words that must survive a full disk.")
        unsavedCheck.showFixture([], live: lost)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fullStore.directory.path)
        unsavedCheck.stop()
        check(unsavedCheck.unsaved == [lost.id] && unsavedCheck.meetings.map(\.id) == [lost.id], "a finished meeting that cannot be saved stays listed and is marked unsaved")
        unsavedCheck.tick()
        check(unsavedCheck.unsaved == [lost.id], "a retry that still fails keeps the warning")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fullStore.directory.path)
        unsavedCheck.shutdown()
        check(try unsavedCheck.unsaved.isEmpty && fullStore.meetings().first?.id == lost.id, "the last save at quit writes an unsaved meeting and clears the warning")
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fullStore.directory.path)
        unsavedCheck.setNotes("Edited while the disk is full", for: lost.id)
        check(unsavedCheck.unsaved == [lost.id] && unsavedCheck.meetings.first?.myNotes == "Edited while the disk is full", "a failed edit is kept in memory and marked unsaved")
        unsavedCheck.reload()
        check(unsavedCheck.meetings.first?.myNotes == "Edited while the disk is full", "a reload does not drop the unsaved text")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fullStore.directory.path)
        Thread.sleep(forTimeInterval: 2.1) // Retries run at most every 2 s.
        unsavedCheck.tick()
        check(try unsavedCheck.unsaved.isEmpty && fullStore.meetings().first?.myNotes == "Edited while the disk is full", "the next tick saves the edit and clears the warning")
        unsavedCheck.persists = false
        unsavedCheck.setNotes("History off", for: lost.id)
        check(unsavedCheck.unsaved.isEmpty, "History off is not a save failure")

        // Keep meeting audio: both streams in one file at their own times, compressed after Stop, gone with its meeting.
        let keptRoot = base.appendingPathComponent("meeting-audio", isDirectory: true)
        let keptStore = try MeetingStore(directory: base.appendingPathComponent("kept/meetings"))
        func job(_ stream: MeetingStream, start: Double, seconds: Double, tone: Double) throws -> MeetingPump.Job {
            let url = base.appendingPathComponent(MeetingAudio.name(stream, start: start))
            try SpeakerAudio.write((0..<Int(seconds * 16_000)).map { Int16(tone * sin(Double($0) * 2 * .pi * 440 / 16_000)) }, at: 0, to: url)
            try SpeakerAudio.finish(url)
            return .init(stream: stream, url: url, start: start, duration: seconds)
        }
        func finished() throws -> Meeting {
            var meeting = Meeting(id: UUID().uuidString, recordedAt: Date(), source: MeetingSource(name: "Zoom", bundleID: "us.zoom.xos"))
            meeting.insert(stream: .them, start: 20, end: 21, text: "Synthetic words.")
            meeting.finished = true
            try keptStore.save(meeting)
            let writer = KeptAudioWriter(KeptAudio.wav(keptRoot, meeting: meeting.id))
            writer.add(try job(.them, start: 20, seconds: 1, tone: 12_000))
            writer.add(try job(.me, start: 0, seconds: 40, tone: 0))
            check(!writer.incomplete, "both streams' chunks are written")
            return meeting
        }
        func keptFiles(_ m: Meeting) -> [String] { ((try? fm.contentsOfDirectory(atPath: keptRoot.path)) ?? []).filter { $0.hasPrefix(m.id) } }
        let talk = try finished(), dropped = try finished(), old = try finished()
        let audioCheck = MeetingRecorder()
        audioCheck.wire(wiring(store: keptStore, audioRoot: base.appendingPathComponent("kept-chunks", isDirectory: true), keptAudio: (keptRoot, { true })))
        spin { KeptAudio.uncompressed(keptRoot).isEmpty && audioCheck.kept == KeptAudio.sizes(keptRoot) }
        check(keptFiles(talk) == [talk.id + ".m4a"] && (audioCheck.kept[talk.id] ?? 0) > 0, "a WAV left by a quit is compressed at launch and only the small file stays")
        let played = try AVAudioFile(forReading: KeptAudio.compressed(keptRoot, meeting: talk.id))
        let sound = AVAudioPCMBuffer(pcmFormat: played.processingFormat, frameCapacity: AVAudioFrameCount(played.length))!
        try played.read(into: sound)
        func loudness(_ from: Double, _ to: Double) -> Float { (Int(from * 16_000)..<Int(to * 16_000)).reduce(0) { max($0, abs(sound.floatChannelData![0][$1])) } }
        print("kept audio: \(audioCheck.kept[talk.id] ?? 0) bytes for \(Double(played.length) / 16_000) s")
        check(abs(Double(played.length) / 16_000 - 40) < 0.2 && loudness(20.1, 20.9) > 0.2 && loudness(0, 19.8) < 0.02 && loudness(21.2, 39.5) < 0.02, "a line's words are at the line's time in the compressed file")
        check((try fm.attributesOfItem(atPath: KeptAudio.compressed(keptRoot, meeting: talk.id).path)[.posixPermissions] as? Int) == 0o600, "kept audio is owner-only")
        // Playback, only over the silent parts of the file, so a check run makes no sound.
        let player = MeetingPlayer(), file = KeptAudio.compressed(keptRoot, meeting: talk.id)
        if player.play(talk.id, file: file, from: 5) {
            check(player.isPlaying && player.meeting == talk.id && abs(player.time - 5) < 0.3 && abs(player.seconds - 40) < 0.2 && player.start == 5, "a line plays from its own time")
            spin(until: { player.time > 5.3 }, seconds: 3)
            player.pause()
            let paused = player.time
            check(!player.isPlaying && paused > 5.3 && paused < 8, "the clock follows the audio, and pause holds the place")
            check(player.play(talk.id, file: file) && player.time >= paused - 0.1, "play goes on from the pause")
            check(player.start == 5, "resuming still belongs to that line")
            player.seek(to: 20)
            check(player.start == nil, "after the slider moved, no line's button shows pause")
            check(player.play(talk.id, file: file, from: 39.8), "a line near the end plays")
            spin(until: { !player.isPlaying }, seconds: 5)
            check(!player.isPlaying && player.time == 0 && player.start == nil, "at the end it stops, is back at the start and belongs to no line")
            audioCheck.play(talk.id, from: 1)
            check(audioCheck.player.isPlaying && audioCheck.message == nil, "the recorder plays a kept meeting")
        } else { print("note: no audio output here, playback not checked") }
        check(!player.play("none", file: base.appendingPathComponent("missing.m4a")) && player.meeting == nil, "a missing file does not play")
        audioCheck.deleteAudio(talk.id)
        check(!audioCheck.player.isPlaying && audioCheck.player.meeting == nil, "deleting the audio stops it")
        check(keptFiles(talk).isEmpty && audioCheck.kept[talk.id] == nil && audioCheck.meetings.first { $0.id == talk.id }?.lines.count == 1, "Delete Audio removes the audio and keeps the transcript")
        audioCheck.delete(dropped.id)
        check(keptFiles(dropped).isEmpty && !keptFiles(old).isEmpty, "deleting a meeting deletes its kept audio, and no other")
        audioCheck.purge(cutoff: Date())
        check(keptFiles(old).isEmpty && audioCheck.kept.isEmpty, "retention deletes kept audio with its meeting")
        let raced = try finished()
        audioCheck.wire(wiring(store: keptStore, audioRoot: base.appendingPathComponent("kept-chunks", isDirectory: true), keptAudio: (keptRoot, { true })))
        // The main thread is held here, so the compressed file is complete but not yet in place when the audio is deleted.
        let unswapped = KeptAudio.partial(keptRoot, meeting: raced.id)
        for _ in 0..<100 where (MeetingStreamFeed.seconds(unswapped) ?? 0) < 39 { Thread.sleep(forTimeInterval: 0.1) }
        check(keptFiles(raced).contains(raced.id + ".partial.m4a"), "the compressed file waits for the main thread")
        audioCheck.deleteAudio(raced.id)
        spin(until: { false }, seconds: 0.5)
        check(keptFiles(raced).isEmpty && audioCheck.kept[raced.id] == nil, "audio deleted while it is compressed does not come back")

        // A whole meeting without a microphone: the chunks take the way the capture queues use, then Stop.
        func record(on: Bool, historyOffBeforeStop: Bool = false) throws -> (Meeting, MeetingRecorder) {
            let recorder = MeetingRecorder()
            recorder.wire(wiring(store: keptStore, audioRoot: base.appendingPathComponent("kept-chunks", isDirectory: true), keptAudio: (keptRoot, { on })))
            let live = Meeting(id: UUID().uuidString, recordedAt: Date(), source: .microphoneOnly)
            recorder.showFixture([], live: live)
            recorder.openKeptAudio(live.id)
            let pump = MeetingPump(transcribe: { url, done in try? fm.removeItem(at: url); done(ChunkText(text: "")) }, deliver: { _, _ in })
            recorder.enqueue(to: pump)(try job(.me, start: 0, seconds: 1, tone: 0))
            check(recorder.liveKeepsAudio == on, on ? "the live panel says the audio is kept" : "the live panel says nothing with the switch off")
            if historyOffBeforeStop { recorder.persists = false; check(!recorder.liveKeepsAudio, "with History off the live panel no longer says the audio is kept") }
            recorder.stop()
            spin { KeptAudio.uncompressed(keptRoot).isEmpty }
            return (live, recorder)
        }
        let (withAudio, onRecorder) = try record(on: true)
        check(keptFiles(withAudio) == [withAudio.id + ".m4a"] && onRecorder.kept[withAudio.id] != nil, "with the switch on, a stopped meeting has its audio")
        let (without, offRecorder) = try record(on: false)
        check(keptFiles(without).isEmpty && offRecorder.kept[without.id] == nil, "with the switch off, a stopped meeting leaves no audio")
        let (session, sessionRecorder) = try record(on: true, historyOffBeforeStop: true)
        check(keptFiles(session).isEmpty && sessionRecorder.kept[session.id] == nil && sessionRecorder.meetings.contains { $0.id == session.id }, "History turned off during a meeting: its audio is not kept")
        let broken = KeptAudioWriter(KeptAudio.wav(keptRoot, meeting: talk.id))
        broken.add(.init(stream: .me, url: base.appendingPathComponent("missing.wav"), start: 0, duration: 1))
        check(broken.incomplete, "a chunk that cannot be kept is remembered")

        // Without an audio root `start` would refuse, so this asks for nothing but the consent.
        let audioDefaults = UserDefaults(suiteName: "murmur-kept-audio-\(UUID().uuidString)")!
        MeetingConsent.acknowledge(audioDefaults)
        var keeps = true
        let consentCheck = MeetingRecorder(defaults: audioDefaults)
        consentCheck.wire(wiring(store: keptStore, keptAudio: (keptRoot, { keeps })))
        check(consentCheck.start(.microphoneOnly) == .needsConsent(.microphoneOnly), "the first meeting that keeps its audio asks for consent again")
        keeps = false
        check(consentCheck.start(.microphoneOnly) == .failed, "with the switch off the earlier consent is enough")

        print(failures == 0 ? "All speaker flow checks passed." : "\(failures) speaker flow check(s) failed.")
        exit(failures == 0 ? 0 : 1)
    }
}

extension MeetingRecorder {
    fileprivate func showFixture(_ finished: [Meeting], live: Meeting?, leftovers: [String: Int] = [:], separating: Set<String> = [], unsaved: Set<String> = []) {
        meetings = finished; self.unsaved = unsaved; self.live = live; self.leftovers = leftovers; self.separating = separating
        meter.meLevel = 0.55; meter.themLevel = 0.35; meter.elapsed = live?.seconds ?? 0
        clock?.invalidate(); clock = nil
        onLiveChange?()
    }
}
