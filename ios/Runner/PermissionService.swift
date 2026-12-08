import Foundation
import CoreLocation
import CoreBluetooth
import AVFoundation
import Flutter

/// 权限状态与分步申请（对应 Android MainActivity 的 checkPermissions / requestStep）。
///
/// 映射关系：
/// - foreground / location → 定位“使用 App 期间”（iOS 首次授权只有一个系统框，
///   后续再升“始终允许”由 background 步骤发起）；
/// - background → 定位“始终允许”，后台记录必需；
/// - extras → iOS 蓝牙授权由 CoreBluetooth 首次使用时弹框，通知权限本项目
///   不使用（无系统通知），因此该步骤只回执当前快照；
/// - camera → 相机 + 麦克风；
/// - microphone → 仅麦克风。
final class PermissionService: NSObject, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private var pendingStep: String?
  private var pendingResult: FlutterResult?

  override init() {
    super.init()
    manager.delegate = self
  }

  var authorizationStatus: CLAuthorizationStatus {
    if #available(iOS 14.0, *) {
      return manager.authorizationStatus
    }
    return CLLocationManager.authorizationStatus()
  }

  var isLocationGranted: Bool {
    authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways
  }

  var isBackgroundGranted: Bool {
    authorizationStatus == .authorizedAlways
  }

  private var cameraGranted: Bool {
    AVCaptureDevice.authorizationStatus(for: .video) == .authorized
  }

  private var microphoneGranted: Bool {
    AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
  }

  /// iOS 13+ 的蓝牙授权：notDetermined 视为“可继续”（首次扫描会弹系统框）。
  private var bluetoothGranted: Bool {
    switch CBCentralManager.authorization {
    case .allowedAlways:
      return true
    case .notDetermined:
      return true
    default:
      return false
    }
  }

  func snapshot() -> [String: Any] {
    let auth = authorizationStatus
    let locationDenied = (auth == .denied || auth == .restricted)
    return [
      "location": isLocationGranted,
      "foreground": isLocationGranted,
      "camera": cameraGranted,
      "microphone": microphoneGranted,
      "background": isBackgroundGranted,
      "notifications": true,
      "bluetooth": bluetoothGranted,
      // Dart 侧只识别 Android 权限名，iOS 侧用独立键承载“永久拒绝”语义。
      "permanentlyDenied": [String](),
      "permanentLocationDenied": locationDenied,
      "platform": "ios",
    ]
  }

  func request(step: String, result: @escaping FlutterResult) {
    switch step {
    case "foreground":
      requestLocation(result: result, step: step, background: false)
    case "background":
      guard isLocationGranted else {
        result(merge(snapshot(), [
          "step": step,
          "requested": false,
          "reason": "foreground_not_granted",
        ]))
        return
      }
      requestLocation(result: result, step: step, background: true)
    case "extras":
      // 蓝牙权限在本项目里由 CoreBluetooth 首次扫描/连接时触发；
      // 若还没触发过，Dart 侧把 notDetermined 当作可用，继续走扫描即可。
      result(merge(snapshot(), ["step": step, "requested": false]))
    case "camera":
      requestCamera(result: result, step: step)
    case "microphone":
      requestMicrophone(result: result, step: step)
    default:
      result(FlutterError(code: "INVALID_STEP", message: "Unknown permission step: \(step)", details: nil))
    }
  }

  private func requestLocation(result: @escaping FlutterResult, step: String, background: Bool) {
    let auth = authorizationStatus
    if background {
      if auth == .authorizedAlways {
        result(merge(snapshot(), ["step": step, "requested": false]))
        return
      }
      guard auth == .authorizedWhenInUse else {
        result(merge(snapshot(), ["step": step, "requested": false]))
        return
      }
    } else {
      if auth == .authorizedWhenInUse || auth == .authorizedAlways {
        result(merge(snapshot(), ["step": step, "requested": false]))
        return
      }
      guard auth == .notDetermined else {
        // 已拒绝过：系统不会再弹框，由 Dart 侧引导去设置页。
        result(merge(snapshot(), ["step": step, "requested": false]))
        return
      }
    }

    finishPending(notify: false)
    pendingStep = step
    pendingResult = result

    if background {
      manager.requestAlwaysAuthorization()
      // iOS 有时不会立刻二次弹框；超时按当前状态回执，避免 Dart 侧一直挂起。
      DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
        guard let self = self, self.pendingStep == step else { return }
        self.completePending()
      }
    } else {
      manager.requestWhenInUseAuthorization()
    }
  }

  private func requestCamera(result: @escaping FlutterResult, step: String) {
    if cameraGranted && microphoneGranted {
      result(merge(snapshot(), ["step": step, "requested": false]))
      return
    }
    finishPending(notify: false)
    pendingStep = step
    pendingResult = result

    let group = DispatchGroup()
    if !cameraGranted {
      group.enter()
      AVCaptureDevice.requestAccess(for: .video) { _ in group.leave() }
    }
    if !microphoneGranted {
      group.enter()
      AVCaptureDevice.requestAccess(for: .audio) { _ in group.leave() }
    }
    group.notify(queue: .main) { [weak self] in
      guard let self = self else { return }
      self.completePending()
    }
  }

  private func requestMicrophone(result: @escaping FlutterResult, step: String) {
    if microphoneGranted {
      result(merge(snapshot(), ["step": step, "requested": false]))
      return
    }
    finishPending(notify: false)
    pendingStep = step
    pendingResult = result
    AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
      DispatchQueue.main.async { self?.completePending() }
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard let step = pendingStep else { return }
    // 首次授权框关闭后回调；后台升级时用户选择“使用 App 期间”也在此回执，
    // 不无限等待（系统不会为“始终允许”再弹第二次）。
    if step == "foreground" && authorizationStatus == .notDetermined {
      return
    }
    completePending()
  }

  /// iOS 13 兼容：14 以前走旧版授权回调。
  func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
    if #available(iOS 14.0, *) { return }
    guard pendingStep != nil else { return }
    if status == .notDetermined { return }
    completePending()
  }

  private func completePending() {
    guard let step = pendingStep, let result = pendingResult else { return }
    pendingStep = nil
    pendingResult = nil
    result(merge(snapshot(), ["step": step, "requested": true]))
  }

  private func finishPending(notify: Bool) {
    if notify, let step = pendingStep, let result = pendingResult {
      result(merge(snapshot(), ["step": step, "requested": true]))
    }
    pendingStep = nil
    pendingResult = nil
  }

  private func merge(_ base: [String: Any], _ extra: [String: Any]) -> [String: Any] {
    var out = base
    for (k, v) in extra { out[k] = v }
    return out
  }
}
