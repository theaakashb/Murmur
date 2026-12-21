import AppIntents
import SwiftUI
import WidgetKit

/// Control Center and Action button control for the cold-start prototype.
/// Always tappable: while the switch in Murmur Settings is off the intent refuses and says so in a short Live
/// Activity notice and on Home. A disabled control did nothing at all when tapped, with no hint why.
struct ColdStartControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "cc.clouddev.murmur.ios.control.coldstart") {
            ControlWidgetButton(action: ColdStartRecordingIntent()) {
                Label("Record", systemImage: "mic.fill")
            }
        }
        .displayName("Murmur Recording")
        .description("Starts a Murmur recording for the keyboard without opening the app.")
    }
}
