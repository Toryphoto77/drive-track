import 'crash_log.dart';
import 'dart:async';

import 'package:flutter/services.dart';

import 'app_icon_choice.dart';

/// 与 Android 原生通道的唯一接口。零 pub 插件，全部走手写 Method/EventChannel。
class Native {
  static const MethodChannel _m = MethodChannel('drivetrack/native');
  static const EventChannel _loc = EventChannel('drivetrack/location');
  static const EventChannel _sen = EventChannel('drivetrack/sensors');
  static const EventChannel _bleDev = EventChannel('drivetrack/bleDevices');
  static const EventChannel _bleData = EventChannel('drivetrack/bleData');
  static const EventChannel _btGpsDev = EventChannel('drivetrack/btGpsDevices');
  static const EventChannel _gnss = EventChannel('drivetrack/gnss');
  static const EventChannel _tts = EventChannel('drivetrack/tts');
  static const EventChannel _obd = EventChannel('drivetrack/obd');

  // 每个 EventChannel 只创建一次事件流并缓存：EventChannel 的
  // receiveBroadcastStream 每次调用都会注册新的原生消息处理器，
  // 后注册的会顶掉先注册的（Flutter 的实现是 setMessageHandler 覆盖），
  // 多个页面各调一次 getter 时只有最后一个页面能收到事件，先注册的
  // 页面取消订阅还会把原生 sink 置空，其它页面从此收不到任何事件。
  // 缓存成单实例后所有监听方共享同一条广播流，互不顶掉。
  static final Stream<Map<String, dynamic>> _locationStream = _loc
      .receiveBroadcastStream()
      .map((e) => Map<String, dynamic>.from(e as Map));
  static final Stream<Map<String, dynamic>> _sensorStream = _sen
      .receiveBroadcastStream()
      .map((e) => Map<String, dynamic>.from(e as Map));
  static final Stream<Map<String, dynamic>> _bleDeviceStream = _bleDev
      .receiveBroadcastStream()
      .map((e) => Map<String, dynamic>.from(e as Map));
  static final Stream<Map<String, dynamic>> _bleDataStream = _bleData
      .receiveBroadcastStream()
      .map((e) => Map<String, dynamic>.from(e as Map));

  static Stream<Map<String, dynamic>> get locationStream => _locationStream;
  static Stream<Map<String, dynamic>> get sensorStream => _sensorStream;
  static Stream<Map<String, dynamic>> get bleDeviceStream => _bleDeviceStream;
  static Stream<Map<String, dynamic>> get bleDataStream => _bleDataStream;

  /// 外置蓝牙 GPS 专用发现流：无过滤 BLE 扫描与经典蓝牙发现的
  /// 结果（{type: 'ble'|'classic', address, name, rssi, serviceUuids}）。
  /// 与页级 bleDeviceStream 分离，避免 GPS 扫描结果污染页级
  /// “附近扫描结果”列表、造成同一设备出现两条。
  static final Stream<Map<String, dynamic>> _btGpsDeviceStream = _btGpsDev
      .receiveBroadcastStream()
      .map((e) => Map<String, dynamic>.from(e as Map));
  static Stream<Map<String, dynamic>> get btGpsDeviceStream =>
      _btGpsDeviceStream;

  /// v0.1.4 GNSS 卫星事件流：原生 GnssStatus.Callback 上报的历元快照，
  /// {visible, used, avgCn0(-1 表示无 CN0 数据）, byConstellation,
  /// usedByConstellation, l5Seen, timeMs}。卫星数由 satellite_service.dart 解析。
  static final Stream<Map<String, dynamic>> _gnssStream = _gnss
      .receiveBroadcastStream()
      .map((e) => Map<String, dynamic>.from(e as Map));
  static Stream<Map<String, dynamic>> get gnssStream => _gnssStream;

  /// v0.1.4 TTS 完成事件流：{type: 'done'|'error', utteranceId}。
  /// 队列由 voice_service.dart 的 Dart 侧管理，原生只报单条完成。
  static final Stream<Map<String, dynamic>> _ttsStream = _tts
      .receiveBroadcastStream()
      .map((e) => Map<String, dynamic>.from(e as Map));
  static Stream<Map<String, dynamic>> get ttsStream => _ttsStream;

  /// OBD（ELM327）事件流：原生 ObdManager 发出
  /// {type: 'obdConnected'|'obdLine'|'obdDisconnected',
  ///  address, line?, reason?}，obd_service.dart 的
  /// MethodChannelObdPlatform 分发到响应行 / 连通 / 断开三路。
  static final Stream<Map<String, dynamic>> _obdStream = _obd
      .receiveBroadcastStream()
      .map((e) => Map<String, dynamic>.from(e as Map));
  static Stream<Map<String, dynamic>> get obdStream => _obdStream;

  /// v1.8.6 视频导入进度流：importVideoUri 拷贝大文件时，原生按
  /// 已拷贝字节上报 {progress: 0..1}；取消时发 {progress: -1}，
  /// 随后 importVideoUri 返回 null。大文件（运动相机 4K 素材）必须
  /// 有进度，否则界面只有一个转圈，用户以为卡死。
  static const EventChannel _videoImport = EventChannel(
    'drivetrack/videoImportProgress',
  );
  static final Stream<double> _videoImportStream = _videoImport
      .receiveBroadcastStream()
      .map((e) => (e as num?)?.toDouble() ?? 0.0);
  static Stream<double> get videoImportProgress => _videoImportStream;

  /// 取消正在进行的视频导入（置原生取消标志，下一轮拷贝检查到即中断，
  /// 删除半成品文件并让 importVideoUri 返回 null）。
  static Future<void> cancelVideoImport() async {
    try {
      await _m.invokeMethod('cancelVideoImport');
    } catch (e, st) { CrashLog.ignore(e, st); }
  }

  /// OBD：已配对经典蓝牙设备（ELM327 须先在系统蓝牙里配对），
  /// 连接 / 断开 / 发命令。连接结果与响应行走 obdStream，
  /// 不阻塞 UI 线程；sendObdCommand 返回 false = 未连接。
  static Future<List<Map<String, dynamic>>> listBondedObdDevices() async {
    final r = await _m.invokeMethod('listBondedObdDevices');
    return (r as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  static Future<void> connectObd(String address) =>
      _m.invokeMethod('connectObd', {'address': address});
  static Future<void> disconnectObd() => _m.invokeMethod('disconnectObd');
  static Future<bool> sendObdCommand(String command) async {
    try {
      final r = await _m.invokeMethod('sendObdCommand', {'command': command});
      return (Map<String, dynamic>.from(r as Map))['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// 分步授权状态快照。
  /// 返回键：location（前台定位，FINE 或 COARSE 任一已授予）、foreground（同
  /// location）、background（Android 10 以下无后台定位概念时恒为 true）、
  /// notifications（Android 13 以下恒为 true）、bluetooth（Android 12 以下
  /// 恒为 true）、permanentlyDenied（已拒绝且 rationale 为 false 的完整权限
  /// 名列表；注意从未申请过时 rationale 同样为 false，调用方只应在刚发起
  /// 过该步请求、复查仍拒绝时才将其当作永久拒绝，见 permission_gate.dart）。
  static Future<Map<String, dynamic>> checkPermissions() async {
    final r = await _m.invokeMethod('checkPermissions');
    return Map<String, dynamic>.from(r as Map);
  }

  /// 分步拉系统权限框，每步原生侧用不同 requestCode，结果按 code 分发。
  /// - 'foreground'：仅 ACCESS_FINE_LOCATION + ACCESS_COARSE_LOCATION。
  /// - 'extras'：Android 13+ 的 POST_NOTIFICATIONS、Android 12+ 的
  ///   BLUETOOTH_SCAN / BLUETOOTH_CONNECT；低版本对应项不申请。
  /// - 'background'：仅 ACCESS_BACKGROUND_LOCATION，且仅在前台定位已授予
  ///   时才发起；前台未授予时不拉框，返回 requested=false +
  ///   reason=foreground_not_granted。
  /// - 'camera'：CAMERA + RECORD_AUDIO（随同步视频按需申请）。
  /// - 'microphone'（v0.1.3 新增）：仅 RECORD_AUDIO，独立 requestCode。
  /// 返回为 checkPermissions 的快照外加 step / requested（已授予无需申请
  /// 时同样为 false）；未知 step 原生侧报 INVALID_STEP 错误。
  static Future<Map<String, dynamic>> requestStep(String step) async {
    final r = await _m.invokeMethod('requestStep', {'step': step});
    return Map<String, dynamic>.from(r as Map);
  }

  /// 打开本应用的系统设置页（ACTION_APPLICATION_DETAILS_SETTINGS）。
  /// 仅供 permission_gate.dart 在永久拒绝时作为次要入口调用。
  static Future<void> openAppSettings() => _m.invokeMethod('openAppSettings');

  /// v1.8.5 test24：附近赛道选中后调起系统地图导航（高德/百度/谷歌）。
  /// 返回 true=成功调起地图 App，false=设备没装任何地图 App。
  /// [lat]/[lon] 为 WGS-84；[name] 为可选地标名（显示在地图标记上）。
  static Future<bool> startNavigation({
    required double lat,
    required double lon,
    String name = '',
  }) async {
    final r = await _m.invokeMethod('startNavigation', {
      'lat': lat,
      'lon': lon,
      'name': name,
    });
    return r == true;
  }

  /// 残留调用兼容：旧名保留，但 v0.1.1 起只走 foreground 一步，不再打包
  /// 后台定位 / 通知 / 蓝牙。打包是 v0.1.0 的 bug 根因（Android 11+ 会静默
  /// 丢弃与前台定位同批的后台定位项），新代码一律用 requestStep 分步申请。
  static Future<Map<String, dynamic>> requestPermissions() async {
    final r = await _m.invokeMethod('requestPermissions');
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<String> getFilesDir() async =>
      await _m.invokeMethod('getFilesDir') as String;
  static Future<String> getCacheDir() async =>
      await _m.invokeMethod('getCacheDir') as String;
  static Future<void> startForeground() => _m.invokeMethod('startForeground');
  static Future<void> stopForeground() => _m.invokeMethod('stopForeground');

  /// 持续行驶提示：通知栏一条“检测到持续行驶，点此开始记录”。
  /// 只在设置开启且判定成立时调用；原生侧不可用时静默失败。
  static Future<void> showStartSuggestion() =>
      _m.invokeMethod('showStartSuggestion');
  static Future<void> cancelStartSuggestion() =>
      _m.invokeMethod('cancelStartSuggestion');

  /// 当前电量百分比；原生不可用返回 null。
  static Future<int?> getBatteryPercent() async {
    try {
      final v = await _m.invokeMethod('getBatteryPercent');
      return (v as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// 内部存储剩余字节；原生不可用返回 null。
  static Future<int?> getFreeStorageBytes() async {
    try {
      final v = await _m.invokeMethod('getFreeStorageBytes');
      return (v as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  static Future<void> startLocation() => _m.invokeMethod('startLocation');
  static Future<void> stopLocation() => _m.invokeMethod('stopLocation');

  /// 手机定位请求频率（Hz）。原生只把它作为 requestLocationUpdates 的
  /// minTime，实际输出频率仍由手机 GNSS 硬件决定；界面必须显示实测值。
  /// 返回原生实际采用的间隔（毫秒），失败时抛错由调用方回落。
  static Future<Map<String, dynamic>> setLocationRateHz(int hz) async {
    final r = await _m.invokeMethod('setLocationRateHz', {'hz': hz});
    return Map<String, dynamic>.from(r as Map);
  }

  /// 安全存储（Android Keystore AES/GCM 加密后写入私有 SharedPreferences）。
  /// 只用于会话 token 等敏感小数据；原生不可用时返回 false / null，
  /// 调用方不得回落到明文落盘。
  static Future<bool> secureWrite(String key, String value) async {
    final r = await _m.invokeMethod('secureWrite', {
      'key': key,
      'value': value,
    });
    return r == true;
  }

  static Future<String?> secureRead(String key) async {
    final r = await _m.invokeMethod('secureRead', {'key': key});
    return r as String?;
  }

  static Future<void> secureDelete(String key) =>
      _m.invokeMethod('secureDelete', {'key': key});

  /// v1.9.0 安全加固：读取 App 签名完整性与运行环境检测结果。
  /// 返回字段：signatureSha256 / signatureTrusted / rooted /
  /// debuggable / debuggerConnected / fridaDetected。
  /// 原生不可用时返回 signatureTrusted=false，调用方不得据此阻断
  /// 本地核心功能（本地记录不依赖云端）。
  static Future<Map<String, dynamic>> getAppIntegrity() async {
    try {
      final r = await _m.invokeMethod('getAppIntegrity');
      return Map<String, dynamic>.from(r as Map);
    } catch (_) {
      return const {'signatureTrusted': false, 'nativeUnavailable': true};
    }
  }

  /// v1.9.0 证书锁定（TOFU）：校验云端网关 SPKI，域名不符或首次连接
  /// 由原生处理；变更（status=changed）应记录安全事件并提示用户。
  static Future<Map<String, dynamic>> checkCloudCertPin(String host) async {
    try {
      final r = await _m.invokeMethod('checkCloudCertPin', {'host': host});
      return Map<String, dynamic>.from(r as Map);
    } catch (_) {
      return const {'status': 'error'};
    }
  }

  static Future<void> startSensors() => _m.invokeMethod('startSensors');
  static Future<void> stopSensors() => _m.invokeMethod('stopSensors');
  static Future<void> startBleScan() => _m.invokeMethod('startBleScan');
  static Future<void> stopBleScan() => _m.invokeMethod('stopBleScan');
  static Future<void> connectBle(String address, {bool requestBond = true}) =>
      _m.invokeMethod('connectBle', {
        'address': address,
        'requestBond': requestBond,
      });
  static Future<void> disconnectBle() => _m.invokeMethod('disconnectBle');

  /// 当前 BLE 连接的真实信号强度；未连接、读取失败或原生未回调时返回 null。
  /// 超时兜底防止详情页的状态轮询被一次异常读取永久卡住。
  static Future<int?> readBleRssi() async {
    try {
      final value = await _m
          .invokeMethod('readBleRssi')
          .timeout(const Duration(seconds: 2));
      return (value as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  static Future<void> setBleAutoReconnect(bool v) =>
      _m.invokeMethod('setBleAutoReconnect', {'value': v});
  static Future<void> zeroCalibrate() => _m.invokeMethod('zeroCalibrate');

  /// v0.1.3 通用 BLE（外接设备中心 / GoPro / BleDIY UART 用）。
  /// 注意：原生侧仍为单 GATT，一次只能连一台设备，连新设备会断开旧的；
  /// 通知以 {type:'bleNotification', characteristicUuid, bytes} 发到 bleData 流。
  static Future<Map<String, dynamic>> writeBleCharacteristic(
    String address,
    String serviceUuid,
    String characteristicUuid,
    List<int> bytes, {
    bool withResponse = true,
  }) async {
    final r = await _m.invokeMethod('writeBleCharacteristic', {
      'address': address,
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
      'bytes': bytes,
      'withResponse': withResponse,
    });
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<Map<String, dynamic>> subscribeBleCharacteristic(
    String address,
    String serviceUuid,
    String characteristicUuid,
  ) async {
    final r = await _m.invokeMethod('subscribeBleCharacteristic', {
      'address': address,
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
    });
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<void> unsubscribeBleCharacteristic(
    String address,
    String serviceUuid,
    String characteristicUuid,
  ) => _m.invokeMethod('unsubscribeBleCharacteristic', {
    'address': address,
    'serviceUuid': serviceUuid,
    'characteristicUuid': characteristicUuid,
  });

  /// v1.8.9 独立相机 GATT 通道：GoPro 验证/快门专用，与遥测硬件主连接并存。
  /// 四条方法都不碰主 gatt，也不触发断线自动重连。
  /// 通知仍走 bleData 流，带 source:'camera' 与 characteristicUuid。
  static Future<Map<String, dynamic>> connectCameraBle(
    String address, {
    /// 期望的 ATT MTU：0 = 不协商（GoPro 现状）。DJI 传 517——DUML 帧 51
    /// 字节，且它的通知帧可达 256B，MTU 23 会截断。
    int mtu = 0,
  }) async {
    final r = await _m.invokeMethod('connectCameraBle', {
      'address': address,
      'mtu': mtu,
    });
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<Map<String, dynamic>> subscribeCameraBleCharacteristic(
    String serviceUuid,
    String characteristicUuid,
  ) async {
    final r = await _m.invokeMethod('subscribeCameraBleCharacteristic', {
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
    });
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<Map<String, dynamic>> writeCameraBleCharacteristic(
    String serviceUuid,
    String characteristicUuid,
    List<int> bytes, {
    /// false = 无回执写（按相机通道自己的 MTU 分片，发完即返回）。
    /// DJI 的 fff4 只有 WRITE_NO_RESPONSE 属性，按默认回执写会直接失败；
    /// GoPro 的 GP-0073 有回执，保持 true。
    bool withResponse = true,
  }) async {
    final r = await _m.invokeMethod('writeCameraBleCharacteristic', {
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
      'bytes': bytes,
      'withResponse': withResponse,
    });
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<void> disconnectCameraBle() =>
      _m.invokeMethod('disconnectCameraBle');

  static Future<List<int>> readBleCharacteristic(
    String address,
    String serviceUuid,
    String characteristicUuid,
  ) async {
    final r = await _m.invokeMethod('readBleCharacteristic', {
      'address': address,
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
    });
    return (r as List).map((e) => (e as num).toInt()).toList();
  }

  static Future<void> scanBleWithServices(List<String> serviceUuids) =>
      _m.invokeMethod('scanBleWithServices', {'serviceUuids': serviceUuids});

  /// 外置蓝牙 GPS（BtGpsManager）：经典蓝牙 SPP + 经典蓝牙发现 +
  /// 无过滤 BLE 扫描。SPP 数据事件走 bleData 流（sppNmea 等），
  /// 发现事件走 btGpsDeviceStream；返回值除已注明外均为 ok 布尔。
  static Future<List<Map<String, dynamic>>> listBondedSppDevices() async {
    final r = await _m.invokeMethod('listBondedSppDevices');
    return (r as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  static Future<void> connectSpp(String address) =>
      _m.invokeMethod('connectSpp', {'address': address});
  static Future<void> disconnectSpp() => _m.invokeMethod('disconnectSpp');
  static Future<bool> startClassicDiscovery() async =>
      await _m.invokeMethod('startClassicDiscovery') as bool;
  static Future<void> stopClassicDiscovery() =>
      _m.invokeMethod('stopClassicDiscovery');
  static Future<bool> scanBleUnfiltered() async =>
      await _m.invokeMethod('scanBleUnfiltered') as bool;

  static Future<String?> getConnectedWifiSsid() async {
    final r = await _m.invokeMethod('getConnectedWifiSsid');
    return r as String?;
  }

  /// 自动连接设备热点（Android 10+ 会弹一次系统确认框）。
  /// 返回 {ok: bool, reason?: string}；不支持的旧系统会打开 Wi-Fi 设置页。
  static Future<Map<String, dynamic>> connectDeviceHotspot({
    String prefix = 'DriveTrack-',
    required String password,
  }) async {
    final r = await _m.invokeMethod('connectDeviceHotspot', {
      'prefix': prefix,
      'password': password,
    });
    return Map<String, dynamic>.from(r as Map);
  }

  /// 查询原生侧设备热点网络是否已真正就绪。
  /// 用于轮询补判：系统确认框晚点被点、或热点中途掉线时，
  /// 页面都能及时更新状态，不必只依赖首次连接的返回值。
  static Future<bool> isDeviceHotspotConnected() async {
    try {
      final r = await _m.invokeMethod('getDeviceHotspotStatus');
      if (r is Map) return r['connected'] == true;
      return r == true;
    } catch (_) {
      return false;
    }
  }

  /// 解除热点网络绑定，恢复手机默认上网网络。
  static Future<void> disconnectDeviceHotspot() async {
    await _m.invokeMethod('disconnectDeviceHotspot');
  }

  static Future<void> shareFiles(
    List<String> paths,
    String mime,
    String text,
  ) => _m.invokeMethod('shareFiles', {
    'paths': paths,
    'mime': mime,
    'text': text,
  });

  /// 原生相机在后台断开或启动失败时主动回报，避免页面残留假 REC。
  static final StreamController<bool> _videoRecordingStateController =
      StreamController<bool>.broadcast();
  static bool _videoStateHandlerReady = false;

  static Stream<bool> get videoRecordingState {
    if (!_videoStateHandlerReady) {
      _videoStateHandlerReady = true;
      _m.setMethodCallHandler((call) async {
        if (call.method != 'videoRecordingState') return null;
        final active = (call.arguments as Map?)?['active'];
        if (active is bool) _videoRecordingStateController.add(active);
        return null;
      });
    }
    return _videoRecordingStateController.stream;
  }

  /// 同步视频（v0.1.2）：后置摄像头无预览录制，1080p 优先、设备不支持则降档。
  /// start 返回 {ok, path?, error?}；stop 返回本趟全部视频分段路径。
  static Future<Map<String, dynamic>> startVideoRecording() async {
    final r = await _m.invokeMethod('startVideoRecording');
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<List<String>> stopVideoRecording() async {
    final r = await _m.invokeMethod('stopVideoRecording');
    return (r as List).map((e) => e.toString()).toList();
  }

  static Future<void> playVideo(String path) =>
      _m.invokeMethod('playVideo', {'path': path});

  /// v0.1.5 在线更新安装：调原生 installApk（FileProvider +
  /// ACTION_VIEW，见 MainActivity），由系统安装器完成安装。
  /// 返回 true = 已调起系统安装器（安装本身由用户在系统安装器
  /// 里确认；用户未授予“安装未知应用”时系统会引导去授权）。
  /// v1.0.7：用系统浏览器打开外部链接（库链接 / 作者主页 / Issues）。
  static Future<bool> openUrl(String url) async {
    try {
      final r = await _m.invokeMethod('openUrl', {'url': url});
      return r == true;
    } catch (_) {
      return false;
    }
  }

  /// 设备支持的 ABI 列表（Build.SUPPORTED_ABIS，系统偏好顺序），
  /// 在线更新按它挑对应架构的安装包。
  static Future<List<String>> supportedAbis() async {
    final r = await _m.invokeMethod('getSupportedAbis');
    return (r as List?)?.map((e) => e.toString()).toList() ?? const [];
  }

  static Future<bool> installApk(String path) async {
    try {
      await _m.invokeMethod('installApk', {'path': path});
      return true;
    } catch (_) {
      return false;
    }
  }

  /// v0.1.4 语音播报（Android TextToSpeech，语言优先中文）。
  /// v1.2.1：语言按 zh_CN → zh → zh_TW → 系统默认顺序试，
  /// ttsIsAvailable 返回 {available, language: 最终语言代码原样
  /// （如 'zh_CN'/'zh'/'zh_TW'/系统默认代码）/'none', error?}；
  /// 无引擎时 available=false + error='tts_unavailable'，绝不假装播了。
  /// ttsSpeak 返回 {ok, utteranceId?, error?}；完成/失败经 ttsStream 回报，
  /// Dart 侧（voice_service.dart）据此推进队列，原生不做排队。
  static Future<Map<String, dynamic>> ttsIsAvailable() async {
    final r = await _m.invokeMethod('ttsIsAvailable');
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<Map<String, dynamic>> ttsSpeak(
    String text, {
    String? utteranceId,
  }) async {
    final r = await _m.invokeMethod('ttsSpeak', {
      'text': text,
      if (utteranceId != null) 'utteranceId': utteranceId,
    });
    return Map<String, dynamic>.from(r as Map);
  }

  static Future<void> ttsStop() => _m.invokeMethod('ttsStop');

  /// v1.0.3：切换桌面启动图标 alias（见 AndroidManifest 的
  /// LauncherRed / LauncherRb17 / LauncherValkyrie / LauncherSteering /
  /// LauncherCheckered；alias 定义一个不删，见 app_icon_choice.dart）。
  /// 原生侧用 DONT_KILL_APP，不在
  /// 切换瞬间杀 App、不丢数据；部分厂商启动器刷新有延迟，见主题页
  /// 回落说明。返回 false = 原生切换未成功（选择本身仍已持久化，
  /// 下次冷启动会按持久化选择重新同步一次）。
  /// 图标删减后：被删键（'red'/'rb17'/'valkyrie'/'blue'/'gray'）与非法键
  /// 在 Dart 侧先经 AppIconChoice.normalize 折到 'steering' 再发原生，
  /// 原生永远收不到被删键；MainActivity 里的旧映射仅作兜底保留。
  static Future<bool> setAppIcon(String key) async {
    try {
      final r = await _m.invokeMethod('setAppIcon', {
        'icon': AppIconChoice.normalize(key),
      });
      return r == true;
    } catch (_) {
      return false;
    }
  }

  /// 语速 / 音调 / 音量：Dart 侧已 clamp 到 0.5~2.0 / 0.5~2.0 / 0~1，
  /// 原生侧再 clamp 一次（TextToSpeech 接受范围 0.25~4.0，音量 0~1）。
  static Future<void> ttsSetRate(double rate) =>
      _m.invokeMethod('ttsSetRate', {'rate': rate});
  static Future<void> ttsSetPitch(double pitch) =>
      _m.invokeMethod('ttsSetPitch', {'pitch': pitch});
  static Future<void> ttsSetVolume(double volume) =>
      _m.invokeMethod('ttsSetVolume', {'volume': volume});

  /// v0.1.9 TTS 引擎选择器：返回 {engines: [包名…], current: 默认引擎包名}。
  /// 引擎列表来自系统已装 TTS 引擎，不编造；选中的引擎由原生重建
  /// TextToSpeech 实例后生效，语言仍优先中文、中文不可用回退默认。
  static Future<Map<String, dynamic>> ttsEngines() async {
    try {
      final r = await _m.invokeMethod('ttsEngines');
      return Map<String, dynamic>.from(r as Map);
    } catch (_) {
      return {'engines': <String>[], 'current': ''};
    }
  }

  static Future<bool> ttsSetEngine(String packageName) async {
    try {
      final r = await _m.invokeMethod('ttsSetEngine', {'engine': packageName});
      return (Map<String, dynamic>.from(r as Map))['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// v1.2.1 持久化首选引擎：在首次 TTS 初始化前把已保存的首选
  /// 引擎包名传给原生。TTS 尚未创建时原生只记下 override，
  /// 建实例时用它；已创建时原生重建。空串 = 系统默认。
  static Future<bool> ttsApplyPreferredEngine(String packageName) async {
    try {
      final r = await _m.invokeMethod('ttsApplyPreferredEngine', {
        'engine': packageName,
      });
      return (Map<String, dynamic>.from(r as Map))['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// v0.1.9 自定义语音服务回放：播放自定义服务返回的音频文件。
  /// 仅供 VoiceService 的通用自定义端点使用；原生 TTS 播报不走这里。
  static Future<bool> playAudioFile(String path) async {
    try {
      final r = await _m.invokeMethod('playAudioFile', {'path': path});
      return (Map<String, dynamic>.from(r as Map))['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// v1.5.1 可控时长震动：倒计时 3-2-1 与 GO 用原生 Vibrator 震指定
  /// 毫秒（HapticFeedback 没有时长参数，heavyImpact 只有约 20ms，
  /// 用户反馈 321 强震感不够、GO 要一次长震）。原生失败 / 无马达
  /// 时返回 false，调用方回落 HapticFeedback.heavyImpact()，不抛错。
  /// 毫秒数 clamp 到 50~2000，避免误传 0 或过大值。
  static Future<bool> vibrate(int milliseconds) async {
    try {
      final ms = milliseconds.clamp(50, 2000);
      final r = await _m.invokeMethod('vibrate', {'ms': ms});
      return r == true;
    } catch (_) {
      return false;
    }
  }

  /// 设备静音判断（v1.2.1）：只看媒体音量是否为 0，即 muted=true。
  /// TTS 走媒体流，振动/静音响铃模式不再禁播报；响铃模式仍回传，
  /// 供诊断页展示。返回 {muted, ringerMode:
  /// 'normal'/'vibrate'/'silent'/'unknown', musicVolume}。
  static Future<Map<String, dynamic>> audioMuted() async {
    final r = await _m.invokeMethod('audioMuted');
    return Map<String, dynamic>.from(r as Map);
  }

  /// v0.1.4 直连卫星模式：true=只用 GPS_PROVIDER 出位置（网络仅辅星历），
  /// false=恢复 GPS + NETWORK 融合定位。返回 {ok, directMode, error?}；
  /// 定位权限未授予时 ok=false，不假装已切换。卫星快照走 gnssStream。
  static Future<Map<String, dynamic>> setDirectSatelliteMode(
    bool enabled,
  ) async {
    final r = await _m.invokeMethod('setDirectSatelliteMode', {
      'enabled': enabled,
    });
    return Map<String, dynamic>.from(r as Map);
  }

  /// 最近一次 GNSS 历元快照；从未收到过时 {available: false}。
  static Future<Map<String, dynamic>> getGnssStatus() async {
    final r = await _m.invokeMethod('getGnssStatus');
    return Map<String, dynamic>.from(r as Map);
  }

  /// 自带文件导入口（v0.1.2）：系统文件选择器，kind 为 'font' 或 'image'，
  /// 原生侧拷贝到应用 filesDir，返回本机路径；用户取消返回 null。
  /// 字体文件由 Dart 侧 FontLoader 载入，头像直接作 FileImage 显示。
  static Future<String?> pickFile(String kind) async {
    final r = await _m.invokeMethod('pickFile', {'kind': kind});
    return r as String?;
  }

  /// v1.7.x 导入运动相机视频：系统选择器选 video/*，原生侧拷贝到
  /// filesDir/videos/imported_<ts>.mp4，返回 {path, createdMs}（createdMs
  /// 为拍摄时间戳 ms，取 DATE_TAKEN 回落 lastModified）；取消返回 null。
  static Future<Map<String, dynamic>?> pickVideo() async {
    final r = await _m.invokeMethod('pickVideo');
    if (r == null) return null;
    final m = Map<String, dynamic>.from(r as Map);
    return m;
  }

  /// v1.7.x 读取手机相册视频（本 App 自己的相册页用）：MediaStore 查询
  /// 最近 60 段视频，原生生成缩略图缓存后回传。
  /// 返回 [{id, name, durationMs, sizeBytes, dateTakenMs, uri, thumbPath}]；
  /// 无读取媒体权限或查询失败返回空列表（调用方退回系统选择器）。
  static Future<List<Map<String, dynamic>>> listVideos() async {
    try {
      final r = await _m.invokeMethod('listVideos');
      final list = (r as List?) ?? const [];
      return list
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// v1.7.x 把相册里选中的 content:// 视频拷贝到本 App 的
  /// filesDir/videos/imported_<ts>.mp4，返回 {path, createdMs}；
  /// 失败返回 null（不伪造本机路径）。
  static Future<Map<String, dynamic>?> importVideoUri(String uri) async {
    try {
      final r = await _m.invokeMethod('importVideoUri', {'uri': uri});
      if (r == null) return null;
      return Map<String, dynamic>.from(r as Map);
    } catch (_) {
      return null;
    }
  }

  /// v1.7.x 时间轴胶片条：按 count 段抽帧，返回本地 jpg 路径列表
  /// （原生侧已缓存）。失败返回空列表，页面画占位格。
  static Future<List<String>> videoThumbnails(
    String path, {
    int count = 7,
  }) async {
    try {
      final r = await _m.invokeMethod('videoThumbnails', {
        'path': path,
        'count': count,
      });
      return ((r as List?) ?? const []).map((e) => e.toString()).toList();
    } catch (_) {
      return const [];
    }
  }

  /// v0.1.8 记录时保持屏幕常亮：原生 window FLAG_KEEP_SCREEN_ON。
  /// 返回 true = 原生确实加上了 flag；返回 false / 抛错 = 未开启，
  /// 调用方必须按 false 显示“常亮未开启”，绝不假装已开启。
  /// 该 flag 只属于当前 Activity 窗口，App 退出 / Activity 销毁即失效，
  /// 不会在 App 退出后残留。
  static Future<bool> setKeepScreenOn(bool enabled) async {
    try {
      final r = await _m.invokeMethod('setKeepScreenOn', {'enabled': enabled});
      final m = Map<String, dynamic>.from(r as Map);
      return m['ok'] == true && (m['enabled'] as bool? ?? false) == enabled;
    } catch (_) {
      return false;
    }
  }

  /// v0.1.8 电池优化检测：PowerManager.isIgnoringBatteryOptimizations。
  /// 返回 {ignored}；查不到时 ignored=false，页面不得写成“已获白名单”。
  static Future<Map<String, dynamic>> checkBatteryOptimization() async {
    try {
      final r = await _m.invokeMethod('checkBatteryOptimization');
      return Map<String, dynamic>.from(r as Map);
    } catch (_) {
      return {'ignored': false};
    }
  }

  /// v0.1.8 跳系统电池优化设置页：ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS
  /// （手动选本应用），刻意不用 ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS
  /// 自动申请接口，不静默改系统设置、不冒充已获白名单。
  static Future<bool> openBatteryOptimizationSettings() async {
    try {
      await _m.invokeMethod('openBatteryOptimizationSettings');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// v1.0.2 跳系统 TTS 设置页：原生走
  /// Settings.ACTION_TEXT_TO_SPEECH_SETTINGS（系统“文字转语音输出”页，
  /// 可在里面选首选引擎、下载/管理中文语音数据）。
  /// 刻意不用 TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA /
  /// ACTION_CHECK_TTS_DATA：不少设备（尤其无 Google TTS 的国产机）
  /// 没有处理这两个动作的 Activity，直接 startActivity 会抛
  /// ActivityNotFoundException 导致崩溃；也不用
  /// ACTION_VOICE_INPUT_SETTINGS（那是语音输入，不是 TTS）。
  /// 原生侧已 try/catch，个别 OEM 无此设置页时返回 false，调用方
  /// 应改显示文字引导（系统设置 > 系统 > 语言与输入法 >
  /// 文字转语音输出），不要再起第二个 Intent 猜路径。
  static Future<bool> openTtsSettings() async {
    try {
      await _m.invokeMethod('openTtsSettings');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 拍照打点（原生通道）：系统相机 ACTION_IMAGE_CAPTURE +
  /// FileProvider 输出到 filesDir/photo_points/ 唯一文件，返回本机
  /// 路径；用户取消返回 null，相机不可用时抛错由调用方提示。
  static Future<String?> takePhoto() async {
    final r = await _m.invokeMethod('takePhoto');
    return r as String?;
  }
}
