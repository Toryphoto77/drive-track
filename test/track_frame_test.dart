import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/track_frame.dart';
import 'package:drive_track/track_timing.dart' show GeoPoint;

TrackPoint _p({
  required int t,
  required GeoPoint g,
  double speed = 20,
}) {
  return TrackPoint(
    timeMs: t,
    lat: g.lat,
    lon: g.lon,
    alt: 0,
    speed: speed,
    bearing: 90,
    hAcc: 1,
    vAcc: 1,
    speedAcc: 0.2,
    provider: 'test',
    longG: 0,
    latG: 0,
    vertG: 0,
    pitch: 0,
    roll: 0,
    heading: 0,
    pressureHpa: 1013,
    calibrated: true,
  );
}

GeoPoint _north(GeoPoint g, double meters) =>
    GeoPoint(g.lat + meters / 110540, g.lon);

List<GeoPoint> _straight({int count = 41, double stepDeg = 0.0002}) =>
    List.generate(count, (i) => GeoPoint(31.0, 121.0 + i * stepDeg));

List<GeoPoint> _circle({int count = 48, double radiusM = 180}) =>
    List.generate(count, (i) {
      final a = 2 * math.pi * i / count;
      return GeoPoint(
        31.0 + radiusM * math.cos(a) / 110540,
        121.0 +
            radiusM * math.sin(a) /
                (111320 * math.cos(31 * math.pi / 180)),
      );
    });

void main() {
  group('TrackFrameProjector', () {
    test('直线中心线：进度、横向偏移方向与置信度', () {
      final line = _straight();
      final projector = TrackFrameProjector(centerline: line);
      expect(projector.isUsable, isTrue);

      final onLine = projector.project(line[20])!;
      expect((onLine.progress - 20 / 40).abs(), lessThan(0.02));
      expect(onLine.lateralM.abs(), lessThan(0.5));
      expect(onLine.confidence, greaterThan(0.8));

      final left = projector.project(_north(line[20], 5))!;
      expect(left.lateralM, greaterThan(4));
      expect(left.confidence, lessThan(onLine.confidence));

      final far = projector.project(_north(line[20], 120))!;
      expect(far.confidence, lessThan(0.15));
    });

    test('起点可归一化，点数不足返回不可用', () {
      final line = _straight();
      final p = TrackFrameProjector(centerline: line, startPoint: line[10]);
      final s = p.project(line[10])!;
      expect(s.progress, lessThan(0.02));
      expect(TrackFrameProjector(centerline: line.take(1).toList()).isUsable,
          isFalse);
    });
  });

  group('走线一致性', () {
    test('同走线多圈得分高，偏离一圈得分降低', () {
      final line = _straight();
      final projector = TrackFrameProjector(centerline: line);
      final base = <TrackPoint>[
        for (var i = 0; i < line.length; i++)
          _p(t: i * 100, g: line[i], speed: 25),
      ];
      final high = lineConsistencyScore(projector, [base, base], bins: 8);
      expect(high, isNotNull);
      expect(high!, greaterThan(90));

      final shifted = [
        for (var i = 0; i < line.length; i++)
          _p(t: i * 100, g: _north(line[i], 6), speed: 25),
      ];
      final low = lineConsistencyScore(projector, [base, shifted], bins: 8);
      expect(low, isNotNull);
      expect(low!, lessThan(high));

      final buckets = lateralBuckets(projector, [base, shifted], bins: 8);
      expect(buckets.length, greaterThanOrEqualTo(6));
      expect(buckets.first.stdM, greaterThan(0));
    });

    test('单圈不给分，避免伪造一致性', () {
      final line = _straight();
      final projector = TrackFrameProjector(centerline: line);
      expect(
        lineConsistencyScore(projector, [
          [for (final g in line) _p(t: 0, g: g)]
        ], bins: 8),
        isNull,
      );
    });
  });

  group('弯道与事件', () {
    test('圆环识别出弯道，直线不识别弯道', () {
      final corners = detectCornersByCurvature(_circle());
      expect(corners.length, greaterThanOrEqualTo(1));
      expect(corners.first.radiusM, lessThan(400));
      expect(detectCornersByCurvature(_straight()), isEmpty);
    });

    test('重刹车事件带赛道进度', () {
      final line = _straight();
      final projector = TrackFrameProjector(centerline: line);
      final pts = <TrackPoint>[
        for (var i = 0; i < 8; i++)
          _p(t: i * 200, g: line[i], speed: 30 - i * 4),
      ];
      final events = detectBrakeEvents(projector, pts, minDecel: 4);
      expect(events.length, 1);
      expect(events.first.peakDecel, greaterThanOrEqualTo(20));
      expect(events.first.progress, greaterThanOrEqualTo(0.0));
      expect(events.first.progress, lessThanOrEqualTo(1.0));
    });
  });
}
