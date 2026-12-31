import AppKit
import SwiftUI

// The Meetings page in Murmur's window: the list, filters and the detail tabs.

/// The Start menu: running call apps first, then All apps, then the microphone alone.
struct MeetingStartMenu: View {
    @ObservedObject var controller: AppController
    var title = "Start Meeting Notes"
    var body: some View {
        Menu {
            if SystemAudioTap.isSupported {
                let apps = MeetingRecorder.runningCallApps()
                if apps.isEmpty { Text("No call app or browser is open") }
                ForEach(apps, id: \.bundleID) { app in
                    Button(app.name) { controller.startMeeting(MeetingSource(name: app.name, bundleID: app.bundleID)) }
                }
                Divider()
                Button(MeetingSource.everythingMenuTitle) { controller.startMeeting(.everything) }
            }
            Button(MeetingSource.microphoneOnlyMenuTitle) { controller.startMeeting(.microphoneOnly) }
        } label: {
            Text(title).font(WindowType.body(14, weight: .semibold)).padding(.horizontal, 18).frame(height: 36)
                .foregroundStyle(Palette.paper).background(Palette.ink, in: Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(controller.meetingRecorder.live != nil)
        .accessibilityLabel(title)
    }
}

/// Its own view so the page above does not re-render with the clock.
private struct RecordingClock: View {
    @ObservedObject var meter: LiveMeter
    let source: String
    var body: some View { monoLabel("Recording \(MeetingExport.clock(meter.elapsed)) · \(source)") }
}

struct MeetingsPage: View {
    @ObservedObject var controller: AppController
    @ObservedObject var recorder: MeetingRecorder
    @State private var selectedID: String?
    @State private var showEcho = false
    @State private var search = ""
    @State private var dateFilter = MeetingDateFilter.all
    @State private var fromDate = Calendar.current.date(byAdding: .day, value: -29, to: Date()) ?? Date()
    @State private var throughDate = Date()
    @State private var notesDraft = ""
    @State private var confirmDelete: [Meeting] = []
    @State private var confirmDeleteAudio = false
    @State private var selecting = false
    @State private var deletionIDs: Set<String> = []
    @State private var tab: DetailTab
    @State private var renaming: Int?
    @State private var nameDraft = ""
    @State private var jump: Int?

    init(controller: AppController, recorder: MeetingRecorder, tab: DetailTab = .notes) {
        self.controller = controller; self.recorder = recorder; _tab = State(initialValue: tab)
    }

    enum DetailTab: String, CaseIterable { case notes = "Notes", lecture = "Lecture notes", transcript = "Transcript", mine = "My notes" }

    private enum MeetingDateFilter: String, CaseIterable {
        case all = "All dates", today = "Today", week = "Last 7 days", month = "Last 30 days", custom = "Date range…"
    }

    private var filtered: [Meeting] {
        let today = Calendar.current.startOfDay(for: Date())
        let from: Date?, through: Date?
        switch dateFilter {
        case .all: from = nil; through = nil
        case .today: from = today; through = today
        case .week: from = Calendar.current.date(byAdding: .day, value: -6, to: today); through = today
        case .month: from = Calendar.current.date(byAdding: .day, value: -29, to: today); through = today
        case .custom: from = fromDate; through = throughDate
        }
        return recorder.meetings.filter { $0.matches(query: search, from: from, through: through) }
    }
    private var selected: Meeting? { filtered.first { $0.id == selectedID } ?? filtered.first }

    var body: some View {
        if controller.meetingLanguages.isEmpty { MeetingsSetup(controller: controller) } else { page }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Meetings").font(WindowType.display(40)).tracking(-0.8)
                    Text("Find transcripts and notes from your calls.")
                        .font(WindowType.body(14)).foregroundStyle(Palette.ink70)
                    DisclosureGroup("Audio and privacy") {
                        lede(recorder.keepsAudio
                         ? "Your microphone as Me and the call’s audio as Them, \(MeetingConsent.transcribedWhere(controller.meetingTranscription)). New meetings keep their audio on this Mac until you delete it, or until the meeting is deleted or expires. \(KeptAudio.damaged) You can turn this off in Settings → Meetings."
                         : controller.speakerSettings.enabled
                         ? (controller.speakerSettings.separateRoom ? "For calls, the call’s audio is kept until speakers are separated. For microphone-only recordings, microphone audio is kept instead. Both are deleted after separation, at most \(RetryWindow.text)." : "Your microphone as Me and the call’s audio as Them, \(MeetingConsent.transcribedWhere(controller.meetingTranscription)). Your audio is deleted as soon as it is transcribed; the call’s is kept until its speakers are separated, at most \(RetryWindow.text).")
                         : "Your microphone as Me and the call’s audio as Them, \(MeetingConsent.transcribedWhere(controller.meetingTranscription)). Audio is deleted as soon as it is transcribed.")
                    }
                    .font(WindowType.body(13))
                }
                Spacer()
                if let live = recorder.live {
                    HStack(spacing: 8) {
                        Rectangle().fill(Color.red).frame(width: 9, height: 9)
                        RecordingClock(meter: recorder.meter, source: live.source.name)
                    }
                    Button("Stop", action: recorder.stop).buttonStyle(InkButtonStyle(kind: .filled))
                } else {
                    MeetingStartMenu(controller: controller)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
            if !recorder.meetings.isEmpty {
                HStack(spacing: 12) {
                    if selecting {
                        Text("\(deletionIDs.count) selected").font(WindowType.body(14, weight: .semibold))
                        Button("Select All") { deletionIDs.formUnion(filtered.filter { $0.id != recorder.live?.id }.map(\.id)) }
                            .buttonStyle(InkButtonStyle(kind: .plain))
                        Spacer()
                        Button("Cancel") { selecting = false; deletionIDs.removeAll() }.buttonStyle(InkButtonStyle(kind: .plain))
                        Button("Delete Selected…") { confirmDelete = recorder.meetings.filter { deletionIDs.contains($0.id) } }
                            .buttonStyle(InkButtonStyle(kind: .outline)).disabled(deletionIDs.isEmpty)
                    } else {
                        Spacer()
                        Button("Select Meetings") { selecting = true }.buttonStyle(InkButtonStyle(kind: .plain))
                    }
                }.padding(.horizontal, 24).padding(.bottom, 12)
            }
            if let message = recorder.message {
                HStack {
                    Text(message).font(WindowType.body(14)).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { recorder.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss")
                }
                .foregroundStyle(Color.white).padding(.horizontal, 24).padding(.vertical, 10).background(Palette.accent)
            }
            if !recorder.unsaved.isEmpty {
                Text(MeetingRecorder.unsavedWarning).font(WindowType.body(14)).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Color.white).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 10).background(Palette.accent)
            }
            if controller.historyMode == .off {
                lede("History is off, so meetings are kept only until Murmur quits. Export one to keep it.", color: Palette.accentInk).padding(.horizontal, 24).padding(.bottom, 8)
            }
            Rectangle().fill(Palette.ink).frame(height: 1.5)
            if recorder.meetings.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    lede("No meetings yet. Start meeting notes when a call begins; Murmur asks you to let participants know the first time.")
                    lede(controller.historyMode == .on ? "Meetings are kept for your History retention period, then deleted." : "", color: Palette.ink64)
                }
                .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                meetingFilters
                GeometryReader { geometry in
                    if filtered.isEmpty {
                        noMatches
                    } else if selecting {
                        list
                    } else if geometry.size.width < 680 {
                        if selectedID != nil, let meeting = selected {
                            VStack(alignment: .leading, spacing: 0) {
                                Button { selectedID = nil } label: {
                                    Label("All meetings", systemImage: "chevron.left")
                                }.buttonStyle(InkButtonStyle(kind: .plain)).padding(.horizontal, 24)
                                detail(meeting)
                            }
                        } else {
                            list
                        }
                    } else {
                        HStack(spacing: 0) {
                            list.frame(width: 200)
                            Rectangle().fill(Palette.ink20).frame(width: 1)
                            if let meeting = selected { detail(meeting) } else { noMatches }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { !confirmDelete.isEmpty }, set: { if !$0 { confirmDelete = [] } })) {
            deletionConfirmation
        }
        .onChange(of: recorder.meetings.map(\.id)) {
            deletionIDs.formIntersection(recorder.meetings.map(\.id))
        }
        .background(Color.clear.sheet(isPresented: Binding(get: { recorder.notesChoicePending != nil && recorder.consentPending == nil }, set: { if !$0 { recorder.notesChoicePending = nil } })) {
            MeetingNotesChoiceSheet(controller: controller, done: controller.chooseNotesRoute)
        })
    }

    private var meetingFilters: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { topicSearch; datePicker }
                VStack(alignment: .leading, spacing: 10) { topicSearch; datePicker }
            }
            if dateFilter == .custom {
                HStack(spacing: 16) {
                    DatePicker("From", selection: $fromDate, in: ...throughDate, displayedComponents: .date)
                    DatePicker("Through", selection: $throughDate, in: fromDate..., displayedComponents: .date)
                }.font(WindowType.body(13))
            }
            HStack {
                Text("\(filtered.count) of \(recorder.meetings.count) meetings").font(WindowType.body(12)).foregroundStyle(Palette.ink70)
                Spacer()
                if !search.isEmpty || dateFilter != .all {
                    Button("Clear filters") { search = ""; dateFilter = .all }
                        .font(WindowType.body(12)).buttonStyle(.plain).foregroundStyle(Palette.accentInk)
                }
            }
        }.padding(.horizontal, 24).padding(.vertical, 12)
    }

    private var topicSearch: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.ink70).accessibilityHidden(true)
            TextField("Search topics, summaries and notes", text: $search)
                .textFieldStyle(.plain).font(WindowType.body(14)).accessibilityLabel("Search meeting topics, summaries, notes and transcripts")
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Palette.ink70).accessibilityLabel("Clear search")
            }
        }.padding(.horizontal, 12).frame(minWidth: 210, minHeight: 44)
            .inputBox()
    }

    private var datePicker: some View {
        Picker("Meeting dates", selection: $dateFilter) {
            ForEach(MeetingDateFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.menu).font(WindowType.body(14)).fixedSize()
            .frame(minHeight: 44).accessibilityLabel("Filter meetings by date")
    }

    private var noMatches: some View {
        VStack(spacing: 12) {
            Text("No matching meetings").font(WindowType.body(18, weight: .semibold))
            lede("Try another topic or date range.")
            Button("Clear filters") { search = ""; dateFilter = .all }.buttonStyle(InkButtonStyle(kind: .outline))
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(24)
    }

    private var list: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { meeting in
                        Group {
                            if selecting {
                                Toggle(isOn: Binding(get: { deletionIDs.contains(meeting.id) }, set: { on in
                                    if on { deletionIDs.insert(meeting.id) } else { deletionIDs.remove(meeting.id) }
                                })) { meetingLabel(meeting) }
                                .toggleStyle(.checkbox).disabled(meeting.id == recorder.live?.id)
                                .padding(12).background(deletionIDs.contains(meeting.id) ? Palette.accent16 : Color.clear)
                            } else {
                                Button { selectedID = meeting.id; notesDraft = meeting.myNotes } label: {
                                    meetingLabel(meeting)
                                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(selected?.id == meeting.id ? Palette.accent16 : Color.clear).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }.overlay(alignment: .bottom) { Rectangle().fill(Palette.ink20).frame(height: 1) }
                    }
                }
            }
        }
    }

    private func meetingLabel(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(meeting.title).font(WindowType.body(14, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            if let preview = meeting.searchDetails.first(where: { !query.isEmpty && $0.localizedStandardContains(query) }) ?? meeting.searchDetails.first {
                Text(preview).font(WindowType.body(12)).foregroundStyle(Palette.ink70).lineLimit(2).multilineTextAlignment(.leading)
            }
            HStack(spacing: 8) {
                monoLabel(MeetingExport.clock(meeting.seconds), size: 11, color: Palette.ink70)
                Text(meeting.recordedAt, format: .dateTime.month(.abbreviated).day())
                    .font(WindowType.body(11)).foregroundStyle(Palette.ink70)
                if recorder.finishing.contains(meeting.id) { monoLabel("Finishing", size: 11, color: Palette.accentInk) }
                else if recorder.separating.contains(meeting.id) { monoLabel("Separating speakers", size: 11, color: Palette.accentInk) }
                else if let left = recorder.leftovers[meeting.id] { monoLabel("\(left) parts left", size: 11, color: Palette.accentInk) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var deletionConfirmation: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(confirmDelete.count == 1 ? "Delete this meeting?" : "Delete \(confirmDelete.count) meetings?")
                .font(WindowType.body(22, weight: .bold))
            lede("This permanently deletes the selected meetings, transcripts, generated notes, your own notes and any retained audio. This cannot be undone.")
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(confirmDelete) { meeting in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(meeting.title).font(WindowType.body(14, weight: .semibold))
                            Text(meeting.recordedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(WindowType.body(12)).foregroundStyle(Palette.ink70)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(maxHeight: 220)
            HStack {
                Spacer()
                Button("Cancel") { confirmDelete = [] }.buttonStyle(InkButtonStyle(kind: .outline)).keyboardShortcut(.cancelAction)
                Button(confirmDelete.count == 1 ? "Delete Meeting" : "Delete \(confirmDelete.count) Meetings", role: .destructive) {
                    let requested = Set(confirmDelete.map(\.id))
                    deletionIDs = recorder.delete(requested)
                    selecting = !deletionIDs.isEmpty
                    if let selectedID, requested.contains(selectedID) { self.selectedID = nil }
                    confirmDelete = []
                }.buttonStyle(InkButtonStyle(kind: .filled))
            }
        }.modalCard(width: 460)
    }

    private func detail(_ meeting: Meeting) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(meeting.title).font(WindowType.body(22, weight: .bold)).tracking(-0.5).textSelection(.enabled)
                    monoLabel("\(MeetingExport.clock(meeting.seconds)) · \(meeting.source.micOnly ? "My microphone only" : "Me and \(meeting.source.name)") · \(meeting.transcribedBy.map { "Transcribed by \($0)" } ?? "Transcribed on this Mac")", size: 11, color: Palette.ink70)
                    let actions = Group {
                        if meeting.notes?.isEmpty == false { Button("Copy Notes") { copyToPasteboard(MeetingExport.notes(meeting)) }.buttonStyle(InkButtonStyle(kind: .outline)) }
                        Button("Copy Transcript") { copyToPasteboard(MeetingExport.transcript(meeting)) }.buttonStyle(InkButtonStyle(kind: .outline))
                        Button("Save Markdown…") { MeetingActions.saveMarkdown(meeting, recorder: recorder) }.buttonStyle(InkButtonStyle(kind: .outline))
                        Button("Delete…") { confirmDelete = [meeting] }.buttonStyle(InkButtonStyle(kind: .plain)).disabled(meeting.id == recorder.live?.id)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { actions }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 8) { actions }
                    }
                    if let bytes = recorder.kept[meeting.id] {
                        MeetingPlayerBar(player: recorder.player, recorder: recorder, meeting: meeting)
                        HStack(spacing: 12) {
                            lede("Audio kept on this Mac · \(HistoryCap.megabytes(bytes))")
                            Button("Delete Audio…") { confirmDeleteAudio = true }.buttonStyle(InkButtonStyle(kind: .plain))
                        }
                    }
                    if recorder.finishing.contains(meeting.id) { lede("Finishing the transcript…", color: Palette.accentInk) }
                    else if let left = recorder.leftovers[meeting.id] {
                        HStack {
                            lede("\(left) \(left == 1 ? "part" : "parts") of this meeting \(left == 1 ? "was" : "were") not transcribed. The audio is kept for up to \(RetryWindow.text).")
                            Button("Finish Transcript") { recorder.finishLeftovers(meeting.id) }.buttonStyle(InkButtonStyle(kind: .filled))
                        }
                    }
                    HStack(spacing: 12) {
                        ForEach(DetailTab.allCases, id: \.self) { item in
                            Button { tab = item } label: {
                                Text(item.rawValue).font(WindowType.body(13, weight: .semibold)).padding(.horizontal, 14).frame(height: 32)
                                    .foregroundStyle(tab == item ? Palette.ink : Palette.ink70)
                                    .tabUnderline(tab == item)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(tab == item ? .isSelected : [])
                        }
                    }
                    .padding(.top, 4)
                    switch tab {
                    case .notes: notesTab(meeting)
                    case .lecture: lectureTab(meeting)
                    case .mine:
                        TextEditor(text: $notesDraft).font(WindowType.body(14)).scrollContentBackground(.hidden).frame(minHeight: 160)
                            .padding(6).overlay(Rectangle().strokeBorder(Palette.ink, lineWidth: 1.5))
                            .onChange(of: notesDraft) { if notesDraft != meeting.myNotes { recorder.setNotes(notesDraft, for: meeting.id) } }
                            .onAppear { notesDraft = meeting.myNotes }
                        lede("Your own notes go into the generated notes as yours. Editing them marks the notes out of date.", color: Palette.ink64)
                    case .transcript:
                        speakers(meeting)
                        HStack {
                            Spacer()
                            if meeting.lines.contains(where: { $0.shown != nil }) {
                                Toggle("Show hidden echo", isOn: $showEcho).toggleStyle(.checkbox).font(WindowType.body(13))
                            }
                        }
                        if meeting.lines.isEmpty { lede("No words were transcribed.") }
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(meeting.lines.filter { showEcho || !$0.isHidden }) { line in
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    if recorder.kept[meeting.id] != nil { LinePlayButton(player: recorder.player, recorder: recorder, meeting: meeting.id, line: line) }
                                    MeetingLineRow(line: line, showEcho: showEcho, label: MeetingSpeakers.label(line, in: meeting),
                                                   moveTo: meeting.speakers?.state == .done && line.stream == meeting.source.speakerStream ? { recorder.reassignLine(line.id, to: $0, in: meeting.id) } : nil,
                                                   speakers: MeetingSpeakers.numbers(meeting).map { ($0, MeetingSpeakers.label($0, in: meeting)) })
                                }.id(line.id)
                                    .padding(.vertical, 2).background(jump == line.id ? Palette.accent16 : Color.clear)
                            }
                        }
                    }
                }
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: jump) { if let jump { withAnimation(nil) { proxy.scrollTo(jump, anchor: .center) } } }
            .onChange(of: meeting.id) { notesDraft = meeting.myNotes; jump = nil; recorder.player.stop() }
        }
        .onDisappear { recorder.player.stop() }
        .alert("Delete this meeting’s audio?", isPresented: $confirmDeleteAudio) {
            Button("Delete Audio", role: .destructive) { recorder.deleteAudio(meeting.id) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The transcript and notes stay. This cannot be undone.") }
        .alert("Rename speaker", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $nameDraft)
            Button("Rename") { if let number = renaming { recorder.renameSpeaker(number, to: nameDraft, in: meeting.id) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: { Text("The name is kept with this meeting only. Leave it empty to go back to “\(MeetingSpeakers.defaultLabel(renaming ?? 0))”.") }
    }

    /// Notes cannot be written now: they are being written, the transcript is still finishing, or speakers are being separated.
    private func notesBusy(_ meeting: Meeting) -> Bool {
        recorder.notesWriting.contains(meeting.id) || recorder.finishing.contains(meeting.id) || meeting.speakers?.state == .pending
    }

    @ViewBuilder private func notesTab(_ meeting: Meeting) -> some View {
        let route = controller.meetingNotesRoute
        let separating = meeting.speakers?.state == .pending
        if recorder.notesWriting.contains(meeting.id) {
            lede("Writing notes…", color: Palette.accentInk)
        } else if separating {
            // Notes wait for speaker names: "Separating speakers…" first, then "Writing notes…".
            lede(recorder.separating.contains(meeting.id) ? "Separating speakers… Notes are written after that, with their names." : "Notes are written once speakers are separated. Skip separation to write them now.", color: Palette.accentInk)
        } else if let problem = recorder.notesProblem[meeting.id] {
            HStack(alignment: .firstTextBaseline) {
                lede(problem, color: Palette.accentInk)
                Spacer()
                Button("Try Again") { recorder.writeNotes(meeting.id) }.buttonStyle(InkButtonStyle(kind: .outline))
            }
        }
        if let notes = meeting.notes {
            if notes.outdated == true {
                HStack(alignment: .firstTextBaseline) {
                    lede("The transcript, your notes or the speakers changed after these notes were written.", color: Palette.accentInk)
                    Spacer()
                }
            }
            if notes.isEmpty { lede("Nothing in the transcript could be written up as a point, decision or action item.") }
            if let summary = notes.summary { Text(summary).font(WindowType.body(15)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            let titles = NotesKind.meeting.titles
            noteSection(titles.keyPoints, notes.keyPoints, meeting: meeting)
            noteSection(titles.decisions, notes.decisions, meeting: meeting)
            noteSection(titles.actions, notes.actions, meeting: meeting, actions: true)
            HStack(alignment: .firstTextBaseline) {
                lede("Written by \(notes.route). Items cite the lines they rest on\(notes.dropped > 0 ? "; \(notes.dropped) the transcript did not support \(notes.dropped == 1 ? "was" : "were") left out" : "").", color: Palette.ink64)
                Spacer()
                if !controller.notesRouteOff {
                    Button("Update Notes") { recorder.writeNotes(meeting.id) }.buttonStyle(InkButtonStyle(kind: .outline))
                        .disabled(notesBusy(meeting))
                }
            }
        } else if !recorder.notesWriting.contains(meeting.id) && !separating {
            if controller.notesRouteOff {
                HStack(alignment: .firstTextBaseline) {
                    lede(route == nil ? "Choose how notes are written: a title, summary, key points, decisions and action items." : "Notes are off. This meeting keeps its transcript.")
                    Spacer()
                    Button("Choose Notes Route…") { recorder.notesChoicePending = meeting.id }.buttonStyle(InkButtonStyle(kind: .outline))
                }
            } else if recorder.notesProblem[meeting.id] == nil {
                HStack(alignment: .firstTextBaseline) {
                    lede("No notes yet.")
                    Spacer()
                    Button("Write Notes") { recorder.writeNotes(meeting.id) }.buttonStyle(InkButtonStyle(kind: .filled))
                        .disabled(recorder.finishing.contains(meeting.id) || meeting.lines.allSatisfy(\.isHidden))
                }
            }
        }
    }

    @ViewBuilder private func lectureTab(_ meeting: Meeting) -> some View {
        let route = controller.meetingNotesRoute ?? .none
        lede("Lecture notes use concepts, examples and perspectives from the transcript, with citations.")
        lede("Provider: \(route.label). " + controller.meetingNotesDisclosure(route))
        if let notes = meeting.writtenNotes(.lecture) {
            if notes.outdated == true { lede("The source changed after these lecture notes were written.") }
            if let summary = notes.summary { Text(summary).textSelection(.enabled) }
            let titles = NotesKind.lecture.titles
            noteSection(titles.keyPoints, notes.keyPoints, meeting: meeting)
            noteSection(titles.decisions, notes.decisions, meeting: meeting)
            noteSection(titles.actions, notes.actions, meeting: meeting)
            lede("Written by \(notes.route). Unsupported items dropped: \(notes.dropped).")
            Button("Copy Lecture Notes") { copyToPasteboard(MeetingExport.notes(meeting, kind: .lecture)) }.buttonStyle(InkButtonStyle(kind: .outline))
        }
        if let problem = recorder.notesProblem[meeting.id] { lede(problem) }
        if recorder.notesWriting.contains(meeting.id) { lede("Writing notes…") }
        Button(meeting.writtenNotes(.lecture) == nil ? "Generate Lecture Notes" : "Update Lecture Notes") {
            recorder.writeNotes(meeting.id, kind: .lecture)
        }.buttonStyle(InkButtonStyle(kind: .filled))
            .disabled(controller.notesRouteOff || !meeting.finished || notesBusy(meeting) || meeting.lines.allSatisfy(\.isHidden))
        if controller.notesRouteOff { lede("Choose a notes provider in Settings → Meetings first.") }
    }

    /// Speaker separation progress with Skip, then each speaker with
    /// Rename and Merge. Names and merges belong to this meeting only.
    @ViewBuilder private func speakers(_ meeting: Meeting) -> some View {
        if let status = SpeakerFacts.status(meeting.speakers, running: recorder.separating.contains(meeting.id), room: meeting.source.micOnly) {
            HStack(spacing: 12) {
                lede(status, color: meeting.speakers?.state == .failed ? Palette.ink70 : Palette.accentInk)
                Spacer()
                if meeting.speakers?.state == .pending { Button("Skip") { recorder.skipSeparation(meeting.id) }.buttonStyle(InkButtonStyle(kind: .outline)) }
            }
        }
        let numbers = MeetingSpeakers.numbers(meeting)
        if meeting.speakers?.state == .done, !numbers.isEmpty {
            monoLabel("Speakers", size: 11, color: Palette.accentInk).padding(.top, 6)
            FlowRow {
                ForEach(numbers, id: \.self) { number in
                    Menu(MeetingSpeakers.label(number, in: meeting)) {
                        Button("Rename…") { nameDraft = meeting.speakers?.names[number] ?? ""; renaming = number }
                        if numbers.count > 1 {
                            Menu("Merge into") {
                                ForEach(numbers.filter { $0 != number }, id: \.self) { other in
                                    Button(MeetingSpeakers.label(other, in: meeting)) { recorder.mergeSpeaker(number, into: other, in: meeting.id) }
                                }
                            }
                        }
                    }.menuStyle(.button).fixedSize()
                }
            }
            lede("Names stay with this meeting. To move one line, use its speaker label.", color: Palette.ink64)
        }
    }

    @ViewBuilder private func noteSection(_ title: String, _ items: [NoteItem], meeting: Meeting, actions: Bool = false) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                monoLabel(title, size: 11, color: Palette.accentInk).padding(.top, 6)
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if actions {
                            Toggle("", isOn: Binding(get: { item.done == true }, set: { _ in recorder.toggleAction(index, of: meeting.id) }))
                                .toggleStyle(.checkbox).labelsHidden().accessibilityLabel(item.done == true ? "Done" : "Not done")
                        } else { Text("•").font(WindowType.body(14)).accessibilityHidden(true) }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.text).font(WindowType.body(14)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                .strikethrough(item.done == true)
                            NoteSources(recorder: recorder, meeting: meeting, item: item) { tab = .transcript; jump = $0 }
                        }
                    }
                }
            }
        }
    }
}

/// Under a note: its owner, due date and the times it cites, on as many rows as they need.
struct NoteSources: View {
    @ObservedObject var recorder: MeetingRecorder
    let meeting: Meeting
    let item: NoteItem
    let open: (Int) -> Void
    var body: some View {
        FlowRow {
            if let owner = item.owner { monoLabel(owner, size: 11, color: Palette.ink70) }
            if let due = item.due { monoLabel("Due \(due)", size: 11, color: Palette.ink70) }
            ForEach(item.lines, id: \.self) { id in
                if let line = meeting.lines.first(where: { $0.id == id }) {
                    HStack(spacing: 8) {
                        if recorder.kept[meeting.id] != nil { LinePlayButton(player: recorder.player, recorder: recorder, meeting: meeting.id, line: line) }
                        Button { open(id) } label: { monoLabel(MeetingExport.clock(line.start), size: 11, color: Palette.accentInk).underline() }
                            .buttonStyle(.plain).help("Show this line in the transcript")
                            .accessibilityLabel("Cited line at \(MeetingExport.clock(line.start))")
                    }.fixedSize()
                }
            }
        }
    }
}

/// Play, pause and a slider for a meeting's kept audio.
private struct MeetingPlayerBar: View {
    @ObservedObject var player: MeetingPlayer
    let recorder: MeetingRecorder
    let meeting: Meeting
    var body: some View {
        let loaded = player.meeting == meeting.id, playing = loaded && player.isPlaying
        let time = loaded ? player.time : 0, length = loaded ? player.seconds : meeting.seconds
        HStack(spacing: 12) {
            Button { if playing { player.pause() } else { recorder.play(meeting.id) } } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 16)).foregroundStyle(Palette.accentInk)
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(playing ? "Pause" : "Play").accessibilityLabel(playing ? "Pause the meeting’s audio" : "Play the meeting’s audio")
            Slider(value: Binding(get: { time }, set: player.seek), in: 0...max(length, time, 1))
                .tint(Palette.accent).disabled(!loaded).frame(maxWidth: 360)
                .accessibilityLabel("Position in the meeting’s audio").accessibilityValue(MeetingExport.clock(time))
            monoLabel("\(MeetingExport.clock(time)) / \(MeetingExport.clock(length))", size: 11, color: Palette.ink70).fixedSize()
        }
    }
}

/// Plays a meeting's kept audio from one transcript line; shows pause until that line ends.
private struct LinePlayButton: View {
    @ObservedObject var player: MeetingPlayer
    let recorder: MeetingRecorder
    let meeting: String
    let line: MeetingLine
    var body: some View {
        let heard = player.isPlaying && player.meeting == meeting && player.start == line.start && player.time < line.end
        Button { if heard { player.pause() } else { recorder.play(meeting, from: line.start) } } label: {
            Image(systemName: heard ? "pause.fill" : "play.fill").font(.system(size: 10)).foregroundStyle(Palette.accentInk)
                .frame(width: 24, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(heard ? "Pause" : "Play from here")
        .accessibilityLabel(heard ? "Pause" : "Play from \(MeetingExport.clock(line.start))")
    }
}

struct MeetingLineRow: View {
    let line: MeetingLine
    var showEcho = false
    /// "Speaker 2" or a given name once speakers are separated; the stream's label otherwise.
    var label: String? = nil
    /// Set on Them lines after separation: moves this line to another (or a new) speaker.
    var moveTo: ((Int) -> Void)? = nil
    var speakers: [(Int, String)] = []
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            monoLabel(MeetingExport.clock(line.start), size: 11, color: Palette.ink64).frame(width: 56, alignment: .leading)
            let name = label ?? line.stream.label
            Group {
                if let moveTo {
                    Menu {
                        ForEach(speakers.filter { $0.0 != line.speaker }, id: \.0) { speaker in Button("Move to \(speaker.1)") { moveTo(speaker.0) } }
                        Button("Move to a new speaker") { moveTo((speakers.map(\.0).max() ?? 0) + 1) }
                    } label: { monoLabel(name, size: 11, color: Palette.ink).lineLimit(1) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel("\(name), change speaker")
                } else {
                    monoLabel(name, size: 11, color: line.stream == .me ? Palette.accentInk : Palette.ink).lineLimit(1)
                }
            }
            .frame(width: label == nil ? 44 : 96, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(showEcho ? line.text : line.visibleText).font(WindowType.body(14)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(line.isHidden ? Palette.ink64 : Palette.ink)
                if line.localFallback == true { monoLabel("Transcribed on this Mac: the cloud failed", size: 11, color: Palette.ink64) }
                if showEcho && line.shown != nil { monoLabel(line.isHidden ? "Hidden as echo" : "Echo partly hidden", size: 11, color: Palette.ink64) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

@MainActor enum MeetingActions {
    static func saveMarkdown(_ meeting: Meeting, recorder: MeetingRecorder) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = MeetingExport.fileName(meeting)
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(MeetingExport.markdown(meeting).utf8).write(to: url, options: .atomic) }
        catch { recorder.message = "Could not save the Markdown file." }
    }
}

/// Lays items out left to right and starts a new row when one is full; an HStack would not wrap.
private struct FlowRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(subviews, width: proposal.width).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // The proposal, not the bounds: those are only as wide as the widest row.
        for (subview, frame) in zip(subviews, arrange(subviews, width: proposal.width).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat?) -> (size: CGSize, frames: [CGRect]) {
        let spacing: CGFloat = 8, rowSpacing: CGFloat = 6
        var frames: [CGRect] = [], row = 0, size = CGSize.zero
        func centerRow() { for i in row..<frames.count { frames[i].origin.y += (size.height - frames[i].maxY) / 2 } }
        for subview in subviews {
            let item = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            var origin = CGPoint(x: frames.last.map { $0.maxX + spacing } ?? 0, y: frames.last?.minY ?? 0)
            if frames.count > row, origin.x + item.width > width ?? .infinity {
                centerRow(); row = frames.count
                origin = CGPoint(x: 0, y: size.height + rowSpacing)
            }
            frames.append(CGRect(origin: origin, size: item))
            size = CGSize(width: max(size.width, origin.x + item.width), height: max(size.height, origin.y + item.height))
        }
        centerRow()
        return (size, frames)
    }
}
