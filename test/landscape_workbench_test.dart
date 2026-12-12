/// 横屏数据分析工作台回归（v1.9.0 test17）。
///
/// 覆盖：
/// - 传感器通道曲线取实测值、无通道写 NaN（功率/踏频/心率/垂直 G/姿态角）；
/// - `timelineSeriesHasData` 按设备实际有无决定菜单里能不能勾；
/// - `videoSeekAt`：行程绝对毫秒 → 视频段 + 段内毫秒，越界贴最近端；
/// - widget：横屏工作台没有顶栏（内容顶到屏幕最上沿）、左侧三档
///   （3D 回放 / 视频 / 上下双屏）可切、右侧统一时间轴与分段耗时都在，
///   并且 800×360 下不溢出。
import 'package:drive_track/lap_timeline.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/track_analysis_page.dart';
import 'package:drive_track/video_lap_link.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(
  int t,
  double speedMps, {
  double longG = 0,
  double latG = 0,
  double vertG = 0,
  double pitch = 0,
  double roll = 0,
  double alt = 10,
  double pressure = 1013,
  double? powerW,
  double? cadence,
  int? heartRate,
  bool calibrated = true,
}) =>
    TrackPoint(
      timeMs: t,
      lat: 31.3,
      lon: 121.5 + t / 1e7,
      alt: alt,
      speed: speedMps,
      bearing: 0,
      hAcc: 5,
      vAcc: 8,
      speedAcc: 0.5,
      provider: 'gps',
      longG: longG,
      latG: latG,
      vertG: vertG,
      pitch: pitch,
      roll: roll,
      heading: 0,
      pressureHpa: pressure,
      calibrated: calibrated,
      powerW: powerW,
      cadenceRpm: cadence,
      heartRate: heartRate,
    );

Trip _trip(List<TrackPoint> points) => Trip(
      id: 't17',
      mode: TripMode.car,
      startMs: points.first.timeMs,
      endMs: points.last.timeMs,
      points: points,
      events: const [],
      score: 0,
      subScores: const {},
      scoreReasons: const [],
    );

void main() {
  group('传感器通道曲线', () {
    final pts = [
      _pt(1000, 10, vertG: 0.3, pitch: 2, roll: -3, pressure: 1000,
          powerW: 220, cadence: 85, heartRate: 150),
      _pt(2000, 12, vertG: -0.2, pitch: 1, roll: 2, pressure: 999,
          powerW: 260, cadence: 90, heartRate: 158),
    ];

    test('垂直 G / 姿态角取实测值', () {
      expect(timelineValues(TimelineSeries.vertG, pts), [0.3, -0.2]);
      expect(timelineValues(TimelineSeries.pitch, pts), [2, 1]);
      expect(timelineValues(TimelineSeries.roll, pts), [-3, 2]);
    });

    test('功率 / 踏频 / 心率 / 气压取实测值', () {
      expect(timelineValues(TimelineSeries.power, pts), [220, 260]);
      expect(timelineValues(TimelineSeries.cadence, pts), [85, 90]);
      expect(timelineValues(TimelineSeries.heartRate, pts), [150, 158]);
      expect(timelineValues(TimelineSeries.pressure, pts), [1000, 999]);
    });

    test('没有传感器的行程写 NaN，不补零造假曲线', () {
      final bare = [_pt(1000, 10), _pt(2000, 12)];
      expect(timelineValues(TimelineSeries.power, bare).every((v) => v.isNaN),
          isTrue);
      expect(timelineValues(TimelineSeries.cadence, bare).every((v) => v.isNaN),
          isTrue);
      expect(timelineValues(TimelineSeries.heartRate, bare).every((v) => v.isNaN),
          isTrue);
    });

    test('未标定不画垂直 G / 姿态角', () {
      final uncal = [_pt(1000, 10, vertG: 0.5, pitch: 3, calibrated: false)];
      expect(timelineValues(TimelineSeries.vertG, uncal)[0].isNaN, isTrue);
      expect(timelineValues(TimelineSeries.pitch, uncal)[0].isNaN, isTrue);
      expect(timelineValues(TimelineSeries.roll, uncal)[0].isNaN, isTrue);
    });

    test('hasData 按实际通道判定，菜单只列有数据的通道', () {
      final bare = [_pt(1000, 10), _pt(2000, 12)];
      expect(timelineSeriesHasData(TimelineSeries.power, pts), isTrue);
      expect(timelineSeriesHasData(TimelineSeries.power, bare), isFalse);
      expect(timelineSeriesHasData(TimelineSeries.speed, bare), isTrue);
      expect(kTimelineSensorSeries.contains(TimelineSeries.power), isTrue);
      // 默认曲线只含行驶基础族，传感器族按需勾。
      expect(kTimelineDefaultSeries.contains(TimelineSeries.power), isFalse);
      expect(kTimelineDefaultSeries.contains(TimelineSeries.elevation), isTrue);
    });
  });

  group('videoSeekAt：行程毫秒 → 视频段内毫秒', () {
    Trip tripWithVideo(List<String> paths, {int start = 1000}) => Trip(
          id: 'v',
          mode: TripMode.car,
          startMs: start,
          endMs: start + 30 * 60 * 1000,
          points: const [],
          events: const [],
          score: 0,
          subScores: const {},
          scoreReasons: const [],
          videoPaths: paths,
        );

    test('落在段内：段序号 + 段内毫秒', () {
      final spans = videoSegmentSpans(tripWithVideo(['/a/trip_1000.mp4']));
      // trip_1000.mp4 与行程起点同一毫秒 → 段偏移 0，故段内毫秒 = 行程毫秒。
      expect(spans.single.offsetMs, 0);
      final hit = videoSeekAt(spans, 5000);
      expect(hit, isNotNull);
      expect(hit!.index, 0);
      expect(hit.localMs, 5000);
    });

    test('早于首段贴 0，晚于末段贴片尾', () {
      final spans = videoSegmentSpans(tripWithVideo(['/a/trip_1000.mp4']));
      expect(videoSeekAt(spans, 0)!.localMs, 0);
      final tail = videoSeekAt(spans, 30 * 60 * 1000);
      expect(tail!.index, 0);
      expect(tail.localMs, kVideoSegmentMaxMs);
    });

    test('无视频段返回 null', () {
      expect(videoSeekAt(const [], 1000), isNull);
    });
  });

  group('横屏工作台 widget', () {
    Future<void> openWorkbench(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final trip = _trip([
        _pt(1000, 10),
        _pt(2000, 15),
        _pt(3000, 18),
        _pt(4000, 12),
      ]);
      await tester.pumpWidget(
        MaterialApp(home: TrackAnalysisPage(trip: trip, laps: const [])),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('analysis-replay-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('横屏数据工作台'));
      await tester.pumpAndSettle();
    }

    testWidgets('没有顶栏：关闭键贴屏幕最上沿，三档切换与右侧时间轴都在',
        (tester) async {
      await openWorkbench(tester);

      final close = find.byKey(const ValueKey('landscape-close'));
      expect(close, findsOneWidget);
      // 顶栏若还在，关闭键会被压到 56dp 之下。
      expect(tester.getTopLeft(close).dy, lessThan(20));

      // 左侧三档 + 右侧统一时间轴（带竖屏同一套菜单）与分段耗时。
      expect(find.byKey(const ValueKey('landscape-stage-replay')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('landscape-stage-video')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('landscape-stage-both')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('landscape-3d-replay')), findsOneWidget);
      expect(find.byKey(const ValueKey('landscape-unified-timeline')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('timeline-menu')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('切到视频 / 上下双屏：左侧换视图，右侧数据不动', (tester) async {
      await openWorkbench(tester);

      await tester.tap(find.byKey(const ValueKey('landscape-stage-video')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('landscape-3d-replay')), findsNothing);
      // 本节没有关联视频 → 给占位说明，不假装能播。
      expect(find.text('本节还没有关联视频'), findsOneWidget);
      expect(find.byKey(const ValueKey('landscape-unified-timeline')),
          findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('landscape-stage-both')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('landscape-3d-replay')), findsOneWidget);
      expect(find.text('本节还没有关联视频'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('上下双屏的分隔条可拖拽改比例，双击复位', (tester) async {
      await openWorkbench(tester);
      await tester.tap(find.byKey(const ValueKey('landscape-stage-both')));
      await tester.pumpAndSettle();

      final handle = find.byKey(const ValueKey('landscape-split-handle'));
      final replay = find.byKey(const ValueKey('landscape-3d-replay'));
      expect(handle, findsOneWidget);

      final before = tester.getSize(replay).height;
      // 往下拖 → 地图变大、视频变小。
      await tester.drag(handle, const Offset(0, 60));
      await tester.pumpAndSettle();
      final afterDrag = tester.getSize(replay).height;
      expect(afterDrag, greaterThan(before + 30));
      expect(tester.takeException(), isNull);

      // 双击分隔条 → 回到默认比例（比刚才小）。
      await tester.tap(handle);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(handle);
      await tester.pumpAndSettle();
      expect(tester.getSize(replay).height, lessThan(afterDrag));
      expect(tester.takeException(), isNull);
    });

    testWidgets('右侧菜单能加入传感器通道 / 对比参考圈入口与竖屏一致',
        (tester) async {
      await openWorkbench(tester);
      await tester.tap(find.byKey(const ValueKey('timeline-menu')));
      await tester.pumpAndSettle();
      // 基础族照旧，传感器族按有无数据出现（本圈无传感器 → 只剩标题行）。
      expect(find.text('速度 km/h'), findsOneWidget);
      expect(find.text('赛道高差 m'), findsOneWidget);
      expect(find.text('传感器数据（可加入对比）'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
