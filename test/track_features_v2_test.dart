import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:drive_track/lap_coach.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:drive_track/track_day_log.dart';
import 'package:drive_track/track_library.dart';
import 'package:drive_track/track_sector_data.dart';
import 'package:drive_track/track_sector_evidence.dart';
import 'package:drive_track/track_timing.dart';
import 'package:drive_track/verified_lap.dart';
import 'package:drive_track/video_lap_link.dart';

TrackPoint _p({
  required int t,
  String provider = 'external',
  double hAcc = 3,
  double speed = 20,
  double lat = 31.0,
  double lon = 121.0,
  bool estimated = false,
}) => TrackPoint(
  timeMs: t,
  lat: lat,
  lon: lon,
  alt: 10,
  speed: speed,
  bearing: 0,
  hAcc: hAcc,
  vAcc: 5,
  speedAcc: 0.3,
  provider: provider,
  longG: 0,
  latG: 0,
  vertG: 0,
  pitch: 0,
  roll: 0,
  heading: 0,
  pressureHpa: 1013,
  calibrated: true,
  estimated: estimated,
);

Trip _trip({
  List<TrackPoint>? points,
  List<String> videos = const [],
  int startMs = 1000000,
  int endMs = 1210000,
}) => Trip(
  id: 't1',
  mode: TripMode.car,
  startMs: startMs,
  endMs: endMs,
  points: points ?? const [],
  events: const [],
  score: 0,
  subScores: const {},
  scoreReasons: const [],
  videoPaths: videos,
  isTrackMode: true,
  trackId: 'shanghai',
  trackName: '上海国际赛车场',
);

Lap _lap({int n = 1, int start = 1030000, int dur = 90000, List<int>? sec}) =>
    Lap(
      number: n,
      startMs: start,
      endMs: start + dur,
      durationMs: dur,
      pausedMs: 0,
      dwellNotCounted: false,
      sectorsMs: sec ?? const [30000, 30000, 30000],
    );

void main() {
  group('视频联动：圈 → 视频段', () {
    test('按段文件名时间戳定位，段内位置正确', () {
      final trip = _trip(
        videos: const ['/v/trip_1000000.mp4', '/v/trip_1600000.mp4'],
        endMs: 2000000,
      );
      final spans = videoSegmentSpans(trip);
      expect(spans.length, 2);
      expect(spans.first.offsetMs, 0);
      expect(spans.first.estimated, isFalse);
      expect(spans[1].offsetMs, 600000);

      final lap = _lap(start: 1300000, dur: 90000); // 行程内 300s
      final target = locateLapVideo(trip, lap);
      expect(target, isNotNull);
      expect(target!.segmentIndex, 0);
      expect(target.seekMs, 300000);
      expect(target.segmentCount, 1);
    });

    test('文件名解析失败时按段序号 × 10 分钟估算并标记', () {
      final trip = _trip(
        videos: const ['/v/a.mp4', '/v/b.mp4'],
        endMs: 1000000 + 1500000,
      );
      final spans = videoSegmentSpans(trip);
      expect(spans.first.estimated, isTrue);
      expect(spans[1].offsetMs, kVideoSegmentMaxMs);
    });

    test('跨段圈返回覆盖的全部段号', () {
      final trip = _trip(
        videos: const ['/v/trip_1000000.mp4', '/v/trip_1300000.mp4'],
        endMs: 1400000,
      );
      final lap = _lap(start: 1250000, dur: 120000);
      expect(locateLapVideo(trip, lap)!.segmentCount, 2);
      expect(videoSegmentsForLap(trip, lap), [0, 1]);
    });

    test('无视频时返回 null / 空列表', () {
      final trip = _trip();
      expect(locateLapVideo(trip, _lap()), isNull);
      expect(videoSegmentsForLap(trip, _lap()), isEmpty);
    });
  });

  group('已验证圈速', () {
    test('外接 GPS 10Hz + 精度 3m + 计入圈 → 已验证', () {
      final pts = [
        for (var i = 0; i < 200; i++)
          _p(t: 1030000 + i * 100, hAcc: 3),
      ];
      final v = verifyLapGps(_trip(points: pts), _lap());
      expect(v.verified, isTrue, reason: v.failures.join('; '));
      expect(v.hz, closeTo(10, 0.01));
    });

    test('手机 GPS 不算已验证', () {
      final pts = [
        for (var i = 0; i < 200; i++)
          _p(t: 1030000 + i * 100, provider: 'gps'),
      ];
      final v = verifyLapGps(_trip(points: pts), _lap());
      expect(v.verified, isFalse);
      expect(v.failures.any((f) => f.contains('外接')), isTrue);
    });

    test('5Hz 更新率不通过', () {
      final pts = [
        for (var i = 0; i < 200; i++)
          _p(t: 1030000 + i * 200, hAcc: 2),
      ];
      final v = verifyLapGps(_trip(points: pts), _lap());
      expect(v.verified, isFalse);
      expect(v.failures.any((f) => f.contains('更新率')), isTrue);
    });

    test('精度超限不通过', () {
      final pts = [
        for (var i = 0; i < 200; i++)
          _p(t: 1030000 + i * 100, hAcc: 12),
      ];
      final v = verifyLapGps(_trip(points: pts), _lap());
      expect(v.verified, isFalse);
      expect(v.failures.any((f) => f.contains('精度')), isTrue);
    });

    test('停留不计圈无效', () {
      final pts = [
        for (var i = 0; i < 200; i++)
          _p(t: 1030000 + i * 100, hAcc: 2),
      ];
      final lap = Lap(
        number: 1,
        startMs: 1030000,
        endMs: 1120000,
        durationMs: 90000,
        pausedMs: 0,
        dwellNotCounted: true,
        sectorsMs: const [30000, 30000, 30000],
      );
      expect(verifyLapGps(_trip(points: pts), lap).verified, isFalse);
    });
  });

  group('圈速教练', () {
    test('没有参照圈时只给数据不足说明', () {
      final r = buildLapCoach(
        report: null,
        selected: _lap(),
        reference: null,
        laps: [_lap()],
        obdSamples: const [],
      );
      expect(r.advices, isEmpty);
      expect(r.limitations, isNotEmpty);
    });

    test('同圈不产出建议', () {
      final r = buildLapCoach(
        report: null,
        selected: _lap(),
        reference: _lap(),
        laps: [_lap()],
        obdSamples: const [],
      );
      expect(r.advices, isEmpty);
    });

    test('分段落后 ≥250ms 时给出分段建议', () {
      final sel = _lap(n: 1, sec: const [31000, 30000, 30000]);
      final ref = _lap(n: 2, sec: const [30000, 30000, 30000]);
      final r = buildLapCoach(
        report: null,
        selected: sel,
        reference: ref,
        laps: [sel, ref],
        obdSamples: const [],
      );
      expect(
        r.advices.any((a) => a.kind == CoachKind.sectorLoss),
        isTrue,
      );
      expect(r.advices.first.sectorIndex, 1);
    });

    test('圈速几乎一致但无失分点 → lapPace 结论', () {
      final sel = _lap(n: 1, dur: 90000);
      final ref = _lap(n: 2, dur: 90100);
      final r = buildLapCoach(
        report: null,
        selected: sel,
        reference: ref,
        laps: [sel, ref],
        obdSamples: const [],
      );
      expect(r.advices.any((a) => a.kind == CoachKind.lapPace), isTrue);
      expect(r.advices.length, lessThanOrEqualTo(5));
    });
  });

  group('分段证据闭环', () {
    test('来源为空拒收', () {
      expect(
        sectorSubmitRejection(
          boundaries: const [0.4, 0.7],
          sourceRef: '  ',
        ),
        isNotNull,
      );
      expect(
        sectorSubmitRejection(
          boundaries: const [0.7, 0.4],
          sourceRef: '官网',
        ),
        isNotNull,
      );
      expect(
        sectorSubmitRejection(
          boundaries: const [0.4, 0.7],
          sourceRef: '官网',
        ),
        isNull,
      );
    });

    test('已采纳的官方来源覆盖内置估算分段', () {
      final evidence = [
        SectorEvidence(
          id: 'e1',
          trackId: 'shanghai',
          kind: SectorEvidenceKind.officialSource,
          boundaries: const [0.5, 0.8],
          sourceRef: '上海国际赛车场官网分段说明',
          submittedAtMs: 1,
          status: SectorEvidenceStatus.approved,
          reviewNote: '已核对官网原文',
        ),
      ];
      final d = resolveSectorData('shanghai', evidence);
      expect(d.source, TrackSectorSource.official);
      expect(d.boundaries, [0.5, 0.8]);
      expect(d.note, contains('官网分段说明'));
    });

    test('待审核证据不覆盖，保留原估算标注', () {
      final evidence = [
        SectorEvidence(
          id: 'e2',
          trackId: 'shanghai',
          kind: SectorEvidenceKind.measured,
          boundaries: const [0.5, 0.8],
          sourceRef: '我的实测',
          submittedAtMs: 1,
        ),
      ];
      final d = resolveSectorData('shanghai', evidence);
      expect(d.source, TrackSectorSource.estimated);
      expect(d.boundaries, [0.512, 0.836]);
    });
  });

  group('赛道日节次与汇总', () {
    test('同日同赛道节次递增，跨日归 1', () {
      final day = DateTime(2026, 5, 1, 9);
      final metas = [
        TripMeta(
          'a',
          TripMode.car,
          day.millisecondsSinceEpoch,
          day.millisecondsSinceEpoch + 600000,
          1000,
          0,
          false,
          isTrackMode: true,
          trackId: 'shanghai',
          sessionNo: 1,
        ),
        TripMeta(
          'b',
          TripMode.car,
          day.millisecondsSinceEpoch + 3600000,
          day.millisecondsSinceEpoch + 4200000,
          1000,
          0,
          false,
          isTrackMode: true,
          trackId: 'shanghai',
          sessionNo: 2,
        ),
      ];
      expect(
        nextSessionNo(metas, 'shanghai', day.millisecondsSinceEpoch + 7200000),
        3,
      );
      expect(
        nextSessionNo(
          metas,
          'shanghai',
          DateTime(2026, 5, 2, 9).millisecondsSinceEpoch,
        ),
        1,
      );
      expect(
        nextSessionNo(metas, 'zhuhai', day.millisecondsSinceEpoch),
        1,
      );
    });

    test('汇总：当日最佳圈取各节最小，有效圈只算计入圈', () {
      final day = DateTime(2026, 5, 1, 9).millisecondsSinceEpoch;
      final s1 = TripMeta(
        'a',
        TripMode.car,
        day,
        day + 600000,
        1000,
        0,
        false,
        isTrackMode: true,
        trackId: 'shanghai',
        sessionNo: 1,
      );
      final s2 = TripMeta(
        'b',
        TripMode.car,
        day + 3600000,
        day + 4200000,
        1000,
        0,
        false,
        isTrackMode: true,
        trackId: 'shanghai',
        sessionNo: 2,
      );
      final summary = summarizeTrackDay(
        trackId: 'shanghai',
        trackName: '上海',
        dayMs: day,
        entries: [
          TrackDayEntry(meta: s1, laps: [_lap(n: 1, dur: 92000)]),
          TrackDayEntry(meta: s2, laps: [_lap(n: 1, dur: 90000)]),
        ],
      );
      expect(summary.entries.length, 2);
      expect(summary.bestLapMs, 90000);
      expect(summary.totalLaps, 2);
      expect(summary.countedLaps, 2);
    });
  });

  group('赛道包分享码', () {
    test('分享码往返一致；篡改后解码失败', () {
      final pkg = TrackPackage(
        id: 'user_1',
        nameCn: '我的赛道',
        nameEn: '',
        region: '上海',
        version: 1,
        source: TrackPackageSource.user,
        verification: TrackPackageVerification.pending,
        centerline: const [
          GeoPoint(31.0, 121.0),
          GeoPoint(31.001, 121.001),
          GeoPoint(31.002, 121.0),
        ],
        start: const GeoPoint(31.0, 121.0),
        isUserTrack: true,
      );
      final code = encodeTrackShareCode(pkg);
      expect(code.startsWith(kTrackShareCodePrefix), isTrue);
      final back = decodeTrackShareCode(code);
      expect(back, isNotNull);
      expect(back!.id, 'user_1');
      expect(back.centerline.length, 3);

      final tampered = code.substring(0, code.length - 1) +
          (code.endsWith('0') ? '1' : '0');
      expect(decodeTrackShareCode(tampered), isNull);
      expect(decodeTrackShareCode('garbage'), isNull);
    });

    test('导入 JSON：单包与 packages 数组都能解析', () {
      final pkg = TrackPackage(
        id: 'x1',
        nameCn: '测试',
        nameEn: '',
        region: '',
        version: 1,
        source: TrackPackageSource.measured,
        verification: TrackPackageVerification.verified,
        centerline: const [GeoPoint(31.0, 121.0), GeoPoint(31.001, 121.001)],
        start: const GeoPoint(31.0, 121.0),
      );
      expect(parseImportedPackages('{"id":"bad"}'), isEmpty);
      expect(
        parseImportedPackages(
          '{"packages":[${_jsonOf(pkg)}]}',
        ).single.id,
        'x1',
      );
    });
  });
}

String _jsonOf(TrackPackage p) => jsonEncode(p.toJson());
