import Foundation
import CoreLocation

/// 定位事件流（对应 Android drivetrack/location）。
///
/// iOS 只提供统一的 CLLocation 结果，没有 GPS / 网络 Provider 之分；
/// 事件字段与 Android 完全对齐（lat/lon/alt/hasAlt/speed/bearing/hAcc/
/// vAcc/sAcc/provider/satCount/timeMs）。卫星数 iOS 不公开，固定 -1，
/// Dart 侧按约定存 null，不写进轨迹。
final class LocationService: NSObject, CLLocationManagerDelegate {
  var onEvent: (([String: Any]) -> Void)?
  var directMode = false
  private(set) var isRunning = false

  private let manager = CLLocationManager()

  override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
    manager.distanceFilter = kCLDistanceFilterNone
    manager.activityType = .automotiveNavigation
    manager.pausesLocationUpdatesAutomatically = false
    manager.allowsBackgroundLocationUpdates = true
    if #available(iOS 11.0, *) {
      manager.showsBackgroundLocationIndicator = true
    }
  }

  func start() {
    guard !isRunning else { return }
    isRunning = true
    manager.startUpdatingLocation()
  }

  func stop() {
    isRunning = false
    manager.stopUpdatingLocation()
  }

  /// 直连模式在 iOS 上没有可切换的 Provider，重新启动以应用新的精度策略。
  func restart() {
    if isRunning {
      manager.stopUpdatingLocation()
      manager.startUpdatingLocation()
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard isRunning else { return }
    for location in locations {
      let hasAlt = location.verticalAccuracy >= 0
      let speedValid = location.speed >= 0
      let courseValid = location.course >= 0
      var speedAccuracy = 999.0
      if #available(iOS 13.4, *), speedValid {
        speedAccuracy = location.speedAccuracy
      }
      let payload: [String: Any] = [
        "lat": location.coordinate.latitude,
        "lon": location.coordinate.longitude,
        "alt": hasAlt ? location.altitude : 0.0,
        "hasAlt": hasAlt,
        "speed": speedValid ? location.speed : 0.0,
        "bearing": courseValid ? location.course : 0.0,
        "hAcc": location.horizontalAccuracy >= 0 ? location.horizontalAccuracy : 999.0,
        "vAcc": hasAlt ? location.verticalAccuracy : 999.0,
        "sAcc": speedAccuracy,
        "provider": "gps",
        "satCount": -1,
        "timeMs": Int(location.timestamp.timeIntervalSince1970 * 1000),
      ]
      onEvent?(payload)
    }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    // 定位失败不伪造坐标；下一次系统回调会继续上报。
  }
}
