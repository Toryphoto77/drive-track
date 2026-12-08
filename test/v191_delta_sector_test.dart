/// v1.9.1 测试中修复的三项赛道计时问题：
/// 1. 实时 Delta 改为按赛道位置逐点计算（positionDeltaMs），正负都显示；
/// 2. 分段刷紫的个人最佳纳入本次会话已完成圈，放慢圈正确降级；
/// 3. 三段切分口径（2 个切分点 → S1/S2/S3 三段）与赛中实时分段。
import 'package:drive_track/models.dart';
import 'package:drive_track/track_progress.dart';
import 'package:drive_track/track_session_display.dart';
import 'package:drive_track/track_timing.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _p(int t, double lat, double lon, {double speed = 20}) =>
    TrackPoint(
      timeMs: t,
      lat: lat,
      lon: lon,
      alt: 0,
      speed: speed,
      bearing: 0,
      hAcc: 3,
      vAcc: 3,
      speedAcc: 1,
      provider: 'gps',
      longG: 0,
      latG: 0,
      vertG: 0,
      pitch: 0,
      roll: 0,
      heading: 0,
      pressureHpa: 1013,
      calibrated: true,
    );

Lap _lap({
  required int number,
  required int durationMs,
  required List<int> sectorsMs,
  bool counted = true,
  int startMs = 0,
}) => Lap(
  number: number,
  startMs: startMs,
  endMs: startMs + durationMs,
  durationMs: durationMs,
  pausedMs: 0,
  dwellNotCounted: false,
  ruleNotCounted: !counted,
  sectorsMs: sectorsMs,
);

void main() {
  group('问题1 · 按位置的实时 Delta', () {
    // 中心线：沿经度从 (0,0) 到 (0,0.01)，共 11 个点。
    final centerline = [
      for (var i = 0; i <= 10; i++) GeoPoint(0, i * 0.001),
    ];
    const start = GeoPoint(0, 0);

    test('同一赛道位置：当前慢于参照圈得到正 delta，快于得到负 delta', () {
      // 参照圈：每 1 秒走一段（0.001 度），共 10 秒到终点。
      final ref = [
        for (var i = 0; i <= 10; i++) _p(i * 1000, 0, i * 0.001),
      ];
      // 当前圈跑到 50% 进度（0.005），用时 7 秒（比参照 5 秒慢 2 秒）。
      final cur = [
        _p(0, 0, 0),
        _p(7000, 0, 0.005),
      ];
      final delta = positionDeltaMs(
        centerline: centerline,
        start: start,
        currentPoints: cur,
        referencePoints: ref,
      );
      expect(delta, isNotNull);
      expect(delta, greaterThan(0)); // 慢 = 正
      expect(delta, closeTo(2000, 300));

      // 当前圈跑到 50% 只用 3 秒（比参照 5 秒快 2 秒）。
      final curFast = [
        _p(0, 0, 0),
        _p(3000, 0, 0.005),
      ];
      final deltaFast = positionDeltaMs(
        centerline: centerline,
        start: start,
        currentPoints: curFast,
        referencePoints: ref,
      );
      expect(deltaFast, isNotNull);
      expect(deltaFast, lessThan(0)); // 快 = 负
      expect(deltaFast, closeTo(-2000, 300));
    });

    test('delta 随每个中间点变化，不是只在分段点跳变', () {
      final ref = [
        for (var i = 0; i <= 10; i++) _p(i * 1000, 0, i * 0.001),
      ];
      // 匀速较慢：每 1.5 秒走一段。
      final d1 = positionDeltaMs(
        centerline: centerline,
        start: start,
        currentPoints: [_p(0, 0, 0), _p(1500, 0, 0.001)],
        referencePoints: ref,
      );
      final d2 = positionDeltaMs(
        centerline: centerline,
        start: start,
        currentPoints: [_p(0, 0, 0), _p(3000, 0, 0.002)],
        referencePoints: ref,
      );
      final d3 = positionDeltaMs(
        centerline: centerline,
        start: start,
        currentPoints: [_p(0, 0, 0), _p(4500, 0, 0.003)],
        referencePoints: ref,
      );
      expect(d1, isNotNull);
      expect(d2, isNotNull);
      expect(d3, isNotNull);
      // 三段都慢 500ms，但它们是三个不同进度的采样点。
      expect(d1, closeTo(500, 300));
      expect(d2, closeTo(1000, 300));
      expect(d3, closeTo(1500, 300));
    });

    test('中心线/点数不足时返回 null，调用方回退不编造', () {
      final ref = [
        for (var i = 0; i <= 10; i++) _p(i * 1000, 0, i * 0.001),
      ];
      expect(
        positionDeltaMs(
          centerline: [GeoPoint(0, 0)], // 不足 2 点
          start: start,
          currentPoints: [_p(0, 0, 0), _p(1000, 0, 0.001)],
          referencePoints: ref,
        ),
        isNull,
      );
      expect(
        positionDeltaMs(
          centerline: centerline,
          start: start,
          currentPoints: [_p(0, 0, 0)], // 不足 2 点
          referencePoints: ref,
        ),
        isNull,
      );
    });

    test('参照圈点集必须是单圈切片（lapSliceFrom 语义）', () {
      // 多圈整段轨迹里若直接用全部点做参照会跨圈错位；
      // 这里验证单圈切片在正确区间内可取到位置 delta。
      final full = [
        for (var lap = 0; lap < 2; lap++)
          for (var i = 0; i <= 10; i++)
            _p(lap * 10000 + i * 1000, 0, i * 0.001),
      ];
      final lap2Slice = full
          .where((p) => p.timeMs >= 10000 && p.timeMs <= 20000)
          .toList();
      // 含首尾两点（10000 与 20000）共 12 点。
      expect(lap2Slice.length, 12);
      final delta = positionDeltaMs(
        centerline: centerline,
        start: start,
        currentPoints: [_p(0, 0, 0), _p(6000, 0, 0.005)],
        referencePoints: lap2Slice,
      );
      expect(delta, isNotNull);
    });
  });

  group('问题1 · Delta 灵敏度与小 delta 可见性', () {
    test('灵敏度越高，同一小 delta 在条上占比越大', () {
      final low = deltaBarFraction(200, sensitivity: 1);
      final mid = deltaBarFraction(200, sensitivity: 3);
      final high = deltaBarFraction(200, sensitivity: 5);
      expect(low, lessThan(mid));
      expect(mid, lessThan(high));
      expect(high, greaterThan(0));
    });

    test('负 delta（更快）同样有可见占比，不是横线', () {
      // 取绝对值后与正 delta 对称（方向由 UI 左右位置表达）。
      final fast = deltaBarFraction(-200, sensitivity: 5);
      final slow = deltaBarFraction(200, sensitivity: 5);
      expect(fast, closeTo(slow, 1e-9));
      expect(fast, greaterThan(0.05));
    });
  });

  group('问题2 · 放慢圈不再误判紫色', () {
    Lap lap(int n, int s1, int s2, int s3, {bool counted = true}) =>
        _lap(number: n, durationMs: s1 + s2 + s3, sectorsMs: [s1, s2, s3], counted: counted);

    test('个人最佳纳入会话最快圈后，放慢圈同段降级为黄', () {
      // 历史最佳 S1 = 30000（很慢的旧记录），本次第3圈 S1 = 20000（最快）。
      final historical = <int>[30000, 30000, 30000];
      final laps = [
        lap(1, 28000, 28000, 28000),
        lap(2, 24000, 24000, 24000),
        lap(3, 20000, 20000, 20000), // 本节最快
      ];
      final merged = mergedSectorBests(historical, laps, 4);
      expect(merged[0], 20000); // 会话最佳取代旧历史最佳

      // 第4圈 S1 放慢到 22000：慢于合并后的个人最佳，但快于上一圈?
      // 上一圈（第3圈）S1 = 20000，22000 > 20000 → 黄（慢于上一圈）。
      final h = sectorHighlightFor(
        sectorMs: 22000,
        personalBestMs: merged[0],
        previousLapMs: laps.last.sectorsMs[0],
      );
      expect(h, SectorHighlight.yellow);
      expect(h, isNot(SectorHighlight.purple));
    });

    test('只有真正刷新个人最佳的那圈才判紫', () {
      final historical = <int>[30000, 30000, 30000];
      // 第3圈跑出 20000，此时会话最佳（不含当前圈）仍是历史 30000。
      final mergedBefore = mergedSectorBests(historical, [
        lap(1, 28000, 28000, 28000),
        lap(2, 24000, 24000, 24000),
      ], 3);
      expect(mergedBefore[0], 24000);
      // 第3圈 20000 < 24000 → 紫（刷新个人最佳）。
      final h = sectorHighlightFor(
        sectorMs: 20000,
        personalBestMs: mergedBefore[0],
        previousLapMs: 24000,
      );
      expect(h, SectorHighlight.purple);
    });

    test('不计圈与当前圈不参与个人最佳', () {
      final merged = mergedSectorBests(
        <int>[30000, 30000, 30000],
        [
          lap(1, 15000, 15000, 15000, counted: false), // 出场圈不计
          lap(2, 25000, 25000, 25000),
          lap(3, 10000, 10000, 10000), // 当前圈，不参与
        ],
        3,
      );
      expect(merged[0], 25000); // 只取计入的第2圈
    });
  });

  group('问题3 · 三段切分口径与赛中实时分段', () {
    TimedPoint _pt(int t, double lon) =>
        TimedPoint(timeMs: t, lat: 0, lon: lon, speed: 10);

    test('2 个分段点切出 S1/S2/S3 三段，段长之和等于圈速', () {
      final timer = LapTimer(
        startFinish: const GeoPoint(0, 0),
        sectorPoints: const [GeoPoint(0, 0.001), GeoPoint(0, 0.002)],
      );
      timer.addPoint(_pt(0, -0.001));
      timer.addPoint(_pt(1000, 0));
      timer.addPoint(_pt(11000, 0.0005));
      timer.addPoint(_pt(21000, 0.001)); // S1
      timer.addPoint(_pt(31000, 0.0015));
      timer.addPoint(_pt(41000, 0.002)); // S2
      timer.addPoint(TimedPoint(timeMs: 46000, lat: 0.002, lon: 0.002, speed: 10));
      timer.addPoint(TimedPoint(timeMs: 51000, lat: 0.002, lon: 0, speed: 10));
      timer.addPoint(_pt(61000, 0)); // 完圈

      final lap = timer.bestLap!;
      expect(lap.sectorsMs.length, 3); // 三段
      expect(lap.sectorsMs.reduce((a, b) => a + b), lap.durationMs);
    });

    test('赛中过 S1 立即有第1段用时，不需等整圈完成', () {
      final timer = LapTimer(
        startFinish: const GeoPoint(0, 0),
        sectorPoints: const [GeoPoint(0, 0.001), GeoPoint(0, 0.002)],
      );
      timer.addPoint(_pt(0, -0.001));
      timer.addPoint(_pt(1000, 0)); // 第1圈开始
      timer.addPoint(_pt(11000, 0.0005));
      expect(timer.currentCompletedSectorsMs, isEmpty); // 未过 S1
      timer.addPoint(_pt(21000, 0.001)); // 过 S1
      expect(timer.currentCompletedSectorsMs.length, 1); // 立即有 S1
      expect(timer.currentCompletedSectorsMs[0], 20000);
    });
  });
}
