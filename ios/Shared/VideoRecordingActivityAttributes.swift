import ActivityKit
import Foundation

/// App 与 Widget Extension 共用同一份数据结构，避免两端状态类型不一致。
@available(iOS 16.1, *)
struct VideoRecordingActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    /// 使用相机真正开始写入文件的时间驱动系统计时器。
    var startedAt: Date
  }
}
