import AppIntents
import SwiftUI
import WidgetKit

/// Control Center and Action button control for the cold-start prototype: a stateful toggle that stays on while
/// Murmur is recording and off otherwise, however the recording started or ended. Its value is read from the shared
/// session file when WidgetKit renders the control, and the app reloads the control on every change of recording state.
/// A tap while off starts a recording; a tap while on finishes it and delivers the text.
/// Always tappable: while the switch in Murmur Settings is off the intent refuses and says so in a short Live
/// Activity notice and on Home. A disabled control did nothing at all when tapped, with no hint why.
struct ColdStartControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: ColdStartFeature.controlKind, provider: RecordingStateProvider()) { recording in
            ControlWidgetToggle(isOn: recording, action: ColdStartToggleIntent()) {
                Label("Murmur Recording", systemImage: "mic.fill")
            } valueLabel: { isOn in
                Label(isOn ? "Recording" : "Not recording", systemImage: isOn ? "waveform" : "mic")
            }
        }
        .displayName("Murmur Recording")
        .description("Starts and finishes a Murmur recording for the keyboard without opening the app.")
    }
}

/// The toggle's current value, read in the widget extension process from the same shared session the keyboard and
/// the Live Activity use. The system calls `currentValue()` when the control renders or reloads; the app reloads it
/// whenever a recording starts or ends.
struct RecordingStateProvider: ControlValueProvider {
    /// The controls gallery shows controls in their inactive state.
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        ColdStartFeature.isRecording(SharedStore().session)
    }
}
