/// 规则化圈速教练（方案 A 的“可解释建议”层）。
///
/// 输入全部来自本机实测：弯道损失归因（刹车点距离、弯心 / 出弯速度、
/// 走线偏移）、分段用时、整圈 delta，以及可选的 OBD 实测油门采样。
/// 输出 3~5 条结构化建议，文案由界面按中 / 英组装（本文件不拼中文，
/// 避免与双语界面耦合）。
///
/// 诚实口径：
/// - 没有参照圈、或参照圈与分析圈是同一圈 → 不产出任何逐弯结论，
///   只返回数据不足说明；
/// - 弯角匹配不上（report.matchedCount == 0）→ 只给整圈 / 分段建议；
/// - 未接 OBD 时不判断“全油门点”，并在说明里写清 GPS 只能近似刹车点；
/// - 每条建议都带数值依据，不写“多练练”这类无依据结论。
import 'corner_loss.dart';
import 'track_timing.dart';

/// 建议类型（界面据此组装文案与图标）。
enum CoachKind {
  /// 刹车点比参照圈早（米）。
  brakeEarly,

  /// 刹车点比参照圈晚，但仍在该弯损失（米）。
  brakeLate,

  /// 入弯速度低（km/h）。
  entrySlow,

  /// 最小弯心速度低（km/h）。
  apexSlow,

  /// 出弯速度低（km/h）。
  exitSlow,

  /// 弯心走线偏离参照圈（米）。
  lineOff,

  /// 某分段用时落后参照圈（毫秒）。
  sectorLoss,

  /// OBD 全油门时间占比低于参照圈（百分点）。
  throttleHabit,

  /// 整圈没有明显失分点（delta 很小）。
  lapPace,
}

/// 一条建议。
class CoachAdvice {
  const CoachAdvice({
    required this.kind,
    this.cornerNo,
    this.sectorIndex,
    this.value,
    this.lossMs,
    this.deltaMs,
    this.lossSharePct,
    this.weight = 0,
  });

  final CoachKind kind;

  /// 弯号（弯角类建议）。
  final int? cornerNo;

  /// 分段号（1 = S1；分段类建议）。
  final int? sectorIndex;

  /// 主数值：含义随 [kind]（米 / km/h / 百分点）。
  final double? value;

  /// 该弯 / 该段的净损失（毫秒，正 = 慢）。
  final double? lossMs;

  /// 整圈 delta（毫秒，正 = 慢）。
  final double? deltaMs;

  /// 该弯占全圈正损失的比例（0~100）。
  final double? lossSharePct;

  /// 排序权重（内部用，数值越大越靠前）。
  final double weight;
}

/// 教练报告。
class CoachReport {
  const CoachReport({required this.advices, required this.limitations});

  final List<CoachAdvice> advices;

  /// 数据不足说明（界面原样展示，不隐藏）。
  final List<String> limitations;

  bool get isEmpty => advices.isEmpty;
}

/// 单条建议的最小损失门槛（毫秒）：低于该值视为噪声，不单独出建议。
const double kCoachMinCornerLossMs = 250;

/// OBD 全油门判定阈值（油门百分比）。
const double kCoachFullThrottlePct = 95;

/// 生成建议。[obdSamples] 为行程的 OBD 实测采样（无则传空列表）。
CoachReport buildLapCoach({
  required CornerLossReport? report,
  required Lap? selected,
  required Lap? reference,
  required List<Lap> laps,
  required List<Map<String, dynamic>> obdSamples,
  int maxAdvices = 5,
}) {
  final limitations = <String>[];
  final advices = <CoachAdvice>[];

  if (selected == null || reference == null || selected.number == reference.number) {
    return const CoachReport(
      advices: [],
      limitations: ['需要选择一个与分析圈不同的参照圈，才能逐弯对比。'],
    );
  }

  final deltaMs =
      (selected.durationMs - reference.durationMs).toDouble();

  if (report != null && report.matchedCount > 0) {
    final positive = report.corners.where((c) => c.lossMs > 0).toList();
    final totalPositive = positive.fold<double>(0, (a, c) => a + c.lossMs);
    var used = 0;
    for (final c in positive) {
      if (used >= 3) break;
      if (c.lossMs < kCoachMinCornerLossMs) break;
      if (c.cause == CornerLossCause.none) continue;
      final share = totalPositive > 0 ? c.lossMs / totalPositive * 100 : null;
      final kind = _kindOf(c.cause);
      if (kind == null) continue;
      final value = switch (c.cause) {
        CornerLossCause.brakeEarly || CornerLossCause.brakeLate =>
          c.brakeZoneDeltaM.abs(),
        CornerLossCause.entrySlow => c.entryDiffKmh.abs(),
        CornerLossCause.apexSlow => c.minDiffKmh.abs(),
        CornerLossCause.exitSlow => c.exitDiffKmh.abs(),
        CornerLossCause.lineOff => c.lineOffsetM,
        CornerLossCause.none => 0.0,
      };
      advices.add(
        CoachAdvice(
          kind: kind,
          cornerNo: c.corner.index,
          value: value,
          lossMs: c.lossMs,
          deltaMs: deltaMs,
          lossSharePct: share,
          weight: c.lossMs,
        ),
      );
      used++;
    }
    if (advices.isEmpty) {
      limitations.add('逐弯对比没有单弯损失 ≥ ${kCoachMinCornerLossMs.toInt()}ms，本圈损失分散在小差值里。');
    }
  } else if (report == null) {
    limitations.add('缺少弯道归因数据，未做逐弯对比。');
  } else {
    limitations.add('参照圈弯角匹配不上（套圈 / 轨迹差异过大），未做逐弯对比。');
  }

  // 分段：落后最多的一段（≥ 250ms）。
  final sectorAdvice = _worstSector(selected, reference);
  if (sectorAdvice != null) {
    advices.add(
      CoachAdvice(
        kind: CoachKind.sectorLoss,
        sectorIndex: sectorAdvice.$1,
        value: sectorAdvice.$2.toDouble(),
        deltaMs: deltaMs,
        lossMs: sectorAdvice.$2.toDouble(),
        weight: sectorAdvice.$2.toDouble(),
      ),
    );
  } else if (selected.sectorsMs.length == reference.sectorsMs.length &&
      selected.sectorsMs.isNotEmpty) {
    limitations.add('各分段与参照圈的差都在 250ms 内，没有单段明显失分。');
  } else {
    limitations.add('分段数据不完整（段数不一致），未做分段对比。');
  }

  // OBD：全油门时间占比（只在两圈都有采样时判断）。
  final throttle = _throttleAdvice(obdSamples, selected, reference, deltaMs);
  if (throttle != null) {
    advices.add(throttle);
  } else {
    limitations.add('未接 OBD：刹车点由 GPS 速度峰值近似，全油门点无法判断。');
  }

  // 兜底：如果没有任何失分点但圈速仍慢，给一条整圈结论；否则给稳定圈结论。
  if (advices.isEmpty) {
    if (deltaMs.abs() <= 300) {
      advices.add(CoachAdvice(kind: CoachKind.lapPace, deltaMs: deltaMs));
      limitations.add('本圈与参照圈差距 ≤ 0.3s，没有可执行的单点改进建议。');
    } else {
      limitations.add('规则没有识别出可解释的失分点，本圈仍需更多数据（如 OBD / 更高频 GPS）。');
    }
  }

  advices.sort((a, b) => b.weight.compareTo(a.weight));
  final capped = advices.length > maxAdvices
      ? advices.sublist(0, maxAdvices)
      : advices;
  return CoachReport(advices: capped, limitations: limitations);
}

CoachKind? _kindOf(CornerLossCause cause) => switch (cause) {
  CornerLossCause.brakeEarly => CoachKind.brakeEarly,
  CornerLossCause.brakeLate => CoachKind.brakeLate,
  CornerLossCause.entrySlow => CoachKind.entrySlow,
  CornerLossCause.apexSlow => CoachKind.apexSlow,
  CornerLossCause.exitSlow => CoachKind.exitSlow,
  CornerLossCause.lineOff => CoachKind.lineOff,
  CornerLossCause.none => null,
};

/// 落后最多的分段（1-based 段号, 差值毫秒）；差值 < 250ms 或段数不一致返回 null。
(int, int)? _worstSector(Lap selected, Lap reference) {
  final a = selected.sectorsMs;
  final b = reference.sectorsMs;
  if (a.isEmpty || a.length != b.length) return null;
  var worstIdx = -1;
  var worstDiff = 0;
  for (var i = 0; i < a.length; i++) {
    final d = a[i] - b[i];
    if (d > worstDiff) {
      worstDiff = d;
      worstIdx = i;
    }
  }
  if (worstIdx < 0 || worstDiff < 250) return null;
  return (worstIdx + 1, worstDiff);
}

/// 两圈都有 OBD 采样时，比较全油门时间占比；差值 < 3 个百分点返回 null。
CoachAdvice? _throttleAdvice(
  List<Map<String, dynamic>> samples,
  Lap selected,
  Lap reference,
  double deltaMs,
) {
  final sel = _throttleShare(samples, selected);
  final ref = _throttleShare(samples, reference);
  if (sel == null || ref == null) return null;
  final diff = sel - ref; // 个百分点，负 = 本圈全油门更少
  if (diff.abs() < 3) return null;
  return CoachAdvice(
    kind: CoachKind.throttleHabit,
    value: diff,
    deltaMs: deltaMs,
    weight: diff.abs() * 10,
  );
}

/// 某圈内 OBD 油门 ≥ 阈值的采样占比（%）；该圈无采样返回 null。
double? _throttleShare(List<Map<String, dynamic>> samples, Lap lap) {
  var total = 0;
  var full = 0;
  for (final s in samples) {
    final t = (s['t'] as num?)?.toInt();
    final thr = (s['thr'] as num?)?.toDouble();
    if (t == null || thr == null) continue;
    if (t < lap.startMs || t > lap.endMs) continue;
    total++;
    if (thr >= kCoachFullThrottlePct) full++;
  }
  if (total < 10) return null;
  return full / total * 100;
}

/// 格式化秒（3 位小数），与圈速同一口径。
String coachSeconds(double ms) => (ms.abs() / 1000).toStringAsFixed(3);
