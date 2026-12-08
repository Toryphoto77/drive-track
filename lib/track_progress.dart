/// 赛道“位置对齐”（Position-based spatial alignment）纯算法。
///
/// 目标：把不同走线、不同圈速的两圈，从各自的时间轴映射到同一条赛道
/// 中心线弧长轴上，以“赛道进度”而不是“圈内已用毫秒”作比较基准。
///
/// 设计边界：
/// - 不修改原始轨迹点，不产生假点；只输出进度 / 插值结果。
/// - 复用 track_timing.dart 的 centerlineFractionAt（已经是成熟的中心线
///   投影与方向纠正基础），本文件只做归一化起点、反向、跨起终点展开。
/// - 没有中心线、中心线不足 2 点、投影失败或点数不足时一律返回 null，
///   由调用方回退旧的时间对齐，绝不编造幽灵车位置。
library;

import 'dart:math' as math;

import 'models.dart';
import 'track_creation.dart' show GeoPoint;
import 'track_timing.dart' show centerlineFractionAt;

double _wrap01(double v) => ((v % 1.0) + 1.0) % 1.0;

/// 一个轨迹点及其沿中心线的归一化进度（0 = 起终点，1 = 绕一圈回到起终点）。
typedef ProgressPoint = ({double progress, TrackPoint point});

/// 把 [point] 投影到中心线，得到相对 [start] 的归一化赛道进度。
///
/// [reversed] 为 true 时中心线按行车反方向存储，进度按反方向取。
double? trackProgressAt({
  required List<GeoPoint> centerline,
  required GeoPoint start,
  required GeoPoint point,
  bool reversed = false,
}) {
  final f = centerlineFractionAt(centerline, point);
  if (f == null) return null;
  final sf = centerlineFractionAt(centerline, start);
  // centerlineFractionAt 把终点钳到 1；起点就是中心线首点时不要把它
  // 再 wrap 成 0，否则一圈最后一个点会被当成新一圈的起点。
  if (!reversed &&
      sf != null &&
      sf <= 1e-9 &&
      f >= 1.0 - 1e-9) {
    return 1.0;
  }
  var p = sf == null ? f : _wrap01(f - sf);
  if (reversed) p = _wrap01(1.0 - p);
  return p;
}

/// 为一串有序轨迹点生成连续的赛道进度。
///
/// centerlineFractionAt 返回 0~1，过起终点时会从 ~1 跳回 ~0；这里按相邻点
/// 差值做 ±1 圈展开，保证整圈进度单调（0 → 1+）。如果输入点不是按时间
/// 递增或走线大幅倒退，仍会把明显跨圈跳变当作展开处理，不做平滑伪造。
List<ProgressPoint> trackProgressSeries({
  required List<GeoPoint> centerline,
  required GeoPoint start,
  required List<TrackPoint> points,
  bool reversed = false,
}) {
  final out = <ProgressPoint>[];
  double? prev;
  for (final p in points) {
    var progress = trackProgressAt(
      centerline: centerline,
      start: start,
      point: GeoPoint(p.lat, p.lon),
      reversed: reversed,
    );
    if (progress == null) continue;
    if (prev != null) {
      final delta = progress - prev;
      // 负向跳变更可能是“跨过起终点回到 0”（含反向中心线终点也回到 0），
      // 阈值放宽到半圈；正向跳变必须接近整圈，避免把正常半圈步长误展开。
      if (delta < -0.4) {
        progress += 1.0;
      } else if (delta > 0.75) {
        progress -= 1.0;
      }
    }
    out.add((progress: progress, point: p));
    prev = progress;
  }
  return out;
}

double _bearingDeg(double lat1, double lon1, double lat2, double lon2) {
  final meanLat = (lat1 + lat2) / 2 * math.pi / 180;
  final dx = (lon2 - lon1) * math.cos(meanLat);
  final dy = lat2 - lat1;
  if (dx == 0 && dy == 0) return 0;
  var deg = math.atan2(dx, dy) * 180 / math.pi;
  if (deg < 0) deg += 360;
  return deg;
}

({double lat, double lon, double headingDeg})? _interpolate(
  ProgressPoint a,
  ProgressPoint b,
  double progress,
) {
  final span = b.progress - a.progress;
  final f = span <= 0 ? 0.0 : ((progress - a.progress) / span).clamp(0.0, 1.0);
  return (
    lat: a.point.lat + (b.point.lat - a.point.lat) * f,
    lon: a.point.lon + (b.point.lon - a.point.lon) * f,
    headingDeg: _bearingDeg(
      a.point.lat,
      a.point.lon,
      b.point.lat,
      b.point.lon,
    ),
  );
}

/// 参照圈在 [progress] 处的位置与朝向（幽灵车按赛道进度同步）。
///
/// [referencePoints] 必须是已切好的单圈点，按时间递增。返回 null 表示
/// 中心线 / 点不足或投影失败，调用方应回退时间对齐。
({double lat, double lon, double headingDeg})? ghostPositionAtProgress({
  required List<GeoPoint> centerline,
  required GeoPoint start,
  required List<TrackPoint> referencePoints,
  required double progress,
  bool reversed = false,
}) {
  if (centerline.length < 2 || referencePoints.length < 2) return null;
  final series = trackProgressSeries(
    centerline: centerline,
    start: start,
    points: referencePoints,
    reversed: reversed,
  );
  if (series.length < 2) return null;
  if (progress <= series.first.progress) {
    return _interpolate(series[0], series[1], series.first.progress);
  }
  if (progress >= series.last.progress) {
    final n = series.length;
    return _interpolate(series[n - 2], series[n - 1], series.last.progress);
  }
  for (var i = 0; i + 1 < series.length; i++) {
    final a = series[i];
    final b = series[i + 1];
    if (progress >= a.progress && progress <= b.progress) {
      return _interpolate(a, b, progress);
    }
  }
  return null;
}

/// 参照圈在 [progress] 处的圈内已用毫秒（相对首点）。
///
/// 这是“同一个赛道位置慢了 0.2s”这类差值的数据基础：当前圈已用时长
/// 减去同进度参照圈已用时长，而不是减去参照圈的总圈速。
int? referenceElapsedMsAtProgress({
  required List<GeoPoint> centerline,
  required GeoPoint start,
  required List<TrackPoint> referencePoints,
  required double progress,
  bool reversed = false,
}) {
  if (centerline.length < 2 || referencePoints.length < 2) return null;
  final series = trackProgressSeries(
    centerline: centerline,
    start: start,
    points: referencePoints,
    reversed: reversed,
  );
  if (series.length < 2) return null;
  final t0 = series.first.point.timeMs;
  if (progress <= series.first.progress) return 0;
  if (progress >= series.last.progress) {
    return series.last.point.timeMs - t0;
  }
  for (var i = 0; i + 1 < series.length; i++) {
    final a = series[i];
    final b = series[i + 1];
    if (progress >= a.progress && progress <= b.progress) {
      final span = b.progress - a.progress;
      final f = span <= 0 ? 0.0 : ((progress - a.progress) / span).clamp(0.0, 1.0);
      return (a.point.timeMs + (b.point.timeMs - a.point.timeMs) * f - t0)
          .round();
    }
  }
  return null;
}

/// 按赛道位置的实时 Delta（ms）——赛中 Delta 的正确口径。
///
/// 含义：当前圈跑到「当前赛道进度」时已用时长，减去参照圈跑到
/// **同一赛道进度**的已用时长。负值 = 此刻比参照圈快，正值 = 慢。
/// 每个定位点都会更新，因为进度随点变化，不再是分段点才跳变。
///
/// 与分段级 Delta（预测圈 − 最佳圈）的区别：那个只在过 S1/S2 时
/// 变化，段内是常数；本函数逐点连续，回答用户“此刻这个位置我比
/// 上一圈快还是慢”。
///
/// [currentPoints] 当前圈的点（时间递增，至少 2 点）；
/// [referencePoints] 参照圈已切好的单圈点（时间递增，至少 2 点）；
/// 两者都投影到同一条 [centerline]，用 [start] 归一化起点。
/// 任一环节算不出进度（中心线不足 / 投影失败 / 点数不足）返回 null，
/// 调用方须回退到分段级 Delta 或显示占位，绝不编造。
int? positionDeltaMs({
  required List<GeoPoint> centerline,
  required GeoPoint start,
  required List<TrackPoint> currentPoints,
  required List<TrackPoint> referencePoints,
  bool reversed = false,
}) {
  if (centerline.length < 2 ||
      currentPoints.length < 2 ||
      referencePoints.length < 2) {
    return null;
  }
  final curSeries = trackProgressSeries(
    centerline: centerline,
    start: start,
    points: currentPoints,
    reversed: reversed,
  );
  if (curSeries.length < 2) return null;
  final progress = curSeries.last.progress;
  final curT0 = curSeries.first.point.timeMs;
  final curElapsed = (curSeries.last.point.timeMs - curT0).round();
  final refElapsed = referenceElapsedMsAtProgress(
    centerline: centerline,
    start: start,
    referencePoints: referencePoints,
    progress: progress,
    reversed: reversed,
  );
  if (refElapsed == null) return null;
  return curElapsed - refElapsed;
}
