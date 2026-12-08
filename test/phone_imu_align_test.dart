import 'dart:math' as math;

import 'package:drive_track/models.dart';
import 'package:drive_track/phone_imu_align.dart';
import 'package:flutter_test/flutter_test.dart';

/// 连续加速度函数（m/s²）：非周期伪随机起伏，避免互相关锁到周期次峰。
/// 用平滑插值的确定性噪声，模拟刹车/冲击这种一次性事件。
double _accel(double t) {
  final grid = t / 0.28;
  final i = grid.floor();
  final f = grid - i;
  // 确定性伪随机（整数哈希），相邻格点平滑插值成连续信号。
  double h(int k) {
    final x = math.sin(k * 127.1 + 311.7) * 43758.5453;
    return (x - x.floor()) * 2 - 1;
  }

  final a = h(i);
  final b = h(i + 1);
  final s = f * f * (3 - 2 * f);
  return 4.0 * (a + (b - a) * s);
}

/// 把连续加速度函数离散成“矢量变化”样本：用 x 分量承载信号，
/// y/z 固定（模拟恒定重力方向），这样 |Δa|/dt 就等于 |Δax|/dt。
List<PhoneImuSample> _phoneSamples({
  required int startMs,
  required int endMs,
  required int stepMs,
  required int shiftMs,
}) {
  final out = <PhoneImuSample>[];
  for (var t = startMs; t <= endMs; t += stepMs) {
    // phone 时钟比设备时钟慢 shiftMs：同一物理时刻，phone 样本要晚 shiftMs。
    out.add(
      PhoneImuSample(
        timeMs: t,
        ax: _accel((t - shiftMs) / 1000.0),
        ay: 0,
        az: 9.81,
      ),
    );
  }
  return out;
}

/// 设备轨迹点：G = ax/9.81，标定过，25Hz。
List<TrackPoint> _devicePoints({
  required int startMs,
  required int endMs,
  int stepMs = 40,
  bool calibrated = true,
}) {
  final out = <TrackPoint>[];
  for (var t = startMs; t <= endMs; t += stepMs) {
    out.add(
      TrackPoint(
        timeMs: t,
        lat: 31.0,
        lon: 121.0,
        alt: 0,
        speed: 20,
        bearing: 0,
        hAcc: 1,
        vAcc: 1,
        speedAcc: 0.1,
        provider: 'test',
        longG: _accel(t / 1000.0) / 9.80665,
        latG: 0,
        vertG: 0,
        pitch: 0,
        roll: 0,
        heading: 0,
        pressureHpa: 1013,
        calibrated: calibrated,
      ),
    );
  }
  return out;
}

void main() {
  group('手机 IMU ↔ 设备 IMU 对齐', () {
    test('运动强度提取：重力常矢量被差分抵消', () {
      // 纯重力 + 恒定倾角：|Δa| 应恒为 0，方差为 0。
      final samples = [
        for (var t = 0; t < 1000; t += 20)
          PhoneImuSample(timeMs: t, ax: 3.0, ay: 4.0, az: 8.0),
      ];
      final signal = phoneMotionSignal(samples);
      expect(signal.length, greaterThan(8));
      expect(signal.every((s) => s.value < 1e-9), isTrue);
    });

    test('未标定的设备点不产生对齐结果（明确降级）', () {
      final device = _devicePoints(
        startMs: 0,
        endMs: 30000,
        calibrated: false,
      );
      final phone = _phoneSamples(
        startMs: 0,
        endMs: 30000,
        stepMs: 20,
        shiftMs: 0,
      );
      final r = alignPhoneImuToDevice(
        phoneSamples: phone,
        devicePoints: device,
        sampleIntervalMs: 20,
        referenceMs: 0,
        windowMs: 20000,
      );
      expect(r, isNull);
    });

    test('样本不足时返回 null', () {
      final r = alignPhoneImuToDevice(
        phoneSamples: const [
          PhoneImuSample(timeMs: 0, ax: 1, ay: 0, az: 9.8),
          PhoneImuSample(timeMs: 20, ax: 2, ay: 0, az: 9.8),
        ],
        devicePoints: _devicePoints(startMs: 0, endMs: 1000),
        sampleIntervalMs: 20,
        referenceMs: 0,
        windowMs: 5000,
      );
      expect(r, isNull);
    });

    test('恢复已知偏移：IMU 方案误差远小于 250ms 网格', () {
      // 设备 25Hz、手机 50Hz、已知偏移 640ms（不是 250 的整数倍，
      // 正好体现网格方案的量化损失）。
      const shift = 640;
      const ref = 0;
      const window = 24000;
      final device = _devicePoints(startMs: -3000, endMs: window + 6000);
      final phone = _phoneSamples(
        startMs: -3000 + shift,
        endMs: window + 6000 + shift,
        stepMs: 20,
        shiftMs: shift,
      );

      // 手机样本时间映射到设备时钟：减掉真实偏移的粗估（这里故意给个
      // 偏差 90ms 的粗对齐），互相关负责把剩余偏移精修回来。
      const coarse = 550;
      final mapped = [
        for (final p in phone)
          PhoneImuSample(
            timeMs: p.timeMs - coarse,
            ax: p.ax,
            ay: p.ay,
            az: p.az,
          ),
      ];

      final r = alignPhoneImuToDevice(
        phoneSamples: mapped,
        devicePoints: device,
        sampleIntervalMs: 20,
        referenceMs: ref,
        windowMs: window,
        maxRefineMs: 2000,
      );
      expect(r, isNotNull);
      expect(r!.reliable, isTrue);
      // 手机时钟比设备慢 shift，减掉 coarse 后残留 (coarse - shift) = -90ms。
      // IMU 方案应恢复到 ±25ms 内，而 250ms 网格方案最坏量化误差有 ±125ms。
      expect((r.refineMs - (coarse - shift)).abs(), lessThan(25));
    });

    test('多组非整网格偏移都能稳定恢复', () {
      for (final shift in [310, 745, 1180, 1635]) {
        const coarse = 0;
        final device = _devicePoints(startMs: -3000, endMs: 30000);
        final phone = _phoneSamples(
          startMs: -3000 + shift,
          endMs: 30000 + shift,
          stepMs: 20,
          shiftMs: shift,
        );
        final r = alignPhoneImuToDevice(
          phoneSamples: phone,
          devicePoints: device,
          sampleIntervalMs: 20,
          referenceMs: 0,
          windowMs: 24000,
          maxRefineMs: 2000,
        );
        expect(r, isNotNull, reason: 'shift=$shift 应有结果');
        // coarse=0，手机残留偏移 = -shift。
        expect((r!.refineMs + shift).abs(), lessThan(40),
            reason: 'shift=$shift 恢复误差应 <40ms，实际 ${r.refineMs}');
      }
    });
  });
}
