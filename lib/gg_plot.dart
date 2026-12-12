/// G-G 散点图（G-G diagram）统一组件。
///
/// 视觉参考专业赛道软件的 G-G 画面（用户 2026-12-12 指定）：纯黑底、
/// 青色点云、细网格、±1.00 G 刻度、1g 参考圆、右上角齿轮调显示项。
/// 数据口径不变：每个点就是一个实测 TrackPoint 的
/// （横向 G, 纵向 G），不插值补点、不伪造轨迹。
///
/// 提供两个入口：
/// - [GgPlot]：整段/整圈的完整 G-G 图（分析页、行程总览卡用），
///   带刻度、网格、参考圆、齿轮显示设置；
/// - [GgLiveDot]：时间轴旁的实时小图（随播放头走），只画最近若干个
///   点的拖尾 + 当前点，作为「实时样式」放进时间轴数据区。
///
/// 轴口径（与 trip_detail_modules / 分析页一致）：
/// - 横轴 = 横向 G（latG，左负右正，向右弯为正）；
/// - 纵轴 = 纵向 G（longG，加速为正向上、刹车为负向下）；
/// - 点色按合成 G 归一（越用力越亮），不是按速度——速度在时间轴上
///   另有曲线，同一张图混两种量纲会误读。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_locale.dart';
import 'models.dart';

/// 图底：比卡片底色更黑，点云才能压得住（参考专业软件的黑底）。
const Color kGgBackground = Color(0xFF050607);
const Color kGgGrid = Color(0xFF20242A);
const Color kGgAxis = Color(0xFF4A5058);
const Color kGgCyan = Color(0xFF5AD1E6);

/// 点色梯度端点：暗青（轻）→ 亮青白（重）。
const Color _kDotLow = Color(0xFF1C6C7E);
const Color _kDotHigh = Color(0xFFC8F5FF);

/// 单个采样点（预提取，避免画笔里反复读 TrackPoint 字段）。
class GgSample {
  final double latG;
  final double longG;
  final double combinedG;
  const GgSample(this.latG, this.longG, this.combinedG);
}

List<GgSample> ggSamplesOf(List<TrackPoint> points) => [
  for (final p in points) GgSample(p.latG, p.longG, p.combinedG),
];

/// 点色：合成 G 归一 0..1.2 → 暗青到亮青白。
/// 只用合成 G，不用速度：同一张图混两种量纲会误读（见文件头）。
Color ggDotColor(double combinedG) {
  final t = (combinedG / 1.2).clamp(0.0, 1.0);
  return Color.lerp(_kDotLow, _kDotHigh, t)!;
}

/// 量程（g）：至少 1.0（保证 ±1.00 G 刻度与 1g 圆可见），
/// 实测超出时按 0.25 向上取整，刻度仍落在 0.5 的整数倍上。
/// 纯函数，便于单测。
double ggRangeFor(Iterable<GgSample> samples) {
  var maxAbs = 0.0;
  for (final s in samples) {
    final a = math.max(s.latG.abs(), s.longG.abs());
    if (a.isFinite && a > maxAbs) maxAbs = a;
  }
  if (!maxAbs.isFinite || maxAbs <= 1.0) return 1.0;
  return (maxAbs / 0.25).ceil() * 0.25;
}

/// 整段 / 整圈 G-G 图。
///
/// [onSettings] 为 null 时不画齿轮（实时小图、紧凑场景）。
/// 显示项（连线 / 按合成 G 着色 / 网格）由组件自己持有，只影响本页
/// 会话显示，不写盘、不改任何统计数据。
class GgPlot extends StatefulWidget {
  final List<TrackPoint> points;
  final double height;

  /// 当前播放头对应点下标（null = 不标当前点）。
  final int? cursorIndex;

  /// 固定量程（g）；null = 按 [ggRangeFor] 自适应。
  final double? rangeG;

  /// 是否显示齿轮（显示设置菜单）。
  final bool showSettings;

  const GgPlot({
    super.key,
    required this.points,
    this.height = 230,
    this.cursorIndex,
    this.rangeG,
    this.showSettings = true,
  });

  @override
  State<GgPlot> createState() => _GgPlotState();
}

class _GgPlotState extends State<GgPlot> {
  late List<GgSample> _samples;
  bool _trail = true;
  bool _shade = true;
  bool _grid = true;

  @override
  void initState() {
    super.initState();
    _samples = ggSamplesOf(widget.points);
  }

  @override
  void didUpdateWidget(covariant GgPlot old) {
    super.didUpdateWidget(old);
    if (!identical(old.points, widget.points)) {
      _samples = ggSamplesOf(widget.points);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final range = widget.rangeG ?? ggRangeFor(_samples);
    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: GgPlotPainter(
                samples: _samples,
                rangeG: range,
                cursorIndex: widget.cursorIndex,
                showGrid: _grid,
                showTrail: _trail,
                shadeByG: _shade,
              ),
            ),
          ),
          if (widget.showSettings)
            Positioned(
              top: 0,
              right: 0,
              child: PopupMenuButton<String>(
                key: const ValueKey('gg-settings'),
                icon: const Icon(
                  Icons.settings,
                  size: 16,
                  color: Colors.white38,
                ),
                iconSize: 16,
                padding: EdgeInsets.zero,
                tooltip: s.t('显示设置', 'Display options'),
                onSelected: (v) => setState(() {
                  switch (v) {
                    case 'trail':
                      _trail = !_trail;
                    case 'shade':
                      _shade = !_shade;
                    case 'grid':
                      _grid = !_grid;
                  }
                }),
                itemBuilder: (_) => [
                  _item('trail', _trail, s.t('点间连线（看走线形状）', 'Connect points')),
                  _item('shade', _shade, s.t('按合成 G 着色', 'Shade by combined G')),
                  _item('grid', _grid, s.t('网格与刻度', 'Grid and ticks')),
                ],
              ),
            ),
        ],
      ),
    );
  }

  PopupMenuItem<String> _item(String v, bool on, String label) {
    return PopupMenuItem<String>(
      value: v,
      height: 36,
      child: Row(
        children: [
          Icon(
            on ? Icons.check_box : Icons.check_box_outline_blank,
            size: 16,
            color: on ? kGgCyan : Colors.white38,
          ),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(fontSize: 13)),
        ],
      ),
    );
  }
}

/// 时间轴旁的实时 G-G 小图：只看最近 [trailPoints] 个点的拖尾 + 当前点。
///
/// 不参与手势（外层用 IgnorePointer 包住）：时间轴的拖动/缩放/双击
/// 都照旧，这里只做显示。
class GgLiveDot extends StatelessWidget {
  final List<TrackPoint> points;

  /// 当前播放头对应点下标（越界自动钳制）。
  final int cursorIndex;

  final double size;

  /// 拖尾点数（默认 30 ≈ 3 秒 @10Hz）。
  final int trailPoints;

  const GgLiveDot({
    super.key,
    required this.points,
    required this.cursorIndex,
    this.size = 92,
    this.trailPoints = 30,
  });

  @override
  Widget build(BuildContext context) {
    final idx = points.isEmpty
        ? -1
        : cursorIndex.clamp(0, points.length - 1);
    final from = idx < 0 ? 0 : math.max(0, idx - trailPoints);
    final tail = idx < 0
        ? const <TrackPoint>[]
        : points.sublist(from, idx + 1);
    final cur = idx >= 0 ? points[idx] : null;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: GgPlotPainter(
          samples: ggSamplesOf(tail),
          rangeG: 1.0,
          cursorIndex: tail.isEmpty ? null : tail.length - 1,
          showGrid: true,
          showTrail: true,
          shadeByG: true,
          compact: true,
          current: cur == null
              ? null
              : GgSample(cur.latG, cur.longG, cur.combinedG),
        ),
      ),
    );
  }
}

/// G-G 画笔。坐标：横向 G → x（左负右正），纵向 G → y（上正下负）。
class GgPlotPainter extends CustomPainter {
  final List<GgSample> samples;
  final double rangeG;
  final int? cursorIndex;
  final bool showGrid;
  final bool showTrail;
  final bool shadeByG;
  final bool compact;

  /// 实时图的当前点（与 samples 分开传，避免每帧重建整个列表）。
  final GgSample? current;

  const GgPlotPainter({
    required this.samples,
    required this.rangeG,
    this.cursorIndex,
    this.showGrid = true,
    this.showTrail = true,
    this.shadeByG = true,
    this.compact = false,
    this.current,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..color = kGgBackground);
    canvas.save();
    canvas.clipRect(rect);

    // 紧凑图不留刻度边距；大图顶部留 26px 放两个轴的刻度文字。
    final padTop = compact ? 4.0 : 26.0;
    final padBottom = compact ? 4.0 : 6.0;
    final padX = compact ? 4.0 : 6.0;
    final plot = Rect.fromLTRB(
      padX,
      padTop,
      size.width - padX,
      size.height - padBottom,
    );
    final cx = plot.center.dx;
    final cy = plot.center.dy;
    final half = math.min(plot.width, plot.height) / 2;
    final unit = half / rangeG;

    if (showGrid) _paintGrid(canvas, plot, cx, cy, unit, size);
    _paintCircle(canvas, cx, cy, unit);
    if (!compact) _paintTicks(canvas, plot, cx, cy, unit, size);

    // 点间连线：按采样顺序连（不是按速度/时间重排），看的是走线形状。
    if (showTrail && samples.length >= 2) {
      final path = Path();
      var started = false;
      for (final s in samples) {
        final x = cx + s.latG * unit;
        final y = cy - s.longG * unit;
        if (!x.isFinite || !y.isFinite) {
          started = false;
          continue;
        }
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
          ..color = kGgCyan.withValues(alpha: compact ? 0.55 : 0.16)
          ..style = PaintingStyle.stroke
          ..strokeWidth = compact ? 1.2 : 0.9
          ..isAntiAlias = true,
      );
    }

    final dot = Paint();
    final r = compact ? 1.6 : 2.2;
    for (final s in samples) {
      final x = cx + s.latG * unit;
      final y = cy - s.longG * unit;
      if (!x.isFinite || !y.isFinite) continue;
      if (x < -2 || y < -2 || x > size.width + 2 || y > size.height + 2) {
        continue;
      }
      dot.color = shadeByG
          ? ggDotColor(s.combinedG).withValues(alpha: compact ? 0.9 : 0.8)
          : kGgCyan.withValues(alpha: 0.7);
      canvas.drawCircle(Offset(x, y), r, dot);
    }

    _paintCursor(canvas, cx, cy, unit, size);
    if (compact) {
      // 小图也要能自证是什么：只写一个极小的 G-G 标记 + 量程。
      _text(canvas, 'G-G', const Offset(3, 2), Colors.white.withValues(alpha: 0.5));
      _text(
        canvas,
        '±1g',
        Offset(3, size.height - 12),
        Colors.white.withValues(alpha: 0.3),
      );
    }
    canvas.restore();
  }

  void _paintGrid(
    Canvas canvas,
    Rect plot,
    double cx,
    double cy,
    double unit,
    Size size,
  ) {
    final line = Paint()
      ..color = kGgGrid
      ..strokeWidth = 1
      ..isAntiAlias = false;
    final axis = Paint()
      ..color = kGgAxis.withValues(alpha: 0.85)
      ..strokeWidth = 1;
    // 0.5g 一格的细网格；0 轴加重。
    for (var g = 0.5; g < rangeG + 1e-9; g += 0.5) {
      for (final sign in const [-1.0, 1.0]) {
        final x = cx + sign * g * unit;
        final y = cy - sign * g * unit;
        if (x >= 0 && x <= size.width) {
          canvas.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), line);
        }
        if (y >= 0 && y <= size.height) {
          canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), line);
        }
      }
    }
    canvas.drawLine(
      Offset(cx, plot.top),
      Offset(cx, plot.bottom),
      axis,
    );
    canvas.drawLine(Offset(plot.left, cy), Offset(plot.right, cy), axis);
    canvas.drawRect(
      plot,
      Paint()
        ..color = kGgAxis.withValues(alpha: 0.35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  /// 1g / 2g 参考圆 + 45° 小刻度：一眼看出抓地力用到圆的哪一圈。
  void _paintCircle(Canvas canvas, double cx, double cy, double unit) {
    for (var g = 1.0; g <= rangeG + 1e-9; g += 1.0) {
      canvas.drawCircle(
        Offset(cx, cy),
        g * unit,
        Paint()
          ..color = Colors.white.withValues(alpha: g % 2 == 1 ? 0.18 : 0.08)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
    if (compact) return;
    final tick = Paint()
      ..color = Colors.white.withValues(alpha: 0.22)
      ..strokeWidth = 1;
    for (var i = 0; i < 8; i++) {
      final a = math.pi / 4 * i;
      final inner = Offset(
        cx + math.cos(a) * (rangeG - 0.08) * unit,
        cy + math.sin(a) * (rangeG - 0.08) * unit,
      );
      final outer = Offset(
        cx + math.cos(a) * rangeG * unit,
        cy + math.sin(a) * rangeG * unit,
      );
      canvas.drawLine(inner, outer, tick);
    }
  }

  /// 刻度文字：横轴（横向 G）贴顶，纵轴（纵向 G）贴左，单位统一 G。
  void _paintTicks(
    Canvas canvas,
    Rect plot,
    double cx,
    double cy,
    double unit,
    Size size,
  ) {
    final gLabel = rangeG.toStringAsFixed(2);
    final xLabels = <(String, double)>[
      ('-$gLabel G', plot.left + 1),
      ('0.00 G', cx - 12),
      ('$gLabel G', plot.right - 46),
    ];
    for (final (text, x) in xLabels) {
      _text(canvas, text, Offset(x, 2), Colors.white.withValues(alpha: 0.55));
    }
    final yLabels = <(String, double)>[
      ('$gLabel G', plot.top + 16),
      ('0.00 G', cy - 5),
      ('-$gLabel G', plot.bottom - 16),
    ];
    for (final (text, y) in yLabels) {
      _text(canvas, text, Offset(2, y), Colors.white.withValues(alpha: 0.4));
    }
    // 右下角标注单位与样品数，避免让人以为这是速度图。
    _text(
      canvas,
      '${samples.length} pts',
      Offset(size.width - 44, size.height - 12),
      Colors.white.withValues(alpha: 0.3),
    );
  }

  void _paintCursor(
    Canvas canvas,
    double cx,
    double cy,
    double unit,
    Size size,
  ) {
    final cur = current ??
        (cursorIndex != null &&
                cursorIndex! >= 0 &&
                cursorIndex! < samples.length
            ? samples[cursorIndex!]
            : null);
    if (cur == null) return;
    final x = cx + cur.latG * unit;
    final y = cy - cur.longG * unit;
    if (!x.isFinite || !y.isFinite) return;
    canvas.drawCircle(
      Offset(x, y),
      compact ? 6 : 7,
      Paint()..color = Colors.white.withValues(alpha: 0.18),
    );
    canvas.drawCircle(
      Offset(x, y),
      compact ? 5 : 6,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.75)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.drawCircle(Offset(x, y), compact ? 2.4 : 3, Paint()..color = Colors.white);
  }

  void _text(Canvas c, String text, Offset at, Color color) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: 9,
          fontWeight: FontWeight.w500,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, at);
  }

  @override
  bool shouldRepaint(covariant GgPlotPainter old) =>
      old.samples != samples ||
      old.samples.length != samples.length ||
      old.rangeG != rangeG ||
      old.cursorIndex != cursorIndex ||
      old.showGrid != showGrid ||
      old.showTrail != showTrail ||
      old.shadeByG != shadeByG ||
      old.compact != compact ||
      old.current != current;
}
