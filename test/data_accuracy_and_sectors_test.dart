/// P0/P1 数据精度与分段口径回归测试：
/// - 里程改为速度积分（VBOX 口径），位置抖动不虚增；
/// - VBO 垂直速度来自气压差分，不再固定 0；
/// - 定位质量低的一圈标注且不进成绩；
/// - 多圈速度峰自动聚类成 Max-Speed Split 门，并写进 VBO [laptiming]。
import 'dart:io';
import 'dart:math' as math;

import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:drive_track/track_sector_auto.dart';
import 'package:drive_track/track_sector_data.dart';
import 'package:drive_track/track_sector_evidence.dart';
import 'package:drive_track/track_timing.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint pt(
  int t, {
  required double lat,
  required double lon,
  double speed = 0,
  double pressure = 1013.25,
  int? sat = 12,
  double hAcc = 3,
  double sAcc = 0.5,
}) =>
    TrackPoint(
      timeMs: t,
      lat: lat,
      lon: lon,
      alt: 10,
      speed: speed,
      bearing: 0,
      hAcc: hAcc,
      vAcc: 5,
      speedAcc: sAcc,
      provider: 'gps',
      longG: 0,
      latG: 0,
      vertG: 0,
      pitch: 0,
      roll: 0,
      heading: 0,
      pressureHpa: pressure,
      calibrated: true,
      satCount: sat,
    );

Trip tripOf(
  List<TrackPoint> points, {
  bool track = false,
  List<Map<String, dynamic>> laps = const [],
  String? trackId,
}) =>
    Trip(
      id: 'accuracy',
      mode: TripMode.car,
      startMs: points.isEmpty ? 0 : points.first.timeMs,
      endMs: points.isEmpty ? 0 : points.last.timeMs,
      points: points,
      events: const [],
      score: 0,
      subScores: const {},
      scoreReasons: const [],
      isTrackMode: track,
      lapsJson: laps,
      trackId: trackId,
    );

void main() {
  group('P0-1 速度积分里程', () {
    test('静止抖动点不计入里程，haversine 会虚增', () {
      final pts = [
        for (var i = 0; i < 21; i++)
          pt(
            i * 1000,
            lat: 31.1 + 0.000006 * math.sin(i.toDouble()),
            lon: 121.2 + 0.000006 * math.cos(i.toDouble()),
          ),
      ];
      expect(trackDistanceM(pts), greaterThan(1));
      expect(speedIntegratedDistances(pts).last, closeTo(0, 0.01));
      expect(tripOf(pts).speedDistanceM, closeTo(0, 0.01));
    });

    test('恒速直行：积分里程 = 速度 × 时间', () {
      final pts = [
        for (var i = 0; i <= 10; i++)
          pt(i * 1000, lat: 31.1, lon: 121.2 + i * 0.00025, speed: 20),
      ];
      expect(speedIntegratedDistances(pts).last, closeTo(200, 0.5));
    });

    test('速度明显低于位移时回退 haversine，防止里程被低估', () {
      final pts = [
        pt(0, lat: 31.1, lon: 121.2),
        pt(1000, lat: 31.11, lon: 121.2, speed: 1),
      ];
      expect(speedIntegratedDistances(pts).last, greaterThan(500));
    });
  });

  group('P0-2/P0-3 VBO 数据通道', () {
    test('气压下降产生正垂直速度，质量与距离通道按实测写入', () {
      final pts = [
        pt(0, lat: 31.1, lon: 121.2, speed: 20, pressure: 1013.25),
        pt(1000, lat: 31.1, lon: 121.2025, speed: 20, pressure: 1010.0),
        pt(2000, lat: 31.1, lon: 121.2050, speed: 20, pressure: 1007.0),
      ];
      final vbo = Store().toVbo(tripOf(pts), trimmed: false);
      final rows = vbo
          .split('\r\n')
          .where((l) => RegExp(r'^\d{3} \d{6}\.\d{2} ').hasMatch(l))
          .toList();
      expect(rows.length, 3);
      final vert = rows.map((l) => double.parse(l.split(' ')[8])).toList();
      // 气压下降 = 爬升 = 正垂直速度；不再是固定 0。
      expect(vert[1], greaterThan(0));
      final dist = rows.map((l) => double.parse(l.split(' ')[9])).toList();
      expect(dist[2], greaterThan(dist[1]));
      expect(dist[1], greaterThan(dist[0]));
    });
  });

  group('P0-4 圈速质量门控', () {
    test('低质量点占多数时圈标注 qualityLow 且不计成绩', () {
      expect(lapQualityLow(60, 50), isTrue);
      expect(lapQualityLow(60, 10), isFalse);
      // 无质量数据的老行程不判低质量。
      expect(lapQualityLow(0, 0), isFalse);
      final low = Lap(
        number: 1,
        startMs: 0,
        endMs: 1000,
        durationMs: 1000,
        pausedMs: 0,
        dwellNotCounted: false,
        sectorsMs: const [1000],
        qualityLow: true,
      );
      expect(low.counted, isFalse);
      expect(lapInvalidReason(low), '未计入 · 定位质量低');
    });

    test('TimedPoint 缺质量数据不判低质量，JSON 往返保留 qlo', () {
      final p = TimedPoint(timeMs: 0, lat: 0, lon: 0, speed: 10);
      expect(p.hasQualityData, isFalse);
      expect(p.isLowQuality, isFalse);
      final low = TimedPoint(
        timeMs: 0,
        lat: 0,
        lon: 0,
        speed: 10,
        satCount: 4,
      );
      expect(low.isLowQuality, isTrue);
      final lap = Lap(
        number: 1,
        startMs: 0,
        endMs: 1000,
        durationMs: 1000,
        pausedMs: 0,
        dwellNotCounted: false,
        sectorsMs: const [1000],
        qualityLow: true,
      );
      expect(Lap.fromJson(lap.toJson()).qualityLow, isTrue);
    });
  });

  group('P1 Max-Speed 自动分段与 VBO Split', () {
    List<TrackPoint> twoLapsWithPeaks() {
      final pts = <TrackPoint>[];
      for (var i = 0; i < 240; i++) {
        final a = (i % 120) * 2 * math.pi / 120;
        final inPeak = (i % 120 >= 28 && i % 120 <= 34) ||
            (i % 120 >= 78 && i % 120 <= 84);
        pts.add(
          pt(
            i * 1000,
            lat: 31.1 + 0.0008 * math.sin(a),
            lon: 121.2 + 0.0010 * math.cos(a),
            speed: inPeak ? 28 : 10,
          ),
        );
      }
      return pts;
    }

    List<Map<String, dynamic>> twoLapsJson() => [
      {
        'n': 1,
        's': 0,
        'e': 119000,
        'd': 119000,
        'paused': 0,
        'dwell': false,
        'sec': const [60000, 59000],
      },
      {
        'n': 2,
        's': 120000,
        'e': 239000,
        'd': 119000,
        'paused': 0,
        'dwell': false,
        'sec': const [60000, 59000],
      },
    ];

    test('两圈速度峰聚类生成 2 个稳定 Split 门', () {
      final pts = twoLapsWithPeaks();
      final laps = twoLapsJson().map(Lap.fromJson).toList();
      final result = autoMaxSpeedSplits(pts, laps: laps);
      expect(result, isNotNull);
      expect(result!.gates.length, 2);
      expect(result.confidence, greaterThan(0.9));
      expect(result.gates[0].fraction, lessThan(result.gates[1].fraction));
      final data = result.toTrackSectorData('test-track', evidenceRef: 't1');
      expect(data.source, TrackSectorSource.autoMaxSpeed);
      expect(data.gates.length, 2);
      expect(data.isValid, isTrue);
      expect(data.sourceLabel, '实测自动分段');
    });

    test('赛道包固定 N 段自动生成 N-1 个门（可变段数）', () {
      final pts = twoLapsWithPeaks();
      for (final n in [2, 3, 6, 10]) {
        final r = autoFixedSectors(pts, sectorCount: n);
        expect(r, isNotNull, reason: 'sectorCount=$n');
        expect(r!.gates.length, n - 1);
        var prev = 0.0;
        for (final g in r.gates) {
          expect(g.fraction, greaterThan(prev));
          expect(g.fraction, lessThan(1.0));
          prev = g.fraction;
        }
      }
      expect(autoFixedSectors(pts, sectorCount: 1), isNull);
      expect(autoFixedSectors(pts, sectorCount: 100), isNull);
    });

    test('VBO 注释段带入视频关联信息（不破坏标准列）', () {
      final pts = twoLapsWithPeaks();
      final trip = tripOf(pts, track: true, laps: twoLapsJson()).copyWith(
        videoPaths: const ['/videos/trip_60000.mp4', '/videos/trip_180000.mp4'],
      );
      final vbo = Store().toVbo(trip, trimmed: false);
      expect(vbo, contains('Video Segments : 2'));
      expect(vbo, contains('Video trip_60000.mp4 : start=60000ms'));
      expect(vbo, contains('Video trip_180000.mp4 : start=180000ms'));
      // 标准段仍在，未因注释改动被破坏。
      expect(vbo, contains('[column names]'));
      expect(vbo, contains('velocity kmh'));
      expect(vbo, contains('[data]'));
    });

    test('VBO 写入 Split 门，格式与 Start 门一致', () {
      final pts = twoLapsWithPeaks();
      final vbo = Store().toVbo(
        tripOf(pts, track: true, laps: twoLapsJson()),
        trimmed: false,
      );
      expect(vbo, contains('[laptiming]'));
      final splits = vbo
          .split('\r\n')
          .where((l) => l.startsWith('Split '))
          .toList();
      expect(splits.length, 2);
      for (final line in splits) {
        expect(line.split(' ').length, 7);
        expect(line, contains('¬ S'));
      }
    });

    test('无速度峰的单圈不编造分段', () {
      final pts = [
        for (var i = 0; i < 120; i++)
          pt(i * 1000, lat: 31.1, lon: 121.2 + i * 0.0002, speed: 10),
      ];
      final lap = Lap(
        number: 1,
        startMs: 0,
        endMs: 119000,
        durationMs: 119000,
        pausedMs: 0,
        dwellNotCounted: false,
        sectorsMs: const [],
      );
      expect(autoMaxSpeedSplits(pts, laps: [lap]), isNull);
    });
  });

  group('B 几何估算分段', () {
    List<GeoPoint> stadiumCenterline() {
      const baseLat = 31.0;
      const baseLon = 121.0;
      final cosLat = math.cos(baseLat * math.pi / 180);
      GeoPoint xy(double x, double y) => GeoPoint(
        baseLat + y / 110540,
        baseLon + x / (111320 * cosLat),
      );
      final pts = <GeoPoint>[];
      for (var i = 0; i < 50; i++) {
        pts.add(xy(-150 + 300 * i / 50, -80));
      }
      for (var i = 0; i < 40; i++) {
        final a = -math.pi / 2 + math.pi * i / 40;
        pts.add(xy(150 + 80 * math.cos(a), 80 * math.sin(a)));
      }
      for (var i = 0; i < 50; i++) {
        pts.add(xy(150 - 300 * i / 50, 80));
      }
      for (var i = 0; i < 40; i++) {
        final a = math.pi / 2 + math.pi * i / 40;
        pts.add(xy(-150 + 80 * math.cos(a), 80 * math.sin(a)));
      }
      return pts;
    }

    test('有中心线的直道末端生成 2 个估算 Split 门', () {
      final result = autoGeometricSplitsFromCenterline(stadiumCenterline());
      expect(result, isNotNull);
      expect(result!.gates.length, 2);
      expect(result.gates[0].fraction, lessThan(result.gates[1].fraction));
      final data = result.toTrackSectorData(
        'stadium',
        source: TrackSectorSource.estimated,
        evidenceRef: 'centerline',
      );
      expect(data.source, TrackSectorSource.estimated);
      expect(data.sourceLabel, '估算分段');
      expect(data.gates.length, 2);
      expect(data.isValid, isTrue);
    });

    test('中心线太短或没有明显直道时不编造分段', () {
      expect(autoGeometricSplitsFromCenterline([
        for (var i = 0; i < 20; i++) GeoPoint(31.0 + i * 0.0001, 121.0),
      ]), isNull);
      expect(autoGeometricSplitsFromCenterline([
        for (var i = 0; i < 120; i++)
          GeoPoint(
            31.0 + 0.002 * math.sin(i * math.pi / 60),
            121.0 + 0.004 * math.cos(i * math.pi / 60),
          ),
      ]), isNull);
    });

    test('证据闭环保留 gates / confidence / evidenceRef', () {
      final result = autoGeometricSplitsFromCenterline(stadiumCenterline())!;
      final data = result.toTrackSectorData(
        'stadium-gate-test',
        source: TrackSectorSource.estimated,
        evidenceRef: '中心线几何估算',
      );
      final evidence = SectorEvidence(
        id: 'geo-1',
        trackId: 'stadium-gate-test',
        kind: SectorEvidenceKind.geometryEstimated,
        boundaries: data.fractionsFromGates,
        sourceRef: '中心线几何估算',
        submittedAtMs: 1,
        status: SectorEvidenceStatus.approved,
        gates: data.gates,
        confidence: data.confidence,
        layoutId: 'stadium-gate-test',
      );
      final decoded = SectorEvidence.fromJson(evidence.toJson())!;
      expect(decoded.gates.length, 2);
      expect(decoded.confidence, isNotNull);
      final resolved = resolveSectorData('stadium-gate-test', [decoded]);
      expect(resolved.source, TrackSectorSource.estimated);
      expect(resolved.gates.length, 2);
      expect(resolved.evidenceRef, '中心线几何估算');
      expect(resolved.note, contains('置信度'));
    });

    test('采纳后的证据门会进入 VBO Split', () {
      addTearDown(() => SectorEvidenceService.instance.primeCache(const []));
      final result = autoGeometricSplitsFromCenterline(stadiumCenterline())!;
      final data = result.toTrackSectorData(
        'stadium-vbo-test',
        source: TrackSectorSource.estimated,
        evidenceRef: '中心线几何估算',
      );
      SectorEvidenceService.instance.primeCache([
        SectorEvidence(
          id: 'geo-vbo',
          trackId: 'stadium-vbo-test',
          kind: SectorEvidenceKind.geometryEstimated,
          boundaries: data.fractionsFromGates,
          sourceRef: '中心线几何估算',
          submittedAtMs: 1,
          status: SectorEvidenceStatus.approved,
          gates: data.gates,
          confidence: data.confidence,
        ),
      ]);
      final pts = [
        for (var i = 0; i < 40; i++)
          pt(i * 100, lat: 31.1, lon: 121.2 + i * 0.00002, speed: 10),
      ];
      final vbo = Store().toVbo(
        tripOf(pts, track: true, trackId: 'stadium-vbo-test'),
        trimmed: false,
      );
      final splits = vbo
          .split('\r\n')
          .where((l) => l.startsWith('Split '))
          .toList();
      expect(splits.length, 2);
    });
  });

  group('分段候选首次采纳保存', () {
    test('本机尚无证据文件时，submit → review → 再提交均成功', () async {
      final dir = await Directory.systemTemp.createTemp('dt-sector-evidence-');
      final service = SectorEvidenceService.instance;
      service.setDirectoryForTest(dir.path);
      service.primeCache(const []);
      addTearDown(() async {
        service.setDirectoryForTest(null);
        service.primeCache(const []);
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      SectorGate split(
        String label,
        double fraction,
      ) => SectorGate(
        kind: 'split',
        point: GeoPoint(31.1 + fraction * 0.001, 121.2),
        tangent: TrackDirection(1, 0),
        gateWidthM: 12,
        fraction: fraction,
        label: label,
      );
      const trackId = 'first-approve-track';
      final first = await service.submit(
        trackId: trackId,
        kind: SectorEvidenceKind.autoMaxSpeed,
        boundaries: const [0.3, 0.5],
        sourceRef: '本机 5 条赛道行程 / 4 圈 Max-Speed 聚类',
        submitterNote: '实测自动分段',
        gates: [split('S0', 0.3), split('S1', 0.5)],
        confidence: 1,
        layoutId: trackId,
      );
      await service.review(
        first.id,
        status: SectorEvidenceStatus.approved,
        reviewNote: '赛道资源页人工确认',
      );
      final second = await service.submit(
        trackId: trackId,
        kind: SectorEvidenceKind.geometryEstimated,
        boundaries: const [0.35, 0.55],
        sourceRef: '中心线几何估算',
      );

      final all = await service.loadAll();
      expect(all.length, 2);
      expect(all.first.isApproved, isTrue);
      expect(all.first.reviewNote, '赛道资源页人工确认');
      expect(all.first.gates.length, 2);
      expect(second.status, SectorEvidenceStatus.pending);
      final resolved = resolveSectorData(trackId, all);
      expect(resolved.source, TrackSectorSource.autoMaxSpeed);
      expect(resolved.gates.length, 2);
      expect(resolved.evidenceRef, contains('Max-Speed'));
    });
  });
}
