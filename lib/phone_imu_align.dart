/// 手机 IMU 与设备 IMU 的高采样率互相关对齐（纯算法）。
///
/// 思路：手机加速度计与自研硬件 BMI088 测的是同一台车的运动。把两侧都转成
/// **加速度矢量的变化率** `|Δa|/dt` 作为“运动强度”序列：
///   - 对安装朝向不敏感（固定旋转不改变矢量差的模长）；
///   - 重力是常矢量，差分自动抵消，无需知道手机怎么放；
///   - 刹车、过减速带、重转向等事件在两侧同时出现尖峰，适合互相关。
///
/// 设备侧只用 `calibrated == true` 的点；没做过 imu-cal 就不给结果，
/// 绝不把机位误差伪装成对齐精度。分辨率受限于两侧采样率（手机 ~50Hz、
/// 设备 ~25Hz），配合 `alignVideoToGps` 的抛物线亚采样插值，典型精度
/// 优于 250ms 网格方案。
///
/// 不依赖 sensors_plus 等具体插件，便于单测与后续 isolate 化。
library;

import 'dart:math' as math;

import 'models.dart';
import 'video_alignment.dart';

/// 手机加速度样本。[ax/ay/az] 单位 m/s²，手机自身坐标系。
class PhoneImuSample {
  final int timeMs;
  final double ax, ay, az;

  const PhoneImuSample({
    required this.timeMs,
    required this.ax,
    required this.ay,
    required this.az,
  });
}

/// 手机 IMU ↔ 设备 IMU 对齐结果。
class PhoneImuAlignmentResult {
  /// 相对初始粗对齐的精修量（毫秒）。正数表示手机侧要往后挪。
  final int refineMs;

  /// 0–1，由峰值相关性与峰差共同决定。
  final double confidence;

  /// 是否达到可用门槛。
  final bool reliable;

  /// 峰值相关系数。
  final double correlation;

  /// 互相关采样间隔（毫秒）。
  final int sampleIntervalMs;

  /// 实际参与的相关采样点数。
  final int sampleCount;

  const PhoneImuAlignmentResult({
    required this.refineMs,
    required this.confidence,
    required this.reliable,
    required this.correlation,
    required this.sampleIntervalMs,
    required this.sampleCount,
  });
}

/// 一个带时刻的标量值，便于按时间重采样。
typedef TimedValue = ({int timeMs, double value});

/// 从手机加速度样本提取运动强度 `|Δa|/dt`。
///
/// 相邻两样本时间差需在 (0, 500ms] 内，否则视为断档不产生强度值。
List<TimedValue> phoneMotionSignal(List<PhoneImuSample> samples) {
  if (samples.length < 2) return const [];
  final sorted = [...samples]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  final out = <TimedValue>[];
  for (var i = 1; i < sorted.length; i++) {
    final dt = (sorted[i].timeMs - sorted[i - 1].timeMs) / 1000.0;
    if (dt <= 0 || dt > 0.5) continue;
    final dx = sorted[i].ax - sorted[i - 1].ax;
    final dy = sorted[i].ay - sorted[i - 1].ay;
    final dz = sorted[i].az - sorted[i - 1].az;
    final jerk = math.sqrt(dx * dx + dy * dy + dz * dz) / dt;
    out.add((timeMs: sorted[i].timeMs, value: jerk));
  }
  return out;
}

/// 从设备轨迹点提取运动强度 `|Δg|/dt`，只用标定过的点。
///
/// [longG/latG/vertG] 是车身坐标 G 值，单位 g，乘 9.80665 换成 m/s²，
/// 与手机侧同量纲（互相关会标准化，量纲其实不影响，但统一便于解释）。
/// 返回空列表表示没有足够标定数据，调用方应回退而不是伪精确。
List<TimedValue> deviceMotionSignal(List<TrackPoint> points) {
  final cal = points.where((p) => p.calibrated).toList()
    ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  if (cal.length < 2) return const [];
  const g = 9.80665;
  final out = <TimedValue>[];
  for (var i = 1; i < cal.length; i++) {
    final dt = (cal[i].timeMs - cal[i - 1].timeMs) / 1000.0;
    if (dt <= 0 || dt > 0.5) continue;
    final dx = (cal[i].longG - cal[i - 1].longG) * g;
    final dy = (cal[i].latG - cal[i - 1].latG) * g;
    final dz = (cal[i].vertG - cal[i - 1].vertG) * g;
    final jerk = math.sqrt(dx * dx + dy * dy + dz * dz) / dt;
    out.add((timeMs: cal[i].timeMs, value: jerk));
  }
  return out;
}

/// 把带时刻的标量序列按固定间隔线性插值到 [startMs, endMs]。
List<double> _resample(
  List<TimedValue> src,
  int intervalMs,
  int startMs,
  int endMs,
) {
  if (src.isEmpty || intervalMs <= 0 || endMs <= startMs) return const [];
  final out = <double>[];
  var cursor = 0;
  for (var t = startMs; t <= endMs; t += intervalMs) {
    while (cursor + 1 < src.length && src[cursor + 1].timeMs < t) {
      cursor++;
    }
    // 窗口之前的样本不做外推，填 0 让互相关只比有数据的重叠段。
    if (src[cursor].timeMs > t) {
      out.add(0);
      continue;
    }
    final a = src[cursor];
    final b = cursor + 1 < src.length ? src[cursor + 1] : a;
    final span = b.timeMs - a.timeMs;
    final ratio = span <= 0 ? 0.0 : ((t - a.timeMs) / span).clamp(0.0, 1.0);
    out.add(a.value + (b.value - a.value) * ratio);
  }
  return out;
}

/// 手机 IMU 与设备 IMU 互相关精修。
///
/// 调用方先用文件名/元数据做粗对齐，把 [phoneSamples] 的 timeMs **映射到
/// 设备时钟坐标系**（只差一个待精修的小偏移），再调用本函数。[referenceMs]
/// 是这段粗对齐窗口在设备时钟上的起点，[windowMs] 是窗口长度，
/// [maxRefineMs] 是允许搜索的偏移范围。
///
/// 返回的 [refineMs] 是相对粗对齐的增量，直接叠加即可：
///
/// ```
/// final r = alignPhoneImuToDevice(...);
/// final finalOffset = initialOffset + (r?.refineMs ?? 0);
/// ```
///
/// 任何一侧信号不足、方差为 0 或设备未标定时返回 null，调用方应回退。
PhoneImuAlignmentResult? alignPhoneImuToDevice({
  required List<PhoneImuSample> phoneSamples,
  required List<TrackPoint> devicePoints,
  required int sampleIntervalMs,
  required int referenceMs,
  required int windowMs,
  int maxRefineMs = 1500,
}) {
  if (sampleIntervalMs <= 0 || windowMs <= 0) return null;
  final phoneSignal = phoneMotionSignal(phoneSamples);
  final deviceSignal = deviceMotionSignal(devicePoints);
  if (phoneSignal.length < 8 || deviceSignal.length < 8) return null;

  // 两侧统一到同一时间网格：窗口起点往回退 maxRefineMs 留出搜索余量。
  final windowStart = referenceMs - maxRefineMs;
  final windowEnd = referenceMs + windowMs + maxRefineMs;
  final phoneSeries =
      _resample(phoneSignal, sampleIntervalMs, windowStart, windowEnd);
  final deviceSeries =
      _resample(deviceSignal, sampleIntervalMs, windowStart, windowEnd);
  if (phoneSeries.length < 8 || deviceSeries.length < 8) return null;

  // alignVideoToGps：gps=设备、video=手机；lagMs 即手机相对设备的精修量。
  final corr = alignVideoToGps(
    gpsSpeeds: deviceSeries,
    videoMotion: phoneSeries,
    sampleIntervalMs: sampleIntervalMs,
    maxLagSamples: math.max(8, maxRefineMs ~/ sampleIntervalMs),
  );
  if (corr == null) return null;
  return PhoneImuAlignmentResult(
    refineMs: corr.lagMs,
    confidence: corr.confidence,
    reliable: corr.reliable && corr.confidence >= 0.45,
    correlation: corr.correlation,
    sampleIntervalMs: sampleIntervalMs,
    sampleCount: math.min(phoneSeries.length, deviceSeries.length),
  );
}
