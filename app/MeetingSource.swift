import Foundation

// Which audio a meeting records: the two streams and the source of the call's side.

enum MeetingStream: String, Codable {
    case me, them
    var label: String { self == .me ? "Me" : "Them" }
    static let roomLabel = "Room"
}

/// Whose audio "Them" is: one call app (and its helper processes), every app except Murmur, or none.
struct MeetingSource: Codable, Equatable {
    var name: String
    var bundleID: String?
    var allApps = false
    var micOnly = false

    /// The stream that carries the speakers: the microphone alone in a room, else the call's audio.
    var speakerStream: MeetingStream { micOnly ? .me : .them }

    static let everything = MeetingSource(name: "All apps", bundleID: nil, allApps: true)
    static let microphoneOnly = MeetingSource(name: "Only my microphone", bundleID: nil, micOnly: true)
    /// The Start menu's labels for the two sources that are not an app (the window and the menu bar).
    static let everythingMenuTitle = everything.name + " (includes music and notifications)"
    static let microphoneOnlyMenuTitle = microphoneOnly.name
}
