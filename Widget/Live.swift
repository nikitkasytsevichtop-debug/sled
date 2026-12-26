import ActivityKit
import SwiftUI
import WidgetKit

struct Clock: View {
    let state: RecorderAttributes.ContentState
    var body: some View {
        if let n = state.paused {
            Text(String(format: "%02d:%02d", n / 60, n % 60)).monospacedDigit()
        } else {
            Text(state.start, style: .timer).monospacedDigit()
        }
    }
}
@main struct Live: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecorderAttributes.self) { ctx in
            HStack {
                Text(ctx.state.paused == nil ? "Идёт запись" : "Пауза")
                Spacer()
                Clock(state: ctx.state).frame(width: 100)
                Text("Открыть")
            }.padding().widgetURL(URL(string: "sled://recorder"))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(ctx.state.paused == nil ? "Идёт запись" : "Пауза")
                }
                DynamicIslandExpandedRegion(.trailing) { Clock(state: ctx.state) }
                DynamicIslandExpandedRegion(.bottom) { Text("Открыть диктофон") }
            } compactLeading: {
                Circle().fill(ctx.state.paused == nil ? Color.orange : Color.gray).frame(width: 9, height: 9)
            } compactTrailing: {
                Clock(state: ctx.state).frame(width: 60)
            } minimal: {
                Text(ctx.state.paused == nil ? "Запись" : "Пауза").minimumScaleFactor(0.45)
            }
            .widgetURL(URL(string: "sled://recorder"))
        }
    }
}
