/// BleDIY 协议 GPS 的纯 Dart 逻辑：NMEA 语句解析与合并。
///
import 'dart:convert';

import 'sensor_fusion.dart';

/// BleDIY 类设备走 BLE 串口（Nordic UART 风格），订阅后把字节流按行
/// 交给 [BleDiyGpsFeed] 即可；字节从哪来、特征订阅怎么做，见回执里的
/// 原生方法规格表（现有 MainActivity.kt 没有 UART 订阅能力）。
///
/// UUID 说明（须如实标注）：
/// - 下面三个 UUID 是标准的 Nordic UART Service（NUS）值，是“Nordic
///   UART 风格串口”的默认值，不是 BleDIY 官方公布的专属
///   UUID。本文件未找到 BleDIY 专属 UUID 的公开文档，
///   因此实际设备若广播了别的服务 UUID，调用方必须以设备实际广播
///   为准（可用 device_center.dart 的通用 BLE 表单登记），不得硬说
///   NUS 就是 BleDIY 的官方值。
/// - 解析本身与传输无关：只要拿到的是 NMEA 文本行，下面逻辑就适用。
const String nordicUartServiceUuid = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
const String nordicUartRxUuid = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
const String nordicUartTxUuid = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';

/// 外部 GPS 输出的统一结构。速度单位统一为米/秒，方向为真北度数。
class ExternalGpsFix {
  const ExternalGpsFix({
    required this.lat,
    required this.lon,
    this.speedMps,
    this.bearingDeg,
    this.satellites,
    this.hdop,
    this.pdop,
    this.vdop,
    this.timestampUtc,
    this.hz,
    this.altitudeM,
    this.fixQuality,
    this.fixMode,
    this.usedSatellites,
    this.deviceTsUs,
    this.sampleTimeMs,
    this.snrAvg,
    this.ubxHAccMm,
    this.ubxVAccMm,
  });

  final double lat;
  final double lon;
  final double? speedMps;
  final double? bearingDeg;
  final int? satellites;

  /// GGA 定位质量：1=GPS、2=DGPS、4=RTK 固定、5=RTK 浮动、6=估算；
  /// null = 本次定位无 GGA 质量（如仅 RMC 定位且此前无 GGA）。
  final int? fixQuality;

  /// GSA 定位模式：2=2D、3=3D；1=无定位时不由 GSA 单独造点，
  /// 只记模式供下一次位置合并；null = 尚未收到 GSA。
  final int? fixMode;

  /// GSA 参与解算卫星数（12 个 PRN 槽位里非空个数）；null = 未收到 GSA。
  final int? usedSatellites;

  /// 设备统一时基（固件开机后的微秒数）。自研硬件在每一帧 NDJSON 里
  /// 都带该字段，供 App 做多传感器时间对齐与 GPS 延时补偿；
  /// NMEA/手机定位没有该字段时为 null（不得用本地时间伪造）。
  final int? deviceTsUs;

  /// 该定位样本对应的 UTC 毫秒（GNSS 时间基准）。
  /// - NMEA 有 GGA/RMC UTC 时直接用定位时间；
  /// - 有 deviceTsUs 时用“UTC − 设备时基”的偏移换算到每个样本，
  ///   而不是统一用收包墙钟，避免 BLE 排队抖动造成时间轴漂移；
  /// - 两者都没有时才回落到“收包时间 − 估计链路延时”。
  /// 调用方写轨迹/起止时间必须优先用它，不要再用 DateTime.now()。
  final int? sampleTimeMs;

  /// GGA 第 9 字段海拔（平均海平面以上，米）。null = 本次定位
  /// 无海拔（如仅 RMC 定位），调用方必须按“无海拔”处理，绝不
  /// 把它当 0 米画进剖面图。v0.1.7 前解析器丢弃了该字段，是
  /// 外接路无海拔的根因。
  final double? altitudeM;

  /// 水平精度因子（HDOP，无量纲）。
  final double? hdop;

  /// GSA 位置精度因子（PDOP，无量纲）：含海拔方向的综合精度。
  final double? pdop;

  /// GSA 垂直精度因子（VDOP，无量纲）：用于估算 vAcc。
  final double? vdop;

  /// GSV 平均信噪比（dB-Hz）：可见卫星 SNR 的算术平均，null = 未收到 GSV。
  final double? snrAvg;

  /// UBX-NAV-PVT 水平精度真值（毫米）：U-blox 芯片直接给出，远比
  /// HDOP × 2.5 估算准确。null = 设备未走 UBX 协议或尚未收到。
  final int? ubxHAccMm;

  /// UBX-NAV-PVT 垂直精度真值（毫米）。
  final int? ubxVAccMm;

  /// 水平精度米：UBX 真值优先，HDOP × 2.5 兜底，都没有返回 null。
  /// 民用 GPS HDOP × 2.5 是经验近似值；U-blox 实测更接近 × 2.0。
  double? get hAcc {
    final u = ubxHAccMm;
    if (u != null && u > 0) return u / 1000.0;
    final h = hdop;
    if (h == null) return null;
    // HDOP 无效占位值（99.9、99.99 等）视为无精度，不换算。
    if (h >= 99.0 || h <= 0) return null;
    return h * 2.5;
  }

  /// 垂直精度米：UBX 真值优先，VDOP × 2.5 兜底，都没有返回 null。
  double? get vAcc {
    final u = ubxVAccMm;
    if (u != null && u > 0) return u / 1000.0;
    final v = vdop;
    if (v == null) return null;
    if (v >= 99.0 || v <= 0) return null;
    return v * 2.5;
  }

  /// RMC 提供的 UTC 时间（无日期/时间字段的语句则为 null）。
  final DateTime? timestampUtc;

  /// 最近 1 秒内被接受的定位点数（近似输出频率，非设备标称频率）。
  final double? hz;

  /// 固定标记，供调用方与手机 GPS 区分，绝不混标。
  String get source => 'external';

  Map<String, dynamic> toMap() => <String, dynamic>{
    'lat': lat,
    'lon': lon,
    'speed': speedMps,
    'bearing': bearingDeg,
    'satellites': satellites,
    'hdop': hdop,
    'altitudeM': altitudeM,
    'hAcc': hAcc,
    'timestampUtc': timestampUtc?.toIso8601String(),
    'hz': hz,
    'fixQuality': fixQuality,
    'fixMode': fixMode,
    'usedSatellites': usedSatellites,
    'deviceTsUs': deviceTsUs,
    'sampleTimeMs': sampleTimeMs,
    'source': source,
  };
}

/// GGA 语句解析结果（位置 + 卫星数 + HDOP + 海拔）。
class GgaData {
  const GgaData({
    required this.lat,
    required this.lon,
    required this.fixQuality,
    this.satellites,
    this.hdop,
    this.altitudeM,
    this.timestampUtc,
    this.subSecond = false,
  });
  final double lat;
  final double lon;
  final int fixQuality;
  final int? satellites;
  final double? hdop;
  final double? altitudeM;

  /// GGA 第 1 字段 UTC 时刻（hhmmss.sss）结合最近 RMC 日期得到；
  /// 无日期参考时按当天 UTC 日期拼装。用于统一 GNSS 时间基准。
  final DateTime? timestampUtc;

  /// UTC 时刻是否带亚秒位。只有带亚秒位时才能直接当采样时标；
  /// 整秒时间只能做时间基准锚点，采样时刻仍要用“收包时间−延时”。
  final bool subSecond;
}

/// RMC 语句解析结果（位置 + 速度 + 方向 + 时间）。
class RmcData {
  const RmcData({
    required this.lat,
    required this.lon,
    this.speedMps,
    this.bearingDeg,
    this.timestampUtc,
    this.subSecond = false,
  });
  final double lat;
  final double lon;
  final double? speedMps;
  final double? bearingDeg;
  final DateTime? timestampUtc;
  final bool subSecond;
}

/// VTG 语句解析结果（速度 + 方向，无位置，单独出现时绝不造点）。
class VtgData {
  const VtgData({this.speedMps, this.bearingDeg});
  final double? speedMps;
  final double? bearingDeg;
}

const double _knotsToMps = 0.514444;

/// 校验 NMEA 校验和：`$...*HH` 中 `*` 前所有字符的异或等于 HH。
/// 无 `*` 校验段的语句不因此丢弃（部分 DIY 固件会省略），但仍须通过
/// 后续的字段、定位有效性检查；校验段存在且不符时一律丢弃。
bool verifyNmeaChecksum(String line) {
  final star = line.indexOf('*');
  if (star < 0) return true;
  if (star + 3 != line.length && star + 3 < line.length) {
    // 允许行尾空白，但校验段必须是 2 位十六进制。
    final tail = line.substring(star + 1).trim();
    if (tail.length != 2) return false;
    return _checksumMatches(line, star, tail);
  }
  if (line.length - star - 1 != 2) return false;
  return _checksumMatches(line, star, line.substring(star + 1));
}

bool _checksumMatches(String line, int star, String hex) {
  var sum = 0;
  for (var i = 1; i < star; i++) {
    sum ^= line.codeUnitAt(i);
  }
  final expected = int.tryParse(hex, radix: 16);
  return expected != null && sum == expected;
}

List<String> _fields(String line) {
  final star = line.indexOf('*');
  final body = star >= 0 ? line.substring(0, star) : line;
  return body.split(',');
}

double? _parseCoord(String raw, String hemi, bool isLat) {
  final v = double.tryParse(raw);
  if (v == null || v < 0) return null;
  final deg = (v / 100).floorToDouble();
  final min = v - deg * 100;
  if (min >= 60) return null;
  var out = deg + min / 60;
  if (hemi == 'S' || hemi == 'W') out = -out;
  if (isLat && (out < -90 || out > 90)) return null;
  if (!isLat && (out < -180 || out > 180)) return null;
  return out;
}

/// 两点是否近似同一位置（约 3 米内），用于 GGA/RMC 同周期去重。
bool _samePosition(double lat1, double lon1, double lat2, double lon2) {
  return (lat1 - lat2).abs() < 3.0e-5 && (lon1 - lon2).abs() < 3.0e-5;
}

double? _normalizeBearing(double? v) {
  if (v == null || v.isNaN) return null;
  var b = v % 360;
  if (b < 0) b += 360;
  return b;
}

bool _hasSubSecondFraction(String time) {
  final dot = time.indexOf('.');
  if (dot < 0) return false;
  for (var i = dot + 1; i < time.length; i++) {
    final c = time.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) break;
    if (c != 0x30) return true; // 任意非零小数位即视为有效亚秒
  }
  return false;
}

/// 由 NMEA 的 `hhmmss(.sss)` 与 `ddmmyy` 组装 UTC 时间；非法返回 null。
DateTime? _nmeaUtc(String time, String date) {
  if (time.length < 6) return null;
  final hh = int.tryParse(time.substring(0, 2));
  final mm = int.tryParse(time.substring(2, 4));
  final ss = int.tryParse(time.substring(4, 6));
  if (hh == null || mm == null || ss == null) return null;
  if (hh > 23 || mm > 59 || ss > 60) return null;
  var ms = 0;
  if (time.length > 7 && time[6] == '.') {
    final frac = time.substring(7);
    final digits = frac.length > 3 ? frac.substring(0, 3) : frac;
    ms = int.tryParse(digits.padRight(3, '0')) ?? 0;
  }
  if (date.length == 6) {
    final dd = int.tryParse(date.substring(0, 2));
    final mo = int.tryParse(date.substring(2, 4));
    final yy = int.tryParse(date.substring(4, 6));
    if (dd != null && mo != null && yy != null) {
      // NMEA 两位年份：80–99 → 19xx，00–79 → 20xx。
      final year = yy >= 80 ? 1900 + yy : 2000 + yy;
      try {
        return DateTime.utc(year, mo, dd, hh, mm, ss, ms);
      } catch (_) {
        return null;
      }
    }
  }
  // 没有 RMC 日期时用当天 UTC 日期兜底（跨零点误差 ≤1 天，只影响显示，
  // 不参与速度/距离计算）；不得省略时间戳。
  final now = DateTime.now().toUtc();
  return DateTime.utc(now.year, now.month, now.day, hh, mm, ss, ms);
}

/// 解析 GGA：定位质量 0（无效定位）返回 null；经纬度非法返回 null。
/// [dateHint] 通常来自同周期的 RMC 日期，用于给 GGA 的 UTC 时刻补日期。
GgaData? parseGga(String line, {DateTime? dateHint}) {
  if (!line.startsWith(r'$') || !line.contains('GGA')) return null;
  if (!verifyNmeaChecksum(line)) return null;
  final f = _fields(line);
  if (f.length < 9) return null;
  final fix = int.tryParse(f[6]);
  if (fix == null || fix == 0) return null;
  final lat = _parseCoord(f[2], f[3], true);
  final lon = _parseCoord(f[4], f[5], false);
  if (lat == null || lon == null) return null;
  String date = '';
  if (dateHint != null) {
    final u = dateHint.toUtc();
    date = '${u.day.toString().padLeft(2, '0')}'
        '${u.month.toString().padLeft(2, '0')}'
        '${(u.year % 100).toString().padLeft(2, '0')}';
  }
  // GGA 字段 1 是 UTC 时刻（hhmmss.sss），字段 2..6 是经纬度。
  final timestampUtc = _nmeaUtc(f[1], date);
  return GgaData(
    lat: lat,
    lon: lon,
    fixQuality: fix,
    satellites: int.tryParse(f[7]),
    hdop: double.tryParse(f[8]),
    // GGA 字段 9 为海拔（米，平均海平面以上），字段 10 为单位 M；
    // 字段不足或解析失败时为 null（无海拔），不得补 0。
    altitudeM: f.length > 9 ? double.tryParse(f[9]) : null,
    timestampUtc: timestampUtc,
    subSecond: _hasSubSecondFraction(f[1]),
  );
}

/// 解析 RMC：状态不是 A（有效）返回 null；经纬度非法返回 null。
RmcData? parseRmc(String line) {
  if (!line.startsWith(r'$') || !line.contains('RMC')) return null;
  if (!verifyNmeaChecksum(line)) return null;
  final f = _fields(line);
  if (f.length < 10) return null;
  if (f[2] != 'A') return null;
  final lat = _parseCoord(f[3], f[4], true);
  final lon = _parseCoord(f[5], f[6], false);
  if (lat == null || lon == null) return null;
  final knots = double.tryParse(f[7]);
  final course = double.tryParse(f[8]);
  final ts = _nmeaUtc(f[1], f[9]);
  return RmcData(
    lat: lat,
    lon: lon,
    speedMps: knots == null ? null : knots * _knotsToMps,
    bearingDeg: _normalizeBearing(course),
    timestampUtc: ts,
    subSecond: _hasSubSecondFraction(f[1]),
  );
}

/// 解析 VTG：优先真北方向，其次磁北方向；优先 km/h 速度，其次节。
/// 速度、方向都解析不出时返回 null（调用方不得用它造点）。
VtgData? parseVtg(String line) {
  if (!line.startsWith(r'$') || !line.contains('VTG')) return null;
  if (!verifyNmeaChecksum(line)) return null;
  final f = _fields(line);
  if (f.length < 8) return null;
  final courseTrue = double.tryParse(f[1]);
  final courseMag = double.tryParse(f[3]);
  final kmh = double.tryParse(f[7]);
  final knots = double.tryParse(f[5]);
  final speed = kmh != null
      ? kmh / 3.6
      : (knots == null ? null : knots * _knotsToMps);
  final bearing = _normalizeBearing(courseTrue ?? courseMag);
  if (speed == null && bearing == null) return null;
  return VtgData(speedMps: speed, bearingDeg: bearing);
}

/// GSA 解析结果：定位模式与参与解算卫星数；GSA 本身无位置，
/// 只给下一次位置合并补充模式 / 星数 / HDOP（GGA 的 HDOP 优先）。
class GsaData {
  const GsaData({
    required this.fixType,
    required this.usedSatellites,
    this.pdop,
    this.hdop,
    this.vdop,
  });

  /// 1=无定位、2=2D、3=3D（其它值一律视为非法）。
  final int fixType;
  final int usedSatellites;
  final double? pdop;
  final double? hdop;
  final double? vdop;
}

/// 解析 GSA（$--GSA,a,m,prn×12,pdop,hdop,vdop*hh）。
///
/// 字段 ≥15 才解析（否则是残缺句，返回 null 供调用方丢弃计数）；
/// 校验段语义与其它语句一致：无校验段不丢弃，有校验段不符丢弃；
/// VDOP 缺失（17 字段）容忍为 null；fixType 不在 1/2/3 视为非法。
GsaData? parseGsa(String line) {
  final raw = line.trim();
  if (!raw.startsWith(r'$') || !raw.contains('GSA')) return null;
  if (!verifyNmeaChecksum(raw)) return null;
  final body = raw.substring(
    1,
    raw.contains('*') ? raw.indexOf('*') : raw.length,
  );
  final f = body.split(',');
  if (f.length < 15) return null;
  final fixType = int.tryParse(f[2]);
  if (fixType == null || fixType < 1 || fixType > 3) return null;
  var used = 0;
  for (var i = 3; i <= 14; i++) {
    if (f[i].trim().isNotEmpty) used++;
  }
  return GsaData(
    fixType: fixType,
    usedSatellites: used,
    pdop: f.length > 15 ? double.tryParse(f[15]) : null,
    hdop: f.length > 16 ? double.tryParse(f[16]) : null,
    vdop: f.length > 17 ? double.tryParse(f[17]) : null,
  );
}

/// 解析 GSV 拿每条卫星的 SNR（dB-Hz）。
/// 格式：$--GSV,totalMsg,msgNum,totalSv,[prn,elev,azim,snr]×N*hh
/// 每颗卫星占 4 字段，最后一组可能不足 4 字段（容错跳过）。
/// 返回本句所有有效 SNR 值列表；无 SNR（未跟踪）的卫星跳过。
List<double> parseGsvSnrs(String line) {
  final raw = line.trim();
  if (!raw.startsWith(r'$') || !raw.contains('GSV')) return const [];
  if (!verifyNmeaChecksum(raw)) return const [];
  final body = raw.substring(
    1,
    raw.contains('*') ? raw.indexOf('*') : raw.length,
  );
  final f = body.split(',');
  if (f.length < 4) return const [];
  final out = <double>[];
  // 从索引 4 开始每 4 字段一颗星：prn,elev,azim,snr。
  for (var i = 4; i + 3 < f.length; i += 4) {
    final snr = double.tryParse(f[i + 3]);
    if (snr != null && snr > 0) out.add(snr);
  }
  return out;
}

/// UBX-NAV-PVT 帧（class=0x01 id=0x07）的水平/垂直精度字段偏移。
/// 协议：U-blox M8/M9/M10 共用，payload 92 字节，
/// hAcc 在 offset 40（u4 mm），vAcc 在 offset 44（u4 mm）。
/// 帧结构：0xB5 0x62 | class id | len(u2 LE) | payload | ckA ckB。
class UbxNavPvt {
  const UbxNavPvt({required this.hAccMm, required this.vAccMm});
  final int hAccMm;
  final int vAccMm;
}

/// 从字节流里扫描一帧 UBX-NAV-PVT。返回 null = 没找到完整帧。
/// 输入是 BLE 串口收到的原始字节（可能跨多帧、混入 NMEA 文本）。
UbxNavPvt? scanUbxNavPvt(List<int> bytes) {
  for (var i = 0; i + 8 < bytes.length; i++) {
    if (bytes[i] != 0xB5 || bytes[i + 1] != 0x62) continue;
    if (bytes[i + 2] != 0x01 || bytes[i + 3] != 0x07) continue;
    final len = bytes[i + 4] | (bytes[i + 5] << 8);
    // NAV-PVT 标准 payload 92 字节；宽容 >=44 以兼容旧版固件。
    if (len < 48) continue;
    final total = 6 + len + 2;
    if (i + total > bytes.length) return null; // 帧不完整
    // 校验和：class+id+len+payload。
    var ckA = 0, ckB = 0;
    for (var j = i + 2; j < i + 6 + len; j++) {
      ckA = (ckA + bytes[j]) & 0xFF;
      ckB = (ckB + ckA) & 0xFF;
    }
    if (ckA != bytes[i + 6 + len] || ckB != bytes[i + 7 + len]) continue;
    // 拿 hAcc (offset 40) / vAcc (offset 44)，u4 小端，单位 mm。
    final p = i + 6;
    int u4(int off) =>
        bytes[p + off] |
        (bytes[p + off + 1] << 8) |
        (bytes[p + off + 2] << 16) |
        (bytes[p + off + 3] << 24);
    return UbxNavPvt(hAccMm: u4(40), vAccMm: u4(44));
  }
  return null;
}

/// NMEA 行流合并器：GGA/RMC 给位置，RMC/VTG 给速度与方向，
/// GSA 只给定位模式 / 参与解算星数 / HDOP 兜底（不单独成点、
/// 不刷新定位时间戳、不计入 accepted）。
/// VTG 先于任何位置到达时只暂存速度/方向，等第一个有效位置到达后再合并，
/// 绝不凭速度语句单独输出一个点。
class BleDiyGpsFeed {
  /// 断线/超时判定默认窗口：超过该时长无新定位即视为外部源失效。
  static const Duration defaultStaleTimeout = Duration(seconds: 5);

  ExternalGpsFix? _latest;
  // 最近一次速度/航向：GGA 本身不含速度，用同周期 RMC/VTG 的值合并；
  // 不清零，避免每个周期 GGA 瞬间把速度读成缺失。
  double? _lastKnownSpeedMps;
  double? _lastKnownBearingDeg;
  DateTime? _lastFixAt;
  // 最近一次成功输出（用于 main 判断是否产生新轨迹点，避免逐句重复注入）。
  ExternalGpsFix? _lastEmitted;
  DateTime? _lastEmitAt;
  bool _lastEmitWasGga = false;
  // GNSS 时间基准：GGA/RMC UTC 只做锚点；设备 ts 用锚点换算，
  // 无亚秒 UTC 时用“收包时间 − 估计链路延时”得到采样时刻。
  DateTime? _lastRmcDate;
  int? _lastUtcMs;
  int? _deviceEpochOffsetMs;
  final List<int> _latencySamplesMs = [];
  int _fallbackLatencyMs = 120;
  int? _lastFixQuality;
  int? _lastFixMode;
  int? _lastUsedSats;
  double? _lastGsaHdop;
  double? _lastGsaPdop;
  double? _lastGsaVdop;
  double? _lastGsvSnrAvg;
  // v1.8.5 test22：UBX-NAV-PVT 二进制帧解析出的精度真值（mm）。
  int? _lastUbxHAccMm;
  int? _lastUbxVAccMm;
  final List<int> _ubxWindow = [];
  final List<DateTime> _acceptedAt = [];
  // GGA 计次点：Hz 以定位周期计（GGA 每周期一句话）；从未收到 GGA
  // 的设备（如只发 RMC）以 RMC 计次，避免读数恒为 0。
  final List<DateTime> _ggaAt = [];
  final StringBuffer _buffer = StringBuffer();

  int droppedCount = 0;
  int acceptedCount = 0;

  /// 是否已确认对端使用 DriveTrack 私有 NDJSON 协议（见 [feedLine]）。
  bool _driveTrackJsonMode = false;

  /// 多传感器融合：IMU/气压计帧与 GPS 共用固件 esp_timer 时基。
  final SensorFusion fusion = SensorFusion();

  /// 自研硬件 IMU 帧回调：录制器据此在硬件连接期间接管手机传感器。
  void Function(ImuSample sample)? onImu;

  /// 非定位类私有协议帧（info/status/laps/ota 等）原样回调给设备链路。
  /// gps / imu / baro 等高频帧也会经过这里，由接收方按是否含 `id` 过滤。
  void Function(String line)? onJsonLine;

  ExternalGpsFix? get latest => _latest;

  /// 最近一次真正产生新定位点的 fix；VTG/GSA 等补充句不会刷新它。
  ExternalGpsFix? get lastEmitted => _lastEmitted;
  DateTime? get lastFixAt => _lastFixAt;

  /// 记录 UTC 锚点并估计“收包 − 定位时刻”的链路延时。
  void _anchorUtc(DateTime? utc, DateTime at) {
    if (utc == null) return;
    _lastRmcDate = utc;
    _lastUtcMs = utc.millisecondsSinceEpoch;
    final atMs = at.millisecondsSinceEpoch;
    final raw = atMs - _lastUtcMs!;
    if (raw >= 0 && raw <= 1500) {
      _latencySamplesMs.add(raw);
      _latencySamplesMs.removeWhere((v) => v > 3000);
      if (_latencySamplesMs.length > 50) _latencySamplesMs.removeAt(0);
    }
  }

  int _estimatedLatencyMs() {
    if (_latencySamplesMs.isEmpty) return _fallbackLatencyMs;
    // 整秒 UTC 会让 raw 偏大，取窗口最小值逼近真实链路延时。
    var min = _latencySamplesMs.first;
    for (final v in _latencySamplesMs) {
      if (v < min) min = v;
    }
    return min.clamp(20, 800);
  }

  /// 计算该样本的 UTC 毫秒时标（GNSS 时间基准）。
  int _sampleTimeMs({
    DateTime? utc,
    bool subSecond = false,
    int? utcMs,
    int? deviceTsUs,
    required DateTime at,
  }) {
    // 固件 0.7.17+ 的 gps 帧直接带逐样本 UTC（RMC 日期 + 秒内毫秒）。
    // 这是最可靠的时标：不受 BLE 排队和收包墙钟影响，同时顺手更新
    // 设备时基偏移，供没有 utc 字段的旧固件继续换算。
    if (utcMs != null && utcMs > 1000000000000) {
      _lastUtcMs = utcMs;
      if (deviceTsUs != null) {
        final candidate = utcMs - deviceTsUs ~/ 1000;
        final prev = _deviceEpochOffsetMs;
        _deviceEpochOffsetMs = prev == null
            ? candidate
            : (prev * 0.9 + candidate * 0.1).round();
      }
      return utcMs;
    }
    if (deviceTsUs != null) {
      // 用最近的 UTC 锚点把设备开机时基映射成 UTC；之后每个样本
      // 都用设备 ts 换算，不再受 BLE 排队抖动影响。
      final anchor = _lastUtcMs;
      if (anchor != null &&
          (at.millisecondsSinceEpoch - anchor).abs() <= 1500) {
        final candidate = anchor - deviceTsUs ~/ 1000;
        final prev = _deviceEpochOffsetMs;
        _deviceEpochOffsetMs = prev == null
            ? candidate
            : (prev * 0.9 + candidate * 0.1).round();
      }
      final offset = _deviceEpochOffsetMs;
      if (offset != null) return deviceTsUs ~/ 1000 + offset;
      return at.millisecondsSinceEpoch - _estimatedLatencyMs();
    }
    if (utc != null && subSecond) {
      // 带亚秒的 GNSS UTC 就是采样时刻，不需要再减延时。
      return utc.millisecondsSinceEpoch;
    }
    // 整秒 UTC 只能做锚点；25Hz 采样必须用收包时间补足亚秒。
    return at.millisecondsSinceEpoch - _estimatedLatencyMs();
  }

  void _pruneHz(DateTime at) {
    _acceptedAt.removeWhere((t) => at.difference(t).inMilliseconds > 1000);
    _ggaAt.removeWhere((t) => at.difference(t).inMilliseconds > 1000);
  }

  /// 最近 1 秒内定位周期数（近似 Hz）：GGA 每周期一句话，以 GGA 计；
  /// 无 GGA 时以 RMC 计；VTG 不计次——同一周期 GGA+RMC+VTG 三句
  /// 都 emit 时，不得把 25Hz 读成 50/75Hz。显示层只做取整，不封顶、
  /// 不截断，25Hz 可直接显示。
  double get hz {
    _pruneHz(DateTime.now());
    return _acceptedAt.length.toDouble();
  }

  /// 最新定位的卫星数：GGA 卫星数优先，GSA 参与解算数兜底；
  /// 两者皆无时 null（调用方显示“—”，不得补 0）。
  int? get satelliteCount =>
      _latest?.satellites ?? _latest?.usedSatellites ?? _lastUsedSats;

  /// 是否应回落手机 GPS：从未拿到有效位置，或超过超时无新定位。
  /// 回落逻辑（调用方责任，见下方说明）：
  /// 1. 一旦本方法为 true，调用方应立即切回手机 GPS 轨迹源，并把
  ///    之后轨迹点的 source 标记为 'phone'，不得继续贴 'external'；
  /// 2. 外部源恢复后（[latest] 更新且未超时），调用方可切回，但
  ///    切换点要在轨迹里留档（避免一段轨迹混用两种精度还看不出来）；
  /// 3. 断线（BLE disconnected 事件）时调用方应立即调用 [reset]，
  ///    不要等超时窗口耗尽。
  bool shouldFallbackToPhoneGps({
    Duration timeout = defaultStaleTimeout,
    DateTime? now,
  }) {
    final at = _lastFixAt;
    if (at == null) return true;
    return (now ?? DateTime.now()).difference(at) > timeout;
  }

  bool isStale({Duration timeout = defaultStaleTimeout, DateTime? now}) =>
      shouldFallbackToPhoneGps(timeout: timeout, now: now);

  /// 喂入一段原始字节（BLE 通知常按 20 字节分片），按行切分后逐行处理。
  /// v1.8.5 test22：先扫描字节流里的 UBX-NAV-PVT 帧拿 hAcc/vAcc 真值，
  /// 再按文本行处理 NMEA。UBX 是二进制协议，混在 NMEA 字节流里。
  void feedBytes(List<int> bytes) {
    // UBX 扫描：维护一个滑动窗口，找到完整 NAV-PVT 帧就更新缓存。
    _ubxWindow.addAll(bytes);
    // 窗口上限 4KB，防止内存膨胀；只留末尾即可（帧 ≤ 100 字节）。
    if (_ubxWindow.length > 4096) {
      _ubxWindow.removeRange(0, _ubxWindow.length - 4096);
    }
    final ubx = scanUbxNavPvt(_ubxWindow);
    if (ubx != null) {
      _lastUbxHAccMm = ubx.hAccMm;
      _lastUbxVAccMm = ubx.vAccMm;
    }
    final text = String.fromCharCodes(bytes);
    _buffer.write(text);
    final all = _buffer.toString();
    final parts = all.split('\n');
    _buffer.clear();
    // 最后一部分可能是不完整的行，留到下次补齐。
    _buffer.write(parts.removeLast());
    for (final line in parts) {
      feedLine(line);
    }
  }

  /// 喂入一行 NMEA 语句。返回合并后的最新定位；解析失败返回 null
  /// 并计入 [droppedCount]，绝不输出造假点。空行不计数。
  ExternalGpsFix? feedLine(String rawLine, {DateTime? now}) {
    final line = rawLine.trim();
    if (line.isEmpty) return _latest;
    final at = now ?? DateTime.now();
    _pruneHz(at);
    // 自研硬件 DriveTrack 走 NDJSON 私有协议（NUS 上逐行发 {"t":"gps",...}），
    // 与下方 NMEA 解析并行；设备只会用其中一种，互不冲突。
    if (line.startsWith('{')) {
      onJsonLine?.call(line);
      return _feedDriveTrackJson(line, at);
    }
    // 自研硬件同时透传 NMEA（兼容通用工具）与 NDJSON（本 App 使用）。
    // 一旦收到私有协议帧就只认 NDJSON：否则每周期 GGA+JSON 各 emit 一次，
    // 20 Hz 会显示成 40 Hz，还会让轨迹点与存储量翻倍。
    if (_driveTrackJsonMode) {
      // 私有协议模式下不再从 NMEA 出点，但仍吸收 GGA/RMC 的 UTC 与日期，
      // 用来给 NDJSON 的 ts 做 UTC 映射（否则设备时基只能退回墙钟）。
      if (line.contains('GGA')) {
        final gga = parseGga(line, dateHint: _lastRmcDate);
        if (gga != null) _anchorUtc(gga.timestampUtc, at);
      } else if (line.contains('RMC')) {
        final rmc = parseRmc(line);
        if (rmc != null) _anchorUtc(rmc.timestampUtc, at);
      }
      return _latest;
    }
    if (line.contains('GGA')) {
      // GGA 自带 UTC 时刻，用最近 RMC 日期补齐；GGA 本身无速度/航向，
      // 用同周期 RMC/VTG 的最近已知值合并，不再输出速度为空的点。
      final gga = parseGga(line, dateHint: _lastRmcDate);
      if (gga == null) {
        droppedCount++;
        return null;
      }
      _anchorUtc(gga.timestampUtc, at);
      _lastFixQuality = gga.fixQuality;
      return _emit(
        lat: gga.lat,
        lon: gga.lon,
        speedMps: _lastKnownSpeedMps,
        bearingDeg: _lastKnownBearingDeg,
        satellites: gga.satellites,
        hdop: gga.hdop ?? _lastGsaHdop,
        altitudeM: gga.altitudeM,
        timestampUtc: gga.timestampUtc,
        sampleTimeMs: _sampleTimeMs(
          utc: gga.timestampUtc,
          subSecond: gga.subSecond,
          at: at,
        ),
        at: at,
        isGga: true,
        countForHz: true,
      );
    }
    if (line.contains('RMC')) {
      final rmc = parseRmc(line);
      if (rmc == null) {
        droppedCount++;
        return null;
      }
      _anchorUtc(rmc.timestampUtc, at);
      _lastKnownSpeedMps = rmc.speedMps ?? _lastKnownSpeedMps;
      _lastKnownBearingDeg = rmc.bearingDeg ?? _lastKnownBearingDeg;
      // GGA 和 RMC 通常同一周期成对到达。GGA 已用最近速度出过点后，
      // 同一位置的 RMC 不再造第二个点（否则 25Hz 会翻倍成 50Hz）。
      if (_lastEmitWasGga &&
          _lastEmitAt != null &&
          at.difference(_lastEmitAt!).inMilliseconds.abs() < 300 &&
          _latest != null &&
          _samePosition(_latest!.lat, _latest!.lon, rmc.lat, rmc.lon)) {
        return null;
      }
      return _emit(
        lat: rmc.lat,
        lon: rmc.lon,
        speedMps: rmc.speedMps,
        bearingDeg: rmc.bearingDeg,
        satellites: _latest?.satellites,
        hdop: _latest?.hdop,
        // RMC 本身无海拔，沿用上一次 GGA 海拔；从未收到 GGA 时为 null。
        altitudeM: _latest?.altitudeM,
        timestampUtc: rmc.timestampUtc,
        sampleTimeMs: _sampleTimeMs(
          utc: rmc.timestampUtc,
          subSecond: rmc.subSecond,
          at: at,
        ),
        at: at,
        // 无 GGA 的设备以 RMC 计次；有 GGA 时 RMC 不重复计次。
        countForHz: _ggaAt.isEmpty,
      );
    }
    if (line.contains('VTG')) {
      final vtg = parseVtg(line);
      if (vtg == null) {
        droppedCount++;
        return null;
      }
      _lastKnownSpeedMps = vtg.speedMps ?? _lastKnownSpeedMps;
      _lastKnownBearingDeg = vtg.bearingDeg ?? _lastKnownBearingDeg;
      // VTG 只补速度/航向，不重复造点（位置由 GGA/RMC 负责）。
      // 下一周期 GGA/RMC 出点时会带上这里的速度。
      return null;
    }
    if (line.contains('GSA')) {
      final gsa = parseGsa(line);
      if (gsa == null) {
        droppedCount++;
        return null;
      }
      // GSA 无位置：只记模式 / 星数 / PDOP/HDOP/VDOP，不 emit、不刷新定位时间戳。
      _lastFixMode = gsa.fixType;
      _lastUsedSats = gsa.usedSatellites;
      _lastGsaHdop = gsa.hdop ?? _lastGsaHdop;
      _lastGsaPdop = gsa.pdop ?? _lastGsaPdop;
      _lastGsaVdop = gsa.vdop ?? _lastGsaVdop;
      return _latest;
    }
    if (line.contains('GSV')) {
      // v1.8.5 test22：解析 GSV 拿可见星 SNR 算术平均（dB-Hz）。
      final snrs = parseGsvSnrs(line);
      if (snrs.isNotEmpty) {
        // 多条 GSV 聚合：用滑动平均近似，每帧新均值按窗口衰减。
        final mean = snrs.reduce((a, b) => a + b) / snrs.length;
        _lastGsvSnrAvg = _lastGsvSnrAvg == null
            ? mean
            : (_lastGsvSnrAvg! * 0.6 + mean * 0.4);
      }
      return _latest;
    }
    // GGA/RMC/VTG/GSA 之外的语句（如 GSV/GLL）不在本期处理范围，
    // 直接忽略，不计入丢弃（它们不是错误语句）。
    return _latest;
  }

  /// 解析自研硬件的 NDJSON 状态行（NUS 逐行发送）。当前只取 GPS 帧：
  /// {"t":"gps","fix":1,"sats":12,"lat":..,"lon":..,"alt":..,"spd":..,"cog":..,"hdop":..}
  /// 注意固件 dt_session.c 的 `spd` 字段是 km/h（speed_kph），
  /// 解析后统一换算成 App 内部的 m/s；方向为真北度数。
  /// 无定位（fix=0）时只更新星数，不输出 (0,0) 假点。
  ExternalGpsFix? _feedDriveTrackJson(String line, DateTime at) {
    Map<String, dynamic> obj;
    try {
      final v = jsonDecode(line);
      if (v is! Map) return _latest;
      obj = v.cast<String, dynamic>();
    } catch (_) {
      droppedCount++;
      return null;
    }
    final type = (obj['t'] ?? '').toString();
    if (type == 'gps' || type == 'imu' || type == 'baro') {
      _driveTrackJsonMode = true;
    }
    if (type == 'imu') {
      final sample = ImuSample(
        tsUs: (obj['ts'] as num?)?.toInt() ?? 0,
        ax: (obj['ax'] as num?)?.toDouble() ?? 0,
        ay: (obj['ay'] as num?)?.toDouble() ?? 0,
        az: (obj['az'] as num?)?.toDouble() ?? 0,
        gx: (obj['gx'] as num?)?.toDouble(),
        gy: (obj['gy'] as num?)?.toDouble(),
        gz: (obj['gz'] as num?)?.toDouble(),
        rollDeg: (obj['roll'] as num?)?.toDouble(),
        pitchDeg: (obj['pitch'] as num?)?.toDouble(),
        latG: (obj['latg'] as num?)?.toDouble(),
      );
      fusion.onImu(sample);
      onImu?.call(sample);
      return _latest;
    }
    if (type == 'baro') {
      fusion.onBaro(
        BaroSample(
          tsUs: (obj['ts'] as num?)?.toInt() ?? 0,
          temperatureC: (obj['tc'] as num?)?.toDouble() ?? 0,
          pressurePa: (obj['pa'] as num?)?.toDouble() ?? 0,
          altitudeM: (obj['alt'] as num?)?.toDouble() ?? 0,
          relativeAltitudeM: (obj['rel'] as num?)?.toDouble(),
          calibrated: (obj['cal'] as num?)?.toInt() == 1,
        ),
      );
      return _latest;
    }
    if (type != 'gps') return _latest;
    final sats = (obj['sats'] as num?)?.toInt();
    final fix = (obj['fix'] as num?)?.toInt() ?? 0;
    final lat = (obj['lat'] as num?)?.toDouble();
    final lon = (obj['lon'] as num?)?.toDouble();
    if (sats != null) _lastUsedSats = sats;
    if (fix <= 0 || lat == null || lon == null) {
      return _latest;
    }
    _lastFixQuality = 1;
    // 自研固件不发 GSA（GSA/GSV 已在模块侧关闭）。UBX 的 fixType
    // （ft：2=2D、3=3D）才是真实解算维度，不能再一律写成 3D。
    final fixType = (obj['ft'] as num?)?.toInt();
    if (fixType == 2 || fixType == 3) {
      _lastFixMode = fixType;
    } else {
      _lastFixMode = 3;
    }
    // v1.8.5 test25：固件解析 UBX-NAV-PVT 后会把真值直接放进 gps 帧：
    // hacc/vacc（米）、sacc（米/秒）、fixq（1=GPS 共 2=DGPS 4=RTK fixed
    // 5=RTK float）、carr（载波解 0/1/2）。App 端不再需要解 UBX 二进制。
    final fixq = (obj['fixq'] as num?)?.toInt();
    if (fixq != null && fixq > 0) _lastFixQuality = fixq;
    final satsFromUbx = (obj['sats'] as num?)?.toInt();
    if (satsFromUbx != null) _lastUsedSats = satsFromUbx;
    final haccM = (obj['hacc'] as num?)?.toDouble();
    if (haccM != null && haccM > 0) {
      _lastUbxHAccMm = (haccM * 1000).round();
    }
    final vaccM = (obj['vacc'] as num?)?.toDouble();
    if (vaccM != null && vaccM > 0) {
      _lastUbxVAccMm = (vaccM * 1000).round();
    }
    final deviceTsUs = (obj['ts'] as num?)?.toInt();
    final utcMs = (obj['utc'] as num?)?.toInt();
    final altitudeM = (obj['alt'] as num?)?.toDouble();
    _lastKnownSpeedMps = (obj['spd'] as num?) == null
        ? _lastKnownSpeedMps
        : (obj['spd'] as num).toDouble() / 3.6;
    _lastKnownBearingDeg =
        (obj['cog'] as num?)?.toDouble() ?? _lastKnownBearingDeg;
    // GPS 海拔只做低频观测；用实测链路延时回推采样时刻，并把 UBX 的
    // 垂直精度换算成自适应观测噪声。
    if (deviceTsUs != null && altitudeM != null) {
      fusion.gpsLatencyUs = _estimatedLatencyMs() * 1000;
      fusion.onGpsAltitude(
        tsUs: deviceTsUs,
        altitudeM: altitudeM,
        vAccM: vaccM,
      );
    }
    return _emit(
      lat: lat,
      lon: lon,
      // 固件 dt_session.c 的 "spd" 取自 speed_kph（km/h），App 内部统一用
      // m/s，这里必须 /3.6；此前直接当 m/s 用，导致硬件 GPS 速度放大 3.6 倍。
      speedMps: (obj['spd'] as num?) == null
          ? null
          : (obj['spd'] as num).toDouble() / 3.6,
      bearingDeg: (obj['cog'] as num?)?.toDouble(),
      satellites: sats,
      hdop: (obj['hdop'] as num?)?.toDouble(),
      altitudeM: altitudeM,
      deviceTsUs: deviceTsUs,
      timestampUtc: utcMs != null && utcMs > 1000000000000
          ? DateTime.fromMillisecondsSinceEpoch(utcMs, isUtc: true)
          : null,
      sampleTimeMs: _sampleTimeMs(
        utcMs: utcMs,
        deviceTsUs: deviceTsUs,
        at: at,
      ),
      at: at,
      countForHz: true,
    );
  }

  ExternalGpsFix _emit({
    required double lat,
    required double lon,
    double? speedMps,
    double? bearingDeg,
    int? satellites,
    double? hdop,
    double? altitudeM,
    DateTime? timestampUtc,
    int? deviceTsUs,
    int? sampleTimeMs,
    required DateTime at,
    bool isGga = false,
    bool countForHz = false,
  }) {
    if (isGga) {
      _acceptedAt.add(at);
      _ggaAt.add(at);
    } else if (countForHz) {
      _acceptedAt.add(at);
    }
    acceptedCount++;
    _lastFixAt = at;
    _lastEmitAt = at;
    _lastEmitWasGga = isGga;
    _latest = ExternalGpsFix(
      lat: lat,
      lon: lon,
      speedMps: speedMps,
      bearingDeg: bearingDeg,
      satellites: satellites,
      hdop: hdop,
      pdop: _lastGsaPdop,
      vdop: _lastGsaVdop,
      altitudeM: altitudeM,
      timestampUtc: timestampUtc,
      hz: hz,
      fixQuality: _lastFixQuality,
      fixMode: _lastFixMode,
      usedSatellites: _lastUsedSats,
      deviceTsUs: deviceTsUs,
      sampleTimeMs: sampleTimeMs ?? at.millisecondsSinceEpoch,
      snrAvg: _lastGsvSnrAvg,
      ubxHAccMm: _lastUbxHAccMm,
      ubxVAccMm: _lastUbxVAccMm,
    );
    _lastEmitted = _latest;
    return _latest!;
  }

  void reset() {
    _latest = null;
    _lastEmitted = null;
    _lastKnownSpeedMps = null;
    _lastKnownBearingDeg = null;
    _lastFixAt = null;
    _lastEmitAt = null;
    _lastEmitWasGga = false;
    _lastRmcDate = null;
    _lastUtcMs = null;
    _deviceEpochOffsetMs = null;
    _latencySamplesMs.clear();
    _lastFixQuality = null;
    _lastFixMode = null;
    _lastUsedSats = null;
    _lastGsaHdop = null;
    _lastGsaPdop = null;
    _lastGsaVdop = null;
    _lastGsvSnrAvg = null;
    _lastUbxHAccMm = null;
    _lastUbxVAccMm = null;
    _ubxWindow.clear();
    _acceptedAt.clear();
    _ggaAt.clear();
    _buffer.clear();
  }
}
