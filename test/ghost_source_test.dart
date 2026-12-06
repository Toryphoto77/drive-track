import 'package:flutter_test/flutter_test.dart';

import 'package:drive_track/ghost_source.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:drive_track/track_timing.dart';

// --- fixtures（与 v134_reference_ghost_test.dart 保持一致） ---

const _trackId = 'track_test_circuit';

TrackPoint _pt(int t, double lat, double lon, {double speedMs = 10}) {
  return TrackPoint(
    timeMs: t,
    lat: lat,
    lon: lon,
    alt: 10,
    speed: speedMs,
    bearing: 0,
    hAcc: 5,
    vAcc: 5,
    speedAcc: 0,
    provider: 'gps',
    longG: 0.1,
    latG: 0.2,
    vertG: 0,
    pitch: 0,
    roll: 0,
    heading: 0,
    pressureHpa: 1013,
    calibrated: true,
  );
}

Lap _mkLap({
  required int number,
  required int startMs,
  required int endMs,
  int? durationMs,
  int pausedMs = 0,
  bool dwellNotCounted = false,
  List<int> sectorsMs = const [],
}) {
  return Lap(
    number: number,
    startMs: startMs,
    endMs: endMs,
    durationMs: durationMs ?? (endMs - startMs),
    pausedMs: pausedMs,
    dwellNotCounted: dwellNotCounted,
    sectorsMs: sectorsMs,
  );
}

Trip _mkTrip({
  required String id,
  required int startMs,
  required List<Lap> laps,
}) {
  // 生成一条 laps 范围内的 TrackPoint 列表
  final pts = <TrackPoint>[];
  for (final l in laps) {
    for (var i = 0; i < 10; i++) {
      final t = l.startMs + ((l.endMs - l.startMs) * i ~/ 10);
      pts.add(_pt(
        t,
        31.1 + i * 0.0001,
        121.2 + i * 0.0001,
      ));
    }
  }
  final totalEnd = laps.last.endMs;
  return Trip(
    id: id,
    mode: TripMode.car,
    startMs: startMs,
    endMs: totalEnd,
    points: pts,
    events: const [],
    score: 0,
    subScores: const {},
    scoreReasons: const [],
    trackId: _trackId,
    trackName: '测试赛道',
    isTrackMode: true,
    lapsJson: laps.map((l) => l.toJson()).toList(),
  );
}

void main() {
  group('GhostSourceLabel', () {
    test('全部 6 种源有中文标签且非空', () {
      for (final s in GhostSource.values) {
        expect(s.zhName, isNotEmpty);
        expect(s.shortLabel, isNotEmpty);
      }
    });

    test('sessionBest 叫"今日最快"', () {
      expect(GhostSource.sessionBest.zhName, '今日最快');
    });
  });

  group('lapSliceFrom', () {
    test('空输入返回空', () {
      final lap = _mkLap(number: 1, startMs: 0, endMs: 1000);
      expect(lapSliceFrom(const [], lap), isEmpty);
    });

    test('lap 范围外的点被过滤，范围内保留', () {
      final points = [
        _pt(500, 31.1, 121.2),
        _pt(1500, 31.1, 121.2),
        _pt(2500, 31.1, 121.2),
      ];
      final lap = _mkLap(number: 1, startMs: 1000, endMs: 2000);
      final slice = lapSliceFrom(points, lap);
      expect(slice.length, 1);
      expect(slice.first.timeMs, 1500);
    });

    test('刚好 startMs / endMs 的点也在范围内', () {
      final points = [
        _pt(1000, 31.1, 121.2),
        _pt(2000, 31.1, 121.2),
      ];
      final lap = _mkLap(number: 1, startMs: 1000, endMs: 2000);
      final slice = lapSliceFrom(points, lap);
      expect(slice.length, 2);
    });
  });

  group('haversineDistanceM', () {
    test('相同坐标返回 0', () {
      final d = haversineDistanceM(31.1, 121.2, 31.1, 121.2);
      expect(d, closeTo(0, 0.5));
    });

    test('上海 500m 两点在合理范围内 (±30m)', () {
      // 上海 31.1°N 附近，0.005°lon ≈ 484m
      final d = haversineDistanceM(31.1, 121.2, 31.1, 121.205);
      expect(d, closeTo(480, 30));
    });

    test('NaN / Infinity 坐标返回无穷大', () {
      expect(haversineDistanceM(double.nan, 121.2, 31.1, 121.2), greaterThan(1e300));
      expect(haversineDistanceM(31.1, 121.2, double.infinity, 121.2), greaterThan(1e300));
    });
  });

  group('GhostRef', () {
    test('构造后 source / lap / points / label / tripId 全保留', () {
      final lap = _mkLap(number: 1, startMs: 0, endMs: 1000);
      final points = [_pt(0, 31.1, 121.2), _pt(500, 31.1, 121.2), _pt(1000, 31.1, 121.2)];
      final ref = GhostRef(
        source: GhostSource.customTrip,
        lap: lap,
        points: points,
        label: '自定义 · 1:23.4',
        tripId: 'trip_abc',
      );
      expect(ref.source, GhostSource.customTrip);
      expect(ref.lap.number, 1);
      expect(ref.points.length, 3);
      expect(ref.label, '自定义 · 1:23.4');
      expect(ref.tripId, 'trip_abc');
    });
  });

  group('GhostSourceProvider（历史 Trip 相关源）', () {
    late GhostSourceProvider prov;
    setUp(() {
      prov = GhostSourceProvider(
        store: Store(),
        trackId: _trackId,
        mode: TripMode.car,
      );
    });

    test('previousVisitRef 取最新 Trip 的最佳圈', () {
      final oldTrip = _mkTrip(
        id: 'old', startMs: 1_000_000,
        laps: [
          _mkLap(number: 1, startMs: 1_000_000, endMs: 1_025_000),
          _mkLap(number: 2, startMs: 1_025_000, endMs: 1_052_000),
        ],
      );
      final newTrip = _mkTrip(
        id: 'new', startMs: 2_000_000,
        laps: [_mkLap(number: 1, startMs: 2_000_000, endMs: 2_018_000)],
      );
      final ref = prov.previousVisitRef(historyTrips: [newTrip, oldTrip]);
      expect(ref, isNotNull);
      expect(ref!.source, GhostSource.previousVisit);
      expect(ref.tripId, 'new');
      expect(ref.lap.durationMs, 18_000);
      expect(ref.points.length, greaterThanOrEqualTo(2));
    });

    test('personalAllTimeRef 取所有 Trip 里最快的那圈', () {
      final tripA = _mkTrip(
        id: 'a', startMs: 1_000_000,
        laps: [_mkLap(number: 1, startMs: 1_000_000, endMs: 1_025_000)],
      );
      final tripB = _mkTrip(
        id: 'b', startMs: 2_000_000,
        laps: [
          _mkLap(number: 1, startMs: 2_000_000, endMs: 2_012_000),
          _mkLap(number: 2, startMs: 2_012_000, endMs: 2_030_000),
        ],
      );
      final tripC = _mkTrip(
        id: 'c', startMs: 3_000_000,
        laps: [_mkLap(number: 1, startMs: 3_000_000, endMs: 3_020_000)],
      );
      final ref = prov.personalAllTimeRef(
        historyTrips: [tripC, tripB, tripA]);
      expect(ref, isNotNull);
      expect(ref!.source, GhostSource.personalAllTime);
      expect(ref.tripId, 'b');
      expect(ref.lap.durationMs, 12_000);
    });

    test('空 historyTrips → 两个 ref 都返回 null', () {
      expect(prov.previousVisitRef(historyTrips: const []), isNull);
      expect(prov.personalAllTimeRef(historyTrips: const []), isNull);
    });
  });

  group('GhostSourceProvider.customRef', () {
    test('从指定 Trip + 圈号返回 GhostRef', () {
      final trip = _mkTrip(
        id: 'custom_trip', startMs: 1_000_000,
        laps: [
          _mkLap(number: 1, startMs: 1_000_000, endMs: 1_020_000),
          _mkLap(number: 2, startMs: 1_020_000, endMs: 1_035_000),
        ],
      );
      final prov = GhostSourceProvider(
        store: Store(), trackId: _trackId, mode: TripMode.car);
      final ref = prov.customRef(trip: trip, lapNumber: 2);
      expect(ref, isNotNull);
      expect(ref!.source, GhostSource.customTrip);
      expect(ref.lap.number, 2);
      expect(ref.lap.durationMs, 15_000);
    });

    test('圈号不存在 → 返回 null', () {
      final trip = _mkTrip(
        id: 'custom_trip', startMs: 1_000_000,
        laps: [_mkLap(number: 1, startMs: 1_000_000, endMs: 1_020_000)],
      );
      final prov = GhostSourceProvider(
        store: Store(), trackId: _trackId, mode: TripMode.car);
      expect(prov.customRef(trip: trip, lapNumber: 99), isNull);
    });
  });
}
