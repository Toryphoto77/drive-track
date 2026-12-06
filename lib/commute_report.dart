/// 通勤与常去地点周报（纯逻辑）。
///
/// 输入是行程端点，不读 store、不碰 UI。识别规则刻意保守：
/// - 先把起点/终点按 [clusterRadiusM] 聚成地点簇；
/// - 家 = 工作日 18:00–次日 07:00 出现最多的地点；
/// - 公司 = 工作日 07:00–11:00 到达、17:00–20:00 出发出现最多的地点；
/// - 只有家 ↔ 公司之间的工作日行程才算通勤，其余按“常走路线”统计。
/// 识别不到家/公司时不编通勤数字，返回 available=false。
library;

import 'models.dart';

class CommuteTrip {
  final String id;
  final int startMs;
  final int endMs;
  final double startLat;
  final double startLon;
  final double endLat;
  final double endLon;
  final double distanceM;
  final String startPlace;
  final String endPlace;

  const CommuteTrip({
    required this.id,
    required this.startMs,
    required this.endMs,
    required this.startLat,
    required this.startLon,
    required this.endLat,
    required this.endLon,
    required this.distanceM,
    this.startPlace = '',
    this.endPlace = '',
  });

  int get durationMs => endMs - startMs;
}

class PlaceCluster {
  final int id;
  double lat;
  double lon;
  int count;
  final Set<String> names = {};

  PlaceCluster(this.id, this.lat, this.lon) : count = 1;

  String get label {
    for (final n in names) {
      if (n.trim().isNotEmpty) return n.trim();
    }
    return '${lat.toStringAsFixed(4)}, ${lon.toStringAsFixed(4)}';
  }
}

class RouteStat {
  final PlaceCluster from;
  final PlaceCluster to;
  final int trips;
  final int avgDurationMs;
  final double avgDistanceKm;

  const RouteStat({
    required this.from,
    required this.to,
    required this.trips,
    required this.avgDurationMs,
    required this.avgDistanceKm,
  });
}

class CommutePeriodStats {
  final int trips;
  final int avgDurationMs;
  final double distanceKm;

  const CommutePeriodStats({
    required this.trips,
    required this.avgDurationMs,
    required this.distanceKm,
  });

  static const empty = CommutePeriodStats(
    trips: 0,
    avgDurationMs: 0,
    distanceKm: 0,
  );
}

class CommuteWeekReport {
  final bool available;
  final String reason;
  final DateTime weekStart;
  final PlaceCluster? home;
  final PlaceCluster? work;
  final CommutePeriodStats thisWeek;
  final CommutePeriodStats lastWeek;
  final List<RouteStat> frequentRoutes;
  final int weeklyTrips;

  const CommuteWeekReport({
    required this.available,
    required this.reason,
    required this.weekStart,
    required this.home,
    required this.work,
    required this.thisWeek,
    required this.lastWeek,
    required this.frequentRoutes,
    required this.weeklyTrips,
  });

  /// 通勤次数环比（上周为 0 时返回 null，不做除零）。
  int? get tripsWow => lastWeek.trips <= 0
      ? null
      : thisWeek.trips - lastWeek.trips;

  /// 平均耗时环比（毫秒，负数表示更快）。
  int? get durationWowMs => lastWeek.avgDurationMs <= 0
      ? null
      : thisWeek.avgDurationMs - lastWeek.avgDurationMs;
}

bool _isWeekday(DateTime d) => d.weekday >= DateTime.monday && d.weekday <= DateTime.friday;

DateTime _mondayOf(DateTime d) {
  final day = DateTime(d.year, d.month, d.day);
  return day.subtract(Duration(days: day.weekday - DateTime.monday));
}

class _ClusterIndex {
  final List<PlaceCluster> clusters;
  _ClusterIndex(this.clusters);

  PlaceCluster assign(double lat, double lon, String place, double radiusM) {
    for (final c in clusters) {
      if (haversineM(c.lat, c.lon, lat, lon) <= radiusM) {
        // 简单滑动平均，避免簇中心被单个远点拉走。
        c.lat = (c.lat * c.count + lat) / (c.count + 1);
        c.lon = (c.lon * c.count + lon) / (c.count + 1);
        c.count++;
        if (place.trim().isNotEmpty) c.names.add(place);
        return c;
      }
    }
    final c = PlaceCluster(clusters.length, lat, lon);
    if (place.trim().isNotEmpty) c.names.add(place);
    clusters.add(c);
    return c;
  }
}

/// 生成周报。`nowMs` 用于确定“本周”和“近 28 天”窗口。
CommuteWeekReport analyzeCommute(
  List<CommuteTrip> trips, {
  required int nowMs,
  double clusterRadiusM = 200,
  int lookbackDays = 28,
}) {
  final now = DateTime.fromMillisecondsSinceEpoch(nowMs);
  final weekStart = _mondayOf(now);
  final lastWeekStart = weekStart.subtract(const Duration(days: 7));
  final lookback = weekStart.subtract(Duration(days: lookbackDays));
  final recent = trips
      .where(
        (t) =>
            t.startMs > lookback.millisecondsSinceEpoch &&
            t.startMs <= nowMs &&
            t.endMs > t.startMs,
      )
      .toList();

  final index = _ClusterIndex([]);
  final starts = <({CommuteTrip trip, PlaceCluster cluster})>[];
  final ends = <({CommuteTrip trip, PlaceCluster cluster})>[];
  for (final t in recent) {
    final a = index.assign(t.startLat, t.startLon, t.startPlace, clusterRadiusM);
    final b = index.assign(t.endLat, t.endLon, t.endPlace, clusterRadiusM);
    starts.add((trip: t, cluster: a));
    ends.add((trip: t, cluster: b));
  }

  // 时间权重：家 = 工作日夜间出现次数；公司 = 工作日通勤时段出现次数。
  final homeScore = <int, int>{};
  final workScore = <int, int>{};
  void score(PlaceCluster c, DateTime local, {required bool isStart}) {
    if (!_isWeekday(local)) return;
    final h = local.hour;
    // 家只看“到达”：晚上从公司出发不能被算成家，否则家和公司会撞簇。
    if (!isStart && (h >= 18 || h < 7)) {
      homeScore[c.id] = (homeScore[c.id] ?? 0) + 1;
    }
    final morningArrival = !isStart && h >= 7 && h < 11;
    final eveningDeparture = isStart && h >= 17 && h < 20;
    if (morningArrival || eveningDeparture) {
      workScore[c.id] = (workScore[c.id] ?? 0) + 1;
    }
  }

  for (final s in starts) {
    score(
      s.cluster,
      DateTime.fromMillisecondsSinceEpoch(s.trip.startMs),
      isStart: true,
    );
  }
  for (final e in ends) {
    score(
      e.cluster,
      DateTime.fromMillisecondsSinceEpoch(e.trip.endMs),
      isStart: false,
    );
  }

  PlaceCluster? best(Map<int, int> m) {
    if (m.isEmpty) return null;
    final sorted = m.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (sorted.first.value < 2) return null;
    for (final c in index.clusters) {
      if (c.id == sorted.first.key) return c;
    }
    return null;
  }

  final home = best(homeScore);
  final work = best(workScore);

  CommutePeriodStats collect(DateTime from, DateTime to) {
    final list = <CommuteTrip>[];
    for (final s in starts) {
      final t = s.trip;
      final dt = DateTime.fromMillisecondsSinceEpoch(t.startMs);
      if (dt.isBefore(from) || !dt.isBefore(to) || !_isWeekday(dt)) continue;
      final e = ends.firstWhere((e) => identical(e.trip, t));
      final a = s.cluster;
      final b = e.cluster;
      if (home == null || work == null) continue;
      final homeWork =
          (a.id == home.id && b.id == work.id) ||
          (a.id == work.id && b.id == home.id);
      if (homeWork) list.add(t);
    }
    if (list.isEmpty) return CommutePeriodStats.empty;
    final totalDur = list.fold<int>(0, (a, t) => a + t.durationMs);
    final totalKm = list.fold<double>(0, (a, t) => a + t.distanceM / 1000);
    return CommutePeriodStats(
      trips: list.length,
      avgDurationMs: (totalDur / list.length).round(),
      distanceKm: totalKm,
    );
  }

  final thisWeek = collect(
    weekStart,
    now.add(const Duration(milliseconds: 1)),
  );
  final lastWeek = collect(
    lastWeekStart,
    weekStart,
  );

  // 常走路线：非通勤的重复起终点组合（≥2 次）。
  final routeGroups = <String, List<CommuteTrip>>{};
  for (final s in starts) {
    final e = ends.firstWhere((e) => identical(e.trip, s.trip));
    final isCommute =
        home != null &&
        work != null &&
        ((s.cluster.id == home.id && e.cluster.id == work.id) ||
            (s.cluster.id == work.id && e.cluster.id == home.id));
    if (isCommute) continue;
    final key = '${s.cluster.id}->${e.cluster.id}';
    routeGroups.putIfAbsent(key, () => []).add(s.trip);
  }
  final routes = <RouteStat>[];
  for (final g in routeGroups.entries) {
    if (g.value.length < 2) continue;
    final parts = g.key.split('->');
    final from = index.clusters.firstWhere((c) => c.id == int.parse(parts[0]));
    final to = index.clusters.firstWhere((c) => c.id == int.parse(parts[1]));
    final dur = g.value.fold<int>(0, (a, t) => a + t.durationMs);
    final km = g.value.fold<double>(0, (a, t) => a + t.distanceM / 1000);
    routes.add(
      RouteStat(
        from: from,
        to: to,
        trips: g.value.length,
        avgDurationMs: (dur / g.value.length).round(),
        avgDistanceKm: km / g.value.length,
      ),
    );
  }
  routes.sort((a, b) => b.trips.compareTo(a.trips));

  final weeklyTrips = recent
      .where((t) => t.startMs >= weekStart.millisecondsSinceEpoch)
      .length;

  if (home == null || work == null) {
    return CommuteWeekReport(
      available: false,
      reason: '近 ${lookbackDays ~/ 7} 周还不足以识别家与公司（需工作日通勤 ≥2 次）',
      weekStart: weekStart,
      home: home,
      work: work,
      thisWeek: thisWeek,
      lastWeek: lastWeek,
      frequentRoutes: routes.take(5).toList(),
      weeklyTrips: weeklyTrips,
    );
  }
  return CommuteWeekReport(
    available: true,
    reason: '',
    weekStart: weekStart,
    home: home,
    work: work,
    thisWeek: thisWeek,
    lastWeek: lastWeek,
    frequentRoutes: routes.take(5).toList(),
    weeklyTrips: weeklyTrips,
  );
}

/// 从 Trip 提取周报输入（只取端点与时间，不复制整段轨迹）。
CommuteTrip commuteTripFromTrip(Trip trip) => CommuteTrip(
  id: trip.id,
  startMs: trip.startMs,
  endMs: trip.endMs,
  startLat: trip.points.isEmpty ? 0 : trip.points.first.lat,
  startLon: trip.points.isEmpty ? 0 : trip.points.first.lon,
  endLat: trip.points.isEmpty ? 0 : trip.points.last.lat,
  endLon: trip.points.isEmpty ? 0 : trip.points.last.lon,
  distanceM: trip.distanceM,
  startPlace: trip.startPlace,
  endPlace: trip.endPlace,
);

/// 四舍五入到整分钟，供 UI 展示。
String commuteDurationLabel(int ms) {
  if (ms <= 0) return '—';
  final minutes = (ms / 60000).round();
  if (minutes < 60) return '$minutes 分钟';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '$h 小时' : '$h 小时 $m 分';
}

/// 环比文案：+2 次 / -3 分钟。
String wowLabel(int? delta, {required String unit}) {
  if (delta == null) return '—';
  if (delta == 0) return '持平';
  final sign = delta > 0 ? '+' : '';
  return '$sign$delta $unit';
}

/// 诊断用：两点距离（测试/调用方辅助）。
double placeDistanceM(PlaceCluster a, PlaceCluster b) =>
    haversineM(a.lat, a.lon, b.lat, b.lon);
