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

import 'app_locale.dart';
import 'models.dart';

/// 参考圈对比线用的青色（与回放 / 走线页同一色号）。
const Color _kTimelineCyan = Color(0xFF22D3EE);

/// 时间轴上绘制的曲线定义（纯逻辑，可单测）。
///
/// 分两族：
/// - 行驶基础族（速度/加速度/G/高差）：每圈必有，默认显示；
/// - 传感器族（垂直 G/姿态角/气压/功率/踏频/心率）：按设备实际有无，
///   没有数据的曲线取 NaN、菜单里不给选，绝不补零造假曲线。
enum TimelineSeries {
  speed,
  accel,
  longG,
  latG,
  combinedG,
  elevation,
  vertG,
  pitch,
  roll,
  pressure,
  power,
  cadence,
  heartRate,
}

extension TimelineSeriesLabel on TimelineSeries {
  String get label => switch (this) {
        TimelineSeries.speed => '速度 km/h',
        TimelineSeries.accel => '加速度 m/s²',
        TimelineSeries.longG => '纵向 G',
        TimelineSeries.latG => '横向 G',
        TimelineSeries.combinedG => '合成 G',
        TimelineSeries.elevation => '赛道高差 m',
        TimelineSeries.vertG => '垂直 G',
        TimelineSeries.pitch => '俯仰角 °',
        TimelineSeries.roll => '侧倾角 °',
        TimelineSeries.pressure => '气压 hPa',
        TimelineSeries.power => '功率 W',
        TimelineSeries.cadence => '踏频 rpm',
        TimelineSeries.heartRate => '心率 bpm',
      };

  Color get color => switch (this) {
        TimelineSeries.speed => const Color(0xFF22D3EE),
        TimelineSeries.accel => const Color(0xFFA78BFA),
        TimelineSeries.longG => const Color(0xFFF59E0B),
        TimelineSeries.latG => const Color(0xFF34D399),
        TimelineSeries.combinedG => const Color(0xFFF472B6),
        TimelineSeries.elevation => const Color(0xFFFBBF24),
        TimelineSeries.vertG => const Color(0xFF60A5FA),
        TimelineSeries.pitch => const Color(0xFF38BDF8),
        TimelineSeries.roll => const Color(0xFF818CF8),
        TimelineSeries.pressure => const Color(0xFF94A3B8),
        TimelineSeries.power => const Color(0xFFF97316),
        TimelineSeries.cadence => const Color(0xFF4ADE80),
        TimelineSeries.heartRate => const Color(0xFFFB7185),
      };

  /// 是否属于「传感器」族（菜单分组用）。
  bool get isSensor =>
      index > TimelineSeries.elevation.index;
}

/// 默认显示的曲线：速度 + 三种 G + 加速度 + 高差。
const List<TimelineSeries> kTimelineDefaultSeries = [
  TimelineSeries.speed,
  TimelineSeries.accel,
  TimelineSeries.longG,
  TimelineSeries.latG,
  TimelineSeries.combinedG,
  TimelineSeries.elevation,
];

/// 传感器族曲线（按此顺序出现在菜单里）。
const List<TimelineSeries> kTimelineSensorSeries = [
  TimelineSeries.vertG,
  TimelineSeries.pitch,
  TimelineSeries.roll,
  TimelineSeries.pressure,
  TimelineSeries.power,
  TimelineSeries.cadence,
  TimelineSeries.heartRate,
];

/// 这条曲线在本圈是否有任何可用实测值（决定菜单里是否可勾）。
bool timelineSeriesHasData(TimelineSeries series, List<TrackPoint> points) {
  if (points.isEmpty) return false;
  switch (series) {
    case TimelineSeries.power:
      return points.any((p) => p.powerW != null && p.powerW!.isFinite);
    case TimelineSeries.cadence:
      return points.any((p) => p.cadenceRpm != null && p.cadenceRpm!.isFinite);
    case TimelineSeries.heartRate:
      return points.any((p) => p.heartRate != null && (p.heartRate ?? 0) > 0);
    case TimelineSeries.pressure:
      return points.any((p) => p.pressureHpa.isFinite && p.pressureHpa > 0);
    case TimelineSeries.vertG:
    case TimelineSeries.pitch:
    case TimelineSeries.roll:
      return points.any((p) => p.calibrated);
    case TimelineSeries.elevation:
      return points.any((p) => p.altValid && p.alt.isFinite);
    default:
      return true;
  }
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
    case TimelineSeries.vertG:
      for (var i = 0; i < n; i++) {
        final g = points[i].vertG;
        out[i] = points[i].calibrated && g.isFinite ? g : double.nan;
      }
    case TimelineSeries.pitch:
      for (var i = 0; i < n; i++) {
        final v = points[i].pitch;
        out[i] = points[i].calibrated && v.isFinite ? v : double.nan;
      }
    case TimelineSeries.roll:
      for (var i = 0; i < n; i++) {
        final v = points[i].roll;
        out[i] = points[i].calibrated && v.isFinite ? v : double.nan;
      }
    case TimelineSeries.pressure:
      for (var i = 0; i < n; i++) {
        final v = points[i].pressureHpa;
        out[i] = v.isFinite && v > 0 ? v : double.nan;
      }
    case TimelineSeries.power:
      for (var i = 0; i < n; i++) {
        final v = points[i].powerW;
        out[i] = v != null && v.isFinite ? v : double.nan;
      }
    case TimelineSeries.cadence:
      for (var i = 0; i < n; i++) {
        final v = points[i].cadenceRpm;
        out[i] = v != null && v.isFinite ? v : double.nan;
      }
    case TimelineSeries.heartRate:
      for (var i = 0; i < n; i++) {
        final v = points[i].heartRate;
        out[i] = v != null && v > 0 ? v.toDouble() : double.nan;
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

/// 手势缩放后的可见时间窗（纯函数，便于单测）。
/// [scale] < 1 = 放大（看局部），> 1 = 缩小（看全程）；
/// [focalFrac] 为缩放焦点在整条时间轴上的比例 0..1。
({int startMs, int endMs}) timelineVisibleRange({
  required int totalMs,
  required double scale,
  double focalFrac = 0.5,
}) {
  final s = scale.clamp(0.05, 1.0);
  final span = (totalMs * s).round().clamp(1, totalMs <= 0 ? 1 : totalMs);
  final focal = (focalFrac.clamp(0.0, 1.0) * totalMs).round();
  var start = focal - (span * focalFrac).round();
  if (start < 0) start = 0;
  if (start + span > totalMs) start = totalMs - span;
  if (start < 0) start = 0;
  return (startMs: start, endMs: start + span);
}

/// 分段边界（按圈距离分数 0~1）→ 时间轴毫秒位置（纯函数，可单测）。
///
/// 分段是按**距离**划分的，时间轴横轴是**时间**，所以要先把分数换算成
/// 里程，再找最近实测点、取它相对首点的毫秒。只认实测点，不插值造点。
List<int> timelineSectorMarksMs(
  List<TrackPoint> points,
  List<double> fractions,
) {
  if (points.length < 2 || fractions.isEmpty) return const [];
  final dists = speedIntegratedDistances(points);
  final total = dists.isEmpty ? 0.0 : dists.last;
  if (!total.isFinite || total <= 0) return const [];
  final t0 = points.first.timeMs;
  final out = <int>[];
  for (final f in fractions) {
    final target = f.clamp(0.0, 1.0) * total;
    var best = 0;
    var bestD = double.infinity;
    for (var i = 0; i < dists.length; i++) {
      final d = (dists[i] - target).abs();
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    out.add(points[best].timeMs - t0);
  }
  return out;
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

  /// 赛道分段边界（圈距离分数 0~1）：有时间轴按距离对齐，画分段带与分界线。
  final List<double> sectorFractions;

  final double height;
  final bool expanded;

  /// 横屏工作台模式：不给固定高度，由外层 [Expanded] 决定；
  /// 标题压成一行短文案，避免窄栏里长提示换行挤出图表。
  final bool fillHeight;
  final bool compactHeader;

  const LapTimelineView({
    super.key,
    required this.points,
    this.referencePoints,
    this.position,
    this.onSeekMs,
    this.videoPaths = const [],
    this.videoOffsetsMs,
    this.sectorFractions = const [],
    this.height = 320,
    this.expanded = false,
    this.fillHeight = false,
    this.compactHeader = false,
  });

  @override
  State<LapTimelineView> createState() => _LapTimelineViewState();
}

class _LapTimelineViewState extends State<LapTimelineView> {
  static const _series = TimelineSeries.values;

  int _localMs = 0;

  /// 手势缩放状态：scale<1 放大看局部，1=全程。
  double _viewScale = 1.0;
  double _gestureBaseScale = 1.0;

  /// 曲线筛选：默认显示行驶基础族（速度/加速度/G/高差），
  /// 传感器族按需勾选；没有数据的曲线菜单里置灰。
  late Set<TimelineSeries> _selected;

  /// 是否叠加对比圈曲线（有 referencePoints 时可用）。
  bool _compare = true;

  /// 双击只看某一条曲线（null = 按 [_selected] 显示）。
  TimelineSeries? _isolate;

  /// 双击落点（换算成行号用）。
  double _doubleTapY = 0;

  /// 图表实际尺寸（fillHeight 模式下高度由外层给，不是 widget.height）。
  Size _chartSize = Size.zero;

  @override
  void initState() {
    super.initState();
    _selected = {...kTimelineDefaultSeries};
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

  void _onPan(DragUpdateDetails d, double width,
          ({int startMs, int endMs}) window) =>
      _seekFromX(d.localPosition.dx, width, window);

  void _seekFromX(double x, double width, ({int startMs, int endMs}) window) {
    if (width <= 0) return;
    final frac = (x / width).clamp(0.0, 1.0);
    final span = window.endMs - window.startMs;
    final ms = (window.startMs + frac * span).round();
    setState(() => _localMs = ms);
    widget.onSeekMs?.call(ms);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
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
    final shown = _isolate != null
        ? <TimelineSeries>[_isolate!]
        : _series.where(_selected.contains).toList();
    if (shown.isEmpty) shown.add(TimelineSeries.speed);
    final values = {for (final s in shown) s: timelineValues(s, pts)};
    final hasRef = (widget.referencePoints?.length ?? 0) >= 2;
    final showCompare = _compare && hasRef;
    final refElapsed = showCompare
        ? timelineElapsedMs(widget.referencePoints!)
        : null;
    // 对比圈不只是速度：用户加了哪条曲线（高差/传感器），参考圈就同步画哪条。
    final refValues = showCompare
        ? {
            for (final s in shown)
              s: timelineValues(s, widget.referencePoints!),
          }
        : null;
    // 分段（按里程划）→ 毫秒位置；画成分段带 + 贯穿全轴的分界线。
    final sectorMs = timelineSectorMarksMs(pts, widget.sectorFractions);

    // 手势缩放后的可见窗口；播放头 seek 也落在窗口内。
    final visible = timelineVisibleRange(
      totalMs: totalMs,
      scale: _viewScale,
      focalFrac: (elapsed.last == 0)
          ? 0.5
          : (_localMs / elapsed.last).clamp(0.0, 1.0),
    );

    final rows = <Widget>[
      if (widget.videoPaths.isNotEmpty)
        _VideoStrip(
          paths: widget.videoPaths,
          offsetsMs: widget.videoOffsetsMs,
          elapsedMs: _localMs,
        ),
      // 横屏工作台（fillHeight）里图表撑满剩余高度，竖屏里用固定高度。
      if (widget.fillHeight)
        Expanded(
          child: _chartBody(
            shown: shown,
            visible: visible,
            values: values,
            elapsed: elapsed,
            totalMs: totalMs,
            sectorMs: sectorMs,
            refElapsed: refElapsed,
            refValues: refValues,
          ),
        )
      else
        SizedBox(
          height: widget.height,
          child: _chartBody(
            shown: shown,
            visible: visible,
            values: values,
            elapsed: elapsed,
            totalMs: totalMs,
            sectorMs: sectorMs,
            refElapsed: refElapsed,
            refValues: refValues,
          ),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                widget.compactHeader
                    ? '时间轴 ${(_localMs / 1000).toStringAsFixed(2)}s / '
                        '${(totalMs / 1000).toStringAsFixed(2)}s'
                    : '时间轴 ${(_localMs / 1000).toStringAsFixed(2)}s / ${(totalMs / 1000).toStringAsFixed(2)}s'
                        '${_viewScale < 0.999 ? ' · 可见 ${(visible.startMs / 1000).toStringAsFixed(1)}–${(visible.endMs / 1000).toStringAsFixed(1)}s' : ''}'
                        ' · 拖动对齐回放与视频 · 双指缩放 · 双击只看一种数据',
                // 竖屏可换行显示完整手势提示；横屏工作台压成一行不挤曲线。
                maxLines: widget.compactHeader ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 11),
              ),
            ),
            PopupMenuButton<String>(
              key: const ValueKey('timeline-menu'),
              icon: const Icon(Icons.more_vert, size: 18, color: Colors.white70),
              tooltip: s.t('显示设置', 'Display options'),
              onSelected: (v) {
                if (v == 'all') {
                  setState(() {
                    _selected = {..._series};
                    _isolate = null;
                  });
                  return;
                }
                if (v == 'default') {
                  setState(() {
                    _selected = {...kTimelineDefaultSeries};
                    _isolate = null;
                  });
                  return;
                }
                if (v == 'restore') {
                  setState(() => _isolate = null);
                  return;
                }
                if (v == 'reset') {
                  setState(() => _viewScale = 1.0);
                  return;
                }
                if (v == 'compare') {
                  setState(() => _compare = !_compare);
                  return;
                }
                if (!v.startsWith('series:')) return;
                final name = v.substring('series:'.length);
                final hit = _series.firstWhere((e) => e.name == name);
                setState(() {
                  if (_selected.contains(hit)) {
                    // 至少留一条曲线，避免整块空白。
                    if (_selected.length > 1) _selected.remove(hit);
                  } else {
                    _selected.add(hit);
                  }
                  _isolate = null;
                });
              },
              itemBuilder: (_) => [
                // 1) 基础族：每圈都有。
                for (final x in _series.where((e) => !e.isSensor))
                  _seriesItem(x),
                const PopupMenuDivider(),
                // 2) 传感器族：本圈没有实测数据的置灰（不画假线）。
                PopupMenuItem<String>(
                  enabled: false,
                  height: 28,
                  child: Text(
                    s.t('传感器数据（可加入对比）', 'Sensor channels (add to compare)'),
                    style: const TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                ),
                for (final x in kTimelineSensorSeries)
                  if (timelineSeriesHasData(x, pts)) _seriesItem(x),
                const PopupMenuDivider(),
                if (hasRef)
                  PopupMenuItem(
                    value: 'compare',
                    child: Row(
                      children: [
                        Icon(
                          _compare ? Icons.check_box : Icons.check_box_outline_blank,
                          size: 16,
                          color: _compare ? _kTimelineCyan : Colors.white38,
                        ),
                        const SizedBox(width: 8),
                        Text(s.t('对比参考圈 · 逐条曲线', 'Compare reference lap · all series'),
                            style: const TextStyle(fontSize: 13)),
                      ],
                    ),
                  ),
                if (_isolate != null)
                  PopupMenuItem(
                    value: 'restore',
                    child: Text(s.t('恢复全部曲线', 'Show all series'),
                        style: const TextStyle(fontSize: 13)),
                  ),
                PopupMenuItem(
                  value: 'all',
                  child: Text(s.t('显示全部数据', 'Show all data'),
                      style: const TextStyle(fontSize: 13)),
                ),
                PopupMenuItem(
                  value: 'default',
                  child: Text(s.t('恢复默认曲线', 'Default series'),
                      style: const TextStyle(fontSize: 13)),
                ),
                if (_viewScale < 0.999)
                  PopupMenuItem(
                    value: 'reset',
                    child: Text(s.t('时间窗复位', 'Reset time window'),
                        style: const TextStyle(fontSize: 13)),
                  ),
              ],
            ),
          ],
        ),
        ...rows,
        if (_isolate != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: GestureDetector(
              key: const ValueKey('timeline-isolate-hint'),
              onTap: () => setState(() => _isolate = null),
              child: Text(
                s.t(
                  '已只看「${_isolate!.label}」· 再双击图表或点此恢复全部',
                  'Only “${_isolate!.label}” · double-tap again or tap here to restore',
                ),
                style: const TextStyle(color: Colors.white54, fontSize: 10.5),
              ),
            ),
          ),
      ],
    );
  }

  /// 双击某一行 → 只看这一种数据；再双击同一行 → 恢复全部。
  void _toggleIsolate(double y, int rowCount) {
    if (rowCount <= 0) return;
    // 与画笔同口径：只有真的算出分段界线时才有顶部那条分段带。
    final bandH = timelineSectorMarksMs(widget.points, widget.sectorFractions).isEmpty
        ? 0.0
        : 16.0;
    final plotH = ((_chartSize.height > 0 ? _chartSize.height : widget.height) - bandH)
        .clamp(1.0, double.infinity);
    final row = ((y - bandH) / plotH * rowCount).floor().clamp(0, rowCount - 1);
    final shown = _isolate != null
        ? <TimelineSeries>[_isolate!]
        : _series.where(_selected.contains).toList();
    if (row >= shown.length || shown.isEmpty) return;
    final hit = shown[row];
    setState(() => _isolate = _isolate == hit ? null : hit);
  }

  /// 曲线行菜单项：勾选框 + 颜色点 + 名称。
  PopupMenuItem<String> _seriesItem(TimelineSeries x) {
    final on = _selected.contains(x);
    return PopupMenuItem<String>(
      value: 'series:${x.name}',
      height: 36,
      child: Row(
        children: [
          Icon(
            on ? Icons.check_box : Icons.check_box_outline_blank,
            size: 16,
            color: on ? x.color : Colors.white38,
          ),
          const SizedBox(width: 8),
          Text(x.label, style: const TextStyle(fontSize: 13)),
        ],
      ),
    );
  }

  /// 曲线绘制面：手势（点按/拖动 seek、双指缩放、双击只看一条）+ 画笔。
  Widget _chartBody({
    required List<TimelineSeries> shown,
    required ({int startMs, int endMs}) visible,
    required Map<TimelineSeries, List<double>> values,
    required List<int> elapsed,
    required int totalMs,
    required List<int> sectorMs,
    List<int>? refElapsed,
    Map<TimelineSeries, List<double>>? refValues,
  }) {
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
      final h = constraints.maxHeight.isFinite ? constraints.maxHeight : widget.height;
      _chartSize = Size(w, h);
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        // 双指捏合缩放时间轴窗口（不改动实测数据，只改可视范围）。
        onScaleStart: (d) => _gestureBaseScale = _viewScale,
        onScaleUpdate: (d) {
          if (!mounted) return;
          setState(() =>
              _viewScale = (_gestureBaseScale / d.scale).clamp(0.05, 1.0));
        },
        onTapDown: (d) => _seekFromX(d.localPosition.dx, w, visible),
        onHorizontalDragStart: (d) => _seekFromX(d.localPosition.dx, w, visible),
        onHorizontalDragUpdate: (d) => _onPan(d, w, visible),
        // 双击某一行：只看这一种数据；再双击恢复全部。
        onDoubleTapDown: (d) => _doubleTapY = d.localPosition.dy,
        onDoubleTap: () => _toggleIsolate(_doubleTapY, shown.length),
        child: CustomPaint(
          size: Size(w, h),
          painter: _TimelinePainter(
            elapsed: elapsed,
            totalMs: totalMs,
            series: shown,
            values: values,
            refElapsed: refElapsed,
            refValues: refValues,
            cursorMs: _localMs,
            windowStartMs: visible.startMs,
            windowEndMs: visible.endMs,
            sectorMs: sectorMs,
          ),
        ),
      );
    });
  }
}

class _TimelinePainter extends CustomPainter {
  final List<int> elapsed;
  final int totalMs, cursorMs;
  final List<TimelineSeries> series;
  final Map<TimelineSeries, List<double>> values;
  final List<int>? refElapsed;

  /// 参考圈逐条曲线的值（与 [values] 同一套 [] 顺序、同一口径）。
  final Map<TimelineSeries, List<double>>? refValues;
  final int windowStartMs, windowEndMs;

  /// 分段分界（毫秒，按里程换算）；空 = 无分段。
  final List<int> sectorMs;

  _TimelinePainter({
    required this.elapsed,
    required this.totalMs,
    required this.cursorMs,
    required this.series,
    required this.values,
    this.refElapsed,
    this.refValues,
    this.windowStartMs = 0,
    int? windowEndMs,
    this.sectorMs = const [],
  }) : windowEndMs = windowEndMs ?? totalMs;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || elapsed.isEmpty) return;
    final n = elapsed.length;
    final bandH = sectorMs.isEmpty ? 0.0 : 16.0;
    final plotH = size.height - bandH;
    final rowH = plotH / series.length;
    final padTop = 6.0;
    final padBottom = 6.0;

    final windowSpan = (windowEndMs - windowStartMs).clamp(1, totalMs).toDouble();
    final lo0 = windowStartMs;
    double xAt(int ms) =>
        ((ms - lo0) / windowSpan).clamp(0.0, 1.0) * size.width;

    // 分段带：S1/S2/S3 按实际时间比例铺开，一眼看出每段占多少时间。
    if (bandH > 0) {
      final bounds = <int>[0, ...sectorMs.where((m) => m > 0 && m < totalMs), totalMs];
      for (var i = 0; i < bounds.length - 1; i++) {
        final x0 = xAt(bounds[i]);
        final x1 = xAt(bounds[i + 1]);
        if (x1 - x0 < 1) continue;
        final tint = i.isEven
            ? const Color(0xFF22D3EE).withValues(alpha: 0.16)
            : const Color(0xFFA78BFA).withValues(alpha: 0.16);
        canvas.drawRect(
          Rect.fromLTWH(x0, 0, x1 - x0, bandH),
          Paint()..color = tint,
        );
        final label = 'S${i + 1}';
        if (x1 - x0 > 22) {
          _label(canvas, label, Offset(x0 + 3, 2),
              Colors.white.withValues(alpha: 0.75));
        }
      }
      canvas.drawLine(
        Offset(0, bandH),
        Offset(size.width, bandH),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.12)
          ..strokeWidth = 0.5,
      );
    }

    // 每行的 0 基线 + 网格。
    for (var r = 0; r < series.length; r++) {
      final top = bandH + r * rowH;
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

    // 分段分界线：贯穿全部曲线行（虚线），与分段带对齐。
    for (final b in sectorMs) {
      if (b <= 0 || b >= totalMs) continue;
      final x = xAt(b);
      var y = bandH;
      while (y < size.height) {
        canvas.drawLine(
          Offset(x, y),
          Offset(x, math.min(y + 4, size.height)),
          Paint()
            ..color = Colors.white.withValues(alpha: 0.35)
            ..strokeWidth = 1,
        );
        y += 8;
      }
    }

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
      final top = bandH + r * rowH;
      final plotHRow = rowH - padTop - padBottom;
      double yAt(double val) =>
          top + padTop + (1 - (val - lo) / (hi - lo)) * plotHRow;

      // 参考圈同一条曲线：虚线叠画（速度/高差/传感器都按本行量程对齐）。
      final rvList = refValues?[s];
      if (refElapsed != null && rvList != null && refElapsed!.isNotEmpty) {
        // 量程要把参考圈也纳入，否则参考圈更快时会跑出行外。
        final refFinite = rvList.where((x) => x.isFinite).toList();
        if (refFinite.isNotEmpty) {
          final rlo = refFinite.reduce(math.min);
          final rhi = refFinite.reduce(math.max);
          if (rlo < lo || rhi > hi) {
            final mlo = math.min(lo, rlo);
            final mhi = math.max(hi, rhi);
            if (mhi - mlo > 1e-6) {
              lo = mlo;
              hi = mhi;
            }
          }
          if (hi - lo < 1e-6) hi = lo + 1;
        }
        final rp = Path();
        var started = false;
        for (var i = 0; i < refElapsed!.length && i < rvList.length; i++) {
          final rv = rvList[i];
          if (!rv.isFinite) {
            started = false;
            continue;
          }
          // 参考圈按相对时间比例映射到本圈时间轴（两圈时长不同）。
          final frac = (refElapsed![i] / refElapsed!.last).clamp(0.0, 1.0);
          final x = ((frac * totalMs - windowStartMs) / windowSpan)
              .clamp(0.0, 1.0) * size.width;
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
            ..strokeWidth = 1.2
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
        final int digits = switch (s) {
          TimelineSeries.elevation ||
          TimelineSeries.pressure ||
          TimelineSeries.power ||
          TimelineSeries.cadence ||
          TimelineSeries.heartRate => 0,
          _ => 2,
        };
        _label(
          canvas,
          curVal.toStringAsFixed(digits),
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
      old.series.join(',') != series.join(',') ||
      old.refValues != refValues ||
      old.windowStartMs != windowStartMs ||
      old.windowEndMs != windowEndMs;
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
