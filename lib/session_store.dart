/// 数据页统一数据层（拒绝在 build 里扫原始点）。
///
/// 背景：旧数据页每次 build 都按圈 `where(...)` 扫全量轨迹、重算累计
/// 距离与弯角，拖动游标 60 Hz 重建时主线程直接卡死。本文件把「解析
/// 一次、到处复用」的数据一次性算好：
///
/// - 圈索引：按时间二分出每圈首尾下标，不再逐圈过滤全表；
/// - 单圈序列：点 / 累计距离 / 相对用时 / 速度 / 三轴 G / 姿态 / 海拔
///   预先铺成数组，游标定位走二分，O(log n)；
/// - 派生缓存：单圈弯角、相对参照圈的得失曲线、速度差、抽稀下标；
/// - 抽稀：按分桶保留每桶最小 / 最大值的下标（峰值不丢），3 万点降到
///   ~1 千点再进画笔，图上一像素一点，肉眼无差；
/// - OBD 实测采样按时间二分取最近一条，缺通道返回 null，绝不补数。
///
/// 口径与旧页面完全一致：距离为逐点 haversine 累计，得失为同距离处
/// 分析圈累计用时 − 参照圈累计用时，推算点（estimated）不参与任何
/// 统计（沿用 Trip.measured* 的既有口径）。

import 'dart:math' as math;

import 'corner_analysis.dart';
import 'lap_speed_delta.dart';
import 'models.dart';
import 'track_timing.dart';

/// 一段可绘制的实测序列（整节行程或单圈切片）。
class TrackSeries {
  final List<TrackPoint> points;

  /// 累计距离（米），首点为 0。
  final List<double> distances;

  /// 相对序列起点的用时（毫秒）。
  final List<int> elapsedMs;

  final double totalDistance;

  TrackSeries(this.points, this.distances, this.elapsedMs)
    : totalDistance = distances.isEmpty ? 0 : distances.last;

  int get length => points.length;
  bool get isEmpty => points.isEmpty;
  bool get isNotEmpty => points.isNotEmpty;

  double fractionAt(int i) {
    if (totalDistance <= 0 || i < 0 || i >= distances.length) return 0;
    return (distances[i] / totalDistance).clamp(0.0, 1.0);
  }

  /// 距离 → 最近采样下标（二分；空序列返回 -1）。
  int indexAtDistance(double d) {
    if (points.isEmpty) return -1;
    if (d <= distances.first) return 0;
    if (d >= distances.last) return distances.length - 1;
    var lo = 0;
    var hi = distances.length - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (distances[mid] <= d) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return (d - distances[lo]) <= (distances[hi] - d) ? lo : hi;
  }

  int indexAtFraction(double f) =>
      indexAtDistance(totalDistance * f.clamp(0.0, 1.0));

  /// 相对用时（毫秒）→ 距离占比（二分；3D 回放与游标对齐用）。
  double fractionAtElapsed(int ms) {
    if (points.isEmpty) return 0;
    if (ms <= 0) return 0;
    if (ms >= elapsedMs.last) return 1;
    var lo = 0;
    var hi = elapsedMs.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (elapsedMs[mid] <= ms) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return fractionAt(lo);
  }

  /// 距离 → 线性插值的累计用时（毫秒，越界钳制到端点）。
  double elapsedAtDistance(double d) {
    if (points.isEmpty) return 0;
    if (d <= 0) return elapsedMs.first.toDouble();
    if (d >= totalDistance) return elapsedMs.last.toDouble();
    for (var i = 1; i < distances.length; i++) {
      if (distances[i] >= d) {
        final d0 = distances[i - 1];
        final d1 = distances[i];
        final t0 = elapsedMs[i - 1].toDouble();
        final t1 = elapsedMs[i].toDouble();
        if (d1 <= d0) return t1;
        return t0 + (t1 - t0) * (d - d0) / (d1 - d0);
      }
    }
    return elapsedMs.last.toDouble();
  }

  /// 距离 → 线性插值速度（km/h）。
  double speedKmhAtDistance(double d) {
    if (points.isEmpty) return 0;
    if (d <= 0) return points.first.speed * 3.6;
    if (d >= totalDistance) return points.last.speed * 3.6;
    for (var i = 1; i < distances.length; i++) {
      if (distances[i] >= d) {
        final d0 = distances[i - 1];
        final d1 = distances[i];
        final v0 = points[i - 1].speed * 3.6;
        final v1 = points[i].speed * 3.6;
        if (d1 <= d0) return v1;
        return v0 + (v1 - v0) * (d - d0) / (d1 - d0);
      }
    }
    return points.last.speed * 3.6;
  }
}

/// 单圈切片 + 派生数据（弯角、抽稀下标、坡度）。
class SessionLap extends TrackSeries {
  final Lap lap;

  /// 在整节轨迹里的首尾下标（含端点）。
  final int startIndex;
  final int endIndex;

  SessionLap({
    required this.lap,
    required List<TrackPoint> points,
    required List<double> distances,
    required List<int> elapsedMs,
    required this.startIndex,
    required this.endIndex,
  }) : super(points, distances, elapsedMs);

  List<double>? _speedKmh;
  List<double?>? _gradePct;
  List<CornerAnalysis>? _corners;
  final Map<String, List<int>> _decimated = {};

  /// 速度（km/h）数组，懒计算一次。
  List<double> get speedKmh =>
      _speedKmh ??= [for (final p in points) p.speed * 3.6];

  /// 坡度（%，正=上坡）。沿累计距离取 ±10 m 窗口的海拔差，
  /// 只在两端海拔都有效时计算，否则为 null 占位（显示“—”）。
  List<double?> get gradePct {
    final cached = _gradePct;
    if (cached != null) return cached;
    if (points.length < 2) {
      return _gradePct = List<double?>.filled(points.length, null);
    }
    final out = List<double?>.filled(points.length, null);
    var lo = 0;
    var hi = 0;
    for (var i = 0; i < points.length; i++) {
      while (lo < i && distances[i] - distances[lo] > 10) {
        lo++;
      }
      if (hi < i) hi = i;
      while (hi + 1 < points.length && distances[hi + 1] - distances[i] < 10) {
        hi++;
      }
      final a = lo;
      final b = hi;
      if (b <= a) continue;
      if (!points[a].altValid || !points[b].altValid) continue;
      final run = distances[b] - distances[a];
      if (run < 2) continue;
      final grade = (points[b].alt - points[a].alt) / run * 100;
      if (!grade.isFinite) continue;
      out[i] = grade.clamp(-60.0, 60.0);
    }
    return _gradePct = out;
  }

  /// 本圈弯角（懒计算一次）。
  List<CornerAnalysis> get corners => _corners ??= analyzeCorners(points);

  /// 抽稀下标（按 [kind] 取不同 y 序列，保留每桶峰值）。
  /// kind：speed / g / delta / alt / lean。
  List<int> decimatedIndices(
    String kind, {
    List<double>? deltaCurve,
    int buckets = 420,
  }) {
    final cached = _decimated[kind];
    if (cached != null) return cached;
    final values = switch (kind) {
      'speed' => speedKmh,
      'g' => [
        for (final p in points)
          p.latG.abs() + p.longG.abs() + p.vertG.abs() * 0.5,
      ],
      'delta' => deltaCurve ?? List<double>.filled(points.length, 0),
      'alt' => [for (final p in points) p.altValid ? p.alt : 0.0],
      'lean' => [for (final p in points) p.roll.abs()],
      _ => speedKmh,
    };
    final idx = decimateIndices(values, buckets: buckets);
    _decimated[kind] = idx;
    return idx;
  }

  void clearDecimated(String kind) => _decimated.remove(kind);

  void clearDeltaDependentCache() {
    _decimated.remove('delta');
    _decimated.remove('g');
  }
}

/// 分桶抽稀：每桶保留最小值与最大值所在下标（按原顺序返回）。
/// 序列较短（≤ 2×buckets）时原样返回全部下标。
List<int> decimateIndices(List<double> values, {int buckets = 420}) {
  final n = values.length;
  if (n <= buckets * 2) {
    return List<int>.generate(n, (i) => i);
  }
  final out = <int>[];
  final step = n / buckets;
  for (var b = 0; b < buckets; b++) {
    final start = (b * step).floor();
    final end = math.min(n, ((b + 1) * step).ceil());
    if (end <= start) continue;
    var lo = start;
    var hi = start;
    for (var i = start + 1; i < end; i++) {
      if (values[i] < values[lo]) lo = i;
      if (values[i] > values[hi]) hi = i;
    }
    if (lo > hi) {
      final t = lo;
      lo = hi;
      hi = t;
    }
    if (out.isEmpty || out.last < lo) out.add(lo);
    if (out.last < hi) out.add(hi);
  }
  if (out.isEmpty || out.last != n - 1) out.add(n - 1);
  return out;
}

/// OBD 实测采样（只来自 Trip.obdSamples，缺通道为 null）。
class ObdReading {
  final int timeMs;
  final double? speedKmh;
  final double? rpm;
  final double? throttlePct;
  final double? coolantC;
  const ObdReading({
    required this.timeMs,
    this.speedKmh,
    this.rpm,
    this.throttlePct,
    this.coolantC,
  });
}

/// 整节统计（只依赖 trip，算一次）。
class SessionStats {
  final double maxLong;
  final double maxBrake;
  final double maxLat;
  final double? altMin;
  final double? altMax;
  final TrackSeries whole;
  final int measuredPointCount;
  final bool calibrated;
  const SessionStats({
    required this.maxLong,
    required this.maxBrake,
    required this.maxLat,
    required this.altMin,
    required this.altMax,
    required this.whole,
    required this.measuredPointCount,
    required this.calibrated,
  });
}

/// 游标读数（某圈的某个时刻）。
class CursorSample {
  final SessionLap lap;
  final int index;
  final TrackPoint point;
  final double fraction;
  final double distanceM;
  final int elapsedMs;
  final double speedKmh;
  final double combinedG;
  final double? gradePct;

  /// 相对参照圈同距离处的时间差（ms，负=更快）；无参照圈为 null。
  final double? deltaMs;
  final double? refSpeedKmh;
  final ObdReading? obd;
  final double? brakePct;
  final double? throttlePct;

  const CursorSample({
    required this.lap,
    required this.index,
    required this.point,
    required this.fraction,
    required this.distanceM,
    required this.elapsedMs,
    required this.speedKmh,
    required this.combinedG,
    required this.gradePct,
    this.deltaMs,
    this.refSpeedKmh,
    this.obd,
    this.brakePct,
    this.throttlePct,
  });
}

/// 一次数据页会话的统一数据仓库。
class SessionStore {
  final Trip trip;
  final List<Lap> laps;
  final SessionStats stats;

  final Map<int, SessionLap> _lapByNumber = {};
  final Map<String, List<double>> _deltaCache = {};
  final Map<String, List<double>> _refSpeedCache = {};
  final Map<String, LapSpeedDeltaSummary?> _speedDeltaCache = {};

  final List<ObdReading> _obd;
  final List<int> _obdTimes;

  SessionStore._({
    required this.trip,
    required this.laps,
    required this.stats,
    required List<ObdReading> obd,
  }) : _obd = obd,
       _obdTimes = [for (final r in obd) r.timeMs] {
    for (final lap in laps) {
      final start = _firstIndexAtOrAfter(trip.points, lap.startMs);
      final end = _lastIndexAtOrBefore(trip.points, lap.endMs);
      if (start < 0 || end < start) continue;
      final pts = trip.points.sublist(start, end + 1);
      final dists = <double>[0];
      for (var i = 1; i < pts.length; i++) {
        dists.add(
          dists.last +
              haversineM(
                pts[i - 1].lat,
                pts[i - 1].lon,
                pts[i].lat,
                pts[i].lon,
              ),
        );
      }
      _lapByNumber[lap.number] = SessionLap(
        lap: lap,
        points: pts,
        distances: dists,
        elapsedMs: [for (final p in pts) p.timeMs - lap.startMs],
        startIndex: start,
        endIndex: end,
      );
    }
  }

  /// 解析一次：圈索引 + 整节序列 + 统计 + OBD。
  factory SessionStore.analyze(Trip trip, List<Lap> laps) {
    final pts = trip.points;
    final dists = <double>[0];
    for (var i = 1; i < pts.length; i++) {
      dists.add(
        dists.last +
            haversineM(pts[i - 1].lat, pts[i - 1].lon, pts[i].lat, pts[i].lon),
      );
    }
    final elapsed = pts.isEmpty
        ? <int>[]
        : [for (final p in pts) p.timeMs - pts.first.timeMs];
    final whole = TrackSeries(pts, dists, elapsed);

    var maxLong = 0.0;
    var maxBrake = 0.0;
    var maxLat = 0.0;
    var altMin = double.infinity;
    var altMax = double.negativeInfinity;
    var calibrated = false;
    var measured = 0;
    for (final p in pts) {
      if (!p.estimated) measured++;
      if (p.calibrated) calibrated = true;
      if (p.longG > maxLong) maxLong = p.longG;
      if (-p.longG > maxBrake) maxBrake = -p.longG;
      if (p.latG.abs() > maxLat) maxLat = p.latG.abs();
      if (p.altValid) {
        if (p.alt < altMin) altMin = p.alt;
        if (p.alt > altMax) altMax = p.alt;
      }
    }

    final obd = <ObdReading>[];
    for (final s in trip.obdSamples) {
      final t = (s['t'] as num?)?.toInt();
      if (t == null) continue;
      obd.add(
        ObdReading(
          timeMs: t,
          speedKmh: (s['vKmh'] as num?)?.toDouble(),
          rpm: (s['rpm'] as num?)?.toDouble(),
          throttlePct: (s['thr'] as num?)?.toDouble(),
          coolantC: (s['cool'] as num?)?.toDouble(),
        ),
      );
    }
    obd.sort((a, b) => a.timeMs.compareTo(b.timeMs));

    return SessionStore._(
      trip: trip,
      laps: laps,
      stats: SessionStats(
        maxLong: maxLong,
        maxBrake: maxBrake,
        maxLat: maxLat,
        altMin: altMin.isFinite ? altMin : null,
        altMax: altMax.isFinite ? altMax : null,
        whole: whole,
        measuredPointCount: measured,
        calibrated: calibrated,
      ),
      obd: obd,
    );
  }

  SessionLap? lapOf(int number) => _lapByNumber[number];

  bool get hasObd => _obd.isNotEmpty;

  /// 相对参照圈的累计得失曲线（ms；分析圈在同一距离处的用时 −
  /// 参照圈用时，负=更快）。[refKey] 用于区分跨行程参照圈，避免
  /// 同一圈号误用缓存。
  List<double> deltaCurve(
    SessionLap sel,
    SessionLap ref, {
    String refKey = '',
  }) {
    final key = '${sel.lap.number}:${ref.lap.number}:$refKey';
    return _deltaCache.putIfAbsent(
      key,
      () => [
        for (var i = 0; i < sel.points.length; i++)
          sel.elapsedMs[i].toDouble() - ref.elapsedAtDistance(sel.distances[i]),
      ],
    );
  }

  /// 参照圈速度插值到分析圈距离轴（km/h）。
  List<double> refSpeedValues(
    SessionLap sel,
    SessionLap ref, {
    String refKey = '',
  }) {
    final key = '${sel.lap.number}:${ref.lap.number}:$refKey';
    return _refSpeedCache.putIfAbsent(
      key,
      () => [for (final d in sel.distances) ref.speedKmhAtDistance(d)],
    );
  }

  LapSpeedDeltaSummary? speedDeltaOf(
    SessionLap sel,
    SessionLap ref, {
    String refKey = '',
  }) {
    final key = '${sel.lap.number}:${ref.lap.number}:$refKey';
    if (_speedDeltaCache.containsKey(key)) return _speedDeltaCache[key];
    final summary = compareLapSpeeds(
      selDistances: sel.distances,
      selSpeedsKmh: sel.speedKmh,
      refDistances: ref.distances,
      refSpeedsKmh: ref.speedKmh,
    );
    _speedDeltaCache[key] = summary;
    return summary;
  }

  /// 游标读数。缺失通道（未标定 / 无海拔 / 无 OBD / 无踏板估算）
  /// 一律返回 null，界面显示“—”。
  CursorSample sampleAt({
    required SessionLap lap,
    required double fraction,
    SessionLap? reference,
    List<double>? deltaCurve,
    List<PedalValue>? pedal,
  }) {
    final idx = lap.indexAtFraction(fraction);
    if (idx < 0) {
      throw StateError('empty lap');
    }
    final p = lap.points[idx];
    double? delta;
    if (reference != null && deltaCurve != null && idx < deltaCurve.length) {
      delta = deltaCurve[idx];
    }
    ObdReading? obd;
    final t = p.timeMs;
    if (_obdTimes.isNotEmpty) {
      var lo = 0;
      var hi = _obdTimes.length - 1;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (_obdTimes[mid] < t) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      var best = lo;
      if (lo > 0 && (_obdTimes[lo] - t).abs() > (t - _obdTimes[lo - 1]).abs()) {
        best = lo - 1;
      }
      // 超过 5 秒视为该时刻没有 OBD 采样，不拿远处数据冒充。
      if ((_obdTimes[best] - t).abs() <= 5000) obd = _obd[best];
    }
    double? brake;
    double? throttle;
    if (pedal != null && pedal.isNotEmpty) {
      final v = pedalValueAt(pedal, lap.distances[idx]);
      brake = v?.brake;
      throttle = v?.throttle;
    }
    return CursorSample(
      lap: lap,
      index: idx,
      point: p,
      fraction: fraction,
      distanceM: lap.distances[idx],
      elapsedMs: lap.elapsedMs[idx],
      speedKmh: p.speed * 3.6,
      combinedG: p.combinedG,
      gradePct: lap.gradePct[idx],
      deltaMs: delta,
      refSpeedKmh: reference?.speedKmhAtDistance(lap.distances[idx]),
      obd: obd,
      brakePct: brake,
      throttlePct: throttle,
    );
  }

  /// OBD 采样按行程时间区间取极值（只读实测，缺通道为 null）。
  ({double? maxSpeed, double? maxRpm, double? maxThrottle, double? maxCoolant})
  obdExtremes() {
    double? maxSpeed, maxRpm, maxThr, maxCool;
    for (final r in _obd) {
      final v = r.speedKmh;
      if (v != null && (maxSpeed == null || v > maxSpeed)) maxSpeed = v;
      final rpm = r.rpm;
      if (rpm != null && (maxRpm == null || rpm > maxRpm)) maxRpm = rpm;
      final thr = r.throttlePct;
      if (thr != null && (maxThr == null || thr > maxThr)) maxThr = thr;
      final cool = r.coolantC;
      if (cool != null && (maxCool == null || cool > maxCool)) maxCool = cool;
    }
    return (
      maxSpeed: maxSpeed,
      maxRpm: maxRpm,
      maxThrottle: maxThr,
      maxCoolant: maxCool,
    );
  }

  List<ObdReading> get obdReadings => List.unmodifiable(_obd);

  static int _firstIndexAtOrAfter(List<TrackPoint> pts, int t) {
    if (pts.isEmpty) return -1;
    var lo = 0;
    var hi = pts.length - 1;
    if (pts.last.timeMs < t) return -1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (pts[mid].timeMs >= t) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  static int _lastIndexAtOrBefore(List<TrackPoint> pts, int t) {
    if (pts.isEmpty) return -1;
    var lo = 0;
    var hi = pts.length - 1;
    if (pts.first.timeMs > t) return -1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (pts[mid].timeMs <= t) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }
}

/// 踏板读数的轻量投影（避免数据页直接依赖 PedalSample 的全部字段）。
class PedalValue {
  final double distanceM;
  final double brake;
  final double throttle;
  const PedalValue(this.distanceM, this.brake, this.throttle);
}

/// 在距离轴上二分取最近的踏板采样。
PedalValue? pedalValueAt(List<PedalValue> values, double d) {
  if (values.isEmpty) return null;
  var lo = 0;
  var hi = values.length - 1;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (values[mid].distanceM < d) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  var best = lo;
  if (lo > 0 &&
      (values[lo].distanceM - d).abs() > (d - values[lo - 1].distanceM).abs()) {
    best = lo - 1;
  }
  return values[best];
}
