/// DJI Osmo Action 4/5/6 的 djmd 元数据解析（纯算法，只读用户自己的视频）。
///
/// djmd 是 MP4 里的一条 timed-metadata 轨，内容是连续拼接的 protobuf
/// GenericMessage。每帧一条 gps_info，含相机加速度计、姿态四元数，
/// 配对 AC004 GPS 遥控器时还含经纬度/GPS 时间与速度。
///
/// 本模块只解析字段，不复制任何厂商实现或专有资源；解析失败返回空结果，
/// 由调用方回退到画面互相关对齐。
library;

import 'dart:math' as math;
import 'dart:typed_data';

class DjmdFrame {
  /// 帧序号（从 0/1 开始，取决于固件版本）。
  final int frameId;

  /// 相机加速度计读数，单位 g（已确认 Z 轴静止时约 -1）。
  final double accelX;
  final double accelY;
  final double accelZ;

  /// 姿态四元数 w/x/y/z。
  final double quatW;
  final double quatX;
  final double quatY;
  final double quatZ;

  /// 配对 GPS 遥控器时的经纬度（未配对时为 null）。
  final double? latitude;
  final double? longitude;

  /// GPS 字符串时间（未配对时为 null）。
  final String? utcText;

  const DjmdFrame({
    required this.frameId,
    required this.accelX,
    required this.accelY,
    required this.accelZ,
    required this.quatW,
    required this.quatX,
    required this.quatY,
    required this.quatZ,
    this.latitude,
    this.longitude,
    this.utcText,
  });

  bool get hasAccel => accelX != 0 || accelY != 0 || accelZ != 0;
  bool get hasGps => latitude != null && longitude != null;

  /// 加速度模长，单位 g。用于和遥测 IMU 做互相关的鲁棒标量。
  double get accelMagnitude =>
      accelX * accelX + accelY * accelY + accelZ * accelZ > 0
          ? _sqrt(accelX * accelX + accelY * accelY + accelZ * accelZ)
          : 0;
}

double _sqrt(double v) => v <= 0 ? 0 : math.sqrt(v);

class DjmdData {
  final List<DjmdFrame> frames;
  final String? cameraName;
  final String? protoName;
  final double? frameRate;

  const DjmdData({
    required this.frames,
    this.cameraName,
    this.protoName,
    this.frameRate,
  });

  bool get isEmpty => frames.isEmpty;

  /// 有效加速度帧数。
  int get accelFrameCount => frames.where((f) => f.hasAccel).length;
}

/// protobuf wire reader。只读、不抛异常，畸形数据由 hasNext=false 结束。
class _Pb {
  final ByteData bd;
  final int end;
  int pos;
  _Pb(Uint8List bytes, this.pos, this.end) : bd = ByteData.sublistView(bytes);

  bool get hasNext => pos < end;

  int varint() {
    var v = 0;
    var shift = 0;
    while (pos < end && shift < 70) {
      final b = bd.getUint8(pos++);
      v |= (b & 0x7f) << shift;
      if ((b & 0x80) == 0) return v;
      shift += 7;
    }
    return 0;
  }

  double fixed32() {
    if (pos + 4 > end) {
      pos = end;
      return 0;
    }
    final v = bd.getFloat32(pos, Endian.little);
    pos += 4;
    return v;
  }

  double fixed64() {
    if (pos + 8 > end) {
      pos = end;
      return 0;
    }
    final v = bd.getFloat64(pos, Endian.little);
    pos += 8;
    return v;
  }

  Uint8List block() {
    final n = varint();
    if (n < 0 || pos + n > end) {
      pos = end;
      return Uint8List(0);
    }
    final out = Uint8List.view(
      bd.buffer,
      bd.offsetInBytes + pos,
      n,
    );
    pos += n;
    return out;
  }

  String text() {
    final b = block();
    if (b.isEmpty) return '';
    return String.fromCharCodes(b.where((x) => x >= 32 && x < 127));
  }

  void skip(int wire) {
    switch (wire) {
      case 0:
        varint();
      case 1:
        pos += 8;
      case 2:
        block();
      case 5:
        pos += 4;
      default:
        pos = end;
    }
    if (pos > end) pos = end;
  }
}

class _Field {
  final int number;
  final int wire;
  const _Field(this.number, this.wire);
}

_Field? _next(_Pb r) {
  if (!r.hasNext) return null;
  final key = r.varint();
  if (key == 0) return null;
  return _Field(key >> 3, key & 7);
}

/// 解析 DjiCameraAccelInfo：f2/f3/f4 是 x/y/z，f1 在 quaternion 里是 w。
({double a, double b, double c, double d}) _accelInfo(Uint8List bytes) {
  var a = 0.0;
  var b = 0.0;
  var c = 0.0;
  var d = 0.0;
  final r = _Pb(bytes, 0, bytes.length);
  while (true) {
    final f = _next(r);
    if (f == null) break;
    if (f.wire == 5) {
      final v = r.fixed32();
      if (f.number == 1) a = v;
      if (f.number == 2) b = v;
      if (f.number == 3) c = v;
      if (f.number == 4) d = v;
    } else {
      r.skip(f.wire);
    }
  }
  return (a: a, b: b, c: c, d: d);
}

/// 解析 camera_info：f9 姿态四元数，f10 加速度计。
({double qw, double qx, double qy, double qz, double ax, double ay, double az})
    _cameraInfo(Uint8List bytes) {
  var qw = 0.0;
  var qx = 0.0;
  var qy = 0.0;
  var qz = 0.0;
  var ax = 0.0;
  var ay = 0.0;
  var az = 0.0;
  final r = _Pb(bytes, 0, bytes.length);
  while (true) {
    final f = _next(r);
    if (f == null) break;
    if (f.wire != 2) {
      r.skip(f.wire);
      continue;
    }
    final sub = r.block();
    if (f.number == 9) {
      final q = _accelInfo(sub);
      qw = q.a;
      qx = q.b;
      qy = q.c;
      qz = q.d;
    } else if (f.number == 10) {
      final a = _accelInfo(sub);
      ax = a.b;
      ay = a.c;
      az = a.d;
    }
  }
  return (qw: qw, qx: qx, qy: qy, qz: qz, ax: ax, ay: ay, az: az);
}

/// 解析 remote_gps_info → coordinates → info / datetime。
({double? lat, double? lon, String? utc}) _remoteGps(Uint8List bytes) {
  double? lat;
  double? lon;
  String? utc;
  final r = _Pb(bytes, 0, bytes.length);
  while (true) {
    final f = _next(r);
    if (f == null) break;
    if (f.wire != 2) {
      r.skip(f.wire);
      continue;
    }
    final sub = r.block();
    if (f.number == 2) {
      final c = _Pb(sub, 0, sub.length);
      while (true) {
        final cf = _next(c);
        if (cf == null) break;
        if (cf.wire != 2) {
          c.skip(cf.wire);
          continue;
        }
        final payload = c.block();
        if (cf.number == 1) {
          final info = _Pb(payload, 0, payload.length);
          while (true) {
            final inf = _next(info);
            if (inf == null) break;
            if (inf.number == 2 && inf.wire == 1) {
              final v = info.fixed64();
              if (v.abs() <= 90) lat = v;
            } else if (inf.number == 3 && inf.wire == 1) {
              final v = info.fixed64();
              if (v.abs() <= 180) lon = v;
            } else {
              info.skip(inf.wire);
            }
          }
        } else if (cf.number == 5) {
          final dt = _Pb(payload, 0, payload.length);
          while (true) {
            final df = _next(dt);
            if (df == null) break;
            if (df.number == 1 && df.wire == 2) {
              final s = dt.text();
              if (s.isNotEmpty) utc = s;
            } else {
              dt.skip(df.wire);
            }
          }
        }
      }
    }
  }
  return (lat: lat, lon: lon, utc: utc);
}

DjmdFrame? _gpsInfo(Uint8List bytes) {
  var frameId = -1;
  double ax = 0, ay = 0, az = 0;
  double qw = 0, qx = 0, qy = 0, qz = 0;
  double? lat;
  double? lon;
  String? utc;
  final r = _Pb(bytes, 0, bytes.length);
  while (true) {
    final f = _next(r);
    if (f == null) break;
    if (f.wire != 2) {
      r.skip(f.wire);
      continue;
    }
    final sub = r.block();
    if (f.number == 1) {
      final fi = _Pb(sub, 0, sub.length);
      while (true) {
        final ff = _next(fi);
        if (ff == null) break;
        if (ff.number == 1 && ff.wire == 0) {
          frameId = fi.varint();
        } else {
          fi.skip(ff.wire);
        }
      }
    } else if (f.number == 2) {
      final a = _cameraInfo(sub);
      ax = a.ax;
      ay = a.ay;
      az = a.az;
      qw = a.qw;
      qx = a.qx;
      qy = a.qy;
      qz = a.qz;
    } else if (f.number == 4) {
      final g = _remoteGps(sub);
      lat = g.lat;
      lon = g.lon;
      utc = g.utc;
    }
  }
  if (frameId < 0 && ax == 0 && ay == 0 && az == 0) return null;
  return DjmdFrame(
    frameId: frameId,
    accelX: ax,
    accelY: ay,
    accelZ: az,
    quatW: qw,
    quatX: qx,
    quatY: qy,
    quatZ: qz,
    latitude: lat,
    longitude: lon,
    utcText: utc,
  );
}

/// 从 video_global_info 里读相机型号 / proto 名。
({String? name, String? proto}) _globalInfo(Uint8List bytes) {
  String? name;
  String? proto;
  final r = _Pb(bytes, 0, bytes.length);
  while (true) {
    final f = _next(r);
    if (f == null) break;
    if (f.wire != 2) {
      r.skip(f.wire);
      continue;
    }
    final sub = r.block();
    if (f.number == 1) {
      final m = _Pb(sub, 0, sub.length);
      while (true) {
        final mf = _next(m);
        if (mf == null) break;
        if (mf.wire == 2 && mf.number == 1) {
          final s = m.text();
          if (s.isNotEmpty) proto = s;
        } else if (mf.wire == 2 && mf.number == 10) {
          final s = m.text();
          if (s.isNotEmpty) name = s;
        } else {
          m.skip(mf.wire);
        }
      }
    }
  }
  return (name: name, proto: proto);
}

/// 从 video_stream_info 里读帧率。
double? _frameRate(Uint8List bytes) {
  final r = _Pb(bytes, 0, bytes.length);
  while (true) {
    final f = _next(r);
    if (f == null) break;
    if (f.wire != 2) {
      r.skip(f.wire);
      continue;
    }
    final sub = r.block();
    if (f.number == 3) {
      final d = _Pb(sub, 0, sub.length);
      while (true) {
        final df = _next(d);
        if (df == null) break;
        if (df.number == 3 && df.wire == 5) {
          final v = d.fixed32();
          if (v > 0 && v < 1000) return v;
        } else {
          d.skip(df.wire);
        }
      }
    }
  }
  return null;
}

/// 解析一段完整 djmd 二进制。失败/空数据返回空 [DjmdData]。
DjmdData parseDjmd(Uint8List bytes, {int maxFrames = 20000}) {
  final frames = <DjmdFrame>[];
  String? name;
  String? proto;
  double? rate;
  final r = _Pb(bytes, 0, bytes.length);
  while (r.hasNext && frames.length < maxFrames) {
    final f = _next(r);
    if (f == null) break;
    if (f.wire != 2) {
      r.skip(f.wire);
      continue;
    }
    final sub = r.block();
    if (f.number == 3) {
      final frame = _gpsInfo(sub);
      if (frame != null) frames.add(frame);
    } else if (f.number == 1) {
      final g = _globalInfo(sub);
      name ??= g.name;
      proto ??= g.proto;
    } else if (f.number == 2) {
      rate ??= _frameRate(sub);
    }
  }
  return DjmdData(
    frames: frames,
    cameraName: name,
    protoName: proto,
    frameRate: rate,
  );
}
