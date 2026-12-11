/// 车手进步曲线纯函数测试。
/// - 只统计有效圈、按时间升序、个人最佳/最近/差值口径；
/// - 趋势斜率符号（负数=进步）与样本不足不下结论；
/// - 移动平均 / 近段对早段对比；
/// - 圈速格式化。
import 'package:drive_track/rider_progress.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const day = 86400000;
  final base = DateTime(2026, 1, 1).millisecondsSinceEpoch;

  RiderSession s(int i, int lapMs, {int? startMs, double score = 80}) =>
      RiderSession(
        id: 's$i',
        startMs: startMs ?? base + i * day,
        bestLapMs: lapMs,
        score: score,
      );

  group('buildLapProgress', () {
    test('空/无有效圈返回空结果，不给假最佳', () {
      final empty = buildLapProgress([]);
      expect(empty.isEmpty, isTrue);
      expect(empty.personalBestMs, isNull);
      expect(empty.direction, TrendDirection.flat);

      final noLaps = buildLapProgress([
        RiderSession(id: 'a', startMs: base, bestLapMs: null),
        RiderSession(id: 'b', startMs: base + day, bestLapMs: 0),
      ]);
      expect(noLaps.isEmpty, isTrue);
    });

    test('按时间升序，个人最佳取最小，最近取最后一场', () {
      // 乱序输入：60s / 58s / 62s（时间分别是第 0/1/2 天）。
      final series = buildLapProgress([
        s(2, 62000),
        s(0, 60000),
        s(1, 58000),
      ]);
      expect(series.points.map((p) => p.bestLapMs).toList(), [60000, 58000, 62000]);
      expect(series.personalBestMs, 58000);
      expect(series.lastLapMs, 62000);
      expect(series.lastVsBestMs, 4000); // 最近比最佳慢 4s
    });

    test('圈速持续下降=进步，斜率为负', () {
      final series = buildLapProgress([s(0, 62000), s(1, 60000), s(2, 58000)]);
      expect(series.direction, TrendDirection.improving);
      expect(series.slopeMsPerDay, lessThan(0));
    });

    test('圈速持续上升=退步，斜率为正', () {
      final series = buildLapProgress([s(0, 58000), s(1, 60000), s(2, 62000)]);
      expect(series.direction, TrendDirection.declining);
      expect(series.slopeMsPerDay, greaterThan(0));
    });

    test('样本不足 3 场不下趋势结论', () {
      final series = buildLapProgress([s(0, 62000), s(1, 58000)]);
      expect(series.sampleCount, 2);
      expect(series.direction, TrendDirection.flat);
      expect(series.slopeMsPerDay, 0);
      // 但个人最佳/最近仍照常给出。
      expect(series.personalBestMs, 58000);
    });

    test('同一天多场（时间跨度为 0）无斜率，不误判进步', () {
      final series = buildLapProgress([
        RiderSession(id: 'a', startMs: base, bestLapMs: 62000),
        RiderSession(id: 'b', startMs: base, bestLapMs: 60000),
        RiderSession(id: 'c', startMs: base, bestLapMs: 58000),
      ]);
      expect(series.slopeMsPerDay, 0);
      expect(series.direction, TrendDirection.flat);
    });
  });

  group('movingAverageBestLap', () {
    test('不足一窗按现有样本取均值', () {
      final pts = buildLapProgress([
        s(0, 60000),
        s(1, 62000),
      ]).points;
      expect(movingAverageBestLap(pts, window: 5), 61000);
    });

    test('超过一窗只取最近 window 场', () {
      final pts = buildLapProgress([
        s(0, 50000),
        s(1, 60000),
        s(2, 62000),
        s(3, 64000),
      ]).points;
      expect(movingAverageBestLap(pts, window: 2), 63000);
    });

    test('空列返回 null', () {
      expect(movingAverageBestLap([]), isNull);
    });
  });

  group('recentVsEarlierMs', () {
    test('近段更快返回负数', () {
      final pts = buildLapProgress([
        s(0, 62000),
        s(1, 61000),
        s(2, 60000),
        s(3, 59000),
        s(4, 58000),
        s(5, 57000),
      ]).points;
      final d = recentVsEarlierMs(pts, segment: 3);
      expect(d, isNotNull);
      expect(d, lessThan(0)); // 57500 - 61000
    });

    test('样本不足 2*segment 返回 null', () {
      final pts = buildLapProgress([s(0, 60000), s(1, 58000)]).points;
      expect(recentVsEarlierMs(pts, segment: 3), isNull);
    });
  });

  test('formatLapMs 输出 m:ss.mmm，无效给占位', () {
    expect(formatLapMs(62000), '1:02.000');
    expect(formatLapMs(58500), '0:58.500');
    expect(formatLapMs(null), '--:--.---');
    expect(formatLapMs(0), '--:--.---');
  });
}
