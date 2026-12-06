import 'dart:math' as math;

import 'package:drive_track/recorder.dart';
import 'package:flutter_test/flutter_test.dart';

Recorder _recordingRecorder(int Function() now) {
  final rec = Recorder();
  rec.nowProvider = now;
  rec.state = RecState.recording;
  rec.externalGpsActive = true;
  return rec;
}

/// 模拟一帧硬件 IMU。pitch/az/ax 可独立指定，用于复现过减速带时的
/// 垂向冲击 + 俯仰猛跳 + ax 假峰值。
void _imu(
  Recorder rec, {
  required double ax,
  required double az,
  required double pitchDeg,
  double latG = 0,
  double rollDeg = 0,
}) {
  rec.onHardwareImu(
    latG: latG,
    rollDeg: rollDeg,
    pitchDeg: pitchDeg,
    ax: ax,
    ay: 0,
    az: az,
  );
}

void main() {
  group('过减速带纵向 G 假峰值抑制（TEST79）', () {
    test('垂向冲击 + 俯仰猛跳 + ax 假峰：最大加速 G 与落盘点不被污染', () {
      var now = 1700000000000;
      final rec = _recordingRecorder(() => now);

      // 先平稳行驶若干帧，建立基线（0.05g，pitch=0，az≈1）。
      for (int i = 0; i < 10; i++) {
        _imu(rec, ax: 0.05, az: 1.0, pitchDeg: 0);
        now += 20;
      }
      expect(rec.tripMaxAccelG, closeTo(0.05, 1e-6));

      // 过减速带：az 冲到 1.6、俯仰猛跳到 14°、ax 出现 0.55g 假峰。
      // 三者同时发生，正是固件 pitch 未低通导致的典型假加速形态。
      for (int i = 0; i < 8; i++) {
        _imu(rec, ax: 0.55, az: 1.6, pitchDeg: 14);
        now += 20;
      }
      // 颠簸尖峰不得进入最大加速 G（阈值放宽到 0.2，必须远小于 0.55）。
      expect(rec.tripMaxAccelG, lessThan(0.20),
          reason: '过减速带的 0.55g 假峰不应计入最大加速 G');

      // GPS 落盘点同样不能带假峰值。
      rec.onExternalFix(31.0, 121.0, 12.0, 90, now);
      expect(rec.points.last.longG, lessThan(0.20),
          reason: '落盘轨迹点的纵向 G 不应被颠簸尖峰污染');

      // 峰值保持（实时 G 表）也不应被拉飞。
      expect(rec.peakHoldLong.abs(), lessThan(0.20));
    });

    test('垂直冲击过后 250ms，真实加速恢复写入', () {
      var now = 1700000000000;
      final rec = _recordingRecorder(() => now);

      _imu(rec, ax: 0.05, az: 1.0, pitchDeg: 0);
      now += 20;
      // 一次减速带冲击。
      _imu(rec, ax: 0.55, az: 1.6, pitchDeg: 14);
      now += 20;

      // 平静下来，但仍在 250ms 抑制窗口内。
      for (int i = 0; i < 5; i++) {
        _imu(rec, ax: 0.02, az: 1.0, pitchDeg: 0);
        now += 20;
      }
      final duringHold = rec.tripMaxAccelG;
      expect(duringHold, lessThan(0.20));

      // 超过 250ms 抑制窗口后，真实 0.42g 加速必须被正常记录。
      now += 300;
      for (int i = 0; i < 12; i++) {
        _imu(rec, ax: 0.42, az: 1.0, pitchDeg: 0);
        now += 20;
      }
      expect(rec.tripMaxAccelG, greaterThan(0.35),
          reason: '抑制窗口结束后真实加速应恢复记录');
    });

    test('上坡静止的重力补偿不被破坏', () {
      var now = 1700000000000;
      final rec = _recordingRecorder(() => now);
      _imu(
        rec,
        ax: -math.sin(10 * math.pi / 180),
        az: math.cos(10 * math.pi / 180),
        pitchDeg: 10,
      );
      expect(rec.curLongG, closeTo(0, 1e-6));
    });

    test('纯俯仰跳变但无垂向冲击：不误判为颠簸（坡度变化场景）', () {
      var now = 1700000000000;
      final rec = _recordingRecorder(() => now);
      _imu(rec, ax: 0.10, az: 1.0, pitchDeg: 0);
      now += 20;
      // 只变 pitch、az 仍≈1（缓坡），且 ax 同步是重力投影：应正常补偿。
      final p = 8 * math.pi / 180;
      _imu(rec, ax: 0.10 - math.sin(p), az: math.cos(p), pitchDeg: 8);
      expect(rec.curLongG, closeTo(0.10, 0.02));
    });
  });
}
