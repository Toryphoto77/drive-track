/// 卫星底图回放（v1.9.0 重构）。
///
/// 目标：把「轨迹画在真实卫星地图上」与「回放」合并到同一视图——
/// - 底图复用分析页同一套卫星瓦片与 [AnalysisGeoProjector]（高德 GCJ-02 /
///   谷歌 WGS-84 随源切换），GPS 轨迹经同一投影，压在真实道路上；
/// - 当前位置用三维车模绘制在**真实轨迹点**上，朝向取轨迹切线，尺寸按
///   赛道尺度归一（不再固定 82px），彻底修复「车模横躺 / 与赛道交叉 /
///   比例严重错误」；
/// - 高程起伏以剖面带形式叠在画面底部，随播放头推进，与回放同源同时间轴，
///   不再单独做一个「3D 起伏」界面；
/// - 镜头：跟随（锚点平滑跟车 + 按航向缓动旋转，整条赛道始终入画）与
///   固定全览两种；支持双指缩放/单指平移/双击复位。
///
/// 只画实测点，不插值造数；坐标只用 WGS-84→GCJ-02 的确定性换算，不新增
/// 任何地图/导航 SDK，也不引入需要开源 APP 的依赖。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'amap_service.dart';
import 'map_tile_source.dart';
import 'models.dart';
import 'satellite_tiles.dart';
import 'track_analysis_geo.dart';
import 'vehicle_markers.dart';

/// 卫星回放镜头模式。
enum SatReplayCamera { follow, overview }

/// 镜头状态（纯函数结果，可单测）：底图固定铺满，镜头只做平滑跟随 +
/// 按速度/曲率轻微推拉，彻底替代旧的「每帧把地图硬拖到车所在点」。
class SatReplayCameraFrame {
  final double scale;
  final Offset anchor;
  const SatReplayCameraFrame({required this.scale, required this.anchor});
}

/// 由当前速度相对区间的位置算自动运镜倍率（1.0~1.28）。
/// 低速/起步拉远看全局，高速拉近看走线；不做 3D 透视，保证轨迹与卫片贴合。
double satReplayAutoZoom(double speedKmh, double minKmh, double maxKmh) {
  if (!speedKmh.isFinite || !minKmh.isFinite || !maxKmh.isFinite) return 1.0;
  final span = (maxKmh - minKmh).clamp(1.0, 9999.0);
  final t = ((speedKmh - minKmh) / span).clamp(0.0, 1.0);
  return 1.0 + 0.28 * t;
}

/// 镜头锚点：跟随时把平滑后的车点放到画面中心偏下 (0.58)，
/// 全览时锚点为 0（地图整体居中不动）。
Offset satReplayAnchorOffset({
  required SatReplayCamera camera,
  required Offset smoothCar,
  required Size size,
}) =>
    camera == SatReplayCamera.follow
        ? Offset(size.width / 2 - smoothCar.dx, size.height * 0.58 - smoothCar.dy)
        : Offset.zero;

/// 经纬度 → 归一化世界坐标（0~1，等于分数瓦片坐标 ÷ 2^zoom）。
///
/// 用归一化坐标做相机插值，跨瓦片级别平滑（级别变了数值不变），
/// 不会出现「抬级瞬间镜头跳一下」。
({double x, double y}) satReplayWorldFraction(double lat, double lon) {
  const z = 20;
  final n = math.pow(2, z).toDouble();
  return (x: satelliteTileX(lon, z) / n, y: satelliteTileY(lat, z) / n);
}

/// 铺满视口的相机式卫星投影（纯逻辑，可单测）。
///
/// 与 [AnalysisGeoProjector] 的本质区别：后者把「整条轨迹的外接矩形」等比
/// 铺满画布，只要镜头一平移就会露出没有瓦片的空白——这正是旧版「地图跑到
/// 画面左边、右边一条黑边」的根因。
///
/// 这里反过来：**先定相机，再按视口反算需要哪些瓦片**。瓦片是全世界都有的，
/// 所以画面永远平铺满，镜头随便跟车都不露底；轨迹用同一投影换算，仍然贴在
/// 真实道路上。
class SatReplayViewport {
  static const int _tilePx = 256;

  /// 相机中心（归一化世界坐标 0~1）。
  final double centerX;
  final double centerY;
  final int zoom;
  final Size size;

  /// 瓦片图像像素 → 逻辑像素的比例：≤1 是缩小画（清晰），>1 才是放大。
  final double scale;

  /// 屏幕像素级的额外平移（用户拖动 / 让车位于画面偏下）。
  final Offset pan;

  const SatReplayViewport({
    required this.centerX,
    required this.centerY,
    required this.zoom,
    required this.size,
    required this.scale,
    this.pan = Offset.zero,
  });

  double get worldPx => _tilePx * math.pow(2.0, zoom).toDouble();

  double get _cx => centerX * worldPx;
  double get _cy => centerY * worldPx;

  /// 经纬度 → 屏幕坐标。
  Offset project(double lat, double lon) {
    final wx = satelliteTileX(lon, zoom) * _tilePx;
    final wy = satelliteTileY(lat, zoom) * _tilePx;
    return Offset(
      size.width / 2 + (wx - _cx) * scale + pan.dx,
      size.height / 2 + (wy - _cy) * scale + pan.dy,
    );
  }

  /// 覆盖当前视口所需的瓦片行列范围（外扩 1 圈，避免拖动时闪白边）。
  ({int x0, int x1, int y0, int y1}) get tileRange {
    final n = 1 << zoom;
    final s = scale.isFinite && scale > 0 ? scale : 1.0;
    // 只需覆盖视口本身（每帧按新视口重算，不会露边），留 4px 余量即可，
    // 不用外扩一整圈瓦片——那会让瓦片请求数翻倍。
    final halfW = (size.width / 2 + pan.dx.abs()) / s + 4;
    final halfH = (size.height / 2 + pan.dy.abs()) / s + 4;
    final x0 = ((_cx - halfW) / _tilePx).floor().clamp(0, n - 1);
    final x1 = ((_cx + halfW) / _tilePx).ceil().clamp(0, n - 1);
    final y0 = ((_cy - halfH) / _tilePx).floor().clamp(0, n - 1);
    final y1 = ((_cy + halfH) / _tilePx).ceil().clamp(0, n - 1);
    return (x0: x0, x1: x1, y0: y0, y1: y1);
  }

  /// 某瓦片在屏幕上的矩形。
  Rect tileRect(int x, int y) => Rect.fromLTWH(
        size.width / 2 + (x * _tilePx - _cx) * scale + pan.dx,
        size.height / 2 + (y * _tilePx - _cy) * scale + pan.dy,
        _tilePx * scale,
        _tilePx * scale,
      );

  int get tileCount {
    final r = tileRange;
    return (r.x1 - r.x0 + 1) * (r.y1 - r.y0 + 1);
  }
}

/// 选瓦片级别与绘制比例（纯函数，可单测）。
///
/// 口径：让瓦片的**图像像素**按屏幕物理像素 1:1（或更密）落屏，而不是把低
/// 级别图放大。dpr=3 的手机在「整条赛道入画」的基准级别上再抬 ceil(log2(3))
/// ≈ 2 级；用户双指放大 2 倍再抬 1 级。抬级同步把 [scale] 折半，画面倍率
/// 不变、只换更清晰的瓦片。瓦片预算超了才降级（scale 同步翻倍，倍率仍
/// 不变，只是略微变糊），保证不把手机拖慢。
({int zoom, double scale}) satReplayTileZoom({
  required int fitZoom,
  required double magnification,
  required double devicePixelRatio,
  required Size size,
  int maxZoom = satelliteMaxZoom,
  int tileBudget = satelliteMaxTiles,
}) {
  final m = magnification.isFinite && magnification > 0 ? magnification : 1.0;
  final dpr =
      devicePixelRatio.isFinite && devicePixelRatio > 0 ? devicePixelRatio : 1.0;
  var zoom = (fitZoom + math.log(m * dpr) / math.ln2)
      .ceil()
      .clamp(fitZoom, maxZoom < fitZoom ? fitZoom : maxZoom);
  var scale = m * math.pow(2, fitZoom - zoom).toDouble();
  int count(int z, double s) {
    final perTile = 256.0 * (s.isFinite && s > 0 ? s : 1.0);
    final cols = (size.width / perTile).ceil() + 2;
    final rows = (size.height / perTile).ceil() + 2;
    return cols * rows;
  }

  while (zoom > satelliteMinZoom && count(zoom, scale) > tileBudget) {
    zoom--;
    scale *= 2;
  }
  if (scale > 4.0) scale = 4.0;
  if (!scale.isFinite || scale <= 0) scale = 1.0;
  return (zoom: zoom, scale: scale);
}

/// 卫星底图回放视图。
///
/// [elapsedMs] 为相对首点的已播毫秒；[position] 非空时外部可 seek；
/// [onSeekMs] 在用户拖动/点击时回报新的已播毫秒。
class SatelliteReplayView extends StatefulWidget {
  final List<TrackPoint> points;
  final List<TrackPoint>? referencePoints;
  final double height;
  final int elapsedMs;
  final int totalMs;
  final ValueChanged<int>? onSeekMs;
  final TripMode vehicleMode;
  final String? vehicleStyleKey;

  /// 是否显示高程剖面带（默认 true；无有效海拔时自动不画）。
  final bool showElevation;

  const SatelliteReplayView({
    super.key,
    required this.points,
    required this.elapsedMs,
    required this.totalMs,
    this.referencePoints,
    this.height = 320,
    this.onSeekMs,
    this.vehicleMode = TripMode.car,
    this.vehicleStyleKey,
    this.showElevation = true,
  });

  @override
  State<SatelliteReplayView> createState() => _SatelliteReplayViewState();
}

class _SatelliteReplayViewState extends State<SatelliteReplayView> {
  final Set<String> _failedTiles = {};
  SatReplayCamera _camera = SatReplayCamera.follow;

  /// 用户双指放大倍率（1=按整条赛道入画）。
  double _zoomScale = 1.0;

  /// 相机中心（归一化世界坐标）：低通平滑跟车，避免 GPS 抖动让整幅影像
  /// 每帧跳；级别变化时数值不变，所以抬级不会跳镜头。
  ({double x, double y})? _camFrac;

  /// 手动拖动查看：跟随时每帧回弹，松手后镜头自动回到车上。
  Offset _pan = Offset.zero;
  Offset _panBase = Offset.zero;
  Offset _gestureStart = Offset.zero;
  double _gestureBaseScale = 1.0;
  bool _dragging = false;

  bool get _fallback => shouldFallbackToSchematic(_failedTiles.length) &&
      !_autoFallbackToAmap;
  bool get _useGcj => _autoFallbackToAmap || mapTileSourceStore.source.usesGcj;

  /// 清晰度兜底：用户选了谷歌影像但瓦片连续失败（国内常见不可达），
  /// 自动回落到高德影像，而不是整幅退成矢量示意图——后者等于把真实
  /// 卫星画面直接丢掉。只回落一次，且只在失败达到阈值时触发。
  bool _autoFallbackToAmap = false;

  String _tileUrl(int z, int x, int y) => _useGcj
      ? amapSatelliteTileUrl(z, x, y)
      : satelliteTileUrlFor(MapTileSource.google, z, x, y);

  @override
  void initState() {
    super.initState();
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
      _failedTiles.clear();
      _autoFallbackToAmap = false;
    });
  }

  void _onTileError(String url) {
    if (_failedTiles.contains(url)) return;
    _failedTiles.add(url);
    // 谷歌不可达 → 回落高德影像（保持真实影像清晰度，不退成示意图）。
    if (!mapTileSourceStore.source.usesGcj &&
        _failedTiles.length >= satelliteFallbackFailureThreshold) {
      _autoFallbackToAmap = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  void _seekFromTap(Offset local, Size size, SatReplayViewport vp,
      List<Offset> offsets) {
    if (offsets.length < 2 || widget.totalMs <= 0) return;
    // 找离点击位置最近的轨迹点 → 用它的时间作为 seek 目标。
    var best = 0;
    var bestD = double.infinity;
    for (var i = 0; i < offsets.length; i++) {
      final dx = offsets[i].dx - local.dx;
      final dy = offsets[i].dy - local.dy;
      final d = dx * dx + dy * dy;
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    final pts = widget.points;
    if (best >= pts.length) return;
    final t = pts[best].timeMs - pts.first.timeMs;
    widget.onSeekMs?.call(t.clamp(0, widget.totalMs));
  }

  @override
  Widget build(BuildContext context) {
    final pts = widget.points;
    if (pts.length < 2) {
      return SizedBox(
        height: widget.height,
        child: const Center(
          child: Text('轨迹点不足，无法回放',
              style: TextStyle(color: Colors.white54, fontSize: 12)),
        ),
      );
    }
    if (_fallback) {
      // 卫星失败：回落纯轨迹示意（无底图，但车模仍贴真实走线、比例正确）。
      return SizedBox(
        height: widget.height,
        child: _SatFallbackMap(
          points: pts,
          referencePoints: widget.referencePoints,
          elapsedMs: widget.elapsedMs,
          vehicleMode: widget.vehicleMode,
          vehicleStyleKey: widget.vehicleStyleKey,
        ),
      );
    }

    final useGcj = _useGcj;
    List<(double lat, double lon)> geo =
        [for (final p in pts) wgsToGcjLocal(p.lat, p.lon)];
    if (!useGcj) geo = [for (final p in pts) (p.lat, p.lon)];
    final refPts = widget.referencePoints;
    List<(double lat, double lon)>? refGeo;
    if (refPts != null && refPts.length >= 2) {
      refGeo = useGcj
          ? [for (final p in refPts) wgsToGcjLocal(p.lat, p.lon)]
          : [for (final p in refPts) (p.lat, p.lon)];
    }

    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
      final mapH = widget.height;
      final bounds = analysisGeoBounds(
        geo.map((g) => (lat: g.$1, lon: g.$2)).toList(),
      );
      if (bounds == null) {
        return SizedBox(
          height: widget.height,
          child: const Center(child: Text('轨迹范围无效')),
        );
      }
      // —— 相机先行：先定相机中心与瓦片级别，再按视口反算瓦片 ——
      // 地图永远平铺满画面（瓦片覆盖整个世界），镜头平移/缩放都不会露黑边；
      // 这是「卫星地图固定在页面上、只由镜头运镜跟随轨迹」的实现口径。
      final idx = satReplayIndexAt(pts, widget.elapsedMs);
      final speeds = [for (final p in pts) p.speed * 3.6];
      final minK = speeds.reduce(math.min);
      final maxK = speeds.reduce(math.max);
      final followAutoZoom = satReplayAutoZoom(
        speeds[idx.clamp(0, speeds.length - 1)],
        minK,
        maxK,
      );
      final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1.0;
      final magnify =
          _camera == SatReplayCamera.follow ? _zoomScale * followAutoZoom : _zoomScale;
      final sourceMaxZoom =
          useGcj ? amapSatelliteMaxZoom : googleTileMaxZoom;
      // 基准级别 = 整条赛道入画；再按 dpr × 放大倍率抬级（见 satReplayTileZoom）。
      final fitZoom = analysisGeoZoom(
        bounds: bounds,
        widthPx: width,
        heightPx: mapH,
        maxZoom: sourceMaxZoom,
      );
      final tileZoom = satReplayTileZoom(
        fitZoom: fitZoom,
        magnification: magnify,
        devicePixelRatio: dpr,
        maxZoom: sourceMaxZoom,
        size: Size(width, mapH),
      );
      final zoom = tileZoom.zoom;

      final carGeo = geo[idx.clamp(0, geo.length - 1)];
      final carFrac = satReplayWorldFraction(carGeo.$1, carGeo.$2);
      final boundsCenter = satReplayWorldFraction(
        (bounds.minLat + bounds.maxLat) / 2,
        (bounds.minLon + bounds.maxLon) / 2,
      );
      if (_camera == SatReplayCamera.follow) {
        final prev = _camFrac;
        // 低通滤波：镜头有惯性，GPS 抖动不会让整幅影像抖。
        _camFrac = prev == null
            ? carFrac
            : (
                x: prev.x + (carFrac.x - prev.x) * 0.16,
                y: prev.y + (carFrac.y - prev.y) * 0.16,
              );
      }
      final cam =
          _camera == SatReplayCamera.follow ? (_camFrac ?? carFrac) : boundsCenter;

      // 手动拖动只是「偷看」：跟随时松手自动回弹到车上。
      final dragPan = Offset(
        _pan.dx.clamp(-width * 0.4, width * 0.4),
        _pan.dy.clamp(-mapH * 0.4, mapH * 0.4),
      );
      if (!_dragging && _pan != Offset.zero) {
        _pan = _pan * 0.86;
        if (_pan.distance < 0.6) _pan = Offset.zero;
      }
      // 跟随时把车放在画面高度 58% 处，前方赛道留更多画面。
      final lift = _camera == SatReplayCamera.follow ? mapH * (0.5 - 0.58) : 0.0;
      final vp = SatReplayViewport(
        centerX: cam.x,
        centerY: cam.y,
        zoom: zoom,
        size: Size(width, mapH),
        scale: tileZoom.scale,
        pan: dragPan + Offset(0, lift),
      );
      final offsets = [for (final g in geo) vp.project(g.$1, g.$2)];
      final refOffsets = refGeo == null
          ? null
          : [for (final g in refGeo) vp.project(g.$1, g.$2)];
      final range = vp.tileRange;

      final styleKey =
          widget.vehicleStyleKey ?? VehicleMarkerSelection().keyFor(widget.vehicleMode);

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: mapH,
            decoration: BoxDecoration(
              color: const Color(0xFF0A0A0A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFF2A2F35)),
            ),
            clipBehavior: Clip.antiAlias,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onScaleStart: (d) {
                _dragging = true;
                _gestureBaseScale = _zoomScale;
                _gestureStart = d.localFocalPoint;
                _panBase = _pan;
              },
              onScaleUpdate: (d) {
                if (!mounted) return;
                setState(() {
                  _zoomScale =
                      (_gestureBaseScale * d.scale).clamp(0.6, 6.0);
                  _pan = _panBase + (d.localFocalPoint - _gestureStart);
                });
              },
              onScaleEnd: (_) => _dragging = false,
              onDoubleTap: () => setState(() {
                _zoomScale = 1.0;
                _pan = Offset.zero;
                _camera = SatReplayCamera.follow;
                _camFrac = null;
              }),
              onTapUp: (d) =>
                  _seekFromTap(d.localPosition, Size(width, mapH), vp, offsets),
              child: Stack(
                children: [
                  for (var y = range.y0; y <= range.y1; y++)
                    for (var x = range.x0; x <= range.x1; x++)
                      Positioned.fromRect(
                        rect: vp.tileRect(x, y),
                        child: Image.network(
                          _tileUrl(zoom, x, y),
                          key: ValueKey(
                              'sat-replay-$zoom-$x-$y-${mapTileSourceStore.source.name}'),
                          headers: const {'User-Agent': 'DriveTrack/1.8.4'},
                          fit: BoxFit.fill,
                          gaplessPlayback: true,
                          // 缩着画时（scale≤1）用 low 就够清晰且省算力；
                          // 放大时才用 medium，避免边缘锯齿。
                          filterQuality: tileZoom.scale < 0.95
                              ? FilterQuality.low
                              : FilterQuality.medium,
                          errorBuilder: (_, _, _) {
                            _onTileError(_tileUrl(zoom, x, y));
                            return Container(color: const Color(0xFF0A0A0A));
                          },
                        ),
                      ),
                  CustomPaint(
                    size: Size(width, mapH),
                    painter: _SatReplayTrackPainter(
                      offsets: offsets,
                      speedsKmh: speeds,
                      minKmh: minK,
                      maxKmh: maxK,
                      accuracyM: [for (final p in pts) p.hAcc],
                      referenceOffsets: refOffsets,
                      currentIndex: idx,
                      vehicleMode: widget.vehicleMode,
                      vehicleStyleKey: styleKey,
                    ),
                  ),
                  // 回放画面不放任何按钮：镜头自动跟踪缩放，双击复位、双指缩放。
                  // 速度/G 读数由外层 Replay3dView 徽标统一显示，避免重复。
                  if (widget.showElevation)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _ElevationStrip(
                        points: pts,
                        elapsedMs: widget.elapsedMs,
                        totalMs: widget.totalMs,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    });
  }

}

/// 已播毫秒 → 轨迹点下标（取 timeMs ≤ 目标的最后一点）。
int satReplayIndexAt(List<TrackPoint> pts, int elapsedMs) {
  if (pts.isEmpty) return 0;
  final target = pts.first.timeMs + elapsedMs;
  var lo = 0, hi = pts.length - 1;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (pts[mid].timeMs <= target) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo;
}

/// 卫星底图上的轨迹 + 车模画笔。
class _SatReplayTrackPainter extends CustomPainter {
  final List<Offset> offsets;
  final List<double> speedsKmh;
  final double minKmh, maxKmh;
  final List<double> accuracyM;
  final List<Offset>? referenceOffsets;
  final int currentIndex;
  final TripMode vehicleMode;
  final String vehicleStyleKey;

  _SatReplayTrackPainter({
    required this.offsets,
    required this.speedsKmh,
    required this.minKmh,
    required this.maxKmh,
    this.accuracyM = const [],
    this.referenceOffsets,
    required this.currentIndex,
    required this.vehicleMode,
    required this.vehicleStyleKey,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (offsets.length < 2) return;

    // 参考圈：青色单色线。
    final ref = referenceOffsets;
    if (ref != null && ref.length >= 2) {
      final p = Path()..moveTo(ref.first.dx, ref.first.dy);
      for (var i = 1; i < ref.length; i++) p.lineTo(ref[i].dx, ref[i].dy);
      canvas.drawPath(
        p,
        Paint()
          ..color = const Color(0xFF22D3EE).withValues(alpha: 0.7)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // GPS 精度走线：先画每个实测点的水平精度误差带（半透明填充），再画
    // 一条细中心线。这样“大粗线”变成能看出实际走线与定位可信度的样式，
    // 精度差的点带宽更宽、更淡；带宽按轨迹整体尺度归一，避免固定像素。
    final span = (maxKmh - minKmh).clamp(1.0, 9999.0);
    double accuracySpan = 1.0;
    for (final o in offsets) {
      accuracySpan = math.max(accuracySpan, (o - offsets.first).distance);
    }
    var accMax = 0.0;
    for (final a in accuracyM) {
      if (a.isFinite && a > 0) accMax = math.max(accMax, a);
    }
    final metersToPx = accuracySpan > 0 ? size.shortestSide / accuracySpan : 0.0;
    for (var i = 1; i < offsets.length; i++) {
      final t = ((speedsKmh[i] - minKmh) / span).clamp(0.0, 1.0);
      final c = speedToRainbowColor(speedsKmh[i], minKmh, maxKmh);
      // 误差带宽度：hAcc(m) × 米/像素，限制在 2~18px 之间。
      final hAcc = i < accuracyM.length ? accuracyM[i] : 0.0;
      final errPx = hAcc.isFinite && accMax > 0
          ? (hAcc * metersToPx).clamp(2.0, 18.0)
          : 3.0;
      canvas.drawLine(
        offsets[i - 1],
        offsets[i],
        Paint()
          ..color = c.withValues(alpha: 0.12 + 0.10 * (1 - t))
          ..strokeWidth = errPx
          ..strokeCap = StrokeCap.round,
      );
    }
    // 中心线：细、亮，真实走线一目了然。
    for (var i = 1; i < offsets.length; i++) {
      final c = speedToRainbowColor(speedsKmh[i], minKmh, maxKmh);
      canvas.drawLine(
        offsets[i - 1],
        offsets[i],
        Paint()
          ..color = c
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round,
      );
    }

    // 当前位置：画在真实轨迹点上，朝向取切线。
    final i = currentIndex.clamp(0, offsets.length - 1);
    final at = offsets[i];
    final prev = offsets[i > 0 ? i - 1 : 0];
    final next = offsets[i < offsets.length - 1 ? i + 1 : i];
    final heading = math.atan2(next.dy - prev.dy, next.dx - prev.dx) * 180 / math.pi;

    // 车模尺寸按赛道整体尺度归一：整条轨迹跨度越大，车相对越小，
    // 但始终与走线同一个坐标系，不再固定 82px 造成比例失调。
    double spanX = 1.0, spanY = 1.0;
    for (final o in offsets) {
      spanX = math.max(spanX, o.dx);
      spanY = math.max(spanY, o.dy);
    }
    final trackSpan = math.max(spanX, spanY);
    final carSize = (trackSpan * 0.09).clamp(20.0, 40.0);

    // 光晕定位点。
    canvas.drawCircle(
      at,
      carSize * 0.62,
      Paint()..color = const Color(0xFF22D3EE).withValues(alpha: 0.22),
    );
    canvas.save();
    canvas.translate(at.dx - carSize / 2, at.dy - carSize / 2);
    // VehicleMarkerPainter 默认车头朝上（0°）；屏幕 y 轴向下，故用 heading+90。
    // 回放用车统一画成小红车（bodyColor 覆盖默认配色），在卫星影像上更醒目。
    VehicleMarkerPainter(
      mode: vehicleMode,
      styleKey: vehicleStyleKey,
      headingDeg: heading + 90,
      highContrast: true,
      bodyColor: vehicleMode == TripMode.car ? const Color(0xFFE10600) : null,
    ).paint(canvas, Size(carSize, carSize));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SatReplayTrackPainter old) =>
      old.currentIndex != currentIndex ||
      old.offsets.length != offsets.length ||
      old.vehicleStyleKey != vehicleStyleKey;
}

/// 高程剖面带：叠在回放画面底部，与轨迹同一时间轴。
class _ElevationStrip extends StatelessWidget {
  final List<TrackPoint> points;
  final int elapsedMs;
  final int totalMs;

  const _ElevationStrip({
    required this.points,
    required this.elapsedMs,
    required this.totalMs,
  });

  @override
  Widget build(BuildContext context) {
    final alt = [for (final p in points) p.altValid ? p.alt : double.nan];
    final valid = alt.where((v) => v.isFinite).toList();
    if (valid.length < 2 || totalMs <= 0) return const SizedBox.shrink();
    final lo = valid.reduce(math.min);
    final hi = valid.reduce(math.max);
    final span = (hi - lo).clamp(0.5, 99999.0);
    final idx = satReplayIndexAt(points, elapsedMs);
    final progress = (elapsedMs / totalMs).clamp(0.0, 1.0);
    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(10),
          bottomRight: Radius.circular(10),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('高程剖面',
                  style: TextStyle(color: Colors.white70, fontSize: 10)),
              Text(
                '${alt[idx].isFinite ? alt[idx].toStringAsFixed(0) : '-'} m · ${hi.toStringAsFixed(0)}/${lo.toStringAsFixed(0)}',
                style: const TextStyle(color: Colors.white70, fontSize: 10),
              ),
            ],
          ),
          Expanded(
            child: CustomPaint(
              painter: _ElevationPainter(
                alt: alt,
                lo: lo,
                span: span,
                progress: progress,
              ),
              size: Size.infinite,
            ),
          ),
        ],
      ),
    );
  }
}

class _ElevationPainter extends CustomPainter {
  final List<double> alt;
  final double lo, span, progress;
  _ElevationPainter({
    required this.alt,
    required this.lo,
    required this.span,
    required this.progress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || alt.length < 2) return;
    final path = Path();
    var started = false;
    for (var i = 0; i < alt.length; i++) {
      final v = alt[i];
      if (!v.isFinite) continue;
      final x = i / (alt.length - 1) * size.width;
      final y = size.height - ((v - lo) / span) * size.height * 0.9 - 2;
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
        ..color = const Color(0xFFF59E0B).withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );
    final px = progress * size.width;
    canvas.drawLine(
      Offset(px, 0),
      Offset(px, size.height),
      Paint()
        ..color = const Color(0xFFEF4444)
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant _ElevationPainter old) =>
      old.progress != progress || old.alt.length != alt.length;
}

/// 卫星失败时的纯轨迹回落视图（无底图，车模仍贴真实走线）。
class _SatFallbackMap extends StatelessWidget {
  final List<TrackPoint> points;
  final List<TrackPoint>? referencePoints;
  final int elapsedMs;
  final TripMode vehicleMode;
  final String? vehicleStyleKey;

  const _SatFallbackMap({
    required this.points,
    this.referencePoints,
    required this.elapsedMs,
    required this.vehicleMode,
    this.vehicleStyleKey,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
      final h = 320.0;
      final geo = [for (final p in points) (lat: p.lat, lon: p.lon)];
      final bounds = analysisGeoBounds(geo);
      final geoPairs = [for (final g in geo) (g.lat, g.lon)];
      if (bounds == null) return const SizedBox.shrink();
      final projector = AnalysisGeoProjector(
          bounds: bounds, zoom: 15, size: Size(w, h));
      final offsets = [for (final g in geoPairs) projector.project(g.$1, g.$2)];
      final idx = satReplayIndexAt(points, elapsedMs);
      final speeds = [for (final p in points) p.speed * 3.6];
      return CustomPaint(
        size: Size(w, h),
        painter: _SatReplayTrackPainter(
          offsets: offsets,
          speedsKmh: speeds,
          minKmh: speeds.reduce(math.min),
          maxKmh: speeds.reduce(math.max),
          currentIndex: idx,
          vehicleMode: vehicleMode,
          vehicleStyleKey:
              vehicleStyleKey ?? VehicleMarkerSelection().keyFor(vehicleMode),
        ),
      );
    });
  }
}
