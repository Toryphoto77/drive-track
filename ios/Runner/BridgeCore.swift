import Flutter
import UIKit
import AudioToolbox
import AVFoundation
import Security

/// iOS 端 drivetrack/* 通道总桥接。
///
/// Dart 侧（lib/native.dart）零第三方插件，所有原生能力都走手写
/// MethodChannel / EventChannel；本文件把 Android MainActivity 的同名
/// 方法逐一映射到 iOS 系统框架，方法名与返回结构保持完全一致。
final class DriveTrackBridge: NSObject {
  private let messenger: FlutterBinaryMessenger
  private var methodChannel: FlutterMethodChannel?
  private var eventChannels: [FlutterEventChannel] = []
  private var streamHandlers: [StreamBridge] = []
  private var sinks: [String: FlutterEventSink] = [:]

  let permissions: PermissionService
  let location: LocationService
  let sensors: SensorService
  let bluetooth: BluetoothService
  let speech: SpeechService
  let media: MediaService

  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

  init(messenger: FlutterBinaryMessenger, registrar: FlutterPluginRegistrar?) {
    self.messenger = messenger
    self.permissions = PermissionService()
    self.location = LocationService()
    self.sensors = SensorService()
    self.bluetooth = BluetoothService()
    self.speech = SpeechService()
    self.media = MediaService()
    super.init()

    location.onEvent = { [weak self] payload in
      self?.sendEvent("drivetrack/location", payload)
    }
    sensors.onEvent = { [weak self] payload in
      self?.sendEvent("drivetrack/sensors", payload)
    }
    bluetooth.onDevices = { [weak self] payload in
      self?.sendEvent("drivetrack/bleDevices", payload)
    }
    bluetooth.onBtGpsDevices = { [weak self] payload in
      self?.sendEvent("drivetrack/btGpsDevices", payload)
    }
    bluetooth.onData = { [weak self] payload in
      self?.sendEvent("drivetrack/bleData", payload)
    }
    bluetooth.onObd = { [weak self] payload in
      self?.sendEvent("drivetrack/obd", payload)
    }
    speech.onEvent = { [weak self] payload in
      self?.sendEvent("drivetrack/tts", payload)
    }
    media.onRecordingStateChanged = { [weak self] active in
      self?.methodChannel?.invokeMethod("videoRecordingState", arguments: ["active": active])
    }

    registerMethodChannel()
    registerEventChannels()
    registrar?.register(VideoViewFactory(messenger: messenger), withId: "drivetrack/video_view")
  }

  // MARK: - 通道注册

  private func registerMethodChannel() {
    let channel = FlutterMethodChannel(
      name: "drivetrack/native",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "GONE", message: "bridge released", details: nil))
        return
      }
      self.handle(call, result: result)
    }
    methodChannel = channel
  }

  private func registerEventChannels() {
    let names = [
      "drivetrack/location",
      "drivetrack/sensors",
      "drivetrack/bleDevices",
      "drivetrack/bleData",
      "drivetrack/btGpsDevices",
      "drivetrack/gnss",
      "drivetrack/tts",
      "drivetrack/obd",
      // iOS 暂不做视频导入进度上报，但必须注册该通道：Dart 侧监听时
      // 未注册会抛 MissingPluginException，导入页会先报错再失败。
      "drivetrack/videoImportProgress",
    ]
    for name in names {
      let handler = StreamBridge(owner: self, name: name)
      let channel = FlutterEventChannel(name: name, binaryMessenger: messenger)
      channel.setStreamHandler(handler)
      eventChannels.append(channel)
      streamHandlers.append(handler)
    }
  }

  fileprivate func storeSink(_ name: String, sink: FlutterEventSink?) {
    if let sink = sink {
      sinks[name] = sink
    } else {
      sinks.removeValue(forKey: name)
    }
  }

  func sendEvent(_ channel: String, _ payload: Any?) {
    DispatchQueue.main.async { [weak self] in
      self?.sinks[channel]?(payload)
    }
  }

  // MARK: - 方法分发

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getFilesDir":
      result(DriveTrackBridge.filesDirectory())
    case "getCacheDir":
      result(DriveTrackBridge.cacheDirectory())

    case "setAppIcon":
      // iOS 未配置备用图标（CFBundleIcons），保持当前图标。
      result(false)

    case "startForeground":
      beginBackgroundTask()
      result(nil)
    case "stopForeground":
      endBackgroundTask()
      result(nil)

    case "setKeepScreenOn":
      let enabled = boolArg(call, "enabled")
      UIApplication.shared.isIdleTimerDisabled = enabled
      result(["ok": true, "enabled": enabled])

    case "checkBatteryOptimization":
      // iOS 没有可查询/可申请的“电池优化白名单”，低电量模式由用户控制。
      result(["ignored": true])
    case "openBatteryOptimizationSettings":
      result(true)
    case "openTtsSettings":
      openSettings()
      result(true)

    case "startLocation":
      location.start()
      result(nil)
    case "stopLocation":
      location.stop()
      result(nil)
    case "setDirectSatelliteMode":
      let enabled = boolArg(call, "enabled")
      if !permissions.isLocationGranted {
        result([
          "ok": false,
          "directMode": location.directMode,
          "error": "location_not_granted",
        ])
      } else {
        location.directMode = enabled
        if location.isRunning { location.restart() }
        result(["ok": true, "directMode": location.directMode])
      }
    case "getGnssStatus":
      // iOS 不向第三方开放 GNSS 卫星历元（CLLocationManager 无卫星数/CN0 API），
      // 如实返回不可用，由 Dart 侧显示“暂无卫星数据”，不编造数字。
      result(["available": false])

    case "startSensors":
      sensors.start()
      result(nil)
    case "stopSensors":
      sensors.stop()
      result(nil)

    case "checkPermissions":
      result(permissions.snapshot())
    case "requestStep":
      let step = stringArg(call, "step")
      permissions.request(step: step, result: result)
    case "requestPermissions":
      permissions.request(step: "foreground", result: result)

    case "openUrl":
      let urlString = stringArg(call, "url")
      guard let url = URL(string: urlString), !urlString.isEmpty else {
        result(false)
        return
      }
      UIApplication.shared.open(url, options: [:]) { ok in result(ok) }
    case "openAppSettings":
      openSettings()
      result(nil)

    // 安全存储：Android 用 Keystore AES/GCM，iOS 用 Keychain。
    // 登录 token 等敏感小数据依赖这两个方法跨重启保留；之前缺实现，
    // Dart 侧捕获 MissingPluginException 后只留内存会话，App 重启即掉登录。
    case "secureWrite":
      let key = stringArg(call, "key")
      let value = stringArg(call, "value")
      result(!key.isEmpty && secureWrite(key: key, value: value))
    case "secureRead":
      let key = stringArg(call, "key")
      if key.isEmpty {
        result(nil)
      } else {
        result(secureRead(key: key))
      }
    case "secureDelete":
      let key = stringArg(call, "key")
      if !key.isEmpty { secureDelete(key: key) }
      result(nil)

    // 附近赛道导航：iOS 没有“地图 App 选择器”，直接交给 Apple Maps。
    case "startNavigation":
      let lat = numberArg(call, "lat", default: 0)
      let lon = numberArg(call, "lon", default: 0)
      let name = stringArg(call, "name")
      guard lat != 0 || lon != 0 else {
        result(false)
        return
      }
      var comps = URLComponents(string: "https://maps.apple.com/")!
      var items = [URLQueryItem(name: "daddr", value: "\(lat),\(lon)")]
      if !name.isEmpty {
        items.append(URLQueryItem(name: "q", value: name))
      }
      comps.queryItems = items
      guard let url = comps.url else {
        result(false)
        return
      }
      UIApplication.shared.open(url, options: [:]) { ok in result(ok) }

    case "startBleScan":
      bluetooth.startScan(filter: nil)
      result(nil)
    case "scanBleWithServices":
      let uuids = (call.arguments as? [String: Any])?["serviceUuids"] as? [String] ?? []
      bluetooth.startScan(filter: uuids)
      result(nil)
    case "stopBleScan":
      bluetooth.stopScan()
      result(nil)
    case "connectBle":
      bluetooth.connect(address: stringArg(call, "address"))
      result(nil)
    case "disconnectBle":
      bluetooth.disconnect()
      result(nil)
    case "setBleAutoReconnect":
      bluetooth.autoReconnect = boolArg(call, "value", default: true)
      result(nil)
    case "writeBleCharacteristic":
      result(bluetooth.write(
        address: stringArg(call, "address"),
        service: stringArg(call, "serviceUuid"),
        characteristic: stringArg(call, "characteristicUuid"),
        bytes: intListArg(call, "bytes"),
        withResponse: boolArg(call, "withResponse", default: true)
      ))
    case "subscribeBleCharacteristic":
      result(bluetooth.subscribe(
        address: stringArg(call, "address"),
        service: stringArg(call, "serviceUuid"),
        characteristic: stringArg(call, "characteristicUuid"),
        enabled: true
      ))
    case "unsubscribeBleCharacteristic":
      _ = bluetooth.subscribe(
        address: stringArg(call, "address"),
        service: stringArg(call, "serviceUuid"),
        characteristic: stringArg(call, "characteristicUuid"),
        enabled: false
      )
      result(nil)
    case "readBleCharacteristic":
      bluetooth.read(
        address: stringArg(call, "address"),
        service: stringArg(call, "serviceUuid"),
        characteristic: stringArg(call, "characteristicUuid"),
        result: result
      )
    case "readBleRssi":
      // 与 Android 返回结构保持一致：未连接/暂未取到返回 null。
      result(bluetooth.currentRssi())
    case "zeroCalibrate":
      bluetooth.zeroCalibrate()
      result(nil)
    case "scanBleUnfiltered":
      result(bluetooth.startUnfilteredScan())
    case "startClassicDiscovery":
      // iOS 无经典蓝牙（SPP）发现 API；外置 GPS 只支持 BLE 通道。
      result(false)
    case "stopClassicDiscovery":
      result(nil)
    case "listBondedSppDevices":
      // iOS 不向 App 暴露系统已配对设备列表。
      result([])
    case "connectSpp":
      // iOS 不支持经典蓝牙串口（SPP）；上层会因找不到设备而停留在 BLE 通道。
      result(nil)
    case "disconnectSpp":
      result(nil)

    case "listBondedObdDevices":
      // iOS 没有系统蓝牙配对列表；OBD 走 BLE 扫描连接。
      result([])
    case "connectObd":
      bluetooth.connectObd(address: stringArg(call, "address"))
      result(nil)
    case "disconnectObd":
      bluetooth.disconnectObd()
      result(nil)
    case "sendObdCommand":
      result(["ok": bluetooth.sendObdCommand(stringArg(call, "command"))])

    case "getConnectedWifiSsid":
      // 读取 Wi-Fi SSID 需要 Access WiFi Information 授权与定位权限组合，
      // 且当前产品已把设备链路全部迁到 BLE；如实返回 nil，不做假检测。
      result(nil)

    case "ttsIsAvailable":
      result(speech.status())
    case "ttsSpeak":
      speech.speak(
        text: stringArg(call, "text"),
        utteranceId: stringArg(call, "utteranceId").isEmpty
          ? "dt_\(Int(Date().timeIntervalSince1970 * 1000))"
          : stringArg(call, "utteranceId"),
        result: result
      )
    case "ttsStop":
      speech.stop()
      result(nil)
    case "ttsSetRate":
      speech.rate = numberArg(call, "rate", default: 1.0)
      result(nil)
    case "ttsSetPitch":
      speech.pitch = numberArg(call, "pitch", default: 1.0)
      result(nil)
    case "ttsSetVolume":
      speech.volume = numberArg(call, "volume", default: 1.0)
      result(nil)
    case "ttsEngines":
      result(speech.engines())
    case "ttsSetEngine":
      result(["ok": speech.setEngine(stringArg(call, "engine"))])
    case "ttsApplyPreferredEngine":
      result(["ok": speech.setEngine(stringArg(call, "engine"))])
    case "playAudioFile":
      result(speech.playFile(path: stringArg(call, "path")))
    case "audioMuted":
      result(["muted": false, "ringerMode": "normal", "musicVolume": -1])
    case "vibrate":
      let ms = intArg(call, "ms", default: 200)
      vibrate(milliseconds: ms)
      result(true)

    case "startVideoRecording":
      media.startVideoRecording(result: result)
    case "stopVideoRecording":
      media.stopVideoRecording(result: result)
    case "playVideo":
      media.playVideo(path: stringArg(call, "path"), result: result)
    case "pickFile":
      media.pickFile(kind: stringArg(call, "kind"), result: result)
    case "takePhoto":
      media.takePhoto(result: result)
    case "shareFiles":
      media.share(
        paths: (call.arguments as? [String: Any])?["paths"] as? [String] ?? [],
        mime: stringArg(call, "mime"),
        text: stringArg(call, "text"),
        result: result
      )
    case "installApk":
      result(FlutterError(
        code: "NOT_SUPPORTED",
        message: "iOS 不支持 APK 安装",
        details: nil
      ))

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - 工具

  private func beginBackgroundTask() {
    guard backgroundTask == .invalid else { return }
    backgroundTask = UIApplication.shared.beginBackgroundTask(
      withName: "DriveTrackRecording"
    ) { [weak self] in
      self?.endBackgroundTask()
    }
  }

  private func endBackgroundTask() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  // MARK: - Keychain（对齐 Android SecureStore）

  private static let secureService = "com.chixi.drive_track.secure"

  private func keychainQuery(key: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: DriveTrackBridge.secureService,
      kSecAttrAccount as String: key,
    ]
  }

  private func secureWrite(key: String, value: String) -> Bool {
    guard let data = value.data(using: .utf8) else { return false }
    var query = keychainQuery(key: key)
    SecItemDelete(query as CFDictionary)
    query[kSecValueData as String] = data
    // 后台记录时也要能读到会话；设备解锁后即可访问。
    query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
  }

  private func secureRead(key: String) -> String? {
    var query = keychainQuery(key: key)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
          let data = item as? Data,
          let text = String(data: data, encoding: .utf8) else {
      return nil
    }
    return text
  }

  private func secureDelete(key: String) {
    SecItemDelete(keychainQuery(key: key) as CFDictionary)
  }

  private func openSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    UIApplication.shared.open(url, options: [:], completionHandler: nil)
  }

  private func vibrate(milliseconds: Int) {
    let ms = max(50, min(2000, milliseconds))
    if ms < 120 {
      UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
    } else {
      AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
    }
  }

  private func stringArg(_ call: FlutterMethodCall, _ key: String) -> String {
    (call.arguments as? [String: Any])?[key] as? String ?? ""
  }

  private func boolArg(_ call: FlutterMethodCall, _ key: String, default def: Bool = false) -> Bool {
    if let v = (call.arguments as? [String: Any])?[key] as? Bool { return v }
    if let n = (call.arguments as? [String: Any])?[key] as? NSNumber { return n.boolValue }
    return def
  }

  private func intArg(_ call: FlutterMethodCall, _ key: String, default def: Int) -> Int {
    if let v = (call.arguments as? [String: Any])?[key] as? Int { return v }
    if let n = (call.arguments as? [String: Any])?[key] as? NSNumber { return n.intValue }
    return def
  }

  private func numberArg(_ call: FlutterMethodCall, _ key: String, default def: Double) -> Double {
    if let n = (call.arguments as? [String: Any])?[key] as? NSNumber { return n.doubleValue }
    return def
  }

  private func intListArg(_ call: FlutterMethodCall, _ key: String) -> [Int] {
    let raw = (call.arguments as? [String: Any])?[key]
    // Dart 的 Uint8List（utf8.encode 返回值）在 iOS 上是 FlutterStandardTypedData，
    // 不是 [Any]。漏掉这个分支会退化成空数组，命令发出去是空的，设备永远不应答。
    if let typed = raw as? FlutterStandardTypedData {
      return typed.data.map { Int($0) }
    }
    let list = raw as? [Any] ?? []
    return list.map { ($0 as? NSNumber)?.intValue ?? 0 }
  }

  // MARK: - 目录

  /// 与 Android filesDir 对应：App 私有、参与 iCloud 备份的数据目录。
  static func filesDirectory() -> String {
    let fm = FileManager.default
    let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    try? fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
    return base.path
  }

  /// 与 Android cacheDir 对应：可被系统回收的缓存目录。
  static func cacheDirectory() -> String {
    let fm = FileManager.default
    let base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    try? fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
    return base.path
  }
}

/// EventChannel 的 StreamHandler 桥，把 sink 存到 DriveTrackBridge 便于服务广播。
private final class StreamBridge: NSObject, FlutterStreamHandler {
  private weak var owner: DriveTrackBridge?
  private let name: String

  init(owner: DriveTrackBridge, name: String) {
    self.owner = owner
    self.name = name
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    owner?.storeSink(name, sink: events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    owner?.storeSink(name, sink: nil)
    return nil
  }
}
