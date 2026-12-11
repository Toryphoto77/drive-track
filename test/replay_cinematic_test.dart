/// 交互式运镜回放的 widget 回归（v1.9.0 精简版）：
/// - 默认卫星底图回放，镜头自动跟踪缩放；
/// - 画面按钮全部移除，只留右下角一个全屏图标；
/// - 播放条保留（回放核心控制），播放推进正常。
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

void main() {
  testWidgets('默认卫星底图回放，无模式切换按钮', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Replay3dView(points: [])),
      ),
    );
    expect(find.byKey(const ValueKey('replay-3d-satellite')), findsNothing);

    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Replay3dView(points: _track()))),
    );
    // 卫星底图是唯一默认画面；不再有矢量/GPU/机位等切换按钮。
    expect(find.byKey(const ValueKey('replay-3d-satellite')), findsOneWidget);
    expect(find.byKey(const ValueKey('replay-3d-base-toggle')), findsNothing);
    expect(find.byKey(const ValueKey('replay-3d-native-toggle')), findsNothing);
    expect(find.byKey(const ValueKey('replay-3d-auto-director')), findsNothing);
    for (final mode in ['chase', 'drone', 'side', 'overview']) {
      expect(find.byKey(ValueKey('replay-3d-camera-$mode')), findsNothing);
    }
    // 唯一按钮：画面右下角全屏图标。
    expect(
      find.byKey(const ValueKey('replay-3d-fullscreen-icon')),
      findsOneWidget,
    );
  });

  testWidgets('播放条保留且播放推进', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: Replay3dView(points: _track()))),
    );
    expect(find.byKey(const ValueKey('replay-3d-slider')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('replay-3d-play-pause')));
    await tester.pump();
    expect(find.byIcon(Icons.pause), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1200));
    final v = tester
        .widget<Slider>(find.byKey(const ValueKey('replay-3d-slider')))
        .value;
    expect(v, greaterThan(0));
  });
}
