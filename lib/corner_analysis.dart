import 'dart:math' as math;

import 'models.dart';

/// 弯角分析：只从已有轨迹点算，不依赖 IMU 标定。
///
/// 方法：用三点外接圆半径估算局部曲率，半径小于阈值且持续若干采样点
/// 的连续段视为弯；再按航向角净变化量过滤掉直道抖动与变道。
/// 每弯给出入弯 / 弯心 / 出弯速度、最短速度、最大横向 G、弯长、走线跨度。
///
/// 横向 G 口径（诚实标注，不当 0）：
/// - 有已标定传感器的点：取实测 latG 的最大绝对值；
/// - 未标定（GPS-only）时：按 v·ω 估算（速度 × 航向角速度 / 9.80665），
///   标记 [CornerAnalysis.lateralGEstimated] = true，界面写“GPS 估算”；
///   两条都没有才为 null（界面显示“—”）。
///   标定与否不影响弯角识别与其余字段，只影响横向 G 的来源。
///
/// 适配 1Hz GPS：曲率半径优先用相邻三点（跨度最短、贴合弯内），
/// 相邻点法失效时再退回跨 2 点，避免三点跨出弯道把半径算大导致漏检。
/// 数据不足时返回空列表，界面显示“数据不足”，绝不补造弯角。
enum CornerDirection { left, right }

class CornerAnalysis {
  const CornerAnalysis({
    required this.index,
    required this.direction,
    required this.entryIndex,
    required this.apexIndex,
    required this.exitIndex,
    required this.entryKmh,
    required this.apexKmh,
    required this.exitKmh,
    required this.minKmh,
    required this.durationMs,
    required this.lengthM,
    required this.lineSpanM,
    required this.apexDistanceM,
    this.maxLateralG,
    this.lateralGEstimated = false,
  });

  /// 从 1 开始的弯序（按出现顺序）。
  final int index;
  final CornerDirection direction;

  /// 在传入点列表里的下标。
  final int entryIndex;
  final int apexIndex;
  final int exitIndex;

  final double entryKmh;
  final double apexKmh;
  final double exitKmh;
  final double minKmh;
  final int durationMs;
  final double lengthM;

  /// 走线跨度：弯内轨迹点相对入弯—出弯连线的最大垂距（米），
  /// 反映实际走线有多宽，不是赛道宽度。
  final double lineSpanM;

  /// 弯心距切片起点的累计距离（米）。
  final double apexDistanceM;

  /// 最大横向 G；无标定传感器且 GPS 估算不出时为 null
  /// （界面显示“—”，不当 0）。
  final double? maxLateralG;

  /// [maxLateralG] 是否来自 GPS 估算（v·ω），true 时界面须标注
  /// “GPS 估算”，不得冒充传感器实测。
  final bool lateralGEstimated;
}

/// 识别弯角。参数默认值针对 1Hz 轨迹点，可按数据源调整。
List<CornerAnalysis> analyzeCorners(
  List<TrackPoint> points, {
  double maxRadiusM = 120,
  double minSpeedMps = 2.5,
  double minTurnDeg = 12,
  int minSamples = 2,
  int maxCorners = 60,
}) {
  if (points.length < 5) return const [];

  // 累计距离（米）。
  final dists = List<double>.filled(points.length, 0);
  for (var i = 1; i < points.length; i++) {
    dists[i] =
        dists[i - 1] +
        _haversineM(
          points[i - 1].lat,
          points[i - 1].lon,
          points[i].lat,
          points[i].lon,
        );
  }

  // 逐点航向（由相邻实测位置算，不用 GPS 上报的 bearing：低速时
  // bearing 常为 0 或抖动，位置差分更稳）。courses[i] = i → i+1 的方位。
  final courses = <double>[
    for (var i = 0; i < points.length - 1; i++)
      _courseFromPositions(points[i], points[i + 1]),
  ];

  // 候选点：曲率半径足够小，且速度不为零。
  // 先试相邻三点（跨度 30m 量级，贴合弯内）；失效或半径偏大时
  // 再试跨 2 点（跨度 60m 量级，抑制 GPS 抖动）。取两者较小半径。
  final candidates = <int>[];
  for (var i = 1; i < points.length - 1; i++) {
    final p = points[i];
    if (p.speed < minSpeedMps) continue;
    double? best;
    final r1 = _circleRadiusM(points[i - 1], p, points[i + 1]);
    if (i >= 2 && i + 2 < points.length) {
      final r2 = _circleRadiusM(points[i - 2], p, points[i + 2]);
      best = r1 == null ? r2 : (r2 == null ? r1 : math.min(r1, r2));
    } else {
      best = r1;
    }
    if (best != null && best <= maxRadiusM) candidates.add(i);
  }
  if (candidates.isEmpty) return const [];

  // 聚类：索引间隔 <= 3 视为同一个弯。
  final clusters = <List<int>>[];
  var current = <int>[candidates.first];
  for (var i = 1; i < candidates.length; i++) {
    if (candidates[i] - candidates[i - 1] <= 3) {
      current.add(candidates[i]);
    } else {
      clusters.add(current);
      current = <int>[candidates[i]];
    }
  }
  clusters.add(current);

  final corners = <CornerAnalysis>[];
  for (final cluster in clusters) {
    if (cluster.length < minSamples) continue;
    final start = cluster.first;
    final end = cluster.last;

    // 航向变化：累加弯内相邻航向差（整圈弯/连续弯也能体现），同时
    // 统计方向一致性——GPS 抖动的半径偶尔会掉进阈值，但航向差方向
    // 会来回跳。要求 ≥70% 的步进同向，滤掉直道上的假弯。
    final fromIdx = start > 0 ? start - 1 : 0;
    final toIdx = end < courses.length ? end : courses.length - 1;
    var turn = 0.0;
    var steps = 0;
    var sameSign = 0;
    double? dominantSign;
    for (var i = math.max(1, fromIdx + 1); i <= toIdx; i++) {
      final d = _bearingDelta(courses[i - 1], courses[i]);
      turn += d;
      if (d.abs() < 1.0) continue;
      steps++;
      dominantSign ??= d.sign;
      if (d.sign == dominantSign) sameSign++;
    }
    if (turn.abs() < minTurnDeg) continue;
    if (steps >= 2 && sameSign * 10 < steps * 7) continue;

    var apex = start;
    for (var i = start; i <= end; i++) {
      if (points[i].speed < points[apex].speed) apex = i;
    }
    final entryIdx = start > 0 ? start - 1 : start;
    final exitIdx = end + 1 < points.length ? end + 1 : end;

    // 横向 G：优先传感器实测（只认已标定点）。
    double? maxLat;
    for (var i = start; i <= end; i++) {
      final p = points[i];
      if (!p.calibrated) continue;
      final v = p.latG.abs();
      if (maxLat == null || v > maxLat) maxLat = v;
    }
    // 未标定时按 v·ω 估算（a = 速度 × 航向角速度），标“GPS 估算”。
    var latEstimated = false;
    if (maxLat == null) {
      double? est;
      for (var i = start; i <= end; i++) {
        if (i < 1 || i + 1 >= points.length || i >= courses.length) continue;
        // 航向差 courses[i-1] → courses[i] 跨半个采样间隔，
        // 对应时间 = (t[i+1] − t[i-1]) / 2。
        final dtSec = (points[i + 1].timeMs - points[i - 1].timeMs) / 2000.0;
        if (dtSec <= 0) continue;
        final dRad =
            _bearingDelta(courses[i - 1], courses[i]) * math.pi / 180;
        final a = (points[i].speed * dRad / dtSec).abs() / 9.80665;
        if (a.isFinite && (est == null || a > est)) est = a;
      }
      if (est != null && est > 0.05) {
        // 估算值封顶 2.5g：GPS 航向噪声偶尔会算出离谱值。
        maxLat = math.min(est, 2.5);
        latEstimated = true;
      }
    }

    corners.add(
      CornerAnalysis(
        index: corners.length + 1,
        direction: turn >= 0 ? CornerDirection.right : CornerDirection.left,
        entryIndex: entryIdx,
        apexIndex: apex,
        exitIndex: exitIdx,
        entryKmh: points[entryIdx].speed * 3.6,
        apexKmh: points[apex].speed * 3.6,
        exitKmh: points[exitIdx].speed * 3.6,
        minKmh:
            points
                .sublist(start, end + 1)
                .map((p) => p.speed)
                .reduce(math.min) *
            3.6,
        durationMs: points[end].timeMs - points[start].timeMs,
        lengthM: dists[end] - dists[start],
        lineSpanM: _lineSpanM(points, dists, entryIdx, exitIdx),
        apexDistanceM: dists[apex],
        maxLateralG: maxLat,
        lateralGEstimated: latEstimated,
      ),
    );
    if (corners.length >= maxCorners) break;
  }
  return corners;
}

/// 三点外接圆半径；三点退化共线 / 距离过近时返回 null。
double? _circleRadiusM(TrackPoint a, TrackPoint b, TrackPoint c) {
  final ab = _haversineM(a.lat, a.lon, b.lat, b.lon);
  final bc = _haversineM(b.lat, b.lon, c.lat, c.lon);
  final ca = _haversineM(c.lat, c.lon, a.lat, a.lon);
  if (ab < 0.5 || bc < 0.5 || ca < 0.5) return null;
  final s = (ab + bc + ca) / 2;
  final areaSq = s * (s - ab) * (s - bc) * (s - ca);
  if (areaSq <= 1e-9) return null;
  final area = math.sqrt(areaSq);
  if (area <= 1e-6) return null;
  return (ab * bc * ca) / (4 * area);
}

/// 走线跨度：入弯点到出弯点连线，弯内各点到该连线的最大垂距（米）。
double _lineSpanM(
  List<TrackPoint> points,
  List<double> dists,
  int entry,
  int exit,
) {
  if (exit - entry < 2) return 0;
  final origin = points[entry];
  final cosLat = math.cos(origin.lat * math.pi / 180);
  double x(TrackPoint p) => (p.lon - origin.lon) * 111320 * cosLat;
  double y(TrackPoint p) => (p.lat - origin.lat) * 110540;
  final ex = x(points[exit]);
  final ey = y(points[exit]);
  final chord = math.sqrt(ex * ex + ey * ey);
  if (chord < 1) return 0;
  var maxDev = 0.0;
  for (var i = entry + 1; i < exit; i++) {
    final px = x(points[i]);
    final py = y(points[i]);
    final dev = (px * ey - py * ex).abs() / chord;
    if (dev > maxDev) maxDev = dev;
  }
  return maxDev;
}

/// 由相邻两点位置算出的方位角（0~360，正北 0、顺时针）。
double _courseFromPositions(TrackPoint a, TrackPoint b) {
  final dLat = b.lat - a.lat;
  final dLon = (b.lon - a.lon) * math.cos((a.lat + b.lat) / 2 * math.pi / 180);
  if (dLat.abs() < 1e-12 && dLon.abs() < 1e-12) return 0;
  final deg = math.atan2(dLon, dLat) * 180 / math.pi;
  return (deg + 360) % 360;
}

double _bearingDelta(double from, double to) {
  var d = to - from;
  while (d > 180) {
    d -= 360;
  }
  while (d < -180) {
    d += 360;
  }
  return d;
}

/// 两点的球面距离（米）。
double _haversineM(double lat1, double lon1, double lat2, double lon2) {
  const earth = 6371000.0;
  final dLat = (lat2 - lat1) * math.pi / 180;
  final dLon = (lon2 - lon1) * math.pi / 180;
  final a =
      math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1 * math.pi / 180) *
          math.cos(lat2 * math.pi / 180) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return earth * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
}
