import Foundation
import CoreMotion

/// 传感器事件流（对应 Android drivetrack/sensors）。
///
/// Android 侧一次事件包含：线加速度 ax/ay/az（m/s²，已扣重力）、
/// 原始加速度 rax/ray/raz（m/s²，含重力）、旋转向量 rv
/// （世界系四元数 [x,y,z,w]）、气压 pressure（hPa）、
/// 原始陀螺 gx/gy/gz（rad/s，机体系）与 timeMs。
///
/// iOS 用 CMMotionManager 的 deviceMotion 拼出同一组字段：
/// - userAcceleration 单位是 g → ×9.80665 得 m/s²；
/// - 原始加速度 = (userAcceleration - gravity) × 9.80665，
///   与 Android TYPE_ACCELEROMETER（含重力、静止时 z≈+9.81）一致；
/// - iOS attitude 四元数与 Android 旋转向量同为“设备 → 世界”的主动旋转，
///   且设备三轴方向一致（x 右、y 上、z 朝屏幕外），直接透传 [x,y,z,w]；
///   世界系 x/y 的航向偏置由 Dart 侧首帧标定抵消；
/// - 陀螺仪两者都是机体系 rad/s，直接透传；
/// - 气压用 CMAltimeter 的 pressure（kPa）×10 → hPa。
final class SensorService {
  var onEvent: (([String: Any]) -> Void)?

  private let motion = CMMotionManager()
  private let altimeter = CMAltimeter()
  private var pressureHPa: Double = 0
  private var running = false

  private static let gravity = 9.80665

  func start() {
    guard !running else { return }
    running = true
    startPressure()
    startMotion()
  }

  func stop() {
    running = false
    motion.stopDeviceMotionUpdates()
    altimeter.stopRelativeAltitudeUpdates()
  }

  private func startPressure() {
    guard CMAltimeter.isRelativeAltitudeAvailable() else { return }
    altimeter.startRelativeAltitudeUpdates(to: OperationQueue.main) { [weak self] data, _ in
      guard let self = self, let data = data else { return }
      // CMAltitudeData.pressure 单位 kPa，Android TYPE_PRESSURE 单位 hPa。
      self.pressureHPa = data.pressure.doubleValue * 10.0
    }
  }

  private func startMotion() {
    guard motion.isDeviceMotionAvailable else { return }
    motion.deviceMotionUpdateInterval = 0.02 // 50Hz，与 Android SENSOR_DELAY_GAME 对齐
    motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: OperationQueue.main) { [weak self] data, _ in
      guard let self = self, self.running, let data = data else { return }
      let g = SensorService.gravity
      let user = data.userAcceleration
      let gravity = data.gravity
      let rotation = data.rotationRate
      let q = data.attitude.quaternion

      let rawX = (user.x - gravity.x) * g
      let rawY = (user.y - gravity.y) * g
      let rawZ = (user.z - gravity.z) * g

      let payload: [String: Any] = [
        "ax": user.x * g,
        "ay": user.y * g,
        "az": user.z * g,
        "rax": rawX,
        "ray": rawY,
        "raz": rawZ,
        "rv": [q.x, q.y, q.z, q.w],
        "pressure": self.pressureHPa,
        "gx": rotation.x,
        "gy": rotation.y,
        "gz": rotation.z,
        "timeMs": Int(Date().timeIntervalSince1970 * 1000),
      ]
      self.onEvent?(payload)
    }
  }
}
