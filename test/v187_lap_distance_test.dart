/// v1.8.7：赛道分析圈速板每圈标注实测行驶距离。
///
/// 距离取该圈轨迹按时间切片后的 haversine 累计（_sliceLap），
/// 是判断圈速数据是否准确的重要指标。本测试验证距离文字出现在
/// 圈速行里、数值与实测累计一致、旧行程无轨迹时不编数。
import 'package:drive_track/models.dart';
import 'package:drive_track/track_analysis_page.dart';
import 'package:drive_track/track_timing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, double lat, double lon, double speedMs) => TrackPoint(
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
  longG: 0,
  latG: 0,
  vertG: 0,
  pitch: 0,
  roll: 0,
  heading: 0,
  pressureHpa: 1013,
  calibrated: true,
);

Trip _trip() => Trip(
  id: 't1',
  mode: TripMode.car,
  startMs: 0,
  endMs: 7000,
  points: [
    _pt(0, 31.3380, 121.2180, 20),
    _pt(1000, 31.3380, 121.2280, 30),
    _pt(2000, 31.3420, 121.2280, 30),
    _pt(3000, 31.3420, 121.2180, 30),
    _pt(4000, 31.3400, 121.2130, 30),
    _pt(5000, 31.3360, 121.2130, 30),
    _pt(6000, 31.3360, 121.2180, 30),
    _pt(7000, 31.3380, 121.2180, 30),
  ],
  events: const [],
  score: 0,
  subScores: const {},
  scoreReasons: const [],
  trackId: 'shanghai',
  trackName: '上海',
  isTrackMode: true,
);

Lap _lap(int number, int startMs, int endMs) => Lap(
  number: number,
  startMs: startMs,
  endMs: endMs,
  durationMs: endMs - startMs,
  pausedMs: 0,
  dwellNotCounted: false,
  sectorsMs: const [],
);

Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('圈速板每圈显示实测行驶距离', (tester) async {
    final trip = _trip();
    // 第 1 圈覆盖前 4 个点，第 2 圈覆盖后 4 个点。
    final laps = [_lap(1, 0, 3000), _lap(2, 4000, 7000)];
    await tester.pumpWidget(
      wrap(TrackAnalysisPage(trip: trip, laps: laps)),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    // 两圈各自有距离标注 key。
    expect(find.byKey(const ValueKey('lap-distance-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('lap-distance-2')), findsOneWidget);
    // 距离为实测累计（km 单位），不是占位。
    final t1 = tester.widget<Text>(
      find.byKey(const ValueKey('lap-distance-1')),
    );
    final t2 = tester.widget<Text>(
      find.byKey(const ValueKey('lap-distance-2')),
    );
    expect(t1.data, endsWith('km'));
    expect(t2.data, endsWith('km'));
    // 第 1 圈：0→3000 三点两段的 haversine 累计约 2.39 km。
    final km1 = double.parse(t1.data!.split(' ').first);
    expect(km1, greaterThan(2.0));
    expect(km1, lessThan(3.0));
  });

  testWidgets('无轨迹点时圈速行不编造距离', (tester) async {
    final trip = Trip(
      id: 'empty',
      mode: TripMode.car,
      startMs: 0,
      endMs: 1000,
      points: const [],
      events: const [],
      score: 0,
      subScores: const {},
      scoreReasons: const [],
      isTrackMode: true,
    );
    await tester.pumpWidget(
      wrap(TrackAnalysisPage(trip: trip, laps: [_lap(1, 0, 1000)])),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('lap-distance-1')), findsNothing);
  });
}
