/// v1.8.6 3D 回放优化测试：
/// - 相机航向平滑 replaySmoothHeading：小步收敛、大跳变限幅 ±10°、
///   跨 ±π 走最短角、不越过目标；
/// - 去卫星化：镜头跟随全览与固定全览均渲染深色网格，不请求卫星瓦片；
///   带弯道的轨迹在两种视角下都渲染不抛错。
import 'dart:math' as math;

import 'package:drive_track/models.dart';
import 'package:drive_track/replay_3d.dart';
import 'package:drive_track/replay_geometry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, double lat, double lon, double speed) => TrackPoint(
      timeMs: t,
      lat: lat,
      lon: lon,
      alt: 10,
      speed: speed,
      bearing: 0,
      hAcc: 5,
      vAcc: 8,
      speedAcc: 0.5,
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

/// 一条带两个弯的轨迹（先向东、再向东北、再向北），验证弯道标注不抛错。
List<TrackPoint> _curvy() {
  final pts = <TrackPoint>[];
  int t = 1000;
  for (var i = 0; i < 12; i++) {
    pts.add(_pt(t, 31.3000, 31.3000 + i * 0.0003, 15 + i * 2));
    t += 1000;
  }
  for (var i = 1; i <= 10; i++) {
    pts.add(_pt(t, 31.3000 + i * 0.0003, 31.3033 + i * 0.0003, (35 - i).toDouble()));
    t += 1000;
  }
  for (var i = 1; i <= 10; i++) {
    pts.add(_pt(t, 31.3030 + i * 0.0004, 31.3063, (25 + i).toDouble()));
    t += 1000;
  }
  return pts;
}

void main() {
  group('replaySmoothHeading 相机航向平滑', () {
    test('小角差按比例收敛，不越过目标', () {
      final from = 0.0;
      final target = 0.5;
      final next = replaySmoothHeading(from, target);
      expect(next, greaterThan(from));
      expect(next, lessThan(target));
      expect(next, closeTo(0.5 * 0.18, 1e-9));
    });

    test('大跳变单帧限幅 ±10°，多帧逐步收敛', () {
      var h = 0.0;
      const target = math.pi;
      final first = replaySmoothHeading(h, target);
      expect((first - h).abs(), lessThanOrEqualTo(10 * math.pi / 180 + 1e-9));
      for (var i = 0; i < 60; i++) {
        h = replaySmoothHeading(h, target);
      }
      expect((h - target).abs(), lessThan(0.01));
    });

    test('跨 ±π 走最短角差，不绕远路', () {
      // 从 170° 到 -170°，最短是 +20° 而不是 -340°。
      final from = 170 * math.pi / 180;
      final target = -170 * math.pi / 180;
      final next = replaySmoothHeading(from, target);
      final delta = replayAngleDelta(from, next);
      expect(delta, greaterThan(0)); // 朝正方向走
      expect(delta, lessThanOrEqualTo(10 * math.pi / 180 + 1e-9));
    });
  });

  group('去卫星化 Replay3dView', () {
    Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

    testWidgets('带弯道轨迹在 3D 跟随下渲染不抛错', (tester) async {
      await tester.pumpWidget(wrap(Replay3dView(points: _curvy())));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('replay-3d-play-pause')), findsOneWidget);
      // v1.8.7：右上角赛道轮廓小地图已移除（遮挡画面信息）。
      expect(find.textContaining('赛道轮廓'), findsNothing);
      expect(find.textContaining('第三人称'), findsNothing);
      // v1.9.0：回放下方按钮已全部移除，只留画面右下角一个全屏图标。
      expect(find.byKey(const ValueKey('replay-3d-fullscreen-icon')), findsOneWidget);
      expect(find.byKey(const ValueKey('replay-3d-follow')), findsNothing);
      expect(find.byKey(const ValueKey('replay-3d-base-toggle')), findsNothing);
    });

    testWidgets('回放没有其他模式切换按钮（镜头自动运镜）', (tester) async {
      await tester.pumpWidget(wrap(Replay3dView(points: _curvy())));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('replay-3d-follow')), findsNothing);
      expect(find.byKey(const ValueKey('replay-3d-auto-director')), findsNothing);
      expect(find.byKey(const ValueKey('replay-3d-camera-side')), findsNothing);
      expect(find.byKey(const ValueKey('replay-3d-fullscreen-icon')), findsOneWidget);
    });

    testWidgets('弯道轨迹播放推进不抛错', (tester) async {
      await tester.pumpWidget(wrap(Replay3dView(points: _curvy())));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('replay-3d-play-pause')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);
    });
  });
}
