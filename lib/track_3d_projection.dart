/// 赛道 3D 起伏投影的纯算法（无 Flutter 依赖，可单测）。
///
/// 把已经投影到局部米坐标 (x, y) 的赛道中心线，叠加归一化海拔 h∈[0,1]，
/// 用一个固定俯角的斜投影映射成 2D 屏幕坐标，并给出深度用于前后遮挡排序。
/// 这是"地形起伏示意"，不是真实 3D 地图：垂直方向按 [verticalExaggeration]
/// 夸张，让几米落差在屏幕上可见；不画建筑、不画国界、不做导航。
library;

import 'dart:math' as math;

/// 一个 3D 赛道点：局部平面坐标 + 归一化高度。
class Track3DPoint {
  /// 局部平面 x（米，已投影）。
  final double x;

  /// 局部平面 y（米，已投影）。
  final double y;

  /// 归一化高度 0~1（0 = 最低，1 = 最高）。
  final double h;

  const Track3DPoint({required this.x, required this.y, required this.h});
}

/// 投影后的屏幕点。
class ProjectedPoint {
  final double sx;
  final double sy;

  /// 深度值（越大越远），用于画赛道时先远后近。
  final double depth;

  const ProjectedPoint({required this.sx, required this.sy, required this.depth});
}

/// 斜投影配置。
class Projection3DConfig {
  /// 俯视角（弧度）：0 = 完全俯视（无 3D），越接近 π/2 越贴近地平视。
  final double tilt;

  /// 垂直夸张像素：h=1 的点相对 h=0 的点在屏幕上抬升多少像素。
  final double verticalExaggerationPx;

  /// 屏幕中心偏移。
  final double centerX;
  final double centerY;

  const Projection3DConfig({
    this.tilt = 0.6,
    this.verticalExaggerationPx = 60,
    this.centerX = 0,
    this.centerY = 0,
  });
}

/// 把局部米坐标缩放到屏幕比例（等比居中），返回缩放系数。
double fitScale(
  List<Track3DPoint> points, {
  required double viewportW,
  required double viewportH,
  double padding = 24,
}) {
  if (points.isEmpty) return 1;
  var minX = double.infinity;
  var maxX = -double.infinity;
  var minY = double.infinity;
  var maxY = -double.infinity;
  for (final p in points) {
    if (p.x < minX) minX = p.x;
    if (p.x > maxX) maxX = p.x;
    if (p.y < minY) minY = p.y;
    if (p.y > maxY) maxY = p.y;
  }
  final spanX = (maxX - minX).clamp(1.0, double.infinity);
  final spanY = (maxY - minY).clamp(1.0, double.infinity);
  final availW = math.max(1.0, viewportW - 2 * padding);
  final availH = math.max(1.0, viewportH - 2 * padding);
  return math.min(availW / spanX, availH / spanY);
}

/// 斜投影：把 (x, y, h) 映射到屏幕。
///
/// 屏幕 y = 平面 y·cos(tilt) − 高度·夸张量（高处往上抬）；
/// 深度 = 平面 y·sin(tilt)（越靠"上/远"的点深度越大）。
/// 俯视时 tilt→0，高度仍会以 [verticalExaggerationPx] 抬升，
/// 想完全关掉 3D 效果把 [verticalExaggerationPx] 设 0 即可。
ProjectedPoint project3D(
  Track3DPoint p,
  Projection3DConfig c, {
  required double scale,
  required double midX,
  required double midY,
}) {
  final px = (p.x - midX) * scale;
  final py = (p.y - midY) * scale;
  final sy = py * math.cos(c.tilt) - p.h * c.verticalExaggerationPx;
  final depth = py * math.sin(c.tilt);
  return ProjectedPoint(
    sx: c.centerX + px,
    sy: c.centerY + sy,
    depth: depth,
  );
}

/// 批量投影一条赛道；返回与输入等长、可直接连线的屏幕点。
List<ProjectedPoint> projectTrack(
  List<Track3DPoint> points,
  Projection3DConfig c, {
  required double viewportW,
  required double viewportH,
  double padding = 24,
}) {
  if (points.isEmpty) return const [];
  final scale = fitScale(points, viewportW: viewportW, viewportH: viewportH, padding: padding);
  var minX = double.infinity;
  var maxX = -double.infinity;
  var minY = double.infinity;
  var maxY = -double.infinity;
  for (final p in points) {
    minX = math.min(minX, p.x);
    maxX = math.max(maxX, p.x);
    minY = math.min(minY, p.y);
    maxY = math.max(maxY, p.y);
  }
  final midX = (minX + maxX) / 2;
  final midY = (minY + maxY) / 2;
  return [
    for (final p in points)
      project3D(p, c, scale: scale, midX: midX, midY: midY),
  ];
}
