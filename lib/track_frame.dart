/// 赛道坐标系（TrackFrame）纯算法。
///
/// 思路与 TrackLogic Meridian 一致、实现完全独立：先把实测位置从经纬度
/// 投影到赛道的 (s, d) 坐标系——s 为沿中心线的弧长进度，d 为相对中心线
/// 的有符号横向偏移；之后所有走线、一致性、事件标记都基于 s/d，而不是
/// 直接对抖动 GPS 点做比较。
///
/// 边界：
/// - 不修改原始轨迹、不插值伪造位置；投影失败返回 null/低置信度。
/// - 目标是“赛道相对定位稳定”，不是“经纬度厘米级绝对定位”。
/// - 中心线点数 < 2 或长度退化时一律不可用，调用方须回退旧逻辑。
library;

import 'dart:math' as math;

import 'models.dart';
import 'track_timing.dart' show GeoPoint, geoDistanceM;

/// 一个点的赛道坐标投影结果。
typedef TrackFrameSample = ({
  /// 归一化进度，0 = 中心线首点（或 [start]），1 = 绕行一圈回到起点。
  double progress,

  /// 沿中心线累计弧长（米）。
  double sMeters,

  /// 有符号横向偏移（米），正值 = 行进方向左侧。
  double lateralM,

  /// 点到中心线最短距离（米），恒非负。
  double distanceM,

  /// 0~1，离中心线越远越低；调用方可用 0.5 作为可用门槛。
  double confidence,
});

class _LocalSegment {
  final double ax;
  final double ay;
  final double bx;
  final double by;
  final double dx;
  final double dy;
  final double length;
  final double cumulativeStart;

  const _LocalSegment({
    required this.ax,
    required this.ay,
    required this.bx,
    required this.by,
    required this.dx,
    required this.dy,
    required this.length,
    required this.cumulativeStart,
  });
}

/// 把经纬度点投影到一条中心线的 (s, d) 坐标系。
class TrackFrameProjector {
  final List<GeoPoint> centerline;
  final GeoPoint start;
  final double halfWidthM;
  final bool reversed;

  final List<_LocalSegment> _segments = [];
  final double _totalLengthM;
  late final double _startS;

  TrackFrameProjector({
    required this.centerline,
    GeoPoint? startPoint,
    this.halfWidthM = 12.0,
    this.reversed = false,
  })  : start = startPoint ??
            (centerline.isEmpty ? const GeoPoint(0, 0) : centerline.first),
        _totalLengthM = _buildLength(centerline) {
    if (centerline.length < 2 || _totalLengthM <= 0) return;
    final lat0 = centerline.first.lat * math.pi / 180;
    final cosLat = math.cos(lat0).clamp(0.01, 1.0);
    var cumulative = 0.0;
    for (var i = 0; i + 1 < centerline.length; i++) {
      final a = centerline[i];
      final b = centerline[i + 1];
      final ax = (a.lon - centerline.first.lon) * cosLat * 111320;
      final ay = (a.lat - centerline.first.lat) * 110540;
      final bx = (b.lon - centerline.first.lon) * cosLat * 111320;
      final by = (b.lat - centerline.first.lat) * 110540;
      final dx = bx - ax;
      final dy = by - ay;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len <= 1e-6) continue;
      _segments.add(
        _LocalSegment(
          ax: ax,
          ay: ay,
          bx: bx,
          by: by,
          dx: dx,
          dy: dy,
          length: len,
          cumulativeStart: cumulative,
        ),
      );
      cumulative += len;
    }
    _startS = _nearestSegmentS(start);
  }

  double _nearestSegmentS(GeoPoint point) {
    if (_segments.isEmpty) return 0;
    final lat0 = point.lat * math.pi / 180;
    final cosLat = math.cos(lat0).clamp(0.01, 1.0);
    final px = (point.lon - centerline.first.lon) * cosLat * 111320;
    final py = (point.lat - centerline.first.lat) * 110540;
    var bestDistSq = double.infinity;
    var bestS = 0.0;
    for (final seg in _segments) {
      final wx = px - seg.ax;
      final wy = py - seg.ay;
      var t = (wx * seg.dx + wy * seg.dy) / (seg.length * seg.length);
      t = t.clamp(0.0, 1.0);
      final ex = px - (seg.ax + t * seg.dx);
      final ey = py - (seg.ay + t * seg.dy);
      final dSq = ex * ex + ey * ey;
      if (dSq < bestDistSq) {
        bestDistSq = dSq;
        bestS = seg.cumulativeStart + seg.length * t;
      }
    }
    return bestS;
  }

  static double _buildLength(List<GeoPoint> line) {
    if (line.length < 2) return 0;
    var total = 0.0;
    for (var i = 0; i + 1 < line.length; i++) {
      total += geoDistanceM(line[i], line[i + 1]);
    }
    return total;
  }

  bool get isUsable => _segments.isNotEmpty && _totalLengthM > 0;
  double get totalLengthM => _totalLengthM;

  double _wrap01(double v) => ((v % 1.0) + 1.0) % 1.0;

  TrackFrameSample? project(GeoPoint point) {
    if (!isUsable) return null;
    final lat0 = point.lat * math.pi / 180;
    final cosLat = math.cos(lat0).clamp(0.01, 1.0);
    final px = (point.lon - centerline.first.lon) * cosLat * 111320;
    final py = (point.lat - centerline.first.lat) * 110540;

    var bestDistSq = double.infinity;
    _LocalSegment? best;
    double bestT = 0;
    double bestFootX = 0;
    double bestFootY = 0;
    double bestS = 0;

    for (final seg in _segments) {
      final wx = px - seg.ax;
      final wy = py - seg.ay;
      var t = (wx * seg.dx + wy * seg.dy) / (seg.length * seg.length);
      t = t.clamp(0.0, 1.0);
      final fx = seg.ax + t * seg.dx;
      final fy = seg.ay + t * seg.dy;
      final ex = px - fx;
      final ey = py - fy;
      final dSq = ex * ex + ey * ey;
      if (dSq < bestDistSq) {
        bestDistSq = dSq;
        best = seg;
        bestT = t;
        bestFootX = fx;
        bestFootY = fy;
        bestS = seg.cumulativeStart + seg.length * t;
      }
    }
    if (best == null) return null;

    final distance = math.sqrt(bestDistSq);
    // 叉积 >= 0 => 点在行进方向左侧。
    final cross =
        best.dx * (py - bestFootY) - best.dy * (px - bestFootX);
    var lateral = cross / best.length;
    if (reversed) lateral = -lateral;

    final width = halfWidthM <= 0 ? 12.0 : halfWidthM;
    final ratio = distance / (width / 2);
    final confidence = 1.0 / (1.0 + ratio * ratio);
    var progress = _wrap01((bestS - _startS) / _totalLengthM);
    if (centerline.length > 2 &&
        geoDistanceM(centerline.first, centerline.last) < 25 &&
        bestT > 0.98 &&
        best.cumulativeStart + best.length >= _totalLengthM - 1e-6) {
      progress = 1.0;
    }
    return (
      progress: progress,
      sMeters: bestS,
      lateralM: lateral,
      distanceM: distance,
      confidence: confidence,
    );
  }

  /// 为一串时间递增的轨迹点生成投影序列；投影失败的点直接跳过。
  List<({TrackPoint point, TrackFrameSample frame})> projectPoints(
    List<TrackPoint> points,
  ) {
    final out = <({TrackPoint point, TrackFrameSample frame})>[];
    for (final p in points) {
      final f = project(GeoPoint(p.lat, p.lon));
      if (f == null) continue;
      out.add((point: p, frame: f));
    }
    return out;
  }
}

/// 横向走线分桶：用于“这条线跑得稳不稳”。
typedef LateralBucket = ({
  double progress,
  double meanM,
  double stdM,
  int count,
});

/// 按归一化进度把多圈的横向偏移分桶，返回每桶的均值/标准差/样本数。
///
/// 只采用 confidence >= 0.5 的点，避免离场 GPS 把统计带偏。
List<LateralBucket> lateralBuckets(
  TrackFrameProjector projector,
  List<List<TrackPoint>> laps, {
  int bins = 40,
}) {
  if (!projector.isUsable || bins < 2 || laps.isEmpty) return const [];
  final sums = List<double>.filled(bins, 0);
  final sumsSq = List<double>.filled(bins, 0);
  final counts = List<int>.filled(bins, 0);
  for (final lap in laps) {
    for (final s in projector.projectPoints(lap)) {
      if (s.frame.confidence < 0.5) continue;
      final idx = (s.frame.progress * bins).floor().clamp(0, bins - 1);
      sums[idx] += s.frame.lateralM;
      sumsSq[idx] += s.frame.lateralM * s.frame.lateralM;
      counts[idx]++;
    }
  }
  final out = <LateralBucket>[];
  for (var i = 0; i < bins; i++) {
    if (counts[i] == 0) continue;
    final mean = sums[i] / counts[i];
    final variance = counts[i] > 1
        ? (sumsSq[i] / counts[i] - mean * mean).clamp(0.0, double.infinity)
        : 0.0;
    out.add(
      (
        progress: (i + 0.5) / bins,
        meanM: mean,
        stdM: math.sqrt(variance),
        count: counts[i],
      ),
    );
  }
  return out;
}

/// 走线一致性评分：0~100，越高说明多圈走线越集中。
///
/// 只有至少 2 圈、且至少 3 个桶有 >=2 个样本时才给分；标尺为 3 米标准差
/// 对应 0 分。数据不足返回 null，调用方必须显示“数据不足”而不是 0 分。
double? lineConsistencyScore(
  TrackFrameProjector projector,
  List<List<TrackPoint>> laps, {
  int bins = 40,
}) {
  if (laps.length < 2) return null;
  final buckets = lateralBuckets(projector, laps, bins: bins);
  final usable = buckets.where((b) => b.count >= 2).toList();
  if (usable.length < 3) return null;
  final meanStd = usable.map((b) => b.stdM).reduce((a, b) => a + b) /
      usable.length;
  return (100.0 - meanStd / 3.0 * 100.0).clamp(0.0, 100.0);
}

/// 曲率识别出的弯道参考段（不参与官方/现有分段计时）。
typedef DetectedCorner = ({
  double startProgress,
  double apexProgress,
  double endProgress,
  double radiusM,
  bool right,
});

/// 用中心线的离散曲率识别弯道，返回按进度有序的参考段。
///
/// 曲率阈值默认 1/180（半径 <= 180m），相邻弯合并窗口 12 个中心线点。
/// 中心线稀疏（中位 55 点/圈）时只作参考，不冒充官方弯道边界。
List<DetectedCorner> detectCornersByCurvature(
  List<GeoPoint> centerline, {
  double minCurvature = 1 / 180,
  int mergeWindow = 12,
  int maxCorners = 24,
}) {
  if (centerline.length < 8) return const [];
  final lat0 = centerline.first.lat * math.pi / 180;
  final cosLat = math.cos(lat0).clamp(0.01, 1.0);
  final pts = centerline
      .map(
        (p) => OffsetLike(
          (p.lon - centerline.first.lon) * cosLat * 111320,
          (p.lat - centerline.first.lat) * 110540,
        ),
      )
      .toList();
  final n = pts.length;
  final closed = geoDistanceM(centerline.first, centerline.last) < 25;
  final curvature = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    if (!closed && (i == 0 || i == n - 1)) continue;
    final a = pts[(i - 1 + n) % n];
    final b = pts[i];
    final c = pts[(i + 1) % n];
    final d1x = b.x - a.x;
    final d1y = b.y - a.y;
    final d2x = c.x - b.x;
    final d2y = c.y - b.y;
    final l1 = math.sqrt(d1x * d1x + d1y * d1y);
    final l2 = math.sqrt(d2x * d2x + d2y * d2y);
    if (l1 < 1e-6 || l2 < 1e-6) continue;
    final cross = (d1x * d2y - d1y * d2x) / (l1 * l2);
    curvature[i] = cross; // 近似 sin(转角)；符号即转向。
  }

  var total = 0.0;
  final segLen = List<double>.filled(n, 0);
  for (var i = 0; i + 1 < n; i++) {
    final dx = pts[i + 1].x - pts[i].x;
    final dy = pts[i + 1].y - pts[i].y;
    segLen[i] = math.sqrt(dx * dx + dy * dy);
    total += segLen[i];
  }
  if (total <= 0) return const [];
  var cumulative = 0.0;
  final progress = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    progress[i] = cumulative / total;
    if (i + 1 < n) cumulative += segLen[i];
  }

  final active = <int>[];
  for (var i = 0; i < n; i++) {
    if (curvature[i].abs() >= minCurvature) active.add(i);
  }
  final groups = <List<int>>[];
  for (final idx in active) {
    if (groups.isEmpty || idx - groups.last.last > mergeWindow) {
      groups.add([idx]);
    } else {
      groups.last.add(idx);
    }
  }
  final out = <DetectedCorner>[];
  for (final g in groups) {
    if (g.length < 2) continue;
    // 平局时取组中点，避免整圈都是弯时 apex 落在组首导致窗口为空。
    var apex = g[g.length ~/ 2];
    final spansWholeLoop = g.length > n ~/ 2;
    for (final i in g) {
      if (spansWholeLoop && (i == g.first || i == g.last)) continue;
      if (curvature[i].abs() > curvature[apex].abs() + 1e-6) apex = i;
    }
    final radius = 1.0 / math.max(curvature[apex].abs(), 1e-6);
    out.add(
      (
        startProgress: progress[g.first],
        apexProgress: progress[apex],
        endProgress: progress[g.last],
        radiusM: radius.clamp(1.0, 100000.0),
        right: curvature[apex] < 0,
      ),
    );
    if (out.length >= maxCorners) break;
  }
  return out;
}

class OffsetLike {
  final double x;
  final double y;
  const OffsetLike(this.x, this.y);
}

/// 由速度序列识别重刹车事件（减速度 >= [minDecel] m/s²）。
typedef BrakeEvent = ({
  int timeMs,
  double progress,
  double peakDecel,
});

List<BrakeEvent> detectBrakeEvents(
  TrackFrameProjector projector,
  List<TrackPoint> points, {
  double minDecel = 4.0,
}) {
  if (!projector.isUsable || points.length < 3) return const [];
  final out = <BrakeEvent>[];
  var i = 1;
  while (i < points.length) {
    final dt = (points[i].timeMs - points[i - 1].timeMs) / 1000;
    if (dt <= 0 || dt > 1.0) {
      i++;
      continue;
    }
    final decel = (points[i - 1].speed - points[i].speed) / dt;
    if (decel < minDecel || points[i].speed < 3) {
      i++;
      continue;
    }
    var peak = decel;
    var end = i;
    while (end + 1 < points.length) {
      final nextDt =
          (points[end + 1].timeMs - points[end].timeMs) / 1000;
      if (nextDt <= 0 || nextDt > 1.0) break;
      final nextDecel =
          (points[end].speed - points[end + 1].speed) / nextDt;
      if (nextDecel < minDecel) break;
      peak = math.max(peak, nextDecel);
      end++;
    }
    final frame = projector.project(GeoPoint(points[i].lat, points[i].lon));
    if (frame != null && frame.confidence >= 0.5) {
      out.add(
        (
          timeMs: points[i].timeMs,
          progress: frame.progress,
          peakDecel: peak,
        ),
      );
    }
    i = end + 1;
  }
  return out;
}
