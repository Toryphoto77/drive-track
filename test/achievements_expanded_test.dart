import 'package:drive_track/models.dart';
import 'package:drive_track/my_page.dart';
import 'package:drive_track/store.dart';
import 'package:flutter_test/flutter_test.dart';

/// 成就计算的独立单测——不依赖 main.dart 的 Widget 状态，
/// 直接导入 streak.dart 和 models.dart 做纯函数验证。
///
/// main.dart 里的 _achievements() 函数逻辑上等价于 [AchievementComputer.compute]，
/// 后者把核心规则抽成了可单测的纯函数。
import 'package:drive_track/streak.dart';

/// 避免 my_page.dart 的 MyAchievement 和 models.dart 里的冲突。
/// （此处仅引用前者。）

class AchievementComputer {
  /// 与 main.dart._achievements() 同口径的纯函数计算。
  /// 输入：真实 TripMeta 列表 + trackBestLapMs 缓存。
  static List<MyAchievement> compute({
    required List<TripMeta> real,
    Map<String, int?> trackBestLapMs = const {},
  }) {
    final trackReal = real.where((m) => m.isTrackMode).toList();
    final streetReal = real.where((m) => !m.isTrackMode).toList();
    final streetDist = streetReal.fold(0.0, (a, m) => a + m.distanceM);
    final modes = real.map((m) => m.mode).toSet();

    final longestStreak = StreakService.globalLongestStreak(real);
    final totalTracks = StreakService.totalTracksVisited(real);

    // sessions by track
    final sessionsByTrack = <String, int>{};
    for (final m in trackReal) {
      final key = (m.trackId ?? '').isEmpty ? null : m.trackId!;
      if (key == null) continue;
      sessionsByTrack[key] = (sessionsByTrack[key] ?? 0) + 1;
    }
    final bestSessions = sessionsByTrack.isEmpty ? 0 : sessionsByTrack.values.reduce((a, b) => a > b ? a : b);

    // sessions by vehicle
    final sessionsByVehicle = <String, int>{};
    final tracksByVehicle = <String, Set<String>>{};
    for (final m in trackReal) {
      final vid = m.vehicleId;
      if (vid == null || vid.isEmpty) continue;
      sessionsByVehicle[vid] = (sessionsByVehicle[vid] ?? 0) + 1;
      final tid = (m.trackId ?? '').isEmpty ? null : m.trackId;
      if (tid != null) {
        tracksByVehicle.putIfAbsent(vid, () => <String>{});
        tracksByVehicle[vid]!.add(tid);
      }
    }
    final maxSessionsPerVehicle = sessionsByVehicle.isEmpty ? 0 : sessionsByVehicle.values.reduce((a, b) => a > b ? a : b);
    final maxTracksPerVehicle = tracksByVehicle.isEmpty
        ? 0
        : tracksByVehicle.values.map((s) => s.length).reduce((a, b) => a > b ? a : b);

    return [
      MyAchievement(title: '🏁 首次记录', achieved: real.isNotEmpty, progress: real.isNotEmpty ? 1 : 0),
      MyAchievement(title: '🚗 10 次行程', achieved: real.length >= 10, progress: (real.length / 10).clamp(0.0, 1.0)),
      MyAchievement(title: '🛣️ 累计 100 km', achieved: streetDist >= 100000, progress: (streetDist / 100000).clamp(0.0, 1.0)),
      MyAchievement(title: '🌏 累计 500 km', achieved: streetDist >= 500000, progress: (streetDist / 500000).clamp(0.0, 1.0)),
      MyAchievement(title: '⭐ 单次评分 90+', achieved: real.any((m) => m.score >= 90), progress: real.any((m) => m.score >= 90) ? 1 : 0),
      MyAchievement(title: '🎮 三种模式都跑过', achieved: modes.length >= 3, progress: (modes.length / 3).clamp(0.0, 1.0)),

      MyAchievement(title: '🔥 同赛道连续 3 周', achieved: longestStreak >= 3, progress: (longestStreak / 3).clamp(0.0, 1.0)),
      MyAchievement(title: '🏆 同赛道连续 4 周', achieved: longestStreak >= 4, progress: (longestStreak / 4).clamp(0.0, 1.0)),
      MyAchievement(title: '💯 单赛道 10 次赛道日', achieved: bestSessions >= 10, progress: (bestSessions / 10).clamp(0.0, 1.0)),
      MyAchievement(title: '🏅 单赛道 20 次赛道日', achieved: bestSessions >= 20, progress: (bestSessions / 20).clamp(0.0, 1.0)),
      MyAchievement(title: '🔢 跑过 5 条赛道', achieved: totalTracks >= 5, progress: (totalTracks / 5).clamp(0.0, 1.0)),
      MyAchievement(title: '🗺️ 跑过 10 条赛道', achieved: totalTracks >= 10, progress: (totalTracks / 10).clamp(0.0, 1.0)),

      MyAchievement(title: '🚙 单台车 10 次赛道日', achieved: maxSessionsPerVehicle >= 10, progress: (maxSessionsPerVehicle / 10).clamp(0.0, 1.0)),
      MyAchievement(title: '🛞 单台车 5 条赛道', achieved: maxTracksPerVehicle >= 5, progress: (maxTracksPerVehicle / 5).clamp(0.0, 1.0)),

      MyAchievement(title: '🔗 总赛道日 50+', achieved: trackReal.length >= 50, progress: (trackReal.length / 50).clamp(0.0, 1.0)),
      MyAchievement(title: '🎯 总行程 50 次', achieved: real.length >= 50, progress: (real.length / 50).clamp(0.0, 1.0)),
      MyAchievement(title: '🏁 总行程 100 次', achieved: real.length >= 100, progress: (real.length / 100).clamp(0.0, 1.0)),
    ];
  }
}

void main() {
  group('AchievementComputer (expanded)', () {
    test('空数据时所有成就未解锁', () {
      final r = AchievementComputer.compute(real: []);
      expect(r.length, 17);
      for (final a in r) {
        expect(a.achieved, false, reason: '${a.title} 应为 false');
      }
    });

    test('首次记录：有数据就解锁', () {
      final base = DateTime(2026, 12, 1).millisecondsSinceEpoch;
      final real = [
        TripMeta('a', TripMode.car, base, base + 3600_000, 5000, 80, false),
      ];
      final r = AchievementComputer.compute(real: real);
      final first = r.firstWhere((a) => a.title.startsWith('🏁'));
      expect(first.achieved, true);
    });

    test('10 次行程：9 次未解锁 / 10 次解锁', () {
      final base = DateTime(2026, 12, 1).millisecondsSinceEpoch;
      final nine = List.generate(9, (i) =>
          TripMeta('t$i', TripMode.car, base + i * 3600_000,
              base + i * 3600_000 + 1800_000, 1000, 50, false));
      expect(
        AchievementComputer.compute(real: nine).firstWhere((a) => a.title.startsWith('🚗 10')).achieved,
        false,
      );
      final ten = [
        ...nine,
        TripMeta('t9', TripMode.car, base + 9 * 3600_000,
            base + 9 * 3600_000 + 1800_000, 1000, 50, false),
      ];
      expect(
        AchievementComputer.compute(real: ten).firstWhere((a) => a.title.startsWith('🚗 10')).achieved,
        true,
      );
    });

    test('累计 100 km 按街道模式里程算，赛道不计入', () {
      final base = DateTime(2026, 12, 1).millisecondsSinceEpoch;
      // 一条 90km 街道 + 20km 赛道 = 街道只有 90km → 未解锁
      final almost = [
        TripMeta('s', TripMode.car, base, base + 3600_000, 90_000, 80, false),
        TripMeta('t', TripMode.car, base, base + 3600_000, 20_000, 0, false,
            isTrackMode: true, trackId: 'tr', trackName: 'TR'),
      ];
      expect(
        AchievementComputer.compute(real: almost).firstWhere((a) => a.title.startsWith('🛣️ 累计 100')).achieved,
        false,
      );
      // 一条 110km 街道 → 解锁
      final yes = [
        TripMeta('s', TripMode.car, base, base + 3600_000, 110_000, 80, false),
      ];
      expect(
        AchievementComputer.compute(real: yes).firstWhere((a) => a.title.startsWith('🛣️ 累计 100')).achieved,
        true,
      );
    });

    test('三种模式都跑过', () {
      final base = DateTime(2026, 12, 1).millisecondsSinceEpoch;
      final twoModes = [
        TripMeta('c', TripMode.car, base, base + 3600_000, 5000, 80, false),
        TripMeta('m', TripMode.moto, base, base + 3600_000, 5000, 75, false),
      ];
      expect(
        AchievementComputer.compute(real: twoModes).firstWhere((a) => a.title.startsWith('🎮')).achieved,
        false,
      );
      final threeModes = [
        ...twoModes,
        TripMeta('k', TripMode.kart, base, base + 3600_000, 5000, 0, false),
      ];
      expect(
        AchievementComputer.compute(real: threeModes).firstWhere((a) => a.title.startsWith('🎮')).achieved,
        true,
      );
    });

    test('同赛道连续 3 周', () {
      final base = DateTime(2026, 11, 12).millisecondsSinceEpoch;
      final twoWeeks = [
        for (var i = 0; i < 2; i++)
          TripMeta('t$i', TripMode.car,
              base + i * 7 * 86400_000,
              base + i * 7 * 86400_000 + 3600_000,
              5000, 0, false,
              isTrackMode: true, trackId: 'A', trackName: 'A'),
      ];
      expect(
        AchievementComputer.compute(real: twoWeeks).firstWhere((a) => a.title.startsWith('🔥 同赛道连续 3')).achieved,
        false,
      );
      final threeWeeks = [
        ...twoWeeks,
        TripMeta('t2', TripMode.car,
            base + 2 * 7 * 86400_000,
            base + 2 * 7 * 86400_000 + 3600_000,
            5000, 0, false,
            isTrackMode: true, trackId: 'A', trackName: 'A'),
      ];
      expect(
        AchievementComputer.compute(real: threeWeeks).firstWhere((a) => a.title.startsWith('🔥 同赛道连续 3')).achieved,
        true,
      );
    });

    test('跑过 5 条赛道', () {
      final base = DateTime(2026, 12, 1).millisecondsSinceEpoch;
      final four = [
        for (var i = 0; i < 4; i++)
          TripMeta('t$i', TripMode.car, base, base + 3600_000, 5000, 0, false,
              isTrackMode: true, trackId: 'T$i', trackName: 'T$i'),
      ];
      expect(
        AchievementComputer.compute(real: four).firstWhere((a) => a.title.startsWith('🔢 跑过 5')).achieved,
        false,
      );
      final five = [
        ...four,
        TripMeta('t4', TripMode.car, base, base + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'T4', trackName: 'T4'),
      ];
      expect(
        AchievementComputer.compute(real: five).firstWhere((a) => a.title.startsWith('🔢 跑过 5')).achieved,
        true,
      );
    });

    test('MyAchievement 新字段默认 null 向后兼容', () {
      const a = MyAchievement(title: 'test', achieved: false);
      expect(a.iconName, isNull);
      expect(a.desc, isNull);
      expect(a.progress, isNull);
    });
  });
}
