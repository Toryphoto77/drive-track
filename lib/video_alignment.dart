/// 视频与遥测的互相关对齐（纯算法）。
///
/// 不依赖视频解码库：调用方只需提供按固定间隔采样的
/// “视频运动强度”序列（帧差/亮度变化等）与 GPS 速度序列。
/// 这里对两段序列去均值归一化后做滑动互相关，取峰值偏移作为对齐量，
/// 并用“峰值相关性 + 与次峰的差距”给出置信度。
///
/// 约定：结果中的 `lagMs` 表示 **视频第 0 个采样点对应 GPS 时间轴上的偏移**。
/// 即 `gpsIndex = videoIndex + lagSamples`；UI 把 lagMs 加到现有偏移上即可。
library;

import 'dart:math' as math;

class VideoAlignmentResult {
  /// 视频相对于 GPS 的时间偏移（毫秒，可为负）。
  final int lagMs;

  /// 采样间隔（毫秒）。
  final int sampleIntervalMs;

  /// 0–1，越大越可信。
  final double confidence;

  /// 峰值相关系数（-1–1）。
  final double correlation;

  /// 是否达到可用门槛（相关性与峰差都够）。
  final bool reliable;

  const VideoAlignmentResult({
    required this.lagMs,
    required this.sampleIntervalMs,
    required this.confidence,
    required this.correlation,
    required this.reliable,
  });

  String get confidenceLabel {
    if (!reliable) return '置信度低';
    if (confidence >= 0.75) return '置信度高';
    if (confidence >= 0.5) return '置信度中';
    return '置信度较低';
  }
}

/// 互相关对齐。两段序列长度不必相等；只在重叠区计算。
/// 返回 null 表示样本太少或方差为 0（例如全程静止 / 视频静止）。
VideoAlignmentResult? alignVideoToGps({
  required List<double> gpsSpeeds,
  required List<double> videoMotion,
  int sampleIntervalMs = 500,
  int maxLagSamples = 40,
  double minCorrelation = 0.45,
  double minMargin = 0.05,
}) {
  if (gpsSpeeds.length < 8 || videoMotion.length < 8) return null;
  if (sampleIntervalMs <= 0) return null;

  final g = _standardize(gpsSpeeds);
  final v = _standardize(videoMotion);
  if (g == null || v == null) return null;

  final maxLag = math.min(
    maxLagSamples,
    math.min(g.length, v.length) - 4,
  );
  if (maxLag < 1) return null;

  final scores = <int, double>{};
  for (var lag = -maxLag; lag <= maxLag; lag++) {
    var sum = 0.0;
    var count = 0;
    for (var i = 0; i < v.length; i++) {
      final j = i + lag;
      if (j < 0 || j >= g.length) continue;
      sum += v[i] * g[j];
      count++;
    }
    if (count >= 6) scores[lag] = sum / count;
  }
  if (scores.isEmpty) return null;

  final ranked = scores.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final best = ranked.first;
  // 次峰：与最优偏移相隔至少 2 个采样点，避免同一峰的平台重复计数。
  double? second;
  for (final e in ranked.skip(1)) {
    if ((e.key - best.key).abs() >= 2) {
      second = e.value;
      break;
    }
  }
  final margin = second == null ? best.value : best.value - second;
  final confidence = (best.value * 0.7 + margin * 0.6).clamp(0.0, 1.0);
  final reliable =
      best.value >= minCorrelation && margin >= minMargin && best.value > 0;
  // 亚采样插值：整采样 lag 只能落在 250ms 网格上。用峰值及相邻两点
  // 的相关值拟合抛物线顶点，把分辨率提到采样间隔的约 1/5（~50ms）。
  // 只在峰值确为局部最大且开口向下时修正，边界/退化安全回退到整采样。
  final refinedLag = _refineLagSamples(scores, best.key);
  return VideoAlignmentResult(
    lagMs: (refinedLag * sampleIntervalMs).round(),
    sampleIntervalMs: sampleIntervalMs,
    confidence: confidence,
    correlation: best.value,
    reliable: reliable,
  );
}

/// 用最优 lag 相邻三点的相关值做抛物线插值，返回以采样点为单位的连续 lag。
///
/// 顶点公式：δ = 0.5 · (y₋₁ − y₊₁) / (y₋₁ − 2y₀ + y₊₁)。
/// 峰值开口向下时分母为负；δ 限制在 ±0.5 采样内，避免异常值把峰拉出邻域。
double _refineLagSamples(Map<int, double> scores, int bestKey) {
  final y0 = scores[bestKey - 1];
  final y1 = scores[bestKey];
  final y2 = scores[bestKey + 1];
  if (y0 == null || y1 == null || y2 == null) return bestKey.toDouble();
  // 必须是真正的局部最大，否则（平台/单调）不插值。
  if (y1 <= y0 || y1 <= y2) return bestKey.toDouble();
  final denom = y0 - 2 * y1 + y2;
  if (denom >= -1e-9) return bestKey.toDouble();
  final delta = (0.5 * (y0 - y2) / denom).clamp(-0.5, 0.5);
  return bestKey + delta;
}

/// 把速度点列降采样为固定间隔序列（km/h）。缺样本的位置用线性插值。
List<double> sampleGpsSpeeds(
  List<({int timeMs, double speedMs})> points, {
  required int sampleIntervalMs,
  int? startMs,
  int? endMs,
}) {
  if (points.isEmpty || sampleIntervalMs <= 0) return const [];
  final sorted = [...points]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  final from = startMs ?? sorted.first.timeMs;
  final to = endMs ?? sorted.last.timeMs;
  if (to <= from) return const [];
  final out = <double>[];
  var cursor = 0;
  for (var t = from; t <= to; t += sampleIntervalMs) {
    while (cursor + 1 < sorted.length && sorted[cursor + 1].timeMs < t) {
      cursor++;
    }
    final a = sorted[cursor];
    final b = cursor + 1 < sorted.length ? sorted[cursor + 1] : a;
    final span = b.timeMs - a.timeMs;
    final ratio = span <= 0 ? 0.0 : ((t - a.timeMs) / span).clamp(0.0, 1.0);
    final speed = a.speedMs + (b.speedMs - a.speedMs) * ratio;
    out.add(speed * 3.6);
  }
  return out;
}

/// 把视频运动序列按目标间隔重采样（最近邻），供不同帧率统一到同一时间轴。
List<double> resampleMotion(
  List<double> motion, {
  required int sourceIntervalMs,
  required int targetIntervalMs,
}) {
  if (motion.isEmpty || sourceIntervalMs <= 0 || targetIntervalMs <= 0) {
    return const [];
  }
  final ratio = targetIntervalMs / sourceIntervalMs;
  final n = (motion.length / ratio).floor();
  if (n <= 0) return const [];
  return List<double>.generate(n, (i) {
    final src = (i * ratio).floor().clamp(0, motion.length - 1);
    return motion[src];
  });
}

List<double>? _standardize(List<double> xs) {
  var mean = 0.0;
  for (final x in xs) {
    mean += x;
  }
  mean /= xs.length;
  var variance = 0.0;
  for (final x in xs) {
    variance += (x - mean) * (x - mean);
  }
  variance /= xs.length;
  if (variance <= 1e-9) return null;
  final sd = math.sqrt(variance);
  return [for (final x in xs) (x - mean) / sd];
}
