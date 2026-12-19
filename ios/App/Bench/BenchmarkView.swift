import SwiftUI

struct BenchmarkView: View {
    @StateObject private var runner = BenchRunner()
    @Environment(\.scenePhase) private var scene
    @State private var info = false
    @State private var waiting = false
    @State private var backgrounded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Benchmark").font(Fonts.title())
                    Button { info.toggle() } label: { Image(systemName: "info.circle") }.accessibilityLabel("Details")
                }
                Text("Measures speed and memory on this phone.").font(Fonts.body()).foregroundStyle(Palette.muted)
                if info {
                    Text("Downloads the cleanup models if missing. The background run keeps Murmur ready in the background, asks you to leave the app, then runs the same suite after a few seconds. Results are saved in Documents.")
                        .font(Fonts.body(14)).foregroundStyle(Palette.muted)
                }
                HStack {
                    Button("Run") { Task { await runner.runAll(phase: "foreground") } }
                    Button("Run in background") { Task { await background() } }
                }.buttonStyle(.borderedProminent).disabled(runner.running || waiting)
                if waiting { Text("Ready. Leave the app now.").font(Fonts.body()) }
                if runner.running { ProgressView() }
                if let s = runner.report.sessionAliveSec { Text("Session alive \(BenchMath.fmt(s)) s").font(Fonts.body(14)) }
                ForEach(runner.report.entries, id: \.name) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.name).font(Fonts.body(14, .semibold))
                        Text(e.error.map { "Error: \($0)" } ?? e.values.keys.sorted().map { "\($0) \(BenchMath.fmt(e.values[$0]!))" }.joined(separator: " · "))
                            .font(Fonts.body(12)).foregroundStyle(Palette.muted)
                    }
                }
                // The event trace (no speech, no text): how a TestFlight build gets audio-log.txt and the keyboard's log off the phone.
                ShareLink("Share event log", item: AudioLog.report(store: SharedStore())).buttonStyle(.bordered)
                if !runner.report.entries.isEmpty {
                    HStack {
                        Button("Copy") { UIPasteboard.general.string = runner.report.table() }
                        ShareLink(item: runner.report.table())
                    }.buttonStyle(.bordered)
                }
            }.padding()
        }
        .background(Palette.ground)
        .onChange(of: scene) { _, p in if p == .background { backgrounded = true } }
    }

    private func background() async {
        let host = ListeningSessionHost()
        waiting = true; backgrounded = false; defer { waiting = false; host.stop() }
        do { try await host.startListening() } catch {
            runner.report = BenchRunner.blank("background")
            runner.report.entries = [BenchEntry(name: "start listening", error: "\(error)")]; return
        }
        while !backgrounded { try? await Task.sleep(for: .seconds(1)) }
        try? await Task.sleep(for: .seconds(5))
        waiting = false
        await runner.runAll(phase: "background", host: host)
    }
}
