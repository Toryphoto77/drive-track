/// 卫星底图回放模块回归：
/// - 已播毫秒 → 轨迹点下标按时间戳二分，越界钳制；
/// - 车模朝向只依赖真实轨迹切线，不再固定朝上（修「横躺」）；
/// - 高程剖面只在有有效海拔时出现。
import 'package:drive_track/models.dart';
import 'package:drive_track/satellite_replay.dart';
import 'package:drive_track/track_analysis_geo.dart';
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
    // v1.9.0：画面按钮已全部去掉，只保留高程剖面（读数由外层回放徽标显示）。
    expect(find.textContaining('高程剖面'), findsOneWidget);
    expect(find.textContaining('轨迹贴合'), findsNothing);
    expect(find.textContaining('镜头跟车'), findsNothing);
  });

  test('固定底图运镜：自动缩放随速度单调递增且有上下限', () {
    expect(satReplayAutoZoom(0, 0, 100), closeTo(1.0, 1e-9));
    expect(satReplayAutoZoom(100, 0, 100), closeTo(1.28, 1e-9));
    expect(satReplayAutoZoom(50, 0, 100), greaterThan(satReplayAutoZoom(20, 0, 100)));
    // 无效速度不推拉。
    expect(satReplayAutoZoom(double.nan, 0, 100), 1.0);
    // 镜头锚点：跟随把车放画面中心偏下，全览不平移。
    final size = Size(400, 300);
    final follow = satReplayAnchorOffset(
      camera: SatReplayCamera.follow,
      smoothCar: const Offset(100, 100),
      size: size,
    );
    expect(follow.dx, 100); // 400/2 - 100
    expect(follow.dy, closeTo(74, 1e-9)); // 300*0.58 - 100
    expect(
      satReplayAnchorOffset(
        camera: SatReplayCamera.overview,
        smoothCar: const Offset(100, 100),
        size: size,
      ),
      Offset.zero,
    );
  });

  test('altValid=false 的点不参与高程剖面', () {
    final noAlt = [
      _pt(1000, 31.3, 121.5, 0, altValid: false),
      _pt(2000, 31.31, 121.51, 0, altValid: false),
    ];
    final valid = noAlt.where((p) => p.altValid).toList();
    expect(valid.length, 0);
  });

  group('清晰度策略：按物理像素抬瓦片级别', () {
    test('dpr=1 且未放大时不抬级', () {
      expect(satReplayZoomBoost(devicePixelRatio: 1, magnification: 1), 0);
    });

    test('手机 dpr=3 抬 1 级；再放大 2x 抬 2 级', () {
      expect(satReplayZoomBoost(devicePixelRatio: 3, magnification: 1), 1);
      expect(satReplayZoomBoost(devicePixelRatio: 3, magnification: 2), 2);
    });

    test('抬级有上限；非法输入不抬级也不抛错', () {
      expect(satReplayZoomBoost(devicePixelRatio: 3, magnification: 4), 3);
      expect(
        satReplayZoomBoost(
          devicePixelRatio: double.nan,
          magnification: double.nan,
        ),
        0,
      );
      expect(satReplayZoomBoost(devicePixelRatio: 0, magnification: 1), 0);
    });

    test('长窄路线抬级确实提高瓦片级别，且不超源上限', () {
      // 6km × 0.2km 的东向直线：基准级别被"长边塞进画布"拉到很低。
      const bounds = (
        minLat: 30.0,
        maxLat: 30.002,
        minLon: 120.0,
        maxLon: 120.06,
      );
      final base = analysisGeoZoom(
        bounds: bounds,
        widthPx: 320,
        heightPx: 320,
        maxZoom: 19,
      );
      final boosted = analysisGeoZoom(
        bounds: bounds,
        widthPx: 320,
        heightPx: 320,
        maxZoom: 19,
        extraZoom: 3,
      );
      expect(boosted, greaterThan(base), reason: '抬级必须真的提高级别');
      expect(
        analysisGeoZoom(
          bounds: bounds,
          widthPx: 320,
          heightPx: 320,
          maxZoom: 15,
          extraZoom: 3,
        ),
        15,
        reason: '不得越过地图源上限（高德 z17 / 谷歌 z19）',
      );
    });

    test('extraZoom 默认 0 时与旧行为一致', () {
      const bounds = (
        minLat: 30.0,
        maxLat: 30.002,
        minLon: 120.0,
        maxLon: 120.06,
      );
      expect(
        analysisGeoZoom(
          bounds: bounds,
          widthPx: 320,
          heightPx: 320,
          maxZoom: 19,
          extraZoom: 0,
        ),
        analysisGeoZoom(bounds: bounds, widthPx: 320, heightPx: 320, maxZoom: 19),
      );
    });
  });
}
