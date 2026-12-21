import ActivityKit
import Foundation
import os

/// Seam between the listening session and the Live Activity, so tests can check what stays on screen when.
@MainActor
protocol LiveActivityDriving: AnyObject {
    func begin(_ s: ListeningActivityAttributes.ContentState)
    /// Starts an activity when none is active, otherwise updates the one on screen, and returns only once that is
    /// done: whether an activity is on screen. A Control start awaits this inside the intent's `perform()`, the
    /// only window in which iOS lets a background app start a Live Activity.
    func ensureActive(_ s: ListeningActivityAttributes.ContentState) async -> Bool
    func update(_ s: ListeningActivityAttributes.ContentState)
    /// Shows a short failure notice and returns once it was requested, so an intent can await it before returning.
    func fail(_ message: String) async
    func end()
    /// `end()` for a process about to exit, where queued work never runs: blocks briefly until iOS has the request.
    func endBeforeExit()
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

    /// Runs `op` after everything queued before it and waits for its result.
    private func enqueueAndWait<T: Sendable>(_ op: @escaping @MainActor () async -> T) async -> T {
        let prev = tail
        let task = Task { await prev?.value; return await op() }
        tail = Task { _ = await task.value }
        return await task.value
    }

    /// Whether the activity this controller started is still on screen. The user can dismiss it and iOS can end it,
    /// so a kept reference alone does not mean an update would be seen.
    private var activityIsLive: Bool {
        guard let activity else { return false }
        switch activity.activityState {
        case .active, .stale, .pending: return true
        case .ended, .dismissed: return false
        @unknown default: return false
        }
    }

    /// Ends stale activities (e.g. left by a killed app) and requests a new one.
    /// Each outcome goes into the event trace too: a Control start records only while a Live Activity is up, so a
    /// refused request is the first thing to rule out when a cold start stops on its own.
    /// Every step is logged before it runs, so a process that dies mid-request shows which step it reached.
    @discardableResult
    private func requestActivity(_ s: ListeningActivityAttributes.ContentState) async -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { AudioLog.add("live activity: not started, Live Activities are off"); return false }
        let stale = Activity<ListeningActivityAttributes>.activities
        if !stale.isEmpty {
            AudioLog.add("live activity: ending \(stale.count) earlier")
            for a in stale { await a.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
        AudioLog.add("live activity: requesting (\(Self.describe(s)))")
        do {
            activity = try Activity.request(attributes: ListeningActivityAttributes(), content: .init(state: s, staleDate: nil))
            AudioLog.add("live activity: started (\(Self.describe(s)))")
            return true
        } catch {
            log.error("request failed: \(error.localizedDescription)")
            AudioLog.add("live activity: request failed: \(error.localizedDescription)")
            return false
        }
    }

    /// The state an activity shows, for the trace: recording, processing, paused, a failure notice, or how ready the speech model is.
    static func describe(_ s: ListeningActivityAttributes.ContentState) -> String {
        if s.failure != nil { return "failure notice" }
        if s.paused == true { return "paused" }
        let readiness = s.speechReadiness ?? .unavailable
        if s.dictating { return readiness == .ready ? "recording" : "recording (getting ready)" }
        if s.processing == true { return "processing" }
        switch readiness {
        case .ready: return "ready"
        case .loading: return "getting ready"
        case .unavailable: return "not ready"
        }
    }

    func begin(_ s: ListeningActivityAttributes.ContentState) {
        enqueue { [self] in await requestActivity(s) }
    }

    func ensureActive(_ s: ListeningActivityAttributes.ContentState) async -> Bool {
        await enqueueAndWait { [self] in
            if activityIsLive, let activity {
                await activity.update(.init(state: s, staleDate: nil))
                AudioLog.add("live activity: updated (\(Self.describe(s)))")
                return true
            }
            return await requestActivity(s)
        }
    }

    func update(_ s: ListeningActivityAttributes.ContentState) {
        enqueue { [self] in await activity?.update(.init(state: s, staleDate: nil)) }
    }

    /// Shows a short-lived failure notice in place of the activity, for a Control start that could not begin.
    func fail(_ message: String) async {
        await enqueueAndWait { [self] in
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            for a in Activity<ListeningActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
            activity = nil
            let content = ActivityContent(state: ListeningActivityAttributes.ContentState(expiresAt: nil, dictating: false, failure: message), staleDate: nil)
            do {
                let a = try Activity.request(attributes: ListeningActivityAttributes(), content: content)
                await a.end(content, dismissalPolicy: .after(Date().addingTimeInterval(12)))
                AudioLog.add("live activity: failure notice shown")
            } catch {
                log.error("failure activity failed: \(error.localizedDescription)")
                AudioLog.add("live activity: failure notice refused: \(error.localizedDescription)")
            }
        }
    }

    func end() {
        enqueue { [self] in
            let open = Activity<ListeningActivityAttributes>.activities
            for a in open { await a.end(nil, dismissalPolicy: .immediate) }
            if !open.isEmpty { AudioLog.add("live activity: ended") }
            activity = nil
        }
    }

    /// Off the main actor and not through the queue: the main thread is blocked here, so anything on it would deadlock.
    func endBeforeExit() {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for a in Activity<ListeningActivityAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
            done.signal()
        }
        let ended = done.wait(timeout: .now() + 1) == .success
        activity = nil
        AudioLog.add("live activity: \(ended ? "ended" : "end not confirmed") before exit")
    }
}
