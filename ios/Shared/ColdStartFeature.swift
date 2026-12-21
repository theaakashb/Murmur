import Foundation

/// Prototype: start a keyboard-adopted recording from a system Control (Control Center or Action button)
/// while Murmur is not running. Off by default until the owner has tested it on a phone.
public enum ColdStartFeature {
    public static let defaultsKey = "coldStartControlEnabled"
    /// Shared with the widget extension through the App Group, so the Live Activity shows Finish only while the switch is on.
    public static var groupDefaults: UserDefaults { UserDefaults(suiteName: Murmur.appGroup) ?? .standard }
    public static func isEnabled(_ defaults: UserDefaults = groupDefaults) -> Bool { defaults.bool(forKey: defaultsKey) }
    public static func setEnabled(_ on: Bool, _ defaults: UserDefaults = groupDefaults) { defaults.set(on, forKey: defaultsKey) }
}
