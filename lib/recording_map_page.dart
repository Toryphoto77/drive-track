/// v1.3.2：记录页实时 Map 分页（第 1 页，计时页 / 地图页左右滑）。
///
/// 只看不操作：本页不放任何操作按钮（暂停 / 结束 / 标记都在第 0 页）。
/// 固定视口，不跟随平移 / 缩放手势。街道模式框住已录轨迹。
/// 赛道模式有已知中心线时框住赛道本身，不把整段行程并进范围。
///
/// 数据口径（与分析页一致，不编数）：
/// - 底图按模式选择：赛道使用卫星瓦片（默认高德 webst GCJ-02，可在
///   设置页切谷歌 WGS-84），叠加点随源转换；街道使用路网瓦片（默认
///   高德深色影像路网 style=8，可在设置页切谷歌 lyrs=m）；高德失败时
///   整幅切 CARTO dark_all / OSM，此时叠加层用回原始 WGS-84。两种
///   模式都复用 [AnalysisGeoProjector]，但绝不混用坐标系，否则叠加层
///   会与底图错位。
/// - 赛道中心线只用包经纬度实点（[TrackPackage.centerline]），
///   起终点 / 分段点只用包与计时器已采用的经纬度实点；
///   目录归一化轮廓（[TrackInfo]）不是经纬度，绝不画到地图上。
/// - 已录轨迹只用 GPS 实测点连线；无有效位置时不画当前位置箭头。
/// - 回落：赛道卫星瓦片累计失败达到
///   [satelliteFallbackFailureThreshold]（3 张），或街道三个源都失败，
///   才自动回落示意图（深色底 + 中心线 / 轨迹 / 箭头），
///   不弹错、不白屏，状态行写明“地图未加载，已显示示意图”。
/// - 无点（中心线与轨迹都空）时显示占位文案“暂无位置，等待定位”，
///   不画假线。单点 / 全部重合时以该点为中心扩一小框（约 ±220 m），
///   保证 bounds 计算不除零、箭头仍有可画的视口。
/// 不做离线瓦片下载，不做 3D 地图回放。
///
/// v1.3.4：幽灵车叠加——调用方按参考圈（本节最佳圈）插值出位置
/// （ghostPositionForLap / ghostPositionAt 纯函数），本页只画一个
/// 空心青色箭头 + 左上角图例；门控缺一不可（见 main.dart 调用处）。
///
/// 已知赛道（中心线至少 2 点）打开即锁在该赛道上，不等第一次过
/// 起终点线。[showTrackOverlayFor] 在 hasKnownCircuit 时即为真，
/// 视口由 [circuitMapFrame] 只框中心线，并入落在赛道附近的车与
/// 幽灵车。画出的轨迹只保留赛道附近的点，进城路不会把画面拉成
/// 城市图。没有中心线时仍等第一次过线才画起终点 / 分段点。状态行
/// 过线前仍是“等待通过起终点线”（[trackMapStatusLine]）。幽灵车
/// 另有门控（有参考圈才画），与叠加层不是同一个状态。

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'amap_service.dart';
import 'cached_map_tile.dart';
import 'cellular_image.dart';
import 'map_tile_source.dart';
import 'models.dart';
import 'satellite_tiles.dart';
import 'track_analysis_geo.dart';
import 'track_timing.dart';

/// 街道模式底图源（整幅切换，不逐张混源）。
///
/// v1.8.1：旧实现只走高德 webrd01 + style=7 单源，国内单主机限流时
/// 约 80% 瓦片失败、几乎什么都显示不出来。现改为：
/// 1. [amap] 高德深色影像路网（style=8，host 轮转，GCJ-02）；
/// 2. [carto] CARTO dark_all 深色路网（WGS-84，海外可用）；
/// 3. [osm] OSM 标准路网（WGS-84，最后兜底）。
/// 同一源连续失败 3 张才整幅切下一源；全部失败才回落示意图。
///
/// v1.8.3：新增 [google] 路网（WGS-84）。用户在设置页选「谷歌」时
/// 主链为 google → amap → carto → osm（谷歌国内不可达时回落高德）；
/// 选「高德」（默认）时主链为 amap → carto → osm。
enum StreetTileSource { google, amap, carto, osm }

String _streetTileUrl(StreetTileSource src, int z, int x, int y) {
  switch (src) {
    case StreetTileSource.google:
      return roadTileUrl(MapTileSource.google, z, x, y);
    case StreetTileSource.amap:
      return amapTileUrl(z, x, y);
    case StreetTileSource.carto:
      return 'https://basemaps.cartocdn.com/dark_all/$z/$x/$y.png';
    case StreetTileSource.osm:
      return 'https://tile.openstreetmap.org/$z/$x/$y.png';
  }
}

String _streetTileAttribution(StreetTileSource src) => switch (src) {
  StreetTileSource.google => googleTileAttribution,
  StreetTileSource.amap => amapTileAttribution,
  StreetTileSource.carto => '© OpenStreetMap contributors © CARTO',
  StreetTileSource.osm => '© OpenStreetMap contributors',
};

/// 高德源用 GCJ-02；谷歌 / CARTO / OSM 用 WGS-84。叠加层坐标必须随
/// 源切换，否则会与底图错位（高德偏差可达约 500 米）。
bool _streetUsesGcj(StreetTileSource src) => src == StreetTileSource.amap;

/// v1.3.4：幽灵车插值纯函数（参考圈 = 本节最佳圈）。
///
/// 口径：[lapPoints] 为已按参考圈起止切出的轨迹点，[elapsedMs] 为
/// 相对圈起点的用时（调用方传 LapTimer.currentLapMs，已扣暂停；
/// 参考圈切片 elapsed 是原始时间，但计入圈不会有超 30 秒停留，
/// 停留圈不计入最佳圈，漂移可忽略）。
/// - elapsed < 0 或点数 < 2 时返回 null（无幽灵车）；
/// - 超出参考圈时长时钳制到最后一个点（幽灵车在终点线等），
///   朝向取末段行进方向；
/// - 两点之间按时间线性插值经纬度，朝向取该段行进方向（0° = 北）。
double ghostBearingDeg(double lat1, double lon1, double lat2, double lon2) {
  final meanLat = (lat1 + lat2) / 2 * math.pi / 180;
  final dx = (lon2 - lon1) * math.cos(meanLat);
  final dy = lat2 - lat1;
  if (dx == 0 && dy == 0) return 0;
  var deg = math.atan2(dx, dy) * 180 / math.pi;
  if (deg < 0) deg += 360;
  return deg;
}

({double lat, double lon, double headingDeg})? ghostPositionAt(
  List<TrackPoint> lapPoints,
  int elapsedMs,
) {
  if (elapsedMs < 0 || lapPoints.length < 2) return null;
  final t0 = lapPoints.first.timeMs;
  final target = t0 + elapsedMs;
  if (target >= lapPoints.last.timeMs) {
    var i = lapPoints.length - 2;
    while (i > 0 &&
        lapPoints[i].lat == lapPoints[i + 1].lat &&
        lapPoints[i].lon == lapPoints[i + 1].lon) {
      i--;
    }
    return (
      lat: lapPoints.last.lat,
      lon: lapPoints.last.lon,
      headingDeg: ghostBearingDeg(
        lapPoints[i].lat,
        lapPoints[i].lon,
        lapPoints.last.lat,
        lapPoints.last.lon,
      ),
    );
  }
  for (var i = 0; i < lapPoints.length - 1; i++) {
    final a = lapPoints[i];
    final b = lapPoints[i + 1];
    if (target >= a.timeMs && target <= b.timeMs) {
      final span = b.timeMs - a.timeMs;
      final f = span <= 0 ? 0.0 : (target - a.timeMs) / span;
      return (
        lat: a.lat + (b.lat - a.lat) * f,
        lon: a.lon + (b.lon - a.lon) * f,
        headingDeg: ghostBearingDeg(a.lat, a.lon, b.lat, b.lon),
      );
    }
  }
  return null;
}

/// 从全部轨迹点里按 [lap] 起止切出参考圈，再按 [elapsedMs] 插值。
/// 圈内无点（点数 < 2）时返回 null，不画假幽灵车。
({double lat, double lon, double headingDeg})? ghostPositionForLap(
  List<TrackPoint> points,
  Lap lap,
  int elapsedMs,
) {
  if (elapsedMs < 0) return null;
  final slice = points
      .where((p) => p.timeMs >= lap.startMs && p.timeMs <= lap.endMs)
      .toList();
  return ghostPositionAt(slice, elapsedMs);
}

/// 中心线与已录轨迹的并集视口；两边都空时返回 null（调用方显示占位）。
/// 单点或全部重合时以该点为中心扩一小框（约 ±220 m），不除零。
/// 赛道模式不要直接拿整段行程调用本函数，用 [circuitMapFrame]。
GeoBounds? recordingMapBounds(List<GeoPoint> centerline, List<GeoPoint> trail) {
  final pts = <({double lat, double lon})>[
    ...centerline.map((p) => (lat: p.lat, lon: p.lon)),
    ...trail.map((p) => (lat: p.lat, lon: p.lon)),
  ];
  if (pts.isEmpty) return null;
  final bounds = analysisGeoBounds(pts);
  if (bounds != null) return bounds;
  final p = pts.first;
  return (
    minLat: p.lat - 0.002,
    maxLat: p.lat + 0.002,
    minLon: p.lon - 0.002,
    maxLon: p.lon + 0.002,
  );
}

/// 赛道外沿、维修区和定位抖动都在这个量级以内。再远的点属于
/// 进城路：不参与定框，也不画进赛道图。
const double circuitCameraMarginM = 400;

/// 点是否落在 [bounds] 外扩 [marginM] 米之内（含框内）。
bool pointWithinBoundsMargin(
  GeoBounds bounds,
  double lat,
  double lon, {
  double marginM = circuitCameraMarginM,
}) {
  final midLat = (bounds.minLat + bounds.maxLat) / 2 * math.pi / 180;
  final cosLat = math.cos(midLat).abs().clamp(0.01, 1.0);
  final dLat = marginM / 110540.0;
  final dLon = marginM / (111320.0 * cosLat);
  return lat >= bounds.minLat - dLat &&
      lat <= bounds.maxLat + dLat &&
      lon >= bounds.minLon - dLon &&
      lon <= bounds.maxLon + dLon;
}

/// 已知赛道的地图框。视口锁在中心线（并入起终点 / 分段点，以及
/// 落在赛道附近的车与幽灵车），不把远离赛道的轨迹并进范围。
/// 返回的轨迹只保留赛道附近的点，进城的那一段不会横穿赛道图。
/// 中心线不足 2 点、或范围退化且无法扩框时返回 null。
({GeoBounds bounds, List<GeoPoint> trail, List<int?> trailSectorIndexes})?
circuitMapFrame({
  required List<GeoPoint> centerline,
  GeoPoint? start,
  GeoPoint? finish,
  List<GeoPoint> sectorPoints = const [],
  List<GeoPoint> trail = const [],
  List<int?> trailSectorIndexes = const [],
  double? vehicleLat,
  double? vehicleLon,
  double? ghostLat,
  double? ghostLon,
  double marginM = circuitCameraMarginM,
}) {
  if (centerline.length < 2) return null;
  final base = <GeoPoint>[
    ...centerline,
    if (start != null) start,
    if (finish != null) finish,
    ...sectorPoints,
  ];
  final circuit = recordingMapBounds(base, const []);
  if (circuit == null) return null;
  final extra = <GeoPoint>[];
  if (vehicleLat != null &&
      vehicleLon != null &&
      vehicleLat != 0 &&
      vehicleLon != 0 &&
      pointWithinBoundsMargin(
        circuit,
        vehicleLat,
        vehicleLon,
        marginM: marginM,
      )) {
    extra.add(GeoPoint(vehicleLat, vehicleLon));
  }
  if (ghostLat != null &&
      ghostLon != null &&
      pointWithinBoundsMargin(circuit, ghostLat, ghostLon, marginM: marginM)) {
    extra.add(GeoPoint(ghostLat, ghostLon));
  }
  final bounds = extra.isEmpty
      ? circuit
      : (recordingMapBounds(base, extra) ?? circuit);
  final localTrail = <GeoPoint>[];
  final localSectorIndexes = <int?>[];
  final hasSectorIndexes = trailSectorIndexes.length == trail.length;
  for (var i = 0; i < trail.length; i++) {
    final p = trail[i];
    if (!pointWithinBoundsMargin(circuit, p.lat, p.lon, marginM: marginM)) {
      continue;
    }
    localTrail.add(p);
    if (hasSectorIndexes) localSectorIndexes.add(trailSectorIndexes[i]);
  }
  return (
    bounds: bounds,
    trail: localTrail,
    trailSectorIndexes: localSectorIndexes,
  );
}

/// 赛道叠加层是否显示（纯函数）。
/// - 街道模式恒真：街道本就没有起终点线要过，门控只针对赛道模式，
///   街道已录轨迹不受影响；
/// - 赛道模式只要已有已知中心线（[hasKnownCircuit]）就为真，打开
///   即框住赛道，不等第一次过线；
/// - 没有中心线时仍等第一次通过起终点线。过线后保持真
///   （调用方传入的 hasCrossedStartLine 一旦为真不再变假），
///   叠加层不因后续圈数变化而消失。
bool showTrackOverlayFor({
  required bool isTrack,
  required bool hasCrossedStartLine,
  bool hasKnownCircuit = false,
}) => !isTrack || hasKnownCircuit || hasCrossedStartLine;

/// v1.3.5：赛道模式 Map 页状态行（纯函数）：无计时器 → '等待定位'；
/// 未第一次过线 → '等待通过起终点线'；已过线 → '[圈标签] · 当前圈 [用时]'。
/// '等待通过起终点线'只在过线前出现，过线后不再出现。
String trackMapStatusLine({
  required bool hasTimer,
  required bool hasCrossedStartLine,
  required String lapLabel,
  required String currentLapDuration,
}) {
  if (!hasTimer) return '等待定位';
  if (!hasCrossedStartLine) return '等待通过起终点线';
  return '$lapLabel · 当前圈 $currentLapDuration';
}

/// 当前位置箭头三角形的三个顶点（朝向：0° = 北 / 屏幕上，顺时针为正）。
/// 尖角朝前 12px，底边在后 8px、半宽 7px。
({Offset tip, Offset baseLeft, Offset baseRight}) recordingMapArrowVertices(
  Offset center,
  double headingDeg,
) {
  final rad = headingDeg * math.pi / 180;
  final f = Offset(math.sin(rad), -math.cos(rad));
  final r = Offset(math.cos(rad), math.sin(rad));
  return (
    tip: center + f * 12,
    baseLeft: center - f * 8 - r * 7,
    baseRight: center - f * 8 + r * 7,
  );
}

/// 固定分段颜色：S1 青、S2 黄、S3 粉；与快慢 Delta 无关。
Color recordingSectorColor(int sectorIndex) => switch (sectorIndex) {
  0 => const Color(0xFF22D3EE),
  1 => const Color(0xFFFACC15),
  2 => const Color(0xFFF472B6),
  _ => Colors.white,
};

/// 一段同色实测轨迹；[sectorIndex] 为 null 时沿用原白色轨迹。
class RecordingTrailSegment {
  final List<GeoPoint> points;
  final int? sectorIndex;

  const RecordingTrailSegment({required this.points, this.sectorIndex});

  Color get color =>
      sectorIndex == null ? Colors.white : recordingSectorColor(sectorIndex!);
}

/// 按计时器给出的逐点分段索引切分轨迹。
/// 索引变化前的最后一个实测点由前后两段共用，保证线条连续；不插值、
/// 不编造过线点。索引缺失或数量不一致时返回原白色轨迹。
List<RecordingTrailSegment> recordingTrailSegments(
  List<GeoPoint> trail,
  List<int?> sectorIndexes,
) {
  if (trail.length < 2) return const [];
  if (sectorIndexes.length != trail.length) {
    return [RecordingTrailSegment(points: trail)];
  }
  final segments = <RecordingTrailSegment>[];
  var currentIndex = sectorIndexes.first;
  var points = <GeoPoint>[trail.first];
  for (var i = 1; i < trail.length; i++) {
    if (sectorIndexes[i] == currentIndex) {
      points.add(trail[i]);
      continue;
    }
    segments.add(
      RecordingTrailSegment(points: points, sectorIndex: currentIndex),
    );
    currentIndex = sectorIndexes[i];
    points = [trail[i - 1], trail[i]];
  }
  segments.add(
    RecordingTrailSegment(points: points, sectorIndex: currentIndex),
  );
  return segments;
}

/// 记录页实时地图页（第 1 页）：按模式显示卫星 / 路网底图，叠加中心线 /
/// 起终点 / 分段点 / 已录轨迹 / 当前位置箭头与底部状态行。只看不操作。
class RecordingMapPage extends StatefulWidget {
  /// 是否赛道模式（只决定调用方传什么数据，本页不另取状态）。
  final bool isTrack;

  /// 赛道中心线（经纬度实点；街道模式传空）。
  final List<GeoPoint> centerline;

  /// 包起终点（经纬度；街道模式为 null）。
  final GeoPoint? start;
  final GeoPoint? finish;

  /// 计时器已采用的分段点（经纬度实点，最多 2 点）。
  final List<GeoPoint> sectorPoints;

  /// 已录轨迹（经纬度实点）。
  final List<GeoPoint> trail;

  /// 计时器给出的逐点分段索引；空或长度不一致时轨迹保持白色。
  final List<int?> trailSectorIndexes;

  /// 当前位置（0 表示无效）与朝向（度，0 = 北）。
  final double curLat;
  final double curLon;
  final double curHeading;

  /// v1.3.4：幽灵车位置与朝向（调用方按参考圈插值算好；全为 null =
  /// 无幽灵车）。只在赛道模式 + 有最佳圈 + 已过发车圈 + 不在维修区
  /// 内 + 当前圈已开始计时时传值，街道模式不传。
  final double? ghostLat;
  final double? ghostLon;
  final double? ghostHeading;

  /// 赛道叠加层是否显示（调用方用 [showTrackOverlayFor] 算好传入；
  /// 默认 true = 不门控，兼容旧调用）。已知中心线时调用方在过线前
  /// 就传 true，本页随即把视口锁在赛道上。为假时不画中心线 / 起终点 /
  /// 分段点，视口只跟已录轨迹，只显示高德底图 + 当前位置箭头 + 轨迹。
  /// 幽灵车不受此门控影响（另有自己的门控）。街道模式调用方传 true。
  final bool showTrackOverlay;

  /// 调用方算好的紧凑状态行文本。
  final String statusLine;

  /// 是否加载在线瓦片底图。赛道记录页传 false：只画矢量赛道轮廓 /
  /// 轨迹 / 箭头，避免瓦片加载失败时整屏发黑，也无需网络。
  final bool useTiles;

  const RecordingMapPage({
    super.key,
    required this.isTrack,
    required this.centerline,
    required this.start,
    required this.finish,
    required this.sectorPoints,
    required this.trail,
    this.trailSectorIndexes = const [],
    required this.curLat,
    required this.curLon,
    required this.curHeading,
    this.ghostLat,
    this.ghostLon,
    this.ghostHeading,
    this.showTrackOverlay = true,
    required this.statusLine,
    this.useTiles = true,
  });

  @override
  State<RecordingMapPage> createState() => _RecordingMapPageState();
}

class _RecordingMapPageState extends State<RecordingMapPage> {
  /// 已失败过的瓦片 URL（去重计数；单张失败只计一次）。
  /// 赛道卫星源用总失败数判断回落；街道源按当前源单独计数。
  final Set<String> _failedTileUrls = {};

  /// 街道当前底图源（整幅切换）与该源已失败瓦片数。
  // v1.8.5 test29：街道默认从高德改成 OSM。OSM WGS-84 与手机 GPS / 硬件
  // GNSS 坐标系天然对齐，没有 GCJ-02 偏移；高德默认 GCJ-02 偏 500m。
  StreetTileSource _streetSource = StreetTileSource.osm;
  final Set<String> _streetFailedUrls = {};

  /// 街道源连续失败达阈值（3 张）且还有下一源时整幅切源；
  /// 已是最后一源（OSM）仍失败才回落示意图。
  static const int _streetSwitchFailures = 3;

  bool get _streetExhausted =>
      _streetSource == StreetTileSource.osm &&
      _streetFailedUrls.length >= _streetSwitchFailures;

  /// 在线瓦片是否已失败到需要回落。与 [RecordingMapPage.useTiles]
  /// 无关：关闭瓦片时本页不算“失败”，也不显示失败提示。
  bool get _tileFallback => widget.isTrack
      ? shouldFallbackToSchematic(_failedTileUrls.length)
      : _streetExhausted;

  void _onTrackTileError(String url) {
    if (_failedTileUrls.contains(url)) return;
    _failedTileUrls.add(url);
    // 图片加载失败发生在帧外，此处经 post-frame 再刷新，避免
    // 在 build 期间 setState。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  void _onStreetTileError(String url) {
    if (_streetFailedUrls.contains(url)) return;
    _streetFailedUrls.add(url);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 同一源连续失败 3 张即整幅切下一源，不逐张混源避免坐标系混用。
      // v1.8.5 test29：默认 OSM，回退链 osm → carto → amap → (示意图)。
      // 谷歌是独立入口，谷歌失败 → amap → carto → osm。
      final next = _nextStreetSource(_streetSource);
      if (next != null && _streetFailedUrls.length >= _streetSwitchFailures) {
        _streetSource = next;
        _streetFailedUrls.clear();
      }
      setState(() {});
    });
  }

  /// 回退链：osm → carto → amap；google → amap → carto → osm。
  /// 返回 null 时已到链尾，应回落示意图。
  static StreetTileSource? _nextStreetSource(StreetTileSource current) {
    switch (current) {
      case StreetTileSource.osm:
        return StreetTileSource.carto;
      case StreetTileSource.carto:
        return StreetTileSource.amap;
      case StreetTileSource.amap:
        return null; // 最后兜底是示意图
      case StreetTileSource.google:
        return StreetTileSource.amap;
    }
  }

  /// 用户在设置页选择的主源。默认 OSM（v1.8.5 test29 起）；显式选谷歌时
  /// 街道固定以 OSM 为主源；仅用户明确选择谷歌时沿用谷歌。
  StreetTileSource _streetSourceForGlobal() =>
      mapTileSourceStore.source == MapTileSource.google
      ? StreetTileSource.google
      : StreetTileSource.osm;

  /// 赛道卫星瓦片 URL：按地图源设置选高德（GCJ-02，z 限 17）或谷歌
  /// （WGS-84，z 限 19）。切源时调用方须同步切换叠加层坐标口径
  /// （见 build 内 trackGcj），否则错位。
  String _trackSatelliteUrl(int z, int x, int y) {
    if (mapTileSourceStore.source == MapTileSource.google) {
      final zz = z.clamp(googleTileMinZoom, googleTileMaxZoom);
      return satelliteTileUrlFor(MapTileSource.google, zz, x, y);
    }
    final zz = z.clamp(satelliteMinZoom, amapSatelliteMaxZoom);
    return amapSatelliteTileUrl(zz, x, y);
  }

  /// 赛道卫星是否用 GCJ-02（仅高德国内瓦片需要）。
  bool get _trackUsesGcj => widget.isTrack && mapTileSourceStore.source.usesGcj;

  /// 轨迹 GCJ 坐标转换缓存：wgsToGcjLocal 含三角函数，整条轨迹每帧重算
  /// 在长轨迹下很贵。rec.points 只增不减，这里只追加新点；仅在坐标系口径
  /// 切换（useGcj 变化）或轨迹被截断（长度回缩）时全量重建。
  List<GeoPoint>? _cachedMapTrail;
  bool _cachedMapTrailGcj = false;
  int _cachedMapTrailLen = -1;

  @override
  void initState() {
    super.initState();
    _streetSource = _streetSourceForGlobal();
    mapTileSourceStore.addListener(_onStoreChanged);
    mapTileSourceStore.load();
  }

  @override
  void dispose() {
    mapTileSourceStore.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    if (!mounted) return;
    setState(() {
      _streetSource = _streetSourceForGlobal();
      _streetFailedUrls.clear();
      _failedTileUrls.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    // 调用方未打开叠加层时不画中心线 / 起终点 / 分段点。已知赛道
    // 打开叠加层后，视口锁在赛道上，远处轨迹不参与定框。
    final overlayCenterline = widget.showTrackOverlay
        ? widget.centerline
        : const <GeoPoint>[];
    final overlayStart = widget.showTrackOverlay ? widget.start : null;
    final overlayFinish = widget.showTrackOverlay ? widget.finish : null;
    final overlaySectors = widget.showTrackOverlay
        ? widget.sectorPoints
        : const <GeoPoint>[];
    // 坐标口径随底图源切换：
    // - 街道：仅高德源（GCJ-02）需转换，切 CARTO/OSM/谷歌回 WGS-84；
    // - 赛道：地图源选「高德」时用高德卫星（GCJ-02）需转换，
    //   选「谷歌」时谷歌卫星为 WGS-84，不转换。
    // 框外点（包括无效的 0,0）由原转换函数原样返回。
    final streetGcj = !widget.isTrack && _streetUsesGcj(_streetSource);
    final useGcj = streetGcj || _trackUsesGcj;
    GeoPoint toMapPoint(GeoPoint p) {
      if (!useGcj) return p;
      final (la, lo) = wgsToGcjLocal(p.lat, p.lon);
      return GeoPoint(la, lo);
    }

    final mapCenterline = overlayCenterline.map(toMapPoint).toList();
    // 只追加新点，避免每帧对整条轨迹做含三角函数的 GCJ 转换。
    List<GeoPoint> mapTrail;
    if (_cachedMapTrail == null ||
        _cachedMapTrailGcj != useGcj ||
        widget.trail.length < _cachedMapTrailLen) {
      _cachedMapTrailGcj = useGcj;
      _cachedMapTrailLen = widget.trail.length;
      _cachedMapTrail = widget.trail.map(toMapPoint).toList();
      mapTrail = _cachedMapTrail!;
    } else {
      for (var i = _cachedMapTrailLen; i < widget.trail.length; i++) {
        _cachedMapTrail!.add(toMapPoint(widget.trail[i]));
      }
      _cachedMapTrailLen = widget.trail.length;
      mapTrail = _cachedMapTrail!;
    }
    final mapStart = overlayStart == null ? null : toMapPoint(overlayStart);
    final mapFinish = overlayFinish == null ? null : toMapPoint(overlayFinish);
    final mapSectors = overlaySectors.map(toMapPoint).toList();
    final (mapCurLat, mapCurLon) = useGcj
        ? wgsToGcjLocal(widget.curLat, widget.curLon)
        : (widget.curLat, widget.curLon);
    double? mapGhostLat;
    double? mapGhostLon;
    if (widget.ghostLat != null && widget.ghostLon != null) {
      final (la, lo) = useGcj
          ? wgsToGcjLocal(widget.ghostLat!, widget.ghostLon!)
          : (widget.ghostLat!, widget.ghostLon!);
      mapGhostLat = la;
      mapGhostLon = lo;
    }
    final frame = widget.isTrack && mapCenterline.length >= 2
        ? circuitMapFrame(
            centerline: mapCenterline,
            start: mapStart,
            finish: mapFinish,
            sectorPoints: mapSectors,
            trail: mapTrail,
            trailSectorIndexes: widget.trailSectorIndexes,
            vehicleLat: widget.curLat != 0 && widget.curLon != 0
                ? mapCurLat
                : null,
            vehicleLon: widget.curLat != 0 && widget.curLon != 0
                ? mapCurLon
                : null,
            ghostLat: mapGhostLat,
            ghostLon: mapGhostLon,
          )
        : null;
    final bounds = frame?.bounds ?? recordingMapBounds(mapCenterline, mapTrail);
    final paintedTrail = frame?.trail ?? mapTrail;
    if (bounds == null) {
      return Container(
        color: const Color(0xFF0A0A0A),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('暂无位置，等待定位',
              style: TextStyle(color: Colors.white54, fontSize: 13),
            ),
            const SizedBox(height: 8),
            Text(
              widget.statusLine,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 320.0;
        final height = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 320.0;
        final zoom = analysisGeoZoom(
          bounds: bounds,
          widthPx: width,
          heightPx: height,
        );
        final projector = AnalysisGeoProjector(
          bounds: bounds,
          zoom: zoom,
          size: Size(width, height),
        );
        final satelliteOn = widget.useTiles && !_tileFallback;
        return Column(
          children: [
            Expanded(
              child: Container(
                color: const Color(0xFF0A0A0A),
                child: Stack(
                  children: [
                    if (satelliteOn)
                      for (
                        var y = projector.tileRange.y0;
                        y <= projector.tileRange.y1;
                        y++
                      )
                        for (
                          var x = projector.tileRange.x0;
                          x <= projector.tileRange.x1;
                          x++
                        )
                          Positioned.fromRect(
                            rect: projector.tileScreenRect(x, y),
                            child: Builder(
                              builder: (_) {
                                final url = widget.isTrack
                                    ? _trackSatelliteUrl(zoom, x, y)
                                    : _streetTileUrl(_streetSource, zoom, x, y);
                                // 与行程详情页共用同一套磁盘瓦片缓存：
                                // 记录页原先直接 Image.network，离线/弱网
                                // 每次都要重下；现在先读 MapTileCache 落盘
                                // 的同一份文件，失败仍走蜂窝兜底与切源计数。
                                return CachedMapTile(
                                  key: ValueKey(
                                    'recmap-'
                                    '${widget.isTrack ? mapTileSourceStore.source.name : _streetSource.name}'
                                    '-$zoom-$x-$y',
                                  ),
                                  url: url,
                                  headers: const {
                                    'User-Agent': 'DriveTrack/1.8.5',
                                  },
                                  fit: BoxFit.fill,
                                  background: const Color(0xFF0A0A0A),
                                  onFailed: () {
                                    if (widget.isTrack) {
                                      _onTrackTileError(url);
                                    } else {
                                      _onStreetTileError(url);
                                    }
                                  },
                                  // 设备热点无外网时改走手机流量重拉。
                                  failedBuilder: () => CellularImageFallback(
                                    url: url,
                                    fit: BoxFit.fill,
                                    background: const Color(0xFF0A0A0A),
                                  ),
                                );
                              },
                            ),
                          ),
                    CustomPaint(
                      key: const ValueKey('recording-map-overlay'),
                      size: Size(width, height),
                      painter: RecordingMapPainter(
                        projector: projector,
                        centerline: mapCenterline,
                        start: mapStart,
                        finish: mapFinish,
                        sectorPoints: mapSectors,
                        trail: paintedTrail,
                        trailSectorIndexes:
                            frame?.trailSectorIndexes ??
                            widget.trailSectorIndexes,
                        curLat: mapCurLat,
                        curLon: mapCurLon,
                        curHeading: widget.curHeading,
                        ghostLat: mapGhostLat,
                        ghostLon: mapGhostLon,
                        ghostHeading: widget.ghostHeading,
                        satelliteOn: satelliteOn,
                      ),
                    ),
                    // v1.3.4：幽灵车图例（有幽灵车时才出现）。
                    if (widget.ghostLat != null &&
                        widget.ghostLon != null &&
                        widget.ghostHeading != null)
                      Positioned(
                        left: 8,
                        top: 8,
                        child: Container(
                          key: const ValueKey('ghost-legend'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text('◇ 幽灵车 · 参考圈',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                    if (widget.isTrack &&
                        widget.showTrackOverlay &&
                        widget.sectorPoints.isNotEmpty)
                      Positioned(
                        left: 8,
                        bottom: 8,
                        child: Container(
                          key: const ValueKey('recording-sector-legend'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.62),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (
                                var i = 0;
                                i <= widget.sectorPoints.length;
                                i++
                              )
                                Padding(
                                  padding: EdgeInsets.only(
                                    left: i == 0 ? 0 : 8,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          color: recordingSectorColor(i),
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 3),
                                      Text(
                                        'S${i + 1}',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    if (satelliteOn)
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            widget.isTrack
                                ? '影像 ${mapTileSourceStore.source.attribution}'
                                : _streetTileAttribution(_streetSource),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (widget.statusLine.isNotEmpty || _tileFallback)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                color: const Color(0xFF111111),
                child: Text(
                  _tileFallback
                      ? '${widget.statusLine}${widget.statusLine.isEmpty ? '' : ' · '}地图未加载，已显示示意图'
                      : widget.statusLine,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 实时地图叠加层：中心线 / 起终点 / 分段点 / 已录轨迹 / 当前位置箭头。
/// 公开类：测试直接取 CustomPaint 的 painter 核对标记字段。
class RecordingMapPainter extends CustomPainter {
  final AnalysisGeoProjector projector;
  final List<GeoPoint> centerline;
  final GeoPoint? start;
  final GeoPoint? finish;
  final List<GeoPoint> sectorPoints;
  final List<GeoPoint> trail;
  final List<int?> trailSectorIndexes;
  final double curLat;
  final double curLon;
  final double curHeading;

  /// v1.3.4：幽灵车位置与朝向（全为 null = 无幽灵车）。
  final double? ghostLat;
  final double? ghostLon;
  final double? ghostHeading;

  /// 卫星底图是否在显示（决定白晕 / 标签暗底是否启用）。
  final bool satelliteOn;

  RecordingMapPainter({
    required this.projector,
    required this.centerline,
    required this.start,
    required this.finish,
    required this.sectorPoints,
    required this.trail,
    this.trailSectorIndexes = const [],
    required this.curLat,
    required this.curLon,
    required this.curHeading,
    this.ghostLat,
    this.ghostLon,
    this.ghostHeading,
    required this.satelliteOn,
  });

  /// 起终点是否重合（< 1e-6 度，约 0.1 m）：重合时只画一个（方格旗）。
  bool get startFinishCoincident =>
      start != null &&
      finish != null &&
      (start!.lat - finish!.lat).abs() < 1e-6 &&
      (start!.lon - finish!.lon).abs() < 1e-6;

  bool get hasValidPosition => curLat != 0 && curLon != 0;

  List<RecordingTrailSegment> get trailSegments =>
      recordingTrailSegments(trail, trailSectorIndexes);

  /// v1.3.4：是否有幽灵车可画（三值齐全才画，缺一不可）。
  bool get hasGhost =>
      ghostLat != null && ghostLon != null && ghostHeading != null;

  @override
  void paint(Canvas canvas, Size size) {
    Offset pt(GeoPoint p) => projector.project(p.lat, p.lon);

    // 赛道中心线：卫星图上白晕打底（编辑页做法：7px 白底 + 3px 红线），
    // 示意图上只画红线。
    if (centerline.length >= 2) {
      final path = Path()
        ..moveTo(pt(centerline.first).dx, pt(centerline.first).dy);
      for (var i = 1; i < centerline.length; i++) {
        final o = pt(centerline[i]);
        path.lineTo(o.dx, o.dy);
      }
      if (satelliteOn) {
        canvas.drawPath(
          path,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.85)
            ..strokeWidth = 7
            ..style = PaintingStyle.stroke,
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFFE10600)
          ..strokeWidth = 3
          ..style = PaintingStyle.stroke,
      );
    }

    // 已录轨迹：街道与无分段数据保持白色；赛道按真实过线索引使用
    // S1/S2/S3 固定色。分段色在卫星图上加白晕，中心线与箭头仍清晰。
    for (final segment in trailSegments) {
      if (segment.points.length < 2) continue;
      final path = Path()
        ..moveTo(pt(segment.points.first).dx, pt(segment.points.first).dy);
      for (var i = 1; i < segment.points.length; i++) {
        final o = pt(segment.points[i]);
        path.lineTo(o.dx, o.dy);
      }
      if (segment.sectorIndex != null) {
        canvas.drawPath(
          path,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.75)
            ..strokeWidth = 6
            ..style = PaintingStyle.stroke,
        );
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = segment.color
          ..strokeWidth = segment.sectorIndex == null ? 2 : 3
          ..style = PaintingStyle.stroke,
      );
    }

    // 起点绿点 / 终点方格旗：重合时只画方格旗。
    if (start != null && !startFinishCoincident) {
      _drawDot(canvas, pt(start!), Colors.green, '起');
    }
    if (finish != null) {
      _drawCheckeredFlag(canvas, pt(finish!));
    }

    // 分段点：蓝点 + S1/S2 标签（编辑页做法）。
    for (var i = 0; i < sectorPoints.length; i++) {
      _drawDot(canvas, pt(sectorPoints[i]), Colors.blue, 'S${i + 1}');
    }

    // TEST82：当前位置车标与 WebView 高德地图统一为蓝色带光晕箭头
    // （尖角朝前 + 尾部凹口），朝向沿用同一套 0°=北/顺时针约定。
    // 无有效位置时不画。
    if (hasValidPosition) {
      final center = pt(GeoPoint(curLat, curLon));
      final v = recordingMapArrowVertices(center, curHeading);
      final rad = curHeading * math.pi / 180;
      final f = Offset(math.sin(rad), -math.cos(rad));
      final notch = center - f * 4;
      // 径向光晕：中心不透明度 0.35，边缘全透明，对齐 SVG 的 halo。
      final haloR = 14.0;
      canvas.drawCircle(
        center,
        haloR,
        Paint()
          ..shader = const RadialGradient(
            colors: [Color(0x590A84FF), Color(0x000A84FF)],
          ).createShader(Rect.fromCircle(center: center, radius: haloR)),
      );
      final path = Path()
        ..moveTo(v.tip.dx, v.tip.dy)
        ..lineTo(v.baseRight.dx, v.baseRight.dy)
        ..lineTo(notch.dx, notch.dy)
        ..lineTo(v.baseLeft.dx, v.baseLeft.dy)
        ..close();
      canvas.drawPath(path, Paint()..color = const Color(0xFF0A84FF));
    }

    // v1.3.4：幽灵车空心箭头——只描边不填充，青色描边 + 白边，
    // 与当前位置实心红三角明确区分。
    if (hasGhost) {
      final center = pt(GeoPoint(ghostLat!, ghostLon!));
      final v = recordingMapArrowVertices(center, ghostHeading!);
      final path = Path()
        ..moveTo(v.tip.dx, v.tip.dy)
        ..lineTo(v.baseRight.dx, v.baseRight.dy)
        ..lineTo(v.baseLeft.dx, v.baseLeft.dy)
        ..close();
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.white
          ..strokeWidth = 4.5
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFF22D3EE)
          ..strokeWidth = 2.5
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  /// 圆点标记：r9 实心 + 白边 + 标签（卫星图上标签加暗底保可读）。
  void _drawDot(Canvas canvas, Offset o, Color color, String label) {
    canvas.drawCircle(o, 9, Paint()..color = color);
    canvas.drawCircle(
      o,
      9,
      Paint()
        ..color = satelliteOn ? Colors.white : Colors.white54
        ..style = PaintingStyle.stroke
        ..strokeWidth = satelliteOn ? 3 : 1,
    );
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
    final labelTopLeft = o - Offset(tp.width / 2, tp.height / 2);
    if (satelliteOn) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            labelTopLeft.dx - 3,
            labelTopLeft.dy - 1,
            tp.width + 6,
            tp.height + 2,
          ),
          const Radius.circular(3),
        ),
        Paint()..color = Colors.black.withValues(alpha: 0.55),
      );
    }
    tp.paint(canvas, labelTopLeft);
  }

  /// 终点方格旗：4 列 × 3 行黑白格（与 CheckeredFlag 同画法），
  /// 以落点为中心，白边 1px。
  void _drawCheckeredFlag(Canvas canvas, Offset o) {
    const w = 22.0;
    const h = 15.0;
    const cols = 4;
    const rows = 3;
    final left = o.dx - w / 2;
    final top = o.dy - h / 2;
    final cw = w / cols;
    final ch = h / rows;
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        canvas.drawRect(
          Rect.fromLTWH(left + c * cw, top + r * ch, cw, ch),
          Paint()..color = (r + c) % 2 == 0 ? Colors.black : Colors.white,
        );
      }
    }
    canvas.drawRect(
      Rect.fromLTWH(left, top, w, h),
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant RecordingMapPainter old) => true;
}

/// 街道记录页「地图」分页的行车数据 HUD（TEST82）。
///
/// 深色半透明胶囊叠在地图角上：大号实时车速 + 里程 / 用时 / 精度 / 限速。
/// 数值全部由调用方从 recorder 读好后传入，组件本身不读全局、不产数，
/// 便于单测。调用方需用 IgnorePointer 包住，避免吞掉计时 / 地图页横划手势。
/// 仅街道模式使用；赛道模式有自己的计时 HUD，不叠加本组件。
class StreetDriveHud extends StatelessWidget {
  const StreetDriveHud({
    super.key,
    required this.speedKmh,
    required this.speedColor,
    required this.distanceKm,
    required this.elapsedLabel,
    required this.accuracyLabel,
    required this.limitLabel,
  });

  final double speedKmh;
  final Color speedColor;
  final double distanceKm;
  final String elapsedLabel;
  final String accuracyLabel;
  final String limitLabel;

  @override
  Widget build(BuildContext context) {
    final readable = '实时车速 ${speedKmh.toStringAsFixed(0)} 公里每小时'
        ' · 里程 ${distanceKm.toStringAsFixed(2)} 公里 · 用时 $elapsedLabel';
    return Semantics(
      label: readable,
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.58),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  speedKmh.toStringAsFixed(0),
                  style: TextStyle(
                    color: speedColor,
                    fontSize: 26,
                    fontWeight: FontWeight.bold,
                    height: 1,
                  ),
                ),
                const SizedBox(width: 4),
                const Text(
                  'km/h',
                  style: TextStyle(color: Colors.white70, fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${distanceKm.toStringAsFixed(2)} km · $elapsedLabel',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.87),
                fontSize: 11,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '$accuracyLabel · $limitLabel',
              style: const TextStyle(color: Colors.white60, fontSize: 10),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}
