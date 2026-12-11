/// 第一阶段：交互式「电影级运镜」3D 回放渲染。
///
/// 仍是 CustomPainter 矢量伪 3D（不引入 GL 引擎），但把镜头语言、
/// 60fps 显示插值、高程起伏和三维车模都接进来：
/// - 场景坐标来自 `replay_scene.dart`，每帧只重投影车前后可见段；
/// - 相机参数来自 `replay_camera.dart`，镜头切换带缓动和限幅；
/// - 车身用项目已有的 `VehicleMarkerPainter` 三维网格，不再是蓝色箭头；
/// - 小地图可点按 seek，拖动主画面可临时转视角，双击回到自动运镜。
///
/// 只画实测轨迹与实测海拔；地形是示意，不画建筑/国界，不做导航。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'models.dart';
import 'perspective_projection.dart';
import 'replay_camera.dart';
import 'replay_geometry.dart';
import 'replay_scene.dart';
import 'track_analysis_geo.dart';
import 'vehicle_markers.dart';

/// 电影级回放主画笔。
class ReplayCinematicPainter extends CustomPainter {
  final List<ReplaySample> samples;
  final List<ReplaySample>? referenceSamples;
  final ReplayScene scene;
  final ReplayScene? refScene;
  final double samplePos;
  final ReplayCameraFrame camera;
  final TripMode vehicleMode;
  final String vehicleStyleKey;
  final bool autoDirecting;
  final String shotReason;

  /// 每米海拔抬升的屏幕像素（仅示意，让几米落差可见）。
  static const elevationPxPerM = 1.4;

  const ReplayCinematicPainter({
    required this.samples,
    required this.scene,
    required this.samplePos,
    required this.camera,
    required this.vehicleMode,
    required this.vehicleStyleKey,
    this.referenceSamples,
    this.refScene,
    this.autoDirecting = true,
    this.shotReason = '',
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.length < 2 || size.isEmpty || scene.length < 2) return;

    final origin = replaySceneLocalAt(scene, samplePos);
    final yaw = camera.yawRad;
    final sinY = math.sin(yaw);
    final cosY = math.cos(yaw);

    final range = camera.mode == ReplayCameraMode.overview
        ? (start: 0, end: scene.length - 1)
        : replayVisibleRange(
            scene,
            samplePos,
            behindM: 160,
            aheadM: 1100,
          );
    final start = range.start;
    final end = range.end;

    double fAt(int i) {
      final dx = scene.x[i] - origin.x;
      final dy = scene.y[i] - origin.y;
      return dx * sinY + dy * cosY - camera.lookAheadM;
    }

    double rAt(int i) {
      final dx = scene.x[i] - origin.x;
      final dy = scene.y[i] - origin.y;
      return dx * cosY - dy * sinY;
    }

    final f = List<double>.generate(end - start + 1, (k) => fAt(start + k));
    final r = List<double>.generate(end - start + 1, (k) => rAt(start + k));

    // 先用 1px/m 求可见段包围盒，再等比缩放到画布，最后套镜头倍率。
    double rawX(double a, double b) => perspectiveProject(
      size: size,
      forward: a,
      right: b,
      pxPerM: 1,
      is3d: true,
      pitchDeg: camera.pitchDeg,
    ).dx;
    double rawY(double a, double b) => perspectiveProject(
      size: size,
      forward: a,
      right: b,
      pxPerM: 1,
      is3d: true,
      pitchDeg: camera.pitchDeg,
    ).dy;
    var minX = double.infinity, maxX = -double.infinity;
    var minY = double.infinity, maxY = -double.infinity;
    for (var k = 0; k < f.length; k++) {
      final x = rawX(f[k], r[k]);
      final y = rawY(f[k], r[k]);
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
    final spanX = math.max(maxX - minX, 1.0);
    final spanY = math.max(maxY - minY, 1.0);
    final fit = math
        .min(size.width * 0.86 / spanX, size.height * 0.70 / spanY)
        .clamp(0.02, 200.0);
    final pxPerM = (fit * camera.zoom).clamp(0.02, 400.0);

    Offset proj(double forward, double right, double eleM) {
      final p = perspectiveProject(
        size: size,
        forward: forward,
        right: right,
        pxPerM: pxPerM,
        is3d: true,
        pitchDeg: camera.pitchDeg,
      );
      return Offset(
        p.dx,
        p.dy - (eleM - origin.eleM) * elevationPxPerM * (pxPerM / 3.0).clamp(0.3, 2.0),
      );
    }

    final horizonY =
        size.height * perspectiveHorizonFractionForPitch(camera.pitchDeg);
    _paintSky(canvas, size, horizonY);

    // 画家算法：远段先画，近段覆盖远段。
    final order = List<int>.generate(f.length - 1, (k) => k + 1)
      ..sort((a, b) => ((f[b] + f[b - 1]) / 2).compareTo((f[a] + f[a - 1]) / 2));

    final ref = referenceSamples;
    final refS = refScene;
    if (ref != null && refS != null && ref.length >= 2 && refS.length >= 2) {
      final cos0 = math.max(1e-6, math.cos(samples.first.lat * math.pi / 180));
      final offX =
          (ref.first.lon - samples.first.lon) * 111320.0 * cos0;
      final offY = (ref.first.lat - samples.first.lat) * 110540.0;
      final refF = List<double>.generate(refS.length, (i) {
        final dx = offX + refS.x[i] - origin.x;
        final dy = offY + refS.y[i] - origin.y;
        return dx * sinY + dy * cosY - camera.lookAheadM;
      });
      final refR = List<double>.generate(refS.length, (i) {
        final dx = offX + refS.x[i] - origin.x;
        final dy = offY + refS.y[i] - origin.y;
        return dx * cosY - dy * sinY;
      });
      final refOrder = List<int>.generate(refS.length - 1, (k) => k + 1)
        ..sort(
          (a, b) =>
              ((refF[b] + refF[b - 1]) / 2).compareTo(
                (refF[a] + refF[a - 1]) / 2,
              ),
        );
      _paintRibbon(
        canvas,
        refS,
        refF,
        refR,
        proj,
        drawOrder: refOrder,
        halfWidthM: 3.2,
        colorAt: (_) => const Color(0xFF22D3EE).withValues(alpha: 0.55),
      );
    }

    final minK = _minMaxSpeed(samples).$1;
    final maxK = _minMaxSpeed(samples).$2;
    _paintRibbon(
      canvas,
      scene,
      f,
      r,
      proj,
      drawOrder: order,
      halfWidthM: 7.5,
      baseColor: const Color(0xFF2B2E33).withValues(alpha: 0.96),
      coloredHalfWidthM: 3.0,
      colorAt: (localIndex) {
        final s = samples[start + localIndex];
        return speedToRainbowColor(
          s.speedKmh.isFinite ? s.speedKmh : minK,
          minK,
          maxK,
        );
      },
      eleAt: (localIndex) => scene.elevationM[start + localIndex],
    );
    _paintRoadMarkings(canvas, scene, f, r, proj, order);
    _paintCornerMarks(canvas, size, start, end, f, r, proj);
    _paintCar(canvas, size);
    _paintHud(canvas, size, minK, maxK);
  }

  (double, double) _minMaxSpeed(List<ReplaySample> src) {
    var min = double.infinity, max = -double.infinity;
    for (final s in src) {
      if (!s.speedKmh.isFinite) continue;
      if (s.speedKmh < min) min = s.speedKmh;
      if (s.speedKmh > max) max = s.speedKmh;
    }
    if (!min.isFinite) return (0, 1);
    return (min, math.max(max, min + 1));
  }

  void _paintSky(Canvas canvas, Size size, double horizonY) {
    final sky = Rect.fromLTWH(0, 0, size.width, horizonY + 1);
    canvas.drawRect(
      sky,
      Paint()
        ..color = const Color(0xFF0B1220)
        ..style = PaintingStyle.fill,
    );
    final ground = Rect.fromLTWH(
      0,
      horizonY,
      size.width,
      size.height - horizonY,
    );
    canvas.drawRect(ground, Paint()..color = const Color(0xFF101612));
    canvas.drawLine(
      Offset(0, horizonY),
      Offset(size.width, horizonY),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.14)
        ..strokeWidth = 1,
    );
    final grid = Paint()
      ..color = Colors.white.withValues(alpha: 0.055)
      ..strokeWidth = 1;
    for (double x = 0; x < size.width; x += 40) {
      canvas.drawLine(Offset(x, horizonY), Offset(x, size.height), grid);
    }
    for (double y = horizonY; y < size.height; y += 40) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
  }

  (double, double) _normal(int i, List<double> f, List<double> r) {
    final df = f[i] - f[i - 1];
    final dr = r[i] - r[i - 1];
    final len = math.sqrt(df * df + dr * dr);
    if (len < 1e-6) return (0, 1);
    return (-dr / len, df / len);
  }

  void _paintRibbon(
    Canvas canvas,
    ReplayScene src,
    List<double> f,
    List<double> r,
    Offset Function(double, double, double) proj, {
    required List<int> drawOrder,
    required double halfWidthM,
    required Color Function(int) colorAt,
    Color? baseColor,
    double coloredHalfWidthM = 0,
    double Function(int)? eleAt,
  }) {
    final n = src.length;
    if (n < 2) return;
    for (final i in drawOrder) {
      if (i <= 0 || i >= n) continue;
      final (nf, nr) = _normal(i, f, r);
      final e0 = eleAt == null ? 0.0 : eleAt(i - 1);
      final e1 = eleAt == null ? 0.0 : eleAt(i);
      void quad(double hw, Color color) {
        final p1 = proj(f[i - 1] - nf * hw, r[i - 1] - nr * hw, e0);
        final p2 = proj(f[i - 1] + nf * hw, r[i - 1] + nr * hw, e0);
        final p3 = proj(f[i] + nf * hw, r[i] + nr * hw, e1);
        final p4 = proj(f[i] - nf * hw, r[i] - nr * hw, e1);
        canvas.drawPath(
          Path()
            ..moveTo(p1.dx, p1.dy)
            ..lineTo(p2.dx, p2.dy)
            ..lineTo(p3.dx, p3.dy)
            ..lineTo(p4.dx, p4.dy)
            ..close(),
          Paint()
            ..color = color
            ..strokeWidth = 0.8
            ..strokeJoin = StrokeJoin.round,
        );
      }

      if (baseColor != null) quad(halfWidthM, baseColor);
      quad(baseColor == null ? halfWidthM : coloredHalfWidthM, colorAt(i));
    }
  }

  void _paintRoadMarkings(
    Canvas canvas,
    ReplayScene scene,
    List<double> f,
    List<double> r,
    Offset Function(double, double, double) proj,
    List<int> drawOrder,
  ) {
    final edge = Paint()
      ..color = const Color(0xBFE8EAED)
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    final center = Paint()
      ..color = const Color(0x8AFFFFFF)
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round;
    for (final i in drawOrder) {
      if (i <= 0 || i >= f.length) continue;
      final (nf, nr) = _normal(i, f, r);
      for (final side in const <double>[-6.8, 6.8]) {
        canvas.drawLine(
          proj(f[i - 1] + nf * side, r[i - 1] + nr * side, 0),
          proj(f[i] + nf * side, r[i] + nr * side, 0),
          edge,
        );
      }
      if (i % 3 < 2) {
        canvas.drawLine(
          proj(f[i - 1], r[i - 1], 0),
          proj(f[i], r[i], 0),
          center,
        );
      }
    }
  }

  void _paintCornerMarks(
    Canvas canvas,
    Size size,
    int start,
    int end,
    List<double> f,
    List<double> r,
    Offset Function(double, double, double) proj,
  ) {
    var drawn = 0;
    var lastMark = -10;
    for (var i = start + 2; i < end - 1 && drawn < 3; i++) {
      final k = replayCurvatureDegPerM(samples, i);
      if (k < 0.18 || i - lastMark < 20) continue;
      lastMark = i;
      drawn++;
      final local = i - start;
      final p = proj(f[local], r[local], scene.elevationM[i]);
      if (p.dx < -30 || p.dx > size.width + 30 || p.dy < 0 || p.dy > size.height) {
        continue;
      }
      final color = k > 0.3
          ? const Color(0xFFFF5252)
          : const Color(0xFFFFD740);
      final kmh = samples[i].speedKmh;
      final text = kmh.isFinite
          ? '弯 ${(k * 57).round()}° · ${kmh.toStringAsFixed(0)}'
          : '弯 ${(k * 57).round()}°';
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 10,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final left = (p.dx + 6).clamp(0.0, size.width - tp.width - 8);
      final top = (p.dy - tp.height - 8).clamp(0.0, size.height - 20);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left - 3, top - 2, tp.width + 6, tp.height + 4),
          const Radius.circular(4),
        ),
        Paint()..color = color.withValues(alpha: 0.88),
      );
      tp.paint(canvas, Offset(left, top));
    }
  }

  void _paintCar(Canvas canvas, Size size) {
    const carSize = 82.0;
    final cy = size.height *
        perspectiveVehicleFractionForPitch(camera.pitchDeg);
    canvas.save();
    canvas.translate(size.width / 2 - carSize / 2, cy - carSize / 2);
    VehicleMarkerPainter(
      mode: vehicleMode,
      styleKey: vehicleStyleKey,
      headingDeg: 0,
      pitchDeg: camera.pitchDeg,
      viewFromRear: true,
      viewYawDeg: camera.mode == ReplayCameraMode.side ? 30 : 8,
      highContrast: true,
    ).paint(canvas, const Size(carSize, carSize));
    canvas.restore();
  }

  void _paintHud(Canvas canvas, Size size, double minK, double maxK) {
    final label = autoDirecting
        ? '${camera.mode.label} · $shotReason'
        : '手动视角 · 双击回到自动';
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(color: Colors.white70, fontSize: 10),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(8, 8, tp.width + 12, tp.height + 8),
        const Radius.circular(5),
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.5),
    );
    tp.paint(canvas, const Offset(14, 12));

    const w = 100.0, h = 5.0;
    final left = size.width - w - 10;
    final top = size.height - 16;
    final rect = Rect.fromLTWH(left, top, w, h);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          colors: [
            Color(0xFF2563EB),
            Color(0xFF22C55E),
            Color(0xFFFACC15),
            Color(0xFFE10600),
          ],
        ).createShader(rect),
    );
    final legend = TextPainter(
      text: TextSpan(
        text: '${minK.toStringAsFixed(0)}–${maxK.toStringAsFixed(0)} km/h',
        style: const TextStyle(color: Colors.white70, fontSize: 9),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    legend.paint(canvas, Offset(left, top - 12));
  }

  @override
  bool shouldRepaint(covariant ReplayCinematicPainter old) =>
      old.samplePos != samplePos ||
      old.camera.yawRad != camera.yawRad ||
      old.camera.pitchDeg != camera.pitchDeg ||
      old.camera.zoom != camera.zoom ||
      old.camera.lookAheadM != camera.lookAheadM ||
      old.samples.length != samples.length ||
      old.shotReason != shotReason;
}

/// 常驻画中画全览小地图。点任意位置直接 seek 到对应实测时间。
class ReplayMiniMap extends StatelessWidget {
  final ReplayScene scene;
  final List<ReplaySample> samples;
  final double samplePos;
  final ValueChanged<int> onSeekMs;
  final double size;

  const ReplayMiniMap({
    super.key,
    required this.scene,
    required this.samples,
    required this.samplePos,
    required this.onSeekMs,
    this.size = 108,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size * 0.72,
      child: Listener(
        key: const ValueKey('replay-3d-minimap'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: (d) {
          if (scene.length < 2) return;
          final box = context.findRenderObject() as RenderBox?;
          if (box == null) return;
          final p = box.globalToLocal(d.position);
          final s = box.size;
          final bounds = _MiniMapPainter.bounds(scene, s);
          final x = (p.dx - s.width / 2) / bounds.scale + bounds.cx;
          final y = bounds.cy - (p.dy - s.height / 2) / bounds.scale;
          final i = replayNearestSampleIndex(scene, x, y);
          onSeekMs(replaySampleElapsedMs(samples, i.toDouble()));
        },
        child: CustomPaint(
          painter: _MiniMapPainter(scene: scene, samplePos: samplePos),
        ),
      ),
    );
  }
}

class _MiniMapBounds {
  final double cx, cy, scale;
  const _MiniMapBounds(this.cx, this.cy, this.scale);
}

class _MiniMapPainter extends CustomPainter {
  final ReplayScene scene;
  final double samplePos;
  _MiniMapPainter({required this.scene, required this.samplePos});

  static _MiniMapBounds bounds(ReplayScene scene, Size size) {
    var minX = double.infinity, maxX = -double.infinity;
    var minY = double.infinity, maxY = -double.infinity;
    for (var i = 0; i < scene.length; i++) {
      minX = math.min(minX, scene.x[i]);
      maxX = math.max(maxX, scene.x[i]);
      minY = math.min(minY, scene.y[i]);
      maxY = math.max(maxY, scene.y[i]);
    }
    final spanX = math.max(maxX - minX, 1);
    final spanY = math.max(maxY - minY, 1);
    final scale = math.min(
      (size.width - 16) / spanX,
      (size.height - 16) / spanY,
    );
    return _MiniMapBounds(
      (minX + maxX) / 2,
      (minY + maxY) / 2,
      scale,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Offset.zero & size,
        const Radius.circular(6),
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.55),
    );
    if (scene.length < 2) return;
    final b = bounds(scene, size);
    Offset p(int i) => Offset(
      size.width / 2 + (scene.x[i] - b.cx) * b.scale,
      size.height / 2 - (scene.y[i] - b.cy) * b.scale,
    );

    final path = Path()..moveTo(p(0).dx, p(0).dy);
    for (var i = 1; i < scene.length; i++) {
      path.lineTo(p(i).dx, p(i).dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.35)
        ..strokeWidth = 1.6
        ..style = PaintingStyle.stroke,
    );
    final idx = samplePos.round().clamp(0, scene.length - 1);
    final played = Path()..moveTo(p(0).dx, p(0).dy);
    for (var i = 1; i <= idx; i++) {
      played.lineTo(p(i).dx, p(i).dy);
    }
    canvas.drawPath(
      played,
      Paint()
        ..color = const Color(0xFF22D3EE)
        ..strokeWidth = 2.2
        ..style = PaintingStyle.stroke,
    );
    canvas.drawCircle(
      p(idx),
      3.5,
      Paint()..color = const Color(0xFF0A84FF),
    );
  }

  @override
  bool shouldRepaint(covariant _MiniMapPainter old) =>
      old.samplePos != samplePos || old.scene != scene;
}
