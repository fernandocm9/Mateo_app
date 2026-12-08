// Target membership: MateoLiveActivityExtension ONLY.
// Replace the generated widget Swift files with this file. Keep ONE @main.
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct MateoLiveActivityBundle: WidgetBundle {
    var body: some Widget { MateoLiveActivity() }
}

struct MateoLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MateoActivityAttributes.self) { context in
            let state = context.state
            HStack(spacing: 16) {
                Image(systemName: symbol(state))
                    .font(.system(size: 28))
                    .foregroundStyle(accent(state))
                VStack(alignment: .leading, spacing: 5) {
                    Text(state.babyName).font(.headline)
                    Text(label(state)).font(.subheadline).foregroundStyle(.white.opacity(0.8))
                }
                Spacer(minLength: 8)
                elapsed(state)
                    .font(.system(size: 28, weight: .light, design: .rounded))
                    .foregroundStyle(accent(state))
                    .multilineTextAlignment(.trailing)
            }
            .padding(20)
            .activityBackgroundTint(Color(red: 0.14, green: 0.15, blue: 0.20))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: symbol(state))
                        .font(.title2).foregroundStyle(accent(state))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    elapsed(state)
                        .font(.system(size: 24, weight: .light, design: .rounded))
                        .foregroundStyle(accent(state))
                        .frame(width: 130).multilineTextAlignment(.trailing)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(state.babyName).font(.headline)
                            Text(label(state)).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if #available(iOS 17.0, *) {
                            Button(intent: StopMateoLiveActivityIntent(activityID: context.activityID)) {
                                Label("Stop Live Activity", systemImage: "stop.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .tint(accent(state))
                        } else {
                            Text("Tap to open").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.top, 6)
                }
            } compactLeading: {
                Image(systemName: symbol(state)).foregroundStyle(accent(state))
            } compactTrailing: {
                elapsed(state).font(.caption2).foregroundStyle(accent(state))
                    .frame(width: 58).multilineTextAlignment(.trailing)
            } minimal: {
                Image(systemName: symbol(state)).foregroundStyle(accent(state))
            }
            .keylineTint(accent(state))
        }
    }

    private func elapsed(_ state: MateoActivityAttributes.ContentState) -> some View {
        // SwiftUI renders this timer itself while the Flutter app is suspended.
        // No once-per-second background work or push notification is required.
        Text(timerInterval: state.startedAt...Date.distantFuture, countsDown: false)
            .monospacedDigit()
    }
    private func symbol(_ state: MateoActivityAttributes.ContentState) -> String {
        state.kind == "Sleep" ? "moon.zzz.fill" : "drop.fill"
    }
    private func accent(_ state: MateoActivityAttributes.ContentState) -> Color {
        state.kind == "Sleep"
            ? Color(red: 0.73, green: 0.89, blue: 0.94)
            : Color(red: 1, green: 0.83, blue: 0.31)
    }
    private func label(_ state: MateoActivityAttributes.ContentState) -> String {
        if state.kind == "Sleep" { return "Sleeping" }
        if state.kind == "Breastfeed" || state.kind == "Combo Feed" {
            return "\(state.kind) · \(state.side)"
        }
        return state.kind
    }
}
