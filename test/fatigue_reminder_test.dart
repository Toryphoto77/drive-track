import 'package:flutter_test/flutter_test.dart';

import 'package:drive_track/fatigue_reminder.dart';

void main() {
  group('FatigueMonitor', () {
    late FatigueMonitor fm;

    setUp(() {
      fm = FatigueMonitor(
        continuousDriveThresholdMs: 45 * 60 * 1000,
        lapCountThreshold: 10,
        gWindowLaps: 5,
        gVarianceThreshold: 0.06,
      );
    });

    tearDown(() {
      fm.endSession();
    });

    test('idle state: not active, zero lapCount, zero driveMs', () {
      expect(fm.isActive, isFalse);
      expect(fm.lapCount, 0);
      expect(fm.continuousDriveMs, 0);
      expect(fm.lastTriggerReason, isNull);
    });

    test('startSession activates and resets counters', () {
      fm.startSession(trackId: 'test-track');
      expect(fm.isActive, isTrue);
      expect(fm.lapCount, 0);
      expect(fm.continuousDriveMs, 0);
    });

    test('endSession deactivates', () {
      fm.startSession(trackId: 't1');
      fm.endSession();
      expect(fm.isActive, isFalse);
    });

    test('markDriveTick accumulates continuous drive time step by step', () {
      fm.startSession(trackId: 't1', nowMs: 0);
      // 每次间隔 10 秒，连续喂。
      for (var i = 1; i <= 3; i++) {
        fm.markDriveTick(nowMs: i * 10000);
      }
      // 3 次 tick 累加约 20 秒（第一次 delta 10s，第二次 10s，第三次 10s）。
      expect(fm.continuousDriveMs, greaterThanOrEqualTo(20000));
    });

    test('markDriveTick ignores single jumps >30s (clock adjust)', () {
      fm.startSession(trackId: 't1', nowMs: 0);
      fm.markDriveTick(nowMs: 10000); // +10s
      // 第二次跳了极大值（时钟被系统重设等）。
      fm.markDriveTick(nowMs: 1000000);
      // 单次 cap 30s，所以这里不会因为 1000000 而累加。
      // 只累加了第一次的 10s。
      expect(fm.continuousDriveMs, lessThan(50000));
    });

    test('condition ①: continuousDrive ≥ threshold triggers', () {
      final fmShort = FatigueMonitor(
        continuousDriveThresholdMs: 60_000, // 60s 阈值
        lapCountThreshold: 100,
      );
      fmShort.startSession(trackId: 't1', nowMs: 0);
      // 分步 tick，每次 10s，喂 8 次 = 70s，超过 60s 阈值。
      for (var i = 1; i <= 8; i++) {
        fmShort.markDriveTick(nowMs: i * 10000);
      }
      // markDriveTick 内部已经自动触发过一次提醒（并设了 _alertedSessionKey）。
      // 我们直接看 lastTriggerReason。
      expect(fmShort.lastTriggerReason, 'continuous_drive');
      fmShort.endSession();
    });

    test('condition ②: lapCount ≥ threshold triggers', () {
      final fmShort = FatigueMonitor(
        continuousDriveThresholdMs: 24 * 60 * 60 * 1000, // 24h
        lapCountThreshold: 5,
      );
      fmShort.startSession(trackId: 't1');
      for (var i = 1; i <= 5; i++) {
        fmShort.markLapDone(lapNumber: i);
      }
      // 已触发过一次，_alertedSessionKey 已设置。换一个 threshold 不拦截，
      // 因为 sk != null && sk == _alertedSessionKey 的条件里 sk 是 trackId + date，
      // 需要完全相同才拦截。这里我们调 checkNow 看 evaluate 是否还能返回 reason。
      // 但 markLapDone 最后一次已经触发了提醒。
      expect(fmShort.checkNow(), isNull); // 已提醒过
      expect(fmShort.lastTriggerReason, 'lap_count');
      fmShort.endSession();
    });

    test('condition ③: high lateral G variance triggers', () {
      final fmShort = FatigueMonitor(
        continuousDriveThresholdMs: 24 * 60 * 60 * 1000,
        lapCountThreshold: 100,
        gWindowLaps: 3,
        gVarianceThreshold: 0.01,
      );
      fmShort.startSession(trackId: 't1');
      // 3 圈横向 G 样本，每圈方差都很大（大幅抖动）。
      final highVar = <double>[
        -1.5, 2.0, -2.0, 1.5, -1.0, // 方差大
      ];
      for (var i = 1; i <= 3; i++) {
        fmShort.markLapDone(lapNumber: i, latGSamples: highVar);
      }
      // checkNow 现在应该返回 null（因为前面 markLapDone 已触发过一次），
      // 但 lastTriggerReason 应该是 'lat_g_variance'。
      expect(fmShort.lastTriggerReason, 'lat_g_variance');
      fmShort.endSession();
    });

    test('low variance does not trigger', () {
      final fmShort = FatigueMonitor(
        continuousDriveThresholdMs: 24 * 60 * 60 * 1000,
        lapCountThreshold: 100,
        gWindowLaps: 3,
        gVarianceThreshold: 1.0, // 极高阈值
      );
      fmShort.startSession(trackId: 't1');
      final lowVar = <double>[0.1, 0.11, 0.09, 0.1, 0.105];
      for (var i = 1; i <= 3; i++) {
        fmShort.markLapDone(lapNumber: i, latGSamples: lowVar);
      }
      final reason = fmShort.checkNow();
      expect(reason, isNull);
      expect(fmShort.lastTriggerReason, isNull);
      fmShort.endSession();
    });

    test('same track-day alerts once only', () {
      final fmShort = FatigueMonitor(
        continuousDriveThresholdMs: 60_000,
        lapCountThreshold: 100,
      );
      fmShort.startSession(trackId: 't1', nowMs: 0);
      for (var i = 1; i <= 8; i++) {
        fmShort.markDriveTick(nowMs: i * 10000);
      }
      expect(fmShort.lastTriggerReason, 'continuous_drive');
      // 同一 session 再触发应返回 null（_alertedSessionKey 已设）。
      expect(fmShort.checkNow(), isNull);
      fmShort.endSession();
    });

    test('startSession resets internal lap counters', () {
      fm.startSession(trackId: 't1');
      fm.markLapDone(lapNumber: 1);
      fm.markLapDone(lapNumber: 2);
      expect(fm.lapCount, 2);

      fm.startSession(trackId: 't1');
      expect(fm.lapCount, 0);
      expect(fm.continuousDriveMs, 0);
    });

    test('idle state ignores markDriveTick and markLapDone', () {
      // 还没 startSession，调用应静默返回。
      fm.markDriveTick();
      fm.markLapDone(lapNumber: 1);
      expect(fm.isActive, isFalse);
      expect(fm.lapCount, 0);
    });
  });

  group('computeVariance', () {
    test('returns 0 for empty or single-element list', () {
      expect(computeVariance([]), 0.0);
      expect(computeVariance([1.0]), 0.0);
    });

    test('computes correct variance for constant values', () {
      expect(computeVariance([5.0, 5.0, 5.0, 5.0]), closeTo(0.0, 0.001));
    });

    test('computes correct variance for symmetric set', () {
      // -1, 0, 1 => mean 0, sumSq = 1+0+1=2, variance = 2/3 ≈ 0.6667
      expect(computeVariance([-1.0, 0.0, 1.0]), closeTo(2 / 3, 0.01));
    });
  });
}
