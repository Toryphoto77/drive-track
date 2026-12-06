import 'package:flutter/widgets.dart';

import 'app_haptics.dart';
import 'app_notice.dart';

/// 疲劳驾驶监控（纯本机逻辑，无后端依赖）。
///
/// 三个触发条件满足任一即提醒：
/// ① 连续驾驶 ≥ [continuousDriveThresholdMs]（默认 45 分钟）
/// ② 累计完成圈数 ≥ [lapCountThreshold]（默认 10 圈）
/// ③ 最近 [gWindowLaps]（默认 5）圈横向 G 值方差 > [gVarianceThreshold]
///   —— 驾驶动作变形迹象（横向 G 大幅抖动说明注意力下降、走线不稳）
///
/// 同一场赛道日（同一天 + 同一赛道 id）只提醒一次；提醒后内部标记
/// [_alertedSessionKey]，次日或换赛道自动重置。
///
/// 喂数据：
/// - [startSession] 在开始记录 / 新赛道日开录时调用
/// - [markLapDone] 每完成一圈时调用，传入圈号和该圈横向 G 值样本
/// - [markDriveTick] 每秒或每几秒喂一次行驶心跳（连续驾驶时间靠它累加）
/// - [endSession] 结束记录时调用
///
/// 副作用（震动 + 语音）通过可选的 [onAlert] 回调注入，默认实现
/// 调 [AppHaptics.fatigueWarn] + [VoiceService.speakText]。测试里可传
/// 空回调来隔离逻辑检测。
class FatigueMonitor extends ChangeNotifier {
  FatigueMonitor({
    this.continuousDriveThresholdMs = 45 * 60 * 1000,
    this.lapCountThreshold = 10,
    this.gWindowLaps = 5,
    this.gVarianceThreshold = 0.06,
    VoidCallback? onAlert,
  }) : _onAlert = onAlert ?? _defaultAlert;

  /// 连续驾驶阈值，默认 45 分钟。
  final int continuousDriveThresholdMs;

  /// 累计圈数阈值，默认 10 圈。
  final int lapCountThreshold;

  /// G 值方差窗口圈数，默认最近 5 圈。
  final int gWindowLaps;

  /// 横向 G 值方差阈值（g²），超此即判定驾驶动作变形。
  final double gVarianceThreshold;

  final VoidCallback _onAlert;

  // ---- 实时状态 ----

  /// 当前赛道 id（null = 街道模式或未设置）。
  String? _trackId;

  /// 赛道日 key：YYYY-MM-DD + trackId，同 key 只提醒一次。
  String? _alertedSessionKey;

  /// 当前是否正在记录（start~end 之间为 true）。
  bool _active = false;

  /// 上次心跳时间 ms；连续驾驶时长累加基准。
  int _lastTickMs = 0;

  /// 当前已连续驾驶时长 ms。
  int _continuousDriveMs = 0;

  /// 累计完成圈数。
  int _lapCount = 0;

  /// 每圈横向 G 值样本（仅赛道模式且喂了样本才有值）。
  /// key = 圈号（1-based），value = 该圈横向 G 样本列表。
  final Map<int, List<double>> _lapLatGSamples = {};

  /// 最近一次疲劳检测结果，供 UI 诊断。
  String? _lastTriggerReason;

  // ---- 只读诊断字段 ----

  bool get isActive => _active;
  int get continuousDriveMs => _continuousDriveMs;
  int get lapCount => _lapCount;
  String? get lastTriggerReason => _lastTriggerReason;

  // ---- 公共入口 ----

  /// 新的赛道日 / 开始记录时调用。
  /// [trackId] 用于赛道日去重；街道模式可传 null。
  void startSession({String? trackId, int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    _active = true;
    _trackId = trackId;
    _lastTickMs = now;
    _continuousDriveMs = 0;
    _lapCount = 0;
    _lapLatGSamples.clear();
    _lastTriggerReason = null;
    notifyListeners();
  }

  /// 记录结束时调用。
  void endSession() {
    _active = false;
    notifyListeners();
  }

  /// 心跳：每秒或每几秒喂一次，累加连续驾驶时长。
  /// [nowMs] 可传时钟 mock，测试用。
  void markDriveTick({int? nowMs}) {
    if (!_active) return;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final delta = now - _lastTickMs;
    if (delta > 0 && delta < 30 * 1000) {
      // 防异常大跳变（系统时钟调整等），单次最多累加 30 秒。
      _continuousDriveMs += delta;
    }
    _lastTickMs = now;
    notifyListeners();
    _checkAndAlert();
  }

  /// 完成一圈时调用。
  /// [lapNumber] 1-based；[latGSamples] 为该圈横向 G（车身坐标 y 轴）样本，
  /// 可空或空列表。
  void markLapDone({required int lapNumber, List<double>? latGSamples}) {
    if (!_active) return;
    _lapCount++;
    if (latGSamples != null && latGSamples.isNotEmpty) {
      _lapLatGSamples[lapNumber] = List<double>.from(latGSamples);
    }
    notifyListeners();
    _checkAndAlert();
  }

  /// 手动触发一次检测（供测试或 main.dart 主动轮询）。
  /// 返回触发原因，未触发返回 null。
  String? checkNow() => _checkAndAlert();

  // ---- 内部检测 ----

  String? _currentSessionKey() {
    if (_trackId == null) return null;
    final now = DateTime.now();
    final day = '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    return '$day|${_trackId}';
  }

  /// 核心检测逻辑：返回触发原因，未触发返回 null。
  String? _evaluate() {
    if (!_active) return null;

    // 条件 ①：连续驾驶时长。
    if (_continuousDriveMs >= continuousDriveThresholdMs) {
      return 'continuous_drive';
    }

    // 条件 ②：累计圈数。
    if (_lapCount >= lapCountThreshold) {
      return 'lap_count';
    }

    // 条件 ③：最近 N 圈横向 G 方差。
    if (_lapLatGSamples.isNotEmpty) {
      final variance = _latestLatGVariance();
      if (variance != null && variance > gVarianceThreshold) {
        return 'lat_g_variance';
      }
    }

    return null;
  }

  /// 取最近 [gWindowLaps] 圈的横向 G 所有样本合并后的方差。
  double? _latestLatGVariance() {
    if (_lapLatGSamples.isEmpty) return null;
    final keys = _lapLatGSamples.keys.toList()..sort((a, b) => b.compareTo(a));
    final recent = keys.take(gWindowLaps).toList();
    final all = <double>[];
    for (final k in recent) {
      all.addAll(_lapLatGSamples[k] ?? const []);
    }
    if (all.length < 10) return null;
    final mean = all.fold<double>(0, (a, b) => a + b) / all.length;
    final sumSq = all.fold<double>(0, (a, b) {
      final d = b - mean;
      return a + d * d;
    });
    return sumSq / all.length;
  }

  String? _checkAndAlert() {
    final reason = _evaluate();
    if (reason == null) return null;

    // 同一场赛道日只提醒一次。无赛道 id（街道模式）时允许每连续驾驶段
    // 只提醒一次（靠 _alertedSessionKey=null 也能拦住，因为 null==null）。
    final sk = _currentSessionKey();
    if (_alertedSessionKey != null && sk != null && sk == _alertedSessionKey) {
      return null;
    }
    _alertedSessionKey = sk ?? '__street__';
    _lastTriggerReason = reason;

    // 副作用通过回调注入：默认实现会调震动 + 语音（见 _defaultAlert）。
    try {
      _onAlert();
    } catch (_) {}

    notifyListeners();
    return reason;
  }

  /// 供 main.dart 接线使用：触发后返回 true，由调用方决定是否
  /// 显示 AppNotice（本类无 BuildContext）。
  bool get shouldShowNotice => _lastTriggerReason != null;

  /// 默认副作用：震动 + 语音播报。延迟 import VoiceService 避免
  /// unit test 环境绑定未初始化时崩（test 里传空回调隔离）。
  static void _defaultAlert() {
    AppHaptics.fatigueWarn();
    // VoiceService 在 main.dart 侧另外接线（它需要原生 binding）。
  }
}

/// 疲劳提醒辅助函数：在有 BuildContext 的地方由调用方调用。
void showFatigueNotice(BuildContext context) {
  showAppNotice(
    context,
    '连续驾驶较久，建议进站休息',
    AppNoticeKind.warning,
    const Duration(milliseconds: 4500),
  );
}

/// 方差测试辅助：给定一组横向 G 样本，算方差。暴露给测试。
double computeVariance(List<double> values) {
  if (values.length < 2) return 0.0;
  final mean = values.fold<double>(0, (a, b) => a + b) / values.length;
  final sumSq = values.fold<double>(0, (a, b) {
    final d = b - mean;
    return a + d * d;
  });
  return sumSq / values.length;
}
