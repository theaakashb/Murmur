import AppIntents
import SwiftUI
import WidgetKit

/// Control Center and Action button control for the cold-start prototype.
/// Disabled until the switch in Murmur Settings is on; the intent also refuses to start while it is off.
struct ColdStartControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "cc.clouddev.murmur.ios.control.coldstart") {
            ControlWidgetButton(action: ColdStartRecordingIntent()) {
                Label("Record", systemImage: "mic.fill")
            }
            .disabled(!ColdStartFeature.isEnabled())
        }
        .displayName("Murmur Recording")
        .description("Starts a Murmur recording for the keyboard without opening the app.")
    }
}
