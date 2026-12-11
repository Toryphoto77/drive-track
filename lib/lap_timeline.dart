/// 统一时间轴分析（v1.9.0 重构）。
///
/// 把一圈的速度、加速度、纵向 G、横向 G、合成 G、赛道高差画在**同一条时间轴**
/// 上，共用一个可拖动播放头；拖动即回调 [onSeekMs]，驱动 3D 回放与已对时
/// 视频跳到同一毫秒，解决「数据分散、无法按位置对比」的问题。
///
/// 全部数据来自实测圈切片（[TrackPoint]），不补点、不编数：
/// - 加速度 = 相邻实测速度差 / 时间差（m/s²）；
/// - 纵向 / 横向 G 取标定后的 longG / latG，合成 G 取 combinedG 口径；
/// - 高差取 altValid 的实测海拔；无效数据该段断开，不补零。
///
/// 横轴统一为「相对该切片首点的时间(ms)」，与 Replay3dView 的 elapsedMs
/// 及 video_lap_link 的段内偏移同口径，保证一圈数据 / 3D 回放 / 视频三者
/// 时间线一致。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'models.dart';

/// 时间轴上绘制的曲线定义（纯逻辑，可单测）。
enum TimelineSeries { speed, accel, longG, latG, combinedG, elevation }

extension TimelineSeriesLabel on TimelineSeries {
  String get label => switch (this) {
        TimelineSeries.speed => '速度 km/h',
        TimelineSeries.accel => '加速度 m/s²',
        TimelineSeries.longG => '纵向 G',
        TimelineSeries.latG => '横向 G',
        TimelineSeries.combinedG => '合成 G',
        TimelineSeries.elevation => '高差 m',
      };

  Color get color => switch (this) {
        TimelineSeries.speed => const Color(0xFF22D3EE),
        TimelineSeries.accel => const Color(0xFFA78BFA),
        TimelineSeries.longG => const Color(0xFFF59E0B),
        TimelineSeries.latG => const Color(0xFF34D399),
        TimelineSeries.combinedG => const Color(0xFFF472B6),
        TimelineSeries.elevation => const Color(0xFFFBBF24),
      };
}

/// 从实测点计算某条曲线在每点的值（无效为 NaN，画笔断线处理）。
List<double> timelineValues(TimelineSeries series, List<TrackPoint> points) {
  final n = points.length;
  final out = List<double>.filled(n, double.nan);
  if (n == 0) return out;
  switch (series) {
    case TimelineSeries.speed:
      for (var i = 0; i < n; i++) {
        final v = points[i].speed * 3.6;
        out[i] = v.isFinite && v >= 0 ? v : double.nan;
      }
    case TimelineSeries.accel:
      for (var i = 1; i < n; i++) {
        final dt = (points[i].timeMs - points[i - 1].timeMs) / 1000.0;
        if (dt <= 0) continue;
        final dv = points[i].speed - points[i - 1].speed;
        final a = dv / dt;
        out[i] = a.isFinite ? a : double.nan;
      }
    case TimelineSeries.longG:
      for (var i = 0; i < n; i++) {
        final g = points[i].longG;
        out[i] = points[i].calibrated && g.isFinite ? g : double.nan;
      }
    case TimelineSeries.latG:
      for (var i = 0; i < n; i++) {
        final g = points[i].latG;
        out[i] = points[i].calibrated && g.isFinite ? g : double.nan;
      }
    case TimelineSeries.combinedG:
      for (var i = 0; i < n; i++) {
        final p = points[i];
        if (!p.calibrated) continue;
        final g = math.sqrt(p.longG * p.longG + p.latG * p.latG);
        out[i] = g.isFinite ? g : double.nan;
      }
    case TimelineSeries.elevation:
      for (var i = 0; i < n; i++) {
        final p = points[i];
        out[i] = p.altValid && p.alt.isFinite ? p.alt : double.nan;
      }
  }
  return out;
}

/// 相对首点的已播毫秒序列（与回放同口径）。
List<int> timelineElapsedMs(List<TrackPoint> points) {
  if (points.isEmpty) return const [];
  final t0 = points.first.timeMs;
  return [for (final p in points) p.timeMs - t0];
}

/// 统一时间轴视图。
class LapTimelineView extends StatefulWidget {
  final List<TrackPoint> points;
  final List<TrackPoint>? referencePoints;

  /// 当前播放头位置（相对首点 ms）；外部（回放/滑块）改动会同步到这里。
  final ValueListenable<int>? position;
  final ValueChanged<int>? onSeekMs;

  /// 已导入并对时的视频路径（可多个）。显示在曲线上方的视频条，随播放头高亮。
  final List<String> videoPaths;

  /// 视频相对行程起点的偏移（ms，来自 video_lap_link 的段起点）。
  final List<int>? videoOffsetsMs;

  final double height;
  final bool expanded;

  const LapTimelineView({
    super.key,
    required this.points,
    this.referencePoints,
    this.position,
    this.onSeekMs,
    this.videoPaths = const [],
    this.videoOffsetsMs,
    this.height = 320,
    this.expanded = false,
  });

  @override
  State<LapTimelineView> createState() => _LapTimelineViewState();
}

class _LapTimelineViewState extends State<LapTimelineView> {
  static const _series = [
    TimelineSeries.speed,
    TimelineSeries.accel,
    TimelineSeries.longG,
    TimelineSeries.latG,
    TimelineSeries.combinedG,
    TimelineSeries.elevation,
  ];

  int _localMs = 0;

  @override
  void initState() {
    super.initState();
    widget.position?.addListener(_onExternal);
  }

  @override
  void didUpdateWidget(covariant LapTimelineView old) {
    super.didUpdateWidget(old);
    if (old.position != widget.position) {
      old.position?.removeListener(_onExternal);
      widget.position?.addListener(_onExternal);
    }
  }

  @override
  void dispose() {
    widget.position?.removeListener(_onExternal);
    super.dispose();
  }

  void _onExternal() {
    if (!mounted) return;
    final v = widget.position?.value;
    if (v != null && v != _localMs) setState(() => _localMs = v);
  }

  void _onPan(DragUpdateDetails d, double width, int totalMs) =>
      _seekFromX(d.localPosition.dx, width, totalMs);

  void _seekFromX(double x, double width, int totalMs) {
    if (totalMs <= 0 || width <= 0) return;
    final frac = (x / width).clamp(0.0, 1.0);
    final ms = (frac * totalMs).round();
    setState(() => _localMs = ms);
    widget.onSeekMs?.call(ms);
  }

  @override
  Widget build(BuildContext context) {
    final pts = widget.points;
    if (pts.length < 2) {
      return SizedBox(
        height: widget.height,
        child: const Center(
            child: Text('该圈无足够轨迹点，无法生成时间轴',
                style: TextStyle(color: Colors.white54, fontSize: 12))),
      );
    }
    final elapsed = timelineElapsedMs(pts);
    final totalMs = elapsed.last;
    if (totalMs <= 0) {
      return SizedBox(
        height: widget.height,
        child: const Center(
            child: Text('时间轴无效',
                style: TextStyle(color: Colors.white54, fontSize: 12))),
      );
    }
    final seriesCount = widget.expanded ? _series.length : 4;
    final shown = _series.sublist(0, seriesCount);
    final values = {for (final s in shown) s: timelineValues(s, pts)};
    final refElapsed = widget.referencePoints == null
        ? null
        : timelineElapsedMs(widget.referencePoints!);
    final refSpeed = widget.referencePoints == null
        ? null
        : timelineValues(TimelineSeries.speed, widget.referencePoints!);

    final rows = <Widget>[
      if (widget.videoPaths.isNotEmpty)
        _VideoStrip(
          paths: widget.videoPaths,
          offsetsMs: widget.videoOffsetsMs,
          elapsedMs: _localMs,
        ),
      SizedBox(
        height: widget.height,
        child: LayoutBuilder(builder: (context, constraints) {
          final w = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _seekFromX(d.localPosition.dx, w, totalMs),
            onHorizontalDragStart: (d) => _seekFromX(d.localPosition.dx, w, totalMs),
            onHorizontalDragUpdate: (d) => _onPan(d, w, totalMs),
            child: CustomPaint(
              size: Size(w, widget.height),
              painter: _TimelinePainter(
                elapsed: elapsed,
                totalMs: totalMs,
                series: shown,
                values: values,
                refElapsed: refElapsed,
                refSpeed: refSpeed,
                cursorMs: _localMs,
              ),
            ),
          );
        }),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            '时间轴 ${( _localMs / 1000).toStringAsFixed(2)}s / ${(totalMs / 1000).toStringAsFixed(2)}s · 拖动对齐回放与视频',
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
        ),
        ...rows,
        Wrap(
          spacing: 10,
          runSpacing: 3,
          children: [
            for (final s in shown)
              Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                      color: s.color, borderRadius: BorderRadius.circular(2)),
                ),
                const SizedBox(width: 3),
                Text(s.label,
                    style: const TextStyle(color: Colors.white70, fontSize: 10)),
              ]),
          ],
        ),
      ],
    );
  }
}

class _TimelinePainter extends CustomPainter {
  final List<int> elapsed;
  final int totalMs, cursorMs;
  final List<TimelineSeries> series;
  final Map<TimelineSeries, List<double>> values;
  final List<int>? refElapsed;
  final List<double>? refSpeed;
  _TimelinePainter({
    required this.elapsed,
    required this.totalMs,
    required this.cursorMs,
    required this.series,
    required this.values,
    this.refElapsed,
    this.refSpeed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || elapsed.isEmpty) return;
    final n = elapsed.length;
    final rowH = size.height / series.length;
    final padTop = 6.0;
    final padBottom = 6.0;

    // 每行的 0 基线 + 网格。
    for (var r = 0; r < series.length; r++) {
      final top = r * rowH;
      canvas.drawRect(
        Rect.fromLTWH(0, top, size.width, rowH),
        Paint()
          ..color = Colors.white.withValues(alpha: r.isEven ? 0.02 : 0.04),
      );
      canvas.drawLine(
        Offset(0, top + rowH - padBottom),
        Offset(size.width, top + rowH - padBottom),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.12)
          ..strokeWidth = 0.5,
      );
    }

    double xAt(int ms) => (ms / totalMs).clamp(0.0, 1.0) * size.width;

    for (var r = 0; r < series.length; r++) {
      final s = series[r];
      final v = values[s]!;
      final finite = v.where((x) => x.isFinite).toList();
      if (finite.isEmpty) continue;
      var lo = finite.reduce(math.min);
      var hi = finite.reduce(math.max);
      // 合成 G / 加速度以 0 为基线，便于看正负。
      if (s == TimelineSeries.accel ||
          s == TimelineSeries.longG ||
          s == TimelineSeries.latG ||
          s == TimelineSeries.combinedG) {
        final m = math.max(math.max(lo.abs(), hi.abs()), 0.1);
        lo = -m;
        hi = m;
      }
      if (hi - lo < 1e-6) {
        hi = lo + 1;
      }
      final top = r * rowH;
      final plotH = rowH - padTop - padBottom;
      double yAt(double val) =>
          top + padTop + (1 - (val - lo) / (hi - lo)) * plotH;

      // 参考圈速度虚线（只画在速度行）。
      if (s == TimelineSeries.speed &&
          refElapsed != null &&
          refSpeed != null &&
          refElapsed!.isNotEmpty) {
        final rp = Path();
        var started = false;
        for (var i = 0; i < refElapsed!.length && i < refSpeed!.length; i++) {
          final rv = refSpeed![i];
          if (!rv.isFinite) continue;
          // 参考圈按距离对齐到本圈时间轴：用差值比例缩放时间跨度。
          final frac = (refElapsed![i] / refElapsed!.last).clamp(0.0, 1.0);
          final x = frac * size.width;
          final y = yAt(rv.clamp(lo, hi));
          if (!started) {
            rp.moveTo(x, y);
            started = true;
          } else {
            rp.lineTo(x, y);
          }
        }
        canvas.drawPath(
          rp,
          Paint()
            ..color = const Color(0xFF22D3EE).withValues(alpha: 0.55)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.3
            ..isAntiAlias = true,
        );
      }

      final path = Path();
      var started = false;
      for (var i = 0; i < n; i++) {
        final val = v[i];
        if (!val.isFinite) {
          started = false;
          continue;
        }
        final x = xAt(elapsed[i]);
        final y = yAt(val.clamp(lo, hi));
        if (!started) {
          path.moveTo(x, y);
          started = true;
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = s.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..isAntiAlias = true,
      );

      // 行标签 + 当前值。
      final idx = _nearestIndex(elapsed, cursorMs);
      final curVal = idx < v.length ? v[idx] : double.nan;
      _label(canvas, s.label, Offset(4, top + 3), Colors.white.withValues(alpha: 0.6));
      if (curVal.isFinite) {
        _label(
          canvas,
          curVal.toStringAsFixed(s == TimelineSeries.elevation ? 0 : 2),
          Offset(size.width - 46, top + 3),
          s.color,
        );
      }
    }

    // 统一播放头：贯穿全部曲线行。
    final cx = xAt(cursorMs);
    canvas.drawLine(
      Offset(cx, 0),
      Offset(cx, size.height),
      Paint()
        ..color = Colors.red.withValues(alpha: 0.9)
        ..strokeWidth = 1.4,
    );
    canvas.drawCircle(
      Offset(cx, 0),
      3.5,
      Paint()..color = Colors.red,
    );
  }

  int _nearestIndex(List<int> e, int ms) {
    var lo = 0, hi = e.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (e[mid] <= ms) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  void _label(Canvas c, String text, Offset at, Color color) {
    final tp = TextPainter(
      text: TextSpan(
          text: text,
          style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w500)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, at);
  }

  @override
  bool shouldRepaint(covariant _TimelinePainter old) =>
      old.cursorMs != cursorMs ||
      old.elapsed.length != elapsed.length ||
      old.series.length != series.length ||
      old.refSpeed != refSpeed;
}

/// 视频条：显示已对时视频，播放头落在某段时高亮该段名。
class _VideoStrip extends StatelessWidget {
  final List<String> paths;
  final List<int>? offsetsMs;
  final int elapsedMs;
  const _VideoStrip({
    required this.paths,
    this.offsetsMs,
    required this.elapsedMs,
  });

  @override
  Widget build(BuildContext context) {
    var active = -1;
    final offs = offsetsMs;
    if (offs != null && offs.length == paths.length) {
      for (var i = offs.length - 1; i >= 0; i--) {
        if (elapsedMs >= offs[i]) {
          active = i;
          break;
        }
      }
    }
    return Container(
      height: 30,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: [
          const Icon(Icons.videocam, size: 14, color: Colors.white70),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              active < 0
                  ? '已对时视频 ${paths.length} 段（时间轴联动，随播放头同步）'
                  : '视频段 ${active + 1}/${paths.length}: '
                      '${paths[active].split('/').last}',
              style: const TextStyle(color: Colors.white70, fontSize: 10),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
