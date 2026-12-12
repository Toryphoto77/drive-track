/// 驾驶评估（VDE 风格的「冠军教练」扩展层）。
///
/// 思路参考「用冠军车手的数据当私人教练」这类做法，但**不套用别人的
/// 物理参数、不编绝对分数**：全部指标都从本机实测轨迹算出来，并且
/// 只做两种比较——
/// 1. **和自己比**：同一个弯，你本场跑过的最好那一次是哪一圈、多少秒，
///    这一圈差多少毫秒（「把每段都拼成你最好的一次」= 你的理论圈）；
/// 2. **和本场上限比**：本圈实际用出的抓地（合成 G）上限是多少，某个弯
///    只用了其中的百分之几 —— 归一化的分母是你自己跑出来的，不是凭空的。
///
/// 因此界面必须写清口径：分数是「本场相对」，不是「冠军标准 ABS 分」。
/// 数据不足（只有一圈、没识别到弯、G 值只有 GPS 估算）一律直说，不凑数。
library;

import 'dart:math' as math;

import 'corner_analysis.dart';
import 'models.dart';

const double _kG = 9.80665;

/// 一圈的实测点 + 弯角识别结果（跨圈比「同弯最好成绩」用）。
class LapCorners {
  const LapCorners({
    required this.lapNumber,
    required this.points,
    required this.corners,
    required this.durationMs,
  });

  final int lapNumber;
  final List<TrackPoint> points;
  final List<CornerAnalysis> corners;
  final double durationMs;
}

/// 单弯技术画像。
class CornerTechnique {
  const CornerTechnique({
    required this.cornerNo,
    required this.direction,
    required this.timeMs,
    required this.entryMs,
    required this.exitMs,
    required this.potentialMs,
    required this.gripUsePct,
    required this.apexKmh,
    required this.exitAccelG,
    required this.brakeZoneM,
    required this.brakeDecelG,
    required this.smoothnessPct,
    required this.gradeScore,
    this.bestMs,
    this.bestLapNumber,
    this.apexGapKmh,
    this.gpsEstimated = false,
  });

  /// 弯号（按本圈出现顺序，1 开始）。
  final int cornerNo;
  final CornerDirection direction;

  /// 本圈这个弯（入弯点 → 出弯点）的实测耗时。
  final double timeMs;

  /// 入弯 / 出弯点在**本圈切片内**的相对毫秒：点一下这一行就能把
  /// 回放和视频跳到这个弯的入口。
  final double entryMs;
  final double exitMs;

  /// 本场同弯最好的一次耗时；null = 没有可比的其它圈。
  final double? bestMs;

  /// 那个最好成绩出自第几圈。
  final int? bestLapNumber;

  /// 可省毫秒（本圈 − 本场最好；>= 0）。0 = 这弯已经是本场最好。
  final double potentialMs;

  /// 抓地利用度（%）：该弯合成 G 峰值 ÷ 本圈实际用出的 G 上限。
  final double gripUsePct;

  final double apexKmh;

  /// 弯心速度与本场同弯最好那次的差（正 = 你更快）。
  final double? apexGapKmh;

  /// 出弯段平均纵向加速度（g，正 = 加速）。
  final double exitAccelG;

  /// 刹车段长度（米）：从速度峰值点到弯心。
  final double brakeZoneM;

  /// 刹车段平均减速度（g，正数）。
  final double brakeDecelG;

  /// 转向平滑度在本圈各弯中的百分位（100 = 最顺）。
  final double smoothnessPct;

  /// 综合分（0~100，本场相对）：抓地 40% + 弯心 30% + 出弯 20% + 平滑 10%。
  final double gradeScore;

  /// G 值来源是否 GPS 估算（true = 未标定 IMU，界面要标注）。
  final bool gpsEstimated;

  String get grade => gradeOf(gradeScore);
}

/// 分数 → 等级字母（本场相对，不是绝对水平）。
String gradeOf(double score) {
  if (score >= 85) return 'A';
  if (score >= 70) return 'B';
  if (score >= 50) return 'C';
  return 'D';
}

/// 整圈驾驶评估结果。
class DriverEvaluation {
  const DriverEvaluation({
    required this.lapMs,
    required this.theoreticalMs,
    required this.potentialMs,
    required this.gripUsePct,
    required this.apexPct,
    required this.exitPct,
    required this.smoothPct,
    required this.gradeScore,
    required this.corners,
    required this.gripCapG,
    required this.gpsEstimated,
    required this.limitations,
  });

  /// 本圈实测用时（毫秒）。
  final double lapMs;

  /// 理论圈：每个弯都跑成自己本场最好的那一次（不是别人的圈）。
  final double theoreticalMs;

  /// 理论可省毫秒 = lapMs − theoreticalMs（>= 0）。
  final double potentialMs;

  /// 全圈平均抓地利用度（%）、弯心达成率（%）、出弯达成率（%）、平滑百分位。
  final double gripUsePct;
  final double apexPct;
  final double exitPct;
  final double smoothPct;

  /// 综合分（0~100，本场相对）。
  final double gradeScore;

  /// 按可省毫秒降序排好的逐弯画像。
  final List<CornerTechnique> corners;

  /// 本圈实际用出的合成 G 上限（本圈 G 值的 95 分位，g）。
  final double gripCapG;

  /// G 值是否只能靠 GPS 估算（未接标定 IMU）。
  final bool gpsEstimated;

  /// 数据不足说明（界面原样展示）。
  final List<String> limitations;

  bool get isEmpty => corners.isEmpty;

  /// 综合等级字母（本场相对）。
  String get grade => gradeOf(gradeScore);

  /// 最该先改的几个弯（可省毫秒 > 0 的取前 [n] 个）。
  List<CornerTechnique> topFocus([int n = 3]) {
    final gains = corners.where((c) => c.potentialMs > 0).toList();
    return gains.length <= n ? gains : gains.sublist(0, n);
  }
}

/// 合成 G 序列（g）。标定点取实测 longG/latG；未标定点按
/// 纵向 dv/dt + 横向 v·ω 估算（与 corner_analysis 的口径一致），
/// 两者都没有则跳过该点。返回同长度数组，无效点为 NaN。
List<double> driverCombinedG(List<TrackPoint> pts) {
  final n = pts.length;
  final out = List<double>.filled(n, double.nan);
  if (n == 0) return out;
  for (var i = 0; i < n; i++) {
    final p = pts[i];
    double lat = double.nan;
    double lng = double.nan;
    if (p.calibrated && p.latG.isFinite) lat = p.latG.abs();
    if (p.calibrated && p.longG.isFinite) lng = p.longG.abs();
    if (!p.calibrated) {
      if (i > 0 && i < n - 1) {
        final dt = (pts[i + 1].timeMs - pts[i - 1].timeMs) / 1000.0;
        if (dt > 0) {
          var dTheta = (pts[i + 1].bearing - pts[i - 1].bearing) * math.pi / 180.0;
          while (dTheta > math.pi) {
            dTheta -= 2 * math.pi;
          }
          while (dTheta < -math.pi) {
            dTheta += 2 * math.pi;
          }
          lat = (p.speed * dTheta / dt).abs() / _kG;
        }
      }
      if (i > 0) {
        final dt = (p.timeMs - pts[i - 1].timeMs) / 1000.0;
        if (dt > 0) {
          lng = ((p.speed - pts[i - 1].speed) / dt).abs() / _kG;
        }
      }
    }
    if (!lat.isFinite && !lng.isFinite) continue;
    final a = lat.isFinite ? lat : 0.0;
    final b = lng.isFinite ? lng : 0.0;
    out[i] = math.sqrt(a * a + b * b);
  }
  return out;
}

/// 百分位（[p] 取 0~1）：用于「本圈 G 上限」这类稳健最大值。
double percentileOf(List<double> values, double p) {
  final v = values.where((x) => x.isFinite).toList()..sort();
  if (v.isEmpty) return double.nan;
  if (v.length == 1) return v.first;
  final idx = ((v.length - 1) * p.clamp(0.0, 1.0)).round();
  return v[idx];
}

/// 生成整圈驾驶评估。
///
/// [analyzed] 是被评估的那一圈；[session] 是本场其它圈（可含分析圈本身，
/// 会被自动排除在「最好成绩」之外）。
DriverEvaluation buildDriverEvaluation({
  required LapCorners analyzed,
  required List<LapCorners> session,
  int maxSessionLaps = 24,
}) {
  final limitations = <String>[];
  final pts = analyzed.points;
  final corners = analyzed.corners;

  if (pts.length < 5 || corners.isEmpty) {
    return DriverEvaluation(
      lapMs: analyzed.durationMs,
      theoreticalMs: analyzed.durationMs,
      potentialMs: 0,
      gripUsePct: 0,
      apexPct: 0,
      exitPct: 0,
      smoothPct: 0,
      gradeScore: 0,
      corners: const [],
      gripCapG: 0,
      gpsEstimated: false,
      limitations: [
        pts.length < 5 ? '轨迹点太少，无法评估。' : '这一圈没有识别到弯道，未做逐弯评估。',
      ],
    );
  }

  final dists = _cumulativeDistances(pts);
  final gSeries = driverCombinedG(pts);
  final cap = percentileOf(gSeries, 0.95);
  // 未标定 IMU 时 G 值只是 GPS 估算，界面要标注「仅供参考」。
  final gpsEstimated = !pts.any((p) => p.calibrated);
  if (gpsEstimated) {
    limitations.add('未标定 IMU：这里的抓地 / 刹车 / 出弯 G 值由 GPS 速度与航向估算，仅供参考。');
  }

  // 本场其它圈的同弯最好成绩。
  final others = session
      .where((l) => l.lapNumber != analyzed.lapNumber && l.points.length >= 5)
      .take(maxSessionLaps)
      .toList();
  if (others.isEmpty) {
    limitations.add('本场只有这一圈可比：暂时只能给「本圈相对」的画像，跨圈潜力要等第二圈。');
  }

  // 平滑度先算原始值（横向 G 抖动），再在本圈内部排百分位。
  final rawSmooth = <int, double>{};
  for (final c in corners) {
    rawSmooth[c.index] = _lateralJerk(pts, c);
  }
  final smoothRank = <int, double>{};
  final sortedBySmooth = rawSmooth.entries.toList()
    ..sort((a, b) => a.value.compareTo(b.value));
  for (var i = 0; i < sortedBySmooth.length; i++) {
    smoothRank[sortedBySmooth[i].key] = sortedBySmooth.length == 1
        ? 100
        : (sortedBySmooth.length - 1 - i) /
            (sortedBySmooth.length - 1) *
            100;
  }

  final techniques = <CornerTechnique>[];
  var exitAccelMax = 0.0;
  for (final c in corners) {
    final entry = c.entryIndex.clamp(0, pts.length - 1);
    final apex = c.apexIndex.clamp(0, pts.length - 1);
    final exit = c.exitIndex.clamp(0, pts.length - 1);
    final timeMs = (pts[exit].timeMs - pts[entry].timeMs).toDouble();
    final entryMs = (pts[entry].timeMs - pts.first.timeMs).toDouble();
    final exitMs = (pts[exit].timeMs - pts.first.timeMs).toDouble();

    // 抓地：弯内（入弯→出弯）合成 G 峰值 / 本圈上限。
    var peakG = 0.0;
    for (var i = entry; i <= exit && i < gSeries.length; i++) {
      final g = gSeries[i];
      if (g.isFinite && g > peakG) peakG = g;
    }
    final gripUse = cap.isFinite && cap > 0.05
        ? (peakG / cap * 100).clamp(0.0, 100.0)
        : 0.0;

    // 刹车段：弯心往回找速度峰值点（最多 400m），给出长度与平均减速度。
    var peakIdx = entry;
    var vMax = pts[entry].speed;
    final apexDist = dists[apex];
    for (var i = entry; i >= 0 && i >= entry - 400; i--) {
      final d = apexDist - dists[i];
      if (d > 400) break;
      if (pts[i].speed > vMax) {
        vMax = pts[i].speed;
        peakIdx = i;
      }
    }
    final brakeM = math.max(0.0, apexDist - dists[peakIdx]);
    final vApex = pts[apex].speed;
    final brakeG = brakeM > 1 &&
            vMax.isFinite &&
            vApex.isFinite &&
            vMax > vApex
        ? (vMax * vMax - vApex * vApex) / (2 * brakeM) / _kG
        : 0.0;

    // 出弯：弯心 → 出弯点的平均纵向加速度（g）。
    final exitM = math.max(0.0, dists[exit] - apexDist);
    final vExit = pts[exit].speed;
    final exitG = exitM > 1 && vExit.isFinite && vApex.isFinite && vExit > vApex
        ? (vExit * vExit - vApex * vApex) / (2 * exitM) / _kG
        : 0.0;
    if (exitG > exitAccelMax) exitAccelMax = exitG;

    // 跨圈同弯最好成绩（按弯心距离就近匹配，容差与弯道归因一致）。
    double? bestMs;
    int? bestLap;
    double? bestApex;
    for (final l in others) {
      final ref = _matchCorner(c, l.corners);
      if (ref == null) continue;
      final re = ref.entryIndex.clamp(0, l.points.length - 1);
      final rx = ref.exitIndex.clamp(0, l.points.length - 1);
      final ms = (l.points[rx].timeMs - l.points[re].timeMs).toDouble();
      if (ms <= 0) continue;
      if (bestMs == null || ms < bestMs) {
        bestMs = ms;
        bestLap = l.lapNumber;
      }
      if (bestApex == null || ref.apexKmh > bestApex) bestApex = ref.apexKmh;
    }
    final potential = bestMs == null ? 0.0 : math.max(0.0, timeMs - bestMs);

    techniques.add(
      CornerTechnique(
        cornerNo: c.index,
        direction: c.direction,
        timeMs: timeMs,
        entryMs: entryMs,
        exitMs: exitMs,
        bestMs: bestMs,
        bestLapNumber: bestLap,
        potentialMs: potential,
        gripUsePct: gripUse,
        apexKmh: c.apexKmh,
        apexGapKmh: bestApex == null ? null : c.apexKmh - bestApex,
        exitAccelG: exitG,
        brakeZoneM: brakeM,
        brakeDecelG: brakeG,
        smoothnessPct: smoothRank[c.index] ?? 0,
        gradeScore: 0,
        gpsEstimated: gpsEstimated,
      ),
    );
  }

  // 达成率：弯心 vs 本场同弯最好；出弯 G vs 本圈最强的弯。
  // 达成率用 0~1 的比值，由 _ratioPct 统一换算成百分数（别再乘 100）。
  final apexPct = _ratioPct([
    for (final t in techniques)
      if (t.apexGapKmh != null && t.apexKmh > 0)
        (t.apexKmh - math.max(0.0, t.apexGapKmh!)) / t.apexKmh,
  ]);
  final exitPct = exitAccelMax > 0.01
      ? (techniques.isEmpty
          ? 0.0
          : (techniques.fold<double>(0, (a, t) => a + t.exitAccelG) /
                  techniques.length /
                  exitAccelMax *
                  100)
              .clamp(0.0, 100.0))
      : 0.0;
  final gripPct = _mean([for (final t in techniques) t.gripUsePct]);
  final smoothPct = _mean([for (final t in techniques) t.smoothnessPct]);

  // 逐弯综合分：抓地 40% + 弯心达成 30% + 出弯 20% + 平滑 10%。
  final scored = <CornerTechnique>[];
  for (final t in techniques) {
    final apexPart = t.apexGapKmh == null
        ? apexPct
        : ((t.apexKmh - math.max(0.0, t.apexGapKmh!)) / t.apexKmh * 100)
            .clamp(0.0, 100.0);
    final exitPart = exitAccelMax > 0.01
        ? (t.exitAccelG / exitAccelMax * 100).clamp(0.0, 100.0)
        : 0.0;
    final score = (0.40 * t.gripUsePct +
            0.30 * apexPart +
            0.20 * exitPart +
            0.10 * t.smoothnessPct)
        .clamp(0.0, 100.0);
    scored.add(
      CornerTechnique(
        cornerNo: t.cornerNo,
        direction: t.direction,
        timeMs: t.timeMs,
        entryMs: t.entryMs,
        exitMs: t.exitMs,
        bestMs: t.bestMs,
        bestLapNumber: t.bestLapNumber,
        potentialMs: t.potentialMs,
        gripUsePct: t.gripUsePct,
        apexKmh: t.apexKmh,
        apexGapKmh: t.apexGapKmh,
        exitAccelG: t.exitAccelG,
        brakeZoneM: t.brakeZoneM,
        brakeDecelG: t.brakeDecelG,
        smoothnessPct: t.smoothnessPct,
        gradeScore: score,
        gpsEstimated: t.gpsEstimated,
      ),
    );
  }
  scored.sort((a, b) => b.potentialMs.compareTo(a.potentialMs));

  final totalPotential = scored.fold<double>(0, (a, t) => a + t.potentialMs);
  final lapMs = analyzed.durationMs > 0
      ? analyzed.durationMs
      : (pts.last.timeMs - pts.first.timeMs).toDouble();
  final overall = (0.40 * gripPct +
          0.30 * apexPct +
          0.20 * exitPct +
          0.10 * smoothPct)
      .clamp(0.0, 100.0);
  if (totalPotential <= 0 && others.isNotEmpty) {
    limitations.add('每个弯都已是本场最好的一次：想再快，需要改车、改走线或接 OBD 看更细的输入。');
  }

  return DriverEvaluation(
    lapMs: lapMs,
    theoreticalMs: math.max(0.0, lapMs - totalPotential),
    potentialMs: totalPotential,
    gripUsePct: gripPct,
    apexPct: apexPct,
    exitPct: exitPct,
    smoothPct: smoothPct,
    gradeScore: overall,
    corners: scored,
    gripCapG: cap.isFinite ? cap : 0,
    gpsEstimated: gpsEstimated,
    limitations: limitations,
  );
}

CornerAnalysis? _matchCorner(CornerAnalysis sel, List<CornerAnalysis> refs) {
  if (refs.isEmpty) return null;
  final tolerance = math.max(60.0, sel.lengthM * 0.6);
  CornerAnalysis? best;
  var bestGap = double.infinity;
  for (final r in refs) {
    final gap = (r.apexDistanceM - sel.apexDistanceM).abs();
    if (gap < bestGap) {
      bestGap = gap;
      best = r;
    }
  }
  return bestGap <= tolerance ? best : null;
}

/// 弯内横向 G 抖动：相邻点 |ΔlatG| 按 100ms 归一化的均值（越小越顺）。
double _lateralJerk(List<TrackPoint> pts, CornerAnalysis c) {
  final a = c.entryIndex.clamp(0, pts.length - 1);
  final b = c.exitIndex.clamp(0, pts.length - 1);
  if (b <= a + 1) return 0;
  var sum = 0.0;
  var n = 0;
  for (var i = a + 1; i <= b; i++) {
    final dt = (pts[i].timeMs - pts[i - 1].timeMs) / 1000.0;
    if (dt <= 0) continue;
    final d = (pts[i].latG - pts[i - 1].latG).abs() / (dt / 0.1);
    if (!d.isFinite) continue;
    sum += d;
    n++;
  }
  return n == 0 ? 0 : sum / n;
}

List<double> _cumulativeDistances(List<TrackPoint> pts) {
  final out = List<double>.filled(pts.length, 0);
  for (var i = 1; i < pts.length; i++) {
    out[i] = out[i - 1] + _haversineM(
      pts[i - 1].lat,
      pts[i - 1].lon,
      pts[i].lat,
      pts[i].lon,
    );
  }
  return out;
}

double _haversineM(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  final dLat = (lat2 - lat1) * math.pi / 180.0;
  final dLon = (lon2 - lon1) * math.pi / 180.0;
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1 * math.pi / 180.0) *
          math.cos(lat2 * math.pi / 180.0) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return 2 * r * math.atan2(math.sqrt(a), math.sqrt(1 - a));
}

double _mean(List<double> v) {
  final f = v.where((x) => x.isFinite).toList();
  if (f.isEmpty) return 0;
  return f.fold<double>(0, (a, b) => a + b) / f.length;
}

/// 一组 0~1 的比值 → 平均值百分数（空返回 0）。
double _ratioPct(List<double> ratios) {
  final f = ratios.where((x) => x.isFinite && x >= 0).toList();
  if (f.isEmpty) return 0;
  final m = f.fold<double>(0, (a, b) => a + b) / f.length;
  return (m * 100).clamp(0.0, 100.0);
}
