import ActivityKit
import Foundation
import os

/// Seam between the listening session and the Live Activity, so tests can check what stays on screen when.
@MainActor
protocol LiveActivityDriving: AnyObject {
    func begin(_ s: ListeningActivityAttributes.ContentState)
    /// Starts an activity when none is active, otherwise updates the one on screen.
    func ensureActive(_ s: ListeningActivityAttributes.ContentState)
    func update(_ s: ListeningActivityAttributes.ContentState)
    func fail(_ message: String)
    func end()
}

/// Starts, updates and ends the Live Activity. Operations run in order.
@MainActor
final class LiveActivityController: LiveActivityDriving {
    private var activity: Activity<ListeningActivityAttributes>?
    private var tail: Task<Void, Never>?
    private let log = Logger(subsystem: "cc.clouddev.murmur.ios", category: "liveactivity")

    private func enqueue(_ op: @escaping @MainActor () async -> Void) {
        let prev = tail
        tail = Task { await prev?.value; await op() }
    }

    /// Ends stale activities (e.g. left by a killed app) and requests a new one.
    private func requestActivity(_ s: ListeningActivityAttributes.ContentState) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        for a in Activity<ListeningActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
        do { activity = try Activity.request(attributes: ListeningActivityAttributes(), content: .init(state: s, staleDate: nil)) }
        catch { log.error("request failed: \(error.localizedDescription)") }
    }

    func begin(_ s: ListeningActivityAttributes.ContentState) {
        enqueue { [self] in await requestActivity(s) }
    }

    func ensureActive(_ s: ListeningActivityAttributes.ContentState) {
        enqueue { [self] in
            if activity != nil {
                await activity?.update(.init(state: s, staleDate: nil))
            } else {
                await requestActivity(s)
            }
        }
    }

    func update(_ s: ListeningActivityAttributes.ContentState) {
        enqueue { [self] in await activity?.update(.init(state: s, staleDate: nil)) }
    }

    /// Shows a short-lived failure notice in place of the activity, for a Control start that could not begin.
    func fail(_ message: String) {
        enqueue { [self] in
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            for a in Activity<ListeningActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
            activity = nil
            let content = ActivityContent(state: ListeningActivityAttributes.ContentState(expiresAt: nil, dictating: false, failure: message), staleDate: nil)
            do {
                let a = try Activity.request(attributes: ListeningActivityAttributes(), content: content)
                await a.end(content, dismissalPolicy: .after(Date().addingTimeInterval(12)))
            } catch { log.error("failure activity failed: \(error.localizedDescription)") }
        }
    }

    func end() {
        enqueue { [self] in
            for a in Activity<ListeningActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
            activity = nil
        }
    }
}
