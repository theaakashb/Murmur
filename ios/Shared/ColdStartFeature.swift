import Foundation

/// Prototype: start and finish a keyboard-adopted recording from a system Control (Control Center or Action button)
/// while Murmur is not running. Off by default until the owner has tested it on a phone.
public enum ColdStartFeature {
    public static let defaultsKey = "coldStartControlEnabled"
    /// The control's kind: the widget renders it, the app reloads it by this kind when a recording starts or ends.
    public static let controlKind = "cc.clouddev.murmur.ios.control.coldstart"
    /// How old the app's heartbeat may be before "dictating" in the session file is not believed: a file left by a
    /// killed app must not keep the control on.
    public static let heartbeatFreshness: TimeInterval = 5
    /// Shared with the widget extension through the App Group, so the Live Activity shows Finish only while the switch is on.
    public static var groupDefaults: UserDefaults { UserDefaults(suiteName: Murmur.appGroup) ?? .standard }
    public static func isEnabled(_ defaults: UserDefaults = groupDefaults) -> Bool { defaults.bool(forKey: defaultsKey) }
    public static func setEnabled(_ on: Bool, _ defaults: UserDefaults = groupDefaults) { defaults.set(on, forKey: defaultsKey) }
    /// Whether the control should read as on: a recording is running, as the shared session says. The app writes
    /// `session.json` and reloads the control on every state change; `touch()` keeps the heartbeat fresh while recording.
    public static func isRecording(_ s: SessionState, now: Date = Date()) -> Bool {
        guard s.dictating, let seen = s.updatedAt else { return false }
        return now.timeIntervalSince(seen) < heartbeatFreshness
    }
}
