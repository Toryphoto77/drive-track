/// v1.3.1（B 路）测试：分析页卫星底图 + 速度着色轨迹 + 区块隐藏。
///
/// 覆盖：地理投影换算（经纬度→屏幕坐标往返）、速度→颜色映射
/// （含最低 = 最高速度的退化分支）、图例区间取自实测速度范围、
/// 回落门控（失败计数达阈值切示意图）；widget 测试覆盖卫星/示意
/// 切换与区块隐藏开关。
///
/// 每圈走线图保持现有归一化示意图不动（本版不做每圈卫星图），
/// 故此处不测每圈卫星图。

import 'package:drive_track/models.dart';
import 'package:drive_track/satellite_tiles.dart';
import 'package:drive_track/track_analysis_geo.dart';
import 'package:drive_track/track_analysis_page.dart';
import 'package:drive_track/track_library.dart';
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

Trip _trip() {
  // 上赛附近小环线：8 个实测点，速度 10–50 m/s（36–180 km/h）。
  final pts = [
    _pt(0, 31.3380, 121.2180, 10),
    _pt(1000, 31.3380, 121.2280, 20),
    _pt(2000, 31.3420, 121.2280, 30),
    _pt(3000, 31.3420, 121.2180, 40),
    _pt(4000, 31.3400, 121.2130, 50),
    _pt(5000, 31.3360, 121.2130, 45),
    _pt(6000, 31.3360, 121.2180, 25),
    _pt(7000, 31.3380, 121.2180, 15),
  ];
  return Trip(
    id: 't1',
    mode: TripMode.car,
    startMs: 0,
    endMs: 7000,
    points: pts,
    events: const [],
    score: 0,
    subScores: const {},
    scoreReasons: const [],
    trackId: 'shanghai',
    trackName: '上海',
    isTrackMode: true,
  );
}

void main() {
  group('地理投影换算', () {
    test('经纬度→屏幕坐标往返误差小于 1e-4 度', () {
      final bounds = analysisGeoBounds([
        (lat: 31.3380, lon: 121.2180),
        (lat: 31.3420, lon: 121.2280),
      ])!;
      final zoom = analysisGeoZoom(
        bounds: bounds,
        widthPx: 320,
        heightPx: 220,
      );
      final projector = AnalysisGeoProjector(
        bounds: bounds,
        zoom: zoom,
        size: const Size(320, 220),
      );
      for (final p in [
        (lat: 31.3380, lon: 121.2180),
        (lat: 31.3400, lon: 121.2230),
        (lat: 31.3420, lon: 121.2280),
      ]) {
        final back = projector.unproject(projector.project(p.lat, p.lon));
        expect((back.lat - p.lat).abs(), lessThan(1e-4));
        expect((back.lon - p.lon).abs(), lessThan(1e-4));
      }
    });

    test('投影点落在画布内', () {
      final bounds = analysisGeoBounds([
        (lat: 31.3380, lon: 121.2180),
        (lat: 31.3420, lon: 121.2280),
      ])!;
      final zoom = analysisGeoZoom(
        bounds: bounds,
        widthPx: 320,
        heightPx: 220,
      );
      final projector = AnalysisGeoProjector(
        bounds: bounds,
        zoom: zoom,
        size: const Size(320, 220),
      );
      final o = projector.project(31.3400, 121.2230);
      expect(o.dx, greaterThanOrEqualTo(0));
      expect(o.dx, lessThanOrEqualTo(320));
      expect(o.dy, greaterThanOrEqualTo(0));
      expect(o.dy, lessThanOrEqualTo(220));
    });

    test('点不足 2 个或范围退化时范围为 null', () {
      expect(analysisGeoBounds([]), isNull);
      expect(
        analysisGeoBounds([(lat: 31.0, lon: 121.0)]),
        isNull,
      );
      expect(
        analysisGeoBounds([
          (lat: 31.0, lon: 121.0),
          (lat: 31.0, lon: 121.0),
        ]),
        isNull,
      );
    });

    test('瓦片数超 64 张时自动降级', () {
      // 大画布 + 中等范围：米/像素初选缩放较高，瓦片数超 64，
      // 须降级到 64 张以内。
      final bounds = analysisGeoBounds([
        (lat: 31.1000, lon: 121.1000),
        (lat: 31.5000, lon: 121.6000),
      ])!;
      final zoom = analysisGeoZoom(
        bounds: bounds,
        widthPx: 2560,
        heightPx: 1440,
      );
      final r = satelliteTileRange(
        minLat: bounds.minLat,
        maxLat: bounds.maxLat,
        minLon: bounds.minLon,
        maxLon: bounds.maxLon,
        zoom: zoom,
      );
      final count = (r.x1 - r.x0 + 1) * (r.y1 - r.y0 + 1);
      expect(count, lessThanOrEqualTo(satelliteMaxTiles));
    });
  });

  group('速度→颜色映射', () {
    test('最低速为蓝、最高速为红，中间色不同', () {
      final low = speedToRainbowColor(36, 36, 180);
      final mid = speedToRainbowColor(108, 36, 180);
      final high = speedToRainbowColor(180, 36, 180);
      expect(low, const Color(0xFF2563EB));
      expect(high, const Color(0xFFE10600));
      expect(mid, isNot(low));
      expect(mid, isNot(high));
    });

    test('最低 = 最高速度时退化为中间色，不除以零', () {
      final c = speedToRainbowColor(60, 60, 60);
      expect(c, const Color(0xFFFACC15));
    });

    test('图例区间取自实测速度范围，四段连续覆盖', () {
      final segs = speedLegendSegments(36, 180);
      expect(segs.length, 4);
      expect(segs.first.fromKmh, 36);
      expect(segs.last.toKmh, 180);
      for (var i = 1; i < segs.length; i++) {
        expect(segs[i].fromKmh, segs[i - 1].toKmh);
      }
    });

    test('图例在最低 = 最高时只给一段', () {
      final segs = speedLegendSegments(60, 60);
      expect(segs.length, 1);
      expect(segs.first.fromKmh, 60);
      expect(segs.first.toKmh, 60);
    });
  });

  group('回落门控', () {
    test('失败 2 张不回落，达 3 张回落', () {
      expect(shouldFallbackToSchematic(0), isFalse);
      expect(shouldFallbackToSchematic(2), isFalse);
      expect(shouldFallbackToSchematic(3), isTrue);
      expect(shouldFallbackToSchematic(5), isTrue);
      expect(
        satelliteFallbackFailureThreshold,
        3,
      );
    });
  });

  group('分析页 widget：卫星/示意切换与区块隐藏', () {
    Future<void> pumpPage(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: TrackAnalysisPage(trip: _trip(), laps: const []),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// 页面 extendBodyBehindAppBar=true，ensureVisible/scrollUntilVisible
    /// 会把目标对齐到视口顶部（被 AppBar 挡住）。滚到目标后再回退一点，
    /// 保证目标落在 AppBar 之下、可被真实点击。
    Future<void> scrollUnderAppBarThenTap(
      WidgetTester tester,
      Finder finder,
    ) async {
      await tester.scrollUntilVisible(
        finder,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final pos = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      pos.jumpTo((pos.pixels - 120).clamp(0.0, pos.maxScrollExtent));
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    testWidgets('默认卫星地图；测试环境瓦片失败达阈值后回落赛道库轮廓',
        (tester) async {
      await pumpPage(tester);
      // 默认卫星模式：卫星 chip 存在；瓦片加载失败达阈值后回落，
      // 有赛道库轮廓时优先用真实轮廓（不再是“假图/示意”），状态行写明
      // 回落原因，不白屏。
      expect(
        find.byKey(const ValueKey('analysis-map-satellite')),
        findsOneWidget,
      );
      expect(
        find.text('卫星图未加载，已回落赛道库真实轮廓（灰线）+ 实测走线'),
        findsOneWidget,
      );
      expect(find.text('暂无轨迹点，走线为空'), findsNothing);
    });

    testWidgets('切到示意地图后显示归一化走线文案', (tester) async {
      await pumpPage(tester);
      await scrollUnderAppBarThenTap(
        tester,
        find.byKey(const ValueKey('analysis-map-schematic')),
      );
      expect(
        find.textContaining('走线按速度着色，仅作复盘示意，不用于计时判定'),
        findsOneWidget,
      );
      expect(
        find.text('卫星图未加载，已回落赛道库真实轮廓（灰线）+ 实测走线'),
        findsNothing,
      );
    });

    testWidgets('速度曲线常驻显示（传感器核心不再默认折叠）', (tester) async {
      await pumpPage(tester);
      // 新信息架构：速度属于传感器核心，常驻展示，无折叠开关。
      expect(find.text('速度'), findsOneWidget);
      expect(find.byKey(const ValueKey('hide-speed')), findsNothing);
      expect(find.text('曲线（距离轴）'), findsOneWidget);
    });

    testWidgets('走线图区块隐藏开关隐藏卫星/示意切换', (tester) async {
      await pumpPage(tester);
      expect(
        find.byKey(const ValueKey('analysis-map-satellite')),
        findsOneWidget,
      );
      await scrollUnderAppBarThenTap(
        tester,
        find.byKey(const ValueKey('hide-track-line')),
      );
      expect(
        find.byKey(const ValueKey('analysis-map-satellite')),
        findsNothing,
      );
      expect(find.text('轨迹走线图'), findsOneWidget);
    });

    testWidgets('关键数据常驻显示（不再默认折叠）', (tester) async {
      await pumpPage(tester);
      // 新信息架构：关键数据属于常驻区，直接可见，无折叠开关。
      expect(find.text('关键数据'), findsOneWidget);
      expect(find.text('总里程'), findsOneWidget);
      expect(find.byKey(const ValueKey('hide-overview')), findsNothing);
    });
  });

  group('赛道包标注源', () {
    test('弯号与分段点只取赛道包，编号与编辑器一致', () {
      final pkg = TrackPackage(
        id: 'custom',
        nameCn: '卡丁赛道',
        nameEn: 'Kart',
        region: '中国',
        version: 1,
        source: TrackPackageSource.user,
        verification: TrackPackageVerification.pending,
        corners: const [
          TrackCorner(
            number: 3,
            direction: 'left',
            radiusM: 20,
            angleDeg: 90,
            point: GeoPoint(31.2000, 121.4000),
          ),
        ],
        sectorPoints: const [
          GeoPoint(31.2100, 121.4100),
          GeoPoint(31.2000, 121.4200),
        ],
      );
      final marks = analysisMarksForPackage(pkg);
      expect(marks.map((m) => m.label).toList(), ['3', 'S1', 'S2']);
      expect(marks.map((m) => m.corner).toList(), [true, false, false]);
      expect(analysisMarksForPackage(null), isEmpty);
      expect(
        analysisMarksForPackage(
          TrackPackage(
            id: 'empty',
            nameCn: '空包',
            nameEn: 'Empty',
            region: '中国',
            version: 1,
            source: TrackPackageSource.user,
            verification: TrackPackageVerification.pending,
          ),
        ),
        isEmpty,
      );
    });
  });
}
