import 'crash_log.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ble_device_link.dart';
import 'sha256.dart';

/// 固件清单里的单个发布版本。
class FirmwareRelease {
  const FirmwareRelease({
    required this.version,
    required this.build,
    required this.model,
    required this.url,
    required this.sha256,
    required this.size,
    this.notes = '',
  });

  final String version;
  final int build;
  final String model;
  final String url;
  final String sha256;
  final int size;
  final String notes;

  static FirmwareRelease? fromJson(Object? value) {
    if (value is! Map) return null;
    final version = (value['version'] ?? '').toString().trim();
    final url = (value['url'] ?? '').toString().trim();
    final sha = normalizeSha256((value['sha256'] ?? '').toString());
    if (version.isEmpty || url.isEmpty || sha == null) return null;
    return FirmwareRelease(
      version: version,
      build: int.tryParse((value['build'] ?? '0').toString()) ?? 0,
      model: (value['model'] ?? '').toString().trim(),
      url: url,
      sha256: sha,
      size: int.tryParse((value['size'] ?? '0').toString()) ?? 0,
      notes: (value['notes'] ?? '').toString(),
    );
  }
}

/// 固件清单：按型号和通道组织。
class FirmwareManifest {
  const FirmwareManifest({
    required this.channel,
    required this.releases,
    this.updatedAt,
  });

  final String channel;
  final String? updatedAt;
  final List<FirmwareRelease> releases;

  /// 该型号下构建号最高的发布；型号为空时退回任意型号。
  FirmwareRelease? latestFor(String model) {
    final matched = releases
        .where((r) => model.isEmpty || r.model.isEmpty || r.model == model)
        .toList();
    if (matched.isEmpty) return null;
    matched.sort((a, b) {
      final byBuild = b.build.compareTo(a.build);
      if (byBuild != 0) return byBuild;
      return compareFirmwareVersion(b.version, a.version);
    });
    return matched.first;
  }

  static FirmwareManifest fromJson(Map<String, dynamic> json) {
    final raw = json['releases'];
    final list = <FirmwareRelease>[];
    if (raw is List) {
      for (final item in raw) {
        final release = FirmwareRelease.fromJson(item);
        if (release != null) list.add(release);
      }
    }
    return FirmwareManifest(
      channel: (json['channel'] ?? 'stable').toString(),
      updatedAt: json['updatedAt']?.toString(),
      releases: list,
    );
  }
}

/// 设备通过 WiFi 热点返回的自身信息。
class FirmwareDeviceInfo {
  const FirmwareDeviceInfo({
    required this.model,
    required this.version,
    required this.build,
    this.freeHeap,
    this.uptimeMs,
    this.note,
    this.batteryPercent,
    this.charging,
  });

  final String model;
  final String version;
  final int build;
  final int? freeHeap;
  final int? uptimeMs;
  final String? note;

  /// 外接硬件实时电量（0..100）。旧固件不返回该字段时为 null，
  /// 界面显示“—”，不拿 0 冒充。
  final int? batteryPercent;

  /// 是否正在充电；设备不返回时为 null（界面不显示充电状态）。
  final bool? charging;

  static FirmwareDeviceInfo? fromJson(Object? value) {
    if (value is! Map) return null;
    final model = (value['model'] ?? '').toString().trim();
    final version = (value['fw'] ?? value['version'] ?? '').toString().trim();
    if (version.isEmpty) return null;
    return FirmwareDeviceInfo(
      model: model,
      version: version,
      build: int.tryParse((value['build'] ?? '0').toString()) ?? 0,
      freeHeap: int.tryParse((value['freeHeap'] ?? '').toString()),
      uptimeMs: int.tryParse((value['uptimeMs'] ?? '').toString()),
      note: value['note']?.toString(),
      batteryPercent: parseBatteryPercent(value),
      charging: parseBool(value['charging']),
    );
  }
}

/// 从设备 JSON 里读电量（0..100）。只认明确的百分比字段；
/// 电压之类不换算，避免把 4.1V 猜成百分比。
int? parseBatteryPercent(Object? value) {
  if (value is! Map) return null;
  for (final key in const ['battery', 'batteryPct', 'batteryPercent', 'bat']) {
    final raw = value[key];
    if (raw is num) {
      final v = raw.round();
      if (v >= 0 && v <= 100) return v;
    } else if (raw is String) {
      final v = int.tryParse(raw.trim().replaceAll('%', ''));
      if (v != null && v >= 0 && v <= 100) return v;
    }
  }
  return null;
}

/// 电量显示稳定器：电压采样在负载变化时会出现 ±1 的来回抖动，
/// 界面只在变化达到阈值后才更新，避免用户看到“一会儿多一会儿少”。
class BatteryPercentSmoother {
  BatteryPercentSmoother({this.minDelta = 2});

  final int minDelta;
  int? _displayed;

  int? update(int? raw) {
    // 设备未就绪（battMv=-1 / 旧固件不上报）时必须回到“—”，
    // 不能保留上一次的旧百分比冒充当前读数。
    if (raw == null) {
      _displayed = null;
      return null;
    }
    if (_displayed == null || (raw - _displayed!).abs() >= minDelta) {
      _displayed = raw;
    }
    return _displayed;
  }
}

bool? parseBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final v = value.trim().toLowerCase();
    if (v == 'true' || v == '1' || v == 'yes') return true;
    if (v == 'false' || v == '0' || v == 'no') return false;
  }
  return null;
}

int? _intField(Map value, List<String> keys) {
  for (final key in keys) {
    final raw = value[key];
    if (raw is num) return raw.round();
    if (raw is String) {
      final v = int.tryParse(raw.trim());
      if (v != null) return v;
    }
  }
  return null;
}

/// 单圈结果：设备侧 GNSS 判圈后给出圈序、用时，新版固件还带
/// 过线 UTC 与分段用时（缺省为空，不编数）。
class DeviceLap {
  const DeviceLap({
    required this.index,
    required this.timeMs,
    this.valid = true,
    this.utcMs,
    this.sectorMs = const [],
  });

  final int index;
  final int timeMs;
  final bool valid;

  /// 过线时刻（Unix 毫秒）；旧固件 / 未定位时为 null。
  final int? utcMs;

  /// 分段用时（毫秒），与设备侧计时线配置一致；无分段时为空。
  final List<int> sectorMs;

  /// 宽松解析：接受 {i|index|laps, timeMs|ms|lapMs|durationMs}，
  /// 也接受 "1:23.456" / "83.456" 形式的字符串。
  static DeviceLap? fromJson(Object? value, {int fallbackIndex = 0}) {
    if (value is num) {
      final ms = value.round();
      if (ms <= 0) return null;
      return DeviceLap(index: fallbackIndex, timeMs: ms);
    }
    if (value is! Map) return null;
    final index =
        _intField(value, const ['i', 'index', 'lap', 'n']) ?? fallbackIndex;
    var ms = _intField(value, const [
      'timeMs',
      'ms',
      'lapMs',
      'durationMs',
      'time_ms',
    ]);
    ms ??= parseLapTimeText(value['time'] ?? value['dur'] ?? value['t']);
    if (ms == null || ms <= 0) return null;
    final utc = _intField(value, const ['utc', 'utcMs', 'epoch']);
    final rawSectors = value['sec'] ?? value['sectors'] ?? value['secMs'];
    final sectors = rawSectors is List
        ? rawSectors
              .whereType<num>()
              .map((e) => e.round())
              .where((e) => e >= 0)
              .toList()
        : const <int>[];
    return DeviceLap(
      index: index,
      timeMs: ms,
      utcMs: utc != null && utc > 0 ? utc : null,
      sectorMs: sectors,
    );
  }

  /// "1:23.456" → 83456 ms；"83.456" → 83456 ms；"83456" → 83456 ms。
  static int? parseLapTimeText(Object? value) {
    if (value is num) {
      final v = value.toDouble();
      // 小于 3600 的数字按秒，否则按毫秒（单圈不可能超过 1 小时）。
      return v < 3600 ? (v * 1000).round() : v.round();
    }
    if (value is! String) return null;
    final text = value.trim();
    if (text.isEmpty) return null;
    final parts = text.split(':');
    try {
      if (parts.length == 1) {
        final sec = double.parse(parts[0]);
        return sec < 3600 ? (sec * 1000).round() : sec.round();
      }
      if (parts.length == 2) {
        final min = int.parse(parts[0]);
        final sec = double.parse(parts[1]);
        return ((min * 60 + sec) * 1000).round();
      }
      if (parts.length == 3) {
        final hour = int.parse(parts[0]);
        final min = int.parse(parts[1]);
        final sec = double.parse(parts[2]);
        return ((hour * 3600 + min * 60 + sec) * 1000).round();
      }
    } catch (e, st) { CrashLog.ignore(e, st); }
    return null;
  }
}

/// 下发给固件的计时线：中心点、行车方向（真北 0°，顺时针）、
/// 判定半宽（米）。n=0 为起终点，1/2 为分段线。
class DeviceLapLine {
  const DeviceLapLine({
    required this.index,
    required this.lat,
    required this.lon,
    required this.headingDeg,
    required this.halfWidthM,
    this.minLapMs = 30000,
  });

  final int index;
  final double lat;
  final double lon;
  final double headingDeg;
  final double halfWidthM;
  final int minLapMs;

  Map<String, dynamic> toCommand() => {
    'cmd': 'lap-line',
    'n': index,
    'lat': lat,
    'lon': lon,
    'hdg': headingDeg,
    'w': halfWidthM,
    if (index == 0) 'min': minLapMs,
  };
}

/// 自研硬件支持的 GNSS 输出档位；其他值返回 null，绝不就近冒充。
int? parseGnssRateHz(Object? value) {
  final hz = value is num
      ? value.toInt()
      : int.tryParse((value ?? '').toString().trim());
  return const [10, 20, 25].contains(hz) ? hz : null;
}

/// BLE `status` 回包的实时状态。字段缺省一律为 null，界面显示“—”，
/// 绝不把缺省值当成 0 或“未录制”。
class DeviceRuntimeStatus {
  const DeviceRuntimeStatus({
    this.batteryPercent,
    this.batteryMv,
    this.charging,
    this.recording,
    this.hasFix,
    this.imuReady,
    this.baroReady,
    this.satellites,
    this.gnssRateHz,
    this.lapCount,
    this.currentLapMs,
    this.lastLapMs,
    this.bestLapMs,
    this.uptimeMs,
    this.freeHeap,
    this.sdPresent,
    this.sdState,
    this.sdTotalKb,
    this.sdFreeKb,
    this.supportsShutdown = false,
    this.supportsLaps = false,
    this.supportsGnssRate = false,
    this.supportsFileBackhaul = false,
    this.supportsMountCal = false,
    this.mountState,
    this.mountPhase,
    this.imuAx,
    this.imuAy,
    this.imuAz,
    this.imuGx,
    this.imuGy,
    this.imuGz,
    this.imuRollDeg,
    this.imuPitchDeg,
    this.imuCalibrated,
    this.baroTempC,
    this.baroPressPa,
    this.baroAltM,
    this.baroRelAltM,
    this.baroCalibrated,
    this.baroAltSource,
  });

  final int? batteryPercent;

  /// 电池电压（mV）。固件尚未采到有效值时为 -1，界面必须显示“—”。
  final int? batteryMv;
  final bool? charging;
  final bool? recording;
  final bool? hasFix;

  /// 传感器初始化与采样任务状态；旧固件未上报时为 null。
  final bool? imuReady;
  final bool? baroReady;
  final int? satellites;
  final int? gnssRateHz;
  final int? lapCount;
  final int? currentLapMs;
  final int? lastLapMs;
  final int? bestLapMs;
  final int? uptimeMs;
  final int? freeHeap;

  /// microSD 状态（固件 0.4.0+ 才上报，旧固件为 null → 界面不显示这一行）。
  final bool? sdPresent;
  final String? sdState; // ok / no_card / mount_fail
  final int? sdTotalKb;
  final int? sdFreeKb;

  bool get sdMounted => sdPresent == true && (sdTotalKb ?? 0) > 0;

  /// 固件能力：旧固件不报 caps，对应按钮置灰并提示升级固件。
  final bool supportsShutdown;
  final bool supportsLaps;
  final bool supportsGnssRate;

  /// 固件是否提供 SD 整场记录列表/下载接口（file-backhaul）。
  final bool supportsFileBackhaul;

  /// 固件是否支持硬件 IMU 安装标定（imu-cal）。
  final bool supportsMountCal;

  /// 安装标定状态：none / level / full；旧固件未上报时为 null。
  final String? mountState;

  /// 当前标定阶段：idle / level / dynamic / done。
  final String? mountPhase;

  /// IMU 实时读数（固件 0.4.2+ 的 imuData）；缺字段一律 null → 界面显示“—”，
  /// 不把“没数据”伪装成 0。
  final double? imuAx;
  final double? imuAy;
  final double? imuAz;
  final double? imuGx;
  final double? imuGy;
  final double? imuGz;
  final double? imuRollDeg;
  final double? imuPitchDeg;

  /// 陀螺零偏自动标定是否完成（开机静置自动执行）。
  final bool? imuCalibrated;

  /// 气压计实时读数与自动零点标定状态。
  final double? baroTempC;
  final double? baroPressPa;
  final double? baroAltM;

  /// 相对自动零点的高度（米），用于看台架/车辆的真实高差。
  final double? baroRelAltM;
  final bool? baroCalibrated;

  /// 绝对高度基准来源：calibrating / nvs / gps / none。
  /// 旧固件不上报时为 null，界面显示“—”。
  final String? baroAltSource;

  static DeviceRuntimeStatus fromJson(Map<String, dynamic> json) {
    final caps =
        (json['caps'] as List?)
            ?.map((e) => e.toString().toLowerCase())
            .toSet() ??
        const <String>{};
    bool supports(String name, String flagKey) {
      final flag = parseBool(json[flagKey]);
      if (flag != null) return flag;
      return caps.contains(name);
    }

    final recording = parseBool(json['recording'] ?? json['rec']);
    final fix = parseBool(json['fix'] ?? json['hasFix'] ?? json['gnss']);
    final imu = json['imuData'];
    final imuData = imu is Map
        ? imu.cast<String, dynamic>()
        : const <String, dynamic>{};
    final baro = json['baroData'];
    final baroData = baro is Map
        ? baro.cast<String, dynamic>()
        : const <String, dynamic>{};
    // battMv <= 0 表示电压尚未就绪（固件用 -1 上报），此时不能显示
    // 0%，也不能回退到上一次的旧读数。
    final batteryMv = _intField(json, const ['battMv', 'batteryMv']);
    double? dbl(Map<String, dynamic> src, List<String> keys) {
      for (final k in keys) {
        final v = src[k];
        if (v is num) return v.toDouble();
      }
      return null;
    }

    return DeviceRuntimeStatus(
      batteryPercent: (batteryMv != null && batteryMv <= 0)
          ? null
          : parseBatteryPercent(json),
      batteryMv: batteryMv,
      charging: parseBool(json['charging']),
      recording: recording,
      hasFix: fix,
      imuReady: parseBool(json['imuReady'] ?? json['imu']),
      baroReady: parseBool(json['baroReady'] ?? json['baro']),
      satellites: _intField(json, const ['sats', 'satellites', 'sat']),
      gnssRateHz: parseGnssRateHz(json['gnssHz'] ?? json['gnssRateHz']),
      lapCount: _intField(json, const ['laps', 'lapCount', 'lap_count']),
      currentLapMs: _intField(json, const [
        'currentLapMs',
        'curLapMs',
        'lapMs',
        'current_ms',
      ]),
      lastLapMs: _intField(json, const ['lastLapMs', 'last_ms', 'lastLap']),
      bestLapMs: _intField(json, const ['bestLapMs', 'best_ms', 'bestLap']),
      uptimeMs: _intField(json, const ['uptimeMs', 'uptime_ms']),
      freeHeap: _intField(json, const ['freeHeap', 'free_heap']),
      sdPresent: parseBool(json['sd'] ?? json['sdPresent'] ?? json['sdOk']),
      sdState: json['sdState']?.toString() ?? json['sd_state']?.toString(),
      sdTotalKb: _intField(json, const ['sdTotalKb', 'sd_total_kb']),
      sdFreeKb: _intField(json, const ['sdFreeKb', 'sd_free_kb']),
      supportsShutdown: supports('shutdown', 'shutdown'),
      supportsLaps: supports('laps', 'lapsApi'),
      supportsGnssRate: supports('gnss-rate', 'gnssRateApi'),
      supportsFileBackhaul: supports('file-backhaul', 'fileBackhaul'),
      supportsMountCal: supports('imu-cal', 'imuCalApi'),
      mountState: json['mount']?.toString(),
      mountPhase: json['mountPhase']?.toString(),
      imuAx: dbl(imuData, const ['ax']),
      imuAy: dbl(imuData, const ['ay']),
      imuAz: dbl(imuData, const ['az']),
      imuGx: dbl(imuData, const ['gx']),
      imuGy: dbl(imuData, const ['gy']),
      imuGz: dbl(imuData, const ['gz']),
      imuRollDeg: dbl(imuData, const ['roll', 'rollDeg']),
      imuPitchDeg: dbl(imuData, const ['pitch', 'pitchDeg']),
      imuCalibrated: parseBool(imuData['cal'] ?? imuData['calibrated']),
      baroTempC: dbl(baroData, const ['temp', 'tempC', 'tc']),
      baroPressPa: dbl(baroData, const ['press', 'pressPa', 'pa']),
      baroAltM: dbl(baroData, const ['alt', 'altM']),
      baroRelAltM: dbl(baroData, const ['rel', 'relAltM']),
      baroCalibrated: parseBool(baroData['cal'] ?? baroData['calibrated']),
      baroAltSource:
          baroData['src']?.toString() ??
          baroData['altSrc']?.toString() ??
          baroData['baseline']?.toString(),
    );
  }
}

class FirmwareProgress {
  const FirmwareProgress(this.received, this.total);

  final int received;
  final int total;

  double get fraction => total <= 0 ? 0 : (received / total).clamp(0.0, 1.0);
}

/// 比较点分版本号；a 大于 b 返回正数。
int compareFirmwareVersion(String a, String b) {
  List<int> parts(String v) => v
      .split('.')
      .map((p) => int.tryParse(p.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
      .toList();
  final pa = parts(a);
  final pb = parts(b);
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final va = i < pa.length ? pa[i] : 0;
    final vb = i < pb.length ? pb[i] : 0;
    if (va != vb) return va - vb;
  }
  return 0;
}

/// 设备 SD 卡上的一场完整记录（session_0001.ndjson 这类文件）。
class DeviceRecordingFile {
  const DeviceRecordingFile({required this.name, required this.size});

  final String name;
  final int size;

  /// 界面展示用的大小，如 “12.3 MB”。
  String get sizeLabel {
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// 自研硬件的固件在线升级：清单拉取、下载校验、BLE 直传。
///
/// 设备侧协议（与固件 dt_api.c / dt_ota.c 保持一致，全部走 NUS）：
/// - `{"cmd":"info"}` → `{"t":"info",...}`
/// - `{"cmd":"status"}` → `{"t":"status",...}`
/// - `{"cmd":"ota-begin","size":N,"sha256":"..."}` → `{"t":"ota","ev":"begin",...}`
/// - 二进制帧 `0x01 + 固件字节` 持续写入 RX 特征
/// - `{"cmd":"ota-end"}` → 设备校验摘要、切换启动分区并重启
///
/// 整个过程不启动 WiFi 热点，手机网络不受影响。
class FirmwareUpdateService {
  FirmwareUpdateService({
    DeviceBleChannel? channel,
    String? address,
    HttpClient? client,
  }) : _channel = channel ?? BleDeviceLink.instance,
       _client = client ?? HttpClient() {
    final channel = _channel;
    if (address != null && address.isNotEmpty && channel is BleDeviceLink) {
      channel.address = address;
    }
  }

  static const String domesticManifestUrl =
      'https://cdn.jsdelivr.net/gh/Toryphoto77/drive-track@main/firmware/manifest.json';

  static const String fallbackManifestUrl =
      'https://raw.githubusercontent.com/Toryphoto77/drive-track/main/firmware/manifest.json';

  final DeviceBleChannel _channel;
  final HttpClient _client;

  /// 最近一次 BLE 请求失败原因；成功为 null。设备页用它显示现场诊断。
  String? get lastBleError =>
      _channel is BleDeviceLink ? (_channel as BleDeviceLink).lastError : null;

  /// 拉取固件清单：优先国内 CDN，失败后回退原始地址。
  Future<FirmwareManifest> fetchManifest({
    Duration timeout = const Duration(seconds: 20),
  }) async {
    Object? lastError;
    for (final url in const [domesticManifestUrl, fallbackManifestUrl]) {
      try {
        final body = await _getString(url, timeout: timeout);
        final decoded = jsonDecode(body);
        if (decoded is! Map) throw const FormatException('清单格式不正确');
        final manifest = FirmwareManifest.fromJson(
          decoded.cast<String, dynamic>(),
        );
        if (manifest.releases.isEmpty) throw const FormatException('清单里没有可用固件');
        return manifest;
      } catch (e) {
        lastError = e;
      }
    }
    throw FirmwareUpdateException('固件清单获取失败：$lastError');
  }

  /// 探测当前连接的设备；蓝牙未连接或设备无响应时返回 null。
  Future<FirmwareDeviceInfo?> probeDevice({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final reply = await _channel.request(const {
      'cmd': 'info',
    }, timeout: timeout);
    if (reply == null || reply['t'] != 'info') return null;
    return FirmwareDeviceInfo.fromJson(reply);
  }

  /// 读取实时状态（电量 / 定位 / 传感器 / SD 卡）。
  /// 蓝牙未连接或设备无响应时返回 null，供轮询使用，不抛异常。
  Future<DeviceRuntimeStatus?> readStatus({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final reply = await _channel.request(const {
      'cmd': 'status',
    }, timeout: timeout);
    if (reply == null || reply['t'] != 'status') return null;
    return DeviceRuntimeStatus.fromJson(reply);
  }

  /// 通知设备开始本地记录（建立新的 session 文件）。失败只返回 false，
  /// 不抛异常：手机端记录不应因为设备蓝牙抖动而中断。
  ///
  /// [startLine] / [sectorLines] 在 start 之前逐条下发，固件随后用自己的
  /// GNSS 判过线并记圈。旧固件不认 lap-line 时会回 unknown，但不影响
  /// start 与整场数据记录，因此这里不因计时线失败而中止开录。
  Future<bool> startDeviceRecording({
    DeviceLapLine? startLine,
    List<DeviceLapLine> sectorLines = const [],
    Duration timeout = const Duration(seconds: 4),
  }) async {
    if (startLine != null) {
      await _channel.request(startLine.toCommand(), timeout: timeout);
      for (final line in sectorLines) {
        await _channel.request(line.toCommand(), timeout: timeout);
      }
    }
    final reply = await _channel.request(const {
      'cmd': 'start',
    }, timeout: timeout);
    return reply != null && (reply['ok'] == true || reply['ok'] == 1);
  }

  /// 通知设备结束本地记录并落盘。失败同样只返回 false。
  Future<bool> stopDeviceRecording({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final reply = await _channel.request(const {
      'cmd': 'stop',
    }, timeout: timeout);
    return reply != null && (reply['ok'] == true || reply['ok'] == 1);
  }

  /// 读取设备端已记录圈速。未连接 / 格式异常时返回空列表（不抛异常）。
  Future<List<DeviceLap>> readLaps({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final reply = await _channel.request(const {
      'cmd': 'laps',
    }, timeout: timeout);
    final raw = reply?['laps'];
    if (raw is! List) return const [];
    final laps = <DeviceLap>[];
    for (var i = 0; i < raw.length; i++) {
      final lap = DeviceLap.fromJson(raw[i], fallbackIndex: i + 1);
      if (lap != null) laps.add(lap);
    }
    return laps;
  }

  /// 设置自研硬件 GNSS 输出频率，立即经 BLE 下发到固件。
  Future<void> setGnssRate(
    int hz, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (parseGnssRateHz(hz) == null) {
      throw ArgumentError.value(hz, 'hz', '只支持 10 / 20 / 25 Hz');
    }
    final reply = await _channel.request({
      'cmd': 'gnss',
      'hz': hz,
    }, timeout: timeout);
    if (reply == null) {
      throw FirmwareUpdateException('频率设置失败：设备未响应');
    }
    if (reply['ok'] != true && reply['ok'] != 1) {
      throw FirmwareUpdateException('设备拒绝设置频率：${reply['error'] ?? '未知原因'}');
    }
  }

  /// 开始硬件 IMU 安装标定：固件先等静止约 2 s 求竖直轴，
  /// 再等直线加速约 2 s 求车头方向。进度通过 status 的 mountPhase 读取。
  Future<void> startImuMountCalibration({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final reply = await _channel.request(const {
      'cmd': 'imu-cal',
      'action': 'start',
    }, timeout: timeout);
    if (reply == null) {
      throw FirmwareUpdateException('安装标定启动失败：设备未响应');
    }
    if (reply['ok'] != true && reply['ok'] != 1) {
      throw FirmwareUpdateException('设备拒绝开始安装标定');
    }
  }

  /// 清除已保存的 IMU 安装标定，恢复按编译期安装角度处理。
  Future<void> resetImuMountCalibration({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final reply = await _channel.request(const {
      'cmd': 'imu-cal',
      'action': 'reset',
    }, timeout: timeout);
    if (reply == null) {
      throw FirmwareUpdateException('清除安装标定失败：设备未响应');
    }
    if (reply['ok'] != true && reply['ok'] != 1) {
      throw FirmwareUpdateException('设备拒绝清除安装标定');
    }
  }

  /// 列出设备 SD 卡上的全部会话文件（回到 pits 后可整场回传）。
  ///
  /// 蓝牙未连接、设备未插卡或固件过旧时抛出明确异常，
  /// 不把空列表当成“没有记录”。
  Future<List<DeviceRecordingFile>> listRecordings({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final reply = await _channel.request(const {
      'cmd': 'files',
    }, timeout: timeout);
    if (reply == null) {
      throw FirmwareUpdateException('设备未响应（请先连接设备蓝牙）');
    }
    if (reply['ok'] == false || reply['ok'] == 0) {
      throw FirmwareUpdateException('设备不支持记录回传（需要 SD 卡与新版固件）');
    }
    final raw = reply['files'];
    if (raw is! List) return const [];
    final files = <DeviceRecordingFile>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final name = item['name'];
      if (name is! String || !_isSafeRecordingName(name)) continue;
      final size = item['size'];
      files.add(
        DeviceRecordingFile(name: name, size: size is num ? size.toInt() : 0),
      );
    }
    files.sort((a, b) => a.name.compareTo(b.name));
    return files;
  }

  /// 经 BLE 分块下载一场 SD 记录到本地，先写 .part 再改名。
  Future<File> downloadRecording(
    String name, {
    required Directory directory,
    void Function(int received, int total)? onProgress,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (!_isSafeRecordingName(name)) {
      throw ArgumentError.value(name, 'name', '只允许 session* 记录文件');
    }
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final target = File('${directory.path}/$name');
    final partial = File('${target.path}.part');
    final sink = partial.openWrite();
    var offset = 0;
    var total = -1;
    try {
      while (true) {
        final reply = await _channel.request({
          'cmd': 'file-read',
          'name': name,
          'off': offset,
          'len': 512,
        }, timeout: timeout);
        if (reply == null) {
          throw FirmwareUpdateException('记录回传中断：设备未响应');
        }
        if (reply['ok'] == false || reply['ok'] == 0) {
          throw FirmwareUpdateException('记录回传失败：${reply['error'] ?? '设备拒绝'}');
        }
        final size = reply['size'];
        if (size is num && size >= 0) total = size.toInt();
        final raw = reply['data'];
        if (raw is! String || raw.isEmpty) break;
        final bytes = base64Decode(raw);
        if (bytes.isEmpty) break;
        sink.add(bytes);
        offset += bytes.length;
        onProgress?.call(offset, total);
        if (reply['eof'] == true || reply['eof'] == 1) break;
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (await target.exists()) {
      await target.delete();
    }
    await partial.rename(target.path);
    return target;
  }

  /// 只接受本设备生成的文件名，杜绝路径穿越。
  bool _isSafeRecordingName(String name) =>
      RegExp(r'^session[_.][A-Za-z0-9_.-]+$').hasMatch(name) &&
      !name.contains('..');

  /// App 内关机：`{"cmd":"shutdown"}`。
  ///
  /// 初版硬件按键是单脉冲，只能开机不能在机上关机，因此关机只从 App
  /// 发起。设备先回包再进入深度睡眠；若回包没等到，按“设备可能已
  /// 关机”抛异常，不擅自报成功。
  Future<void> shutdown({Duration timeout = const Duration(seconds: 5)}) async {
    final reply = await _channel.request(const {
      'cmd': 'shutdown',
    }, timeout: timeout);
    if (reply == null) {
      throw FirmwareUpdateException('关机指令未确认：设备可能已关机或蓝牙已断开');
    }
    if (reply['ok'] == false || reply['ok'] == 0) {
      throw FirmwareUpdateException('设备拒绝关机：${reply['error'] ?? '未知原因'}');
    }
  }

  /// 下载固件到 [directory]，边写边算摘要并校验。
  Future<File> download(
    FirmwareRelease release, {
    required Directory directory,
    void Function(FirmwareProgress)? onProgress,
  }) async {
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final target = File('${directory.path}/firmware-${release.version}.bin');
    final partial = File('${target.path}.part');
    final request = await _client.getUrl(Uri.parse(release.url));
    request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw FirmwareUpdateException('固件下载失败：HTTP ${response.statusCode}');
    }
    final total = response.contentLength > 0
        ? response.contentLength
        : release.size;
    final sink = partial.openWrite();
    final digest = Sha256();
    var received = 0;
    try {
      await for (final chunk in response) {
        sink.add(chunk);
        digest.add(chunk);
        received += chunk.length;
        onProgress?.call(FirmwareProgress(received, total));
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    final actual = digest.hexDigest();
    if (actual != release.sha256) {
      try {
        await partial.delete();
      } catch (e, st) { CrashLog.ignore(e, st); }
      throw FirmwareUpdateException('固件校验失败：摘要不匹配');
    }
    if (await target.exists()) {
      await target.delete();
    }
    await partial.rename(target.path);
    return target;
  }

  /// 设备回包里的错误文案：新固件用 msg，老固件/HTTP 分支可能用 error。
  String? _otaReplyError(Map<String, dynamic>? reply) {
    if (reply == null) return null;
    for (final key in const ['msg', 'error', 'reason']) {
      final value = reply[key]?.toString().trim();
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  bool _isOtaBusy(String? reason) =>
      reason != null && reason.toLowerCase().contains('busy');

  /// 主动结束设备侧残留的 OTA 会话。失败不抛异常：设备可能是不支持
  /// 该命令的更老版本，或此刻恰好断开；真正的失败由 ota-begin 报出来。
  Future<void> _abortOta({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    try {
      await _channel.request(const {'cmd': 'ota-abort'}, timeout: timeout);
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  /// 把固件经 BLE 上传：先清残留会话 + ota-begin，再逐块写二进制帧，最后 ota-end。
  ///
  /// 每块 180 字节（即使 MTU 只有 23 也能走 GATT 长写），写完等待
  /// 设备校验摘要、切换启动分区并回包，随后设备自动重启。
  Future<void> upload(
    File file, {
    required String sha256,
    void Function(FirmwareProgress)? onProgress,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final digest = normalizeSha256(sha256);
    if (digest == null) {
      throw ArgumentError.value(sha256, 'sha256', '不是合法的 SHA-256');
    }
    final length = await file.length();
    if (length <= 0) {
      throw FirmwareUpdateException('固件文件为空');
    }

    // 现场 0.7.18 没有 OTA 空闲超时：上一次上传中断后忙标志会一直留着，
    // 重连再升只会得到 busy，必须断电重启。先发一次 abort 清掉残留会话，
    // 老固件不认识这条命令也只会回 unknown，不影响后续 begin。
    await _abortOta();

    Map<String, dynamic>? begin = await _channel.request({
      'cmd': 'ota-begin',
      'size': length,
      'sha256': digest,
    }, timeout: timeout);
    var beginReason = _otaReplyError(begin);
    // abort 之后仍报 busy，再清一次并重试一次，避免偶发的命令乱序。
    if (_isOtaBusy(beginReason)) {
      await _abortOta();
      begin = await _channel.request({
        'cmd': 'ota-begin',
        'size': length,
        'sha256': digest,
      }, timeout: timeout);
      beginReason = _otaReplyError(begin);
    }
    if (begin == null) {
      throw FirmwareUpdateException('设备未响应升级请求（请确认蓝牙已连接）');
    }
    if (begin['ok'] != true && begin['ok'] != 1) {
      final reason = beginReason ?? '未知原因';
      final hint = _isOtaBusy(reason) ? '$reason（请给设备断电重启后重试）' : reason;
      throw FirmwareUpdateException('设备拒绝升级：$hint');
    }

    const chunkSize = 180;
    var sent = 0;
    final reader = await file.open();
    Object? failure;
    try {
      while (sent < length) {
        final chunk = await reader.read(chunkSize);
        if (chunk.isEmpty) break;
        await _channel.writeRaw([0x01, ...chunk]);
        sent += chunk.length;
        onProgress?.call(FirmwareProgress(sent, length));
        // 原生 writeBleCharacteristic 现在等 onCharacteristicWrite 回执才返回，
        // 这里只留极短让出事件循环的时间，不再靠固定延时猜 GATT 队列排空。
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
    } catch (e) {
      failure = e;
    } finally {
      await reader.close();
    }

    // 中途断开 / 写入失败时必须告诉设备中止：固件在 ota-begin 后一直处于
    // busy，不 abort 的话重连后再次升级会被 “设备拒绝升级：busy” 卡住，
    // 只能给设备断电重启。abort 本身失败不再覆盖原始异常。
    if (failure != null) {
      try {
        await _channel.request(const {'cmd': 'ota-abort'},
            timeout: const Duration(seconds: 3));
      } catch (e, st) { CrashLog.ignore(e, st); }
      if (failure is FirmwareUpdateException) throw failure;
      throw FirmwareUpdateException('固件上传中断：$failure');
    }

    if (sent != length) {
      await _channel.request(const {'cmd': 'ota-abort'});
      throw FirmwareUpdateException('固件上传中断：已发送 $sent / $length 字节');
    }

    final end = await _channel.request(const {
      'cmd': 'ota-end',
    }, timeout: const Duration(seconds: 40));
    if (end == null) {
      throw FirmwareUpdateException('等待设备校验超时（设备可能已重启）');
    }
    if (end['ok'] != true && end['ok'] != 1) {
      throw FirmwareUpdateException(
        '设备校验失败：${_otaReplyError(end) ?? '未知原因'}',
      );
    }
  }

  /// 升级后轮询设备，等待其以新版本重新上线。
  Future<FirmwareDeviceInfo?> waitForFirmware(
    String expectedVersion, {
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final info = await probeDevice();
      if (info != null && info.version == expectedVersion) return info;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return null;
  }

  Future<String> _getString(String url, {required Duration timeout}) async {
    final request = await _client.getUrl(Uri.parse(url)).timeout(timeout);
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    final response = await request.close().timeout(timeout);
    if (response.statusCode != HttpStatus.ok) {
      throw FirmwareUpdateException('HTTP ${response.statusCode}');
    }
    return response.transform(utf8.decoder).join().timeout(timeout);
  }

  void close() => _client.close(force: true);
}

class FirmwareUpdateException implements Exception {
  FirmwareUpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}
