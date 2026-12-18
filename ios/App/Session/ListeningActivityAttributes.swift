import ActivityKit
import Foundation

/// Shared by the app (starts/updates) and the widget extension (draws).
struct ListeningActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var expiresAt: Date?     // nil while dictating
        var dictating: Bool
        var processing: Bool? = nil
        var failure: String? = nil   // shown briefly when a system Control could not start recording
    }
}
