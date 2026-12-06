import 'dart:math' as math;

import 'package:drive_track/blediy_gps.dart';
import 'package:drive_track/recorder.dart';
import 'package:drive_track/sensor_fusion.dart';
import 'package:flutter_test/flutter_test.dart';

Recorder _recordingRecorder(int Function() now) {
  final rec = Recorder();
  rec.nowProvider = now;
  rec.state = RecState.recording;
  rec.externalGpsActive = true;
  return rec;
}

void main() {
  group('BLE IMU → Recorder 集成', () {
    test(
      'BleDiyGpsFeed 收到 IMU NDJSON 后，Recorder 的 hardwareSensorsActive 变为 true',
      () {
        var now = 1700000000000;
        final rec = _recordingRecorder(() => now);
        final feed = BleDiyGpsFeed();
        feed.onImu = (sample) {
          rec.onHardwareImu(
            latG: sample.latG ?? 0,
            rollDeg: sample.rollDeg ?? 0,
            pitchDeg: sample.pitchDeg ?? 0,
            ax: sample.ax,
            ay: sample.ay,
            az: sample.az,
          );
        };

        expect(rec.hardwareSensorsActive, isFalse);
        feed.feedLine(
          '{"t":"imu","ax":0.01,"ay":0.02,"az":0.99,'
          '"gx":0.0,"gy":0.0,"gz":0.0,"roll":5.0,"pitch":-2.0,'
          '"latg":0.42,"ts":123456}',
        );

        expect(rec.hardwareSensorsActive, isTrue);
        expect(rec.curLatG, closeTo(0.42, 1e-9));
        expect(rec.rollDeg, closeTo(5.0, 1e-9));
        expect(rec.pitchDeg, closeTo(-2.0, 1e-9));

        // 硬件接管后，手机传感器被忽略
        rec.onSensor({
          'ax': 30.0,
          'ay': 30.0,
          'az': 30.0,
          'rv': <double>[0, 0, 0, 1],
          'gx': 9.0,
          'gy': 9.0,
          'gz': 9.0,
          'timeMs': now,
        });
        expect(rec.curLatG, closeTo(0.42, 1e-9)); // 不变
        expect(rec.rollDeg, closeTo(5.0, 1e-9));
        expect(rec.pitchDeg, closeTo(-2.0, 1e-9));
      },
    );
  });

  group('硬件 IMU 接管手机传感器', () {
    test('硬件 IMU 到达后，手机传感器不再写入 G 值和姿态', () {
      var now = 1700000000000;
      final rec = _recordingRecorder(() => now);

      rec.onHardwareImu(
        latG: 0.42,
        rollDeg: 12,
        pitchDeg: -3,
        ax: 0.02,
        ay: 0.21,
        az: 0.98,
      );
      expect(rec.hardwareSensorsActive, isTrue);
      expect(rec.calibrated, isTrue);
      expect(rec.calibrationNote, contains('硬件'));

      // 手机传感器给出夸张值：硬件接管后必须完全忽略。
      rec.onSensor({
        'ax': 30.0,
        'ay': 30.0,
        'az': 30.0,
        'rv': <double>[0, 0, 0, 1],
        'rax': 3.0,
        'ray': 3.0,
        'raz': 3.0,
        'gx': 9.0,
        'gy': 9.0,
        'gz': 9.0,
        'timeMs': now,
      });
      expect(rec.curLatG, closeTo(0.42, 1e-9));
      expect(rec.rollDeg, closeTo(12, 1e-9));
      expect(rec.pitchDeg, closeTo(-3, 1e-9));
      expect(rec.leanDeg, closeTo(math.asin(0.42) * 180 / math.pi, 1e-6));

      rec.onExternalFix(31.0, 121.0, 12.0, 90, now);
      final p = rec.points.last;
      expect(p.calibrated, isTrue);
      expect(p.latG, closeTo(0.42, 1e-6));
      expect(p.roll, closeTo(12, 1e-6));
      expect(p.pitch, closeTo(-3, 1e-6));
    });

    test('纵向 G 优先来自硬件加速度计，IMU 断流后才用速度差分兜底', () {
      var now = 1700000000000;
      final rec = _recordingRecorder(() => now);

      // IMU 帧带 0.25g 纵向加速度、无俯仰：直接反映到 curLongG。
      rec.onHardwareImu(
        latG: 0,
        rollDeg: 0,
        pitchDeg: 0,
        ax: 0.25,
        ay: 0,
        az: 0.97,
      );
      expect(rec.curLongG, closeTo(0.25, 1e-6));

      // 上坡静止：ax 是重力投影 -sin(10°)，扣除后应回到 0。
      rec.onHardwareImu(
        latG: 0,
        rollDeg: 0,
        pitchDeg: 10,
        ax: -math.sin(10 * math.pi / 180),
        ay: 0,
        az: math.cos(10 * math.pi / 180),
      );
      expect(rec.curLongG, closeTo(0, 1e-6));

      // 再过 1 秒没有新 IMU 帧：速度差分兜底。
      now += 1000;
      rec.onExternalFix(31.0, 121.0, 10.0, 90, now);
      now += 1000;
      rec.onExternalFix(31.0001, 121.0, 20.0, 90, now);

      final p = rec.points.last;
      // 0.7 旧 + 0.3 新 的车速滤波后，1 秒内 10→20 m/s 约 +0.306 g。
      expect(p.longG, closeTo(0.306, 0.03));
    });

    test('硬件 IMU 中断超过 3 秒后回落到手机传感器', () {
      var now = 1700000000000;
      final rec = _recordingRecorder(() => now);
      rec.onHardwareImu(
        latG: 0.1,
        rollDeg: 0,
        pitchDeg: 0,
        ax: 0,
        ay: 0,
        az: 1,
      );
      expect(rec.hardwareSensorsActive, isTrue);

      now += 3100;
      expect(rec.hardwareSensorsActive, isFalse);
    });
  });

  group('BLE 私有协议 IMU 帧', () {
    test('解析固件 latg 并通知录制器回调', () {
      final feed = BleDiyGpsFeed();
      ImuSample? got;
      feed.onImu = (s) => got = s;

      feed.feedLine(
        '{"t":"imu","ax":0.01,"ay":0.02,"az":0.99,'
        '"gx":0.0,"gy":0.0,"gz":42.0,"roll":5.0,"pitch":-2.0,'
        '"latg":0.42,"ts":123456}',
      );

      expect(got, isNotNull);
      expect(got!.latG, closeTo(0.42, 1e-9));
      expect(got!.rollDeg, 5.0);
      expect(got!.pitchDeg, -2.0);
      expect(feed.fusion.latestImu, isNotNull);
    });
  });
}
