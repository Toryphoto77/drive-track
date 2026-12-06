import 'dart:async';

import 'crash_log.dart';
import 'native.dart';
import 'package:flutter/services.dart';

/// 全局震动反馈统一入口。
///
/// 原有 [tap] / [strong] 保持向后兼容；新增命名 pattern 方法覆盖
/// 赛道关键事件（过线、破紫、delta 翻转、ghost 逼近、记录起停、
/// 新最快圈、疲劳提醒），以及通用 [custom] pattern。所有方法内部
/// 全程 try-catch + [CrashLog.ignore]，无震动马达或系统关闭触感时
/// 静默，不抛错、不崩。
///
/// 底层统一走 [Native.vibrate]（可控毫秒长震），原生不可用时回落
/// HapticFeedback。pattern 由 [_runPattern] 串行执行，每个条目
/// 是毫秒数，0 或负数表示 gap（不震，只等）。
class AppHaptics {
  // ---- 向后兼容 ----

  static Future<void> tap() async {
    try {
      await HapticFeedback.lightImpact();
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  static Future<void> strong() async {
    try {
      await HapticFeedback.heavyImpact();
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  // ---- 赛道事件命名 pattern ----

  /// 过起终点线：强震 300ms。
  static Future<void> lineCrossing() async {
    await _runPattern(const [300]);
  }

  /// 破分段紫：短促三下 60ms / gap 40ms。
  static Future<void> segmentPurple() async {
    await _runPattern(const [60, 40, 60, 40, 60]);
  }

  /// delta 从正变负 / 被反超：双震 120ms + gap 60ms + 120ms。
  static Future<void> deltaFlip() async {
    await _runPattern(const [120, 60, 120]);
  }

  /// ghost 距离 < 5m：渐进震 80ms / gap 30ms / 重复 3 次。
  static Future<void> ghostClose() async {
    await _runPattern(const [80, 30, 80, 30, 80]);
  }

  /// 开始记录：三段升调 80 + 140 + 200。
  static Future<void> recordStart() async {
    await _runPattern(const [80, 50, 140, 50, 200]);
  }

  /// 结束记录：三段降调 200 + 140 + 80。
  static Future<void> recordEnd() async {
    await _runPattern(const [200, 50, 140, 50, 80]);
  }

  /// 新最快圈：庆祝 pattern 五连 40ms 快闪。
  static Future<void> newLapRecord() async {
    await _runPattern(const [40, 30, 40, 30, 40, 30, 40, 30, 40]);
  }

  /// 疲劳提醒：长震 500ms。
  static Future<void> fatigueWarn() async {
    await _runPattern(const [500]);
  }

  // ---- 通用 custom ----

  /// 自定义 pattern：每个条目是毫秒数，0 或负数表示 gap。
  /// 内部串行执行，可 await 也可 fire-and-forget。
  static Future<void> custom(List<int> pattern) async {
    await _runPattern(pattern);
  }

  // ---- 内部实现 ----

  /// 当前是否处于全局静默（测试注入 / 用户关闭触感时为 true）。
  /// 默认 false，所有方法可直接调用无需判断。
  static bool _silent = false;

  /// 测试注入：置 true 后所有震动方法静默，不调用 Native。
  static void setSilentForTest(bool v) => _silent = v;

  /// 串行执行 pattern。每个正数条目 = 震动 ms，0 或负数 = gap ms。
  /// 原生震动走 Native.vibrate，失败 / 无马达时回落 HapticFeedback。
  static Future<void> _runPattern(List<int> pattern) async {
    try {
      if (_silent || pattern.isEmpty) return;
      for (final ms in pattern) {
        if (ms <= 0) {
          if (ms < 0) {
            await Future<void>.delayed(Duration(milliseconds: -ms));
          }
          continue;
        }
        final ok = await Native.vibrate(ms);
        if (!ok) {
          // 原生不可用时只补一轮系统触感，不再逐段回落，避免错乱。
          try {
            await HapticFeedback.heavyImpact();
          } catch (_) {}
        }
        // 条目之间空 20ms，避免连续震动粘成一段。
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }
}
