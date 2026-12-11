/// 赛道 3D 起伏全屏视图。
///
/// 把赛道中心线 + 高程剖面画成带真实起伏的斜投影图，高处抬升、按深度排序
/// 让近处遮住远处，可用滑块调俯角与垂直夸张。是地形起伏示意，不是 3D 地图：
/// 不画建筑、不画国界、不做导航，合规边界清晰。
///
/// 数据装配（GeoPoint + TrackElevation → Track3DPoint）是纯函数，可单测；
/// 无高程或覆盖率过低时由调用方决定是否展示本页。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'track_3d_projection.dart';
import 'track_elevation.dart';
import 'track_timing.dart' show GeoPoint;

/// 把中心线 + 高程结果装配成 3D 投影输入点。
///
/// [centerline] 与 [elev.points] 需等长且同序。某点无海拔时用 0（最低），
/// 但调用方应据 [TrackElevation.coverage] 判断整体是否值得展示 3D。
List<Track3DPoint> build3DTrackPoints(
  List<GeoPoint> centerline,
  TrackElevation elev,
) {
  final n = math.min(centerline.length, elev.points.length);
  final heights = normalizedHeights(elev);
  final out = <Track3DPoint>[];
  for (var i = 0; i < n; i++) {
    final h = heights[i];
    out.add(
      Track3DPoint(
        x: centerline[i].lon,
        y: centerline[i].lat,
        h: h,
      ),
    );
  }
  return out;
}

/// 全屏路由入口。
Future<void> showTrack3DView({
  required BuildContext context,
  required List<GeoPoint> centerline,
  required TrackElevation elevation,
  String title = '赛道 3D 起伏',
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => Track3DPage(
        centerline: centerline,
        elevation: elevation,
        title: title,
      ),
    ),
  );
}

class Track3DPage extends StatefulWidget {
  final List<GeoPoint> centerline;
  final TrackElevation elevation;
  final String title;

  const Track3DPage({
    super.key,
    required this.centerline,
    required this.elevation,
    this.title = '赛道 3D 起伏',
  });

  @override
  State<Track3DPage> createState() => _Track3DPageState();
}

class _Track3DPageState extends State<Track3DPage> {
  double _tilt = 0.6;
  double _exaggeration = 60;

  @override
  Widget build(BuildContext context) {
    final points = build3DTrackPoints(widget.centerline, widget.elevation);
    final covered = widget.elevation.coverage;
    return Scaffold(
      backgroundColor: const Color(0xFF12161C),
      appBar: AppBar(
        backgroundColor: const Color(0xFF12161C),
        title: Text(widget.title),
        iconTheme: const IconThemeData(color: Colors.white),
        titleTextStyle: const TextStyle(
          color: Colors.white,
          fontSize: 16,
          fontWeight: FontWeight.w500,
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: covered < 0.15
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text(
                          '该赛道暂无足够海拔数据，无法展示 3D 起伏。\n'
                          '跑一次这条赛道（设备记录海拔）或联网补全 DEM 后再试。',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white54, fontSize: 13),
                        ),
                      ),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) => CustomPaint(
                        painter: _Track3DPainter(
                          points: points,
                          config: Projection3DConfig(
                            tilt: _tilt,
                            verticalExaggerationPx: _exaggeration,
                            centerX: constraints.maxWidth / 2,
                            centerY: constraints.maxHeight / 2,
                          ),
                        ),
                        size: Size(constraints.maxWidth, constraints.maxHeight),
                      ),
                    ),
            ),
            if (covered >= 0.15) _controls(),
          ],
        ),
      ),
    );
  }

  Widget _controls() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: const BoxDecoration(color: Color(0xFF1A1F26)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const SizedBox(
                width: 56,
                child: Text('俯角', style: TextStyle(color: Colors.white70, fontSize: 12)),
              ),
              Expanded(
                child: Slider(
                  value: _tilt,
                  min: 0,
                  max: 1.2,
                  onChanged: (v) => setState(() => _tilt = v),
                ),
              ),
            ],
          ),
          Row(
            children: [
              const SizedBox(
                width: 56,
                child: Text('起伏', style: TextStyle(color: Colors.white70, fontSize: 12)),
              ),
              Expanded(
                child: Slider(
                  value: _exaggeration,
                  min: 0,
                  max: 160,
                  onChanged: (v) => setState(() => _exaggeration = v),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '覆盖率 ${(widget.elevation.coverage * 100).toStringAsFixed(0)}% · '
            '落差 ${widget.elevation.relief.toStringAsFixed(0)}m · 地形示意，非真实地图',
            style: const TextStyle(color: Colors.white38, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _Track3DPainter extends CustomPainter {
  final List<Track3DPoint> points;
  final Projection3DConfig config;

  _Track3DPainter({required this.points, required this.config});

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    final projected = projectTrack(
      points,
      config,
      viewportW: size.width,
      viewportH: size.height,
      padding: 40,
    );

    // 背景网格（HUD 风格，暗色）
    final grid = Paint()
      ..color = const Color(0x18FFFFFF)
      ..strokeWidth = 0.5;
    for (var x = 0; x < size.width; x += 40) {
      canvas.drawLine(Offset(x.toDouble(), 0), Offset(x.toDouble(), size.height), grid);
    }
    for (var y = 0; y < size.height; y += 40) {
      canvas.drawLine(Offset(0, y.toDouble()), Offset(size.width, y.toDouble()), grid);
    }

    // 按深度排序：远的先画，近的覆盖远的。
    final order = <int>[
      for (var i = 0; i < projected.length; i++) i,
    ]..sort((a, b) => projected[b].depth.compareTo(projected[a].depth));

    // 赛道带（走廊）：画两遍，先粗暗后细亮，形成描边。
    final path = Path();
    final sortedPts = [for (final i in order) projected[i]];
    if (sortedPts.isEmpty) return;
    path.moveTo(sortedPts.first.sx, sortedPts.first.sy);
    for (final p in sortedPts.skip(1)) {
      path.lineTo(p.sx, p.sy);
    }
    path.close();

    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFF2A313B)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 14
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFF8FA6C0)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeJoin = StrokeJoin.round,
    );

    // 高低点标记：找最高/最低的点画小圆点。
    var hiIdx = 0;
    var loIdx = 0;
    for (var i = 1; i < points.length; i++) {
      if (points[i].h > points[hiIdx].h) hiIdx = i;
      if (points[i].h < points[loIdx].h) loIdx = i;
    }
    void dot(int i, Color c) {
      final p = projected[i];
      canvas.drawCircle(Offset(p.sx, p.sy), 5, Paint()..color = c);
    }

    dot(hiIdx, const Color(0xFFFF6B4A));
    dot(loIdx, const Color(0xFF4AB6FF));
  }

  @override
  bool shouldRepaint(covariant _Track3DPainter old) =>
      old.config.tilt != config.tilt ||
      old.config.verticalExaggerationPx != config.verticalExaggerationPx ||
      old.points != points;
}
