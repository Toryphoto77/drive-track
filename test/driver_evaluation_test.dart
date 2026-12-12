/// 驾驶评估（VDE 风格「冠军教练」层）回归。
///
/// 口径检查点：
/// - 合成 G：标定点取实测 long/lat，未标定点按 v·ω / dv/dt 估算，都不行就 NaN；
/// - 潜力只在「本场同弯有更快的圈」时给出，没有可比圈一律 0 + 说明；
/// - 潜力 = 本圈该弯 − 本场同弯最好，理论圈 = 本圈 − 所有潜力之和；
/// - 抓地利用度用本圈 G 的 95 分位当分母（本场相对，不是绝对标准）；
/// - 数据不足（点少 / 无弯）不编分数。
import 'package:drive_track/corner_analysis.dart';
import 'package:drive_track/driver_evaluation.dart';
import 'package:drive_track/models.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(
  int t,
  double speedMps, {
  double latG = 0,
  double longG = 0,
  double bearing = 0,
  bool calibrated = true,
}) =>
    TrackPoint(
      timeMs: t,
      lat: 31.3,
      lon: 121.5,
      alt: 10,
      speed: speedMps,
      bearing: bearing,
      hAcc: 5,
      vAcc: 8,
      speedAcc: 0.5,
      provider: 'gps',
      longG: longG,
      latG: latG,
      vertG: 0,
      pitch: 0,
      roll: 0,
      heading: bearing,
      pressureHpa: 1013,
      calibrated: calibrated,
    );

/// 一段带一个左弯的轨迹：200m 直道加速 → 刹车 → 弯心 → 出弯加速。
/// 每 100ms 一个点，共 60 点（6s）。
List<TrackPoint> _cornerLap({
  required int startMs,
  double apexSpeed = 15,
  bool calibrated = true,
}) {
  final pts = <TrackPoint>[];
  for (var i = 0; i < 60; i++) {
    final t = startMs + i * 100;
    // 速度：0~20 加速到 30，20~30 刹到 apexSpeed，30~60 加速到 28。
    double v;
    if (i < 20) {
      v = 20 + i * 0.5;
    } else if (i < 30) {
      v = 30 - (30 - apexSpeed) * ((i - 20) / 10);
    } else {
      v = apexSpeed + (28 - apexSpeed) * ((i - 30) / 30);
    }
    // 航向：25~35 点左转共 90°。
    final bearing = i < 25
        ? 0.0
        : i > 35
            ? 90.0
            : (i - 25) * 9.0;
    final latG = i >= 25 && i <= 35 ? 1.2 : 0.0;
    final longG = i > 20 && i < 30 ? -1.0 : 0.4;
    pts.add(_pt(t, v, latG: latG, longG: longG, bearing: bearing, calibrated: calibrated));
  }
  return pts;
}

/// 把整段轨迹声明成「一个弯」：入弯 25、弯心 30、出弯 35。
CornerAnalysis _corner({
  int index = 1,
  int entry = 25,
  int apex = 30,
  int exit = 35,
  double entryKmh = 100,
  double apexKmh = 54,
  double exitKmh = 80,
  double apexDistanceM = 300,
  double lengthM = 120,
}) =>
    CornerAnalysis(
      index: index,
      direction: CornerDirection.left,
      entryIndex: entry,
      apexIndex: apex,
      exitIndex: exit,
      entryKmh: entryKmh,
      apexKmh: apexKmh,
      exitKmh: exitKmh,
      minKmh: apexKmh,
      durationMs: 1000,
      lengthM: lengthM,
      lineSpanM: 12,
      apexDistanceM: apexDistanceM,
      maxLateralG: 1.2,
    );

void main() {
  group('合成 G 序列', () {
    test('标定点取实测 long/lat 的合成值', () {
      final g = driverCombinedG([
        _pt(0, 10, latG: 0.6, longG: 0.8),
        _pt(100, 10, latG: 1.0, longG: 0.0),
      ]);
      expect(g[0], closeTo(1.0, 1e-6));
      expect(g[1], closeTo(1.0, 1e-6));
    });

    test('未标定点按 v·ω 与 dv/dt 估算，都没有则 NaN', () {
      // 车速 20m/s，航向 0.5s 内转 0.1rad → 横向 ≈ 20*0.2/9.8 ≈ 0.41g
      final g = driverCombinedG([
        _pt(0, 20, bearing: 0, calibrated: false),
        _pt(500, 20, bearing: 5.73, calibrated: false),
        _pt(1000, 20, bearing: 11.46, calibrated: false),
      ]);
      expect(g[0].isNaN, isTrue); // 首点没有前后邻点，无法差分
      expect(g[1], greaterThan(0.2));
      expect(g[1], lessThan(0.8));
    });
  });

  test('percentileOf 取稳健上限，单点/空集安全', () {
    expect(percentileOf([1, 2, 3, 4, 5], 0.95), 5);
    expect(percentileOf([2.0], 0.95), 2.0);
    expect(percentileOf(const [], 0.95).isNaN, isTrue);
  });

  test('gradeOf 阈值 A/B/C/D', () {
    expect(gradeOf(90), 'A');
    expect(gradeOf(85), 'A');
    expect(gradeOf(80), 'B');
    expect(gradeOf(60), 'C');
    expect(gradeOf(40), 'D');
  });

  group('整圈评估', () {
    test('跨圈同弯：给出本场最好成绩与可省毫秒，理论圈 = 本圈 − 潜力', () {
      final slow = _cornerLap(startMs: 0);
      final fast = _cornerLap(startMs: 0, apexSpeed: 22);
      // 被评估圈慢：entry→exit 的实测跨度更长（把出弯点推后 200ms）。
      final analyzed = LapCorners(
        lapNumber: 2,
        points: slow.map((p) => p).toList(),
        corners: [_corner(exit: 37)],
        durationMs: 6000,
      );
      final session = [
        LapCorners(
          lapNumber: 1,
          points: fast,
          corners: [_corner()],
          durationMs: 5800,
        ),
        analyzed,
      ];
      final eval = buildDriverEvaluation(analyzed: analyzed, session: session);
      expect(eval.corners.length, 1);
      final c = eval.corners.single;
      expect(c.bestLapNumber, 1);
      expect(c.bestMs, closeTo(1000, 1)); // 快圈 30→35 共 500ms?? 见下
      expect(c.potentialMs, greaterThan(0));
      expect(eval.potentialMs, c.potentialMs);
      expect(eval.theoreticalMs, closeTo(6000 - c.potentialMs, 0.5));
      expect(eval.limitations, isEmpty);
    });

    test('只有一圈：潜力为 0 并给出说明，不编跨圈结论', () {
      final pts = _cornerLap(startMs: 0);
      final analyzed = LapCorners(
        lapNumber: 1,
        points: pts,
        corners: [_corner()],
        durationMs: 6000,
      );
      final eval = buildDriverEvaluation(analyzed: analyzed, session: [analyzed]);
      expect(eval.corners.single.potentialMs, 0);
      expect(eval.potentialMs, 0);
      expect(eval.theoreticalMs, 6000);
      expect(
        eval.limitations.any((l) => l.contains('只有这一圈')),
        isTrue,
      );
    });

    test('未标定 IMU：标注 G 值来自 GPS 估算', () {
      final pts = _cornerLap(startMs: 0, calibrated: false);
      final analyzed = LapCorners(
        lapNumber: 1,
        points: pts,
        corners: [_corner()],
        durationMs: 6000,
      );
      final eval = buildDriverEvaluation(analyzed: analyzed, session: [analyzed]);
      expect(eval.gpsEstimated, isTrue);
      expect(eval.corners.single.gpsEstimated, isTrue);
      expect(eval.limitations.any((l) => l.contains('未标定 IMU')), isTrue);
    });

    test('点太少 / 无弯：空结果 + 说明，不给分数', () {
      final tiny = LapCorners(
        lapNumber: 1,
        points: [_pt(0, 10)],
        corners: const [],
        durationMs: 0,
      );
      final e1 = buildDriverEvaluation(analyzed: tiny, session: [tiny]);
      expect(e1.isEmpty, isTrue);
      expect(e1.limitations, isNotEmpty);

      final noCorner = LapCorners(
        lapNumber: 1,
        points: _cornerLap(startMs: 0),
        corners: const [],
        durationMs: 6000,
      );
      final e2 = buildDriverEvaluation(analyzed: noCorner, session: [noCorner]);
      expect(e2.isEmpty, isTrue);
      expect(e2.limitations.any((l) => l.contains('没有识别到弯道')), isTrue);
    });

    test('逐弯按可省毫秒降序，topFocus 只给有潜力的', () {
      final pts = _cornerLap(startMs: 0);
      final analyzed = LapCorners(
        lapNumber: 2,
        points: pts,
        corners: [
          _corner(index: 1, apexDistanceM: 200, exit: 37),
          _corner(index: 2, apexDistanceM: 900, entry: 40, apex: 45, exit: 47),
        ],
        durationMs: 6000,
      );
      final fast = _cornerLap(startMs: 0, apexSpeed: 24);
      final session = [
        LapCorners(lapNumber: 1, points: fast, corners: [
          _corner(index: 1, apexDistanceM: 200),
          _corner(index: 2, apexDistanceM: 900, entry: 40, apex: 45, exit: 47,
              apexKmh: 70),
        ], durationMs: 5700),
        analyzed,
      ];
      final eval = buildDriverEvaluation(analyzed: analyzed, session: session);
      expect(eval.corners.length, 2);
      expect(eval.corners.first.potentialMs,
          greaterThanOrEqualTo(eval.corners.last.potentialMs));
      for (final f in eval.topFocus(3)) {
        expect(f.potentialMs, greaterThan(0));
      }
      expect(eval.gradeScore, inInclusiveRange(0, 100));
    });
  });
}
