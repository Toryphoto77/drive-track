import 'dart:math' as math;

import 'models.dart';

/// 街道模式实时贴路：把定位点约束到行进方向一致的路面走廊内。
///
/// 诚实规则：无路网 / 无宽度数据 / 无可用路段 / 投影距离超限时，
/// 回退旧的中心线行为（或原样返回），绝不编一个假位置、绝不猜路面宽度。
/// 贴路只改坐标显示，不改速度、航向与时间戳，也不改落盘轨迹。

/// 贴路最大距离（米）：超出则认为不在路上，不贴。
const double maxSnapDistanceM = 30;

/// 路段方向与行进方向的最大夹角（度）：超出则不贴——双向路的
/// 对向车道方向差约 180°，第一遍一定会被排除。
const double maxSnapHeadingDiffDeg = 45;

/// 路网缓存有效半径（米）/ 有效期：移出范围或过期才重拉。
const double roadCacheRadiusM = 300;
const int roadCacheTtlMs = 120000;

/// 带路面宽度的可贴路路段。
/// [widthM] 为 0 表示未知（旧缓存 / 无 tag 数据源），此时回退
/// 旧的中心线吸附，不编造宽度。
class SnapWay {
  final List<(double, double)> points; // (lat, lon)
  final double widthM;
  final bool oneway;

  const SnapWay(
    this.points, {
    this.widthM = 0,
    this.oneway = false,
  });
}

typedef RoadCorridorFetcher = Future<List<SnapWay>?> Function(
  double lat,
  double lon,
);

double _angleDiffDeg(double a, double b) {
  var d = (a - b).abs() % 360;
  if (d > 180) d = 360 - d;
  return d;
}

double _segmentBearing(double lat1, double lon1, double lat2, double lon2) {
  final dLon = (lon2 - lon1) * math.pi / 180;
  final p1 = lat1 * math.pi / 180;
  final p2 = lat2 * math.pi / 180;
  final y = math.sin(dLon) * math.cos(p2);
  final x =
      math.cos(p1) * math.sin(p2) -
      math.sin(p1) * math.cos(p2) * math.cos(dLon);
  return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
}

/// 把一点贴到给定路网中与 [headingDeg] 同向的最近路段上。
/// 两遍挑路：第一遍只认方向差 ≤45° 的路段（双向路对向车道
/// 方向差约 180°，直接排除）；第一遍无可用路段时，第二遍按
/// 路段直线方向认路（方向差 ≤45° 或 ≥135°），覆盖单线双向路
/// 的节点顺序与行进方向相反的情况。两遍都无可用路段、或投影
/// 距离超 [maxSnapM] 时原样返回。
///
/// 这是旧的中心线行为，仅作无宽度数据时的回退 / 落盘口径保留。
({double lat, double lon}) snapToRoad({
  required double lat,
  required double lon,
  required double headingDeg,
  required List<List<(double, double)>> ways,
  double maxSnapM = maxSnapDistanceM,
  double maxHeadingDiffDeg = maxSnapHeadingDiffDeg,
}) {
  ({double lat, double lon})? pick(bool Function(double diff) accept) {
    var bestLat = lat;
    var bestLon = lon;
    var bestD = double.infinity;
    for (final way in ways) {
      for (var i = 0; i < way.length - 1; i++) {
        final a = way[i];
        final b = way[i + 1];
        final segBrg = _segmentBearing(a.$1, a.$2, b.$1, b.$2);
        if (!accept(_angleDiffDeg(segBrg, headingDeg))) continue;
        // 等距圆柱近似投影（街道尺度下足够，与 tunnel_gap 一致）。
        final dx = (b.$2 - a.$2) * math.cos(a.$1 * math.pi / 180);
        final dy = b.$1 - a.$1;
        final px = (lon - a.$2) * math.cos(a.$1 * math.pi / 180);
        final py = lat - a.$1;
        final len2 = dx * dx + dy * dy;
        final t = len2 <= 0
            ? 0.0
            : ((px * dx + py * dy) / len2).clamp(0.0, 1.0);
        final candLat = a.$1 + dy * t;
        final candLon = a.$2 + (dx * t) / math.cos(a.$1 * math.pi / 180);
        final d = haversineM(lat, lon, candLat, candLon);
        if (d < bestD) {
          bestD = d;
          bestLat = candLat;
          bestLon = candLon;
        }
      }
    }
    if (bestD <= maxSnapM) return (lat: bestLat, lon: bestLon);
    return null;
  }

  return pick((diff) => diff <= maxHeadingDiffDeg) ??
      pick(
        (diff) => diff <= maxHeadingDiffDeg || diff >= 180 - maxHeadingDiffDeg,
      ) ??
      (lat: lat, lon: lon);
}

/// 路面走廊吸附（只用于显示）：
/// - 已知宽度的 way 才参与；点已在走廊内 → 原样保留横向车道偏移；
/// - 超出半宽 → 只夹到路面边缘，不拉到中心线；
/// - 只认同向 way，不再用第二遍反向匹配（避免路口航向抖动吸到对向车道）；
/// - 没有任何宽度数据时，回退 [snapToRoad] 的旧行为。
({double lat, double lon}) snapToRoadCorridor({
  required double lat,
  required double lon,
  required double headingDeg,
  required List<SnapWay> ways,
  double maxSnapM = maxSnapDistanceM,
  double maxHeadingDiffDeg = maxSnapHeadingDiffDeg,
}) {
  final known = ways.where((w) => w.widthM > 0 && w.points.length >= 2);
  if (known.isEmpty) {
    return snapToRoad(
      lat: lat,
      lon: lon,
      headingDeg: headingDeg,
      ways: ways.map((w) => w.points).toList(),
      maxSnapM: maxSnapM,
      maxHeadingDiffDeg: maxHeadingDiffDeg,
    );
  }

  ({double lat, double lon, double excess, double d})? best;
  for (final way in known) {
    final half = way.widthM / 2;
    final pts = way.points;
    for (var i = 0; i < pts.length - 1; i++) {
      final a = pts[i];
      final b = pts[i + 1];
      final segBrg = _segmentBearing(a.$1, a.$2, b.$1, b.$2);
      // 收紧：走廊路径不认反向 way，避免吸到对向车道。
      if (_angleDiffDeg(segBrg, headingDeg) > maxHeadingDiffDeg) continue;
      final dx = (b.$2 - a.$2) * math.cos(a.$1 * math.pi / 180);
      final dy = b.$1 - a.$1;
      final px = (lon - a.$2) * math.cos(a.$1 * math.pi / 180);
      final py = lat - a.$1;
      final len2 = dx * dx + dy * dy;
      final t = len2 <= 0
          ? 0.0
          : ((px * dx + py * dy) / len2).clamp(0.0, 1.0);
      final projLat = a.$1 + dy * t;
      final projLon = a.$2 + (dx * t) / math.cos(a.$1 * math.pi / 180);
      final d = haversineM(lat, lon, projLat, projLon);
      if (d > maxSnapM) continue;
      final excess = d > half ? d - half : 0.0;
      // 走廊内保留原始点；走廊外只朝投影方向移动超额距离（夹到路边）。
      final ratio = d > 0 ? excess / d : 0.0;
      final outLat = lat + (projLat - lat) * ratio;
      final outLon = lon + (projLon - lon) * ratio;
      final better = best == null ||
          excess < best.excess - 1e-9 ||
          ((excess - best.excess).abs() < 1e-9 && d < best.d);
      if (better) {
        best = (lat: outLat, lon: outLon, excess: excess, d: d);
      }
    }
  }
  if (best == null) return (lat: lat, lon: lon);
  return (lat: best.lat, lon: best.lon);
}

/// 路网缓存 + 贴路入口：缓存按中心点 300 米 / 120 秒失效；
/// 取数失败不抛错，只沿用旧缓存、无缓存时不贴。
class RoadSnapper {
  List<SnapWay> _ways = const [];
  double? _cacheLat, _cacheLon;
  int _fetchedAtMs = 0;
  bool _fetching = false;

  bool get hasRoads => _ways.isNotEmpty;

  /// 测试注入路网（跳过网络，宽度未知 → 回退旧行为）。
  /// 仅供测试经 Recorder.setRoadWaysForTest 调用。
  void setWaysForTest(
    List<List<(double, double)>> ways, {
    double lat = 0,
    double lon = 0,
  }) {
    setCorridorWaysForTest(
      ways.map((p) => SnapWay(p)).toList(),
      lat: lat,
      lon: lon,
    );
  }

  /// 测试注入带宽度的路网。
  void setCorridorWaysForTest(
    List<SnapWay> ways, {
    double lat = 0,
    double lon = 0,
  }) {
    _ways = ways;
    _cacheLat = lat;
    _cacheLon = lon;
    _fetchedAtMs = DateTime.now().millisecondsSinceEpoch;
  }

  /// 缓存失效时拉一次路网（调用方注入 fetcher；未注入 = 无路网）。
  /// 进行中重复调用直接返回，不并发；失败沿用旧缓存。
  Future<void> refreshIfNeeded(
    double lat,
    double lon,
    RoadCorridorFetcher? fetcher,
  ) async {
    if (fetcher == null || _fetching) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_cacheLat != null &&
        now - _fetchedAtMs < roadCacheTtlMs &&
        haversineM(lat, lon, _cacheLat!, _cacheLon!) < roadCacheRadiusM) {
      return;
    }
    _fetching = true;
    try {
      final ways = await fetcher(lat, lon);
      if (ways != null && ways.isNotEmpty) {
        _ways = ways;
        _cacheLat = lat;
        _cacheLon = lon;
        _fetchedAtMs = now;
      }
    } catch (_) {
      // 取数失败：沿用旧缓存，不贴坏轨迹。
    } finally {
      _fetching = false;
    }
  }

  /// 旧口径：贴中心线（落盘/兼容用）；无缓存时原样返回。
  ({double lat, double lon}) snap(double lat, double lon, double headingDeg) {
    if (_ways.isEmpty) return (lat: lat, lon: lon);
    return snapToRoad(
      lat: lat,
      lon: lon,
      headingDeg: headingDeg,
      ways: _ways.map((w) => w.points).toList(),
    );
  }

  /// 显示口径：路面走廊内保留横向偏移，走廊外夹到路边。
  ({double lat, double lon}) snapDisplay(
    double lat,
    double lon,
    double headingDeg,
  ) {
    if (_ways.isEmpty) return (lat: lat, lon: lon);
    return snapToRoadCorridor(
      lat: lat,
      lon: lon,
      headingDeg: headingDeg,
      ways: _ways,
    );
  }

  void reset() {
    _ways = const [];
    _cacheLat = null;
    _cacheLon = null;
    _fetchedAtMs = 0;
  }
}
