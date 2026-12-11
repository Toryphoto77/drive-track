/// 多机位画中画成片的纯逻辑（无 Flutter / FFmpeg 依赖，可单测）。
///
/// 把同一行程的两段视频（主视角 + 副视角）按行程时间轴对齐后合成：
/// - 每段视频在行程时间轴上的起点由 [VideoSegmentSpan.offsetMs] 给出
///   （优先取 trip_<建段毫秒>.mp4 文件名时间戳，解析失败按序号估算）；
/// - 导出窗口 [startTripMs, endTripMs] 是行程绝对时间，各自换算成段内 seek；
/// - 两段都必须在导出窗口开始前就开录，否则画中画会错位，此时返回 null，
///   由界面如实提示"副视角未覆盖该时间段"，绝不编造对齐。
///
/// FFmpeg 用输入侧 -ss 分别 seek 两路，再用 filter_complex 的 overlay 叠加，
/// 主画面与画中画各按长边缩放到目标分辨率以保持比例，最后可选烧录 ASS HUD。
/// 命令构造是纯函数，便于逐段核对参数不越界。
library;

import 'video_lap_link.dart' show VideoSegmentSpan;

/// 画中画小窗停靠角。
enum PipCorner {
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
}

/// 画中画布局。
class PipLayout {
  /// 停靠角，默认右下。
  final PipCorner corner;

  /// 小窗长边占主画面长边的比例（0.15~0.5），默认 0.32。
  final double _sizeRatio;

  double get sizeRatio => _clampRatio(_sizeRatio);

  /// 小窗离主画面边缘的留白（像素，基于输出分辨率），默认 16。
  final int marginPx;

  const PipLayout({
    this.corner = PipCorner.bottomRight,
    double sizeRatio = 0.32,
    this.marginPx = 16,
  }) : _sizeRatio = sizeRatio;

  PipLayout copyWith({
    PipCorner? corner,
    double? sizeRatio,
    int? marginPx,
  }) =>
      PipLayout(
        corner: corner ?? this.corner,
        sizeRatio: sizeRatio ?? _sizeRatio,
        marginPx: (marginPx ?? this.marginPx).clamp(0, 200),
      );

  static double _clampRatio(double v) =>
      v < 0.15 ? 0.15 : (v > 0.5 ? 0.5 : v);
}

/// 一段视频在画中画合成里的角色与对齐信息。
class PipTrack {
  final String path;
  final int offsetMs;
  final bool estimated;

  const PipTrack({
    required this.path,
    required this.offsetMs,
    this.estimated = false,
  });

  factory PipTrack.fromSpan(String path, VideoSegmentSpan span) =>
      PipTrack(
        path: path,
        offsetMs: span.offsetMs,
        estimated: span.estimated,
      );
}

/// 一份可执行的画中画导出计划（纯数据）。
class PipExportPlan {
  final String mainPath;
  final String pipPath;

  /// 主视频段内起点（ms，>=0）。
  final int mainSeekMs;

  /// 画中画视频段内起点（ms，>=0）。
  final int pipSeekMs;

  /// 导出时长（ms，>0）。
  final int durationMs;

  /// 任一段起点是估算值时为 true（界面须注明）。
  final bool estimated;

  /// filter_complex 的叠加部分（不含 ass）。
  final String overlayFilter;

  const PipExportPlan({
    required this.mainPath,
    required this.pipPath,
    required this.mainSeekMs,
    required this.pipSeekMs,
    required this.durationMs,
    required this.estimated,
    required this.overlayFilter,
  });
}

/// 计算画中画叠加的 X/Y 表达式。
///
/// 用 overlay 滤镜内置变量：W/H 为主画面宽高，w/h 为小窗宽高。
/// 留白按主画面比例换算到左右/上下，避免输出分辨率变化时留白失真。
String pipOverlayPosition(PipCorner corner, int marginPx) {
  if (marginPx <= 0) {
    return switch (corner) {
      PipCorner.topLeft => '0:0',
      PipCorner.topRight => 'W-w:0',
      PipCorner.bottomLeft => '0:H-h',
      PipCorner.bottomRight => 'W-w:H-h',
    };
  }
  const m = 'W*0.012';
  return switch (corner) {
    PipCorner.topLeft => '$m:$m',
    PipCorner.topRight => 'W-w-$m:$m',
    PipCorner.bottomLeft => '$m:H-h-$m',
    PipCorner.bottomRight => 'W-w-$m:H-h-$m',
  };
}

/// 生成画中画 filter_complex。
///
/// - iw/ih 是输入宽高；按长边比较决定以宽还是高为基准缩放，保持宽高比。
/// - 小窗长边 = 目标长边 × sizeRatio，再用 -2 让短边取偶数（编码器要求）。
String buildPipFilterComplex(PipLayout layout, int outputLongEdge) {
  final ratio = layout.sizeRatio.toStringAsFixed(3);
  return '[0:v]'
      "scale='if(gte(iw,ih),$outputLongEdge,-2)':'if(gte(iw,ih),-2,$outputLongEdge)',setsar=1[main];"
      '[1:v]'
      "scale='if(gte(iw,ih),round($outputLongEdge*$ratio/2)*2,-2)':'if(gte(iw,ih),-2,round($outputLongEdge*$ratio/2)*2)',setsar=1[pip];"
      '[main][pip]overlay=${pipOverlayPosition(layout.corner, layout.marginPx)}:shortest=1[out]';
}

/// 规划一次画中画导出。
///
/// [startTripMs]/[endTripMs] 为行程绝对时间的导出窗口；
/// [main]/[pip] 为两段视频各自在行程时间轴上的位置。
/// 任一段的开录时间晚于导出起点（段内 seek 为负）时返回 null——
/// 画中画会与本段时间错位，宁可拒绝也不编造。
PipExportPlan? planPipExport({
  required PipTrack main,
  required PipTrack pip,
  required int startTripMs,
  required int endTripMs,
  required PipLayout layout,
  required int outputLongEdge,
}) {
  if (endTripMs <= startTripMs) return null;
  if (main.path == pip.path) return null;

  final mainSeek = startTripMs - main.offsetMs;
  final pipSeek = startTripMs - pip.offsetMs;
  if (mainSeek < 0 || pipSeek < 0) return null;

  final duration = endTripMs - startTripMs;
  return PipExportPlan(
    mainPath: main.path,
    pipPath: pip.path,
    mainSeekMs: mainSeek,
    pipSeekMs: pipSeek,
    durationMs: duration,
    estimated: main.estimated || pip.estimated,
    overlayFilter: buildPipFilterComplex(layout, outputLongEdge),
  );
}

/// 把计划转成 FFmpeg 参数列表（不含编码器参数与输出路径）。
///
/// 输入侧 -ss 分别 seek 两路；-t 限定导出时长；filter_complex 里已带
/// overlay 与最短流截断，调用方在末尾追加 ass 滤镜与 -c:v/-c:a 等参数。
List<String> pipBaseArgs(PipExportPlan plan) => [
  '-y',
  '-ss',
  (plan.mainSeekMs / 1000).toStringAsFixed(3),
  '-i',
  plan.mainPath,
  '-ss',
  (plan.pipSeekMs / 1000).toStringAsFixed(3),
  '-i',
  plan.pipPath,
  '-t',
  (plan.durationMs / 1000).toStringAsFixed(3),
  '-filter_complex',
  plan.overlayFilter,
];
