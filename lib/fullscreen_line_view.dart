/// 全屏走线分析视图。
///
/// 独立全屏路由（非滚动页内嵌图），手势只作用于本视图，不会带动外层
/// 页面滚动。赛道画成有宽度的走廊（灰底 + 边线），走线为 1~2px 细线，
/// 叠在走廊内；速度/诊断着色可选，理想圈金色、对比圈按圈号固定色。
///
/// 坐标：中心线 + 所有走线统一经 [TrackCorridorGeometry] 投影到局部米
/// 坐标再等比居中，因此 1~2 米走线偏差能真实落在赛道宽度里。
///
/// 不改计时/统计口径，不冒充官方弯号。全屏视图为只读复盘。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'models.dart';
import 'track_analysis_geo.dart'
    show AnalysisViewTransform, speedToRainbowColor, speedLegendSegments;
import 'track_corridor_geometry.dart'
    show TrackCorridorGeometry, sectorLabelPositions;
import 'track_timing.dart' show GeoPoint;

/// 全屏视图配色：石墨灰体系。
/// 背景用冷灰渐变 + 淡网格 + 中心柔光，赛道带比背景亮一档并带柔和投影，
/// 避免旧版近黑底 + 深灰赛道带糊成一片、没有纵深的问题。
const _kBgTop = Color(0xFF242A32);
const _kBgBottom = Color(0xFF171B20);
const _kGridLine = Color(0x0AFFFFFF);
const _kTrackBand = Color(0xFF363E48);
const _kTrackShadow = Color(0x66101216);
const _kTrackEdge = Color(0xFF9AA6B5);
const _kChrome = Color(0xFF1D2229);
const _kChromeBorder = Color(0xFF343C46);

/// 赛道图上的标注：弯角号（corner=true，橙底圆章）/ 分段号（false，黄菱形）。
/// 只接受调用方给的已核标注（赛道包），不自动给轨迹抖出来的弯编号。
class FullscreenTrackMark {
  final double lat;
  final double lon;
  final String label;
  final bool corner;

  const FullscreenTrackMark(
    this.lat,
    this.lon,
    this.label, {
    required this.corner,
  });
}

/// 一条叠加走线的输入。
class FullscreenLapLine {
  final String label;
  final List<TrackPoint> points;
  final Color color;
  final bool ideal;

  /// 全屏视图内可用开关切换显示/隐藏；默认显示。
  /// 主页把全部对比圈都传进来，让用户自己决定叠加哪些。
  final bool visible;

  const FullscreenLapLine({
    required this.label,
    required this.points,
    required this.color,
    this.ideal = false,
    this.visible = true,
  });

  FullscreenLapLine copyWithVisible(bool v) => FullscreenLapLine(
    label: label,
    points: points,
    color: color,
    ideal: ideal,
    visible: v,
  );
}

/// 满屏 showDialog 路由；外部只需Navigator.of(context).push(...) 。
Future<void> showFullscreenLineView({
  required BuildContext context,
  required List<GeoPoint> centerline,
  double halfWidthM = 12.0,
  List<TrackPoint> mainPoints = const [],
  List<FullscreenLapLine> overlayLines = const [],
  List<FullscreenTrackMark> marks = const [],
  List<GeoPoint> sectorGates = const [],
  bool colorBySpeed = true,
  String title = '全屏走线分析',
}) {
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: true,
      fullscreenDialog: true,
      barrierColor: _kBgBottom,
      pageBuilder: (_, __, ___) => FullscreenLinePage(
        centerline: centerline,
        halfWidthM: halfWidthM,
        mainPoints: mainPoints,
        overlayLines: overlayLines,
        marks: marks,
        sectorGates: sectorGates,
        colorBySpeed: colorBySpeed,
        title: title,
      ),
      transitionsBuilder: (_, anim, __, child) => FadeTransition(
        opacity: anim,
        child: child,
      ),
    ),
  );
}

class FullscreenLinePage extends StatefulWidget {
  final List<GeoPoint> centerline;
  final double halfWidthM;
  final List<TrackPoint> mainPoints;
  final List<FullscreenLapLine> overlayLines;
  final List<FullscreenTrackMark> marks;

  /// 分段门位置（起终点 + S1/S2 计时线）；标签画在各段弧长中点。
  final List<GeoPoint> sectorGates;
  final bool colorBySpeed;
  final String title;

  const FullscreenLinePage({
    super.key,
    required this.centerline,
    this.halfWidthM = 12.0,
    this.mainPoints = const [],
    this.overlayLines = const [],
    this.marks = const [],
    this.sectorGates = const [],
    this.colorBySpeed = true,
    this.title = '全屏走线分析',
  });

  @override
  State<FullscreenLinePage> createState() => _FullscreenLinePageState();
}

class _FullscreenLinePageState extends State<FullscreenLinePage> {
  /// 本页会话内的叠加/显示开关，只影响显示，不改统计口径。
  late List<FullscreenLapLine> _lines;
  late bool _colorBySpeed;
  bool _showCenterline = true;
  bool _showMarks = true;
  bool _showSectors = true;
  bool _showMain = true;
  bool _controlExpanded = true;

  @override
  void initState() {
    super.initState();
    _lines = [
      for (final line in widget.overlayLines) line,
    ];
    _colorBySpeed = widget.colorBySpeed;
  }

  void _toggleLine(int index) {
    setState(
      () => _lines[index] = _lines[index].copyWithVisible(!_lines[index].visible),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visibleLines = [
      for (final line in _lines)
        if (line.visible) line,
    ];
    return Scaffold(
      backgroundColor: _kBgBottom,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  IconButton(
                    key: const ValueKey('fullscreen-line-close'),
                    icon: const Icon(Icons.close, color: Colors.white),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Text(
                      widget.title,
                      style: const TextStyle(color: Colors.white, fontSize: 15),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('fullscreen-line-controls-toggle'),
                    icon: Icon(
                      _controlExpanded ? Icons.tune : Icons.tune_outlined,
                      color: Colors.white,
                    ),
                    tooltip: _controlExpanded ? '收起操作栏' : '展开操作栏',
                    onPressed: () =>
                        setState(() => _controlExpanded = !_controlExpanded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _fullscreenBody(
                centerline: widget.centerline,
                halfWidthM: widget.halfWidthM,
                mainPoints: _showMain ? widget.mainPoints : const [],
                overlayLines: visibleLines,
                marks: _showMarks ? widget.marks : const [],
                sectorGates: _showSectors ? widget.sectorGates : const [],
                colorBySpeed: _colorBySpeed,
                showCenterline: _showCenterline,
              ),
            ),
            if (_controlExpanded) _controlBar(),
          ],
        ),
      ),
    );
  }

  Widget _controlBar() {
    return Container(
      key: const ValueKey('fullscreen-line-controls'),
      decoration: const BoxDecoration(
        color: _kChrome,
        border: Border(top: BorderSide(color: _kChromeBorder)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 第一行：叠加圈开关（理想圈 + 各对比圈），点选即显示/隐藏。
          if (_lines.isNotEmpty)
            SizedBox(
              height: 34,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _lines.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, i) {
                  final line = _lines[i];
                  return FilterChip(
                    key: ValueKey('fullscreen-line-toggle-$i'),
                    avatar: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: line.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    label: Text(
                      line.label,
                      style: const TextStyle(fontSize: 11),
                    ),
                    selected: line.visible,
                    onSelected: (_) => _toggleLine(i),
                    selectedColor: line.color.withValues(alpha: 0.22),
                    checkmarkColor: line.color,
                    visualDensity: VisualDensity.compact,
                  );
                },
              ),
            ),
          const SizedBox(height: 6),
          // 第二行：图层与着色开关。
          Wrap(
            spacing: 6,
            children: [
              _miniChip(
                key: const ValueKey('fullscreen-line-main-toggle'),
                label: '主圈走线',
                selected: _showMain,
                onTap: () => setState(() => _showMain = !_showMain),
              ),
              _miniChip(
                key: const ValueKey('fullscreen-line-center-toggle'),
                label: '中心线',
                selected: _showCenterline,
                onTap: () =>
                    setState(() => _showCenterline = !_showCenterline),
              ),
              _miniChip(
                key: const ValueKey('fullscreen-line-sectors-toggle'),
                label: '分段 S1/S2/S3',
                selected: _showSectors,
                onTap: () => setState(() => _showSectors = !_showSectors),
              ),
              _miniChip(
                key: const ValueKey('fullscreen-line-marks-toggle'),
                label: '弯角号',
                selected: _showMarks,
                onTap: () => setState(() => _showMarks = !_showMarks),
              ),
              _miniChip(
                key: const ValueKey('fullscreen-line-speed-toggle'),
                label: '速度着色',
                selected: _colorBySpeed,
                onTap: () => setState(() => _colorBySpeed = !_colorBySpeed),
              ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            '双指缩放 · 单指拖动 · 双击复位 · 上排点选叠加圈',
            style: TextStyle(color: Colors.white38, fontSize: 10),
          ),
        ],
      ),
    );
  }

  Widget _miniChip({
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFFFFD54F).withValues(alpha: 0.16)
              : const Color(0xFF2B313B),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected
                ? const Color(0xFFFFD54F).withValues(alpha: 0.5)
                : const Color(0xFF454D59),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected ? Icons.check_box : Icons.check_box_outline_blank,
              size: 13,
              color: selected ? const Color(0xFFFFD54F) : Colors.white54,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: selected ? const Color(0xFFFFD54F) : Colors.white70,
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _fullscreenBody({
  required List<GeoPoint> centerline,
  required double halfWidthM,
  required List<TrackPoint> mainPoints,
  required List<FullscreenLapLine> overlayLines,
  required List<FullscreenTrackMark> marks,
  required List<GeoPoint> sectorGates,
  required bool colorBySpeed,
  required bool showCenterline,
}) {
  if (centerline.length < 2) {
    return const Center(
      child: Text(
        '当前记录没有可用赛道中心线，无法绘制赛道带',
        style: TextStyle(color: Colors.white54, fontSize: 13),
      ),
    );
  }
  return _FullscreenLineCanvas(
    centerline: centerline,
    halfWidthM: halfWidthM,
    mainPoints: mainPoints,
    overlayLines: overlayLines,
    marks: marks,
    sectorGates: sectorGates,
    colorBySpeed: colorBySpeed,
    showCenterline: showCenterline,
  );
}

class _FullscreenLineCanvas extends StatefulWidget {
  final List<GeoPoint> centerline;
  final double halfWidthM;
  final List<TrackPoint> mainPoints;
  final List<FullscreenLapLine> overlayLines;
  final List<FullscreenTrackMark> marks;
  final List<GeoPoint> sectorGates;
  final bool colorBySpeed;
  final bool showCenterline;

  const _FullscreenLineCanvas({
    required this.centerline,
    required this.halfWidthM,
    required this.mainPoints,
    required this.overlayLines,
    required this.marks,
    required this.sectorGates,
    required this.colorBySpeed,
    required this.showCenterline,
  });

  @override
  State<_FullscreenLineCanvas> createState() => _FullscreenLineCanvasState();
}

class _FullscreenLineCanvasState extends State<_FullscreenLineCanvas> {
  final AnalysisViewTransform _view = AnalysisViewTransform();
  Size _viewport = const Size(320, 480);

  void _reset() => setState(_view.reset);

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _viewport = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 320,
          constraints.maxHeight.isFinite ? constraints.maxHeight : 480,
        );
        // 分段标签画在各段弧长中点（非计时门本身），位置由几何函数按中心线算。
        final sectorLabelPoints = sectorLabelPositions(
          centerline: widget.centerline,
          gates: widget.sectorGates,
        );
        final extra = <List<GeoPoint>>[
          if (widget.mainPoints.isNotEmpty)
            [for (final p in widget.mainPoints) GeoPoint(p.lat, p.lon)],
          for (final line in widget.overlayLines)
            [for (final p in line.points) GeoPoint(p.lat, p.lon)],
          for (final m in widget.marks) [GeoPoint(m.lat, m.lon)],
          for (final p in sectorLabelPoints) [p],
        ];
        final geometry = TrackCorridorGeometry(
          centerline: widget.centerline,
          halfWidthM: widget.halfWidthM,
          extraPoints: extra,
        );
        final painter = _FullscreenLinePainter(
          geometry: geometry,
          mainPoints: widget.mainPoints,
          overlayLines: widget.overlayLines,
          marks: widget.marks,
          sectorLabelPoints: sectorLabelPoints,
          colorBySpeed: widget.colorBySpeed,
          showCenterline: widget.showCenterline,
          scale: _view.scale,
          translate: _view.translate,
        );
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                key: const ValueKey('fullscreen-line-gesture'),
                behavior: HitTestBehavior.opaque,
                onScaleStart: (d) => _view.start(d.localFocalPoint),
                onScaleUpdate: (d) => setState(
                  () => _view.update(
                    d.scale,
                    d.localFocalPoint,
                    viewport: _viewport,
                  ),
                ),
                onScaleEnd: (_) => _view.end(),
                onDoubleTap: _reset,
                child: CustomPaint(painter: painter, size: Size.infinite),
              ),
            ),
            Positioned(
              left: 10,
              top: 8,
              child: GestureDetector(
                onTap: _reset,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: _kChrome.withValues(alpha: 0.88),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: _kChromeBorder),
                  ),
                  child: Text(
                    '${_view.scale.toStringAsFixed(1)}× · 点击复位',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _FullscreenLinePainter extends CustomPainter {
  final TrackCorridorGeometry geometry;
  final List<TrackPoint> mainPoints;
  final List<FullscreenLapLine> overlayLines;
  final List<FullscreenTrackMark> marks;
  final List<GeoPoint> sectorLabelPoints;
  final bool colorBySpeed;
  final bool showCenterline;
  final double scale;
  final Offset translate;

  _FullscreenLinePainter({
    required this.geometry,
    required this.mainPoints,
    required this.overlayLines,
    required this.marks,
    required this.sectorLabelPoints,
    required this.colorBySpeed,
    required this.showCenterline,
    required this.scale,
    required this.translate,
  });

  @override
  void paint(Canvas canvas, Size size) {
    _drawBackground(canvas, size);
    if (!geometry.isUsable) return;

    const pad = 18.0;
    final spanX = (geometry.maxX - geometry.minX).abs() < 1e-6
        ? 1.0
        : geometry.maxX - geometry.minX;
    final spanY = (geometry.maxY - geometry.minY).abs() < 1e-6
        ? 1.0
        : geometry.maxY - geometry.minY;
    final fit = math.min(
      (size.width - pad * 2) / spanX,
      (size.height - pad * 2) / spanY,
    );
    final offX = pad + ((size.width - pad * 2) - spanX * fit) / 2;
    final offY = pad + ((size.height - pad * 2) - spanY * fit) / 2;

    Offset toOffset(({double x, double y}) m) =>
        Offset(offX + (m.x - geometry.minX) * fit, offY + (geometry.maxY - m.y) * fit);
    List<Offset> lapOffsets(List<TrackPoint> pts) => [
      for (final p in pts)
        toOffset((
          x: (p.lon - geometry.centerline.first.lon) * geometry.cosLat0 * 111320,
          y: (p.lat - geometry.centerline.first.lat) * 110540,
        )),
    ];

    canvas.save();
    canvas.translate(
      size.width / 2 + translate.dx,
      size.height / 2 + translate.dy,
    );
    canvas.scale(scale, scale);
    canvas.translate(-size.width / 2, -size.height / 2);

    // 1) 赛道带：平滑闭合的灰底走廊 + 两侧圆弧边线。
    // 旧版逐点直线连接，弯道处有明显棱角与拼接感；这里用 Catmull-Rom
    // 转三次贝塞尔平滑，闭环赛道首尾相接不露断口。
    final left = geometry.leftEdge.map(toOffset).toList();
    final right = geometry.rightEdge.map(toOffset).toList();
    if (left.length >= 3 && right.length >= 3) {
      final closed = geometry.isClosedLoop;
      final fillBand = Path()..fillType = PathFillType.evenOdd;
      final edgePaint = Paint()
        ..color = _kTrackEdge
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      if (closed) {
        // 闭环：左右边界各自平滑闭合，evenOdd 填出环形赛道带。
        final lp = _smoothPath(left, closed: true);
        final rp = _smoothPath(right, closed: true);
        fillBand
          ..addPath(lp, Offset.zero)
          ..addPath(rp, Offset.zero);
        _drawBand(canvas, fillBand);
        canvas.drawPath(lp, edgePaint);
        canvas.drawPath(rp, edgePaint);
      } else {
        // 开放赛道（如街道续航）：左去右回拼成封闭带，端点用直线收口。
        final ring = <Offset>[...left, ...right.reversed];
        final lp = _smoothPath(ring, closed: true);
        _drawBand(canvas, lp);
        canvas.drawPath(lp, edgePaint);
      }
    }
    // 中心线：极细虚线参照（灰），可由操作栏关闭。
    final centerOffsets = geometry.centerlineMeters.map(toOffset).toList();
    if (showCenterline && centerOffsets.length >= 2) {
      canvas.drawPath(
        _smoothPath(
          centerOffsets,
          closed: geometry.isClosedLoop,
        ),
        Paint()
          ..color = const Color(0xFFFFFFFF).withValues(alpha: 0.16)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.7
          ..strokeCap = StrokeCap.round,
      );
    }

    // 2) 对比圈 / 理想圈：1.4px 细线（理想圈略粗 1.8px）。
    for (final line in overlayLines) {
      final o = lapOffsets(line.points);
      if (o.length < 2) continue;
      canvas.drawPath(
        _smoothPath(o, closed: false),
        Paint()
          ..color = line.color.withValues(alpha: line.ideal ? 0.95 : 0.8)
          ..style = PaintingStyle.stroke
          ..strokeWidth = line.ideal ? 1.8 : 1.4
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // 3) 主走线：速度着色或单色，2px 细线，画在最上层。
    final main = lapOffsets(mainPoints);
    if (main.length >= 2) {
      if (colorBySpeed) {
        var minK = double.infinity;
        var maxK = double.negativeInfinity;
        for (final p in mainPoints) {
          final k = p.speed * 3.6;
          if (k < minK) minK = k;
          if (k > maxK) maxK = k;
        }
        if (!minK.isFinite) {
          minK = 0;
          maxK = 1;
        }
        final paint = Paint()
          ..strokeWidth = 2.0
          ..strokeCap = StrokeCap.round;
        for (var i = 1; i < main.length; i++) {
          paint.color = speedToRainbowColor(
            mainPoints[i].speed * 3.6,
            minK,
            maxK,
          );
          canvas.drawLine(main[i - 1], main[i], paint);
        }
      } else {
        canvas.drawPath(
          _smoothPath(main, closed: false),
          Paint()
            ..color = const Color(0xFFE5E7EB)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }
    }

    // 4) 起终点：横跨赛道的黑白方格旗线（赛车场惯例），不再用红绿圆点。
    if (main.isNotEmpty) {
      final dir = _directionAt(centerOffsets, 0);
      _startFinishLine(canvas, main.first, dir, fit * geometry.halfWidthM * 2);
    }
    // 5) 分段号 S1/S2/S3：画在每段弧长中点（非计时门），只标文字不下点，
    // 避免压在赛道带上干扰走线。标签数=门数。
    if (sectorLabelPoints.isNotEmpty) {
      final drawnSectors = <Offset>[];
      for (var i = 0; i < sectorLabelPoints.length; i++) {
        final g = sectorLabelPoints[i];
        final p = toOffset((
          x: (g.lon - geometry.centerline.first.lon) *
              geometry.cosLat0 *
              111320,
          y: (g.lat - geometry.centerline.first.lat) * 110540,
        ));
        if (drawnSectors.any((q) => (q - p).distance < 46)) continue;
        drawnSectors.add(p);
        _sectorLabel(canvas, p, 'S${i + 1}');
      }
    }
    // 6) 弯角号：只画调用方给的已核编号，不自动给轨迹抖出来的弯编号；
    // 像素过近去重。旧的 corner=false 分段门标注忽略（改由上面统一画）。
    final drawnMarks = <Offset>[];
    for (final m in marks) {
      if (!m.corner) continue;
      final p = toOffset((
        x: (m.lon - geometry.centerline.first.lon) *
            geometry.cosLat0 *
            111320,
        y: (m.lat - geometry.centerline.first.lat) * 110540,
      ));
      if (drawnMarks.any((q) => (q - p).distance < 26)) continue;
      drawnMarks.add(p);
      _cornerBadge(canvas, p, m.label);
    }
    canvas.restore();

    // 速度图例（不随缩放变形，右下）。
    if (colorBySpeed && mainPoints.isNotEmpty) {
      _legend(canvas, size, mainPoints);
    }
  }

  /// 赛道带：先画一层稍向下偏移的柔光暗影，再铺亮一档的灰。
  /// 暗影让赛道从底上浮起来，产生厚度与空间感；投影不随赛道形状复杂化，
  /// 仅用同一路径偏移，成本可忽略。
  static void _drawBand(Canvas canvas, Path band) {
    canvas.save();
    canvas.translate(0, 4);
    canvas.drawPath(
      band,
      Paint()
        ..color = _kTrackShadow
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.restore();
    canvas.drawPath(band, Paint()..color = _kTrackBand);
  }

  /// 石墨灰渐变底 + 极淡网格 + 中心柔光。
  /// 网格给平面一个空间参照，中心稍亮、四周稍暗（反向暗角），
  /// 视线自然落到赛道上；所有效果都在缩放变换之前画，不随手势漂移。
  static void _drawBackground(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_kBgTop, _kBgBottom],
        ).createShader(rect),
    );
    const gridStep = 48.0;
    final grid = Paint()
      ..color = _kGridLine
      ..strokeWidth = 0.5;
    for (var x = gridStep; x < size.width; x += gridStep) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var y = gridStep; y < size.height; y += gridStep) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          center: Alignment.center,
          radius: 0.75,
          colors: [
            const Color(0x0AFFFFFF),
            const Color(0x00000000),
          ],
        ).createShader(rect),
    );
  }

  /// Catmull-Rom 转三次贝塞尔：把离散点连成平滑曲线，弯道处不再有棱角。
  /// [closed] 时首尾相接成闭环，用于闭合赛道的边界与中心线。
  static Path _smoothPath(List<Offset> pts, {required bool closed}) {
    final path = Path();
    if (pts.isEmpty) return path;
    if (pts.length < 3) {
      path.moveTo(pts.first.dx, pts.first.dy);
      for (final p in pts.skip(1)) path.lineTo(p.dx, p.dy);
      return path;
    }
    Offset prev(int i) => closed ? pts[(i - 1 + pts.length) % pts.length] : pts[i.clamp(0, pts.length - 1)];
    Offset next(int i) => closed ? pts[(i + 1) % pts.length] : pts[(i + 1).clamp(0, pts.length - 1)];
    const tension = 6.0; // Catmull-Rom 标准系数：相邻点差 /6 作贝塞尔控制柄。
    path.moveTo(pts.first.dx, pts.first.dy);
    final last = closed ? pts.length : pts.length - 1;
    for (var i = 0; i < last; i++) {
      final p0 = prev(i);
      final p1 = pts[i];
      final p2 = next(i);
      final p3 = closed ? pts[(i + 2) % pts.length] : pts[(i + 2).clamp(0, pts.length - 1)];
      final c1 = Offset(
        p1.dx + (p2.dx - p0.dx) / tension,
        p1.dy + (p2.dy - p0.dy) / tension,
      );
      final c2 = Offset(
        p2.dx - (p3.dx - p1.dx) / tension,
        p2.dy - (p3.dy - p1.dy) / tension,
      );
      path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p2.dx, p2.dy);
    }
    if (closed) path.close();
    return path;
  }

  /// 取中心线在第 [index] 点处的单位切向量（用于起终点线朝向）。
  static Offset _directionAt(List<Offset> pts, int index) {
    if (pts.length < 2) return const Offset(1, 0);
    final i = index.clamp(0, pts.length - 2);
    final dx = pts[i + 1].dx - pts[i].dx;
    final dy = pts[i + 1].dy - pts[i].dy;
    final len = math.sqrt(dx * dx + dy * dy);
    return len <= 1e-6 ? const Offset(1, 0) : Offset(dx / len, dy / len);
  }

  /// 起终点线：横跨赛道宽度的黑白方格旗，沿行进方向画两排错列方格。
  static void _startFinishLine(
    Canvas canvas,
    Offset center,
    Offset dir,
    double widthPx,
  ) {
    final w = math.max(widthPx, 16.0).clamp(0.0, 400.0).toDouble();
    final normal = Offset(-dir.dy, dir.dx);
    final cell = 6.0;
    final rows = 2;
    final cols = math.max(2, (w / cell).round());
    final cellW = w / cols;
    final start = center - normal * (w / 2) - dir * (rows * cell / 2);
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        final corner = start + normal * (c * cellW) + dir * (r * cell);
        final quad = Path()
          ..moveTo(corner.dx, corner.dy)
          ..lineTo(corner.dx + normal.dx * cellW, corner.dy + normal.dy * cellW)
          ..lineTo(
            corner.dx + normal.dx * cellW + dir.dx * cell,
            corner.dy + normal.dy * cellW + dir.dy * cell,
          )
          ..lineTo(corner.dx + dir.dx * cell, corner.dy + dir.dy * cell)
          ..close();
        canvas.drawPath(
          quad,
          Paint()..color = (r + c).isEven ? Colors.white : Colors.black,
        );
      }
    }
  }

  /// 分段号：只标文字 S1/S2/S3（画在段中点），不画压在赛道上的菱形点。
  static void _sectorLabel(Canvas canvas, Offset p, String label) {
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    const padX = 6.0;
    const padY = 3.0;
    final w = tp.width + padX * 2;
    final h = tp.height + padY * 2;
    final r = Rect.fromCenter(center: p, width: w, height: h);
    canvas.drawRRect(
      RRect.fromRectAndRadius(r, const Radius.circular(5)),
      Paint()..color = const Color(0xFF1D4ED8).withValues(alpha: 0.9),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(r, const Radius.circular(5)),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6,
    );
    tp.paint(canvas, Offset(r.left + padX, r.top + padY));
  }

  /// 弯角号：橙底白字圆章（与赛道分析页徽标同风格）。
  static void _cornerBadge(Canvas canvas, Offset p, String label) {
    canvas.drawCircle(
      p,
      11,
      Paint()
        ..color = const Color(0xFFF59E0B)
        ..style = PaintingStyle.fill,
    );
    canvas.drawCircle(
      p,
      11,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 10,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, p - Offset(tp.width / 2, tp.height / 2));
  }

  void _legend(Canvas canvas, Size size, List<TrackPoint> pts) {
    var minK = double.infinity;
    var maxK = double.negativeInfinity;
    for (final p in pts) {
      final k = p.speed * 3.6;
      if (k < minK) minK = k;
      if (k > maxK) maxK = k;
    }
    if (!minK.isFinite) return;
    final segs = speedLegendSegments(minK, maxK);
    const sw = 10.0;
    const sh = 10.0;
    const gap = 4.0;
    final totalW = segs.length * (sw + gap);
    var x = size.width - totalW - 12;
    final y = size.height - 22;
    for (final s in segs) {
      canvas.drawRect(
        Rect.fromLTWH(x, y, sw, sh),
        Paint()..color = s.color,
      );
      x += sw + gap;
    }
    final tp = TextPainter(
      text: TextSpan(
        text: '${minK.toStringAsFixed(0)} → ${maxK.toStringAsFixed(0)} km/h',
        style: const TextStyle(color: Colors.white70, fontSize: 10),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(size.width - tp.width - 12, y - 14));
  }

  @override
  bool shouldRepaint(covariant _FullscreenLinePainter old) =>
      old.scale != scale ||
      old.translate != translate ||
      old.mainPoints != mainPoints ||
      old.overlayLines != overlayLines ||
      old.marks != marks ||
      old.sectorLabelPoints != sectorLabelPoints ||
      old.colorBySpeed != colorBySpeed ||
      old.showCenterline != showCenterline;
}
