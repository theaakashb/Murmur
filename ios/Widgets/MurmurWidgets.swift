import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct MurmurWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ListeningLiveActivity()
        ColdStartControl()
    }
}

struct ListeningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivityAttributes.self) { ctx in
            ListeningActivityContent(state: ctx.state)
                .activityBackgroundTint(nil)
        } dynamicIsland: { ctx in
            let p = activityPresentation(ctx.state)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: p.symbol).foregroundStyle(Color(red: 0x45 / 255, green: 0x68 / 255, blue: 0xE8 / 255)).padding(.leading, 6) }
                DynamicIslandExpandedRegion(.trailing) { ListeningActivityAction(action: p.action) }
                DynamicIslandExpandedRegion(.center) { Text(p.title).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) { ListeningActivityDetail(detail: p.detail).foregroundStyle(.secondary).lineLimit(2) }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(Color(red: 0x45 / 255, green: 0x68 / 255, blue: 0xE8 / 255))
            } compactTrailing: {
                Image(systemName: p.compactSymbol).foregroundStyle(Color(red: 0x45 / 255, green: 0x68 / 255, blue: 0xE8 / 255))
            } minimal: {
                Image(systemName: p.symbol).foregroundStyle(Color(red: 0x45 / 255, green: 0x68 / 255, blue: 0xE8 / 255))
            }
        }
    }
}
