/// 逐弯走线诊断（赛道图上的直观标注）纯算法层。
///
/// 目标：把「这一圈在这个弯走得怎么样」从抽象的「进度 × 横向偏移」展开图
/// 变成可在赛道形状图上直接标注的结论——进弯收紧 / 进弯偏松 / 弯心切得深 /
/// 出弯走大 / 推头迹象。
///
/// 输入只有 App 已有的 GPS 轨迹 + 赛道中心线 + 曲率识别的参考弯，不新增
/// 硬件通道、不伪造位置。所有偏差都在赛道的 (s, d) 坐标系里算：
/// - s 为沿中心线归一化进度，d 为带符号横向偏移（原始口径：正 = 行进方向左侧）；
/// - 段内先算本圈与基准的原始 d 差（正 = 本圈更靠左），再按弯向翻成
///   「内侧为正」：左弯内侧在左 → +差；右弯内侧在右 → -差。这样
///   「比基准更贴内」恒为正值，与转向无关。
///
/// 基准线优先级：参照圈 → 多圈均值 → 中心线（d≈0）。基准不足时不给结论，
/// 只上色展示本圈相对中心线的偏移，避免把噪声说成走线问题。
///
/// 边界（重要）：
/// - 只标曲率识别的参考弯序号，不冒充赛道包官方弯号；
/// - 「推头」是几何推断（弯中持续外抛 + 弯心前速度比基准掉得快），不是动力学
///   测量，文案必须带「迹象」字样，低置信度一律不提示；
/// - 所有阈值为经验值，随置信度降级，供复盘参考，不参与计时判定。
import 'models.dart' show TrackPoint;
import 'track_frame.dart'
    show DetectedCorner, TrackFrameProjector, TrackFrameSample;
import 'track_timing.dart' show GeoPoint;

/// 一个弯的走线判定档位。
enum CornerLineVerdict {
  /// 比基准明显更贴内侧（切得深 / 收得紧）。
  tighter,

  /// 比基准明显更靠外侧（没切进去 / 入弯留太大）。
  looser,

  /// 出弯段明显外抛，丢出弯速度。
  wideExit,

  /// 弯中持续外抛且弯心前速度比基准掉得快——转向不足迹象。
  pushWide,

  /// 与基准接近，或证据不足，不下结论。
  neutral,
}

/// 一个弯在三段里的横向偏差（米，内侧为正）与采样数。
typedef CornerLineSegment = ({
  /// entry / apex / exit。
  String phase,

  /// 本圈相对基准的内侧偏差，正 = 更贴内，负 = 更外抛。
  double deltaM,

  /// 有效投影样本数，< [minSegmentSamples] 时该段不参与判定。
  int samples,
});

/// 一个参考弯的完整走线诊断。
typedef CornerLineDiagnosis = ({
  /// 参考弯序号（1 起，按中心线进度排序；不是官方弯号）。
  int cornerIndex,

  /// 弯道在中心线进度上的起 / 弯心 / 止。
  double startProgress,
  double apexProgress,
  double endProgress,

  /// true = 右弯。用于把原始 d 差翻成内侧为正。
  bool right,

  /// 曲率半径（米），越小弯越紧。
  double radiusM,

  /// 三段偏差（内侧为正）。
  CornerLineSegment entry,
  CornerLineSegment apex,
  CornerLineSegment exit,

  /// 综合判定。
  CornerLineVerdict verdict,

  /// 0~1，越低越不可信（样本少 / 基准弱）。低于 [minConfidence] 只上色不判语。
  double confidence,

  /// 判定采用的基准类型：'reference' / 'multiLap' / 'centerline'。
  String baselineKind,
});

/// 单段最少样本数：低于此值该段不参与判定。
const int minSegmentSamples = 3;

/// 综合判定的最低置信度：低于此值只上色、不输出判语。
const double minConfidence = 0.35;

/// 内侧偏差被认为是「明显」的阈值（米）。GPS 常规抖动 1~2m，取 1.2m
/// 可滤掉大部分噪声；小于阈值的偏差不判定方向。
const double notableDeltaM = 1.2;

/// 推头判定：弯中速度相对基准的额外衰减（km/h），超过才算「掉得快」。
const double pushSpeedDropKmh = 3.0;

/// 基准桶数量（沿一圈归一化进度）。
const int _baselineBins = 48;

/// 环形进度正向距离：从 [a] 沿行进方向到 [b]，落在 0~1。
double _forward(double a, double b) {
  var d = b - a;
  if (d < 0) d += 1.0;
  return d;
}

/// 把一圈的投影样本按进度分桶，求每桶原始横向偏移 d（左为正）的均值。
typedef _Bucket = ({double progress, double meanD, int count});

List<_Bucket> _baselineBuckets(
  List<TrackFrameSample> frames,
) {
  final sums = List<double>.filled(_baselineBins, 0);
  final counts = List<int>.filled(_baselineBins, 0);
  for (final f in frames) {
    if (f.confidence < 0.5) continue;
    final idx = (f.progress * _baselineBins).floor().clamp(0, _baselineBins - 1);
    sums[idx] += f.lateralM;
    counts[idx]++;
  }
  final out = <_Bucket>[];
  for (var i = 0; i < _baselineBins; i++) {
    if (counts[i] == 0) continue;
    out.add(
      (
        progress: (i + 0.5) / _baselineBins,
        meanD: sums[i] / counts[i],
        count: counts[i],
      ),
    );
  }
  return out;
}

/// 在桶序列上按进度环形最近邻取基准 d；返回 null 表示无覆盖。
double? _baselineAt(List<_Bucket> buckets, double progress) {
  if (buckets.isEmpty) return null;
  var best = double.infinity;
  double? bestValue;
  for (final b in buckets) {
    var d = (b.progress - progress).abs();
    if (d > 0.5) d = 1.0 - d;
    if (d < best) {
      best = d;
      bestValue = b.meanD;
    }
  }
  // 相邻桶间距约 1/bins，超过 2 倍视为空档，不硬插值。
  return best <= 2.0 / _baselineBins ? bestValue : null;
}

/// 投影一圈，返回置信度足够的 (frame, point) 序列。
List<({TrackFrameSample frame, TrackPoint point})> _projectLap(
  TrackFrameProjector projector,
  List<TrackPoint> points,
) {
  final out = <({TrackFrameSample frame, TrackPoint point})>[];
  for (final p in points) {
    final f = projector.project(GeoPoint(p.lat, p.lon));
    if (f == null || f.confidence < 0.5) continue;
    out.add((frame: f, point: p));
  }
  return out;
}

/// 段内本圈与基准的原始 d 均值差（正 = 本圈更靠左），按弯向翻成内侧为正。
({double deltaInnerM, int samples}) _segmentDelta({
  required List<({TrackFrameSample frame, TrackPoint point})> projected,
  required List<_Bucket>? baseline,
  required bool right,
  required double from,
  required double to,
}) {
  final span = _forward(from, to);
  if (span <= 0) return (deltaInnerM: 0, samples: 0);
  var sumLap = 0.0;
  var sumBase = 0.0;
  var baseSamples = 0;
  var count = 0;
  for (final s in projected) {
    final f = s.frame;
    if (f.confidence < 0.5) continue;
    if (_forward(from, f.progress) > span) continue;
    sumLap += f.lateralM;
    count++;
    if (baseline != null) {
      final b = _baselineAt(baseline, f.progress);
      if (b != null) {
        sumBase += b;
        baseSamples++;
      }
    }
  }
  if (count == 0) return (deltaInnerM: 0, samples: 0);
  final baseD = baseline != null && baseSamples > 0 ? sumBase / baseSamples : 0.0;
  final deltaD = sumLap / count - baseD;
  // 左弯内侧在左（+d）→ 内侧差 = +deltaD；右弯内侧在右（-d）→ = -deltaD。
  final inner = right ? -deltaD : deltaD;
  return (deltaInnerM: inner, samples: count);
}

/// 段内平均速度（km/h）。
double _segmentSpeed(
  List<({TrackFrameSample frame, TrackPoint point})> projected,
  double from,
  double to,
) {
  final span = _forward(from, to);
  var sum = 0.0;
  var count = 0;
  for (final s in projected) {
    if (s.frame.confidence < 0.5) continue;
    if (_forward(from, s.frame.progress) > span) continue;
    sum += s.point.speed * 3.6;
    count++;
  }
  return count == 0 ? 0 : sum / count;
}

/// 弯心窗口：apex 前后各 2% 进度，跨 0 时取模回绕。
({double from, double to}) _apexWindow(double apex) =>
    (from: (apex - 0.02 + 1.0) % 1.0, to: (apex + 0.02) % 1.0);

/// 综合判定：按证据优先级输出档位。
CornerLineVerdict _verdict({
  required CornerLineSegment entry,
  required CornerLineSegment apex,
  required CornerLineSegment exit,
  required double entrySpeedDeltaKmh,
  required double apexSpeedDeltaKmh,
  required bool baselineIsReal,
  required bool hasSpeedBaseline,
}) {
  // 基准不足时不给方向性结论：只有中心线兜底时，偏移是「相对中心线」，
  // 无法区分这是赛车线本该走的还是真的走错，只上色。
  if (!baselineIsReal) return CornerLineVerdict.neutral;
  final entryOk = entry.samples >= minSegmentSamples;
  final apexOk = apex.samples >= minSegmentSamples;
  final exitOk = exit.samples >= minSegmentSamples;

  // 推头：有速度基准、入弯不比基准慢（甚至更快）、弯中持续外抛，
  // 且弯心前速度比基准掉得快。三项同时成立才提示，文案带「迹象」。
  if (hasSpeedBaseline &&
      entryOk &&
      apexOk &&
      entrySpeedDeltaKmh > -pushSpeedDropKmh &&
      apex.deltaM < -notableDeltaM &&
      apexSpeedDeltaKmh < -pushSpeedDropKmh) {
    return CornerLineVerdict.pushWide;
  }

  if (exitOk && exit.deltaM < -notableDeltaM) {
    return CornerLineVerdict.wideExit;
  }
  if (entryOk && entry.deltaM > notableDeltaM) {
    return CornerLineVerdict.tighter;
  }
  if (entryOk && entry.deltaM < -notableDeltaM) {
    return CornerLineVerdict.looser;
  }
  return CornerLineVerdict.neutral;
}

/// 置信度：三段样本充足度 + 基准真实度。
double _confidence({
  required CornerLineSegment entry,
  required CornerLineSegment apex,
  required CornerLineSegment exit,
  required bool baselineIsReal,
}) {
  final scores = <double>[
    for (final s in [entry, apex, exit])
      (s.samples / (minSegmentSamples * 2)).clamp(0.0, 1.0),
  ];
  final avg = scores.reduce((a, b) => a + b) / scores.length;
  return (avg * (baselineIsReal ? 1.0 : 0.5)).clamp(0.0, 1.0);
}

/// 诊断一圈在若干参考弯上的走线质量。
///
/// [projector] 由赛道包中心线构造；[corners] 来自 detectCornersByCurvature；
/// [lapPoints] 为当前分析圈；[referencePoints] 为参照圈（非空时优先作基准）；
/// [otherLaps] 为同赛道其它圈（无参照时取多圈均值）。
///
/// 返回按参考弯序号排序的诊断；中心线不可用 / 圈点数不足时返回空表。
List<CornerLineDiagnosis> diagnoseCornerLines({
  required TrackFrameProjector projector,
  required List<DetectedCorner> corners,
  required List<TrackPoint> lapPoints,
  List<TrackPoint>? referencePoints,
  List<List<TrackPoint>>? otherLaps,
}) {
  if (!projector.isUsable || corners.isEmpty || lapPoints.length < 3) {
    return const [];
  }
  final lap = _projectLap(projector, lapPoints);
  if (lap.length < 3) return const [];

  // 基准：参照圈 → 多圈均值 → null（中心线兜底，d≈0）。
  List<_Bucket>? baseline;
  final hasSpeedBaseline = referencePoints != null && referencePoints.length >= 3;
  List<({TrackFrameSample frame, TrackPoint point})>? refLap;
  if (hasSpeedBaseline) {
    refLap = _projectLap(projector, referencePoints);
    baseline = _baselineBuckets([for (final s in refLap) s.frame]);
  }
  String baselineKind = 'centerline';
  if (baseline == null && otherLaps != null) {
    final merged = <TrackFrameSample>[];
    for (final l in otherLaps) {
      if (l.length < 3) continue;
      merged.addAll([for (final s in _projectLap(projector, l)) s.frame]);
    }
    if (merged.length >= 3) {
      baseline = _baselineBuckets(merged);
      baselineKind = 'multiLap';
    }
  }
  if (hasSpeedBaseline) baselineKind = 'reference';
  final baselineIsReal = baseline != null;

  final out = <CornerLineDiagnosis>[];
  for (var i = 0; i < corners.length; i++) {
    final c = corners[i];
    final from = c.startProgress;
    final apexP = c.apexProgress;
    final to = c.endProgress;
    final aw = _apexWindow(apexP);

    final entryRaw = _segmentDelta(
      projected: lap,
      baseline: baseline,
      right: c.right,
      from: from,
      to: apexP,
    );
    final apexRaw = _segmentDelta(
      projected: lap,
      baseline: baseline,
      right: c.right,
      from: aw.from,
      to: aw.to,
    );
    final exitRaw = _segmentDelta(
      projected: lap,
      baseline: baseline,
      right: c.right,
      from: apexP,
      to: to,
    );

    final entry = (
      phase: 'entry',
      deltaM: entryRaw.deltaInnerM,
      samples: entryRaw.samples,
    );
    final apex = (
      phase: 'apex',
      deltaM: apexRaw.deltaInnerM,
      samples: apexRaw.samples,
    );
    final exit = (
      phase: 'exit',
      deltaM: exitRaw.deltaInnerM,
      samples: exitRaw.samples,
    );

    var entrySpeedDelta = 0.0;
    var apexSpeedDelta = 0.0;
    if (hasSpeedBaseline && refLap != null) {
      entrySpeedDelta = _segmentSpeed(lap, from, apexP) -
          _segmentSpeed(refLap, from, apexP);
      apexSpeedDelta =
          _segmentSpeed(lap, aw.from, aw.to) - _segmentSpeed(refLap, aw.from, aw.to);
    }

    final verdict = _verdict(
      entry: entry,
      apex: apex,
      exit: exit,
      entrySpeedDeltaKmh: entrySpeedDelta,
      apexSpeedDeltaKmh: apexSpeedDelta,
      baselineIsReal: baselineIsReal,
      hasSpeedBaseline: hasSpeedBaseline,
    );
    final confidence = _confidence(
      entry: entry,
      apex: apex,
      exit: exit,
      baselineIsReal: baselineIsReal,
    );

    out.add(
      (
        cornerIndex: i + 1,
        startProgress: from,
        apexProgress: apexP,
        endProgress: to,
        right: c.right,
        radiusM: c.radiusM,
        entry: entry,
        apex: apex,
        exit: exit,
        verdict: verdict,
        confidence: confidence,
        baselineKind: baselineKind,
      ),
    );
  }
  return out;
}

/// 段级着色档位（与轨迹点一一对应，供绘制器给弯段上色）。
enum CornerLineTone {
  /// 比基准贴内（绿）：进弯收紧、弯心切得深。
  tight,

  /// 比基准偏外但有界（琥珀）：进弯偏松。
  loose,

  /// 明显外抛（红）：出弯走大 / 弯中外抛 / 推头迹象。
  wide,
}

/// 赛道图上的走线叠加数据：逐点着色 + 弯心标注。
class CornerLineOverlay {
  /// 与分析圈轨迹点等长；null = 该点不在任何参考弯内，沿用默认着色。
  final List<CornerLineTone?> pointTones;

  /// 弯心标注（轨迹点索引 + 参考弯序号 + 判语；判语为空时只画弯号）。
  final List<({int pointIndex, int cornerIndex, String label})> badges;

  /// 基准是否为真实圈（参照圈 / 多圈均值），false 时 UI 注明「仅相对中心线」。
  final bool hasRealBaseline;

  /// 本叠加数据对应的轨迹点数。绘制器须校验点数一致才应用，避免把
  /// 单圈诊断错贴到整节多圈走线上（点数不同会整体错位）。
  final int pointCount;

  const CornerLineOverlay({
    required this.pointTones,
    required this.badges,
    required this.hasRealBaseline,
  }) : pointCount = pointTones.length;

  bool get isEmpty => pointTones.every((t) => t == null) && badges.isEmpty;
}

/// 段偏差 → 着色档位。entry 段偏外记 loose（琥珀），apex/exit 偏外记 wide（红）。
CornerLineTone _toneFor(CornerLineSegment seg) {
  if (seg.samples < minSegmentSamples || seg.deltaM.abs() < notableDeltaM) {
    return CornerLineTone.loose; // 仅供调用方跳过，见下方 null 判定。
  }
  if (seg.deltaM > notableDeltaM) return CornerLineTone.tight;
  return seg.phase == 'entry' ? CornerLineTone.loose : CornerLineTone.wide;
}

/// 由诊断结果构建赛道图叠加数据。
///
/// 把每个弯的进度区间映射回分析圈轨迹点索引：逐点判定落在哪一段，
/// 取该段的偏差档位着色；弯心取进度最接近的轨迹点作标注锚点。
/// 投影失败 / 证据不足的点留 null，不强行上色。
CornerLineOverlay buildCornerLineOverlay({
  required TrackFrameProjector projector,
  required List<TrackPoint> lapPoints,
  required List<CornerLineDiagnosis> diagnoses,
}) {
  final tones = List<CornerLineTone?>.filled(lapPoints.length, null);
  if (diagnoses.isEmpty) {
    return CornerLineOverlay(
      pointTones: tones,
      badges: const [],
      hasRealBaseline: false,
    );
  }

  // 一次投影，保留原始点索引。
  final projected = <({int index, double progress})>[];
  for (var i = 0; i < lapPoints.length; i++) {
    final f = projector.project(GeoPoint(lapPoints[i].lat, lapPoints[i].lon));
    if (f == null || f.confidence < 0.5) continue;
    projected.add((index: i, progress: f.progress));
  }

  final badges = <({int pointIndex, int cornerIndex, String label})>[];
  for (final d in diagnoses) {
    final entrySpan = _forward(d.startProgress, d.apexProgress);
    final exitSpan = _forward(d.apexProgress, d.endProgress);
    if (entrySpan <= 0 || exitSpan <= 0) continue;

    // 逐点着色：证据不足的段不上色，避免噪声盖掉速度线。
    for (final p in projected) {
      final fromStart = _forward(d.startProgress, p.progress);
      CornerLineSegment? seg;
      if (fromStart <= entrySpan) {
        seg = d.entry;
      } else if (_forward(d.apexProgress, p.progress) <= exitSpan) {
        seg = d.exit;
      }
      if (seg == null || seg.samples < minSegmentSamples) continue;
      if (seg.deltaM.abs() < notableDeltaM) continue;
      tones[p.index] = _toneFor(seg);
    }

    // 弯心锚点：投影点里进度离 apex 最近者。
    var bestIdx = -1;
    var bestDist = double.infinity;
    for (final p in projected) {
      var dist = (p.progress - d.apexProgress).abs();
      if (dist > 0.5) dist = 1.0 - dist;
      if (dist < bestDist) {
        bestDist = dist;
        bestIdx = p.index;
      }
    }
    if (bestIdx >= 0) {
      badges.add(
        (
          pointIndex: bestIdx,
          cornerIndex: d.cornerIndex,
          label: verdictLabel(d),
        ),
      );
    }
  }

  return CornerLineOverlay(
    pointTones: tones,
    badges: badges,
    hasRealBaseline: diagnoses.any((d) => d.baselineKind != 'centerline'),
  );
}

/// 判定档位 → 展示文案。低置信度返回空串，UI 只上色不判语。
String verdictLabel(CornerLineDiagnosis d) {
  if (d.confidence < minConfidence) return '';
  switch (d.verdict) {
    case CornerLineVerdict.tighter:
      return '进弯收紧';
    case CornerLineVerdict.looser:
      return '进弯偏松';
    case CornerLineVerdict.wideExit:
      return '出弯走大';
    case CornerLineVerdict.pushWide:
      return '推头迹象';
    case CornerLineVerdict.neutral:
      return '';
  }
}
