import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/track_analysis_pro_data.dart';
import 'package:drive_track/track_progress.dart';
import 'package:drive_track/track_timing.dart';

/// 构造圆形中心线 + 沿中心线匀速行驶的轨迹点。
List<GeoPoint> _circleLine({int count = 360, double radiusM = 100}) => [
      for (var i = 0; i < count; i++)
        GeoPoint(
          31.0 + (radiusM * math.cos(i / count * 2 * math.pi)) / 111320,
          121.0 +
              (radiusM * math.sin(i / count * 2 * math.pi)) /
                  (111320 * math.cos(31.0 * math.pi / 180)),
        ),
    ];

List<TrackPoint> _lapsPoints(List<GeoPoint> line, int count) {
  const startMs = 1_700_000_000_000;
  return [
    for (var i = 0; i < count; i++)
      TrackPoint(
        timeMs: startMs + (i * 250),
        lat: line[(i * line.length / count).floor()].lat,
        lon: line[(i * line.length / count).floor()].lon,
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
      ),
  ];
}

/// 测试内保留的原实现（逐点重算距离），用于结果对照。
int _slowElapsedAtDistance(List<TrackPoint> ref, double d) {
  final dists = speedIntegratedDistances(ref);
  if (d <= 0) return 0;
  if (d >= dists.last) return ref.last.timeMs - ref.first.timeMs;
  for (var i = 1; i < dists.length; i++) {
    if (dists[i] >= d) {
      final span = dists[i] - dists[i - 1];
      final t0 = (ref[i - 1].timeMs - ref.first.timeMs).toDouble();
      final t1 = (ref[i].timeMs - ref.first.timeMs).toDouble();
      if (span <= 0) return t1.round();
      return (t0 + (t1 - t0) * (d - dists[i - 1]) / span).round();
    }
  }
  return ref.last.timeMs - ref.first.timeMs;
}

void main() {
  final line = _circleLine();
  final ref = _lapsPoints(line, 1200);
  final dists = speedIntegratedDistances(ref);

  group('ProReferenceIndex', () {
    test('距离轴结果与逐点重算一致', () {
      final idx = ProReferenceIndex.build(
        points: ref,
        distances: dists,
        centerline: line,
        start: line.first,
      );
      for (final d in [
        0.0,
        10.0,
        dists.last * 0.25,
        dists.last * 0.5,
        dists.last * 0.9,
        dists.last,
      ]) {
        expect(idx.elapsedAtDistance(d), _slowElapsedAtDistance(ref, d));
      }
    });

    test('位置轴结果与逐点重算一致', () {
      final idx = ProReferenceIndex.build(
        points: ref,
        distances: dists,
        centerline: line,
        start: line.first,
        withProgress: true,
      );
      for (final p in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        final fast = idx.elapsedAtProgress(p);
        final slow = referenceElapsedMsAtProgress(
          centerline: line,
          start: line.first,
          referencePoints: ref,
          progress: p,
        );
        expect(fast, slow);
      }
    });

    test('缺线与空圈时安全退化', () {
      final idx = ProReferenceIndex.build(
        points: const [],
        centerline: const [],
        start: const GeoPoint(0, 0),
      );
      expect(idx.elapsedAtDistance(10), isNull);
      expect(idx.elapsedAtProgress(0.5), isNull);
    });

    test('预计算索引的逐点查询显著快于逐点重算', () {
      final stopwatch = Stopwatch()..start();
      for (var i = 0; i < dists.length; i++) {
        _slowElapsedAtDistance(ref, dists[i]);
      }
      final slowMs = stopwatch.elapsedMilliseconds;

      stopwatch.reset();
      final idx = ProReferenceIndex.build(
        points: ref,
        distances: dists,
        centerline: line,
        start: line.first,
      );
      for (var i = 0; i < dists.length; i++) {
        idx.elapsedAtDistance(dists[i]);
      }
      final fastMs = stopwatch.elapsedMilliseconds;

      // 宽松断言：只验证量级差异，不在 CI 上卡具体毫秒。
      expect(fastMs * 5, lessThan(slowMs + 5),
          reason: '预计算路径应至少快一个量级（slow=$slowMs ms, fast=$fastMs ms）');
    });
  });
}
