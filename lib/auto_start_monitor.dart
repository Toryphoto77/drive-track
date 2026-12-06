/// 自动开始记录提示（默认关闭）。
///
/// 只在“未记录”时监听定位：持续行驶 [sustainMs] 后返回一次 true，
/// 由调用方在通知栏提示“检测到持续行驶，点此开始记录”。为避免误判：
/// - 速度必须连续达到 [speedThresholdKmh]；
/// - 中途停车不超过 [graceMs]，否则重新计时；
/// - 一次提示后不再重复，直到 [reset]（下车/结束行程/手动开始）。
///
/// 只做判定，不发通知、不读设置。
class AutoStartMonitor {
  /// 触发速度门槛（km/h）。城市道路 15 km/h 以上才算“在开车”。
  final double speedThresholdKmh;

  /// 需要持续行驶的时长（30–60 秒之间，默认 45 秒）。
  final int sustainMs;

  /// 允许的中途停车宽限（默认 10 秒）。
  final int graceMs;

  int? _movingSinceMs;
  int? _lastMovingMs;
  bool _hinted = false;

  AutoStartMonitor({
    this.speedThresholdKmh = 15,
    this.sustainMs = 45000,
    this.graceMs = 10000,
  }) : assert(sustainMs >= 30000 && sustainMs <= 60000);

  /// 是否已经提示过（调用方可据此避免重复弹通知）。
  bool get hinted => _hinted;

  /// 喂一个定位样本；达到条件时返回 true（且只返回一次）。
  bool tick({required double speedKmh, required int nowMs}) {
    if (speedKmh >= speedThresholdKmh) {
      _movingSinceMs ??= nowMs;
      _lastMovingMs = nowMs;
      if (!_hinted && nowMs - _movingSinceMs! >= sustainMs) {
        _hinted = true;
        return true;
      }
      return false;
    }
    final since = _movingSinceMs;
    final last = _lastMovingMs;
    if (since == null) return false;
    if (last != null && nowMs - last <= graceMs) return false;
    // 停车超过宽限：本次连续行驶作废，重新计时。
    _movingSinceMs = null;
    _lastMovingMs = null;
    return false;
  }

  /// 完全复位（下车、结束记录、用户手动开始）。
  void reset() {
    _movingSinceMs = null;
    _lastMovingMs = null;
    _hinted = false;
  }
}
