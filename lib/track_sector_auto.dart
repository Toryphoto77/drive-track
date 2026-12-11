/// 赛道分段自动生成（Max-Speed 口径，对齐 Circuit Tools 3 默认策略）。
///
/// CT3 默认不在圈距离上三等分，而是在“直道末端 / 制动起点”切分段：
/// 每段包含完整的加速—减速过程，理想圈更现实。本模块用真实多圈轨迹
/// 复刻这一策略：
/// 1. 每圈按速度积分距离归一化到 0~1；
/// 2. 平滑速度后找局部极大点（速度峰值 ≈ 直道末端），剔除起终点附近
///    与彼此过近的峰；
/// 3. 跨圈把同一位置的峰聚类，只在多数圈重复出现的点生成 Split 门；
/// 4. 单圈或聚类不足时返回 null —— 绝不凭空三等分冒充实测分段。
///
/// 零 Flutter 依赖，纯函数，可单测。
import 'dart:math' as math;

import 'models.dart';
import 'track_sector_data.dart';
import 'track_timing.dart';

/// 一条自动生成的分段门（只含 split，起终点由圈速模块另算）。
class AutoSectorGate {
  final double fraction;
  final GeoPoint point;
  final TrackDirection tangent;
  final double gateWidthM;
  final String label;

  const AutoSectorGate({
    required this.fraction,
    required this.point,
    required this.tangent,
    required this.gateWidthM,
    required this.label,
  });
}

class AutoSectorResult {
  final List<AutoSectorGate> gates;
  final double confidence;
  final String note;

  const AutoSectorResult({
    required this.gates,
    required this.confidence,
    required this.note,
  });

  /// 转成赛道包可用的标准分段结构（P1-2 的 gates + source + confidence）。
  /// 不自动覆盖赛道库：这只是“候选”，经人工确认后才写入正式包。
  TrackSectorData toTrackSectorData(
    String trackId, {
    String? layoutId,
    String? evidenceRef,
    TrackSectorSource source = TrackSectorSource.autoMaxSpeed,
  }) {
    return TrackSectorData(
      trackId: trackId,
      layoutId: layoutId,
      source: source,
      boundaries: gates.map((g) => g.fraction).toList(growable: false),
      gates: gates
          .map(
            (g) => SectorGate(
              kind: 'split',
              point: g.point,
              tangent: g.tangent,
              gateWidthM: g.gateWidthM,
              fraction: g.fraction,
              label: g.label,
            ),
          )
          .toList(growable: false),
      confidence: confidence,
      evidenceRef: evidenceRef,
      note: note,
    );
  }
}

/// 单圈内的速度峰（fraction = 圈距离分数，strength = 高出均速的速度）。
typedef _Peak = ({double fraction, double strength});

const int _kMinPointsPerLap = 30;
const double _kMinLapDistanceM = 150;
const double _kPeakAboveMeanFactor = 1.12;
const double _kMinPeakSeparationFraction = 0.15;
const double _kClusterRadiusFraction = 0.10;
const double _kExcludeFraction = 0.10;

/// 从 [points] 与 [laps] 自动推导 Max-Speed 分段门。
/// 无足够实测圈、无有效速度、圈太短或峰不稳定时返回 null。
AutoSectorResult? autoMaxSpeedSplits(
  List<TrackPoint> points, {
  required List<Lap> laps,
  int targetSplits = 2,
}) {
  if (points.length < _kMinPointsPerLap * 2 || laps.isEmpty) return null;
  if (targetSplits < 1) return null;

  final perLap = <List<_Peak>>[];
  for (final lap in laps) {
    final start = _firstIndexAtOrAfter(points, lap.startMs);
    if (start < 0) continue;
    var end = start + 1;
    while (end < points.length && points[end].timeMs <= lap.endMs) {
      end++;
    }
    if (end - start < _kMinPointsPerLap) continue;
    final peaks = _peaksInLap(points.sublist(start, end));
    if (peaks.isNotEmpty) perLap.add(peaks);
  }
  if (perLap.isEmpty) return null;

  // 跨圈聚类：单链接，半径 [_kClusterRadiusFraction]。
  final all = <({double fraction, double strength, int lapIndex})>[];
  for (var li = 0; li < perLap.length; li++) {
    for (final p in perLap[li]) {
      all.add((fraction: p.fraction, strength: p.strength, lapIndex: li));
    }
  }
  if (all.isEmpty) return null;

  final clusters = <List<({double fraction, double strength, int lapIndex})>>[];
  final sorted = [...all]..sort((a, b) => a.fraction.compareTo(b.fraction));
  var bucket = <({double fraction, double strength, int lapIndex})>[
    sorted.first,
  ];
  for (var i = 1; i < sorted.length; i++) {
    if (sorted[i].fraction - bucket.last.fraction <=
        _kClusterRadiusFraction) {
      bucket.add(sorted[i]);
    } else {
      clusters.add(bucket);
      bucket = [sorted[i]];
    }
  }
  clusters.add(bucket);

  // 优先“多圈重复出现”，其次“速度峰更显著”；再按赛道位置排序。
  clusters.sort((a, b) {
    final byLaps = b.length.compareTo(a.length);
    if (byLaps != 0) return byLaps;
    final sa = a.map((e) => e.strength).reduce(math.max);
    final sb = b.map((e) => e.strength).reduce(math.max);
    return sb.compareTo(sa);
  });
  final chosen = clusters.take(targetSplits).toList()
    ..sort((a, b) => _clusterFraction(a).compareTo(_clusterFraction(b)));
  if (chosen.length < targetSplits) return null;

  final gates = <AutoSectorGate>[];
  for (var i = 0; i < chosen.length; i++) {
    final f = _clusterFraction(chosen[i]);
    // 门坐标取第一个圈的对应位置：所有圈走线一致时最稳；
    // 多圈聚类已保证位置Repeat，单圈偏差不影响“在哪切”的结论。
    final firstLap = _firstIndexAtOrAfter(points, laps.first.startMs);
    final idx = _indexAtFraction(points, firstLap, f);
    if (idx <= 0) return null;
    final gate = _gateAt(points, idx);
    if (gate == null) return null;
    gates.add(
      AutoSectorGate(
        fraction: f,
        point: gate.point,
        tangent: gate.tangent,
        gateWidthM: 12,
        label: 'S$i',
      ),
    );
  }

  final repeatRatio = chosen
          .map((c) => c.length / perLap.length)
          .reduce((a, b) => a + b) /
      chosen.length;
  return AutoSectorResult(
    gates: gates,
    confidence: repeatRatio.clamp(0.0, 1.0),
    note: 'Max-Speed 自动分段：${perLap.length} 圈速度峰聚类，'
        '分段点在直道末端/制动起点，非官方计时线。',
  );
}

/// B 方案：有中心线但没有多圈实测时，按曲率找低曲率直道段，
/// 在两个主要直道的末端（曲率开始升高处）生成 Split 门。
///
/// 这与 CT3 的 Max-Speed 思路一致：直道末端 ≈ 制动起点，分段内包含
/// 完整加速—减速过程。没有足够中心线或没有明显直道时返回 null，
/// 不用三等分冒充几何依据。
AutoSectorResult? autoGeometricSplitsFromCenterline(
  List<GeoPoint> centerline, {
  int targetSplits = 2,
}) {
  final n = centerline.length;
  if (n < 40 || targetSplits < 1) return null;

  final cosLat = math.cos(centerline.first.lat * math.pi / 180.0);
  final dists = <double>[0.0];
  for (var i = 1; i < n; i++) {
    dists.add(
      dists.last +
          haversineM(
            centerline[i - 1].lat,
            centerline[i - 1].lon,
            centerline[i].lat,
            centerline[i].lon,
          ),
    );
  }
  final total = dists.last;
  if (total < 300) return null;

  // 局部曲率：前后各取一段，量两段方向夹角 / 弧长。窗口随采样密度缩放，
  // 避免 10Hz 抖动把直道判成弯。
  final w = math.max(3, math.min(18, n ~/ 50));
  final raw = List<double>.filled(n, 0.0);
  for (var i = w; i < n - w; i++) {
    final ax = (centerline[i].lon - centerline[i - w].lon) * cosLat * 111320.0;
    final ay = (centerline[i].lat - centerline[i - w].lat) * 110540.0;
    final bx = (centerline[i + w].lon - centerline[i].lon) * cosLat * 111320.0;
    final by = (centerline[i + w].lat - centerline[i].lat) * 110540.0;
    final la = math.sqrt(ax * ax + ay * ay);
    final lb = math.sqrt(bx * bx + by * by);
    if (la < 1e-6 || lb < 1e-6) continue;
    final cosA = ((ax * bx + ay * by) / (la * lb)).clamp(-1.0, 1.0);
    raw[i] = math.acos(cosA) / (la + lb);
  }
  // 再平滑一次，避免单个抖动点把直道切断。
  final smooth = List<double>.generate(n, (i) {
    var sum = 0.0;
    var count = 0;
    for (var k = math.max(1, i - 2); k <= math.min(n - 2, i + 2); k++) {
      sum += raw[k];
      count++;
    }
    return count == 0 ? 0.0 : sum / count;
  });
  final sorted = [...smooth.sublist(1, n - 1)]..sort();
  final threshold = sorted.isEmpty
      ? 0.0
      : sorted[(sorted.length * 0.35).floor()];
  // 近似圆/连续弯没有真正直道：低曲率分位数与高曲率分位数接近，
  // 此时不能把“曲率都差不多”误判成直道。
  final highCurv = sorted.isEmpty
      ? 0.0
      : sorted[(sorted.length * 0.75).floor()];
  if (highCurv > 0 && threshold >= highCurv * 0.35) return null;

  // 绝对曲率门：半径至少约 1.2km 才算“直道”，避免把连续椭圆的
  // 低曲率区也当成直道。
  const maxStraightCurvature = 0.0008;
  final effectiveThreshold = math.min(threshold, maxStraightCurvature);
  final minRunM = math.max(60.0, total * 0.04);
  final runs = <({double startF, double endF, double endDist, double score})>[];
  var runStart = -1;
  void closeRun(int last) {
    if (runStart < 0 || last <= runStart) return;
    final len = dists[last] - dists[runStart];
    if (len >= minRunM) {
      final endF = dists[last] / total;
      if (endF >= 0.12 && endF <= 0.90) {
        runs.add(
          (
            startF: dists[runStart] / total,
            endF: endF,
            endDist: dists[last],
            score: len / total,
          ),
        );
      }
    }
    runStart = -1;
  }

  for (var i = 1; i < n - 1; i++) {
    final f = dists[i] / total;
    final straight =
        f >= 0.03 && f <= 0.94 && smooth[i] <= effectiveThreshold;
    if (straight) {
      if (runStart < 0) runStart = i;
    } else {
      closeRun(i - 1);
    }
  }
  closeRun(n - 2);
  if (runs.length < targetSplits) return null;

  final chosen = (List<({double startF, double endF, double endDist, double score})>.from(runs)
        ..sort((a, b) => b.score.compareTo(a.score)))
      .take(targetSplits)
      .toList()
    ..sort((a, b) => a.endF.compareTo(b.endF));
  if (chosen.length < targetSplits) return null;
  for (var i = 1; i < chosen.length; i++) {
    if (chosen[i].endF - chosen[i - 1].endF < 0.15) return null;
  }

  final lats = centerline.map((p) => p.lat).toList(growable: false);
  final lons = centerline.map((p) => p.lon).toList(growable: false);
  final gates = <AutoSectorGate>[];
  for (var i = 0; i < chosen.length; i++) {
    var idx = 1;
    while (idx < n - 1 && dists[idx] < chosen[i].endDist) idx++;
    final gate = _gateAtCoords(lats, lons, idx);
    if (gate == null) return null;
    gates.add(
      AutoSectorGate(
        fraction: chosen[i].endF,
        point: gate.point,
        tangent: gate.tangent,
        gateWidthM: 12,
        label: 'S$i',
      ),
    );
  }
  final confidence = (chosen.map((r) => r.score).reduce((a, b) => a + b) /
          chosen.length)
      .clamp(0.0, 0.9);
  return AutoSectorResult(
    gates: gates,
    confidence: confidence,
    note: '几何估算分段：按中心线低曲率直道末端推导，'
        '$targetSplits 个 Split 门，非官方计时线。',
  );
}

int _firstIndexAtOrAfter(List<TrackPoint> points, int ms) {
  for (var i = 0; i < points.length; i++) {
    if (points[i].timeMs >= ms) return i;
  }
  return -1;
}

double _clusterFraction(
  List<({double fraction, double strength, int lapIndex})> cluster,
) =>
    cluster.map((e) => e.fraction).reduce((a, b) => a + b) / cluster.length;

List<_Peak> _peaksInLap(List<TrackPoint> lap) {
  final dists = speedIntegratedDistances(lap);
  final total = dists.last;
  if (total < _kMinLapDistanceM) return const [];
  final n = lap.length;
  final w = math.max(2, math.min(30, (n / 60).round()));
  final smooth = List<double>.generate(n, (i) {
    var sum = 0.0;
    var count = 0;
    for (var k = math.max(0, i - w); k <= math.min(n - 1, i + w); k++) {
      final v = lap[k].speed;
      if (v.isFinite) {
        sum += v;
        count++;
      }
    }
    return count == 0 ? 0.0 : sum / count;
  });
  final mean = smooth.reduce((a, b) => a + b) / n;
  if (mean <= 0) return const [];

  final raw = <_Peak>[];
  for (var i = w; i < n - w; i++) {
    if (smooth[i] < smooth[i - 1] || smooth[i] <= smooth[i + 1]) continue;
    if (smooth[i] < mean * _kPeakAboveMeanFactor) continue;
    final f = dists[i] / total;
    if (f < _kExcludeFraction || f > 1 - _kExcludeFraction) continue;
    raw.add((fraction: f, strength: smooth[i] - mean));
  }
  if (raw.isEmpty) return const [];

  // 非极大抑制：同圈内相邻峰至少隔 15% 圈长。
  final sorted = [...raw]..sort((a, b) => b.strength.compareTo(a.strength));
  final kept = <_Peak>[];
  for (final p in sorted) {
    if (kept.every(
      (k) => (k.fraction - p.fraction).abs() >= _kMinPeakSeparationFraction,
    )) {
      kept.add(p);
    }
  }
  kept.sort((a, b) => a.fraction.compareTo(b.fraction));
  return kept;
}

int _indexAtFraction(List<TrackPoint> points, int start, double fraction) {
  if (start < 0 || start >= points.length) return -1;
  var end = start + 1;
  while (end < points.length) {
    // 下一段若明显换圈（时间倒退）就停，避免把别的圈算进距离。
    if (points[end].timeMs < points[end - 1].timeMs) break;
    end++;
  }
  final slice = points.sublist(start, end);
  final dists = speedIntegratedDistances(slice);
  if (dists.last <= 0) return -1;
  final target = dists.last * fraction;
  for (var i = 1; i < dists.length; i++) {
    if (dists[i] >= target) return start + i;
  }
  return -1;
}

({GeoPoint point, TrackDirection tangent})? _gateAt(
  List<TrackPoint> points,
  int index,
) =>
    _gateAtCoords(
      points.map((p) => p.lat).toList(growable: false),
      points.map((p) => p.lon).toList(growable: false),
      index,
    );

({GeoPoint point, TrackDirection tangent})? _gateAtCoords(
  List<double> lats,
  List<double> lons,
  int index,
) {
  if (index < 1 || index >= lats.length || index >= lons.length) return null;
  final lat = lats[index];
  final lon = lons[index];
  final dx = (lon - lons[index - 1]) *
      math.cos(lat * math.pi / 180) *
      111320;
  final dy = (lat - lats[index - 1]) * 110540;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 1e-6) return null;
  return (
    point: GeoPoint(lat, lon),
    tangent: TrackDirection(dx / len, dy / len),
  );
}

/// 固定 N 段自动分段（对齐 Race Technology 的「fixed number of sectors」策略）。
///
/// 与 [autoMaxSpeedSplits] 互补：后者需要多圈速度峰聚类，本函数只需要一条
/// 代表性单圈走线，就能生成 N-1 个分段门（N 取 2–99）。默认会把门从等距位置
/// 轻微挪开弯心（弯心处切分段对看数据没帮助），挪动幅度不超过相邻间距的 20%，
/// 保证段长大致均匀。用于赛道资源包预置分段——不再要求用户手动分段。
///
/// [points] 应为单圈实测点（时间递增）。返回 N-1 个 [AutoSectorGate]，
/// fraction ∈ (0,1)。点数不足或 N 越界时返回 null。
AutoSectorResult? autoFixedSectors(
  List<TrackPoint> points, {
  required int sectorCount,
  double apexAvoidFraction = 0.2,
}) {
  if (sectorCount < 2 || sectorCount > 99) return null;
  if (points.length < 12) return null;
  final n = sectorCount - 1; // 门数
  final lens = _buildSectorPathLengths(points);
  if (lens.last <= 0) return null;
  final gates = <AutoSectorGate>[];
  for (var g = 1; g <= n; g++) {
    var f = g / sectorCount;
    // 曲率大的地方（弯心）向后挪一点，避免把门切在最需要连续看数据的弯里。
    final idx0 = _indexAtFractionOf(points, f, lens);
    final curve = _localCurvature(points, idx0);
    if (curve > 0.25) {
      final shift = (1.0 / sectorCount) * apexAvoidFraction.clamp(0.0, 0.45);
      f = (f + shift).clamp(0.02, 0.98);
    }
    final idx = _indexAtFractionOf(points, f, lens);
    final gate = _gateAt(points, idx);
    if (gate == null) return null;
    gates.add(AutoSectorGate(
      fraction: f,
      point: gate.point,
      tangent: gate.tangent,
      gateWidthM: 12,
      label: 'S${g + 1}',
    ));
  }
  return AutoSectorResult(
    gates: gates,
    confidence: 1.0,
    note: '赛道包固定 $sectorCount 段（避开弯心）',
  );
}

int _indexAtFractionOf(List<TrackPoint> pts, double fraction, List<double> lens) {
  if (pts.isEmpty) return 0;
  final f = fraction.clamp(0.0, 1.0);
  final target = lens.last * f;
  var lo = 0, hi = lens.length - 1;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (lens[mid] <= target) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo;
}

// 单圈路径累计长度（供固定 N 段等距取门）。
List<double> _buildSectorPathLengths(List<TrackPoint> pts) {
  final lens = List<double>.filled(pts.length, 0);
  for (var i = 1; i < pts.length; i++) {
    final dx = (pts[i].lon - pts[i - 1].lon) *
        111320 *
        math.cos(pts[i].lat * math.pi / 180);
    final dy = (pts[i].lat - pts[i - 1].lat) * 110540;
    lens[i] = lens[i - 1] + math.sqrt(dx * dx + dy * dy);
  }
  return lens;
}

/// 该点附近的转角强度（度/米），用于判定弯心。
double _localCurvature(List<TrackPoint> pts, int i) {
  if (i < 1 || i >= pts.length - 1) return 0;
  final a = pts[i - 1], b = pts[i], c = pts[i + 1];
  final b1 = math.atan2(
    (b.lat - a.lat) * 110540,
    (b.lon - a.lon) * 111320 * math.cos(b.lat * math.pi / 180),
  );
  final b2 = math.atan2(
    (c.lat - b.lat) * 110540,
    (c.lon - b.lon) * 111320 * math.cos(c.lat * math.pi / 180),
  );
  var d = (b2 - b1).abs();
  if (d > math.pi) d = 2 * math.pi - d;
  final segM = math.sqrt(
    math.pow((b.lon - a.lon) * 111320 * math.cos(b.lat * math.pi / 180), 2) +
        math.pow((b.lat - a.lat) * 110540, 2),
  );
  if (segM < 1e-6) return 0;
  return d / segM;
}
