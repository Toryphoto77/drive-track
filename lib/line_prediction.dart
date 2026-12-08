/// 走线预测离线评估（P3 研究指标，不进 UI、不对外宣称 AI 预测）。
///
/// 问题：仅凭入弯后的前一段运动，能否预测车手最终选择的弯心横向偏移？
/// 这里用最朴素的线性回归做基线，输出 MAE 与覆盖率，供后续算法对比。
/// 低置信度只提示、不自动应用；本文件不产生任何驾驶建议。
library;

import 'dart:math' as math;

import 'models.dart';
import 'track_frame.dart' show DetectedCorner, TrackFrameProjector;
import 'track_timing.dart' show GeoPoint;

typedef PredictionRow = ({
  double earlyLateralM,
  double actualApexLateralM,
  double predictedApexLateralM,
});

class LinePredictionMetrics {
  final int samples;
  final double maeM;
  final double coverage;
  final double baselineMaeM;

  const LinePredictionMetrics({
    required this.samples,
    required this.maeM,
    required this.coverage,
    required this.baselineMaeM,
  });

  bool get usable => samples >= 8 && maeM.isFinite;
}

/// 对每条参考圈，在每个弯道用“入弯窗口”的横向偏移拟合直线，
/// 外推到弯心并与实测弯心横向偏移比较。
///
/// [earlyFraction] 为入弯到弯心之间用于拟合的比例（默认 0.6）。
/// [coverageToleranceM] 为判定“预测覆盖实际走线”的横向容差（默认 1.5m）。
LinePredictionMetrics evaluateLinePrediction({
  required TrackFrameProjector projector,
  required List<List<TrackPoint>> laps,
  required List<DetectedCorner> corners,
  double earlyFraction = 0.6,
  double coverageToleranceM = 1.5,
}) {
  final rows = <PredictionRow>[];
  for (final lap in laps) {
    final samples = projector.projectPoints(lap);
    if (samples.length < 4) continue;
    for (final corner in corners) {
      final entry = corner.startProgress;
      final apex = corner.apexProgress;
      if (apex <= entry) continue;
      final inWindow = <({double x, double y})>[];
      TrackFrameSampleLike? actual;
      for (final s in samples) {
        var p = s.frame.progress;
        if (p < entry - 0.5) p += 1;
        if (p >= entry && p <= apex && s.frame.confidence >= 0.5) {
          inWindow.add((x: p - entry, y: s.frame.lateralM));
          if (actual == null ||
              (p - apex).abs() < (actual.progress - apex).abs()) {
            actual = TrackFrameSampleLike(
              progress: p,
              lateralM: s.frame.lateralM,
            );
          }
        }
      }
      if (inWindow.length < 4 || actual == null) continue;
      final cutoff = (apex - entry) * earlyFraction;
      final early = inWindow.where((v) => v.x <= cutoff).toList();
      if (early.length < 3) continue;
      final predicted = _linearExtrapolate(early, apex - entry);
      if (!predicted.isFinite) continue;
      rows.add(
        (
          earlyLateralM: early.last.y,
          actualApexLateralM: actual.lateralM,
          predictedApexLateralM: predicted,
        ),
      );
    }
  }
  if (rows.isEmpty) {
    return const LinePredictionMetrics(
      samples: 0,
      maeM: double.infinity,
      coverage: 0,
      baselineMaeM: double.infinity,
    );
  }
  final mae = rows
          .map((r) => (r.predictedApexLateralM - r.actualApexLateralM).abs())
          .reduce((a, b) => a + b) /
      rows.length;
  final baseline = rows
          .map((r) => (r.earlyLateralM - r.actualApexLateralM).abs())
          .reduce((a, b) => a + b) /
      rows.length;
  final covered = rows
      .where(
        (r) =>
            (r.predictedApexLateralM - r.actualApexLateralM).abs() <=
            coverageToleranceM,
      )
      .length;
  return LinePredictionMetrics(
    samples: rows.length,
    maeM: mae,
    coverage: covered / rows.length,
    baselineMaeM: baseline,
  );
}

class TrackFrameSampleLike {
  final double progress;
  final double lateralM;
  const TrackFrameSampleLike({required this.progress, required this.lateralM});
}

double _linearExtrapolate(List<({double x, double y})> points, double x) {
  final n = points.length;
  final meanX = points.map((p) => p.x).reduce((a, b) => a + b) / n;
  final meanY = points.map((p) => p.y).reduce((a, b) => a + b) / n;
  var num = 0.0;
  var den = 0.0;
  for (final p in points) {
    num += (p.x - meanX) * (p.y - meanY);
    den += (p.x - meanX) * (p.x - meanX);
  }
  if (den < 1e-6) return meanY;
  final slope = num / den;
  final value = meanY + slope * (x - meanX);
  return value.isFinite ? value : double.nan;
}

/// 仅用于测试：构造一条近似直线走线，避免依赖真实赛道资源。
List<GeoPoint> syntheticCenterline({
  int count = 36,
  double radiusM = 200,
}) {
  return List.generate(
    count,
    (i) {
      final a = 2 * math.pi * i / count;
      return GeoPoint(
        31.0 + radiusM * math.cos(a) / 110540,
        121.0 + radiusM * math.sin(a) / (111320 * math.cos(31 * math.pi / 180)),
      );
    },
    growable: false,
  );
}
