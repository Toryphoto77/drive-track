/// 赛道分析页顶栏回归（用户 2026-12-12 定）：
/// - 标题 = 赛道名 · 第 N 节 · 日期；缺节次号不补号；
/// - 分享 / 导出入口在标题右侧（VBO + GPX + CSV），无 Store 时不显示。
import 'package:drive_track/models.dart';
import 'package:drive_track/track_analysis_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Trip _trip({String trackName = '测试环道', int? sessionNo = 3}) {
  final t0 = DateTime(2026, 12, 12, 9, 30).millisecondsSinceEpoch;
  return Trip(
    id: 'title-export',
    mode: TripMode.car,
    startMs: t0,
    endMs: t0 + 60000,
    points: [
      for (var i = 0; i < 30; i++)
        TrackPoint(
          timeMs: t0 + i * 1000,
          lat: 31.30 + i / 1e5,
          lon: 121.50,
          alt: 10,
          speed: 20 + i % 5,
          bearing: 0,
          hAcc: 5,
          vAcc: 8,
          speedAcc: 0.5,
          provider: 'gps',
          longG: 0.1,
          latG: 0.2,
          vertG: 0,
          pitch: 0,
          roll: 0,
          heading: 0,
          pressureHpa: 1013,
          calibrated: true,
          altValid: true,
        ),
    ],
    events: const [],
    score: 0,
    subScores: const {},
    scoreReasons: const [],
    trackId: 'oval',
    trackName: trackName,
    isTrackMode: true,
    sessionNo: sessionNo,
  );
}

void main() {
  group('标题格式', () {
    test('赛道名 + 节次 + 日期', () {
      final ms = DateTime(2026, 12, 12, 9, 30).millisecondsSinceEpoch;
      expect(
        analysisPageTitle(
          trackName: '上海国际赛车场',
          sessionNo: 2,
          startMs: ms,
        ),
        '上海国际赛车场 · 第 2 节 · 2026-12-12',
      );
    });

    test('旧行程没有节次号：不补号、不猜，直接省掉这一段', () {
      final ms = DateTime(2026, 1, 5).millisecondsSinceEpoch;
      expect(
        analysisPageTitle(trackName: '天马', sessionNo: null, startMs: ms),
        '天马 · 2026-01-05',
      );
      expect(
        analysisPageTitle(trackName: '天马', sessionNo: 0, startMs: ms),
        '天马 · 2026-01-05',
      );
    });

    test('赛道名缺失不编名，用「赛道分析」', () {
      final ms = DateTime(2026, 3, 9).millisecondsSinceEpoch;
      expect(
        analysisPageTitle(trackName: '  ', sessionNo: 1, startMs: ms),
        '赛道分析 · 第 1 节 · 2026-03-09',
      );
    });
  });

  testWidgets('顶栏显示「赛道名 · 第 N 节 · 日期」', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(home: TrackAnalysisPage(trip: _trip(), laps: const [])),
    );
    await tester.pumpAndSettle();

    expect(find.text('测试环道 · 第 3 节 · 2026-12-12'), findsOneWidget);
    expect(find.text('双击标题编辑 setup'), findsOneWidget);
    // 没有 Store：不显示一个点了就废的导出入口。
    expect(find.byKey(const ValueKey('analysis-export-menu')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
