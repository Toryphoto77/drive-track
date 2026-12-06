/// 行程口径与质量检查（纯数据，不读 store、不碰 UI）。
///
/// 两个平均速度必须分开：
/// - 行驶均速 = 实测里程 ÷ 行驶时长（只累计真正在移动的时间）；
/// - 总均速   = 总里程 ÷ 行程总时长（含停车、等灯、休息）。
/// 详情页、分析页共用本文件，避免两处各算一套。
library;

import 'dart:math' as math;

import 'models.dart';
import 'store.dart';

/// 判定“在行驶”的速度门槛（m/s），3.6 km/h。
const double kMovingSpeedThresholdMs = 3.6 / 3.6;

/// 相邻实测点最长计入的间隔（毫秒）。超过视为断点/停车，
/// 不把整段空档算成行驶时间。
const int kMovingGapCapMs = 5000;

/// 行驶时长：逐段判断，只有任一端速度 ≥ 门槛、且间隔合理的段才计入。
/// 推算点不参与（与 maxSpeed / 评分同口径）。
int movingDurationMs(List<TrackPoint> points) {
  var total = 0;
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1];
    final b = points[i];
    if (a.estimated || b.estimated) continue;
    final dt = b.timeMs - a.timeMs;
    if (dt <= 0 || dt > kMovingGapCapMs) continue;
    if (a.speed >= kMovingSpeedThresholdMs ||
        b.speed >= kMovingSpeedThresholdMs) {
      total += dt;
    }
  }
  return total;
}

/// 实测里程（m）：两端实测点的段之和（与 Trip.measuredDistanceM 同口径，
/// 这里接收点列，便于没有 Trip 对象的调用方使用）。
double measuredDistanceM(List<TrackPoint> points) {
  var d = 0.0;
  for (var i = 1; i < points.length; i++) {
    if (points[i].estimated || points[i - 1].estimated) continue;
    d += haversineM(
      points[i - 1].lat,
      points[i - 1].lon,
      points[i].lat,
      points[i].lon,
    );
  }
  return d;
}

/// 行驶均速（km/h）。没有行驶时间时返回 null（不编 0）。
double? movingAverageSpeedKmh(
  List<TrackPoint> points, {
  int? durationOverrideMs,
}) {
  final moving = movingDurationMs(points);
  if (moving <= 0) return null;
  return measuredDistanceM(points) / 1000 / (moving / 3600000.0);
}

/// 总均速（km/h）。总时长为 0 时返回 null。
double? overallAverageSpeedKmh({
  required double distanceM,
  required int durationMs,
}) {
  if (durationMs <= 0) return null;
  return distanceM / 1000 / (durationMs / 3600000.0);
}

/// 评分改进建议：按最弱分项给出可执行动作；没有分项时按扣分原因兜底。
/// 只输出建议，不改分、不编造未发生的扣分。
List<String> scoreSuggestions(Map<String, double> subScores) {
  if (subScores.isEmpty) return const [];
  final entries = subScores.entries.toList()
    ..sort((a, b) => a.value.compareTo(b.value));
  final out = <String>[];
  for (final e in entries) {
    if (e.value >= 90) continue;
    switch (e.key) {
      case '平顺':
        out.add('平顺分偏低：提前松油门、减少急加速与急刹，跟车留更大余量');
        break;
      case '过弯':
        out.add('过弯分偏低：入弯前完成减速，弯中保持油门稳定，出弯再加速');
        break;
      case '速度稳定':
        out.add('速度稳定分偏低：尽量保持匀速，避免频繁加减速');
        break;
      case '配速稳定':
        out.add('配速波动偏大：把每公里配速控制在更小的区间内');
        break;
      case '功率稳定':
        out.add('功率波动偏大：减少忽快忽慢，保持稳定输出');
        break;
      default:
        out.add('${e.key}分偏低：保持更平顺、可预期的驾驶节奏');
    }
    if (out.length >= 2) break;
  }
  return out;
}

/// 评分趋势：与同模式最近一条（不含自己）比较，返回差值；无参照返回 null。
double? scoreTrendDelta(double score, List<TripMeta> sameModeMetas) {
  if (sameModeMetas.isEmpty) return null;
  final prev = sameModeMetas.first.score;
  if (prev <= 0 || score <= 0) return null;
  return score - prev;
}

/// 轨道点级质量检查：把“数据可靠性”落成可读结论。
enum TripQualityLevel { good, fair, poor }

class TripQualityReport {
  /// 推算点数量。
  final int estimatedPoints;

  /// 推算里程（m）。
  final double estimatedDistanceM;

  /// 水平精度 > 50 m 的点数。
  final int lowAccuracyPoints;

  /// 无有效海拔（altValid=false）的实测点数。
  final int missingAltitudePoints;

  /// 相邻实测点间隔 > 10 秒的断点数量。
  final int gapCount;

  /// 低精度点占比（0–1）。
  final double lowAccuracyRatio;

  final TripQualityLevel level;

  /// 可直接展示给用户的结论（中文，UI 层按需翻译）。
  final List<String> notes;

  const TripQualityReport({
    required this.estimatedPoints,
    required this.estimatedDistanceM,
    required this.lowAccuracyPoints,
    required this.missingAltitudePoints,
    required this.gapCount,
    required this.lowAccuracyRatio,
    required this.level,
    required this.notes,
  });

  bool get hasWarnings => notes.isNotEmpty && level != TripQualityLevel.good;
}

/// 行程结束/详情页共用：只看实测点与推算段，不做任何修正。
TripQualityReport assessTripQuality(Trip trip) {
  final pts = trip.points;
  var estimated = 0;
  var lowAcc = 0;
  var missingAlt = 0;
  var gaps = 0;
  var measured = 0;
  int? prevMs;
  for (var i = 0; i < pts.length; i++) {
    final p = pts[i];
    if (p.estimated) {
      estimated++;
      continue;
    }
    measured++;
    if (p.hAcc.isFinite && p.hAcc > 50 && p.hAcc < 900) lowAcc++;
    if (!p.altValid) missingAlt++;
    if (prevMs != null && p.timeMs - prevMs > 10000) gaps++;
    prevMs = p.timeMs;
  }
  final estDist = trip.estimatedDistanceM;
  final lowRatio = measured == 0 ? 0.0 : lowAcc / measured;
  final notes = <String>[];
  if (estimated > 0) {
    notes.add(
      '含 ${(estDist / 1000).toStringAsFixed(1)} km 推算段（$estimated 个点），'
      '地图上为虚线，不计入评分与最高速度',
    );
  }
  if (lowRatio >= 0.25) {
    notes.add('低精度定位占 ${(lowRatio * 100).round()}%，轨迹可能有偏移');
  }
  if (missingAlt > 0) {
    notes.add('$missingAlt 个点缺少有效海拔，爬升统计仅基于有海拔的点');
  }
  if (gaps > 0) {
    notes.add('$gaps 处定位断点超过 10 秒，建议检查后台权限与信号');
  }
  final level = notes.isEmpty
      ? TripQualityLevel.good
      : ((estimated > 0 && estDist > 500) || lowRatio >= 0.4 || gaps >= 3)
      ? TripQualityLevel.poor
      : TripQualityLevel.fair;
  return TripQualityReport(
    estimatedPoints: estimated,
    estimatedDistanceM: estDist,
    lowAccuracyPoints: lowAcc,
    missingAltitudePoints: missingAlt,
    gapCount: gaps,
    lowAccuracyRatio: lowRatio,
    level: level,
    notes: notes,
  );
}

/// 首尾各截掉 [radiusM] 米（分享隐私用）。找不到足够长的段时返回空列表，
/// 调用方应回落到原轨迹而不是画一条假线。
List<TrackPoint> trimEndsByDistance(List<TrackPoint> points, double radiusM) {
  if (points.length < 2 || radiusM <= 0) return const [];
  var head = 0;
  var acc = 0.0;
  while (head < points.length - 1 && acc < radiusM) {
    acc += haversineM(
      points[head].lat,
      points[head].lon,
      points[head + 1].lat,
      points[head + 1].lon,
    );
    head++;
  }
  var tail = points.length - 1;
  acc = 0;
  while (tail > 0 && acc < radiusM) {
    acc += haversineM(
      points[tail].lat,
      points[tail].lon,
      points[tail - 1].lat,
      points[tail - 1].lon,
    );
    tail--;
  }
  if (tail - head < 2) return const [];
  return points.sublist(head, tail + 1);
}

/// 95 分位速度（km/h），用于结论卡“常用速度”而不是最高速度。
double percentileSpeedKmh(List<TrackPoint> points, {double p = 0.95}) {
  final speeds = points
      .where((e) => !e.estimated && e.speed.isFinite && e.speed > 0)
      .map((e) => e.speed * 3.6)
      .toList()
    ..sort();
  if (speeds.isEmpty) return 0;
  final i = ((speeds.length - 1) * p.clamp(0.0, 1.0)).round();
  return speeds[i];
}

/// 速度标准差（km/h，行驶点），用于结论卡描述节奏稳定性。
double speedStdDevKmh(List<TrackPoint> points) {
  final speeds = points
      .where((e) => !e.estimated && e.speed >= kMovingSpeedThresholdMs)
      .map((e) => e.speed * 3.6)
      .toList();
  if (speeds.length < 2) return 0;
  final mean = speeds.reduce((a, b) => a + b) / speeds.length;
  final sq = speeds.fold<double>(0, (a, v) => a + (v - mean) * (v - mean));
  return math.sqrt(sq / speeds.length);
}
