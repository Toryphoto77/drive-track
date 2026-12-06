import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:drive_track/track_analysis_page.dart';
import 'package:drive_track/track_timing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, double lat, double lon, double speedMs) {
  return TrackPoint(
    timeMs: t,
    lat: lat,
    lon: lon,
    alt: 10,
    speed: speedMs,
    bearing: 0,
    hAcc: 5,
    vAcc: 5,
    speedAcc: 0,
    provider: 'gps',
    longG: 0.1,
    latG: 0.2,
    vertG: 0,
    pitch: 0,
    roll: 0,
    heading: 0,
    pressureHpa: 1013,
    calibrated: true,
  );
}

Trip _trip(String id, int startMs, List<Lap> laps) {
  final pts = <TrackPoint>[];
  for (var i = 0; i <= 12; i++) {
    pts.add(_pt(startMs + i * 5000, 31.33 + i * 0.0002, 121.21 + i * 0.0004, (20 + i).toDouble()));
  }
  return Trip(
    id: id,
    mode: TripMode.car,
    startMs: startMs,
    endMs: startMs + 60000,
    points: pts,
    events: const [],
    score: 0,
    subScores: const {},
    scoreReasons: const [],
    trackId: 'shanghai',
    trackName: '上海国际赛车场',
    isTrackMode: true,
    lapsJson: laps.map((l) => l.toJson()).toList(),
  );
}

Lap _lap(int number, int startMs) => Lap(
  number: number,
  startMs: startMs,
  endMs: startMs + 60000,
  durationMs: 60000,
  pausedMs: 0,
  dwellNotCounted: false,
  sectorsMs: const [20000, 20000, 20000],
);

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    400,
    scrollable: find.byType(Scrollable).first,
    maxScrolls: 80,
  );
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('可加入同赛道另一段记录作为参照，并按两段记录比较', (tester) async {
    tester.view.physicalSize = const Size(1000, 4200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final lapA = _lap(1, 0);
    final lapB = _lap(1, 0);
    final tripA = _trip('trip-a', DateTime(2025, 5, 1, 8, 0).millisecondsSinceEpoch, [lapA]);
    final tripB = _trip('trip-b', DateTime(2025, 5, 2, 9, 30).millisecondsSinceEpoch, [lapB]);
    final metaB = TripMeta(
      'trip-b',
      TripMode.car,
      tripB.startMs,
      tripB.endMs,
      2400,
      0,
      false,
      isTrackMode: true,
      trackId: 'shanghai',
      trackName: '上海国际赛车场',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: TrackAnalysisPage(
          trip: tripA,
          laps: [lapA],
          sameTrackTrips: [metaB],
          loadTrip: (id) async => id == 'trip-b' ? tripB : null,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('加入同赛道记录做对比'), findsOneWidget);
    await tester.tap(find.text('加入同赛道记录做对比'));
    await tester.pumpAndSettle();
    expect(find.text('2025-05-02 09:30'), findsOneWidget);
    await tester.tap(find.text('2025-05-02 09:30'));
    await tester.pumpAndSettle();

    expect(find.text('当前参照：05-02 09:30 · 第 1 圈'), findsOneWidget);
    // 速度差与得失默认展开（信息架构常驻/关键区），直接断言卡内内容。
    await _scrollTo(tester, find.text('速度差分析'));
    expect(
      find.text('第 1 圈 − 05-02 09:30 · 第 1 圈（按距离对齐，正值 = 分析圈更快）'),
      findsOneWidget,
    );
    expect(find.textContaining('分析圈与参照圈相同'), findsNothing);
  });
}
