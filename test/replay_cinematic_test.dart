/// 第一阶段交互式运镜回放的 widget 回归：
/// - 默认渲染运镜画笔 + 画中画小地图；
/// - 手动选镜头 / 回到自动运镜都能点；
/// - 小地图点按 seek 不抛错且进度改变。
import 'package:drive_track/models.dart';
import 'package:drive_track/replay_3d.dart';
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

List<TrackPoint> _track() => [
  for (var i = 0; i < 12; i++)
    _pt(1000 + i * 1000, 31.3, 31.3 + i * 0.0004, 20 + i * 4),
  for (var i = 1; i <= 12; i++)
    _pt(13000 + i * 1000, 31.3 + i * 0.0004, 31.3044 + i * 0.0002, (60 - i).toDouble()),
];

/// 默认底图已是卫星回放；切到矢量运镜画笔再断言旧版交互。
Future<void> _switchToVector(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('replay-3d-base-toggle')));
  await tester.pump();
}

void main() {
  testWidgets('默认启用交互式运镜与全览小地图', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Replay3dView(points: [])),
      ),
    );
    expect(find.byKey(const ValueKey('replay-3d-cinematic')), findsNothing);

    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Replay3dView(points: _track()))),
    );
    // 默认卫星底图回放；切到矢量运镜验证旧版画笔与小地图仍在。
    expect(find.byKey(const ValueKey('replay-3d-satellite')), findsOneWidget);
    await _switchToVector(tester);
    expect(find.byKey(const ValueKey('replay-3d-cinematic')), findsOneWidget);
    expect(find.byKey(const ValueKey('replay-3d-minimap')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('replay-3d-auto-director')),
      findsOneWidget,
    );
    for (final mode in ['chase', 'drone', 'side', 'overview']) {
      expect(
        find.byKey(ValueKey('replay-3d-camera-$mode')),
        findsOneWidget,
      );
    }
  });

  testWidgets('手动选镜头与自动运镜切换', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Replay3dView(points: _track()))),
    );
    await tester.tap(find.byKey(const ValueKey('replay-3d-camera-side')));
    await tester.pump();
    expect(find.textContaining('侧机位 · 手动'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('replay-3d-auto-director')));
    await tester.pump();
    expect(find.textContaining('· 自动'), findsOneWidget);
  });

  testWidgets('小地图点按可跳转播放位置', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Replay3dView(points: _track()))),
    );
    await _switchToVector(tester);
    final mini = find.byKey(const ValueKey('replay-3d-minimap'));
    final before = tester
        .widget<Slider>(find.byKey(const ValueKey('replay-3d-slider')))
        .value;
    await tester.tapAt(tester.getCenter(mini) + const Offset(6, -6));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final after = tester
        .widget<Slider>(find.byKey(const ValueKey('replay-3d-slider')))
        .value;
    expect(after, isNot(closeTo(before, 1)));
  });
}
