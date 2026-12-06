import 'dart:math' as math;

import 'corner_analysis.dart';
import 'models.dart';

/// 弯道损失归因（方案 A）。
///
/// 纯本地规则：把分析圈与参照圈按距离对齐，逐弯比较
/// 刹车点（速度峰值 → 弯心）、入弯 / 弯心 / 出弯速度与弯心横向偏移，
/// 再用累计得失曲线（delta = 分析圈 − 参照圈）切出该弯的净损失。
///
/// 诚实口径：
/// - 不接 OBD 刹车 / 油门信号时，刹车点只能由 GPS 速度曲线的
///   峰值位置近似，界面必须标注“GPS 估算”；
/// - 参照圈弯角按弯心距离就近匹配，匹配不上的弯不编造归因；
/// - 累计得失为 0（同一圈）时不产出归因，由界面提示换参照圈。
enum CornerLossCause {
  none,
  brakeEarly,
  brakeLate,
  entrySlow,
  apexSlow,
  lineOff,
  exitSlow,
}

/// 单个弯的损失与归因。
class CornerLoss {
  const CornerLoss({
    required this.corner,
    required this.referenceCorner,
    required this.lossMs,
    required this.entryDiffKmh,
    required this.minDiffKmh,
    required this.exitDiffKmh,
    required this.brakeZoneDeltaM,
    required this.lineOffsetM,
    required this.lineInside,
    required this.cause,
  });

  final CornerAnalysis corner;

  /// 就近匹配到的参照圈弯角；null 表示没有可比的弯。
  final CornerAnalysis? referenceCorner;

  /// 该弯净损失：分析圈 − 参照圈（正 = 慢，毫秒）。
  final double lossMs;

  /// 以下差值均为 分析圈 − 参照圈（正 = 更快 / 更晚 / 更靠内）。
  final double entryDiffKmh;
  final double minDiffKmh;
  final double exitDiffKmh;

  /// 刹车区间变化（米）：正 = 分析圈刹车更早（峰值点离弯心更远）。
  final double brakeZoneDeltaM;

  /// 弯心横向偏移绝对值（米），与参照圈弯心比较。
  final double lineOffsetM;

  /// 分析圈弯心是否偏向弯内（true = 切弯，false = 外抛）。
  final bool lineInside;

  final CornerLossCause cause;

  bool get hasReference => referenceCorner != null;
}

/// 分段类型：弯段 / 直道段 / 起点到首弯 / 末弯到终点。
enum SegmentKind { corner, straight, leadIn, runOut }

/// 分段账本的一行（方案 B 的摘要视图数据）。
class SegmentLoss {
  const SegmentLoss({
    required this.kind,
    required this.fromCornerNo,
    required this.toCornerNo,
    required this.startM,
    required this.endM,
    required this.lossMs,
    required this.worstAtM,
    required this.worstSpeedDiffKmh,
  });

  final SegmentKind kind;

  /// 弯段为当前弯号；直道段为两侧弯号（首尾段可能缺一侧）。
  final int? fromCornerNo;
  final int? toCornerNo;

  final double startM;
  final double endM;

  /// 该段净损失（分析圈 − 参照圈，正 = 慢，毫秒）。
  final double lossMs;

  /// 该段内累计得失恶化最快的位置（米）。
  final double worstAtM;

  /// 最伤点的速度差（分析圈 − 参照圈，km/h）。
  final double worstSpeedDiffKmh;

  double get lengthM => math.max(0, endM - startM);
}

/// 归因报告。
class CornerLossReport {
  const CornerLossReport({
    required this.corners,
    required this.segments,
    required this.totalLossMs,
    required this.cornerLossMs,
    required this.matchedCount,
  });

  /// 全部识别到的弯，按损失从大到小排序。
  final List<CornerLoss> corners;

  /// 全部分段（直道 + 弯段），按损失从大到小排序。
  final List<SegmentLoss> segments;

  /// 整圈累计损失（毫秒），正 = 分析圈慢。
  final double totalLossMs;

  /// 弯段正损失合计（毫秒）。
  final double cornerLossMs;

  /// 成功匹配到参照弯的数量。
  final int matchedCount;
}

/// 生成弯道损失归因与分段账本。
///
/// [deltaMs] 为分析圈各点相对参照圈的累计用时差（毫秒，正 = 慢），
/// 长度应与 [selPoints] 一致；为空时全按 0 处理。
CornerLossReport buildCornerLossReport({
  required List<TrackPoint> selPoints,
  required List<double> selDistances,
  required List<CornerAnalysis> selCorners,
  required List<TrackPoint> refPoints,
  required List<double> refDistances,
  required List<CornerAnalysis> refCorners,
  required List<double> deltaMs,
}) {
  final corners = <CornerLoss>[];
  for (final c in selCorners) {
    final ref = _matchReferenceCorner(c, refCorners);
    // 净损失：入弯 → 出弯的累计差变化。
    final lossMs = _deltaAt(
          selDistances,
          deltaMs,
          _exitDistance(selDistances, c),
        ) -
        _deltaAt(selDistances, deltaMs, _entryDistance(selDistances, c));
    if (!lossMs.isFinite) continue;

    final entryDiff = ref == null ? 0.0 : c.entryKmh - ref.entryKmh;
    final minDiff = ref == null ? 0.0 : c.minKmh - ref.minKmh;
    final exitDiff = ref == null ? 0.0 : c.exitKmh - ref.exitKmh;
    final brakeDelta =
        ref == null ? 0.0 : _brakeZoneM(selPoints, selDistances, c) -
            _brakeZoneM(refPoints, refDistances, ref);
    final offset = ref == null
        ? 0.0
        : _lineOffsetM(selPoints[c.apexIndex], refPoints, ref);
    final cross = ref == null
        ? 0.0
        : _lineOffsetSignedM(selPoints[c.apexIndex], refPoints, ref);
    final inside = ref == null
        ? false
        : (c.direction == CornerDirection.right ? cross > 0 : cross < 0);

    corners.add(
      CornerLoss(
        corner: c,
        referenceCorner: ref,
        lossMs: lossMs,
        entryDiffKmh: entryDiff,
        minDiffKmh: minDiff,
        exitDiffKmh: exitDiff,
        brakeZoneDeltaM: brakeDelta,
        lineOffsetM: offset,
        lineInside: inside,
        cause: _causeOf(
          lossMs: lossMs,
          brakeDeltaM: brakeDelta,
          entryDiffKmh: entryDiff,
          minDiffKmh: minDiff,
          exitDiffKmh: exitDiff,
          lineOffsetM: offset,
        ),
      ),
    );
  }
  corners.sort((a, b) => b.lossMs.compareTo(a.lossMs));

  final segments = _buildSegments(
    selPoints: selPoints,
    selDistances: selDistances,
    selCorners: selCorners,
    refPoints: refPoints,
    refDistances: refDistances,
    deltaMs: deltaMs,
  );
  segments.sort((a, b) => b.lossMs.compareTo(a.lossMs));

  final cornerLossMs = segments
      .where((s) => s.kind == SegmentKind.corner && s.lossMs > 0)
      .fold<double>(0, (a, s) => a + s.lossMs);
  final totalLossMs = deltaMs.isEmpty ? 0.0 : deltaMs.last;

  return CornerLossReport(
    corners: corners,
    segments: segments,
    totalLossMs: totalLossMs,
    cornerLossMs: cornerLossMs,
    matchedCount: corners.where((c) => c.hasReference).length,
  );
}

/// 参照圈弯角匹配：按弯心距离就近，超出“60m 或 0.6 倍弯长”不匹配。
CornerAnalysis? _matchReferenceCorner(
  CornerAnalysis sel,
  List<CornerAnalysis> refs,
) {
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

double _entryDistance(List<double> dists, CornerAnalysis c) =>
    dists[c.entryIndex.clamp(0, dists.length - 1)];

double _exitDistance(List<double> dists, CornerAnalysis c) =>
    dists[c.exitIndex.clamp(0, dists.length - 1)];

/// 累计得失曲线在距离 [d] 处的线性插值（正 = 慢）。
double _deltaAt(List<double> dists, List<double> delta, double d) {
  if (delta.isEmpty) return 0;
  if (d <= 0) return delta.first;
  if (d >= dists.last) return delta.last;
  for (var i = 1; i < dists.length && i < delta.length; i++) {
    if (dists[i] >= d) {
      final span = dists[i] - dists[i - 1];
      if (span <= 0) return delta[i];
      final t = ((d - dists[i - 1]) / span).clamp(0.0, 1.0);
      return delta[i - 1] + (delta[i] - delta[i - 1]) * t;
    }
  }
  return delta.last;
}

/// 速度（km/h）在距离 [d] 处的线性插值。
double _speedAt(List<TrackPoint> pts, List<double> dists, double d) {
  if (pts.isEmpty) return 0;
  if (d <= 0) return pts.first.speed * 3.6;
  if (d >= dists.last) return pts.last.speed * 3.6;
  for (var i = 1; i < dists.length; i++) {
    if (dists[i] >= d) {
      final span = dists[i] - dists[i - 1];
      if (span <= 0) return pts[i].speed * 3.6;
      final t = ((d - dists[i - 1]) / span).clamp(0.0, 1.0);
      final a = pts[i - 1].speed * 3.6;
      final b = pts[i].speed * 3.6;
      return a + (b - a) * t;
    }
  }
  return pts.last.speed * 3.6;
}

/// 刹车区间（米）：弯心前速度峰值点 → 弯心的距离。
///
/// GPS 速度有噪声，取弯心前 30 个采样点（1Hz 约 30s）内的峰值；
/// 峰值平台取更早的点，避免把低速抖动当成峰值。仅作近似，不冒充
/// OBD 刹车信号。
double _brakeZoneM(
  List<TrackPoint> pts,
  List<double> dists,
  CornerAnalysis c,
) {
  final apex = c.apexIndex;
  if (apex <= 0 || apex >= pts.length) return 0;
  final from = math.max(0, apex - 30);
  var peak = from;
  for (var i = from; i <= apex; i++) {
    if (pts[i].speed > pts[peak].speed + 0.05) peak = i;
  }
  final apexD = dists[apex];
  return math.max(0, apexD - dists[peak]);
}

/// 弯心相对参照弯心的横向偏移（有符号，米；右为正）。
double _lineOffsetSignedM(
  TrackPoint selApex,
  List<TrackPoint> refPts,
  CornerAnalysis ref,
) {
  if (refPts.length < 2) return 0;
  final i = ref.apexIndex.clamp(0, refPts.length - 1);
  final a = refPts[math.max(0, i - 1)];
  final b = refPts[math.min(refPts.length - 1, i + 1)];
  final cosLat = math.cos(refPts[i].lat * math.pi / 180);
  final hx = (b.lon - a.lon) * 111320 * cosLat;
  final hy = (b.lat - a.lat) * 110540;
  final len = math.sqrt(hx * hx + hy * hy);
  if (len < 1) return 0;
  final ux = hx / len;
  final uy = hy / len;
  final sx = (selApex.lon - refPts[i].lon) * 111320 * cosLat;
  final sy = (selApex.lat - refPts[i].lat) * 110540;
  return sx * uy - sy * ux;
}

double _lineOffsetM(
  TrackPoint selApex,
  List<TrackPoint> refPts,
  CornerAnalysis ref,
) => _lineOffsetSignedM(selApex, refPts, ref).abs();

/// 主因判定：按损失量级给各候选加权，取最大者。
///
/// 阈值避免把 GPS 噪声写成结论；净损失 <= 0（该弯更快）时不再归因。
CornerLossCause _causeOf({
  required double lossMs,
  required double brakeDeltaM,
  required double entryDiffKmh,
  required double minDiffKmh,
  required double exitDiffKmh,
  required double lineOffsetM,
}) {
  if (lossMs <= 0) return CornerLossCause.none;
  var best = CornerLossCause.none;
  var weight = 0.0;
  void consider(CornerLossCause c, double w) {
    if (w > weight) {
      weight = w;
      best = c;
    }
  }

  if (brakeDeltaM >= 10) consider(CornerLossCause.brakeEarly, brakeDeltaM / 12);
  if (brakeDeltaM <= -10) {
    consider(CornerLossCause.brakeLate, -brakeDeltaM / 20);
  }
  if (entryDiffKmh <= -3) {
    consider(CornerLossCause.entrySlow, -entryDiffKmh / 6);
  }
  if (minDiffKmh <= -3) {
    consider(CornerLossCause.apexSlow, -minDiffKmh / 6);
  }
  if (exitDiffKmh <= -3) {
    consider(CornerLossCause.exitSlow, -exitDiffKmh / 8);
  }
  if (lineOffsetM >= 2) consider(CornerLossCause.lineOff, lineOffsetM / 3);
  return best;
}

/// 分段账本：按弯角边界切成 弯段 / 直道段，逐段读取累计得失。
List<SegmentLoss> _buildSegments({
  required List<TrackPoint> selPoints,
  required List<double> selDistances,
  required List<CornerAnalysis> selCorners,
  required List<TrackPoint> refPoints,
  required List<double> refDistances,
  required List<double> deltaMs,
}) {
  if (selDistances.length < 2) return const [];
  final total = selDistances.last;
  final sorted = [...selCorners]
    ..sort((a, b) => a.entryIndex.compareTo(b.entryIndex));
  final ranges = <({int? from, int? to, SegmentKind kind, double s, double e})>[];
  var cursor = 0.0;
  for (var i = 0; i < sorted.length; i++) {
    final c = sorted[i];
    final s = _entryDistance(selDistances, c);
    final e = math.min(total, _exitDistance(selDistances, c));
    if (s > cursor + 2) {
      ranges.add((
        from: i > 0 ? sorted[i - 1].index : null,
        to: c.index,
        kind: i == 0 ? SegmentKind.leadIn : SegmentKind.straight,
        s: cursor,
        e: s,
      ));
    }
    if (e > s) {
      ranges.add((
        from: c.index,
        to: c.index,
        kind: SegmentKind.corner,
        s: s,
        e: e,
      ));
      cursor = math.max(cursor, e);
    }
  }
  if (total > cursor + 2) {
    ranges.add((
      from: sorted.isEmpty ? null : sorted.last.index,
      to: null,
      kind: SegmentKind.runOut,
      s: cursor,
      e: total,
    ));
  }

  return [
    for (final r in ranges)
      _segmentLoss(
        kind: r.kind,
        fromCornerNo: r.from,
        toCornerNo: r.to,
        startM: r.s,
        endM: r.e,
        selPoints: selPoints,
        selDistances: selDistances,
        refPoints: refPoints,
        refDistances: refDistances,
        deltaMs: deltaMs,
      ),
  ];
}

SegmentLoss _segmentLoss({
  required SegmentKind kind,
  required int? fromCornerNo,
  required int? toCornerNo,
  required double startM,
  required double endM,
  required List<TrackPoint> selPoints,
  required List<double> selDistances,
  required List<TrackPoint> refPoints,
  required List<double> refDistances,
  required List<double> deltaMs,
}) {
  var worstAt = startM;
  var worstDiff = 0.0;
  var worstSlope = double.negativeInfinity;
  for (var i = 1; i < selDistances.length && i < deltaMs.length; i++) {
    final d = selDistances[i];
    if (d < startM || d > endM) continue;
    final span = d - selDistances[i - 1];
    if (span <= 0) continue;
    final slope = (deltaMs[i] - deltaMs[i - 1]) / span;
    if (slope > worstSlope) {
      worstSlope = slope;
      worstAt = d;
      worstDiff = _speedAt(selPoints, selDistances, d) -
          _speedAt(refPoints, refDistances, d);
    }
  }
  return SegmentLoss(
    kind: kind,
    fromCornerNo: fromCornerNo,
    toCornerNo: toCornerNo,
    startM: startM,
    endM: endM,
    lossMs: _deltaAt(selDistances, deltaMs, endM) -
        _deltaAt(selDistances, deltaMs, startM),
    worstAtM: worstAt,
    worstSpeedDiffKmh: worstDiff,
  );
}
