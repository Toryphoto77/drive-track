import 'package:drive_track/cloud_service.dart';
import 'package:drive_track/main.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:drive_track/theme_settings_page.dart';
import 'package:drive_track/vehicle_profile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _street = TripMeta(
  'street-1',
  TripMode.car,
  1000000,
  1120000,
  1200,
  88,
  false,
);

const _track = TripMeta(
  'track-1',
  TripMode.car,
  2000000,
  2240000,
  2400,
  0,
  false,
  isTrackMode: true,
  trackId: 'shanghai',
  trackName: '上海国际赛车场',
);

const _trackWithoutLap = TripMeta(
  'track-2',
  TripMode.moto,
  3000000,
  3120000,
  1800,
  0,
  false,
  isTrackMode: true,
  trackId: 'shanghai',
  trackName: '上海国际赛车场',
);

List<TrackPoint> _points(int startMs) => List.generate(
  2,
  (i) => TrackPoint(
    timeMs: startMs + i * 1000,
    lat: 31.2 + i * 0.00001,
    lon: 121.4,
    alt: 10,
    speed: 8,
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
    pressureHpa: 0,
    calibrated: true,
  ),
);

Trip _trip(TripMeta meta) => Trip(
  id: meta.id,
  mode: meta.mode,
  startMs: meta.startMs,
  endMs: meta.endMs,
  points: _points(meta.startMs),
  events: const [],
  score: meta.score,
  subScores: const {},
  scoreReasons: const [],
  isTrackMode: meta.isTrackMode,
  trackId: meta.trackId,
  trackName: meta.trackName,
);

class _TripStore extends Store {
  final Trip trip;
  _TripStore(this.trip);

  @override
  Future<Trip?> loadTrip(String id) async => trip;

  @override
  Future<List<TripMeta>> loadIndex() async => [TripMeta.fromTrip(trip)];

  @override
  Future<VehicleLibrary> loadVehicleLibrary() async => const VehicleLibrary();
}

Future<void> _pumpHome(WidgetTester tester) async {
  await tester.pumpWidget(const DriveTrackApp());
  await tester.pump(const Duration(milliseconds: 1600));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void _setTrips(WidgetTester tester) {
  final dynamic home = tester.state(find.byType(HomePage));
  home.trips = [_street, _track, _trackWithoutLap];
  home.trackBestLapMs = {'track-1': 61234, 'track-2': null};
  home.setState(() {});
}

Future<void> _showHomeTab(WidgetTester tester, int index) async {
  final tabs = tester.widget<PageView>(
    find
        .descendant(
          of: find.byKey(const ValueKey('tabs')),
          matching: find.byType(PageView),
        )
        .first,
  );
  tabs.controller!.jumpToPage(index);
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  debugAllowUnsignedMainUi = true;

  testWidgets('记录页列表只留街道行程，赛道行程归入分析页', (tester) async {
    tester.view.physicalSize = const Size(500, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pumpHome(tester);
    _setTrips(tester);
    await _showHomeTab(tester, 2);

    expect(find.text('街道 · 汽车'), findsOneWidget);
    expect(find.textContaining('1.20 km'), findsOneWidget);
    expect(find.text('88'), findsOneWidget);
    // 赛道行程不再出现在记录页列表里（统一走「赛道记录数据分析」）。
    expect(find.text('赛道 · 上海国际赛车场 · 汽车'), findsNothing);
    expect(find.text('最佳圈：1:01.234'), findsNothing);
    expect(find.text('最佳圈：暂无圈速'), findsNothing);
    expect(find.text('赛道记录数据分析'), findsOneWidget);
  });

  testWidgets('我的页赛道行程展示赛道名和最佳圈而非街道评分', (tester) async {
    tester.view.physicalSize = const Size(500, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pumpHome(tester);
    _setTrips(tester);
    await _showHomeTab(tester, 4); // 导航五页：4 才是「我的」

    expect(find.text('街道 · 汽车 · 1.20 km · 评分 88'), findsOneWidget);
    expect(
      find.text('赛道 · 上海国际赛车场 · 汽车 · 2.40 km · 最佳圈 1:01.234'),
      findsOneWidget,
    );
    expect(find.text('赛道 · 上海国际赛车场 · 摩托 · 1.80 km · 暂无圈速'), findsOneWidget);
    expect(find.textContaining('评分 0'), findsNothing);
  });

  testWidgets('详情页标题使用相同的街道和赛道分类口径', (tester) async {
    tester.view.physicalSize = const Size(500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final meta in [_street, _track]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: DriveTrackTheme.dark(const Color(0xFFE10600)),
          home: TripDetailPage(
            key: ValueKey('detail-${meta.id}'),
            store: _TripStore(_trip(meta)),
            tripId: meta.id,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final expected = meta.isTrackMode ? '赛道 · 上海国际赛车场 · 汽车' : '街道 · 汽车';
      final appBar = tester.widget<AppBar>(
        find.byWidgetPredicate((widget) => widget is AppBar),
      );
      expect((appBar.title! as Text).data, startsWith(expected));
      expect(tester.takeException(), isNull);
    }
  });
}
