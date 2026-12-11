import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/track_3d_projection.dart';
import 'package:drive_track/track_3d_view.dart';
import 'package:drive_track/track_elevation.dart';
import 'package:drive_track/track_timing.dart' show GeoPoint;

void main() {
  group('3D 投影', () {
    test('fitScale 等比缩放适配视口', () {
      final pts = [
        const Track3DPoint(x: 0, y: 0, h: 0),
        const Track3DPoint(x: 100, y: 0, h: 0),
        const Track3DPoint(x: 0, y: 50, h: 0),
      ];
      final scale = fitScale(pts, viewportW: 200, viewportH: 200, padding: 0);
      expect(scale, closeTo(2.0, 0.001)); // 100m → 200px
    });

    test('高处点在屏幕上被抬起（sy 更小）', () {
      final c = const Projection3DConfig(tilt: 0.5, verticalExaggerationPx: 60);
      final low = project3D(
        const Track3DPoint(x: 0, y: 0, h: 0),
        c,
        scale: 1,
        midX: 0,
        midY: 0,
      );
      final high = project3D(
        const Track3DPoint(x: 0, y: 0, h: 1),
        c,
        scale: 1,
        midX: 0,
        midY: 0,
      );
      expect(high.sy, low.sy - 60);
      expect(high.depth, closeTo(low.depth, 0.001));
    });

    test('俯角越大，同样平面位移的深度差越大', () {
      final flat = project3D(
        const Track3DPoint(x: 0, y: 10, h: 0),
        const Projection3DConfig(tilt: 0),
        scale: 1,
        midX: 0,
        midY: 0,
      );
      const tilted = Projection3DConfig(tilt: pi / 4);
      final steep = project3D(
        const Track3DPoint(x: 0, y: 10, h: 0),
        tilted,
        scale: 1,
        midX: 0,
        midY: 0,
      );
      expect(flat.depth, closeTo(0, 0.001));
      expect(steep.depth, greaterThan(0));
    });

    test('夸张量为 0 时退化为平面投影', () {
      final c = const Projection3DConfig(tilt: 0.6, verticalExaggerationPx: 0);
      final low = project3D(
        const Track3DPoint(x: 5, y: 5, h: 0),
        c,
        scale: 2,
        midX: 0,
        midY: 0,
      );
      final high = project3D(
        const Track3DPoint(x: 5, y: 5, h: 1),
        c,
        scale: 2,
        midX: 0,
        midY: 0,
      );
      expect(low.sx, closeTo(high.sx, 0.001));
      expect(low.sy, closeTo(high.sy, 0.001));
    });

    test('批量投影返回等长且居中', () {
      final pts = [
        const Track3DPoint(x: 0, y: 0, h: 0),
        const Track3DPoint(x: 100, y: 100, h: 0.5),
        const Track3DPoint(x: 50, y: 20, h: 1),
      ];
      final out = projectTrack(
        pts,
        const Projection3DConfig(),
        viewportW: 300,
        viewportH: 300,
      );
      expect(out.length, 3);
      expect(out.every((p) => p.sx.isFinite && p.sy.isFinite), isTrue);
    });

    test('空列表安全返回', () {
      expect(
        projectTrack(const [], const Projection3DConfig(), viewportW: 100, viewportH: 100),
        isEmpty,
      );
      expect(fitScale(const [], viewportW: 100, viewportH: 100), 1);
    });
  });

  group('数据装配', () {
    test('中心线与高程装配成 3D 点，高度归一化', () {
      final centerline = [
        const GeoPoint(39.0, 116.0),
        const GeoPoint(39.001, 116.001),
        const GeoPoint(39.002, 116.002),
      ];
      final elev = TrackElevation(
        points: [
          const TrackElevationPoint(lat: 39.0, lon: 116.0, alt: 10, source: 'device'),
          const TrackElevationPoint(lat: 39.001, lon: 116.001, alt: 30, source: 'dem'),
          const TrackElevationPoint(lat: 39.002, lon: 116.002, alt: 20, source: 'device'),
        ],
      );
      final pts = build3DTrackPoints(centerline, elev);
      expect(pts.length, 3);
      expect(pts[0].x, 116.0);
      expect(pts[0].y, 39.0);
      expect(pts[0].h, closeTo(0, 0.001));
      expect(pts[1].h, closeTo(1, 0.001));
      expect(pts[2].h, closeTo(0.5, 0.001));
    });

    test('长度不一致时按较短者装配，不越界', () {
      final centerline = [
        const GeoPoint(39.0, 116.0),
        const GeoPoint(39.001, 116.001),
      ];
      final elev = TrackElevation(
        points: [
          const TrackElevationPoint(lat: 39.0, lon: 116.0, alt: 10, source: 'device'),
        ],
      );
      final pts = build3DTrackPoints(centerline, elev);
      expect(pts.length, 1);
    });
  });
}
