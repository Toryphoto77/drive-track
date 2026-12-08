import 'dart:math' as math;

import 'package:drive_track/models.dart';
import 'package:drive_track/video_multisource_align.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt({
  required int timeMs,
  required double speedKmh,
  double longG = 0,
  double latG = 0,
  double alt = 10,
  bool calibrated = false,
  int? satCount,
  double hAcc = 2,
}) {
  return TrackPoint(
    timeMs: timeMs,
    lat: 31.0 + timeMs / 1000000000.0,
    lon: 121.0 + timeMs / 1000000000.0,
    alt: alt,
    speed: speedKmh,
    bearing: 90,
    hAcc: hAcc,
    vAcc: 3,
    speedAcc: 0.2,
    provider: 'test',
    longG: longG,
    latG: latG,
    vertG: 0,
    pitch: 0,
    roll: 0,
    heading: 90,
    pressureHpa: 1013,
    calibrated: calibrated,
    satCount: satCount,
  );
}

void main() {
  group('多源自动对齐', () {
    test('遥测事件指纹能识别重刹车和 IMU 冲击', () {
      final base = 1_000_000;
      final points = <TrackPoint>[
        for (var i = 0; i < 120; i++)
          _pt(timeMs: base + i * 250, speedKmh: 60),
      ];
      final idx = 60;
      points[idx] = _pt(
        timeMs: base + idx * 250,
        speedKmh: 52,
        longG: -1.1,
        calibrated: true,
      );
      points[idx + 1] = _pt(
        timeMs: base + (idx + 1) * 250,
        speedKmh: 46,
        longG: -0.9,
        calibrated: true,
      );
      final anchors = detectTelemetryAnchors(points);
      expect(anchors.map((a) => a.kind), contains('brake'));
      expect(anchors.map((a) => a.kind), contains('gSpike'));
    });

    test('漂移估计能恢复线性时钟漂移', () {
      final pairs = [
        for (var i = 0; i < 8; i++)
          AnchorPair(
            kind: 'brake',
            videoMs: i * 10000,
            impliedOffsetMs: 1500 + (0.002 * i * 10000).round(),
            errorMs: 100,
            strength: 1,
          ),
      ];
      final drift = estimateClockDrift(pairs);
      expect(drift, isNotNull);
      expect(drift!.used, 8);
      expect(drift.offsetMs, closeTo(1500, 80));
      expect(drift.driftPpm, closeTo(2000, 30));
      expect(drift.confidence, greaterThan(0.7));
    });

    test('带漂移的合成记录能恢复多源偏移', () {
      const tripStart = 2_000_000;
      const trueOffsetMs = 1500;
      const driftPpm = 0.008;
      const stepMs = 250;
      const durationMs = 120000;
      final eventRel = [12000, 30000, 48000, 66000, 84000, 102000];
      final points = <TrackPoint>[];

      for (var t = 0; t <= durationMs; t += stepMs) {
        var speed = 60.0 + 12 * math.sin(t / 9000.0);
        var longG = 0.0;
        var calibrated = false;
        for (final e in eventRel) {
          if (t >= e && t < e + stepMs) {
            speed -= 8;
            longG = -1.0;
            calibrated = true;
          }
        }
        points.add(
          _pt(
            timeMs: tripStart + t,
            speedKmh: speed,
            longG: longG,
            calibrated: calibrated,
            satCount: 12,
          ),
        );
      }

      final videoMotion = List<double>.filled(durationMs ~/ stepMs, 0.4);
      for (final e in eventRel) {
        final implied = trueOffsetMs + driftPpm * e;
        final videoMs = e - implied;
        final idx = (videoMs / stepMs).round() - 1;
        if (idx >= 0 && idx < videoMotion.length) {
          videoMotion[idx] = 20;
        }
      }

      final result = alignVideoMultiSource(
        points: points,
        videoMotion: videoMotion,
        sampleIntervalMs: stepMs,
        tripStartMs: tripStart,
        initialOffsetMs: 1400,
        videoDurationMs: durationMs,
      );
      expect(result, isNotNull);
      expect(result!.anchorCount, greaterThanOrEqualTo(3));
      expect(result.reliable, isTrue);
      expect(result.sources, contains('事件指纹'));
      final expectedMidpoint =
          trueOffsetMs + driftPpm * (durationMs / 2);
      expect(result.offsetMs, closeTo(expectedMidpoint, 900));
      expect(result.driftPpm, closeTo(8000, 1800));
    });

    test('静止样本不返回伪精确对齐', () {
      final base = 3_000_000;
      final points = [
        for (var i = 0; i < 100; i++)
          _pt(timeMs: base + i * 250, speedKmh: 0),
      ];
      final motion = List<double>.filled(100, 1);
      final result = alignVideoMultiSource(
        points: points,
        videoMotion: motion,
        sampleIntervalMs: 250,
        tripStartMs: base,
        initialOffsetMs: 0,
        videoDurationMs: 25000,
      );
      expect(result, isNull);
    });
  });
}
