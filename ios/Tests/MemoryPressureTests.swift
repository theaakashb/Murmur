import XCTest
@testable import Murmur

private final class UnloadSpyCleaner: CleanupEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var _loads = 0, _unloads = 0, _cleans = 0
    var loads: Int { lock.lock(); defer { lock.unlock() }; return _loads }
    var unloads: Int { lock.lock(); defer { lock.unlock() }; return _unloads }
    var cleans: Int { lock.lock(); defer { lock.unlock() }; return _cleans }

    func load(model: URL, gpuLayers: Int) async throws { lock.lock(); _loads += 1; lock.unlock() }
    func clean(_ text: String, style: Style) async throws -> (String, CleanupStats) {
        lock.lock(); _cleans += 1; lock.unlock()
        return ("Please send the report.", CleanupStats())
    }
    func unload() { lock.lock(); _unloads += 1; lock.unlock() }
}

@MainActor
final class MemoryPressureTests: XCTestCase {
    private func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// A warning frees only the cleanup model; the speech model stays loaded for the next dictation.
    func testWarningUnloadsOnlyTheCleanupModel() async {
        var order: [String] = []
        let relief = MemoryPressureRelief(unloadCleanup: { order.append("cleanup") }, unloadSpeech: { order.append("speech") })
        await relief.relieve(.warning)
        XCTAssertEqual(order, ["cleanup"])
    }

    /// Critical pressure unloads the cleanup model first, then the speech model.
    func testCriticalPressureUnloadsCleanupBeforeSpeech() async {
        var order: [String] = []
        let relief = MemoryPressureRelief(unloadCleanup: { order.append("cleanup") }, unloadSpeech: { order.append("speech") })
        await relief.relieve(.critical)
        XCTAssertEqual(order, ["cleanup", "speech"])
    }

    /// The speech model unload does not start until the cleanup unload has finished.
    func testSpeechUnloadWaitsForCleanup() async {
        let gate = UnloadGate()
        let order = OrderLog()
        let relief = MemoryPressureRelief(
            unloadCleanup: {
                order.append("cleanup-start")
                await gate.wait()
                order.append("cleanup-end")
            },
            unloadSpeech: { order.append("speech") }
        )
        let task = Task { await relief.relieve(.critical) }
        await waitUntil { order.values.contains("cleanup-start") }
        XCTAssertEqual(order.values, ["cleanup-start"], "speech unloaded before cleanup finished")
        await gate.open()
        await task.value
        XCTAssertEqual(order.values, ["cleanup-start", "cleanup-end", "speech"])
    }

    /// The UIKit memory warning notification is wired to the warning level.
    func testMemoryWarningNotificationUnloadsCleanup() async {
        let center = NotificationCenter()
        let order = OrderLog()
        let relief = MemoryPressureRelief(unloadCleanup: { order.append("cleanup") }, unloadSpeech: { order.append("speech") })
        relief.observe(center: center)
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        await waitUntil { order.values == ["cleanup"] }
        XCTAssertEqual(order.values, ["cleanup"])
    }

    /// Through the real cleanup actor: unloading frees the engine and the next cleanup loads it again.
    func testCleanupModelUnloadsAndReloadsOnDemand() async throws {
        let cleaner = UnloadSpyCleaner()
        let model = URL(fileURLWithPath: "/tmp/stub.gguf")
        let cleanup = DictationCleanup(cleaner: cleaner, modelURL: { model })
        _ = try await cleanup.cleanup(raw: "um please send the report", style: .polish)
        XCTAssertEqual(cleaner.loads, 1)
        XCTAssertEqual(cleaner.cleans, 1)

        await cleanup.unload()
        XCTAssertEqual(cleaner.unloads, 1)

        _ = try await cleanup.cleanup(raw: "um please send the report", style: .polish)
        XCTAssertEqual(cleaner.loads, 2, "cleanup model did not reload after being unloaded")
    }

    /// With the real cleanup actor behind the relief, the cleanup engine is unloaded before speech is touched.
    func testReliefUnloadsTheRealCleanupModelFirst() async throws {
        let cleaner = UnloadSpyCleaner()
        let model = URL(fileURLWithPath: "/tmp/stub.gguf")
        let cleanup = DictationCleanup(cleaner: cleaner, modelURL: { model })
        _ = try await cleanup.cleanup(raw: "um please send the report", style: .polish)
        var order: [String] = []
        let relief = MemoryPressureRelief(
            unloadCleanup: { await cleanup.unload(); order.append("cleanup") },
            unloadSpeech: {
                XCTAssertEqual(cleaner.unloads, 1, "speech unloaded before the cleanup engine was freed")
                order.append("speech")
            }
        )
        await relief.relieve(.critical)
        XCTAssertEqual(order, ["cleanup", "speech"])
        XCTAssertEqual(cleaner.unloads, 1)
    }
}

/// Holds the cleanup unload open so the ordering of the speech unload can be observed.
@MainActor
private final class UnloadGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() { isOpen = true; continuation?.resume(); continuation = nil }
}

@MainActor
private final class OrderLog {
    var values: [String] = []
    func append(_ s: String) { values.append(s) }
}
