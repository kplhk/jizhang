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
                    Text(context.state.title).font(.headline).foregroundStyle(.white)
                    Text(context.state.detail).font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75)).lineLimit(1)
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
                        Text(context.state.detail).font(.subheadline)
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(context.state.isWarning ? .red : .green)
            } compactTrailing: {
                // 紧凑态只放金额，商家名长了会把金额截掉
                Text(context.state.detail.components(separatedBy: " ").last ?? context.state.detail)
                    .font(.caption2)
                    .lineLimit(1)
            } minimal: {
                Image(systemName: context.state.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(context.state.isWarning ? .red : .green)
            }
        }
    }
}
