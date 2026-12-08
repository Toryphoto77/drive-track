/// GoPro GPMD/GPMF 元数据解析（纯算法）。
///
/// GPMD 是嵌入 MP4 的遥测轨：一串 4 字节对齐的 TLV 标签，大端序。
/// 常见标签：DEVC（设备嵌套）、GPSU（GPS UTC 时间戳）、GPS5（经纬度等）、
/// ACCL（加速度）、GYRO（角速度）、SCAL（量化缩放）、SIUN/UNIT（单位）。
///
/// 本模块只做“读用户自己视频里的传感器数据”这一互操作用途，
/// 不复制任何厂商协议实现、UI 或专有资源。解析失败一律返回空/失败，
/// 由调用方回退到现有对齐方案。
library;

import 'dart:convert';
import 'dart:typed_data';

/// 解析出的一个 GPMD 标签。
class GpmdTag {
  final String fourcc;
  final String type;
  final int elementSize;
  final int count;
  final Uint8List payload;

  const GpmdTag({
    required this.fourcc,
    required this.type,
    required this.elementSize,
    required this.count,
    required this.payload,
  });

  /// 解码为数值列表；只支持 GPMD 常见类型，否则返回空。
  List<double> numbers() {
    final bd = ByteData.sublistView(payload);
    final out = <double>[];
    switch (type) {
      case 'f': // 32-bit float
        for (var i = 0; i < count; i++) {
          out.add(bd.getFloat32(i * 4, Endian.big));
        }
      case 'L': // unsigned 32-bit
        for (var i = 0; i < count; i++) {
          out.add(bd.getUint32(i * 4, Endian.big).toDouble());
        }
      case 'l': // signed 32-bit
        for (var i = 0; i < count; i++) {
          out.add(bd.getInt32(i * 4, Endian.big).toDouble());
        }
      case 'S': // unsigned 16-bit
        for (var i = 0; i < count; i++) {
          out.add(bd.getUint16(i * 2, Endian.big).toDouble());
        }
      case 's': // signed 16-bit
        for (var i = 0; i < count; i++) {
          out.add(bd.getInt16(i * 2, Endian.big).toDouble());
        }
      case 'B': // unsigned byte
        for (var i = 0; i < count; i++) {
          out.add(payload[i].toDouble());
        }
      case 'b': // signed byte
        for (var i = 0; i < count; i++) {
          out.add(((payload[i] << 24) >> 24).toDouble());
        }
      default:
        return const [];
    }
    return out;
  }

  /// 解码为 ASCII 字符串（DVNM/SIUN/UNIT 等）。
  String text() {
    try {
      return utf8
          .decode(payload, allowMalformed: true)
          .replaceAll(RegExp(r'\x00+$'), '');
    } catch (_) {
      return '';
    }
  }

  /// GPSU：GPS 采集的 UTC 时间。字符串形如 `2026-12-07T12:34:56.789Z`。
  DateTime? utcTime() {
    if (fourcc != 'GPSU') return null;
    final t = text().trim();
    if (t.isEmpty) return null;
    return DateTime.tryParse(t)?.toUtc();
  }
}

/// 往上取整到 4 字节对齐。
int _align4(int n) => (n + 3) & ~3;

/// 解析一段 GPMD 二进制，返回扁平标签列表（含嵌套 DEVC 内的标签）。
///
/// [maxTags] 限制解析数量，避免畸形文件导致内存/时间异常。
List<GpmdTag> parseGpmd(Uint8List bytes, {int maxTags = 200000}) {
  final out = <GpmdTag>[];
  if (bytes.length < 8) return out;
  var pos = 0;
  while (pos + 8 <= bytes.length && out.length < maxTags) {
    final fourcc = String.fromCharCodes(bytes, pos, pos + 4);
    // 空包/填充：4 字节全 0 直接跳过。
    if (bytes[pos] == 0 && bytes[pos + 1] == 0 && bytes[pos + 2] == 0 && bytes[pos + 3] == 0) {
      pos += 4;
      continue;
    }
    final type = String.fromCharCode(bytes[pos + 4]);
    final elementSize = bytes[pos + 5];
    final count = ByteData.sublistView(bytes).getUint16(pos + 6, Endian.big);
    if (elementSize == 0 || count == 0) {
      pos += 8;
      continue;
    }
    final dataLen = elementSize * count;
    final total = 8 + _align4(dataLen);
    if (total <= 0 || pos + total > bytes.length) break;
    final payload = Uint8List.sublistView(bytes, pos + 8, pos + 8 + dataLen);
    final tag = GpmdTag(
      fourcc: fourcc,
      type: type,
      elementSize: elementSize,
      count: count,
      payload: payload,
    );
    out.add(tag);
    // DEVC 等容器：其内部数据本身又是一串标签，递归展开。
    if (_containerTags.contains(fourcc) && dataLen >= 8) {
      out.addAll(parseGpmd(payload, maxTags: maxTags - out.length));
    }
    pos += total;
  }
  return out;
}

const Set<String> _containerTags = {'DEVC', 'STRM', 'GPRI'};

/// 从解析结果里找第一个可用的 GPS UTC 时间戳。
DateTime? gpmdUtcTime(List<GpmdTag> tags) {
  for (final t in tags) {
    final u = t.utcTime();
    if (u != null) return u;
  }
  return null;
}

/// 从 GPS5 标签取第一个 (lat, lon, alt, speed2d, speed3d)。
/// GPS5 是 5 个 float 一组；多组时取第一组。
({double lat, double lon, double alt, double speed2d, double speed3d})?
    gpmdFirstFix(List<GpmdTag> tags) {
  for (final t in tags) {
    if (t.fourcc != 'GPS5') continue;
    final v = t.numbers();
    if (v.length < 5) continue;
    return (
      lat: v[0],
      lon: v[1],
      alt: v[2],
      speed2d: v[3],
      speed3d: v[4],
    );
  }
  return null;
}

/// GPMD 解析出的对齐锚点。
class GpmdAnchor {
  /// 相机 GPS 记录的 UTC 时间（毫秒 epoch）。
  final int utcMs;

  /// 该时间对应的 GPS 位置（可为 null）。
  final ({double lat, double lon})? position;

  const GpmdAnchor({required this.utcMs, required this.position});
}

/// 提取可用于对齐的锚点：优先 GPSU 的绝对时间，位置作辅助证据。
GpmdAnchor? gpmdAlignAnchor(Uint8List bytes) {
  final tags = parseGpmd(bytes);
  final utc = gpmdUtcTime(tags);
  if (utc == null) return null;
  final fix = gpmdFirstFix(tags);
  return GpmdAnchor(
    utcMs: utc.millisecondsSinceEpoch,
    position: fix == null ? null : (lat: fix.lat, lon: fix.lon),
  );
}
