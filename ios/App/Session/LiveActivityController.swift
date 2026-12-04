import ActivityKit
import Foundation
import os

/// Starts, updates and ends the Live Activity. Operations run in order.
@MainActor
final class LiveActivityController {
    private var activity: Activity<ListeningActivityAttributes>?
    private var tail: Task<Void, Never>?
    private let log = Logger(subsystem: "cc.clouddev.murmur.ios", category: "liveactivity")

    private func enqueue(_ op: @escaping @MainActor () async -> Void) {
        let prev = tail
        tail = Task { await prev?.value; await op() }
    }

    func begin(_ s: ListeningActivityAttributes.ContentState) {
        enqueue { [self] in
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            for a in Activity<ListeningActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
            do { activity = try Activity.request(attributes: ListeningActivityAttributes(), content: .init(state: s, staleDate: nil)) }
            catch { log.error("request failed: \(error.localizedDescription)") }
        }
    }

    func update(_ s: ListeningActivityAttributes.ContentState) {
        enqueue { [self] in await activity?.update(.init(state: s, staleDate: nil)) }
    }

    func end() {
        enqueue { [self] in
            for a in Activity<ListeningActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
            activity = nil
        }
    }
}
