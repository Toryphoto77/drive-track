import 'dart:math' as math;

import 'package:drive_track/auto_start_monitor.dart';
import 'package:drive_track/commute_report.dart';
import 'package:drive_track/location_rate.dart';
import 'package:drive_track/maintenance.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/power_usage.dart';
import 'package:drive_track/road_network_cache.dart';
import 'package:drive_track/speed_limit_advisor.dart';
import 'package:drive_track/trip_metrics.dart';
import 'package:drive_track/video_alignment.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint tp({
  required int timeMs,
  double lat = 30,
  double lon = 120,
  double speed = 0,
  double hAcc = 5,
  bool estimated = false,
  bool altValid = true,
}) => TrackPoint(
  timeMs: timeMs,
  lat: lat,
  lon: lon,
  alt: 10,
  speed: speed,
  bearing: 0,
  hAcc: hAcc,
  vAcc: 5,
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
  estimated: estimated,
  altValid: altValid,
);

Trip tripWith(List<TrackPoint> points) => Trip(
  id: 't',
  mode: TripMode.car,
  startMs: points.first.timeMs,
  endMs: points.last.timeMs,
  points: points,
  events: const [],
  score: 80,
  subScores: const {'平顺': 70, '过弯': 95},
  scoreReasons: const ['急刹次数偏多'],
);

void main() {
  group('自动开始提示', () {
    test('持续行驶 45 秒才提示，且只提示一次', () {
      final m = AutoStartMonitor();
      var fired = 0;
      for (var t = 0; t <= 60000; t += 1000) {
        if (m.tick(speedKmh: 30, nowMs: t)) fired++;
      }
      expect(fired, 1);
      expect(m.hinted, isTrue);
    });

    test('中途停车超过宽限会重新计时', () {
      final m = AutoStartMonitor();
      expect(m.tick(speedKmh: 30, nowMs: 0), isFalse);
      expect(m.tick(speedKmh: 0, nowMs: 20000), isFalse);
      expect(m.tick(speedKmh: 30, nowMs: 21000), isFalse);
      expect(m.tick(speedKmh: 30, nowMs: 65000), isFalse);
      expect(m.tick(speedKmh: 30, nowMs: 66000), isTrue);
    });

    test('低速不会累计', () {
      final m = AutoStartMonitor();
      for (var t = 0; t <= 60000; t += 1000) {
        expect(m.tick(speedKmh: 5, nowMs: t), isFalse);
      }
    });
  });

  group('限速解析与回退', () {
    test('解析常见 maxspeed 写法', () {
      expect(parseMaxspeedKmh('50'), 50);
      expect(parseMaxspeedKmh('50 km/h'), 50);
      expect(parseMaxspeedKmh('30 mph'), closeTo(48.28, 0.01));
      expect(parseMaxspeedKmh('walk'), 5);
      expect(parseMaxspeedKmh('none'), isNull);
      expect(parseMaxspeedKmh(''), isNull);
    });

    test('路段限速优先，过期回退用户阈值', () {
      final a = SpeedLimitAdvisor(userLimitKmh: 120, segmentTtlMs: 1000);
      expect(a.effectiveLimitKmh(nowMs: 0), 120);
      a.updateSegment(60, nowMs: 100);
      expect(a.effectiveLimitKmh(nowMs: 500), 60);
      expect(a.segmentActive(nowMs: 500), isTrue);
      expect(a.effectiveLimitKmh(nowMs: 2000), 120);
      expect(a.segmentActive(nowMs: 2000), isFalse);
    });
  });

  group('平均速度口径', () {
    test('行驶均速只累计移动时间，总均速含停车', () {
      final points = <TrackPoint>[];
      var t = 0;
      for (var i = 0; i < 5; i++) {
        points.add(tp(timeMs: t, speed: 0));
        t += 1000;
      }
      for (var i = 0; i < 6; i++) {
        points.add(tp(timeMs: t, lat: 30 + i * 0.0001, speed: 10));
        t += 1000;
      }
      final trip = tripWith(points);
      expect(trip.movingDurationMs, 6000);
      expect(trip.movingAverageSpeedKmh, isNotNull);
      expect(trip.overallAverageSpeedKmh, isNotNull);
      expect(
        trip.movingAverageSpeedKmh! > trip.overallAverageSpeedKmh!,
        isTrue,
      );
    });

    test('95 分位速度与标准差可用', () {
      final points = [for (var i = 0; i < 20; i++) tp(timeMs: i, speed: i * 1.0)];
      expect(percentileSpeedKmh(points), closeTo(64.8, 0.5));
      expect(speedStdDevKmh(points), greaterThan(0));
    });
  });

  group('数据质量', () {
    test('推算段与低精度会产生提示', () {
      final points = [
        tp(timeMs: 0),
        tp(timeMs: 1000, estimated: true, hAcc: 999),
        tp(timeMs: 2000, estimated: true, hAcc: 999),
        tp(timeMs: 3000, hAcc: 90, altValid: false),
        tp(timeMs: 20000, hAcc: 90),
      ];
      final report = assessTripQuality(tripWith(points));
      expect(report.estimatedPoints, 2);
      expect(report.notes, isNotEmpty);
      expect(report.level, isNot(TripQualityLevel.good));
    });

    test('首尾截断 500 米', () {
      final points = [
        for (var i = 0; i <= 20; i++)
          tp(timeMs: i, lat: 30 + i * 0.001, speed: 10),
      ];
      final trimmed = trimEndsByDistance(points, 500);
      expect(trimmed.length, lessThan(points.length));
      expect(trimmed.length, greaterThan(2));
    });
  });

  group('通勤周报', () {
    test('识别家/公司、统计本周与环比', () {
      // 2026-12-02 周三 10:00，本周一为 11-30。
      final now = DateTime(2026, 12, 2, 10).millisecondsSinceEpoch;
      CommuteTrip mk(
        DateTime start,
        int kind, {
        int durMin = 30,
      }) {
        final end = start.add(Duration(minutes: durMin));
        const home = (39.9, 116.4);
        const work = (39.95, 116.45);
        final from = kind == 0 ? home : work;
        final to = kind == 0 ? work : home;
        return CommuteTrip(
          id: '${start.millisecondsSinceEpoch}-$kind',
          startMs: start.millisecondsSinceEpoch,
          endMs: end.millisecondsSinceEpoch,
          startLat: from.$1,
          startLon: from.$2,
          endLat: to.$1,
          endLon: to.$2,
          distanceM: 8000,
        );
      }

      final trips = [
        mk(DateTime(2026, 11, 23, 8), 0), // 上周一 去公司
        mk(DateTime(2026, 11, 23, 18), 1), // 上周一 回家
        mk(DateTime(2026, 11, 30, 8), 0),
        mk(DateTime(2026, 11, 30, 18), 1),
        mk(DateTime(2026, 12, 1, 8, 20), 0, durMin: 40),
      ];
      final r = analyzeCommute(trips, nowMs: now);
      expect(r.available, isTrue, reason: r.reason);
      expect(r.home, isNotNull);
      expect(r.work, isNotNull);
      expect(r.thisWeek.trips, 3);
      expect(r.lastWeek.trips, 2);
      expect(r.tripsWow, 1);
      expect(r.thisWeek.avgDurationMs, closeTo(33 * 60000, 60000));
    });

    test('数据不足时明确不可用，不编数字', () {
      final r = analyzeCommute(const [], nowMs: DateTime(2026, 12, 2).millisecondsSinceEpoch);
      expect(r.available, isFalse);
      expect(r.reason, isNotEmpty);
    });
  });

  group('维护与能耗', () {
    test('保养/轮胎/年检到期与临近', () {
      final report = evaluateMaintenance(
        kmSinceService: 9500,
        kmSinceTires: 45000,
        lastInspection: DateTime(2025, 1, 1),
        now: DateTime(2026, 12, 2),
      );
      final service = report.statuses.firstWhere(
        (s) => s.item == MaintenanceItem.service,
      );
      expect(service.warn, isTrue);
      expect(service.due, isFalse);
      expect(report.due.map((e) => e.item), contains(MaintenanceItem.tires));
      expect(
        report.due.map((e) => e.item),
        contains(MaintenanceItem.inspection),
      );
    });

    test('OBD 燃油率积分优先于用户设定', () {
      final samples = [
        for (var i = 0; i < 20; i++)
          {'t': i * 1000, 'fuelLh': 6.0},
      ];
      final summary = computeEnergySummary(
        distanceKm: 10,
        userLPer100Km: 9,
        obdSamples: samples,
      );
      expect(summary.fuelBasis, EnergyBasis.obdMeasured);
      expect(summary.lPer100Km, closeTo(0.3, 0.05));
    });
  });

  group('路网缓存与功耗', () {
    test('区域缓存命中不重复请求，节流生效', () async {
      var now = 0;
      var calls = 0;
      final cache = RoadNetworkCache<int>(
        nowProvider: () => now,
        ttlMs: 10000,
        minIntervalMs: 1000,
      );
      Future<List<int>?> fetcher(double lat, double lon) async {
        calls++;
        return [1, 2, 3];
      }

      await cache.fetch(30, 120, fetcher);
      expect(calls, 1);
      await cache.fetch(30, 120, fetcher);
      expect(calls, 1);
      now = 20000;
      await cache.fetch(30.0001, 120, fetcher);
      expect(calls, 2);
      expect(cache.current, isNotEmpty);
    });

    test('停车降频与手动档位保护', () {
      resetManualLocationRate();
      expect(
        effectiveLocationHz(requestedHz: 25, parked: true, nowMs: 1000),
        1,
      );
      noteManualLocationRate(1000);
      expect(
        effectiveLocationHz(requestedHz: 25, parked: true, nowMs: 2000),
        25,
      );
      expect(
        effectiveLocationHz(
          requestedHz: 25,
          parked: true,
          nowMs: 1000 + kManualRateHoldMs + 1,
        ),
        1,
      );
      expect(
        effectiveLocationHz(requestedHz: 25, parked: false, nowMs: 999999),
        25,
      );
    });

    test('耗电估算随档位与屏幕变化', () {
      final a = estimateRecordingPower(
        hz: 1,
        screenOn: false,
        externalGps: false,
        batteryPercent: 50,
      );
      final b = estimateRecordingPower(
        hz: 25,
        screenOn: true,
        externalGps: false,
        batteryPercent: 50,
      );
      expect(b.percentPerHour, greaterThan(a.percentPerHour));
      expect(a.remainingMinutes, isNotNull);
      expect(a.label, contains('%'));
    });

    test('定位档位选项包含 10/20/25Hz', () {
      expect(LocationRateController.options, containsAll([10, 20, 25]));
    });
  });

  group('视频互相关对齐', () {
    test('恢复已知偏移并给出置信度', () {
      final gps = <double>[
        for (var i = 0; i < 120; i++) (i * 37 % 53).toDouble(),
      ];
      const shift = 6;
      final motion = <double>[
        for (var i = 0; i < 100; i++)
          gps[(i + shift).clamp(0, gps.length - 1)],
      ];
      final r = alignVideoToGps(
        gpsSpeeds: gps,
        videoMotion: motion,
        sampleIntervalMs: 500,
        maxLagSamples: 20,
      );
      expect(r, isNotNull);
      // 亚采样插值后允许半个采样间隔内的修正（抛物线顶点不必落在整网格）。
      expect(r!.lagMs, closeTo(shift * 500, 500 / 2));
      expect(r.confidence, greaterThan(0));
    });

    test('样本不足返回 null', () {
      expect(
        alignVideoToGps(gpsSpeeds: const [1, 2], videoMotion: const [1, 2]),
        isNull,
      );
    });

    test('亚采样插值把非整数偏移恢复到采样间隔的 1/5 内', () {
      // 连续信号按不同相位采样：GPS 取 f(i)，视频取 f(i+3.4)。
      // 真实 lag=3.4 采样，整网格只能取 3 或 4（误差 200-300ms），
      // 抛物线插值应把误差压到 500/5=100ms 以内。
      double f(double t) =>
          math.sin(t * 0.2) + 0.5 * math.cos(t * 0.5 + 0.3);
      const sampleIntervalMs = 500;
      const trueLagSamples = 3.4;
      final gps = <double>[for (var i = 0; i < 160; i++) f(i.toDouble())];
      final motion = <double>[
        for (var i = 0; i < 140; i++) f(i + trueLagSamples),
      ];
      final r = alignVideoToGps(
        gpsSpeeds: gps,
        videoMotion: motion,
        sampleIntervalMs: sampleIntervalMs,
        maxLagSamples: 20,
      );
      expect(r, isNotNull);
      expect((r!.lagMs - trueLagSamples * sampleIntervalMs).abs(),
          lessThan(sampleIntervalMs / 5));
    });
  });
}
