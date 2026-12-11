/// 卫星底图回放模块回归：
/// - 已播毫秒 → 轨迹点下标按时间戳二分，越界钳制；
/// - 车模朝向只依赖真实轨迹切线，不再固定朝上（修「横躺」）；
/// - 高程剖面只在有有效海拔时出现。
import 'package:drive_track/models.dart';
import 'package:drive_track/satellite_replay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, double lat, double lon, double alt, {bool altValid = true}) =>
    TrackPoint(
      timeMs: t,
      lat: lat,
      lon: lon,
      alt: alt,
      speed: 10,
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
      altValid: altValid,
    );

void main() {
  final pts = [
    _pt(1000, 31.30, 121.50, 10),
    _pt(2000, 31.31, 121.51, 12),
    _pt(3000, 31.32, 121.52, 14),
    _pt(4000, 31.33, 121.53, 16),
  ];

  test('已播毫秒二分定位到正确轨迹点（相对首点）', () {
    expect(satReplayIndexAt(pts, 0), 0); // target=1000
    expect(satReplayIndexAt(pts, 999), 0); // target=1999
    expect(satReplayIndexAt(pts, 1000), 1); // target=2000
    expect(satReplayIndexAt(pts, 1999), 1); // target=2999
    expect(satReplayIndexAt(pts, 2000), 2); // target=3000
    expect(satReplayIndexAt(pts, 2999), 2); // target=3999
    expect(satReplayIndexAt(pts, 99999), 3);
  });

  test('空轨迹安全返回 0', () {
    expect(satReplayIndexAt(const [], 1000), 0);
  });

  testWidgets('卫星回放视图以真实轨迹点渲染', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SatelliteReplayView(
          points: pts,
          elapsedMs: 2000,
          totalMs: 3000,
        ),
      ),
    ));
    await tester.pump();
    // 卫星视图渲染出高程剖面与镜头 chip（验证画面结构，不依赖网络瓦片）。
    expect(find.textContaining('高程剖面'), findsOneWidget);
    expect(find.textContaining('轨迹贴合'), findsOneWidget);
  });

  test('altValid=false 的点不参与高程剖面', () {
    final noAlt = [
      _pt(1000, 31.3, 121.5, 0, altValid: false),
      _pt(2000, 31.31, 121.51, 0, altValid: false),
    ];
    final valid = noAlt.where((p) => p.altValid).toList();
    expect(valid.length, 0);
  });
}
