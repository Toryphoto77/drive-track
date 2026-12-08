/// 3D 回放的显示几何：轨迹平滑 + Catmull-Rom 等距重采样。
///
/// 只服务渲染（走线 / 地形 / 参考圈），不参与任何计时、统计或
/// 圈速计算——原始 `Trip.points` 仍是唯一事实源，本模块产出的是
/// 给它“看得顺眼”的显示样本：
/// 1. 去噪：对经纬度 / 海拔做 [1,2,1] 加权滑动平均（端点保持原值），
///    压掉手机 GPS 常见的 ±2~5m 抖动；
/// 2. 平滑：向心 Catmull-Rom（alpha = 0.5）样条穿过去噪后的点，
///    在局部平面（米）里计算——急弯不过冲、不打结，走线更贴实测；
/// 3. 等距：按约 [maxSpacingM] 米重采样，避免 1Hz 采样下直线
///    30m 一段、弯里 5m 一段的疏密不均。
///
/// 点不足 3 个时原样返回（不插值造点）；海拔无效的点按前后有效值
/// 线性插值，整段都无效则统一为 0（界面显示平地，不编高度）。
library;

import 'dart:math' as math;

import 'models.dart';

/// 一个显示样本：位置 + 海拔 + 速度 + 姿态 + 原始时间戳。
class ReplaySample {
  final double lat;
  final double lon;
  final double eleM;
  final double speedKmh;
  final int timeMs;

  /// 车身横滚角（度，摩托=压弯角），来自 TrackPoint.roll。
  /// 供 3D 回放车模过弯姿态使用；无效样本为 0。
  final double rollDeg;

  const ReplaySample({
    required this.lat,
    required this.lon,
    required this.eleM,
    required this.speedKmh,
    required this.timeMs,
    this.rollDeg = 0,
  });

  ReplaySample shifted({double? lat, double? lon}) => ReplaySample(
    lat: lat ?? this.lat,
    lon: lon ?? this.lon,
    eleM: eleM,
    speedKmh: speedKmh,
    timeMs: timeMs,
    rollDeg: rollDeg,
  );
}

/// 两点球面距离（米），与 track_timing 同口径的 haversine 近似。
double replayDistanceM(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  final dLat = (lat2 - lat1) * math.pi / 180;
  final dLon = (lon2 - lon1) * math.pi / 180;
  final a =
      math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1 * math.pi / 180) *
          math.cos(lat2 * math.pi / 180) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(a)));
}

/// 把原始轨迹点转换成平滑显示样本。
///
/// [maxSpacingM] 为期望采样间距（默认 8m）；[denoisePasses] 为
/// 去噪次数（0 关闭）。输出首尾与原始首尾完全一致，时间戳按
/// 线性插值，便于回放定位。
List<ReplaySample> buildReplaySamples(
  List<TrackPoint> points, {
  double maxSpacingM = 6,
  int denoisePasses = 2,
}) {
  final n = points.length;
  if (n == 0) return const [];
  final raw = <ReplaySample>[
    for (final p in points)
      ReplaySample(
        lat: p.lat,
        lon: p.lon,
        eleM: p.altValid && p.alt.isFinite ? p.alt : double.nan,
        speedKmh: p.speed.isFinite ? p.speed * 3.6 : 0,
        timeMs: p.timeMs,
        rollDeg: p.roll.isFinite ? p.roll : 0,
      ),
  ];
  if (n < 3) return raw;

  // 海拔缺失值按前后有效值线性插值；全缺则置 0（平地，不编高度）。
  final ele = <double>[for (final s in raw) s.eleM];
  final firstValid = ele.indexWhere((v) => v.isFinite);
  if (firstValid < 0) {
    for (var i = 0; i < n; i++) {
      ele[i] = 0;
    }
  } else {
    for (var i = 0; i < firstValid; i++) {
      ele[i] = ele[firstValid];
    }
    var last = firstValid;
    for (var i = firstValid + 1; i < n; i++) {
      if (ele[i].isFinite) {
        if (i - last > 1) {
          for (var k = last + 1; k < i; k++) {
            final t = (k - last) / (i - last);
            ele[k] = ele[last] + (ele[i] - ele[last]) * t;
          }
        }
        last = i;
      }
    }
    for (var i = last + 1; i < n; i++) {
      ele[i] = ele[last];
    }
  }

  var lat = <double>[for (final s in raw) s.lat];
  var lon = <double>[for (final s in raw) s.lon];
  var spd = <double>[for (final s in raw) s.speedKmh];
  // 压弯角单独平滑：GPS 重采样步长 6m，原始 roll 若有抖动会让车模
  // 姿态一跳一跳，先做与轨迹同口径的 [1,2,1] 平滑再用。
  var roll = <double>[for (final s in raw) s.rollDeg];

  // [1,2,1]/4 加权平滑，端点保持原值，避免轨迹整体偏移起点。
  List<double> blur(List<double> v) {
    final out = List<double>.from(v);
    for (var i = 1; i < v.length - 1; i++) {
      out[i] = 0.25 * v[i - 1] + 0.5 * v[i] + 0.25 * v[i + 1];
    }
    return out;
  }

  for (var pass = 0; pass < denoisePasses; pass++) {
    lat = blur(lat);
    lon = blur(lon);
    spd = blur(spd);
    roll = blur(roll);
  }

  // Catmull-Rom（向心参数化，alpha = 0.5）：p1→p2 段，p0/p3 为前后
  // 邻点（端点重复）。GPS 折线在急弯处用均匀参数化会外甩/回勾，
  // 走线显得比实际更宽；向心参数化按点间距离的平方根分配节点间距，
  // 急弯不过冲、缓弯仍圆顺。样条在局部平面（米）里计算，避免经纬度
  // 各向异性把南北向弯道拉扁。
  final lat0 = raw.first.lat;
  final lon0 = raw.first.lon;
  final cosLat0 = math.max(1e-6, math.cos(lat0 * math.pi / 180));
  final xs = <double>[for (final v in lon) (v - lon0) * 111320.0 * cosLat0];
  final ys = <double>[for (final v in lat) (v - lat0) * 110540.0];
  double sq(double v) => v * v;

  /// 返回 p1→p2 段上参数 [t]（0..1，按段长线性映射到向心节点区间）处的点。
  (double, double) centripetal(
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
    double t,
  ) {
    final d01 = math.sqrt(math.max(1e-9, sq(x1 - x0) + sq(y1 - y0)));
    final d12 = math.sqrt(math.max(1e-9, sq(x2 - x1) + sq(y2 - y1)));
    final d23 = math.sqrt(math.max(1e-9, sq(x3 - x2) + sq(y3 - y2)));
    const t0 = 0.0;
    final t1 = t0 + d01;
    final t2 = t1 + d12;
    final t3 = t2 + d23;
    final tt = t1 + (t2 - t1) * t;
    double mix(double a, double b, double ta, double tb) =>
        a + (b - a) * ((tt - ta) / (tb - ta));
    final a1x = mix(x0, x1, t0, t1);
    final a1y = mix(y0, y1, t0, t1);
    final a2x = mix(x1, x2, t1, t2);
    final a2y = mix(y1, y2, t1, t2);
    final a3x = mix(x2, x3, t2, t3);
    final a3y = mix(y2, y3, t2, t3);
    final b1x = mix(a1x, a2x, t0, t2);
    final b1y = mix(a1y, a2y, t0, t2);
    final b2x = mix(a2x, a3x, t1, t3);
    final b2y = mix(a2y, a3y, t1, t3);
    return (mix(b1x, b2x, t1, t2), mix(b1y, b2y, t1, t2));
  }

  final out = <ReplaySample>[
    ReplaySample(
      lat: raw.first.lat,
      lon: raw.first.lon,
      eleM: ele.first,
      speedKmh: raw.first.speedKmh,
      timeMs: raw.first.timeMs,
      rollDeg: roll.first,
    ),
  ];
  for (var i = 0; i < n - 1; i++) {
    final i0 = i == 0 ? 0 : i - 1;
    final i1 = i;
    final i2 = i + 1;
    final i3 = i + 2 >= n ? n - 1 : i + 2;
    final segLen = replayDistanceM(lat[i1], lon[i1], lat[i2], lon[i2]);
    final steps = math.min(60, math.max(1, (segLen / maxSpacingM).ceil()));
    for (var k = 1; k <= steps; k++) {
      final t = k / steps;
      final e = i + t;
      final j0 = math.min(n - 1, e.floor());
      final j1 = math.min(n - 1, j0 + 1);
      final ft = e - j0;
      final (qx, qy) = centripetal(
        xs[i0],
        ys[i0],
        xs[i1],
        ys[i1],
        xs[i2],
        ys[i2],
        xs[i3],
        ys[i3],
        t,
      );
      out.add(
        ReplaySample(
          lat: lat0 + qy / 110540.0,
          lon: lon0 + qx / (111320.0 * cosLat0),
          eleM: ele[j0] + (ele[j1] - ele[j0]) * ft,
          // 速度沿用分段样条（与位置同参数），越界时钳到端点。
          speedKmh: _catmullRomScalar(spd[i0], spd[i1], spd[i2], spd[i3], t),
          // 压弯角与位置同参数插值，车模姿态平滑跟住弯道。
          rollDeg: _catmullRomScalar(
            roll[i0],
            roll[i1],
            roll[i2],
            roll[i3],
            t,
          ),
          timeMs:
              (raw[i1].timeMs +
                      (raw[i2].timeMs - raw[i1].timeMs) * t)
                  .round(),
        ),
      );
    }
  }
  return out;
}

/// 均匀 Catmull-Rom 标量插值（只用于速度等一维量；位置用向心版）。
double _catmullRomScalar(double p0, double p1, double p2, double p3, double t) {
  final t2 = t * t;
  final t3 = t2 * t;
  return 0.5 *
      ((2 * p1) +
          (-p0 + p2) * t +
          (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 +
          (-p0 + 3 * p1 - 3 * p2 + p3) * t3);
}

/// 二分：显示样本里时间戳 ≤ [targetMs] 的最后一个下标；无则 0。
int replaySampleIndexAt(List<ReplaySample> samples, int targetMs) {
  if (samples.length < 2) return samples.isEmpty ? 0 : 0;
  if (targetMs <= samples.first.timeMs) return 0;
  if (targetMs >= samples.last.timeMs) return samples.length - 1;
  var lo = 0, hi = samples.length - 1, ans = 0;
  while (lo <= hi) {
    final mid = (lo + hi) ~/ 2;
    if (samples[mid].timeMs <= targetMs) {
      ans = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return ans;
}

/// 角度最短差（弧度，结果在 ±π）。
double replayAngleDelta(double from, double to) {
  var d = to - from;
  while (d > math.pi) {
    d -= 2 * math.pi;
  }
  while (d < -math.pi) {
    d += 2 * math.pi;
  }
  return d;
}

/// 相机航向平滑一步：从 [from] 朝 [target] 走最短角差的 18%，
/// 且单步不超过 10°（0.1745 rad）。用于 3D 回放过弯运镜——低通吸收
/// GPS 抖动，限幅让拖动滑块跨大弯时逐帧转头而不瞬间甩镜。
/// 只做纯数学，不持有状态；调用方把返回值作为下一帧的 from。
double replaySmoothHeading(double from, double target) {
  const maxStep = 10 * math.pi / 180;
  final step = (replayAngleDelta(from, target) * 0.18).clamp(-maxStep, maxStep);
  return from + step;
}
