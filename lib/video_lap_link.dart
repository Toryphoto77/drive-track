/// 圈速 ↔ 视频联动（纯逻辑，无 Flutter 依赖，可单测）。
///
/// 口径与 video_review_page.dart 的段对齐一致：
/// - 段起点优先取段文件名里的时间戳（trip_<建段毫秒>.mp4）− 行程开始时间；
///   比轨迹早的部分钳到 0（视频在 rec.start() 之前启动，首段可能早几百毫秒）；
/// - 文件名解析失败或偏移不合理时，按“段序号 × 10 分钟”估算，并标 estimated，
///   界面必须注明是估算（与视频页同一说法）；
/// - 每段最长 10 分钟（录制侧固定规则），因此段长按相邻段起点差计算，
///   末段按 10 分钟封顶。段与段重启之间有短暂间隔，定位精度是秒级。
///
/// 本文件不读文件系统、不碰 UI：只把“某圈的起止时间”换算成
/// “第几段 + 段内毫秒”，供赛道分析页跳视频 / 导出该圈使用。
import 'models.dart';
import 'track_timing.dart';

/// 一段视频在行程时间轴上的位置。
class VideoSegmentSpan {
  /// 段序号（trip.videoPaths 下标）。
  final int index;

  /// 段起点相对行程开始时间的毫秒（已钳到 >= 0）。
  final int offsetMs;

  /// 段长（毫秒）：相邻段起点差，末段按 10 分钟。
  final int lengthMs;

  /// 段起点是否按“段序号 × 10 分钟”估算（true = 非文件名时间戳）。
  final bool estimated;

  const VideoSegmentSpan({
    required this.index,
    required this.offsetMs,
    required this.lengthMs,
    required this.estimated,
  });

  int get endMs => offsetMs + lengthMs;
}

/// 固定分段时长（录制侧每段最长 10 分钟）。
const int kVideoSegmentMaxMs = 10 * 60 * 1000;

/// 计算每段视频在行程时间轴上的位置；无视频时返回空列表。
List<VideoSegmentSpan> videoSegmentSpans(Trip trip) {
  final paths = trip.videoPaths;
  if (paths.isEmpty) return const [];
  final duration = trip.endMs - trip.startMs;
  final offsets = <int>[];
  final estimatedFlags = <bool>[];
  for (var i = 0; i < paths.length; i++) {
    final base = paths[i].split('/').last;
    final m = RegExp(r'trip_(\d+)\.mp4$').firstMatch(base);
    final fileMs = m == null ? null : int.tryParse(m.group(1)!);
    if (fileMs != null &&
        duration > 0 &&
        fileMs - trip.startMs >= -10000 &&
        fileMs - trip.startMs <= duration) {
      offsets.add((fileMs - trip.startMs).clamp(0, duration));
      estimatedFlags.add(false);
    } else {
      offsets.add(i * kVideoSegmentMaxMs);
      estimatedFlags.add(true);
    }
  }
  final spans = <VideoSegmentSpan>[];
  for (var i = 0; i < offsets.length; i++) {
    final start = offsets[i];
    final int length;
    if (i + 1 < offsets.length) {
      final gap = offsets[i + 1] - start;
      length = gap > 0 ? gap.clamp(0, kVideoSegmentMaxMs + 60 * 1000) : kVideoSegmentMaxMs;
    } else {
      final remain = duration - start;
      length = remain > 0 && remain < kVideoSegmentMaxMs
          ? remain
          : kVideoSegmentMaxMs;
    }
    spans.add(
      VideoSegmentSpan(
        index: i,
        offsetMs: start,
        lengthMs: length,
        estimated: estimatedFlags[i],
      ),
    );
  }
  return spans;
}

/// 一个圈在视频里的定位结果。
class LapVideoTarget {
  const LapVideoTarget({
    required this.segmentIndex,
    required this.seekMs,
    required this.estimated,
    required this.segmentCount,
  });

  /// 圈起点所在段序号。
  final int segmentIndex;

  /// 圈起点在该段内的毫秒位置（>= 0；首段早于轨迹时会被钳到 0）。
  final int seekMs;

  /// 段起点是否为估算（按段序号 × 10 分钟）。
  final bool estimated;

  /// 该圈跨了几段视频（1 = 完整落在同一段内）。
  final int segmentCount;
}

/// 把一圈（行程绝对时间 startMs/endMs）定位到视频段。
/// 无视频、或该圈完全落在已存视频之外时返回 null（不猜、不硬跳）。
LapVideoTarget? locateLapVideo(Trip trip, Lap lap) {
  final spans = videoSegmentSpans(trip);
  if (spans.isEmpty) return null;
  final start = lap.startMs - trip.startMs;
  final end = lap.endMs - trip.startMs;
  if (start < 0 || start > trip.endMs - trip.startMs) return null;
  VideoSegmentSpan? hit;
  for (final s in spans) {
    if (start >= s.offsetMs && start < s.endMs) {
      hit = s;
      break;
    }
  }
  hit ??= spans.last;
  var count = 0;
  for (final s in spans) {
    if (end > s.offsetMs && start < s.endMs) count++;
  }
  return LapVideoTarget(
    segmentIndex: hit.index,
    seekMs: (start - hit.offsetMs).clamp(0, hit.lengthMs),
    estimated: hit.estimated,
    segmentCount: count == 0 ? 1 : count,
  );
}

/// 行程绝对毫秒 → 命中的视频段 + 段内毫秒（横屏工作台视频面板用）。
///
/// 与 [locateLapVideo] 同一口径：只认实测段边界，落在覆盖范围之外时
/// 贴最近的一端（早于首段 → 首段 0ms；晚于末段 → 末段片尾），不编时间。
/// 无视频段时返回 null。
({int index, int localMs})? videoSeekAt(
  List<VideoSegmentSpan> spans,
  int tripMs,
) {
  if (spans.isEmpty) return null;
  for (final s in spans) {
    if (tripMs >= s.offsetMs && tripMs < s.endMs) {
      return (index: s.index, localMs: (tripMs - s.offsetMs).clamp(0, s.lengthMs));
    }
  }
  if (tripMs < spans.first.offsetMs) {
    return (index: spans.first.index, localMs: 0);
  }
  final last = spans.last;
  return (index: last.index, localMs: last.lengthMs);
}

/// 覆盖该圈的视频段序号（去重、按顺序）；用于“导出这一圈”。
/// 没有覆盖段时返回空列表（不拿无关段充数）。
List<int> videoSegmentsForLap(Trip trip, Lap lap) {
  final spans = videoSegmentSpans(trip);
  if (spans.isEmpty) return const [];
  final start = lap.startMs - trip.startMs;
  final end = lap.endMs - trip.startMs;
  final out = <int>[];
  for (final s in spans) {
    if (end > s.offsetMs && start < s.endMs) out.add(s.index);
  }
  return out;
}
