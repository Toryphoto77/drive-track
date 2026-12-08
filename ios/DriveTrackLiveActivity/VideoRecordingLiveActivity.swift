import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DriveTrackLiveActivityBundle: WidgetBundle {
  var body: some Widget {
    VideoRecordingLiveActivity()
  }
}

struct VideoRecordingLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: VideoRecordingActivityAttributes.self) { context in
      // 锁屏与通知中心使用系统计时样式，无需后台刷新计时文本。
      HStack(spacing: 12) {
        Circle()
          .fill(Color.red)
          .frame(width: 12, height: 12)
        VStack(alignment: .leading, spacing: 4) {
          Text("正在录制视频")
            .font(.headline)
          Text(context.state.startedAt, style: .timer)
            .font(.system(.title3, design: .monospaced))
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
      }
      .padding()
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          HStack(spacing: 6) {
            Circle()
              .fill(Color.red)
              .frame(width: 10, height: 10)
            Text("REC")
              .font(.caption)
              .fontWeight(.semibold)
              .foregroundStyle(Color.red)
          }
        }
        DynamicIslandExpandedRegion(.trailing) {
          Text(context.state.startedAt, style: .timer)
            .font(.system(.body, design: .monospaced))
            .lineLimit(1)
        }
        DynamicIslandExpandedRegion(.bottom) {
          HStack {
            Text("正在录制视频")
              .font(.subheadline)
            Spacer(minLength: 0)
          }
        }
      } compactLeading: {
        Circle()
          .fill(Color.red)
          .frame(width: 8, height: 8)
      } compactTrailing: {
        HStack(spacing: 4) {
          Text("REC")
            .font(.caption2)
            .fontWeight(.semibold)
            .foregroundStyle(Color.red)
          Text(context.state.startedAt, style: .timer)
            .font(.system(.caption2, design: .monospaced))
            .lineLimit(1)
        }
      } minimal: {
        Circle()
          .fill(Color.red)
          .frame(width: 8, height: 8)
      }
    }
  }
}
