import 'package:drive_track/models.dart';
import 'package:drive_track/streak.dart';
import 'package:drive_track/store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('StreakService', () {
    test('空数据返回 0 / 空 map', () {
      expect(StreakService.byTracks([]), isEmpty);
      expect(StreakService.globalLongestStreak([]), 0);
      expect(StreakService.totalTracksVisited([]), 0);
      expect(StreakService.weeklyForTrackId([], 'any'), 0);
    });

    test('单赛道单周 = 连续 1 周', () {
      // 2026-12-03 是周四，这一周的 ISO 周是 2026-W49
      final t = DateTime(2026, 12, 3).millisecondsSinceEpoch;
      final metas = [
        TripMeta('t1', TripMode.car, t, t + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 't1', trackName: '赛道A'),
      ];
      final s = StreakService.byTracks(metas);
      expect(s['t1']?.longestWeekStreak, 1);
    });

    test('同赛道连续 3 周 = 最长连续 3', () {
      // 构造 3 个间隔 7 天的赛道日（都是周四，保证在 ISO 周内）
      final base = DateTime(2026, 11, 12).millisecondsSinceEpoch; // 周四
      final metas = [
        for (var i = 0; i < 3; i++)
          TripMeta(
            't$i', TripMode.car,
            base + i * 7 * 86400_000,
            base + i * 7 * 86400_000 + 3600_000,
            5000, 0, false,
            isTrackMode: true, trackId: 'trackA', trackName: '赛道A',
          ),
      ];
      expect(StreakService.globalLongestStreak(metas), 3);
      expect(StreakService.weeklyForTrackId(metas, 'trackA'), 3);
    });

    test('同赛道隔周一次 = 连续 1', () {
      // 两个相差 14 天的记录——应该是 1 连续
      final base = DateTime(2026, 11, 12).millisecondsSinceEpoch;
      final metas = [
        TripMeta('t0', TripMode.car, base, base + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'trackA', trackName: '赛道A'),
        TripMeta('t1', TripMode.car, base + 14 * 86400_000,
            base + 14 * 86400_000 + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'trackA', trackName: '赛道A'),
      ];
      expect(StreakService.weeklyForTrackId(metas, 'trackA'), 1);
    });

    test('跨月截断：11月和12月的赛道日分别计入不同月', () {
      final nov = DateTime(2026, 11, 20).millisecondsSinceEpoch;
      final dec = DateTime(2026, 12, 5).millisecondsSinceEpoch;
      final metas = [
        TripMeta('n', TripMode.car, nov, nov + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'trackX', trackName: 'X'),
        TripMeta('d1', TripMode.car, dec, dec + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'trackX', trackName: 'X'),
        TripMeta('d2', TripMode.car, dec + 86400_000,
            dec + 86400_000 + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'trackX', trackName: 'X'),
      ];
      final s = StreakService.byTracks(metas);
      expect(s['trackX']?.monthlyDays['2026-11'], 1);
      expect(s['trackX']?.monthlyDays['2026-12'], 2);
    });

    test('同赛道多次记录合并：同一天多次跑只算一个赛道日', () {
      final day1 = DateTime(2026, 12, 1, 9).millisecondsSinceEpoch;
      final day1Later = DateTime(2026, 12, 1, 14).millisecondsSinceEpoch;
      final day2 = DateTime(2026, 12, 2).millisecondsSinceEpoch;
      final metas = [
        TripMeta('a', TripMode.car, day1, day1 + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'tr', trackName: 'TR'),
        TripMeta('b', TripMode.car, day1Later, day1Later + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'tr', trackName: 'TR'),
        TripMeta('c', TripMode.car, day2, day2 + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'tr', trackName: 'TR'),
      ];
      expect(StreakService.monthlyDaysForTrackId(metas, 'tr', '2026-12'), 2);
    });

    test('总赛道数正确统计', () {
      final base = DateTime(2026, 12, 1).millisecondsSinceEpoch;
      final metas = [
        TripMeta('a', TripMode.car, base, base + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'A', trackName: 'A'),
        TripMeta('b', TripMode.car, base, base + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'B', trackName: 'B'),
        // 无 trackId 的赛道行程不计入
        TripMeta('c', TripMode.car, base, base + 3600_000, 5000, 0, false,
            isTrackMode: true, trackName: '无ID赛道'),
        // 街道行程不计入
        TripMeta('d', TripMode.car, base, base + 3600_000, 5000, 80, false),
        // demo 不计入
        TripMeta('e', TripMode.car, base, base + 3600_000, 5000, 0, true,
            isTrackMode: true, trackId: 'C', trackName: 'C'),
      ];
      expect(StreakService.totalTracksVisited(metas), 2);
    });

    test('累计圈数按传入函数正确累加', () {
      final base = DateTime(2026, 12, 1).millisecondsSinceEpoch;
      final metas = [
        TripMeta('a', TripMode.car, base, base + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'T', trackName: 'T'),
        TripMeta('b', TripMode.car, base + 86400_000,
            base + 86400_000 + 3600_000, 5000, 0, false,
            isTrackMode: true, trackId: 'T', trackName: 'T'),
      ];
      int lapCount(String id) => id == 'a' ? 5 : 8;
      final total = StreakService.monthlyLapsForTrackId(
        metas, 'T', '2026-12', lapCountOf: lapCount,
      );
      expect(total, 13);
    });
  });

  group('isoWeekKey', () {
    test('2026-12-03（周四）归属于 2026-W49', () {
      final ms = DateTime(2026, 12, 3).millisecondsSinceEpoch;
      expect(isoWeekKey(ms), '2026-W49');
    });

    test('同一 ISO 周内的不同日期返回相同 key', () {
      final mon = DateTime(2026, 12, 7).millisecondsSinceEpoch;
      final sun = DateTime(2026, 12, 13).millisecondsSinceEpoch;
      expect(isoWeekKey(mon), isoWeekKey(sun));
    });

    test('相邻两周的 key 不同且可比较', () {
      final w1 = isoWeekKey(DateTime(2026, 12, 7).millisecondsSinceEpoch);
      final w2 = isoWeekKey(DateTime(2026, 12, 14).millisecondsSinceEpoch);
      expect(w1 != w2, true);
      expect(w1.compareTo(w2) < 0, true);
    });
  });

  group('monthKey', () {
    test('同月份相同', () {
      final a = DateTime(2026, 12, 1).millisecondsSinceEpoch;
      final b = DateTime(2026, 12, 31).millisecondsSinceEpoch;
      expect(monthKey(a), monthKey(b));
      expect(monthKey(a), '2026-12');
    });
    test('不同月份不同', () {
      final a = DateTime(2026, 11, 30).millisecondsSinceEpoch;
      final b = DateTime(2026, 12, 1).millisecondsSinceEpoch;
      expect(monthKey(a) != monthKey(b), true);
    });
  });
}
