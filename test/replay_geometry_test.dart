import 'package:drive_track/models.dart';
import 'package:drive_track/replay_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _p(
  double lat,
  double lon,
  int t, {
  double speed = 20,
  double alt = 0,
  bool altValid = true,
  double roll = 0,
}) => TrackPoint(
  timeMs: t,
  lat: lat,
  lon: lon,
  alt: alt,
  speed: speed,
  bearing: 0,
  hAcc: 3,
  vAcc: 5,
  speedAcc: 0.5,
  provider: 'gps',
  longG: 0,
  latG: 0,
  vertG: 0,
  pitch: 0,
  roll: roll,
  heading: 0,
  pressureHpa: 1013,
  calibrated: false,
  altValid: altValid,
);

void main() {
  group('buildReplaySamples', () {
    test('空轨迹与单点不插值', () {
      expect(buildReplaySamples(const []), isEmpty);
      final one = buildReplaySamples([_p(30, 120, 0)]);
      expect(one.length, 1);
      expect(one.first.lat, 30);
    });

    test('两点直接返回原始两点', () {
      final out = buildReplaySamples([
        _p(30, 120, 0),
        _p(30.001, 120, 1000),
      ]);
      expect(out.length, 2);
      expect(out.first.lat, 30);
      expect(out.last.lat, 30.001);
    });

    test('直线等距重采样：点数增加且首尾与原始一致', () {
      // 约 220m 直线，8m 间距 → 约 28 段。
      final pts = [
        for (var i = 0; i < 11; i++) _p(30 + i * 0.0002, 120, i * 1000),
      ];
      final out = buildReplaySamples(pts, maxSpacingM: 8);
      expect(out.length, greaterThan(pts.length));
      expect(out.first.lat, closeTo(pts.first.lat, 1e-9));
      expect(out.last.lat, closeTo(pts.last.lat, 1e-9));
      expect(out.first.timeMs, pts.first.timeMs);
      expect(out.last.timeMs, pts.last.timeMs);
      // 直线上不应出现横向漂移。
      for (final s in out) {
        expect(s.lon, closeTo(120, 1e-7));
      }
    });

    test('GPS 抖动被平滑：横向偏差明显减小', () {
      // 直线上交替 ±4m 的横向噪声。
      final pts = [
        for (var i = 0; i < 15; i++)
          _p(
            30 + i * 0.0002,
            120 + (i.isEven ? 0.000038 : -0.000038),
            i * 1000,
          ),
      ];
      double maxNoise(List<ReplaySample> s) {
        var m = 0.0;
        for (final p in s) {
          final d = (p.lon - 120).abs() * 111320 * 0.866;
          if (d > m) m = d;
        }
        return m;
      }

      final out = buildReplaySamples(pts, maxSpacingM: 8);
      // 端点保持原始值（有意为之，避免起点漂移），且靠近端点的首尾
      // 一两段会受端点控制点影响，故只检查中段。
      final mid = out.sublist(out.length ~/ 5, out.length * 4 ~/ 5);
      expect(maxNoise(mid), lessThan(maxNoise([
        for (final p in pts)
          ReplaySample(
            lat: p.lat,
            lon: p.lon,
            eleM: 0,
            speedKmh: 0,
            timeMs: p.timeMs,
          ),
      ])));
      // 平滑后中段不应残留 > 1m 的横向偏移。
      expect(maxNoise(mid), lessThan(1.0));
    });

    test('海拔缺失点按前后有效值插值，全缺则为 0', () {
      final pts = [
        _p(30, 120, 0, alt: 100),
        _p(30, 120.0002, 1000, altValid: false),
        _p(30, 120.0004, 2000, alt: 200),
      ];
      final out = buildReplaySamples(pts, maxSpacingM: 8);
      expect(out.first.eleM, closeTo(100, 1e-6));
      expect(out.last.eleM, closeTo(200, 1e-6));
      // 中间样本应在 100..200 之间单调过渡。
      for (final s in out) {
        expect(s.eleM, greaterThanOrEqualTo(100 - 1e-6));
        expect(s.eleM, lessThanOrEqualTo(200 + 1e-6));
      }

      final flat = buildReplaySamples([
        _p(30, 120, 0, altValid: false),
        _p(30, 120.0002, 1000, altValid: false),
        _p(30, 120.0004, 2000, altValid: false),
      ]);
      expect(flat.every((s) => s.eleM == 0), isTrue);
    });

    test('速度按段插值，不出现负值', () {
      final pts = [
        _p(30, 120, 0, speed: 0),
        _p(30, 120.0002, 1000, speed: 30),
        _p(30, 120.0004, 2000, speed: 10),
      ];
      final out = buildReplaySamples(pts, maxSpacingM: 8);
      expect(out.any((s) => s.speedKmh < 0), isFalse);
      expect(out.last.speedKmh, closeTo(36, 0.5));
    });
  });

  group('replaySampleIndexAt', () {
    final samples = [
      for (var i = 0; i <= 10; i++)
        ReplaySample(
          lat: 30,
          lon: 120,
          eleM: 0,
          speedKmh: 0,
          timeMs: i * 1000,
        ),
    ];

    test('边界钳制', () {
      expect(replaySampleIndexAt(samples, -500), 0);
      expect(replaySampleIndexAt(samples, 0), 0);
      expect(replaySampleIndexAt(samples, 999999), 10);
    });

    test('二分取最后一个 ≤ 目标时间', () {
      expect(replaySampleIndexAt(samples, 4500), 4);
      expect(replaySampleIndexAt(samples, 5000), 5);
    });
  });

  group('replayAngleDelta', () {
    test('跨 ±π 走最短差', () {
      expect(replayAngleDelta(3.0, -3.0), closeTo(0.283, 0.01));
      expect(replayAngleDelta(0, 1), closeTo(1, 1e-9));
      expect(replayAngleDelta(1, 0), closeTo(-1, 1e-9));
    });
  });

  group('压弯角姿态传播（车模过弯）', () {
    test('TrackPoint.roll 传到 ReplaySample.rollDeg', () {
      final out = buildReplaySamples([
        _p(30, 120, 0, roll: 0),
        _p(30.001, 120.001, 1000, roll: 30),
        _p(30.002, 120.002, 2000, roll: -20),
      ]);
      // 首尾保持原始姿态，中间为重采样插值出的连续值。
      expect(out.first.rollDeg, closeTo(0, 1e-6));
      expect(out.last.rollDeg, closeTo(-20, 1e-6));
      // 全程姿态都在原始范围内，不出现 NaN / 越界飞转。
      for (final s in out) {
        expect(s.rollDeg.isFinite, isTrue);
        expect(s.rollDeg, inInclusiveRange(-30, 30));
      }
    });

    test('缺省 roll 的旧行程姿态为 0（向后兼容）', () {
      final out = buildReplaySamples([
        _p(30, 120, 0),
        _p(30.001, 120.001, 1000),
        _p(30.002, 120.002, 2000),
      ]);
      for (final s in out) {
        expect(s.rollDeg, closeTo(0, 1e-6));
      }
    });
  });
}
