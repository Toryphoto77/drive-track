/// 后台与功耗：录制定位档位的自动降频与耗电估算。
///
/// 只做纯计算：
/// - [effectiveLocationHz]：停车时自动降到 1Hz；手动选择 10/20/25Hz
///   后在 [manualHoldMs] 内不被自动降频覆盖（“保留手动档位”）；
/// - [estimateRecordingPower]：按档位、屏幕、外接 GPS 估算每小时耗电，
///   用于录制页显示“约 X%/小时”，不是电池管理器的实测数字。
library;

/// 自动降频后使用的档位。
const int kParkedLocationHz = 1;

/// 手动选择档位后的保护时长：这段时间内停车也不自动降频。
const int kManualRateHoldMs = 5 * 60 * 1000;

int? _lastManualSetMs;

/// 用户手动切换定位档位时调用，用于保护手动选择。
void noteManualLocationRate(int nowMs) {
  _lastManualSetMs = nowMs;
}

/// 测试/行程结束复位。
void resetManualLocationRate() {
  _lastManualSetMs = null;
}

/// 当前应实际请求的定位频率。
int effectiveLocationHz({
  required int requestedHz,
  required bool parked,
  required int nowMs,
  bool manualHoldEnabled = true,
}) {
  if (!parked) return requestedHz;
  final last = _lastManualSetMs;
  if (manualHoldEnabled &&
      last != null &&
      nowMs - last <= kManualRateHoldMs) {
    return requestedHz;
  }
  return kParkedLocationHz;
}

/// 耗电估算结果。
class RecordingPowerEstimate {
  /// 每小时耗电百分比。
  final double percentPerHour;

  /// 当前电量（0–100）下可继续记录的分钟数；未知电量时为 null。
  final int? remainingMinutes;

  const RecordingPowerEstimate({
    required this.percentPerHour,
    required this.remainingMinutes,
  });

  /// 一句话文案（中文），UI 可直接展示。
  String get label {
    final p = percentPerHour.toStringAsFixed(1);
    final r = remainingMinutes;
    return r == null ? '耗电估算约 $p%/小时' : '耗电估算约 $p%/小时 · 约可录 $r 分钟';
  }
}

/// 估算录制耗电。
/// 基线按 1Hz 定位 + 后台服务约 3%/h；每提高 1Hz 增加 0.35%/h；
/// 屏幕常亮 +7%/h；外接 GPS（手机内部 GNSS 可关闭）反而略省 0.5%/h。
RecordingPowerEstimate estimateRecordingPower({
  required int hz,
  required bool screenOn,
  required bool externalGps,
  int? batteryPercent,
}) {
  final rate = (hz <= 0 ? 1 : hz).toDouble();
  var percent = 3.0 + (rate - 1) * 0.35;
  if (screenOn) percent += 7.0;
  if (externalGps) percent -= 0.5;
  if (percent < 1) percent = 1;
  int? remaining;
  final b = batteryPercent;
  if (b != null && b > 0 && percent > 0) {
    remaining = (b / percent * 60).round();
  }
  return RecordingPowerEstimate(
    percentPerHour: percent,
    remainingMinutes: remaining,
  );
}
