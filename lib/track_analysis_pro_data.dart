/// 赛道分析增强（P0/P1）的纯算法层。
///
/// 只使用 App 已经拿到的 GPS / IMU / 气压数据，不新增硬件通道：
/// - 理想圈：各分段取本节最快圈的真实轨迹片段拼接，明确标注非真实连续圈；
/// - 分段方式：等距 N 段、Max 加减速峰、用户自定义门文件；
/// - 区间测量：对任意通道在圈内分数区间做 min/max/avg/delta 统计；
/// - 对齐轴：Position / Distance / Time 三种比较基准。
///
/// 零 Flutter 依赖，便于单测。所有候选都不自动覆盖赛道库，也不冒充官方门。
import 'dart:convert';
import 'dart:math' as math;

import 'models.dart';
import 'track_progress.dart';
import 'track_sector_auto.dart';
import 'track_sector_data.dart';
import 'track_timing.dart';

/// 对比对齐轴。
enum ProAlignAxis {
  /// 赛道中心线进度（与幽灵车同口径），弱 GPS 时会提示回退。
  position,

  /// 实测速度积分距离。
  distance,

  /// 圈内已用毫秒。
  time,
}

extension ProAlignAxisLabel on ProAlignAxis {
  String get label => switch (this) {
    ProAlignAxis.position => '位置',
    ProAlignAxis.distance => '距离',
    ProAlignAxis.time => '时间',
  };

  String get detail => switch (this) {
    ProAlignAxis.position => '同一赛道位置的用时差，走线不同也能比',
    ProAlignAxis.distance => '同一行驶里程的用时差，与 VBOX 距离口径一致',
    ProAlignAxis.time => '同一圈内时刻的差值，弱 GPS 时最稳',
  };
}

/// 理想圈的一段：来自某一真实圈的某个分段。
class IdealLapSegment {
  final int lapNumber;
  final int startMs;
  final int endMs;
  final int durationMs;

  const IdealLapSegment({
    required this.lapNumber,
    required this.startMs,
    required this.endMs,
    required this.durationMs,
  });
}

/// 拼接出的理想圈（不是真实跑出来的一圈）。
class IdealLapTrace {
  /// 只复用真实轨迹点，不生成假坐标。
  final List<TrackPoint> points;

  /// 每个点对应的圈距离分数（0~1）。
  final List<double> fractions;

  final List<IdealLapSegment> segments;
  final int durationMs;

  const IdealLapTrace({
    required this.points,
    required this.fractions,
    required this.segments,
    required this.durationMs,
  });

  List<int> get sectorMs => segments.map((s) => s.durationMs).toList();
  List<int> get sourceLaps => segments.map((s) => s.lapNumber).toList();
}

List<double> _sectorBounds(TrackSectorData? data) {
  if (data == null) return const [];
  var b = data.gates
      .where((g) => g.kind == 'split')
      .map((g) => g.fraction)
      .toList()
    ..sort();
  if (b.length != 2) b = List<double>.from(data.boundaries)..sort();
  if (b.length != 2) return const [];
  if (b[0] <= 0 || b[1] >= 1 || b[0] >= b[1]) return const [];
  return [0, b[0], b[1], 1];
}

/// 用各分段最快的真实圈片段拼出理想圈。
///
/// 没有 2 个真实分段门、没有有效圈或圈太短时返回 null —— 不拿前后半圈
/// 冒充理想圈，也不插值生成新的位置点。
IdealLapTrace? buildIdealLapTrace({
  required List<TrackPoint> points,
  required List<Lap> laps,
  required TrackSectorData? sectorData,
}) {
  final bounds = _sectorBounds(sectorData);
  if (bounds.length != 4) return null;
  final counted = laps.where((l) => lapInvalidReason(l) == null).toList();
  if (counted.length < 2) return null;

  final slices = <int, _ProLapSlice>{};
  for (final lap in counted) {
    final slice = _sliceForLap(points, lap);
    if (slice != null && slice.total > 150) slices[lap.number] = slice;
  }
  if (slices.length < 2) return null;

  final chosen = <IdealLapSegment>[];
  final chosenSlices = <_ProLapSlice>[];
  final chosenRanges = <({double from, double to})>[];
  var totalMs = 0;
  for (var s = 0; s < 3; s++) {
    IdealLapSegment? best;
    _ProLapSlice? bestSlice;
    ({double from, double to})? bestRange;
    for (final entry in slices.entries) {
      final d0 = bounds[s] * entry.value.total;
      final d1 = bounds[s + 1] * entry.value.total;
      final i0 = _indexAtDistance(entry.value.distances, d0);
      final i1 = _indexAtDistance(entry.value.distances, d1);
      if (i0 < 0 || i1 <= i0) continue;
      // 必须在同一个分段范围内至少跨 3 个采样点，避免用单点凑时间。
      if (i1 - i0 < 3) continue;
      final dur = entry.value.elapsedMs[i1] - entry.value.elapsedMs[i0];
      if (dur <= 0) continue;
      if (best == null || dur < best.durationMs) {
        best = IdealLapSegment(
          lapNumber: entry.key,
          startMs: entry.value.elapsedMs[i0],
          endMs: entry.value.elapsedMs[i1],
          durationMs: dur,
        );
        bestSlice = entry.value;
        bestRange = (from: d0, to: d1);
      }
    }
    if (best == null || bestSlice == null || bestRange == null) return null;
    chosen.add(best);
    chosenSlices.add(bestSlice);
    chosenRanges.add(bestRange);
    totalMs += best.durationMs;
  }
  if (totalMs <= 0) return null;

  final out = <TrackPoint>[];
  final fractions = <double>[];
  var elapsed = 0;
  for (var s = 0; s < 3; s++) {
    final slice = chosenSlices[s];
    final range = chosenRanges[s];
    final seg = chosen[s];
    final i0 = _indexAtDistance(slice.distances, range.from);
    final i1 = _indexAtDistance(slice.distances, range.to);
    const maxPerSector = 16;
    final step = math.max(1, ((i1 - i0) / maxPerSector).ceil());
    for (var i = i0; i <= i1; i += step) {
      final local = slice.elapsedMs[i] - slice.elapsedMs[i0];
      final f = slice.total <= 0
          ? bounds[s]
          : (bounds[s] +
              (slice.distances[i] - range.from) /
                  (range.to - range.from) *
                  (bounds[s + 1] - bounds[s]));
      out.add(slice.points[i].copyWith(timeMs: elapsed + local));
      fractions.add(f.clamp(0.0, 1.0));
    }
    // 段末用下一段首点衔接时会出现位置跳变，这是拼接的正常现象，
    // 界面必须标注“非真实连续圈”，这里不补插值假坐标。
    elapsed += seg.durationMs;
  }
  return IdealLapTrace(
    points: out,
    fractions: fractions,
    segments: chosen,
    durationMs: totalMs,
  );
}

class _ProLapSlice {
  final List<TrackPoint> points;
  final List<double> distances;
  final List<int> elapsedMs;
  double get total => distances.isEmpty ? 0 : distances.last;

  _ProLapSlice(this.points, this.distances, this.elapsedMs);
}

_ProLapSlice? _sliceForLap(List<TrackPoint> points, Lap lap) {
  final slice = <TrackPoint>[];
  for (final p in points) {
    if (p.timeMs >= lap.startMs && p.timeMs <= lap.endMs) slice.add(p);
  }
  if (slice.length < 12) return null;
  final d = speedIntegratedDistances(slice);
  if (d.last <= 0) return null;
  return _ProLapSlice(
    slice,
    d,
    slice.map((p) => p.timeMs - lap.startMs).toList(),
  );
}

int _indexAtDistance(List<double> distances, double target) {
  if (distances.isEmpty) return -1;
  if (target <= 0) return 0;
  for (var i = 1; i < distances.length; i++) {
    if (distances[i] >= target) return i;
  }
  return distances.length - 1;
}

/// 等距 N 段：只在有中心线时生成，分界点是示意位置，不是官方计时线。
AutoSectorResult? equalDistanceSectorsFromCenterline(
  List<GeoPoint> centerline, {
  int sectors = 3,
}) {
  if (sectors < 2 || sectors > 6 || centerline.length < 10) return null;
  final dists = <double>[0];
  for (var i = 1; i < centerline.length; i++) {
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
  final gates = <AutoSectorGate>[];
  for (var i = 1; i < sectors; i++) {
    final f = i / sectors;
    final target = total * f;
    var idx = 1;
    while (idx < dists.length - 1 && dists[idx] < target) idx++;
    final gate = _gateOnCenterline(centerline, idx);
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
  return AutoSectorResult(
    gates: gates,
    confidence: 0.8,
    note: '等距 $sectors 段：按中心线里程均分，分界点为示意位置，非官方计时线。',
  );
}

({GeoPoint point, TrackDirection tangent})? _gateOnCenterline(
  List<GeoPoint> pts,
  int index,
) {
  if (index < 1 || index >= pts.length) return null;
  final lat = pts[index].lat;
  final lon = pts[index].lon;
  final cosLat = math.cos(lat * math.pi / 180);
  final dx = (lon - pts[index - 1].lon) * cosLat * 111320;
  final dy = (lat - pts[index - 1].lat) * 110540;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 1e-6) return null;
  return (
    point: GeoPoint(lat, lon),
    tangent: TrackDirection(dx / len, dy / len),
  );
}

/// 把中心线分数转成可展示的门位置；工作台拖门用。
({GeoPoint point, TrackDirection tangent})? gateAtCenterlineFraction(
  List<GeoPoint> centerline,
  double fraction,
) {
  if (centerline.isEmpty || fraction <= 0 || fraction >= 1) return null;
  final dists = <double>[0];
  for (var i = 1; i < centerline.length; i++) {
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
  if (total <= 0) return null;
  final target = total * fraction;
  var idx = 1;
  while (idx < dists.length - 1 && dists[idx] < target) idx++;
  return _gateOnCenterline(centerline, idx);
}

typedef _Impulse = ({double fraction, double strength});

const double _kMinAccelSep = 0.15;
const double _kAccelClusterRadius = 0.10;

/// Max 加减速峰分段：找跨圈重复的制动/加速峰值作为 Split 门。
/// 与 Max-Speed 的区别是这里用速度导数而不是速度绝对值，适合没有明确
/// 直道末端、但有明显重刹 / 出弯加速的赛道。
AutoSectorResult? accelDecelSectors(
  List<TrackPoint> points, {
  required List<Lap> laps,
  int targetSplits = 2,
}) {
  if (points.length < 60 || laps.isEmpty || targetSplits < 1) return null;
  final perLap = <List<_Impulse>>[];
  for (final lap in laps) {
    final slice = _sliceForLap(points, lap);
    if (slice == null || slice.total < 150) continue;
    final peaks = _accelPeaks(slice);
    if (peaks.isNotEmpty) perLap.add(peaks);
  }
  if (perLap.isEmpty) return null;

  final all = <({double fraction, double strength})>[];
  for (final peaks in perLap) {
    all.addAll(peaks);
  }
  final sorted = [...all]..sort((a, b) => a.fraction.compareTo(b.fraction));
  final clusters = <List<({double fraction, double strength})>>[];
  var bucket = <({double fraction, double strength})>[sorted.first];
  for (var i = 1; i < sorted.length; i++) {
    if (sorted[i].fraction - bucket.last.fraction <= _kAccelClusterRadius) {
      bucket.add(sorted[i]);
    } else {
      clusters.add(bucket);
      bucket = [sorted[i]];
    }
  }
  clusters.add(bucket);
  clusters.sort((a, b) {
    final byCount = b.length.compareTo(a.length);
    if (byCount != 0) return byCount;
    final sa = a.map((e) => e.strength).reduce(math.max);
    final sb = b.map((e) => e.strength).reduce(math.max);
    return sb.compareTo(sa);
  });
  final chosen = clusters.take(targetSplits).toList()
    ..sort((a, b) => _meanFraction(a).compareTo(_meanFraction(b)));
  if (chosen.length < targetSplits) return null;

  final firstLap = laps.first;
  final firstSlice = _sliceForLap(points, firstLap);
  if (firstSlice == null) return null;
  final gates = <AutoSectorGate>[];
  for (var i = 0; i < chosen.length; i++) {
    final f = _meanFraction(chosen[i]);
    final idx = _indexAtDistance(firstSlice.distances, f * firstSlice.total);
    final g = _gateOnCenterlineFromPoints(firstSlice.points, idx);
    if (g == null) return null;
    gates.add(
      AutoSectorGate(
        fraction: f,
        point: g.point,
        tangent: g.tangent,
        gateWidthM: 12,
        label: 'S$i',
      ),
    );
  }
  final repeat = chosen
          .map((c) => c.length / perLap.length)
          .reduce((a, b) => a + b) /
      chosen.length;
  return AutoSectorResult(
    gates: gates,
    confidence: repeat.clamp(0.0, 1.0),
    note: 'Max 加减速分段：${perLap.length} 圈速度导数峰值聚类，'
        '非官方计时线。',
  );
}

double _meanFraction(List<({double fraction, double strength})> cluster) =>
    cluster.map((e) => e.fraction).reduce((a, b) => a + b) / cluster.length;

({GeoPoint point, TrackDirection tangent})? _gateOnCenterlineFromPoints(
  List<TrackPoint> pts,
  int index,
) {
  if (index < 1 || index >= pts.length) return null;
  final lat = pts[index].lat;
  final lon = pts[index].lon;
  final cosLat = math.cos(lat * math.pi / 180);
  final dx = (lon - pts[index - 1].lon) * cosLat * 111320;
  final dy = (lat - pts[index - 1].lat) * 110540;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 1e-6) return null;
  return (
    point: GeoPoint(lat, lon),
    tangent: TrackDirection(dx / len, dy / len),
  );
}

List<_Impulse> _accelPeaks(_ProLapSlice slice) {
  final n = slice.points.length;
  final w = math.max(2, math.min(12, n ~/ 30));
  final smooth = List<double>.generate(n, (i) {
    var sum = 0.0;
    var count = 0;
    for (var k = math.max(0, i - w); k <= math.min(n - 1, i + w); k++) {
      sum += slice.points[k].speed;
      count++;
    }
    return count == 0 ? 0 : sum / count;
  });
  final accel = List<double>.filled(n, 0);
  for (var i = w; i < n - w; i++) {
    final dt = (slice.elapsedMs[i + w] - slice.elapsedMs[i - w]) / 1000.0;
    if (dt <= 0) continue;
    accel[i] = ((smooth[i + w] - smooth[i - w]) / 3.6) / dt;
  }
  final meanAbs = accel
          .where((v) => v.isFinite)
          .map((v) => v.abs())
          .reduce((a, b) => a + b) /
      n;
  if (meanAbs < 0.08) return const [];
  final raw = <_Impulse>[];
  for (var i = w; i < n - w; i++) {
    final a = accel[i];
    final isExtreme = a < accel[i - 1] && a <= accel[i + 1] ||
        a > accel[i + 1] && a >= accel[i - 1];
    if (!isExtreme || a.abs() < meanAbs * 1.35) continue;
    final f = slice.distances[i] / slice.total;
    if (f < 0.08 || f > 0.92) continue;
    raw.add((fraction: f, strength: a.abs() - meanAbs));
  }
  final sorted = [...raw]..sort((a, b) => b.strength.compareTo(a.strength));
  final kept = <_Impulse>[];
  for (final p in sorted) {
    if (kept.every(
      (k) => (k.fraction - p.fraction).abs() >= _kMinAccelSep,
    )) {
      kept.add(p);
    }
  }
  kept.sort((a, b) => a.fraction.compareTo(b.fraction));
  return kept;
}

const String _userSectorKind = 'dt-sector-gates-v1';

/// 用户自定义门文件（我们自己的 JSON 格式，不冒充 CT3 .spl）。
String encodeUserSectors(TrackSectorData data) => jsonEncode({
  'kind': _userSectorKind,
  'trackId': data.trackId,
  'gates': data.gates.map((g) => g.toJson()).toList(),
});

/// 解析用户自定义门文件；格式不符或门不合法时返回 null。
TrackSectorData? decodeUserSectors(String text, {required String trackId}) {
  try {
    final j = jsonDecode(text);
    if (j is! Map<String, dynamic>) return null;
    if (j['kind'] != _userSectorKind) return null;
    final gates = ((j['gates'] as List?) ?? [])
        .whereType<Map<String, dynamic>>()
        .map(SectorGate.fromJson)
        .whereType<SectorGate>()
        .where((g) => g.kind == 'split')
        .toList()
      ..sort((a, b) => a.fraction.compareTo(b.fraction));
    if (gates.length != 2) return null;
    if (gates[0].fraction <= 0 ||
        gates[1].fraction >= 1 ||
        gates[0].fraction >= gates[1].fraction ||
        gates[1].fraction - gates[0].fraction < 0.01) {
      return null;
    }
    return TrackSectorData(
      trackId: trackId,
      source: TrackSectorSource.measured,
      boundaries: gates.map((g) => g.fraction).toList(),
      gates: gates,
      confidence: 1,
      evidenceRef: '本机用户自定义门文件',
      note: '本机用户自定义门文件：非官方计时线，仅本机使用。',
    );
  } catch (_) {
    return null;
  }
}

/// 某个通道在圈内分数区间 [from, to] 的统计。
class ChannelMeasure {
  final double min;
  final double max;
  final double avg;
  final double? deltaMs;
  final int sampleCount;

  const ChannelMeasure({
    required this.min,
    required this.max,
    required this.avg,
    required this.sampleCount,
    this.deltaMs,
  });
}

ChannelMeasure? measureChannelRange({
  required List<double> fractions,
  required List<double> values,
  List<double>? deltaMs,
  required double from,
  required double to,
}) {
  if (fractions.length != values.length || fractions.isEmpty) return null;
  final lo = math.min(from, to);
  final hi = math.max(from, to);
  var count = 0;
  var sum = 0.0;
  var min = double.infinity;
  var max = -double.infinity;
  var deltaSum = 0.0;
  var deltaCount = 0;
  for (var i = 0; i < fractions.length; i++) {
    if (fractions[i] < lo || fractions[i] > hi) continue;
    if (!values[i].isFinite) continue;
    count++;
    sum += values[i];
    min = math.min(min, values[i]);
    max = math.max(max, values[i]);
    if (deltaMs != null && i < deltaMs.length && deltaMs[i].isFinite) {
      deltaSum += deltaMs[i];
      deltaCount++;
    }
  }
  if (count == 0) return null;
  return ChannelMeasure(
    min: min,
    max: max,
    avg: sum / count,
    sampleCount: count,
    deltaMs: deltaCount == 0 ? null : deltaSum / deltaCount,
  );
}

/// 参照圈的预计算索引。
///
/// 原实现在逐点对比循环里反复调用 [speedIntegratedDistances] 与
/// [trackProgressSeries]，复杂度 O(n²·m)：1200 点 × 多条参照圈时
/// 会做上千万次带三角函数的运算，是分析页 30 秒级卡顿的主因。
/// 这里把参照圈的距离与进度序列各算一次，查询改为二分。
class ProReferenceIndex {
  ProReferenceIndex._(this.points, this.distances, this.progressSeries);

  final List<TrackPoint> points;
  final List<double> distances;
  final List<ProgressPoint>? progressSeries;

  static ProReferenceIndex build({
    required List<TrackPoint> points,
    List<double>? distances,
    required List<GeoPoint> centerline,
    required GeoPoint start,
    bool reversed = false,
    bool withProgress = false,
  }) {
    final d = distances ?? speedIntegratedDistances(points);
    List<ProgressPoint>? series;
    if (withProgress && centerline.length >= 2 && points.length >= 2) {
      series = trackProgressSeries(
        centerline: centerline,
        start: start,
        points: points,
        reversed: reversed,
      );
    }
    return ProReferenceIndex._(points, d, series);
  }

  /// 参照圈行驶到里程 [d] 时的圈内已用毫秒（相对首点）。
  int? elapsedAtDistance(double d) {
    if (points.isEmpty) return null;
    if (d <= 0) return 0;
    if (d >= distances.last) return points.last.timeMs - points.first.timeMs;
    var lo = 0;
    var hi = distances.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (distances[mid] < d) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final span = distances[lo] - distances[lo - 1];
    final t0 = (points[lo - 1].timeMs - points.first.timeMs).toDouble();
    final t1 = (points[lo].timeMs - points.first.timeMs).toDouble();
    if (span <= 0) return t1.round();
    return (t0 + (t1 - t0) * (d - distances[lo - 1]) / span).round();
  }

  /// 参照圈跑到赛道进度 [progress] 时的圈内已用毫秒。
  int? elapsedAtProgress(double progress) {
    final series = progressSeries;
    if (series == null || series.length < 2) return null;
    final t0 = series.first.point.timeMs;
    if (progress <= series.first.progress) return 0;
    if (progress >= series.last.progress) {
      return series.last.point.timeMs - t0;
    }
    var lo = 0;
    var hi = series.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (series[mid].progress < progress) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final a = series[lo - 1];
    final b = series[lo];
    final span = b.progress - a.progress;
    final f = span <= 0
        ? 0.0
        : ((progress - a.progress) / span).clamp(0.0, 1.0);
    return (a.point.timeMs + (b.point.timeMs - a.point.timeMs) * f - t0)
        .round();
  }
}

/// Position 轴：用赛道中心线进度查参照圈同一位置的用时。
/// 返回 null 表示没有中心线或投影失败，调用方应提示回退距离轴。
///
/// [referenceIndex] 与 [selectedProgress] 为可选快速路径：由调用方在
/// 逐点循环外预计算一次，避免每点重算整条参照圈。
int? referenceElapsedAtAxis({
  required ProAlignAxis axis,
  required List<TrackPoint> referencePoints,
  required LapSliceLike selected,
  required int selectedIndex,
  required List<GeoPoint> centerline,
  required GeoPoint start,
  ProReferenceIndex? referenceIndex,
  double? selectedProgress,
}) {
  if (referencePoints.isEmpty) return null;
  switch (axis) {
    case ProAlignAxis.time:
      final total = referencePoints.last.timeMs - referencePoints.first.timeMs;
      if (total <= 0) return null;
      final selfTotal = selected.elapsedMs.last;
      if (selfTotal <= 0) return null;
      final f = selected.elapsedMs[selectedIndex] / selfTotal;
      return (referencePoints.first.timeMs + total * f).round() -
          referencePoints.first.timeMs;
    case ProAlignAxis.distance:
      final index = referenceIndex;
      if (index != null) {
        return index.elapsedAtDistance(selected.distances[selectedIndex]);
      }
      return _elapsedAtDistance(referencePoints, selected.distances[selectedIndex]);
    case ProAlignAxis.position:
      if (centerline.length < 2) return null;
      final index = referenceIndex;
      if (index != null && selectedProgress != null) {
        return index.elapsedAtProgress(selectedProgress);
      }
      final progress = selectedProgress ?? trackProgressAt(
        centerline: centerline,
        start: start,
        point: GeoPoint(
          selected.points[selectedIndex].lat,
          selected.points[selectedIndex].lon,
        ),
      );
      if (progress == null) return null;
      if (index != null) return index.elapsedAtProgress(progress);
      return referenceElapsedMsAtProgress(
        centerline: centerline,
        start: start,
        referencePoints: referencePoints,
        progress: progress,
      );
  }
}

/// 分析页切片的只读投影，避免算法层依赖页面内部类型。
abstract class LapSliceLike {
  List<TrackPoint> get points;
  List<double> get distances;
  List<int> get elapsedMs;
}

int? _elapsedAtDistance(List<TrackPoint> ref, double d) {
  if (ref.isEmpty) return null;
  if (d <= 0) return 0;
  final dists = speedIntegratedDistances(ref);
  if (d >= dists.last) return ref.last.timeMs - ref.first.timeMs;
  for (var i = 1; i < dists.length; i++) {
    if (dists[i] >= d) {
      final span = dists[i] - dists[i - 1];
      final t0 = ref[i - 1].timeMs - ref.first.timeMs;
      final t1 = ref[i].timeMs - ref.first.timeMs;
      if (span <= 0) return t1;
      return (t0 + (t1 - t0) * (d - dists[i - 1]) / span).round();
    }
  }
  return ref.last.timeMs - ref.first.timeMs;
}

/// 从关联视频文件名解析开录的 UTC 毫秒时间。
///
/// 导入 associations 会把素材命名为 `trip_<开录ms>.mp4`；无法解析或偏移
/// 明显异常时返回 null，调用方回落到所属记录的起点并给出提示。
int? videoOpenMsForTrip(String path, int tripStartMs) {
  final base = path.split(RegExp(r'[\\/]')).last.toLowerCase();
  final m = RegExp(r'trip_(\d+)\.mp4$').firstMatch(base);
  if (m == null) return null;
  final fileMs = int.tryParse(m.group(1)!);
  if (fileMs == null) return null;
  final offset = fileMs - tripStartMs;
  // 超过 10 分钟的偏移多半是历史文件命名，不拿它做同步基准。
  if (offset.abs() > 10 * 60 * 1000) return null;
  return fileMs;
}
