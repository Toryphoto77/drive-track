/// 按当前定位自动匹配最近赛道。
///
/// 到达场地后不必再在长列表里翻找：用定位点到各赛道中心线顶点的
/// 最近距离做匹配，只在 [maxDistanceM] 内、且带完整中心线与起终点的
/// 赛道参与，避免误选缺少几何的草稿或远处赛道。
import 'models.dart';
import 'track_creation.dart' show GeoPoint;
import 'track_library.dart';

class TrackMatch {
  const TrackMatch({required this.package, required this.distanceM});

  final TrackPackage package;

  /// 定位点到该赛道中心线的最近距离（米）。
  final double distanceM;
}

/// 定位点到赛道中心线的最短距离（米）；无有效几何时返回 null。
///
/// 供 [matchTrackAt] / [matchTracksNear] 共用，避免两处各写一套
/// “只认完整中心线与起终点”的判定。
double? _distanceToTrack(GeoPoint here, TrackPackage pkg) {
  if (!pkg.hasCenterline || pkg.start == null || pkg.finish == null) {
    return null;
  }
  var min = double.infinity;
  for (final p in pkg.centerline) {
    final d = haversineM(here.lat, here.lon, p.lat, p.lon);
    if (d < min) min = d;
  }
  return min.isFinite ? min : null;
}

/// [here] 为 null（无有效定位）时返回 null，绝不猜测。
TrackMatch? matchTrackAt(
  GeoPoint? here,
  List<TrackPackage> packages, {
  double maxDistanceM = 300,
}) {
  if (here == null) return null;
  TrackMatch? best;
  for (final pkg in packages) {
    final d = _distanceToTrack(here, pkg);
    if (d == null || d > maxDistanceM) continue;
    if (best == null || d < best.distanceM) {
      best = TrackMatch(package: pkg, distanceM: d);
    }
  }
  return best;
}

/// 附近赛道列表（按距离从近到远），用于“自动匹配”面板一次展示多条候选。
///
/// 与 [matchTrackAt] 同样的准入条件：需有完整中心线与起终点，且在
/// [maxDistanceM] 半径内。[here] 为 null 时返回空列表，绝不猜测。
/// [limit] 限制返回条数，避免结算页一次铺开过多卡片。
List<TrackMatch> matchTracksNear(
  GeoPoint? here,
  List<TrackPackage> packages, {
  double maxDistanceM = 3000,
  int limit = 5,
}) {
  if (here == null) return const [];
  final matches = <TrackMatch>[];
  for (final pkg in packages) {
    final d = _distanceToTrack(here, pkg);
    if (d == null || d > maxDistanceM) continue;
    matches.add(TrackMatch(package: pkg, distanceM: d));
  }
  matches.sort((a, b) => a.distanceM.compareTo(b.distanceM));
  if (matches.length > limit) matches.removeRange(limit, matches.length);
  return List.unmodifiable(matches);
}
