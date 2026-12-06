import 'package:flutter_test/flutter_test.dart';

import 'package:drive_track/models.dart';
import 'package:drive_track/pedal_trace.dart';

TrackPoint _p(
  int tMs,
  double speed, {
  double lat = 30.0,
  double lon = 120.0,
  bool estimated = false,
}) =>
    TrackPoint(
      timeMs: tMs,
      lat: lat,
      lon: lon,
      alt: 0,
      speed: speed,
      bearing: 0,
      hAcc: 5,
      vAcc: 5,
      speedAcc: 0.1,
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
    );

void main() {
  group('computePedalTrace', () {
    test('匀速不产生刹车点 / 开油点', () {
      final pts = [
        for (var i = 0; i < 10; i++) _p(i * 1000, 30),
      ];
      final trace = computePedalTrace(pts);
      expect(trace.hasData, isTrue);
      expect(trace.samples.length, 10);
      expect(trace.brakePoints, isEmpty);
      expect(trace.throttlePoints, isEmpty);
      expect(trace.samples.every((s) => s.brake < 0.01), isTrue);
      expect(trace.samples.every((s) => s.throttle < 0.01), isTrue);
    });

    test('持续减速产生刹车曲线和刹车点', () {
      // 30 → 10 m/s，每秒降 5 m/s²（约 0.5g）。
      final pts = [
        for (var i = 0; i < 6; i++) _p(i * 1000, 30 - i * 5.0),
      ];
      final trace = computePedalTrace(pts);
      expect(trace.brakePoints, isNotEmpty);
      expect(trace.throttlePoints, isEmpty);
      expect(
        trace.samples.map((s) => s.brake).reduce((a, b) => a > b ? a : b),
        greaterThan(0.4),
      );
      expect(trace.brakePoints.first.timeMs, lessThanOrEqualTo(2000));
    });

    test('持续加速产生开油曲线和开油点', () {
      final pts = [
        for (var i = 0; i < 6; i++) _p(i * 1000, 10 + i * 4.0),
      ];
      final trace = computePedalTrace(pts);
      expect(trace.throttlePoints, isNotEmpty);
      expect(trace.brakePoints, isEmpty);
      expect(
        trace.samples.map((s) => s.throttle).reduce((a, b) => a > b ? a : b),
        greaterThan(0.4),
      );
    });

    test('先刹车再开油：两个起点都能识别', () {
      final speeds = <double>[
        40, 40, 34, 26, 20, 20, 20, 24, 30, 34, 36, 36,
      ];
      final pts = [
        for (var i = 0; i < speeds.length; i++) _p(i * 1000, speeds[i]),
      ];
      final trace = computePedalTrace(pts);
      expect(trace.brakePoints, isNotEmpty);
      expect(trace.throttlePoints, isNotEmpty);
      expect(
        trace.brakePoints.first.distanceM,
        lessThanOrEqualTo(trace.throttlePoints.last.distanceM),
      );
    });

    test('25Hz（硬件 GNSS）减速：不重复刷刹车点，并抽稀绘图点', () {
      // 4 秒、40ms 一条；速度每秒降 5 m/s²。
      final pts = [
        for (var i = 0; i <= 100; i++)
          _p(i * 40, 30 - (i * 40 / 1000.0) * 5.0),
      ];
      final trace = computePedalTrace(pts);
      expect(trace.samples.length, 101);
      expect(trace.brakePoints.length, 1,
          reason: '1.5 秒最小间隔内不得重复记点');
      expect(
        trace.samples.map((s) => s.brake).reduce((a, b) => a > b ? a : b),
        greaterThan(0.4),
      );
      expect(trace.drawSamples.length, greaterThan(2));
    });

    test('25Hz 长行程：绘图点抽稀到上限以内', () {
      final pts = [
        for (var i = 0; i < 3000; i++) _p(i * 40, 20),
      ];
      final trace = computePedalTrace(pts);
      expect(trace.samples.length, 3000);
      expect(trace.drawSamples.length, lessThanOrEqualTo(kPedalChartMaxPoints));
      expect(trace.drawSamples.length, greaterThan(100));
    });

    test('推算点（estimated）不参与估算', () {
      final pts = <TrackPoint>[
        _p(0, 20),
        _p(1000, 20),
        _p(2000, 45, estimated: true),
        _p(3000, 20),
        _p(4000, 20),
      ];
      final trace = computePedalTrace(pts);
      expect(trace.samples.length, 4);
      expect(trace.throttlePoints, isEmpty);
      expect(trace.brakePoints, isEmpty);
    });

    test('点数不足返回空结果，不画假曲线', () {
      expect(computePedalTrace(const []).hasData, isFalse);
      expect(
        computePedalTrace([_p(0, 10), _p(1000, 12)]).hasData,
        isFalse,
      );
    });

    test('累计距离单调递增', () {
      final pts = [
        for (var i = 0; i < 5; i++)
          _p(i * 1000, 20, lat: 30 + i * 0.0001, lon: 120),
      ];
      final trace = computePedalTrace(pts);
      expect(trace.totalDistanceM, greaterThan(0));
      for (var i = 1; i < trace.samples.length; i++) {
        expect(
          trace.samples[i].distanceM,
          greaterThanOrEqualTo(trace.samples[i - 1].distanceM),
        );
      }
    });
  });

  group('格式化', () {
    test('百分比与距离文本', () {
      expect(pedalPercent(0.456), '46%');
      expect(pedalPercent(1.4), '100%');
      expect(pedalAxisDistance(850), '850m');
      expect(pedalAxisDistance(2540), '2.54km');
    });
  });
}
