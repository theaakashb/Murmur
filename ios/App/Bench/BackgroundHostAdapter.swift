import Foundation

/// The adapter is the only file that touches ListeningSession; the app wires the benchmark through it.
struct ListeningSessionHost: BackgroundHost {
    @MainActor func startListening() async throws { try await ListeningSession.shared.start() }
    @MainActor var sessionAlive: Bool { ListeningSession.shared.state.listening }
    @MainActor func stop() { ListeningSession.shared.stop() }
}
