import 'dart:math' as math;

import 'package:drive_track/models.dart';
import 'package:drive_track/track_analysis_pro_data.dart';
import 'package:drive_track/track_sector_data.dart';
import 'package:drive_track/track_timing.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(
  int t, {
  required double lat,
  required double lon,
  required double speed,
}) => TrackPoint(
  timeMs: t,
  lat: lat,
  lon: lon,
  alt: 10,
  speed: speed,
  bearing: 0,
  hAcc: 3,
  vAcc: 5,
  speedAcc: 0.3,
  provider: 'gps',
  longG: 0,
  latG: 0,
  vertG: 0,
  pitch: 0,
  roll: 0,
  heading: 0,
  pressureHpa: 1013.25,
  calibrated: true,
);

Lap _lap(int n, int s, int e) => Lap(
  number: n,
  startMs: s,
  endMs: e,
  durationMs: e - s,
  pausedMs: 0,
  dwellNotCounted: false,
  sectorsMs: const [20000, 20000, 20000],
);

TrackSectorData _threeSectors() => TrackSectorData(
  trackId: 'pro-test',
  source: TrackSectorSource.estimated,
  boundaries: const [1 / 3, 2 / 3],
  gates: [
    for (var i = 1; i <= 2; i++)
      SectorGate(
        kind: 'split',
        point: GeoPoint(31.0 + i * 0.001, 121.0),
        tangent: TrackDirection(1, 0),
        gateWidthM: 12,
        fraction: i / 3,
        label: 'S$i',
      ),
  ],
  note: '测试分段',
);

void main() {
  group('理想圈拼接', () {
    test('每段取真实最快圈片段，来源可追溯且不生成假坐标', () {
      final points = <TrackPoint>[];
      final laps = <Lap>[];
      for (var lap = 0; lap < 3; lap++) {
        final start = lap * 60000;
        for (var i = 0; i < 60; i++) {
          final f = i / 59;
          // 只有第 0/1/2 圈分别在 S1/S2/S3 最快，其余段较慢。
          final fastSector = lap;
          final sector = (f * 3).floor().clamp(0, 2);
          final speed = sector == fastSector ? 40.0 : 12.0;
          points.add(
            _pt(
              start + i * 1000,
              lat: 31.0 + 0.002 * math.sin(f * 2 * math.pi),
              lon: 121.0 + 0.003 * math.cos(f * 2 * math.pi),
              speed: speed,
            ),
          );
        }
        laps.add(_lap(lap + 1, start, start + 59000));
      }
      final ideal = buildIdealLapTrace(
        points: points,
        laps: laps,
        sectorData: _threeSectors(),
      );
      expect(ideal, isNotNull);
      expect(ideal!.segments.length, 3);
      expect(ideal.sourceLaps.toSet().length, 3);
      expect(ideal.durationMs, lessThan(59000));
      expect(ideal.points.length, greaterThan(12));
      final known = points
          .map((p) => '${p.lat.toStringAsFixed(8)},${p.lon.toStringAsFixed(8)}')
          .toSet();
      for (final p in ideal.points) {
        expect(
          known.contains(
            '${p.lat.toStringAsFixed(8)},${p.lon.toStringAsFixed(8)}',
          ),
          isTrue,
        );
      }
    });

    test('没有真实分段门或不足两圈时不编造理想圈', () {
      final pts = [
        for (var i = 0; i < 60; i++)
          _pt(i * 1000, lat: 31.0, lon: 121.0 + i * 0.0001, speed: 20),
      ];
      expect(
        buildIdealLapTrace(
          points: pts,
          laps: [_lap(1, 0, 59000)],
          sectorData: _threeSectors(),
        ),
        isNull,
      );
      expect(
        buildIdealLapTrace(
          points: pts,
          laps: [_lap(1, 0, 59000), _lap(2, 60000, 119000)],
          sectorData: null,
        ),
        isNull,
      );
    });
  });

  group('分段方式', () {
    test('等距 N 段按中心线生成 N-1 个 Split 门', () {
      final centerline = [
        for (var i = 0; i < 80; i++)
          GeoPoint(31.0 + 0.00002 * i, 121.0 + 0.00005 * i),
      ];
      final result = equalDistanceSectorsFromCenterline(centerline, sectors: 4);
      expect(result, isNotNull);
      expect(result!.gates.length, 3);
      expect(result.gates[0].fraction, lessThan(result.gates[1].fraction));
      expect(result.gates[1].fraction, lessThan(result.gates[2].fraction));
      expect(
        result.toTrackSectorData('x').source,
        TrackSectorSource.autoMaxSpeed,
      );
    });

    test('用户自定义门文件可往返且不冒充官方', () {
      final base = _threeSectors();
      final data = TrackSectorData(
        trackId: base.trackId,
        source: base.source,
        boundaries: base.boundaries,
        gates: base.gates,
        evidenceRef: '本机文件',
        note: base.note,
      );
      final json = encodeUserSectors(data);
      final decoded = decodeUserSectors(json, trackId: 'pro-test');
      expect(decoded, isNotNull);
      expect(decoded!.gates.length, 2);
      expect(decoded.fractionsFromGates[0], closeTo(1 / 3, 1e-6));
      expect(decoded.source, TrackSectorSource.measured);
      expect(decodeUserSectors('{"kind":"other"}', trackId: 'x'), isNull);
    });

    test('多圈重复的加减速峰生成 Split 门', () {
      final points = <TrackPoint>[];
      final laps = <Lap>[];
      for (var lap = 0; lap < 2; lap++) {
        final start = lap * 120000;
        for (var i = 0; i < 120; i++) {
          final f = i / 119;
          final nearA = (f - 0.3).abs() < 0.04;
          final nearB = (f - 0.7).abs() < 0.04;
          final speed = nearA || nearB ? 6.0 : 24.0;
          points.add(
            _pt(
              start + i * 1000,
              lat: 31.0 + 0.0015 * math.sin(f * 2 * math.pi),
              lon: 121.0 + 0.002 * math.cos(f * 2 * math.pi),
              speed: speed,
            ),
          );
        }
        laps.add(_lap(lap + 1, start, start + 119000));
      }
      final result = accelDecelSectors(points, laps: laps);
      expect(result, isNotNull);
      expect(result!.gates.length, 2);
      expect(result.gates[0].fraction, lessThan(result.gates[1].fraction));
    });
  });

  test('区间测量统计 min/max/avg 与平均 Delta', () {
    final stats = measureChannelRange(
      fractions: const [0.1, 0.3, 0.5, 0.7, 0.9],
      values: const [1, 2, 3, 4, 5],
      deltaMs: const [-1000, -500, 0, 500, 1000],
      from: 0.2,
      to: 0.8,
    );
    expect(stats, isNotNull);
    expect(stats!.sampleCount, 3);
    expect(stats.min, closeTo(2, 1e-9));
    expect(stats.max, closeTo(4, 1e-9));
    expect(stats.avg, closeTo(3, 1e-9));
    expect(stats.deltaMs, closeTo(0, 1e-9));
  });

  test('双视频开录时间解析：识别关联命名并拒绝异常偏移', () {
    expect(
      videoOpenMsForTrip('C:/videos/trip_1700123456789.mp4', 1700123450000),
      1700123456789,
    );
    expect(
      videoOpenMsForTrip('/tmp/trip_1700123456789.MP4', 1700123450000),
      1700123456789,
    );
    expect(
      videoOpenMsForTrip('/tmp/trip_1700123456789.mp4', 1700000000000),
      isNull,
    );
    expect(videoOpenMsForTrip('/tmp/clip.mp4', 1700123450000), isNull);
  });
}
