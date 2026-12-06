/// Ghost 参照源：让用户从多个候选里切换，不再只有单一"参照圈"。
///
/// 本模块**零 Flutter 依赖**，可直接单测。UI 入口 GhostToggle bottom sheet
/// 与 GhostDeltaHUD 另见 ghost_delta_hud.dart。
///
/// ghost 插值复用 recording_map_page.dart 里的 ghostPositionForLap
/// （切出某圈 TrackPoint slice + 目标 elapsedMs），本模块只负责"从哪
/// 来一圈 + 一段 TrackPoint"。
///
/// 五种候选与任务描述一一对应：
/// 1. [sessionBest] — 当前 session（Trip）内最快圈（LapTimer.leaderboard[0]）
/// 2. [sessionLast] — 当前 session 上一个已完圈（计时页"上一圈"）
/// 3. [previousVisit] — Store 里同 trackId + isTrackMode + 非当前 Trip 的最佳圈
///                      （"我上次来这里"）
/// 4. [personalAllTime] — Store 里同 trackId 所有 Trip 的最佳圈最小者
///                      （"我个人历史最佳"）
/// 5. [cloudPublic] — cloud 模块公开桶里同 trackId 的最快圈；异步拉取，
///                      本模块同步返回 null（调用方可在 initState 预热）
/// 6. [customTrip] — 用户选某个 Trip 的某圈（扩展点，第一版在 BottomSheet
///                      里列 Trip 让用户点选）
///
/// 所有 provider 缺数据时返回 null，绝不编数。

import 'dart:math' as math;

import 'models.dart';
import 'store.dart';
import 'track_timing.dart';

/// Ghost 参照源种类。
enum GhostSource {
  /// 今天最快 — 当前 session 内最快圈。
  sessionBest,

  /// 上一圈 — 当前 session 上一个已完圈。
  sessionLast,

  /// 上次来这里 — Store 里同 trackId + 赛道模式 + 非当前 Trip 的最佳圈。
  previousVisit,

  /// 个人历史最佳 — Store 里同 trackId 所有 Trip 的最佳圈最小者。
  personalAllTime,

  /// 云端公开最快 — cloud 桶里同 trackId 的公开最佳圈（异步，
  /// 同步 provider 返回 null，UI 可先跳过）。
  cloudPublic,

  /// 自定义某 Trip 某圈 — 选中一个 Trip 后由 UI 指定圈号。
  customTrip,
}

extension GhostSourceLabel on GhostSource {
  String get zhName => switch (this) {
    GhostSource.sessionBest => '今日最快',
    GhostSource.sessionLast => '上一圈',
    GhostSource.previousVisit => '上次来这里',
    GhostSource.personalAllTime => '个人历史最佳',
    GhostSource.cloudPublic => '云端公开最快',
    GhostSource.customTrip => '自定义行程',
  };

  String get shortLabel => switch (this) {
    GhostSource.sessionBest => '今日最快',
    GhostSource.sessionLast => '上一圈',
    GhostSource.previousVisit => '上次',
    GhostSource.personalAllTime => '历史最佳',
    GhostSource.cloudPublic => '云端公开',
    GhostSource.customTrip => '自定义',
  };
}

/// 一条 Ghost 参照 — 切好的 [lap] + [points]（同 [ghostPositionForLap]
/// 的入参）以及显示标签。provider 全部返回这类值，UI 只负责渲染。
class GhostRef {
  final GhostSource source;
  final Lap lap;
  final List<TrackPoint> points;

  /// 显示名称（bottom sheet / HUD 用）。
  final String label;

  /// 源 TripId（customTrip / previousVisit / personalAllTime 填；
  /// session* 与 cloudPublic 可为 null）。
  final String? tripId;

  const GhostRef({
    required this.source,
    required this.lap,
    required this.points,
    required this.label,
    this.tripId,
  });
}

/// 单圈的 TrackPoint slice：[fromAllPoints] 按 [Lap.startMs / endMs]
/// 从原始点列表里切出圈内子段。纯函数，便于单测。
List<TrackPoint> lapSliceFrom(
  List<TrackPoint> all,
  Lap lap,
) {
  final out = <TrackPoint>[];
  for (final p in all) {
    if (p.timeMs < lap.startMs) continue;
    if (p.timeMs > lap.endMs) break; // TrackPoint.timeMs 单调递增
    out.add(p);
  }
  return out;
}

/// Ghost 数据提供者：从 Store / LapTimer / cloud 拉候选 GhostRef。
///
/// 注意 cloudPublic 是异步的（CloudService 没有同步"拿到公开圈"接口，
/// 公开桶按 user id + trip id 拉，按 trackId 倒查需要扫描），本 provider
/// 对它返回 null，UI 端第一版直接跳过该选项。后续补异步拉取。
class GhostSourceProvider {
  final Store store;
  /// 当前 Trip id；录制中可能还没生成（saveTrip 时才生成），
  /// 空串表示"不过滤同 Trip"（安全退化：本趟 Trip 若有 laps
  /// 可能和历史 Trip 重叠，但 race 期间 LapTimer 里还没 laps，
  /// 所以通常不会误选）。
  final String currentTripId;
  final String? trackId;
  final TripMode mode;

  GhostSourceProvider({
    required this.store,
    this.currentTripId = '',
    required this.trackId,
    required this.mode,
  });

  /// 从当前 LiveLapTimer + 当前 Trip.points 取"今日最快"或"上一圈"。
  /// 两个值都可同时取（UI 列两个选项），缺哪个返回 null。
  GhostRef? sessionBestRef({
    required List<TrackPoint> points,
    required LapTimer timer,
  }) {
    final best = timer.bestLap;
    if (best == null) return null;
    final slice = lapSliceFrom(points, best);
    if (slice.length < 2) return null;
    return GhostRef(
      source: GhostSource.sessionBest,
      lap: best,
      points: slice,
      label: GhostSource.sessionBest.zhName,
    );
  }

  GhostRef? sessionLastRef({
    required List<TrackPoint> points,
    required LapTimer timer,
  }) {
    // 取上一个已完圈（不计停留/规则排除）；currentLapNumber 号圈还在
    // 跑，lastLap 里可能就是当前圈（如果 currentLapNumber 刚完成），
    // 因此用 counted laps 里最后一个 number < currentLapNumber 的。
    final curNum = timer.currentLapNumber;
    Lap? lastCounted;
    for (final l in timer.laps.reversed) {
      if (l.counted && l.number < curNum) {
        lastCounted = l;
        break;
      }
    }
    if (lastCounted == null) return null;
    final slice = lapSliceFrom(points, lastCounted);
    if (slice.length < 2) return null;
    return GhostRef(
      source: GhostSource.sessionLast,
      lap: lastCounted,
      points: slice,
      label: '上一圈 · ${LapTimer.formatLapTime(lastCounted.durationMs)}',
    );
  }

  /// previousVisit + personalAllTime：**都**需要先把同赛道历史 Trip 从
  /// Store 里全量加载过来。这是本 provider 唯一的 async 边界。
  /// 调用方通常在进入赛道页时 await 一次，后续 build 时直接用缓存。
  Future<List<Trip>> loadTrackHistoryTrips({
    int maxCount = 20,
  }) async {
    if (trackId == null || trackId!.isEmpty) return const [];
    final metas = await store.loadIndex();
    final trackMetas = metas.where((m) {
      if (!m.isTrackMode) return false;
      if (m.trackId == null || m.trackId!.isEmpty) return false;
      if (m.trackId != trackId) return false;
      if (currentTripId.isNotEmpty && m.id == currentTripId) return false;
      return true;
    }).toList();
    trackMetas.sort((a, b) => b.startMs.compareTo(a.startMs)); // 新 → 旧
    final trips = <Trip>[];
    for (var i = 0; i < trackMetas.length && trips.length < maxCount; i++) {
      final t = await store.loadTrip(trackMetas[i].id);
      if (t != null) trips.add(t);
    }
    return trips;
  }

  /// 从 Trip 里挑出该 Trip 的"最佳计入圈"（带 points slice）。
  static ({Lap lap, List<TrackPoint> points, int durationMs})? _bestLapFromTrip(
    Trip trip,
  ) {
    final laps = trip.lapsJson.map(Lap.fromJson).toList();
    if (laps.isEmpty) return null;
    Lap? best;
    for (final l in laps) {
      if (l.counted && (best == null || l.durationMs < best.durationMs)) {
        best = l;
      }
    }
    if (best == null) return null;
    final slice = lapSliceFrom(trip.points, best);
    if (slice.length < 2) return null;
    return (
      lap: best,
      points: slice,
      durationMs: best.durationMs,
    );
  }

  GhostRef? previousVisitRef({required List<Trip> historyTrips}) {
    // 最新历史 Trip 的最佳圈（historyTrips 已按 startMs 新→旧排好）。
    for (final trip in historyTrips) {
      final b = _bestLapFromTrip(trip);
      if (b == null) continue;
      return GhostRef(
        source: GhostSource.previousVisit,
        lap: b.lap,
        points: b.points,
        label: '上次 · ${LapTimer.formatLapTime(b.durationMs)}',
        tripId: trip.id,
      );
    }
    return null;
  }

  GhostRef? personalAllTimeRef({required List<Trip> historyTrips}) {
    // 所有历史 Trip 里最佳圈最小者。
    GhostRef? best;
    for (final trip in historyTrips) {
      final b = _bestLapFromTrip(trip);
      if (b == null) continue;
      if (best == null || b.durationMs < best.lap.durationMs) {
        best = GhostRef(
          source: GhostSource.personalAllTime,
          lap: b.lap,
          points: b.points,
          label: '历史最佳 · ${LapTimer.formatLapTime(b.durationMs)}',
          tripId: trip.id,
        );
      }
    }
    return best;
  }

  /// 当前可选 GhostRef 列表（UI BottomSheet 用）。前两个来自 live
  /// LapTimer，后两个来自历史 Trip，cloudPublic 第一版跳过。
  /// [custom] 由 UI 选中 Trip 后再调 [customRef] 拿，这里不生成。
  List<GhostRef> collectAvailable({
    required List<TrackPoint> livePoints,
    required LapTimer timer,
    required List<Trip> historyTrips,
  }) {
    final list = <GhostRef>[];
    final sb = sessionBestRef(points: livePoints, timer: timer);
    if (sb != null) list.add(sb);
    final sl = sessionLastRef(points: livePoints, timer: timer);
    if (sl != null) list.add(sl);
    final pv = previousVisitRef(historyTrips: historyTrips);
    if (pv != null) list.add(pv);
    final pa = personalAllTimeRef(historyTrips: historyTrips);
    if (pa != null) list.add(pa);
    return list;
  }

  /// 从 Trip + 圈号构造 customTrip 参照。
  GhostRef? customRef({required Trip trip, required int lapNumber}) {
    final laps = trip.lapsJson.map(Lap.fromJson).toList();
    if (laps.isEmpty) return null;
    for (final l in laps) {
      if (l.number == lapNumber) {
        final slice = lapSliceFrom(trip.points, l);
        if (slice.length < 2) return null;
        return GhostRef(
          source: GhostSource.customTrip,
          lap: l,
          points: slice,
          label: '自定义 · ${LapTimer.formatLapTime(l.durationMs)}',
          tripId: trip.id,
        );
      }
    }
    return null;
  }
}

/// 计算两点间球面距离（米）的小工具，供 HUD 实时显示 ghost 距离。
double haversineDistanceM(
  double lat1,
  double lon1,
  double lat2,
  double lon2,
) {
  if (!lat1.isFinite || !lon1.isFinite || !lat2.isFinite || !lon2.isFinite) {
    return double.infinity;
  }
  final lat0 = (lat1 + lat2) / 2 * math.pi / 180;
  final dx = (lon2 - lon1) * 111320 * math.cos(lat0);
  final dy = (lat2 - lat1) * 110540;
  return math.sqrt(dx * dx + dy * dy);
}
