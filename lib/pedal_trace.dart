/// 刹车点 / 开油点估算（OBD 接入前的 GPS 方案）。
///
/// 口径：只用实测 GPS 速度做纵向加速度（时间窗最小二乘斜率），按标定
/// 上限归一化成 0~100% 的“刹车 / 开油”曲线：
/// - 刹车 100% ≈ -6.0 m/s²（约 0.61g）
/// - 开油 100% ≈ +3.0 m/s²（约 0.31g）
/// 采样率自适应：手机 GPS 约 1Hz，外接硬件 GNSS 最高 25Hz（固件
/// DT_GNSS_TARGET_HZ=25），窗口按实测平均间隔自动缩放，不写死“1Hz”。
/// 这是**估算值，不是真实踏板开度**；界面必须明确标注。后续 OBD 硬件
/// 到位后，只需把真实油门/刹车开度按距离轴替换进来（保留本文件的
/// [PedalTrace] 结构与图表），不用改 UI。
///
/// 统计口径与行程一致：排除隧道补段 / 推算点（estimated），避免把推算
/// 速度当成真实加减速。

import 'dart:math' as math;

import 'models.dart';

/// 刹车曲线满量程对应的减速度（m/s²）。
const double kBrakeFullMps2 = 6.0;

/// 开油曲线满量程对应的加速度（m/s²）。
const double kThrottleFullMps2 = 3.0;

/// 判定“刹车点 / 开油点”的曲线阈值（0~1）。
const double kPedalPointThreshold = 0.15;

/// 相邻两个刹车点 / 开油点的最小间隔，过滤 GPS 抖动造成的重复点。
const int kPedalPointMinGapMs = 1500;

/// 绘图最多保留的采样点数（25Hz 长行程抽稀到这里）。
const int kPedalChartMaxPoints = 900;

/// 一个沿赛道累计距离的踏板估算采样。
class PedalSample {
  /// 沿行程的累计距离（米）。
  final double distanceM;
  final int timeMs;
  final double speedMps;

  /// 纵向加速度（m/s²，正=加速，负=减速）。
  final double longAccelMps2;

  /// 刹车估算开度 0~1。
  final double brake;

  /// 开油估算开度 0~1。
  final double throttle;

  const PedalSample({
    required this.distanceM,
    required this.timeMs,
    required this.speedMps,
    required this.longAccelMps2,
    required this.brake,
    required this.throttle,
  });
}

/// 刹车点 / 开油点（沿距离轴的位置）。
class PedalPoint {
  final double distanceM;
  final int timeMs;
  final double speedMps;

  const PedalPoint({
    required this.distanceM,
    required this.timeMs,
    required this.speedMps,
  });
}

/// 一次行程的踏板估算结果。
class PedalTrace {
  /// 全量采样（1Hz~25Hz），用于刹车点/开油点识别与统计。
  final List<PedalSample> samples;

  /// 绘图用抽稀采样（≤[kPedalChartMaxPoints]），避免 25Hz 长行程
  /// 每次重绘都铺几万个点；抽稀保留每个分桶内加速度最大的点。
  final List<PedalSample> drawSamples;

  final List<PedalPoint> brakePoints;
  final List<PedalPoint> throttlePoints;

  const PedalTrace({
    this.samples = const [],
    this.drawSamples = const [],
    this.brakePoints = const [],
    this.throttlePoints = const [],
  });

  bool get hasData => samples.length >= 2;

  double get totalDistanceM => samples.isEmpty ? 0 : samples.last.distanceM;

  /// 刹车曲线占满量程的平均强度（0~1，仅统计刹车片段）。
  double get avgBrakeIntensity {
    final v = samples.where((s) => s.brake > 0).map((s) => s.brake).toList();
    if (v.isEmpty) return 0;
    return v.reduce((a, b) => a + b) / v.length;
  }
}

/// 从 GPS 轨迹点估算刹车 / 开油曲线与刹车点、开油点。
///
/// [points] 为整段行程轨迹（1Hz）；内部只使用未标记 estimated 的点。
/// 少于 3 个有效点时返回空结果，图表显示“暂无”。
PedalTrace computePedalTrace(List<TrackPoint> points) {
  final pts = <TrackPoint>[
    for (final p in points)
      if (!p.estimated) p,
  ];
  if (pts.length < 3) return const PedalTrace();

  final n = pts.length;

  // 累计距离：直接按经纬度球面距离累加，与行程里程口径一致。
  final dist = List<double>.filled(n, 0);
  for (var i = 1; i < n; i++) {
    dist[i] =
        dist[i - 1] +
        haversineM(pts[i - 1].lat, pts[i - 1].lon, pts[i].lat, pts[i].lon);
  }

  // 纵向加速度：时间窗内对 (t, v) 做最小二乘斜率。窗口按实测平均
  // 采样间隔自适应：手机 1Hz → 1.2s；硬件 GNSS 25Hz → 0.4s。
  // 这样 25Hz 下不会被相邻两点的小噪声放大，1Hz 下也有足够的样本。
  final spanMs = (pts.last.timeMs - pts.first.timeMs) / (n - 1);
  final baseWinMs = spanMs <= 0 ? 1000.0 : spanMs;
  final winMs = (baseWinMs * 8).clamp(400.0, 1200.0);
  final accel = List<double>.filled(n, 0);
  var lo = 0;
  var hi = 0;
  for (var i = 0; i < n; i++) {
    final t = pts[i].timeMs.toDouble();
    while (lo < n && pts[lo].timeMs < t - winMs) {
      lo++;
    }
    if (hi < i + 1) hi = i + 1;
    while (hi < n && pts[hi].timeMs <= t + winMs) {
      hi++;
    }
    var m = 0;
    var sT = 0.0;
    var sV = 0.0;
    var sTT = 0.0;
    var sTV = 0.0;
    for (var j = lo; j < hi; j++) {
      final tt = (pts[j].timeMs - t) / 1000.0;
      final vv = pts[j].speed;
      m++;
      sT += tt;
      sV += vv;
      sTT += tt * tt;
      sTV += tt * vv;
    }
    final denom = m * sTT - sT * sT;
    if (m >= 2 && denom.abs() > 1e-9) {
      accel[i] = (m * sTV - sT * sV) / denom;
    }
  }

  final samples = <PedalSample>[];
  final brakePoints = <PedalPoint>[];
  final throttlePoints = <PedalPoint>[];
  var lastBrakeMs = -1 << 40;
  var lastThrottleMs = -1 << 40;
  var prevBrake = 0.0;
  var prevThrottle = 0.0;

  for (var i = 0; i < n; i++) {
    final a = accel[i];
    final brake = (-a / kBrakeFullMps2).clamp(0.0, 1.0);
    final throttle = (a / kThrottleFullMps2).clamp(0.0, 1.0);
    samples.add(
      PedalSample(
        distanceM: dist[i],
        timeMs: pts[i].timeMs,
        speedMps: pts[i].speed,
        longAccelMps2: a,
        brake: brake,
        throttle: throttle,
      ),
    );

    final ts = pts[i].timeMs;
    if (brake >= kPedalPointThreshold &&
        prevBrake < kPedalPointThreshold &&
        ts - lastBrakeMs >= kPedalPointMinGapMs) {
      brakePoints.add(
        PedalPoint(distanceM: dist[i], timeMs: ts, speedMps: pts[i].speed),
      );
      lastBrakeMs = ts;
    }
    if (throttle >= kPedalPointThreshold &&
        prevThrottle < kPedalPointThreshold &&
        ts - lastThrottleMs >= kPedalPointMinGapMs) {
      throttlePoints.add(
        PedalPoint(distanceM: dist[i], timeMs: ts, speedMps: pts[i].speed),
      );
      lastThrottleMs = ts;
    }
    prevBrake = brake;
    prevThrottle = throttle;
  }

  // 刹车点 / 开油点按距离排序（数据本身已递增，这里防御异常时间戳）。
  final byDistance = (PedalPoint a, PedalPoint b) =>
      a.distanceM.compareTo(b.distanceM);
  brakePoints.sort(byDistance);
  throttlePoints.sort(byDistance);

  return PedalTrace(
    samples: samples,
    drawSamples: _decimate(samples, kPedalChartMaxPoints),
    brakePoints: brakePoints,
    throttlePoints: throttlePoints,
  );
}

/// 按分桶取“加速度绝对值最大”的点抽稀，既保留刹车/开油峰值，又把
/// 绘制点数控制在 [maxPoints] 以内（25Hz 跑 20 分钟也不卡）。
List<PedalSample> _decimate(List<PedalSample> src, int maxPoints) {
  if (src.length <= maxPoints) return src;
  final step = src.length / maxPoints;
  final out = <PedalSample>[];
  for (var k = 0; k < maxPoints; k++) {
    final a = (k * step).floor();
    final b = math.min(src.length, ((k + 1) * step).ceil());
    if (a >= b) continue;
    var best = src[a];
    for (var j = a + 1; j < b; j++) {
      if (src[j].longAccelMps2.abs() > best.longAccelMps2.abs()) {
        best = src[j];
      }
    }
    out.add(best);
  }
  return out;
}

/// 把 0~1 的估算值转成百分比整数文本（供图例 / 详情展示）。
String pedalPercent(double v) => '${(v * 100).clamp(0, 100).round()}%';

/// 距离轴刻度文本（米→公里，保留两位；不足 1km 用米）。
String pedalAxisDistance(double meters) => meters >= 1000
    ? '${(meters / 1000).toStringAsFixed(2)}km'
    : '${meters.round()}m';

/// 便于测试/调试：取加速度数组的最大值（绝对值）。
double maxAbsAccel(List<PedalSample> samples) {
  var m = 0.0;
  for (final s in samples) {
    m = math.max(m, s.longAccelMps2.abs());
  }
  return m;
}
