/// 视频与遥测的多源自动对齐（纯算法）。
///
/// 不依赖二维码、外部标记或专有协议。可用信号有三类：
/// 1. 画面运动强度与 GPS 速度互相关；
/// 2. 遥测事件指纹（重刹车 / IMU 冲击 / 速度峰 / 高度顶点 / GPS 质量骤降）；
/// 3. 由多个事件锚点估计的时钟漂移（offset + skew）。
///
/// 所有函数只处理内存序列，便于单测和 future isolate 化。结果中的
/// `offsetMs` 表示“视频第 0 帧对应的行程相对时间”，与现有
/// `VideoHudPage._offsetMs` 语义一致。
library;

import 'dart:math' as math;

import 'models.dart';
import 'video_alignment.dart';

/// 通用事件锚点。[timeMs] 在遥测侧是绝对时间，在视频侧是视频内相对时间。
class AlignmentAnchor {
  final String kind;
  final int timeMs;
  final double strength;

  const AlignmentAnchor({
    required this.kind,
    required this.timeMs,
    required this.strength,
  });

  String get label => switch (kind) {
    'brake' => '重刹车',
    'gSpike' => 'IMU冲击',
    'speedPeak' => '速度峰',
    'altCrest' => '高度顶点',
    'gpsDrop' => '定位质量骤降',
    'motionPeak' => '画面冲击',
    _ => kind,
  };
}

/// 一对匹配成功的遥测/视频锚点。
class AnchorPair {
  final String kind;
  final int videoMs;
  final int impliedOffsetMs;
  final int errorMs;
  final double strength;

  const AnchorPair({
    required this.kind,
    required this.videoMs,
    required this.impliedOffsetMs,
    required this.errorMs,
    required this.strength,
  });
}

/// 由事件锚点拟合出的时间偏移与漂移。
class DriftEstimate {
  /// 视频第 0 帧的偏移。
  final int offsetMs;

  /// 每经过 1ms 视频时间，偏移变化多少 ppm。正数表示视频时钟偏慢。
  final double driftPpm;

  /// 0–1，样本数与残差共同决定。
  final double confidence;

  /// 实际用于拟合的锚点数（剔除离群点后）。
  final int used;

  const DriftEstimate({
    required this.offsetMs,
    required this.driftPpm,
    required this.confidence,
    required this.used,
  });
}

/// 多源对齐最终结果。
class MultiSourceAlignmentResult {
  final int offsetMs;
  final double driftPpm;
  final double confidence;
  final bool reliable;
  final int anchorCount;
  final String sources;
  final int? correlationLagMs;
  final double correlationConfidence;

  const MultiSourceAlignmentResult({
    required this.offsetMs,
    required this.driftPpm,
    required this.confidence,
    required this.reliable,
    required this.anchorCount,
    required this.sources,
    required this.correlationLagMs,
    required this.correlationConfidence,
  });

  String get confidenceLabel {
    if (!reliable) return '置信度低';
    if (confidence >= 0.78) return '置信度高';
    if (confidence >= 0.55) return '置信度中';
    return '置信度较低';
  }

  String get summary {
    final drift = driftPpm.abs() < 1
        ? ''
        : ' · 时钟漂移 ${driftPpm.round()}ppm';
    return '$sources · $anchorCount个事件锚点$drift';
  }
}

/// 从轨迹点提取可用于对齐的事件。
///
/// 不使用固定频率重采样：直接看原始点，避免把 25Hz 的冲击平均掉。
List<AlignmentAnchor> detectTelemetryAnchors(
  List<TrackPoint> points, {
  double brakeG = 0.32,
  double gSpikeG = 0.75,
  int minGapMs = 2200,
  int maxAnchors = 48,
}) {
  if (points.length < 3) return const [];
  final sorted = [...points]..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  final found = <AlignmentAnchor>[];

  for (var i = 1; i < sorted.length - 1; i++) {
    final p = sorted[i];
    final prev = sorted[i - 1];
    final next = sorted[i + 1];
    final dt = (p.timeMs - prev.timeMs) / 1000.0;
    if (dt <= 0 || dt > 2) continue;

    // 重刹车：速度足够高且减速度超过阈值。
    final dvMs = (p.speed - prev.speed) / 3.6;
    final accelG = dvMs / dt / 9.80665;
    if (p.speed > 8 && accelG < -brakeG) {
      found.add(
        AlignmentAnchor(kind: 'brake', timeMs: p.timeMs, strength: -accelG),
      );
    }

    // 车身 IMU 冲击：只有做过安装标定的点才当真，避免机位误差。
    final g = math.max(p.longG.abs(), p.latG.abs());
    if (p.calibrated && g >= gSpikeG) {
      found.add(AlignmentAnchor(kind: 'gSpike', timeMs: p.timeMs, strength: g));
    }

    // 速度局部峰：前后各看约 2s，避免把每个采样点都当峰。
    var isPeak = true;
    for (var j = i - 1; j >= 0 && p.timeMs - sorted[j].timeMs <= 2000; j--) {
      if (sorted[j].speed > p.speed) {
        isPeak = false;
        break;
      }
    }
    if (isPeak) {
      for (var j = i + 1;
          j < sorted.length && sorted[j].timeMs - p.timeMs <= 2000;
          j++) {
        if (sorted[j].speed > p.speed) {
          isPeak = false;
          break;
        }
      }
    }
    final prominence =
        p.speed - math.min(prev.speed, next.speed);
    if (isPeak && p.speed > 12 && prominence >= 1.0) {
      found.add(
        AlignmentAnchor(kind: 'speedPeak', timeMs: p.timeMs, strength: p.speed),
      );
    }

    // 高度顶点：气压融合高度或 GPS 高度的局部高点。
    if (p.altValid && prev.altValid && next.altValid) {
      if (p.alt >= prev.alt && p.alt >= next.alt && p.alt - prev.alt > 0.25) {
        found.add(
          AlignmentAnchor(
            kind: 'altCrest',
            timeMs: p.timeMs,
            strength: p.alt - prev.alt,
          ),
        );
      }
    }

    // 定位质量骤降：卫星数掉 3 颗以上，或水平精度突然变差。
    final prevSat = prev.satCount;
    final sat = p.satCount;
    if (prevSat != null && sat != null && prevSat - sat >= 3) {
      found.add(
        AlignmentAnchor(
          kind: 'gpsDrop',
          timeMs: p.timeMs,
          strength: (prevSat - sat).toDouble(),
        ),
      );
    } else if (prev.hAcc > 0 && p.hAcc > prev.hAcc + 3 && p.hAcc > 8) {
      found.add(
        AlignmentAnchor(
          kind: 'gpsDrop',
          timeMs: p.timeMs,
          strength: p.hAcc - prev.hAcc,
        ),
      );
    }
  }

  return _suppressAnchors(found, minGapMs: minGapMs, maxAnchors: maxAnchors);
}

/// 从视频帧差运动强度里找冲击峰。
///
/// [videoMotion] 的第 0 项对应视频第 [intervalMs] ms；与现有
/// `video_alignment.dart` 的采样约定保持一致。
List<AlignmentAnchor> detectVideoAnchors(
  List<double> motion, {
  required int intervalMs,
  double percentile = 0.86,
  int minGapMs = 1800,
  int maxAnchors = 48,
}) {
  if (motion.length < 8 || intervalMs <= 0) return const [];
  final sorted = [...motion]..sort();
  final idx = (sorted.length * percentile).floor().clamp(0, sorted.length - 1);
  final threshold = sorted[idx];
  final found = <AlignmentAnchor>[];
  for (var i = 1; i < motion.length - 1; i++) {
    final v = motion[i];
    if (v <= threshold) continue;
    if (v < motion[i - 1] || v < motion[i + 1]) continue;
    if (v - math.min(motion[i - 1], motion[i + 1]) < 0.5) continue;
    found.add(
      AlignmentAnchor(
        kind: 'motionPeak',
        timeMs: (i + 1) * intervalMs,
        strength: v,
      ),
    );
  }
  return _suppressAnchors(found, minGapMs: minGapMs, maxAnchors: maxAnchors);
}

/// 按类型分别做非极大值抑制，再按时间排序。
///
/// 不同类型不能互相压制：否则速度峰会把更可靠的重刹车/IMU 冲击挤掉。
List<AlignmentAnchor> _suppressAnchors(
  List<AlignmentAnchor> input, {
  required int minGapMs,
  required int maxAnchors,
}) {
  if (input.isEmpty) return const [];
  final groups = <String, List<AlignmentAnchor>>{};
  for (final a in input) {
    groups.putIfAbsent(a.kind, () => <AlignmentAnchor>[]).add(a);
  }
  final maxPerKind = math.max(4, maxAnchors ~/ 3);
  final kept = <AlignmentAnchor>[];
  for (final group in groups.values) {
    final byStrength = [...group]
      ..sort((a, b) => b.strength.compareTo(a.strength));
    var count = 0;
    for (final a in byStrength) {
      if (kept.any(
        (k) =>
            k.kind == a.kind && (k.timeMs - a.timeMs).abs() < minGapMs,
      )) {
        continue;
      }
      kept.add(a);
      count++;
      if (count >= maxPerKind) break;
    }
  }
  kept.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  if (kept.length <= maxAnchors) return kept;
  final strongest = [...kept]
    ..sort((a, b) => b.strength.compareTo(a.strength));
  final trimmed = strongest.take(maxAnchors).toList()
    ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return trimmed;
}

/// 把遥测事件与视频冲击峰配对。
///
/// [initialOffsetMs] 是开录时间等粗对齐给出的偏移；只在它附近
/// [toleranceMs] 内寻找候选，避免误配远处事件。
List<AnchorPair> matchAnchors({
  required List<AlignmentAnchor> telemetry,
  required List<AlignmentAnchor> video,
  required int tripStartMs,
  required int initialOffsetMs,
  int toleranceMs = 2000,
}) {
  if (telemetry.isEmpty || video.isEmpty) return const [];
  final usedVideo = <int>{};
  final pairs = <AnchorPair>[];
  for (final t in telemetry) {
    final expected = t.timeMs - tripStartMs - initialOffsetMs;
    AlignmentAnchor? best;
    var bestDist = toleranceMs + 1;
    for (var i = 0; i < video.length; i++) {
      if (usedVideo.contains(i)) continue;
      final v = video[i];
      final d = (v.timeMs - expected).abs();
      if (d < bestDist) {
        best = v;
        bestDist = d;
      }
    }
    if (best == null) continue;
    usedVideo.add(video.indexOf(best));
    pairs.add(
      AnchorPair(
        kind: t.kind,
        videoMs: best.timeMs,
        impliedOffsetMs: t.timeMs - tripStartMs - best.timeMs,
        errorMs: bestDist,
        strength: math.min(t.strength, best.strength),
      ),
    );
  }
  return pairs;
}

/// 用多个锚点拟合时间漂移。少于 2 个锚点不拟合。
DriftEstimate? estimateClockDrift(List<AnchorPair> pairs) {
  if (pairs.isEmpty) return null;
  if (pairs.length == 1) {
    return DriftEstimate(
      offsetMs: pairs.first.impliedOffsetMs,
      driftPpm: 0,
      confidence: 0.25,
      used: 1,
    );
  }

  // 速度峰容易周期性重复，优先用重刹车/IMU 冲击/高度顶点/定位骤降。
  final stronger = pairs.where((p) => p.kind != 'speedPeak').toList();
  final source = stronger.length >= 3 ? stronger : pairs;
  var work = List<AnchorPair>.from(source);
  for (var round = 0; round < 2 && work.length > 3; round++) {
    final fit = _linearFit(work);
    final residuals = [
      for (final p in work)
        (p.impliedOffsetMs - (fit.intercept + fit.slope * p.videoMs))
            .abs()
            .toDouble(),
    ];
    final worst = residuals.reduce(math.max);
    if (worst <= 2500) break;
    final worstIdx = residuals.indexOf(worst);
    work = List<AnchorPair>.from(work)..removeAt(worstIdx);
  }

  final fit = _linearFit(work);
  final residuals = [
    for (final p in work)
      p.impliedOffsetMs - (fit.intercept + fit.slope * p.videoMs).toDouble(),
  ];
  var rms = 0.0;
  for (final r in residuals) {
    rms += r * r;
  }
  rms = math.sqrt(rms / residuals.length);

  final sampleScore = (work.length / 8).clamp(0.0, 1.0);
  final residualScore = (1 - rms / 5000).clamp(0.0, 1.0);
  final ppm = (fit.slope * 1000000).clamp(-20000.0, 20000.0);
  return DriftEstimate(
    offsetMs: fit.intercept.round(),
    driftPpm: ppm,
    confidence: sampleScore * 0.55 + residualScore * 0.45,
    used: work.length,
  );
}

({double intercept, double slope}) _linearFit(List<AnchorPair> pairs) {
  if (pairs.isEmpty) return (intercept: 0, slope: 0);
  var sx = 0.0;
  var sy = 0.0;
  for (final p in pairs) {
    sx += p.videoMs;
    sy += p.impliedOffsetMs;
  }
  final n = pairs.length.toDouble();
  final mx = sx / n;
  final my = sy / n;
  var cov = 0.0;
  var varX = 0.0;
  for (final p in pairs) {
    final dx = p.videoMs - mx;
    cov += dx * (p.impliedOffsetMs - my);
    varX += dx * dx;
  }
  final slope = varX <= 1e-9 ? 0.0 : cov / varX;
  return (intercept: my - slope * mx, slope: slope);
}

/// 多源对齐入口。
///
/// [initialOffsetMs] 通常来自文件名开录时间；[searchWindowMs] 是互相关
/// 搜索窗（默认 ±20s）。返回的 `offsetMs` 已经是绝对相对偏移。
MultiSourceAlignmentResult? alignVideoMultiSource({
  required List<TrackPoint> points,
  required List<double> videoMotion,
  required int sampleIntervalMs,
  required int tripStartMs,
  required int initialOffsetMs,
  required int videoDurationMs,
  int searchWindowMs = 20000,
}) {
  if (points.isEmpty || videoMotion.length < 8) return null;

  final seriesStart = tripStartMs + initialOffsetMs - searchWindowMs;
  final speeds = sampleGpsSpeeds(
    [for (final p in points) (timeMs: p.timeMs, speedMs: p.speed)],
    sampleIntervalMs: sampleIntervalMs,
    startMs: seriesStart,
    endMs: seriesStart + videoDurationMs + searchWindowMs * 2,
  );
  final corr = alignVideoToGps(
    gpsSpeeds: speeds,
    videoMotion: videoMotion,
    sampleIntervalMs: sampleIntervalMs,
    maxLagSamples: (searchWindowMs * 2 ~/ sampleIntervalMs).clamp(8, 200),
  );
  final corrOffset = corr == null
      ? null
      : initialOffsetMs - searchWindowMs + corr.lagMs;

  final tel = detectTelemetryAnchors(points);
  final vid = detectVideoAnchors(
    videoMotion,
    intervalMs: sampleIntervalMs,
  );
  final pairs = matchAnchors(
    telemetry: tel,
    video: vid,
    tripStartMs: tripStartMs,
    initialOffsetMs: initialOffsetMs,
    toleranceMs: math.max(2000, sampleIntervalMs * 6),
  );
  final drift = estimateClockDrift(pairs);

  final sources = <String>[];
  if (corr != null && corr.reliable) sources.add('速度互相关');
  if (drift != null && drift.used >= 2) sources.add('事件指纹');
  if (sources.isEmpty) {
    if (corr == null || corrOffset == null) return null;
    return MultiSourceAlignmentResult(
      offsetMs: corrOffset,
      driftPpm: 0,
      confidence: corr.confidence,
      reliable: false,
      anchorCount: 0,
      sources: '速度互相关（低置信）',
      correlationLagMs: corr.lagMs,
      correlationConfidence: corr.confidence,
    );
  }

  final int offset;
  final double confidence;
  if (drift != null && drift.used >= 3 && drift.confidence >= 0.35) {
    final midpoint = videoDurationMs / 2;
    offset =
        drift.offsetMs + (drift.driftPpm / 1000000 * midpoint).round();
    final corrScore = (corr != null && corr.reliable) ? corr.confidence : 0.0;
    confidence = (drift.confidence * 0.6 + corrScore * 0.4).clamp(0.0, 1.0);
  } else if (corr != null && corrOffset != null && corr.reliable) {
    offset = corrOffset;
    confidence = corr.confidence * 0.8;
  } else if (drift != null) {
    offset = drift.offsetMs;
    confidence = drift.confidence * 0.5;
  } else {
    return null;
  }

  final reliable =
      confidence >= 0.45 &&
      (drift == null || drift.driftPpm.abs() < 20000);
  return MultiSourceAlignmentResult(
    offsetMs: offset,
    driftPpm: drift?.driftPpm ?? 0,
    confidence: confidence,
    reliable: reliable,
    anchorCount: pairs.length,
    sources: sources.join('+'),
    correlationLagMs: corr?.lagMs,
    correlationConfidence: corr?.confidence ?? 0,
  );
}
