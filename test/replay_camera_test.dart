import 'dart:math' as math;

import 'package:drive_track/replay_camera.dart';
import 'package:drive_track/replay_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

ReplaySample _s(double x, double y, int ms, {double speed = 60}) =>
    ReplaySample(
      lat: y / 110540.0,
      lon: x / 111320.0,
      eleM: 0,
      speedKmh: speed,
      timeMs: ms,
    );

void main() {
  test('straight track has near-zero curvature', () {
    final samples = [
      for (var i = 0; i < 20; i++) _s(i * 10.0, 0, i * 200),
    ];
    expect(replayCurvatureDegPerM(samples, 10), lessThan(0.01));
  });

  test('sharp corner has positive curvature', () {
    final samples = <ReplaySample>[
      for (var i = 0; i < 10; i++) _s(i * 10.0, 0, i * 200),
      for (var i = 1; i <= 10; i++) _s(90.0, i * 10.0, (9 + i) * 200),
    ];
    expect(replayCurvatureDegPerM(samples, 14), greaterThan(0.2));
  });

  test('director chooses overview at start and finish', () {
    expect(
      chooseReplayShot(
        speedKmh: 0,
        curvatureDegPerM: 0,
        progress: 0,
        atStart: true,
        atFinish: false,
      ).mode,
      ReplayCameraMode.overview,
    );
    expect(
      chooseReplayShot(
        speedKmh: 120,
        curvatureDegPerM: 0,
        progress: 0.99,
        atStart: false,
        atFinish: true,
      ).mode,
      ReplayCameraMode.overview,
    );
  });

  test('director picks side then drone then chase by curvature', () {
    ReplayShotDecision shot(double k, double v) => chooseReplayShot(
      speedKmh: v,
      curvatureDegPerM: k,
      progress: 0.5,
      atStart: false,
      atFinish: false,
    );
    expect(shot(0.4, 90).mode, ReplayCameraMode.side);
    expect(shot(0.2, 90).mode, ReplayCameraMode.drone);
    expect(shot(0.01, 130).mode, ReplayCameraMode.chase);
  });

  test('ease is monotonic and endpoints exact', () {
    expect(replayCameraEase(-1), 0);
    expect(replayCameraEase(0), 0);
    expect(replayCameraEase(1), 1);
    expect(replayCameraEase(2), 1);
    var prev = 0.0;
    for (var i = 1; i <= 20; i++) {
      final v = replayCameraEase(i / 20);
      expect(v, greaterThanOrEqualTo(prev));
      prev = v;
    }
  });

  test('rig interpolates pitch and limits yaw step', () {
    final rig = ReplayCameraRig();
    rig.reset(
      const ReplayCameraFrame(
        yawRad: 0,
        pitchDeg: 46,
        zoom: 2,
        lookAheadM: 20,
        mode: ReplayCameraMode.chase,
      ),
    );
    final target = replayFrameForMode(
      ReplayCameraMode.overview,
      yawRad: math.pi,
      speedKmh: 0,
    );
    rig.update(target, nowMs: 1000);
    final first = rig.current;
    expect(first.pitchDeg, closeTo(46, 1e-6));
    expect((first.yawRad - 0).abs(), lessThanOrEqualTo(10 * math.pi / 180));
    rig.update(target, nowMs: 1700);
    expect(rig.current.pitchDeg, closeTo(70, 1e-6));
    expect(rig.current.zoom, closeTo(1, 1e-6));
  });
}
