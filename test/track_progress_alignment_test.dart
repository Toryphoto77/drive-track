/// Position-based spatial alignment（按赛道进度）纯函数测试。
///
/// 覆盖：中心线投影起点归一化、反向中心线、跨起终点展开、幽灵车位置
/// 与“同一位置用时差”插值。缺失中心线 / 点不足一律返回 null。
import 'package:drive_track/models.dart';
import 'package:drive_track/track_creation.dart' show GeoPoint;
import 'package:drive_track/track_progress.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, double lat, double lon) => TrackPoint(
      timeMs: t,
      lat: lat,
      lon: lon,
      alt: 0,
      speed: 20,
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
      pressureHpa: 1013,
      calibrated: true,
    );

void main() {
  const line = [
    GeoPoint(31.0, 121.0),
    GeoPoint(31.001, 121.0),
    GeoPoint(31.002, 121.0),
  ];
  const start = GeoPoint(31.0, 121.0);
  final ref = [
    _pt(0, 31.0, 121.0),
    _pt(10000, 31.001, 121.0),
    _pt(20000, 31.002, 121.0),
  ];

  group('trackProgressAt', () {
    test('按起点归一化到 0~1', () {
      expect(
        trackProgressAt(
          centerline: line,
          start: start,
          point: const GeoPoint(31.0005, 121.0),
        ),
        closeTo(0.25, 1e-6),
      );
    });

    test('反向中心线取反进度', () {
      expect(
        trackProgressAt(
          centerline: line,
          start: start,
          point: const GeoPoint(31.0005, 121.0),
          reversed: true,
        ),
        closeTo(0.75, 1e-6),
      );
    });
  });

  group('trackProgressSeries', () {
    test('跨起终点时展开到 1 以上而不是倒退', () {
      // 终点与起点重合的折线：最后一段从 ~1 跳回 ~0，展开后应单调。
      const loop = [
        GeoPoint(31.0, 121.0),
        GeoPoint(31.001, 121.0),
        GeoPoint(31.001, 121.001),
        GeoPoint(31.0, 121.001),
        GeoPoint(31.0, 121.0),
      ];
      final pts = [
        _pt(0, 31.0, 121.0),
        _pt(1000, 31.001, 121.0),
        _pt(2000, 31.001, 121.001),
        _pt(3000, 31.0, 121.001),
        _pt(4000, 31.0, 121.0),
      ];
      final series = trackProgressSeries(
        centerline: loop,
        start: start,
        points: pts,
      );
      expect(series.length, 5);
      for (var i = 1; i < series.length; i++) {
        expect(series[i].progress, greaterThan(series[i - 1].progress));
      }
      expect(series.last.progress, closeTo(1.0, 0.1));
    });
  });

  group('幽灵车按赛道进度', () {
    test('进度 25% 落在参照圈四分之一处，朝向取该段行进方向', () {
      final g = ghostPositionAtProgress(
        centerline: line,
        start: start,
        referencePoints: ref,
        progress: 0.25,
      )!;
      expect(g.lat, closeTo(31.0005, 1e-6));
      expect(g.lon, closeTo(121.0, 1e-9));
      expect(g.headingDeg, closeTo(0, 1e-6));
    });

    test('反向中心线进度 25% 对应沿行车方向的四分之一处', () {
      final refReversed = [ref[2], ref[1], ref[0]];
      final g = ghostPositionAtProgress(
        centerline: line,
        start: start,
        referencePoints: refReversed,
        progress: 0.25,
        reversed: true,
      )!;
      expect(g.lat, closeTo(31.0015, 1e-6));
    });

    test('同进度用时差：25% 处参照圈用 5 秒', () {
      final ms = referenceElapsedMsAtProgress(
        centerline: line,
        start: start,
        referencePoints: ref,
        progress: 0.25,
      );
      expect(ms, 5000);
    });

    test('缺数据时返回 null，不编造位置', () {
      expect(
        ghostPositionAtProgress(
          centerline: const [start],
          start: start,
          referencePoints: ref,
          progress: 0.5,
        ),
        isNull,
      );
      expect(
        ghostPositionAtProgress(
          centerline: line,
          start: start,
          referencePoints: const [],
          progress: 0.5,
        ),
        isNull,
      );
    });
  });
}
