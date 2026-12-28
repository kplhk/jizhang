import SwiftUI
import WidgetKit
import ActivityKit

@main
struct JiZhangWidgetBundle: WidgetBundle {
    var body: some Widget {
        JiZhangLiveActivity()
    }
}

struct JiZhangLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JiZhangAttributes.self) { context in
            // 锁屏 / 横幅
            HStack(spacing: 10) {
                Image(systemName: context.state.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(context.state.isWarning ? .red : .green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.title).font(.headline)
                    Text(context.state.detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.75))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(context.state.isWarning ? .red : .green)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.title).font(.headline)
                        Text(context.state.detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(context.state.isWarning ? .red : .green)
            } compactTrailing: {
                Text(context.state.detail)
                    .font(.caption2)
                    .lineLimit(1)
            } minimal: {
                Image(systemName: context.state.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(context.state.isWarning ? .red : .green)
            }
        }
    }
}
