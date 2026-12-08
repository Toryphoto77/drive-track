import 'dart:math' as math;

import 'package:drive_track/models.dart';
import 'package:drive_track/track_analysis_page.dart';
import 'package:drive_track/track_analysis_pro_page.dart';
import 'package:drive_track/track_timing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, double lat, double lon, double speed) => TrackPoint(
  timeMs: t,
  lat: lat,
  lon: lon,
  alt: 10,
  speed: speed,
  bearing: 0,
  hAcc: 3,
  vAcc: 5,
  speedAcc: 0.3,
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

Lap _lap(int number, int start, int end) => Lap(
  number: number,
  startMs: start,
  endMs: end,
  durationMs: end - start,
  pausedMs: 0,
  dwellNotCounted: false,
  sectorsMs: const [20000, 20000, 20000],
);

void main() {
  testWidgets('赛道分析页提供进阶分析入口并打开增强工作台', (tester) async {
    final points = <TrackPoint>[];
    for (var lap = 0; lap < 3; lap++) {
      final start = lap * 60000;
      for (var i = 0; i < 30; i++) {
        points.add(
          _pt(
            start + i * 1000,
            31.0 + 0.001 * (i % 7),
            121.0 + 0.001 * i,
            25,
          ),
        );
      }
    }
    final trip = Trip(
      id: 'pro-ui',
      mode: TripMode.car,
      startMs: 0,
      endMs: 87000,
      points: points,
      events: const [],
      score: 0,
      subScores: const {},
      scoreReasons: const [],
      trackId: 'shanghai',
      trackName: '上海',
      isTrackMode: true,
    );
    final laps = [
      _lap(1, 0, 29000),
      _lap(2, 60000, 89000),
      _lap(3, 120000, 149000),
    ];

    await tester.pumpWidget(
      MaterialApp(home: TrackAnalysisPage(trip: trip, laps: laps)),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    expect(find.byKey(const ValueKey('openProAnalysis')), findsOneWidget);
    final entry = tester.widget<InkWell>(
      find.byKey(const ValueKey('openProAnalysis')),
    );
    entry.onTap!();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.text('进阶赛道分析'), findsWidgets);
    expect(find.byKey(const ValueKey('proShareReport')), findsOneWidget);
    expect(find.byKey(const ValueKey('proVideoCompare')), findsOneWidget);
    expect(find.text('对齐轴'), findsOneWidget);
    expect(find.text('走线热力图 · 理想圈'), findsOneWidget);
    expect(find.text('走线分析 · 赛道坐标'), findsOneWidget);
    expect(find.textContaining('弯道参考'), findsWidgets);
    expect(find.text('区间测量'), findsOneWidget);
    expect(find.text('分段方式'), findsOneWidget);
  });

  testWidgets('没有可分析圈时点击进入不会崩溃', (tester) async {
    final trip = Trip(
      id: 'pro-empty',
      mode: TripMode.car,
      startMs: 0,
      endMs: 1000,
      points: [_pt(0, 31.0, 121.0, 0)],
      events: const [],
      score: 0,
      subScores: const {},
      scoreReasons: const [],
      trackId: 'shanghai',
      trackName: '上海',
      isTrackMode: true,
    );
    await tester.pumpWidget(
      MaterialApp(home: TrackAnalysisPage(trip: trip, laps: const [])),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    final entry = tester.widget<InkWell>(
      find.byKey(const ValueKey('openProAnalysis')),
    );
    entry.onTap!();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('当前记录没有可分析的圈'), findsOneWidget);
  });

  testWidgets('25Hz 长记录打开进阶分析时不会卡在同步计算', (tester) async {
    final points = <TrackPoint>[];
    final laps = <Lap>[];
    for (var lap = 0; lap < 15; lap++) {
      final start = lap * 200000;
      for (var i = 0; i < 4000; i++) {
        final a = i / 4000 * 6.283185307179586;
        points.add(
          _pt(
            start + i * 40,
            31.0 + 0.0015 * math.sin(a),
            121.0 + 0.002 * math.cos(a),
            28,
          ),
        );
      }
      laps.add(_lap(lap + 1, start, start + 159600));
    }
    final trip = Trip(
      id: 'pro-heavy',
      mode: TripMode.car,
      startMs: 0,
      endMs: 3000000,
      points: points,
      events: const [],
      score: 0,
      subScores: const {},
      scoreReasons: const [],
      trackId: 'heavy',
      trackName: '压力测试',
      isTrackMode: true,
    );
    final sw = Stopwatch()..start();
    await tester.pumpWidget(
      MaterialApp(home: TrackAnalysisProPage(trip: trip, laps: laps)),
    );
    await tester.pumpAndSettle();
    sw.stop();
    expect(tester.takeException(), isNull);
    expect(find.text('进阶赛道分析'), findsOneWidget);
    // 进页必须在可感知时间内完成；超过 20 秒视为 UI 线程被拖死。
    expect(sw.elapsed.inSeconds, lessThan(20));
  });
}
