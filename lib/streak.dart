import 'store.dart';

/// ISO 8601 周序号：年 + 周（1–53）。
/// 同一自然日在本地时区下归属于某一周；周一为一周之首。
String isoWeekKey(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  // ISO 周：周四所在年的第一周。常规做法是取该日期所在周的周四，
  // 再从该周四推算年 + 周序号。
  final weekday = d.weekday; // 1=周一 … 7=周日
  // 找本周周四（周一-3，周二-2 … 周日+3）
  final thursdayOffset = 4 - weekday;
  final thursday = d.add(Duration(days: thursdayOffset));
  final year = thursday.year;
  // 计算该年的第一天是周几，决定第一周起始
  final jan1 = DateTime(year, 1, 1);
  // 第一个周四是 1月(4 - jan1.weekday) + 1 天
  final firstThursday = DateTime(
    year,
    1,
    1 + (4 - jan1.weekday),
  );
  final diffDays = thursday.difference(firstThursday).inDays;
  final week = (diffDays ~/ 7) + 1;
  return '$year-W${week.toString().padLeft(2, '0')}';
}

/// 月键：YYYY-MM（自然月，本地时区）。
String monthKey(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}';
}

/// 赛道日连续打卡 / 月度统计的纯函数服务。
///
/// 全部方法都是静态纯函数，输入 [TripMeta] 列表 + 可选的
/// {TripId -> Trip} 映射（需要圈数时才传），不读 Store 本身，
/// 便于单测和在 main.dart 里直接用。
class StreakService {
  StreakService._();

  /// 按赛道聚合的全部统计结果。
  ///
  /// 返回 map：trackId -> [TrackStats]（一条即可，已聚合）。
  /// key 为空时忽略（isTrackMode 未绑定赛道的老数据）。
  /// 可选参数 [lapCountOf] 接收一个函数 (tripId) => lapCount，
  /// 用于从外部数据源（如 Trip.lapsJson）取圈数；不传时 monthlyLaps 全为 0。
  static Map<String, TrackStats> byTracks(
    List<TripMeta> metas, {
    int Function(String tripId)? lapCountOf,
  }) {
    final filtered = metas
        .where((m) => m.isTrackMode && !m.demo && (m.trackId?.isNotEmpty ?? false))
        .toList();
    // trackId -> {weekKey -> Set<int startMs>}
    final weekSets = <String, Map<String, Set<int>>>{};
    final monthSets = <String, Map<String, Set<int>>>{};
    final monthLaps = <String, Map<String, int>>{};
    final trackDayCounts = <String, int>{};

    for (final m in filtered) {
      final tid = m.trackId!;
      final week = isoWeekKey(m.startMs);
      final month = monthKey(m.startMs);
      // 自然日键：同一天不同时间的多次记录合并成一个赛道日。
      final day = trackDayKeyOf(m.startMs);

      weekSets.putIfAbsent(tid, () => <String, Set<int>>{});
      weekSets[tid]!.putIfAbsent(week, () => <int>{});
      weekSets[tid]![week]!.add(day.hashCode);

      monthSets.putIfAbsent(tid, () => <String, Set<int>>{});
      monthSets[tid]!.putIfAbsent(month, () => <int>{});
      monthSets[tid]![month]!.add(day.hashCode);

      if (lapCountOf != null) {
        monthLaps.putIfAbsent(tid, () => <String, int>{});
        monthLaps[tid]![month] = (monthLaps[tid]![month] ?? 0) + lapCountOf(m.id);
      }

      trackDayCounts[tid] = (trackDayCounts[tid] ?? 0) + 1;
    }

    final result = <String, TrackStats>{};
    for (final tid in weekSets.keys) {
      final weeks = weekSets[tid]!.keys.toList()..sort();
      final monthlyDays = <String, int>{};
      for (final e in monthSets[tid]!.entries) {
        monthlyDays[e.key] = e.value.length;
      }
      final monthlyLaps = monthLaps[tid] ?? const <String, int>{};
      result[tid] = TrackStats(
        trackId: tid,
        longestWeekStreak: _longestStreak(weeks),
        totalSessions: trackDayCounts[tid] ?? 0,
        monthlyDays: monthlyDays,
        monthlyLaps: Map<String, int>.from(monthlyLaps),
      );
    }
    return result;
  }

  /// 某赛道的周连续：按 ISO 周排序后计算最长连续。
  /// [weeks] 必须已按字典序排好（isoWeekKey 的字典序即时间序）。
  static int _longestStreak(List<String> weeks) {
    if (weeks.isEmpty) return 0;
    // 相邻两周若相同（去重后）跳过；若相差 1 周则连续；否则重置。
    final unique = weeks.toSet().toList()..sort();
    var best = 1;
    var cur = 1;
    for (var i = 1; i < unique.length; i++) {
      if (_weekDiffIsOne(unique[i - 1], unique[i])) {
        cur++;
        if (cur > best) best = cur;
      } else {
        cur = 1;
      }
    }
    return best;
  }

  /// 两个 ISO 周 key 是否相邻（中间只差一周）。
  static bool _weekDiffIsOne(String a, String b) {
    final ax = _parseWeek(a);
    final bx = _parseWeek(b);
    if (ax == null || bx == null) return false;
    // 转为距 1970-01-01 的周序数
    final weekA = ax.$1 * 53 + ax.$2;
    final weekB = bx.$1 * 53 + bx.$2;
    return (weekB - weekA).abs() == 1;
  }

  /// 解析 ISO 周 key：(year, week)。
  static (int, int)? _parseWeek(String k) {
    final m = RegExp(r'^(\d{4})-W(\d{1,2})$').firstMatch(k);
    if (m == null) return null;
    return (int.parse(m.group(1)!), int.parse(m.group(2)!));
  }

  /// 某赛道的最长连续周数（含自身）。无数据返回 0。
  static int weeklyForTrackId(List<TripMeta> metas, String trackId) {
    final stats = byTracks(metas);
    return stats[trackId]?.longestWeekStreak ?? 0;
  }

  /// 某赛道在指定月（YYYY-MM）的赛道日次数。
  static int monthlyDaysForTrackId(
    List<TripMeta> metas,
    String trackId,
    String monthYYYYMM,
  ) {
    final stats = byTracks(metas);
    return stats[trackId]?.monthlyDays[monthYYYYMM] ?? 0;
  }

  /// 某赛道在指定月（YYYY-MM）的累计圈数。
  static int monthlyLapsForTrackId(
    List<TripMeta> metas,
    String trackId,
    String monthYYYYMM, {
    required int Function(String tripId) lapCountOf,
  }) {
    final stats = byTracks(metas, lapCountOf: lapCountOf);
    return stats[trackId]?.monthlyLaps[monthYYYYMM] ?? 0;
  }

  /// 全部赛道里的最长连续周数。
  static int globalLongestStreak(List<TripMeta> metas) {
    final s = byTracks(metas);
    if (s.isEmpty) return 0;
    return s.values
        .map((e) => e.longestWeekStreak)
        .reduce((a, b) => a > b ? a : b);
  }

  /// 当前自然月的赛道日总数（不限赛道）。
  static int currentMonthTrackDays(List<TripMeta> metas) {
    final now = DateTime.now();
    final k = monthKey(DateTime(now.year, now.month).millisecondsSinceEpoch);
    final dayKeys = <String>{};
    for (final m in metas) {
      if (!m.isTrackMode || m.demo) continue;
      if (monthKey(m.startMs) != k) continue;
      dayKeys.add(trackDayKeyOf(m.startMs));
    }
    return dayKeys.length;
  }

  /// 总赛道数（isTrackMode 且绑定 trackId 的唯一值数量）。
  static int totalTracksVisited(List<TripMeta> metas) {
    final s = <String>{};
    for (final m in metas) {
      if (!m.isTrackMode || m.demo) continue;
      if (m.trackId != null && m.trackId!.isNotEmpty) s.add(m.trackId!);
    }
    return s.length;
  }
}

/// 单赛道聚合结果。
class TrackStats {
  final String trackId;
  final int longestWeekStreak;
  final int totalSessions;
  /// 月键 YYYY-MM -> 该月赛道日次数（自然日去重）。
  final Map<String, int> monthlyDays;
  /// 月键 YYYY-MM -> 该月累计圈数（仅当传入 lapCountOf 时有效）。
  final Map<String, int> monthlyLaps;
  const TrackStats({
    required this.trackId,
    required this.longestWeekStreak,
    required this.totalSessions,
    required this.monthlyDays,
    required this.monthlyLaps,
  });
}

/// 把圈数映射函数抽出来：防止 streak.dart 反向依赖 Trip。
/// 调用方传入 `(id) => trip.lapsJson.length` 即可。
int countLapsFromTripJson(List<Map<String, dynamic>> lapsJson) {
  return lapsJson.length;
}

/// 赛道日键（同 [track_day_log.dart] 内的 trackDayKey，这里本地复制
/// 避免跨文件循环引用；语义完全一致）。
String trackDayKeyOf(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}
