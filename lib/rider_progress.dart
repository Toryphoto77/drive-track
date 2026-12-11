/// 车手进步曲线（纯数据，不读 store、不联网、不碰 UI）。
///
/// 从多次赛道行程里抽出每场“最佳计入圈”，按时间排成序列，给出：
/// - 个人最佳圈；
/// - 近 N 场移动平均（抹平单场波动）；
/// - 线性回归趋势斜率（ms/天，负数=圈速变快=进步）；
/// - 最近一场相对个人最佳的差值（正数=慢了多少秒）。
///
/// 口径纪律：
/// - 只吃调用方给的 [bestLapMs]（由 Lap.counted 过滤后的最快圈），
///   本模块不自己解析圈、不判定有效性，绝不给没测到的场次编圈速；
/// - 样本少于 [minPoints]（默认 3）时不给趋势结论（[direction]=flat、
///   [slopeMsPerDay]=0），避免两点拟合成一条“进步曲线”误导；
/// - 时序按 startMs 升序，重复时间稳定排序。
library;

import 'dart:math' as math;

/// 一场可参与趋势统计的行程。
class RiderSession {
  final String id;
  final int startMs;
  final String? trackId;
  final String trackName;
  final int? bestLapMs;
  final double score;

  const RiderSession({
    required this.id,
    required this.startMs,
    this.trackId,
    this.trackName = '',
    this.bestLapMs,
    this.score = 0,
  });
}

/// 曲线上的一个点。
class ProgressPoint {
  final int startMs;
  final int bestLapMs;
  final double score;

  const ProgressPoint({
    required this.startMs,
    required this.bestLapMs,
    required this.score,
  });
}

enum TrendDirection { improving, declining, flat }

extension TrendDirectionLabel on TrendDirection {
  String get label => switch (this) {
    TrendDirection.improving => '进步中',
    TrendDirection.declining => '有所退步',
    TrendDirection.flat => '保持稳定',
  };
}

/// 一条进步曲线的结果。
class LapProgressSeries {
  final List<ProgressPoint> points;
  final String trackName;

  /// 个人最佳圈（ms）；无有效圈时 null。
  final int? personalBestMs;

  /// 最近一场最佳圈（ms）；无有效圈时 null。
  final int? lastLapMs;

  /// 最近一场相对个人最佳的差值（ms，正数=比最佳慢）；无可比时 null。
  final int? lastVsBestMs;

  /// 线性回归斜率（ms/天）。负数=圈速下降=进步。样本不足时为 0。
  final double slopeMsPerDay;
  final TrendDirection direction;

  /// 参与趋势的点数。
  final int sampleCount;

  const LapProgressSeries({
    required this.points,
    required this.trackName,
    required this.personalBestMs,
    required this.lastLapMs,
    required this.lastVsBestMs,
    required this.slopeMsPerDay,
    required this.direction,
    required this.sampleCount,
  });

  bool get isEmpty => points.isEmpty;
}

/// 稳定排序地按时间升序收集有效圈点：只保留 bestLapMs 有限的场次。
List<ProgressPoint> _validPoints(Iterable<RiderSession> sessions) {
  final valid = sessions
      .where((s) => s.bestLapMs != null && s.bestLapMs! > 0)
      .toList()
    ..sort((a, b) {
      final byTime = a.startMs.compareTo(b.startMs);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
  return valid
      .map(
        (s) => ProgressPoint(
          startMs: s.startMs,
          bestLapMs: s.bestLapMs!,
          score: s.score,
        ),
      )
      .toList(growable: false);
}

/// 最小二乘斜率（y 单位/天）。x 以天为单位、相对首点，避免大时间戳
/// 相减的浮点精度损失。样本 < 2 或时间跨度为 0 时返回 0。
double _slopePerDay(List<ProgressPoint> points) {
  if (points.length < 2) return 0;
  final t0 = points.first.startMs;
  final xs = points.map((p) => (p.startMs - t0) / 86400000.0).toList();
  final ys = points.map((p) => p.bestLapMs.toDouble()).toList();
  final n = xs.length;
  final mx = xs.reduce((a, b) => a + b) / n;
  final my = ys.reduce((a, b) => a + b) / n;
  var num = 0.0, den = 0.0;
  for (var i = 0; i < n; i++) {
    final dx = xs[i] - mx;
    num += dx * (ys[i] - my);
    den += dx * dx;
  }
  if (den <= 0) return 0;
  return num / den;
}

/// 趋势方向：斜率显著（每天快慢超过 [epsMsPerDay]）才定性，否则 flat。
/// 圈速越小越好，所以斜率为负=进步。
TrendDirection _direction(double slopeMsPerDay, {double epsMsPerDay = 5}) {
  if (slopeMsPerDay <= -epsMsPerDay) return TrendDirection.improving;
  if (slopeMsPerDay >= epsMsPerDay) return TrendDirection.declining;
  return TrendDirection.flat;
}

/// 构建进步曲线。[sessions] 通常是同一赛道（trackId）的多次行程；
/// [trackName] 只用于展示。样本不足 [minPoints] 时仍返回已有点，但不下趋势结论。
LapProgressSeries buildLapProgress(
  Iterable<RiderSession> sessions, {
  String trackName = '',
  int minPoints = 3,
}) {
  final points = _validPoints(sessions);
  if (points.isEmpty) {
    return const LapProgressSeries(
      points: [],
      trackName: '',
      personalBestMs: null,
      lastLapMs: null,
      lastVsBestMs: null,
      slopeMsPerDay: 0,
      direction: TrendDirection.flat,
      sampleCount: 0,
    );
  }
  final best = points.map((p) => p.bestLapMs).reduce(math.min);
  final last = points.last.bestLapMs;
  final slope = points.length >= minPoints ? _slopePerDay(points) : 0.0;
  return LapProgressSeries(
    points: points,
    trackName: trackName,
    personalBestMs: best,
    lastLapMs: last,
    lastVsBestMs: last - best,
    slopeMsPerDay: slope,
    direction: points.length >= minPoints
        ? _direction(slope)
        : TrendDirection.flat,
    sampleCount: points.length,
  );
}

/// 近 [window] 场移动平均（ms）。不足一窗时按现有样本取均值；空列返回 null。
double? movingAverageBestLap(List<ProgressPoint> points, {int window = 5}) {
  if (points.isEmpty || window <= 0) return null;
  final take = points.length < window ? points.length : window;
  final tail = points.sublist(points.length - take);
  return tail.map((p) => p.bestLapMs).reduce((a, b) => a + b) / take;
}

/// 前一段与后一段的平均圈速差（ms，负数=后段更快=进步）。
/// 把序列对半分，各取平均；样本不足 2*segment 时返回 null。
double? recentVsEarlierMs(List<ProgressPoint> points, {int segment = 3}) {
  if (points.length < segment * 2) return null;
  final earlier = points.sublist(0, segment);
  final recent = points.sublist(points.length - segment);
  final avg = (List<ProgressPoint> s) =>
      s.map((p) => p.bestLapMs).reduce((a, b) => a + b) / s.length;
  return avg(recent) - avg(earlier);
}

/// 把毫秒圈速格式化成 m:ss.mmm（给 UI / 测试共用）。无效值返回 '--:--.---'。
String formatLapMs(int? ms) {
  if (ms == null || ms <= 0) return '--:--.---';
  final minutes = ms ~/ 60000;
  final seconds = (ms % 60000) ~/ 1000;
  final millis = ms % 1000;
  return '${minutes}:${seconds.toString().padLeft(2, '0')}.'
      '${millis.toString().padLeft(3, '0')}';
}
