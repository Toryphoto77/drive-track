/// 赛道中心线高程补全（纯算法，可单测）。
///
/// 目标：给赛道的每个中心线点 [lat, lon] 补一个可信海拔，供 3D 起伏渲染。
/// 两级数据源，优先级从高到低：
/// 1. 设备回流：用户跑过的行程轨迹点（含气压计 / GPS 海拔，且 altValid=true）
///    按空间最近距离把海拔"回流"到中心线点；只有足够近（默认 60m）才采信，
///    这是用户在自己赛道上真实测得的高程，最准。
/// 2. DEM 补齐：中心线剩余没有设备海拔的点，用外部 DEM 采样值补齐
///    （调用方负责取数，本模块只负责把采样值合并进来并平滑）。
///
/// 设计原则：
/// - 不编造海拔：没有设备点、也没有 DEM 值的段落返回 null（该点不参与 3D 起伏）；
/// - 气压高度有噪声：合并后按中心线弧长做滑动平均，避免 3D 曲线抖动；
/// - 不碰地图瓦片、不画国界：DEM 只是"某坐标→海拔数字"，合规边界清晰。
library;

import 'dart:math' as math;

/// 一个带海拔的参考点（来自行程轨迹或 DEM 采样）。
class ElevationRef {
  final double lat;
  final double lon;
  final double alt;

  const ElevationRef({required this.lat, required this.lon, required this.alt});
}

/// 中心线一个点的高程结果。
class TrackElevationPoint {
  final double lat;
  final double lon;

  /// 海拔（米）。null = 无任何可信来源，不画起伏。
  final double? alt;

  /// 海拔来源：'device'（设备回流）/ 'dem'（DEM 补齐）/ null（无数据）。
  final String? source;

  const TrackElevationPoint({
    required this.lat,
    required this.lon,
    this.alt,
    this.source,
  });
}

/// 完整赛道高程剖面。
class TrackElevation {
  final List<TrackElevationPoint> points;

  /// 有海拔的点数。
  int get covered => points.where((p) => p.alt != null).length;

  /// 覆盖率 0~1。
  double get coverage => points.isEmpty ? 0 : covered / points.length;

  /// 最低 / 最高海拔（仅有数据点），无数据时为 null。
  double? get minAlt {
    final vals = points.where((p) => p.alt != null).map((p) => p.alt!).toList();
    if (vals.isEmpty) return null;
    return vals.reduce(math.min);
  }

  double? get maxAlt {
    final vals = points.where((p) => p.alt != null).map((p) => p.alt!).toList();
    if (vals.isEmpty) return null;
    return vals.reduce(math.max);
  }

  /// 总落差（最高 - 最低），无数据时 0。
  double get relief {
    final lo = minAlt;
    final hi = maxAlt;
    return (lo == null || hi == null) ? 0 : hi - lo;
  }

  const TrackElevation({required this.points});
}

double _haversineM(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  final dLat = (lat2 - lat1) * math.pi / 180;
  final dLon = (lon2 - lon1) * math.pi / 180;
  final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1 * math.pi / 180) *
          math.cos(lat2 * math.pi / 180) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return 2 * r * math.asin(math.sqrt(a.clamp(0.0, 1.0)));
}

/// 给中心线上的每个点找最近的 [refs]，距离 <= [maxMatchM] 才采信其海拔。
///
/// 返回点序与 [centerline] 一致；没有近邻参考点的位置 alt/source 为 null，
/// 留给后续 DEM 补齐。[refs] 为空时全部返回 null。
List<TrackElevationPoint> matchDeviceElevation(
  List<({double lat, double lon})> centerline,
  List<ElevationRef> refs, {
  double maxMatchM = 60,
}) {
  if (refs.isEmpty) {
    return [
      for (final p in centerline)
        TrackElevationPoint(lat: p.lat, lon: p.lon),
    ];
  }
  return [
    for (final p in centerline)
      () {
        var bestD = double.infinity;
        double? bestAlt;
        for (final r in refs) {
          final d = _haversineM(p.lat, p.lon, r.lat, r.lon);
          if (d < bestD) {
            bestD = d;
            bestAlt = r.alt;
          }
        }
        if (bestAlt != null && bestD <= maxMatchM) {
          return TrackElevationPoint(
            lat: p.lat,
            lon: p.lon,
            alt: bestAlt,
            source: 'device',
          );
        }
        return TrackElevationPoint(lat: p.lat, lon: p.lon);
      }(),
  ];
}

/// 用 DEM 采样值补齐设备回流后仍为空的点。
///
/// [demSamples] 与 [points] 等长，逐位对应；某位为 null 表示该点 DEM 也取不到。
/// 已有设备海拔的点不受影响。
List<TrackElevationPoint> fillWithDem(
  List<TrackElevationPoint> points,
  List<double?> demSamples,
) {
  final n = math.min(points.length, demSamples.length);
  final out = <TrackElevationPoint>[...points];
  for (var i = 0; i < n; i++) {
    if (out[i].alt != null) continue;
    final v = demSamples[i];
    if (v == null || !v.isFinite) continue;
    out[i] = TrackElevationPoint(
      lat: out[i].lat,
      lon: out[i].lon,
      alt: v,
      source: 'dem',
    );
  }
  return out;
}

/// 按中心线弧长对海拔做滑动平均，平滑气压/DEM 噪声。
///
/// 只用有值的点做窗口平均；空点保持空，不把 null 当 0 拉低曲线。
List<TrackElevationPoint> smoothByDistance(
  List<TrackElevationPoint> points, {
  double windowM = 40,
}) {
  if (points.length < 3) return points;
  final dists = <double>[0];
  for (var i = 1; i < points.length; i++) {
    dists.add(
      dists.last +
          _haversineM(
            points[i - 1].lat,
            points[i - 1].lon,
            points[i].lat,
            points[i].lon,
          ),
    );
  }
  final half = windowM / 2;
  return [
    for (var i = 0; i < points.length; i++)
      () {
        if (points[i].alt == null) return points[i];
        var sum = 0.0;
        var count = 0;
        for (var k = 0; k < points.length; k++) {
          if ((dists[k] - dists[i]).abs() <= half && points[k].alt != null) {
            sum += points[k].alt!;
            count++;
          }
        }
        if (count == 0) return points[i];
        return TrackElevationPoint(
          lat: points[i].lat,
          lon: points[i].lon,
          alt: sum / count,
          source: points[i].source,
        );
      }(),
  ];
}

/// 归一化到 0~1 的相对高度（用于 3D 垂直夸张），无落差时全 0。
List<double> normalizedHeights(TrackElevation elev) {
  final lo = elev.minAlt;
  final hi = elev.maxAlt;
  if (lo == null || hi == null || hi - lo < 0.5) {
    return elev.points.map((_) => 0.0).toList();
  }
  final span = hi - lo;
  return [
    for (final p in elev.points) p.alt == null ? 0.0 : (p.alt! - lo) / span,
  ];
}

/// 组装完整高程剖面：设备回流 → DEM 补齐 → 距离平滑。
TrackElevation buildTrackElevation({
  required List<({double lat, double lon})> centerline,
  required List<ElevationRef> deviceRefs,
  List<double?> demSamples = const [],
  double maxMatchM = 60,
  double smoothWindowM = 40,
}) {
  final matched = matchDeviceElevation(
    centerline,
    deviceRefs,
    maxMatchM: maxMatchM,
  );
  final filled = demSamples.isEmpty ? matched : fillWithDem(matched, demSamples);
  final smoothed = smoothByDistance(filled, windowM: smoothWindowM);
  return TrackElevation(points: smoothed);
}
