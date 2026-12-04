import Foundation

/// "Keep listening for" choices. Raw value is minutes; `always` has no limit ("Until I turn it off").
enum KeepListening: Int, CaseIterable, Codable {
    case off = 0, five = 5, fifteen = 15, always = -1

    static let defaultsKey = "keepListeningMinutes"
    static func stored(_ d: UserDefaults = .standard) -> KeepListening {
        guard d.object(forKey: defaultsKey) != nil else { return .fifteen }
        return KeepListening(rawValue: d.integer(forKey: defaultsKey)) ?? .fifteen
    }
    func store(_ d: UserDefaults = .standard) { d.set(rawValue, forKey: Self.defaultsKey) }
}

/// Pure pace maths for the listening session (no clock, no audio).
enum ListeningPace {
    /// How long a started session waits for activity; nil is no limit. "Off" still waits a minute for the one dictation.
    static func idleWindow(_ keep: KeepListening) -> TimeInterval? { keep == .always ? nil : keep == .off ? 60 : TimeInterval(keep.rawValue * 60) }
    static func expiry(keep: KeepListening, lastActivity: Date) -> Date? { idleWindow(keep).map(lastActivity.addingTimeInterval) }
    static func remaining(expiresAt: Date, now: Date) -> TimeInterval { max(0, expiresAt.timeIntervalSince(now)) }
    static func isExpired(expiresAt: Date, now: Date) -> Bool { now >= expiresAt }
    /// "Off" ends the session as soon as one dictation is delivered.
    static func endsAfterDictation(_ keep: KeepListening) -> Bool { keep == .off }
    /// m:ss
    static func label(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up)); return String(format: "%d:%02d", s / 60, s % 60)
    }
}
