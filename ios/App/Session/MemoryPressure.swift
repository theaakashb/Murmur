import Foundation
import UIKit

/// How hard the system is pressing for memory.
enum MemoryPressureLevel: Equatable { case warning, critical }

/// Relieves memory pressure in a fixed order: the cleanup model first (1.2B, about 1.25 GB, optional for Tidy and
/// Natural, which run the local rules, and reloadable), then the speech model (about 0.5 GB) only under critical pressure. Both load again on demand.
@MainActor
final class MemoryPressureRelief {
    static let shared = MemoryPressureRelief(
        unloadCleanup: { await DictationCleanup.shared.unload() },
        unloadSpeech: { await SpeechModel.shared.unload() }
    )

    private let unloadCleanup: @MainActor () async -> Void
    private let unloadSpeech: @MainActor () async -> Void
    private var observer: NSObjectProtocol?
    private var source: DispatchSourceMemoryPressure?

    init(unloadCleanup: @escaping @MainActor () async -> Void,
         unloadSpeech: @escaping @MainActor () async -> Void) {
        self.unloadCleanup = unloadCleanup
        self.unloadSpeech = unloadSpeech
    }

    /// Cleanup always goes first; a warning frees only the cleanup model, critical pressure frees the speech model after it.
    func relieve(_ level: MemoryPressureLevel) async {
        await unloadCleanup()
        if level == .critical { await unloadSpeech() }
    }

    /// Starts observing UIKit memory warnings and system memory-pressure events.
    func install(center: NotificationCenter = .default) {
        observe(center: center)
        guard source == nil else { return }
        let s = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        s.setEventHandler { [weak self, weak s] in
            let level: MemoryPressureLevel = (s?.data.contains(.critical) ?? false) ? .critical : .warning
            Task { @MainActor in await self?.relieve(level) }
        }
        s.resume()
        source = s
    }

    /// Observes `UIApplication.didReceiveMemoryWarningNotification` as a warning.
    func observe(center: NotificationCenter) {
        guard observer == nil else { return }
        observer = center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.relieve(.warning) }
        }
    }
}
