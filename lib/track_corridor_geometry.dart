/// 赛道走廊几何（全屏走线视图专用）纯算法。
///
/// 目标：把中心线、赛道带左右边界、各圈走线统一投影到「局部米坐标」，
/// 再按画布等比居中映射。这样 1–2 米的走线偏差能真实落在 20~24 米宽的
/// 赛道带里，直观看出进弯收紧/外抛，而不是像旧版那样把走线画成粗线
/// 盖住底图。
///
/// 边界：
/// - 局部米坐标以中心线首点为原点做等距圆柱投影，只用于相对形状，
///   不做经纬度绝对定位（与 TrackFrameProjector 口径一致）。
/// - 中心线点数 < 2 或长度退化时 [isUsable] 为 false，调用方回退。
/// - 赛道带半宽来自包/投影器 halfWidthM，缺省 12m；不用假宽度。
library;

import 'dart:math' as math;

import 'track_timing.dart' show GeoPoint, geoDistanceM;

/// 米坐标平面点（x 向东、y 向北，单位米，相对原点）。
typedef MeterPoint = ({double x, double y});

/// 赛道走廊的投影结果：统一局部米坐标 + 画布映射所需的包围盒。
class TrackCorridorGeometry {
  final List<GeoPoint> centerline;
  final double halfWidthM;

  late final double lat0;
  late final double cosLat0;
  late final List<MeterPoint> centerlineMeters;
  late final List<MeterPoint> leftEdge;
  late final List<MeterPoint> rightEdge;
  late final double minX;
  late final double maxX;
  late final double minY;
  late final double maxY;

  TrackCorridorGeometry({
    required this.centerline,
    required this.halfWidthM,
    List<List<GeoPoint>> extraPoints = const [],
  }) {
    final w = halfWidthM <= 0 ? 12.0 : halfWidthM;
    lat0 = centerline.isEmpty ? 0 : centerline.first.lat * math.pi / 180;
    cosLat0 = math.cos(lat0).clamp(0.01, 1.0);
    final lon0 = centerline.isEmpty ? 0 : centerline.first.lon;
    final latDeg0 = centerline.isEmpty ? 0 : centerline.first.lat;

    MeterPoint toMeter(GeoPoint g) => (
      x: (g.lon - lon0) * cosLat0 * 111320,
      y: (g.lat - latDeg0) * 110540,
    );

    centerlineMeters = centerline.map(toMeter).toList();

    // 赛道带左右边界：按相邻点切线求法线，向两侧偏移半宽。
    leftEdge = <MeterPoint>[];
    rightEdge = <MeterPoint>[];
    for (var i = 0; i < centerlineMeters.length; i++) {
      final prev = centerlineMeters[math.max(0, i - 1)];
      final next = centerlineMeters[math.min(centerlineMeters.length - 1, i + 1)];
      var tx = next.x - prev.x;
      var ty = next.y - prev.y;
      final len = math.sqrt(tx * tx + ty * ty);
      if (len <= 1e-6) {
        tx = 1;
        ty = 0;
      } else {
        tx /= len;
        ty /= len;
      }
      // 左法线 (-ty, tx)。
      final nx = -ty;
      final ny = tx;
      final c = centerlineMeters[i];
      leftEdge.add((x: c.x + nx * w, y: c.y + ny * w));
      rightEdge.add((x: c.x - nx * w, y: c.y - ny * w));
    }

    // 包围盒：中心线 + 带边界 + 所有走线点，保证放大到最大时也不出画。
    final xs = <double>[
      ...centerlineMeters.map((p) => p.x),
      ...leftEdge.map((p) => p.x),
      ...rightEdge.map((p) => p.x),
    ];
    final ys = <double>[
      ...centerlineMeters.map((p) => p.y),
      ...leftEdge.map((p) => p.y),
      ...rightEdge.map((p) => p.y),
    ];
    for (final line in extraPoints) {
      for (final g in line) {
        final m = toMeter(g);
        xs.add(m.x);
        ys.add(m.y);
      }
    }
    if (xs.isEmpty || ys.isEmpty) {
      minX = maxX = minY = maxY = 0;
    } else {
      minX = xs.reduce(math.min);
      maxX = xs.reduce(math.max);
      minY = ys.reduce(math.min);
      maxY = ys.reduce(math.max);
    }
  }

  bool get isUsable {
    if (centerline.length < 2) return false;
    var len = 0.0;
    for (var i = 0; i + 1 < centerline.length; i++) {
      len += geoDistanceM(centerline[i], centerline[i + 1]);
    }
    return len > 0;
  }

  /// 中心线是否构成闭环：首尾间距相对赛道尺度足够小。
  /// 闭环时赛道带按环形（evenOdd 填充）绘制，左右边界平滑闭合，不露断口。
  bool get isClosedLoop {
    if (centerline.length < 4) return false;
    final gap = geoDistanceM(centerline.first, centerline.last);
    double spanX = 0;
    double spanY = 0;
    for (final p in centerlineMeters) {
      if (p.x > spanX) spanX = p.x;
      if (p.y > spanY) spanY = p.y;
    }
    // 相对首点的跨度（centerlineMeters 原点即首点），取两个方向最大跨度。
    var minX = 0.0;
    var minY = 0.0;
    for (final p in centerlineMeters) {
      if (p.x < minX) minX = p.x;
      if (p.y < minY) minY = p.y;
    }
    final diameter = math.sqrt(
      (spanX - minX) * (spanX - minX) + (spanY - minY) * (spanY - minY),
    );
    return gap < math.max(2 * halfWidthM, 0.12 * diameter);
  }

  MeterPoint toMeter(GeoPoint g) => (
    x: (g.lon - centerline.first.lon) * cosLat0 * 111320,
    y: (g.lat - centerline.first.lat) * 110540,
  );

  /// 米坐标 → 归一化 [0,1]（y 向下翻转，屏幕坐标习惯）。
  ({double u, double v}) normalize(MeterPoint p) {
    final spanX = (maxX - minX).abs() < 1e-6 ? 1.0 : maxX - minX;
    final spanY = (maxY - minY).abs() < 1e-6 ? 1.0 : maxY - minY;
    return (u: (p.x - minX) / spanX, v: (maxY - p.y) / spanY);
  }
}

/// 分段标签应画在中心线的哪个位置：从起点到第一个计时点的弧长中点。
///
/// [gates] 按行进顺序给出门位置（起终点、S1 线、S2 线……）。返回与
/// [gates] 等长的地理点列表：第 i 项是「第 i 个门 → 第 i+1 个门」这一段的
/// 中点；最后一项是「最后一个门 → 绕回起点」的中点。这样 S1/S2/S3 三个
/// 标签落在各自分段中间，而不是压在计时门上。
///
/// 计算在米坐标上做，按累计弧长取半程；任一门投影失败时回退到两门地理中点。
List<GeoPoint> sectorLabelPositions({
  required List<GeoPoint> centerline,
  required List<GeoPoint> gates,
}) {
  if (centerline.length < 2 || gates.isEmpty) return const [];
  final cosLat0 = math.cos(centerline.first.lat * math.pi / 180).clamp(0.01, 1.0);
  final lon0 = centerline.first.lon;
  final lat0 = centerline.first.lat;
  MeterPoint toM(GeoPoint g) => (
    x: (g.lon - lon0) * cosLat0 * 111320,
    y: (g.lat - lat0) * 110540,
  );
  final clM = centerline.map(toM).toList();

  // 累计弧长（米）。
  final cum = <double>[0];
  for (var i = 1; i < clM.length; i++) {
    final dx = clM[i].x - clM[i - 1].x;
    final dy = clM[i].y - clM[i - 1].y;
    cum.add(cum.last + math.sqrt(dx * dx + dy * dy));
  }
  final total = cum.last;
  if (total <= 0) return [for (final _ in gates) gates.first];

  // 把一个门点吸附到中心线弧长坐标（取最近中心线段的投影位置）。
  double arcOf(MeterPoint g) {
    var bestD = double.infinity;
    var bestArc = 0.0;
    for (var i = 0; i + 1 < clM.length; i++) {
      final ax = clM[i].x;
      final ay = clM[i].y;
      final bx = clM[i + 1].x;
      final by = clM[i + 1].y;
      final dx = bx - ax;
      final dy = by - ay;
      final segLen2 = dx * dx + dy * dy;
      double t = segLen2 <= 0
          ? 0
          : ((g.x - ax) * dx + (g.y - ay) * dy) / segLen2;
      t = t.clamp(0.0, 1.0);
      final px = ax + t * dx;
      final py = ay + t * dy;
      final d = (g.x - px) * (g.x - px) + (g.y - py) * (g.y - py);
      if (d < bestD) {
        bestD = d;
        bestArc = cum[i] + t * (cum[i + 1] - cum[i]);
      }
    }
    return bestArc;
  }

  MeterPoint pointAtArc(double arc) {
    var a = arc % total;
    if (a < 0) a += total;
    for (var i = 0; i + 1 < clM.length; i++) {
      if (a <= cum[i + 1]) {
        final seg = cum[i + 1] - cum[i];
        final t = seg <= 0 ? 0.0 : (a - cum[i]) / seg;
        return (
          x: clM[i].x + t * (clM[i + 1].x - clM[i].x),
          y: clM[i].y + t * (clM[i + 1].y - clM[i].y),
        );
      }
    }
    return clM.last;
  }

  MeterPoint geoMid(GeoPoint a, GeoPoint b) {
    final ma = toM(a);
    final mb = toM(b);
    return (x: (ma.x + mb.x) / 2, y: (ma.y + mb.y) / 2);
  }

  final arcs = [for (final g in gates) arcOf(toM(g))];
  final out = <GeoPoint>[];
  for (var i = 0; i < gates.length; i++) {
    final next = (i + 1) % gates.length;
    MeterPoint mid;
    if (gates.length == 1) {
      mid = toM(gates.first);
    } else {
      var a = arcs[i];
      var b = arcs[next];
      if (next == 0) b += total; // 绕回起点
      if (b < a) b += total;
      mid = pointAtArc((a + b) / 2);
    }
    out.add(
      GeoPoint(
        lat0 + mid.y / 110540,
        lon0 + mid.x / (cosLat0 * 111320),
      ),
    );
  }
  // 门点全落在中心线外时的兜底：用地理中点，避免标签消失。
  for (var i = 0; i < out.length; i++) {
    if (!out[i].lat.isFinite || !out[i].lon.isFinite) {
      final g = geoMid(gates[i], gates[(i + 1) % gates.length]);
      out[i] = GeoPoint(
        lat0 + g.y / 110540,
        lon0 + g.x / (cosLat0 * 111320),
      );
    }
  }
  return out;
}
