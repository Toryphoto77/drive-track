import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/track_elevation.dart';

void main() {
  group('设备海拔回流', () {
    test('近邻设备点采信海拔，超距点留空', () {
      // 中心线三个点，约每 1 度 ~111km。
      final centerline = [
        (lat: 0.0, lon: 0.0),
        (lat: 0.001, lon: 0.0),
        (lat: 0.002, lon: 0.0),
      ];
      // 只有第一个点附近有设备海拔；第三个点离得很远。
      final refs = [
        const ElevationRef(lat: 0.0001, lon: 0.0, alt: 100),
      ];
      final pts = matchDeviceElevation(
        centerline,
        refs,
        maxMatchM: 60,
      );
      expect(pts[0].alt, isNotNull);
      expect(pts[0].source, 'device');
      expect(pts[1].alt, isNull);
      expect(pts[2].alt, isNull);
    });

    test('无设备点时全部留空，不编造海拔', () {
      final centerline = [(lat: 0.0, lon: 0.0), (lat: 0.001, lon: 0.0)];
      final pts = matchDeviceElevation(centerline, const []);
      expect(pts.every((p) => p.alt == null), isTrue);
    });

    test('多个设备点取最近的一个', () {
      final centerline = [(lat: 0.0, lon: 0.0)];
      final refs = [
        const ElevationRef(lat: 0.0002, lon: 0.0, alt: 50),
        const ElevationRef(lat: 0.00001, lon: 0.0, alt: 200),
      ];
      final pts = matchDeviceElevation(centerline, refs, maxMatchM: 60);
      expect(pts[0].alt, 200);
    });
  });

  group('DEM 补齐', () {
    test('只补设备缺失点，不覆盖设备海拔', () {
      final pts = [
        const TrackElevationPoint(lat: 0, lon: 0, alt: 100, source: 'device'),
        const TrackElevationPoint(lat: 0.001, lon: 0),
      ];
      final filled = fillWithDem(pts, [999, 55]);
      expect(filled[0].alt, 100); // 设备值不动
      expect(filled[0].source, 'device');
      expect(filled[1].alt, 55);
      expect(filled[1].source, 'dem');
    });

    test('DEM 为 null 或非有限值时跳过', () {
      final pts = [
        const TrackElevationPoint(lat: 0, lon: 0),
        const TrackElevationPoint(lat: 0.001, lon: 0),
      ];
      final filled = fillWithDem(pts, [null, double.nan]);
      expect(filled.every((p) => p.alt == null), isTrue);
    });
  });

  group('平滑与统计', () {
    test('平滑把尖峰抹平但保留趋势', () {
      final pts = [
        TrackElevationPoint(lat: 0, lon: 0, alt: 100, source: 'device'),
        TrackElevationPoint(lat: 0.0001, lon: 0, alt: 200, source: 'device'),
        TrackElevationPoint(lat: 0.0002, lon: 0, alt: 100, source: 'device'),
      ];
      final smoothed = smoothByDistance(pts, windowM: 1000);
      for (final p in smoothed) {
        expect(p.alt, closeTo(133.33, 1));
      }
    });

    test('空点不参与平均，不会被拉成 0', () {
      final pts = [
        TrackElevationPoint(lat: 0, lon: 0, alt: 100, source: 'device'),
        const TrackElevationPoint(lat: 0.0001, lon: 0),
        TrackElevationPoint(lat: 0.0002, lon: 0, alt: 120, source: 'device'),
      ];
      final smoothed = smoothByDistance(pts, windowM: 1000);
      expect(smoothed[0].alt, closeTo(110, 1));
      expect(smoothed[2].alt, closeTo(110, 1));
      expect(smoothed[1].alt, isNull);
    });

    test('覆盖率、落差与归一化高度', () {
      final elev = TrackElevation(
        points: [
          const TrackElevationPoint(lat: 0, lon: 0, alt: 10, source: 'device'),
          const TrackElevationPoint(lat: 0.001, lon: 0, alt: 30, source: 'dem'),
          const TrackElevationPoint(lat: 0.002, lon: 0),
        ],
      );
      expect(elev.covered, 2);
      expect(elev.coverage, closeTo(2 / 3, 0.001));
      expect(elev.minAlt, 10);
      expect(elev.maxAlt, 30);
      expect(elev.relief, 20);
      final norm = normalizedHeights(elev);
      expect(norm[0], closeTo(0, 0.001));
      expect(norm[1], closeTo(1, 0.001));
      expect(norm[2], 0);
    });

    test('全无落差时归一化全 0', () {
      final elev = TrackElevation(
        points: [
          const TrackElevationPoint(lat: 0, lon: 0, alt: 50, source: 'device'),
          const TrackElevationPoint(lat: 0.001, lon: 0, alt: 50, source: 'device'),
        ],
      );
      expect(normalizedHeights(elev), [0.0, 0.0]);
    });
  });

  group('完整组装', () {
    test('设备回流 + DEM 补齐 + 平滑一条龙', () {
      final centerline = [
        (lat: 0.0, lon: 0.0),
        (lat: 0.001, lon: 0.0),
        (lat: 0.002, lon: 0.0),
      ];
      final result = buildTrackElevation(
        centerline: centerline,
        deviceRefs: [
          const ElevationRef(lat: 0.0, lon: 0.0, alt: 100),
        ],
        demSamples: [null, 150, 200],
        smoothWindowM: 1, // 关掉平滑，便于断言来源
      );
      expect(result.points[0].source, 'device');
      expect(result.points[0].alt, 100);
      expect(result.points[1].source, 'dem');
      expect(result.points[1].alt, 150);
      expect(result.points[2].source, 'dem');
      expect(result.points[2].alt, 200);
      expect(result.coverage, closeTo(1.0, 0.001));
    });
  });
}
