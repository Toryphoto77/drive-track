import ActivityKit
import Foundation

/// 只管理录像实况活动，不参与相机启动结果，系统不可用时不影响录像。
/// MediaService 始终在主线程调用这里，保证重复回调不会并发创建 Activity。
@available(iOS 16.1, *)
final class VideoRecordingLiveActivityController {
  static let shared = VideoRecordingLiveActivityController()

  private var activity: Activity<VideoRecordingActivityAttributes>?

  private init() {}

  func start() {
    // 同一段录像的续段回调只复用现有 Activity，不重复创建。
    guard activity == nil else { return }
    // 设备不支持或用户关闭实况活动时直接返回，录像仍照常进行。
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

    let state = VideoRecordingActivityAttributes.ContentState(startedAt: Date())
    let content = ActivityContent(state: state, staleDate: nil)
    do {
      activity = try Activity.request(
        attributes: VideoRecordingActivityAttributes(),
        content: content,
        pushType: nil
      )
    } catch {
      // Activity 请求失败不是相机失败，不向 Dart 伪造录像错误。
      activity = nil
    }
  }

  func end() {
    guard let activity = activity else { return }
    // 先清空本地引用，停止、失败或异常清理重复进入时也只结束一次。
    self.activity = nil
    Task {
      await activity.end(dismissalPolicy: .immediate)
    }
  }
}
