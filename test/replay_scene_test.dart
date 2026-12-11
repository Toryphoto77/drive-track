import 'package:drive_track/replay_geometry.dart';
import 'package:drive_track/replay_scene.dart';
import 'package:flutter_test/flutter_test.dart';

ReplaySample _s(double lat, double lon, int ms, {double ele = 0}) =>
    ReplaySample(
      lat: lat,
      lon: lon,
      eleM: ele,
      speedKmh: 60,
      timeMs: ms,
    );

void main() {
  test('empty scene is safe', () {
    final scene = buildReplayScene(const []);
    expect(scene.length, 0);
    expect(scene.totalLengthM, 0);
    expect(replaySceneLocalAt(scene, 5).x, 0);
    expect(replayNearestSampleIndex(scene, 1, 1), 0);
  });

  test('local meters and cumulative distance match known offsets', () {
    final samples = [
      _s(0, 0, 0),
      _s(0, 0.001, 1000),
      _s(0.001, 0.001, 2000),
    ];
    final scene = buildReplayScene(samples);
    expect(scene.x[0], 0);
    expect(scene.y[0], 0);
    expect(scene.x[1], closeTo(111.32, 0.01));
    expect(scene.y[2], closeTo(110.54, 0.01));
    expect(scene.distanceM.last, greaterThan(220));
  });

  test('fractional sample position interpolates between real samples', () {
    final scene = buildReplayScene([
      _s(0, 0, 0, ele: 10),
      _s(0, 0.002, 1000, ele: 20),
    ]);
    final mid = replaySceneLocalAt(scene, 0.5);
    expect(mid.x, closeTo(scene.x.last / 2, 1e-6));
    expect(mid.eleM, closeTo(5, 1e-6));
  });

  test('visible range narrows around the car and stays in bounds', () {
    final samples = [
      for (var i = 0; i < 100; i++) _s(0, i * 0.001, i * 100),
    ];
    final scene = buildReplayScene(samples);
    final range = replayVisibleRange(scene, 50, behindM: 100, aheadM: 300);
    expect(range.start, greaterThan(40));
    expect(range.end, lessThan(60));
    expect(range.end, greaterThan(range.start));
  });

  test('nearest index and seek time use the same timeline', () {
    final samples = [
      _s(0, 0, 0),
      _s(0, 0.001, 1000),
      _s(0, 0.002, 2000),
    ];
    final scene = buildReplayScene(samples);
    final i = replayNearestSampleIndex(scene, scene.x[2], scene.y[2]);
    expect(i, 2);
    expect(replaySampleElapsedMs(samples, 1.5), 1500);
  });
}
