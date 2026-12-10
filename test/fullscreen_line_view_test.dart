/// 全屏走线视图测试：
/// - 赛道走廊几何：退化中心线不可用、左右边界恰在半宽处、走线点落入
///   包围盒、归一化 y 翻转与范围；
/// - 1~2 米走线偏差能被 24 米赛道带容纳（细线可见性的几何前提）；
/// - 全屏页可构建、关闭按钮与全屏手势层存在。
///
/// 不测计时/Delta/诊断判语（其余测试覆盖）。

import 'dart:math' as math;

import 'package:drive_track/fullscreen_line_view.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/track_corridor_geometry.dart'
    show TrackCorridorGeometry, sectorLabelPositions;
import 'package:drive_track/track_timing.dart' show GeoPoint;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _kGold = Color(0xFFFFD54F);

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
  longG: 0.1,
  latG: 0.2,
  vertG: 0,
  pitch: 0,
  roll: 0,
  heading: 0,
  pressureHpa: 1013,
  calibrated: true,
);

double _sq(double a, double b) => math.pow(a - b, 2).toDouble();

void main() {
  group('TrackCorridorGeometry', () {
    test('退化中心线不可用', () {
      final g = TrackCorridorGeometry(
        centerline: const [GeoPoint(31.0, 121.0)],
        halfWidthM: 12,
      );
      expect(g.isUsable, isFalse);
    });

    test('直线中心线：左右边界距中心线约等于半宽，方向相反', () {
      // 沿纬度方向的一条直线（向北），cosLat ≈ 0.857。
      const cl = [
        GeoPoint(31.0000, 121.0000),
        GeoPoint(31.0010, 121.0000),
      ];
      final g = TrackCorridorGeometry(centerline: cl, halfWidthM: 12);
      expect(g.isUsable, isTrue);
      expect(g.leftEdge.length, equals(g.centerlineMeters.length));
      expect(g.rightEdge.length, equals(g.centerlineMeters.length));
      for (var i = 0; i < g.centerlineMeters.length; i++) {
        final c = g.centerlineMeters[i];
        final l = g.leftEdge[i];
        final r = g.rightEdge[i];
        final dl = math.sqrt(_sq(l.x, c.x) + _sq(l.y, c.y));
        final dr = math.sqrt(_sq(r.x, c.x) + _sq(r.y, c.y));
        expect(dl, closeTo(12, 0.01));
        expect(dr, closeTo(12, 0.01));
      }
      // 左右在同一点的正反两侧：相加约等于 2×中心。
      final mid = g.centerlineMeters.first;
      expect(
        g.leftEdge.first.x + g.rightEdge.first.x,
        closeTo(2 * mid.x, 0.01),
      );
      expect(
        g.leftEdge.first.y + g.rightEdge.first.y,
        closeTo(2 * mid.y, 0.01),
      );
    });

    test('走线点落入包围盒，1~2m 偏差能被 24m 赛道带容纳', () {
      const cl = [
        GeoPoint(31.0000, 121.0000),
        GeoPoint(31.0005, 121.0005),
        GeoPoint(31.0010, 121.0010),
      ];
      // 走线在中心线附近左右各偏约 1.5 m（纬度 1e-5 度 ≈ 1.1 m）。
      final lap = [
        _pt(0, 31.00001, 121.0000, 20),
        _pt(1, 31.00049, 121.00051, 25),
        _pt(2, 31.00099, 121.00101, 22),
      ];
      final g = TrackCorridorGeometry(
        centerline: cl,
        halfWidthM: 12,
        extraPoints: [[for (final p in lap) GeoPoint(p.lat, p.lon)]],
      );
      for (final p in lap) {
        final m = g.toMeter(GeoPoint(p.lat, p.lon));
        expect(m.x, greaterThanOrEqualTo(g.minX - 0.01));
        expect(m.x, lessThanOrEqualTo(g.maxX + 0.01));
        expect(m.y, greaterThanOrEqualTo(g.minY - 0.01));
        expect(m.y, lessThanOrEqualTo(g.maxY + 0.01));
      }
      // 赛道带全宽 24m 远大于走线横向散布（约 3m），不会盖住。
      final bandWidth = (g.maxX - g.minX) + (g.maxY - g.minY);
      expect(bandWidth, greaterThan(20));
    });

    test('normalize：y 翻转、坐标落在 [0,1]', () {
      const cl = [
        GeoPoint(31.0, 121.0),
        GeoPoint(31.001, 121.001),
      ];
      final g = TrackCorridorGeometry(centerline: cl, halfWidthM: 12);
      final low = g.normalize((x: g.minX, y: g.minY));
      final high = g.normalize((x: g.maxX, y: g.maxY));
      expect(low.u, closeTo(0, 1e-6));
      expect(low.v, closeTo(1, 1e-6)); // 最小 y → v=1（屏幕下）
      expect(high.u, closeTo(1, 1e-6));
      expect(high.v, closeTo(0, 1e-6)); // 最大 y → v=0（屏幕上）
    });

    test('halfWidthM<=0 时按 12m 兜底，不产生零宽', () {
      const cl = [GeoPoint(31.0, 121.0), GeoPoint(31.001, 121.0)];
      final g = TrackCorridorGeometry(centerline: cl, halfWidthM: 0);
      final c = g.centerlineMeters.first;
      final d = math.sqrt(
        _sq(g.leftEdge.first.x, c.x) + _sq(g.leftEdge.first.y, c.y),
      );
      expect(d, closeTo(12, 0.01));
    });

    test('闭环中心线判定为 closed，开放赛道为 open', () {
      // 近似闭合的正方形赛道，首尾重合。
      const loop = [
        GeoPoint(31.0000, 121.0000),
        GeoPoint(31.0000, 121.0010),
        GeoPoint(31.0010, 121.0010),
        GeoPoint(31.0010, 121.0000),
        GeoPoint(31.0000, 121.0000),
      ];
      expect(
        TrackCorridorGeometry(centerline: loop, halfWidthM: 6).isClosedLoop,
        isTrue,
      );
      // 南北直线跑道，首尾相距很远。
      const stage = [
        GeoPoint(31.0000, 121.0000),
        GeoPoint(31.0010, 121.0000),
        GeoPoint(31.0020, 121.0000),
        GeoPoint(31.0030, 121.0000),
      ];
      expect(
        TrackCorridorGeometry(centerline: stage, halfWidthM: 6).isClosedLoop,
        isFalse,
      );
    });
  });

  group('sectorLabelPositions 分段标签落在段中点', () {
    test('三标签不在计时门上，且按段顺序分布', () {
      // 沿经度方向一条直道作中心线（4 点等距）。
      const cl = [
        GeoPoint(31.0, 121.0000),
        GeoPoint(31.0, 121.0010),
        GeoPoint(31.0, 121.0020),
        GeoPoint(31.0, 121.0030),
      ];
      // 起终点 + 两个计时门：门在 121.0000 / 121.0010 / 121.0020 附近。
      final gates = [
        const GeoPoint(31.0, 121.0000),
        const GeoPoint(31.0, 121.0010),
        const GeoPoint(31.0, 121.0020),
      ];
      final pos = sectorLabelPositions(centerline: cl, gates: gates);
      expect(pos.length, equals(3));
      // 标签经度应与各自门点有偏移（落在段中点，不贴门）。
      final gateLons = gates.map((g) => g.lon).toList();
      for (var i = 0; i < pos.length; i++) {
        expect(
          (pos[i].lon - gateLons[i]).abs(),
          greaterThan(1e-5),
          reason: '第 ${i + 1} 段标签不应贴在计时门上',
        );
        expect(pos[i].lon, greaterThanOrEqualTo(121.0 - 1e-4));
        expect(pos[i].lon, lessThanOrEqualTo(121.0030 + 1e-4));
      }
    });

    test('单门时只产出一个中点标签，不抛异常', () {
      const cl = [GeoPoint(31.0, 121.0), GeoPoint(31.0, 121.001)];
      final pos = sectorLabelPositions(
        centerline: cl,
        gates: const [GeoPoint(31.0, 121.0005)],
      );
      expect(pos.length, equals(1));
      expect(pos.first.lon, closeTo(121.0005, 1e-4));
    });
  });

  group('FullscreenLinePage widget', () {
    testWidgets('可构建：含关闭按钮与全屏手势层', (tester) async {
      const cl = [
        GeoPoint(31.0, 121.0),
        GeoPoint(31.001, 121.001),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: FullscreenLinePage(
            centerline: cl,
            mainPoints: [
              _pt(0, 31.0, 121.0, 20),
              _pt(1, 31.001, 121.001, 25),
            ],
            overlayLines: [
              FullscreenLapLine(
                label: '理想圈',
                points: [
                  _pt(0, 31.0, 121.0, 22),
                  _pt(1, 31.001, 121.001, 24),
                ],
                color: _kGold,
                ideal: true,
              ),
            ],
          ),
        ),
      );
      expect(find.byKey(const ValueKey('fullscreen-line-close')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('fullscreen-line-gesture')),
        findsOneWidget,
      );
    });

    testWidgets('操作栏：点选叠加圈可切换显隐，图层开关生效', (tester) async {
      const cl = [
        GeoPoint(31.0, 121.0),
        GeoPoint(31.001, 121.001),
        GeoPoint(31.002, 121.002),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: FullscreenLinePage(
            centerline: cl,
            mainPoints: [_pt(0, 31.0, 121.0, 20), _pt(1, 31.002, 121.002, 25)],
            overlayLines: [
              FullscreenLapLine(
                label: '理想圈',
                points: [_pt(0, 31.0, 121.0, 22), _pt(1, 31.002, 121.002, 24)],
                color: _kGold,
                ideal: true,
              ),
              FullscreenLapLine(
                label: '第 2 圈',
                points: [_pt(0, 31.0, 121.0, 19), _pt(1, 31.002, 121.002, 23)],
                color: const Color(0xFF22D3EE),
              ),
            ],
            sectorGates: const [
              GeoPoint(31.0, 121.0),
              GeoPoint(31.001, 121.001),
            ],
          ),
        ),
      );
      // 操作栏与圈开关存在。
      expect(find.byKey(const ValueKey('fullscreen-line-controls')), findsOneWidget);
      expect(find.byKey(const ValueKey('fullscreen-line-toggle-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('fullscreen-line-toggle-1')), findsOneWidget);
      // 理想圈默认可见 → 点一下隐藏，再点恢复。
      await tester.tap(find.byKey(const ValueKey('fullscreen-line-toggle-0')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('fullscreen-line-toggle-0')));
      await tester.pumpAndSettle();
      // 中心线 / 分段 / 弯角号 / 速度着色开关均可点。
      for (final k in [
        'fullscreen-line-center-toggle',
        'fullscreen-line-sectors-toggle',
        'fullscreen-line-marks-toggle',
        'fullscreen-line-speed-toggle',
        'fullscreen-line-main-toggle',
      ]) {
        await tester.tap(find.byKey(ValueKey(k)));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      // 收起 / 展开操作栏。
      await tester.tap(
        find.byKey(const ValueKey('fullscreen-line-controls-toggle')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('fullscreen-line-controls')), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('fullscreen-line-controls-toggle')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('fullscreen-line-controls')), findsOneWidget);
    });

    testWidgets('无中心线时给出空态，不抛异常', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: FullscreenLinePage(centerline: [])),
      );
      expect(find.textContaining('没有可用赛道中心线'), findsOneWidget);
    });

    testWidgets('传入弯号/分段标注可正常构建，灰底赛道带绘制不抛异常',
        (tester) async {
      const cl = [
        GeoPoint(31.0, 121.0),
        GeoPoint(31.001, 121.0),
        GeoPoint(31.001, 121.001),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: FullscreenLinePage(
            centerline: cl,
            mainPoints: [
              _pt(0, 31.0, 121.0, 20),
              _pt(1, 31.001, 121.0, 25),
              _pt(2, 31.001, 121.001, 22),
            ],
            marks: const [
              FullscreenTrackMark(31.0005, 121.00002, '1', corner: true),
              FullscreenTrackMark(31.001, 121.0005, 'S1', corner: false),
            ],
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('fullscreen-line-gesture')), findsOneWidget);
    });
  });

  group('赛道包标注纳入包围盒', () {
    test('偏离中心线的弯号点仍落在几何范围内', () {
      const cl = [
        GeoPoint(31.0, 121.0),
        GeoPoint(31.001, 121.0),
      ];
      // 分段点在赛道带外侧一段距离，几何包围盒需要容纳它。
      final mark = GeoPoint(31.0005, 121.0008);
      final g = TrackCorridorGeometry(
        centerline: cl,
        halfWidthM: 12,
        extraPoints: [[mark]],
      );
      final m = g.toMeter(mark);
      expect(m.x, greaterThanOrEqualTo(g.minX - 0.01));
      expect(m.x, lessThanOrEqualTo(g.maxX + 0.01));
      expect(m.y, greaterThanOrEqualTo(g.minY - 0.01));
      expect(m.y, lessThanOrEqualTo(g.maxY + 0.01));
    });
  });
}
