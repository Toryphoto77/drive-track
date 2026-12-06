import 'models.dart';
import 'recorder.dart';
import 'track_timing.dart';

/// 高光事件类型。
enum HighlightKind {
  hardBrake,      // 急刹（longG 明显负）
  hardAccel,      // 全油门（longG 明显正）
  fastestSector,  // 最快分段
  brokenPb,       // 破 PB
  ghostDeltaFlip, // ghost delta 翻转
}

/// 一条高光事件：时间 + 原因 + 强度 0-1。
class HighlightEvent {
  final int startMs;
  final int endMs;
  final HighlightKind kind;
  final double intensity;
  const HighlightEvent({
    required this.startMs,
    required this.endMs,
    required this.kind,
    required this.intensity,
  });

  String get label => switch (kind) {
    HighlightKind.hardBrake => '急刹',
    HighlightKind.hardAccel => '全油门',
    HighlightKind.fastestSector => '最快分段',
    HighlightKind.brokenPb => '破 PB',
    HighlightKind.ghostDeltaFlip => 'Ghost 翻转',
  };
}

/// 自动高光检测：纯函数，输入 TrackPoint 列表 + 可选圈 + ghost 数据，
/// 输出按强度排序的高光事件。核心算法独立封装，video_hud_page 和测试共用。
class HighlightDetector {
  HighlightDetector._();

  /// 急刹 / 全油门的 longG 阈值（可配置）。
  static const double kLongGThreshold = 0.5;

  /// ghost delta 翻转的时间阈值。
  static const int kGhostFlipMs = 1000;

  /// 相邻高光事件的合并间距（<2s 视为同一段）。
  static const int kMergeGapMs = 2000;

  /// 高光段的起止扩展。
  static const int kPadBeforeMs = 500;
  static const int kPadAfterMs = 1000;

  /// 核心入口：从 [tripPoints] 检测高光事件。
  ///
  /// - [tripPoints]：该 Trip 的全部 TrackPoint（用于检测急刹/全油门）
  /// - [laps]：可选的 Lap 列表（用于最快分段检测）
  /// - [bestLapMs]：该赛道的历史最快圈（用于破 PB 检测，可为 null）
  /// - [gHistory]：可选的 GSample 列表（同 recorder.gHistory 数据）
  /// - [ghostDeltas]：可选的 delta 时间序列（ghost 相关）
  /// - [topN]：返回 Top N 段高光（默认 6）
  static List<HighlightEvent> detect({
    required List<TrackPoint> tripPoints,
    List<Lap>? laps,
    int? bestLapMs,
    List<GSample>? gHistory,
    List<(int ms, double deltaMs)>? ghostDeltas,
    int topN = 6,
  }) {
    final raw = <HighlightEvent>[];

    // 1. 急刹 / 全油门：遍历 TrackPoint 的 longG
    raw.addAll(_detectByLongG(tripPoints));

    // 2. 最快分段：如果有 laps，找最快 sectorMs
    if (laps != null && laps.isNotEmpty) {
      raw.addAll(_detectFastestSectors(laps));

      // 3. 破 PB：如果知道 bestLapMs，对比最快圈
      if (bestLapMs != null) {
        raw.addAll(_detectBrokenPb(laps, bestLapMs));
      }
    }

    // 4. ghost delta 翻转
    if (ghostDeltas != null && ghostDeltas.length >= 2) {
      raw.addAll(_detectGhostFlips(ghostDeltas));
    }

    // 5. gHistory 辅助检测（如果有）：和 TrackPoint 同逻辑但实时性更强
    if (gHistory != null && gHistory.isNotEmpty && tripPoints.isEmpty) {
      raw.addAll(_detectByGsamples(gHistory));
    }

    // 合并相邻事件
    final merged = _mergeNearby(raw);

    // 按强度降序，取 topN（toList 避免不可变列表崩）
    final sorted = merged.toList()..sort((a, b) => b.intensity.compareTo(a.intensity));
    return sorted.take(topN).toList();
  }

  /// 从 TrackPoint 检测急刹 / 全油门。
  static List<HighlightEvent> _detectByLongG(List<TrackPoint> pts) {
    final result = <HighlightEvent>[];
    if (pts.isEmpty) return result;

    HighlightKind? curKind;
    int? startMs;
    int? lastValidMs;
    double peakG = 0;

    for (var i = 0; i < pts.length; i++) {
      final p = pts[i];
      final lg = p.longG;

      HighlightKind? kind;
      if (lg.abs() >= kLongGThreshold) {
        kind = lg < 0 ? HighlightKind.hardBrake : HighlightKind.hardAccel;
      }

      if (kind != curKind) {
        // 结束上一段：endMs 取最后一个有效高强度点，而不是跨越时刻。
        if (curKind != null && startMs != null && lastValidMs != null) {
          final intensity = (peakG.abs() - kLongGThreshold) / 0.5 + 0.5;
          result.add(HighlightEvent(
            startMs: startMs,
            endMs: lastValidMs,
            kind: curKind,
            intensity: intensity.clamp(0.0, 1.0),
          ));
        }
        // 开始新段
        if (kind != null) {
          curKind = kind;
          startMs = p.timeMs;
          lastValidMs = p.timeMs;
          peakG = lg;
        } else {
          curKind = null;
          startMs = null;
          lastValidMs = null;
        }
      } else if (kind != null && startMs != null) {
        lastValidMs = p.timeMs;
        if (lg.abs() > peakG.abs()) peakG = lg;
      }
    }

    // 处理末尾一段
    if (curKind != null && startMs != null && lastValidMs != null) {
      final intensity = (peakG.abs() - kLongGThreshold) / 0.5 + 0.5;
      result.add(HighlightEvent(
        startMs: startMs,
        endMs: lastValidMs,
        kind: curKind,
        intensity: intensity.clamp(0.0, 1.0),
      ));
    }
    return result;
  }

  /// 从 GSample 列表检测急刹 / 全油门（实时版）。
  static List<HighlightEvent> _detectByGsamples(List<GSample> samples) {
    final fakePts = samples
        .map((s) => TrackPoint(
              timeMs: s.timeMs,
              lat: 0,
              lon: 0,
              alt: 0,
              speed: 0,
              bearing: 0,
              hAcc: 999,
              vAcc: 999,
              speedAcc: 999,
              provider: '',
              longG: s.longG,
              latG: s.latG,
              vertG: 0,
              pitch: 0,
              roll: 0,
              heading: 0,
              pressureHpa: 0,
              calibrated: false,
            ))
        .toList();
    return _detectByLongG(fakePts);
  }

  /// 从 Lap 列表检测最快分段。
  static List<HighlightEvent> _detectFastestSectors(List<Lap> laps) {
    final result = <HighlightEvent>[];
    // 先算出每个 sector 位置的全局最快
    final sectorCount = laps.fold<int>(0, (a, l) {
      if (l.sectorsMs.length > a) return l.sectorsMs.length;
      return a;
    });
    if (sectorCount == 0) return result;

    final globalBest = <int, int>{}; // sectorIndex -> 最快 ms
    final bestOwner = <int, int>{}; // sectorIndex -> lap index

    for (var s = 0; s < sectorCount; s++) {
      int? bestMs;
      int? bestLapIdx;
      for (var li = 0; li < laps.length; li++) {
        final lap = laps[li];
        if (s >= lap.sectorsMs.length) continue;
        final ms = lap.sectorsMs[s];
        if (ms <= 0) continue;
        if (bestMs == null || ms < bestMs) {
          bestMs = ms;
          bestLapIdx = li;
        }
      }
      if (bestMs != null && bestLapIdx != null) {
        globalBest[s] = bestMs;
        bestOwner[s] = bestLapIdx;
      }
    }

    for (final entry in bestOwner.entries) {
      final sIdx = entry.key;
      final lIdx = entry.value;
      final lap = laps[lIdx];
      // 估算分段起止时间：startMs + sum(前 sIdx 段)
      int startMs = lap.startMs;
      for (var i = 0; i < sIdx; i++) {
        if (i < lap.sectorsMs.length) startMs += lap.sectorsMs[i];
      }
      final endMs = startMs + lap.sectorsMs[sIdx];
      final intensity = 0.9; // 最快分段统一高权重
      result.add(HighlightEvent(
        startMs: startMs,
        endMs: endMs,
        kind: HighlightKind.fastestSector,
        intensity: intensity,
      ));
    }
    return result;
  }

  /// 检测破 PB。
  static List<HighlightEvent> _detectBrokenPb(List<Lap> laps, int bestLapMs) {
    final result = <HighlightEvent>[];
    if (laps.isEmpty) return result;

    int? sessionBest;
    int? sessionBestIdx;
    for (var i = 0; i < laps.length; i++) {
      final l = laps[i];
      if (l.dwellNotCounted) continue;
      if (sessionBest == null || l.durationMs < sessionBest) {
        sessionBest = l.durationMs;
        sessionBestIdx = i;
      }
    }
    if (sessionBest == null || sessionBestIdx == null) return result;

    final delta = bestLapMs - sessionBest; // 正数 = 比历史最快快
    if (delta > 0) {
      final lap = laps[sessionBestIdx];
      final intensity = (delta / 1000.0).clamp(0.5, 1.0);
      result.add(HighlightEvent(
        startMs: lap.startMs,
        endMs: lap.endMs,
        kind: HighlightKind.brokenPb,
        intensity: intensity,
      ));
    }
    return result;
  }

  /// 检测 ghost delta 翻转。
  static List<HighlightEvent> _detectGhostFlips(
    List<(int ms, double deltaMs)> deltas,
  ) {
    final result = <HighlightEvent>[];
    // 找到正负号变化的点
    for (var i = 1; i < deltas.length; i++) {
      final prev = deltas[i - 1];
      final cur = deltas[i];
      if (prev.$2 == 0 || cur.$2 == 0) continue;
      if ((prev.$2 > 0 && cur.$2 < 0) || (prev.$2 < 0 && cur.$2 > 0)) {
        final intensity = (cur.$2.abs() / 2000.0).clamp(0.3, 1.0);
        result.add(HighlightEvent(
          startMs: cur.$1 - kGhostFlipMs ~/ 2,
          endMs: cur.$1 + kGhostFlipMs ~/ 2,
          kind: HighlightKind.ghostDeltaFlip,
          intensity: intensity,
        ));
      }
    }
    return result;
  }

  /// 合并相邻（<2s）的同类型高光事件。
  /// 只合并 hardBrake / hardAccel（这类事件可能短时间连续发生），
  /// 其他 kind（fastestSector / brokenPb / ghostDeltaFlip）各自独立。
  static List<HighlightEvent> _mergeNearby(List<HighlightEvent> raw) {
    if (raw.isEmpty) return const [];
    raw.sort((a, b) => a.startMs.compareTo(b.startMs));
    final merged = <HighlightEvent>[];
    HighlightEvent? cur;

    for (final e in raw) {
      if (cur == null) {
        cur = e;
        continue;
      }
      final shouldMergeKind = e.kind == HighlightKind.hardBrake ||
          e.kind == HighlightKind.hardAccel;
      if (shouldMergeKind &&
          e.kind == cur.kind &&
          e.startMs - cur.endMs < kMergeGapMs) {
        // 合并：取并集区间，高强度
        cur = HighlightEvent(
          startMs: cur.startMs,
          endMs: e.endMs > cur.endMs ? e.endMs : cur.endMs,
          kind: cur.kind,
          intensity: cur.intensity > e.intensity ? cur.intensity : e.intensity,
        );
      } else {
        merged.add(cur);
        cur = e;
      }
    }
    if (cur != null) merged.add(cur);
    return merged;
  }

  /// 导出视频时的 padding：高光起点前 kPadBeforeMs / 后 kPadAfterMs。
  static List<(int start, int end)> paddedRanges(List<HighlightEvent> events) {
    return events
        .map((e) => (
              (e.startMs - kPadBeforeMs).clamp(0, 1 << 30),
              e.endMs + kPadAfterMs,
            ))
        .toList();
  }
}
