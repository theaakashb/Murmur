import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            Tab("Home", systemImage: "house") { HomeView() }
            Tab("History", systemImage: "clock") { HistoryView() }
            Tab("Dictionary", systemImage: "character.book.closed") { DictionaryView() }
            Tab("Settings", systemImage: "gearshape") { SettingsView() }
        }
    }
}

/// Synthetic entries for UI tests; real History comes from SharedStore.
enum Fixtures {
    static let history: [DictationResult] = GuideText.uses.map { DictationResult(raw: $0.samples[0], cleaned: $0.samples[2], style: .polish) }
}

func loadHistory() -> [DictationResult] { AppEnv.uitest ? Fixtures.history : SharedStore().history }

private func copy(_ text: String) { UIPasteboard.general.string = text }

struct HomeView: View {
    @State private var history: [DictationResult] = []
    @State private var dictating = false
    @ObservedObject private var session = ListeningSession.shared
    var body: some View {
        let words = history.reduce(0) { $0 + Insights.words($1.cleaned).count }
        let days = streak(history)
        ScrollView {
            VStack(spacing: 18) {
                if let error = session.lastError { Text(error).font(Fonts.body(14)).foregroundStyle(Palette.muted) }
                ForEach(session.recoverable, id: \.self) { id in
                    HStack {
                        Text(session.isRecordingIncomplete(id) ? "Incomplete recording" : "Saved recording").font(Fonts.body(14))
                        Spacer()
                        Button("Recover") { session.retryRecording(id) }
                        Button("Discard", role: .destructive) { session.discardRecording(id) }
                    }.row().disabled(session.state == .dictating || session.state == .processing)
                }
                Button { dictating = true } label: {
                    VStack(spacing: 6) {
                        MicIllustration().padding(18).frame(width: 150, height: 150)
                            .background(Palette.card, in: Circle()).overlay(Circle().strokeBorder(Palette.line))
                            .shadow(color: Palette.blue.opacity(0.2), radius: 12, y: 6)
                        Text("Tap to talk").font(Fonts.body(14)).foregroundStyle(Palette.muted)
                    }
                }.buttonStyle(.plain).accessibilityLabel("Tap to talk").accessibilityIdentifier("talk")
                HStack(spacing: 8) {
                    stat("—", "typing saved"); stat(words.formatted(), "words"); stat("\(days) \(days == 1 ? "day" : "days")", "in a row")
                }
                VStack(spacing: 8) {
                    if history.isEmpty { Text("Nothing yet. Your dictations appear here and in History.").font(Fonts.body(14)).foregroundStyle(Palette.muted).frame(maxWidth: .infinity, alignment: .leading) }
                    ForEach(history.prefix(3)) { r in entry(r) }
                }
            }.padding(20)
        }
        .background(Palette.ground.ignoresSafeArea())
        .onAppear { history = loadHistory() }
        .fullScreenCover(isPresented: $dictating, onDismiss: { history = loadHistory() }) { DictationView() }
    }
    private func stat(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(big).font(Fonts.title(24)).minimumScaleFactor(0.6).lineLimit(1)
            Text(small).font(Fonts.body(11)).foregroundStyle(Palette.muted)
        }.foregroundStyle(Palette.ink).padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.pane, in: RoundedRectangle(cornerRadius: 12)).accessibilityElement(children: .combine)
    }
    private func streak(_ h: [DictationResult]) -> Int {
        let cal = Calendar.current
        let days = Set(h.map { cal.startOfDay(for: $0.at) })
        var d = cal.startOfDay(for: Date()), n = 0
        if !days.contains(d) { d = cal.date(byAdding: .day, value: -1, to: d)! }
        while days.contains(d) { n += 1; d = cal.date(byAdding: .day, value: -1, to: d)! }
        return n
    }
    private func entry(_ r: DictationResult) -> some View {
        Button { copy(r.cleaned) } label: {
            HStack(alignment: .top) {
                Text(r.cleaned).font(Fonts.body(14)).lineLimit(2).foregroundStyle(Palette.ink).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text("Copy").font(Fonts.body(12)).foregroundStyle(Palette.blue)
            }.row()
        }.buttonStyle(.plain).accessibilityHint("Copies this text")
    }
}

struct HistoryView: View {
    @State private var history: [DictationResult] = []
    @State private var copied: UUID?
    var body: some View {
        NavigationStack {
            List {
                ForEach(history) { r in
                    Button { copy(r.cleaned); copied = r.id } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.cleaned).font(Fonts.body(15)).foregroundStyle(Palette.ink)
                            Text(copied == r.id ? "Copied" : r.at.formatted(date: .abbreviated, time: .shortened)).font(Fonts.body(12)).foregroundStyle(copied == r.id ? Palette.blue : Palette.muted)
                        }
                    }.listRowBackground(Palette.card)
                }.onDelete { idx in
                    var h = SharedStore().history; h.remove(atOffsets: idx); SharedStore().history = h; history = h
                }
            }
            .scrollContentBackground(.hidden).background(Palette.ground)
            .overlay { if history.isEmpty { VStack(spacing: 8) { Text("Your dictation appears here").font(Fonts.body(20, .semibold)); Text("Completed transcripts are saved here before they are inserted.").font(Fonts.body(14)).foregroundStyle(Palette.muted) }.multilineTextAlignment(.center).padding() } }
            .navigationTitle("History").toolbarTitleDisplayMode(.large)
        }.onAppear { history = loadHistory() }
    }
}

struct DictionaryView: View {
    @AppStorage("dictionary") private var raw = ""  // newline-separated terms
    @State private var draft = ""
    private var terms: [String] { raw.split(separator: "\n").map(String.init) }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Add a word or name", text: $draft).font(Fonts.body(16)).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(add)
                        Button("Add", action: add).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }.listRowBackground(Palette.card)
                Section {
                    ForEach(terms, id: \.self) { Text($0).font(Fonts.body(16)) }
                        .onDelete { idx in var t = terms; t.remove(atOffsets: idx); raw = t.joined(separator: "\n") }
                }.listRowBackground(Palette.card)
            }
            .scrollContentBackground(.hidden).background(Palette.ground)
            .navigationTitle("Dictionary").toolbarTitleDisplayMode(.large)
        }
    }
    private func add() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !terms.contains(t) else { return }
        raw = (terms + [t]).joined(separator: "\n"); draft = ""
    }
}

struct SettingsView: View {
    @AppStorage("style") private var styleRaw = Style.polish.rawValue
    @AppStorage("keepListeningMinutes") private var keep = 5
    @State private var confirmClear = false
    var body: some View {
        NavigationStack {
            Form {
                Picker("Voice", selection: $styleRaw) {
                    ForEach(Array(zip(Style.allCases, GuideText.tone)), id: \.0.rawValue) { Text($0.1).tag($0.0.rawValue) }
                }.onChange(of: styleRaw) { _, v in
                    // The keyboard reads the style from the shared session state.
                    if !AppEnv.uitest { var s = SharedStore().session; s.style = Style(rawValue: v) ?? .polish; SharedStore().session = s }
                }
                Picker("Keep listening for", selection: $keep) {
                    Text("Off").tag(0); Text("5 minutes").tag(5); Text("15 minutes").tag(15); Text("60 minutes").tag(60)
                }
                NavigationLink("Diagnostics") { BenchmarkView() }
                Button("Clear History", role: .destructive) { confirmClear = true }
            }
            .font(Fonts.body(16)).scrollContentBackground(.hidden).background(Palette.ground)
            .navigationTitle("Settings").toolbarTitleDisplayMode(.large)
            .confirmationDialog("Clear all History?", isPresented: $confirmClear) {
                Button("Clear History", role: .destructive) { SharedStore().history = [] }
            }
        }
    }
}
