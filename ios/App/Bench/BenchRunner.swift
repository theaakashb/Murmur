import AVFoundation
import Foundation
import UIKit

@MainActor protocol BackgroundHost {
    func startListening() async throws
    var sessionAlive: Bool { get }
    func stop()
}

@MainActor
final class BenchRunner: ObservableObject {
    @Published var report: BenchReport
    @Published var running = false
    private var peak: UInt64 = 0
    private var sampler: Task<Void, Never>?

    static let dictation = "so um I think we should move the meeting to thursday and uh send the agenda tonight because the budget numbers are not final yet and maria said she needs another day to check the travel costs for the spring conference okay thanks"

    init() { report = Self.blank("foreground") }
    static func blank(_ phase: String) -> BenchReport {
        let info = Bundle.main.infoDictionary
        let build = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        return BenchReport(device: Self.machine(), ios: UIDevice.current.systemVersion, build: build, date: Date(), phase: phase)
    }
    static func machine() -> String {
        var u = utsname(); uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    /// Current phys_footprint in bytes (what jetsam counts).
    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t(); var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return r == KERN_SUCCESS ? info.phys_footprint : 0
    }
    private func startPeak() { peak = Self.footprint(); sampler = Task { [weak self] in
        while !Task.isCancelled { self?.peak = max(self?.peak ?? 0, Self.footprint()); try? await Task.sleep(for: .milliseconds(50)) } } }
    private func stopPeak() -> Double { sampler?.cancel(); peak = max(peak, Self.footprint()); return BenchMath.mb(peak) }

    private func step(_ name: String, _ body: () async throws -> [String: Double]) async {
        var e = BenchEntry(name: name)
        let t0 = ProcessInfo.processInfo.thermalState.rawValue
        startPeak()
        do { e.values = try await body() } catch { e.error = "\(error)" }
        e.values["peakMB"] = stopPeak()
        e.values["thermalBefore"] = Double(t0); e.values["thermalAfter"] = Double(ProcessInfo.processInfo.thermalState.rawValue)
        report.entries.append(e)
        // Saved after every step: a run cut short (the phone locking, a kill) still leaves its numbers.
        if let d = try? report.json() { try? d.write(to: Self.fileURL(report.phase), options: .atomic) }
    }

    static func samples(_ clip: String) throws -> [Float] {
        guard let url = Bundle.main.url(forResource: clip, withExtension: "wav") else { throw CocoaError(.fileNoSuchFile) }
        let f = try AVAudioFile(forReading: url)
        guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)) else { throw CocoaError(.fileReadUnknown) }
        try f.read(into: b)
        return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
    }

    func runAll(phase: String, host: BackgroundHost? = nil) async {
        running = true; defer { running = false }
        // The foreground run must not be suspended by auto-lock; the background run is meant to continue with the screen off.
        UIApplication.shared.isIdleTimerDisabled = host == nil; defer { UIApplication.shared.isIdleTimerDisabled = false }
        report = Self.blank(phase)
        let alive0 = Date()
        // Poll the session while the suite runs; the first dead reading ends the survival time.
        var deadAt: Date?
        let watcher = host.map { h in Task { @MainActor in
            while !Task.isCancelled { if deadAt == nil, !h.sessionAlive { deadAt = Date() }; try? await Task.sleep(for: .seconds(1)) } } }

        let asr = ParakeetTranscriber(cache: .assumedWarm)
        await step("parakeet cold load") { try await ModelStore.shared.downloadParakeet(); let t = Date(); try await asr.load(); return ["loadSec": -t.timeIntervalSinceNow] }
        await step("parakeet warm load") { let t = Date(); try await ParakeetTranscriber(cache: .assumedWarm).load(); return ["loadSec": -t.timeIntervalSinceNow] }
        for clip in ["clip04s", "clip12s", "clip26s"] {
            await step("parakeet \(clip)") {
                let s = try Self.samples(clip); let audio = Double(s.count) / 16_000
                let t = Date(); _ = try await asr.transcribe(s); let sec = -t.timeIntervalSinceNow
                return ["audioSec": audio, "transcribeSec": sec, "rtf": BenchMath.rtf(processing: sec, audio: audio)]
            }
        }
        await cleanup("cleanup murmur q8 cpu", .murmurCleanupQ8, gpu: 0)
        await cleanup("cleanup murmur q8 metal", .murmurCleanupQ8, gpu: 99)
        await cleanup("cleanup stock q4 cpu", .lfmStockQ4, gpu: 0)
        await step("both loaded (parakeet + murmur q8 metal)") {
            let c = LlamaCleaner(); try await c.load(model: try await Self.model(.murmurCleanupQ8), gpuLayers: 99)
            defer { c.unload() }
            _ = try await c.clean("hello world", style: .polish)
            return ["footprintMB": BenchMath.mb(Self.footprint())]
        }
        watcher?.cancel()
        if host != nil { report.sessionAliveSec = (deadAt ?? Date()).timeIntervalSince(alive0) }
        report.date = Date()
        if let d = try? report.json() { try? d.write(to: Self.fileURL(phase), options: .atomic) }
    }

    /// Load times only, for `-loadbench` launches from the Mac: a fresh process gives the true cold numbers.
    func runLoads() async {
        report = Self.blank("loads")
        let asr = ParakeetTranscriber(cache: .assumedWarm)
        await step("parakeet cold load") { try await ModelStore.shared.downloadParakeet(); let t = Date(); try await asr.load(); return ["loadSec": -t.timeIntervalSinceNow] }
        await step("parakeet first transcribe") { let s = try Self.samples("clip04s"); let t = Date(); _ = try await asr.transcribe(s); return ["transcribeSec": -t.timeIntervalSinceNow] }
        await step("parakeet second transcribe") { let s = try Self.samples("clip04s"); let t = Date(); _ = try await asr.transcribe(s); return ["transcribeSec": -t.timeIntervalSinceNow] }
        await step("parakeet warm load") { let t = Date(); try await ParakeetTranscriber(cache: .assumedWarm).load(); return ["loadSec": -t.timeIntervalSinceNow] }
        await step("cleanup q8 cpu load") {
            guard let url = ModelStore.shared.localURL(.murmurCleanupQ8) else { throw CocoaError(.fileNoSuchFile) }
            let c = LlamaCleaner(); defer { c.unload() }
            let t = Date(); try await c.load(model: url, gpuLayers: 0); return ["loadSec": -t.timeIntervalSinceNow]
        }
        report.date = Date()
        if let d = try? report.json() { try? d.write(to: Self.fileURL("loads"), options: .atomic) }
    }

    private func cleanup(_ name: String, _ id: ModelID, gpu: Int) async {
        await step(name) {
            let url = try await Self.model(id)
            let c = LlamaCleaner(); defer { c.unload() }
            let t = Date(); try await c.load(model: url, gpuLayers: gpu); let load = -t.timeIntervalSinceNow
            let t1 = Date(); let (_, s) = try await c.clean(Self.dictation, style: .polish); let total = -t1.timeIntervalSinceNow
            return ["loadSec": load, "promptTPS": s.promptTPS, "genTPS": s.genTPS, "firstTokenSec": s.firstTokenSec, "totalSec": total, "threads": Double(s.threads)]
        }
    }

    private static func model(_ id: ModelID) async throws -> URL {
        if let u = ModelStore.shared.localURL(id) { return u }
        try await ModelStore.shared.download(id)
        guard let u = ModelStore.shared.localURL(id) else { throw CocoaError(.fileNoSuchFile) }
        return u
    }

    static func fileURL(_ phase: String) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("bench-\(phase).json")
    }
}
