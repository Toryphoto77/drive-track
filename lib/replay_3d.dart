/// v1.8.3：赛后分析页「3D 回放」。
///
/// 对齐竞品（Dragy 式）：真实卫星底图 + 速度彩色轨迹 + 相机跟随/
/// 全程俯瞰切换 + 速度/G 标注 + 参考圈 VS 双轨迹对比。
///
/// 只画本行程实测轨迹点（`Trip.points`），不插值、不编数：
/// - 轨迹点过少（<2 个）时显示占位文案，不启动回放；
/// - 回放按轨迹点时间戳推进（Timer 100ms 一跳 × 倍速），
///   位置取 [replayPointAt] 二分到的实测点，不插值造点；
/// - 速度/时间取当前实测点的 `speed` / `timeMs`，速度无效
///   （NaN / 负值）时不显示速度、不编数；
/// - 底图走 [mapTileSourceStore]（高德卫星 GCJ-02 / 谷歌卫星
///   WGS-84，与分析页同源同口径），叠加层坐标随源切换，保证
///   轨迹压在真实道路上；瓦片全失败时回落到深色网格，绝不纯黑；
/// - 速度着色复用 lib/track_analysis_geo.dart 的彩虹色阶。
///
/// 相机：第三人称追车（镜头在车后上方约 30m / 离地约 13m，车身完整落在画面中下
/// 部），或全程俯瞰把整条轨迹等比入画。
/// 不引入重型 3D 引擎，瓦片与投影复用分析页既有能力，保持流畅。

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'amap_service.dart';
import 'cellular_image.dart';
import 'map_tile_source.dart';
import 'models.dart';
import 'perspective_projection.dart';
import 'replay_geometry.dart';
import 'satellite_tiles.dart';
import 'track_analysis_geo.dart';
import 'video_map_gauge.dart';

/// 回放倍速（0.5×–4×：慢放看走线，4× 快速过整段）。
enum ReplaySpeed { x05, x1, x2, x4 }

extension ReplaySpeedLabel on ReplaySpeed {
  double get factor => switch (this) {
    ReplaySpeed.x05 => 0.5,
    ReplaySpeed.x1 => 1,
    ReplaySpeed.x2 => 2,
    ReplaySpeed.x4 => 4,
  };

  String get label => switch (this) {
    ReplaySpeed.x05 => '0.5x',
    ReplaySpeed.x1 => '1x',
    ReplaySpeed.x2 => '2x',
    ReplaySpeed.x4 => '4x',
  };
}

/// 回放总时长（毫秒，末点 − 首点）；点不足 2 个时为 0，不启动回放。
int replayTotalMs(List<TrackPoint> points) {
  if (points.length < 2) return 0;
  final total = points.last.timeMs - points.first.timeMs;
  return total > 0 ? total : 0;
}

/// 已播毫秒 → 轨迹点下标（二分取 timeMs ≤ 目标的最后一点，
/// 与 videoGaugePointIndex 同口径）；越界钳制到首/末点；
/// 点不足 2 个时返回 -1。
int replayPointIndex(List<TrackPoint> points, int elapsedMs) {
  if (points.length < 2) return -1;
  final target = points.first.timeMs + elapsedMs;
  if (target <= points.first.timeMs) return 0;
  if (target >= points.last.timeMs) return points.length - 1;
  var lo = 0, hi = points.length - 1, ans = 0;
  while (lo <= hi) {
    final mid = (lo + hi) ~/ 2;
    if (points[mid].timeMs <= target) {
      ans = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return ans;
}

/// 已播毫秒 → 当前实测点；点不足 2 个时返回 null（不编点）。
TrackPoint? replayPointAt(List<TrackPoint> points, int elapsedMs) {
  final i = replayPointIndex(points, elapsedMs);
  return i < 0 ? null : points[i];
}

/// 已播毫秒 → 进度 0..1；总时长 ≤ 0 时为 0。
double replayProgressMs(int elapsedMs, int totalMs) {
  if (totalMs <= 0) return 0;
  return (elapsedMs / totalMs).clamp(0.0, 1.0);
}

/// 进度 0..1 → 已播毫秒（Slider 拖动后从拖到的点继续播）；
/// 越界钳制到 [0, totalMs]。
int replayElapsedFromProgress(double progress, int totalMs) {
  if (totalMs <= 0) return 0;
  return (progress.clamp(0.0, 1.0) * totalMs).round();
}

/// 一跳推进的毫秒数（定时器间隔 × 倍速）。
int replayAdvanceMs(int tickMs, ReplaySpeed speed) =>
    (tickMs * speed.factor).round();

/// 毫秒 → m:ss（≥ 1 小时时 h:mm:ss），只用于回放读数显示。
String replayTimeLabel(int ms) {
  final totalSeconds = (ms / 1000).round();
  final s = totalSeconds % 60;
  final m = (totalSeconds ~/ 60) % 60;
  final h = totalSeconds ~/ 3600;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  if (h > 0) return '$h:$mm:$ss';
  return '$m:$ss';
}

/// 圈速差文本（当前圈 − 对比圈）：负 = 更快，正 = 更慢。
/// 任一圈速缺失时返回 null（不编数）；|差| < 0.05s 记为持平。
String? replayLapDeltaLabel(int? currentLapMs, int? referenceLapMs) {
  if (currentLapMs == null || referenceLapMs == null) return null;
  final diffSec = (currentLapMs - referenceLapMs) / 1000.0;
  final abs = diffSec.abs().toStringAsFixed(1);
  if (diffSec.abs() < 0.05) return '±0.0 s';
  return diffSec > 0 ? '+$abs s' : '−$abs s';
}

/// 3D 回放投影中心：北向上固定视口，中心纬度取轨迹南缘外
/// 约 55 米（0.0005 度），使全部点前向距离 > 0、透视因子 < 1；
/// 中心经度取轨迹东西中点。点不足 2 个或全部重合时返回 null。
({double centerLat, double centerLon})? replayProjectionCenter(
  List<TrackPoint> points,
) {
  if (points.length < 2) return null;
  var minLat = points.first.lat;
  var maxLat = points.first.lat;
  var minLon = points.first.lon;
  var maxLon = points.first.lon;
  for (final p in points) {
    if (p.lat < minLat) minLat = p.lat;
    if (p.lat > maxLat) maxLat = p.lat;
    if (p.lon < minLon) minLon = p.lon;
    if (p.lon > maxLon) maxLon = p.lon;
  }
  if ((maxLat - minLat).abs() < 1e-9 && (maxLon - minLon).abs() < 1e-9) {
    return null;
  }
  return (centerLat: minLat - 0.0005, centerLon: (minLon + maxLon) / 2);
}

/// 3D 回放横向比例（像素/米）：以 pxPerM=1 投影全部实测点，
/// 取横向跨度，等比适配到画布宽度的 92%；跨度 < 1 米时回落
/// 记录页 zoom 16 默认比例（画布宽 / 170），不除零、不爆缩。
double replayPxPerM({
  required Size size,
  required List<TrackPoint> points,
  required double centerLat,
  required double centerLon,
}) {
  if (size.width <= 0) return 1;
  var minX = double.infinity;
  var maxX = double.negativeInfinity;
  for (final p in points) {
    final o = perspectiveProjectLatLon(
      size: size,
      centerLat: centerLat,
      centerLon: centerLon,
      headingDeg: 0,
      headingUp: false,
      lat: p.lat,
      lon: p.lon,
      pxPerM: 1,
      is3d: true,
    );
    if (o.dx < minX) minX = o.dx;
    if (o.dx > maxX) maxX = o.dx;
  }
  final span = maxX - minX;
  if (span < 1) return size.width / 170;
  return size.width * 0.92 / span;
}

/// 3D 回放视图：3D 透视地图 + 播放条（播放/暂停、进度拖动、
/// 倍速）+ 当前速度与时间读数。只动回放显示，不动任何计时与
/// 统计口径；切出页面 / dispose 时停掉定时器，不泄漏。
class Replay3dView extends StatefulWidget {
  final List<TrackPoint> points;

  /// 参考圈实测点（VS 对比用）；为空时只画本圈。
  final List<TrackPoint>? referencePoints;
  final double height;

  /// 当前圈圈号 / 用时（圈速差用）；无圈（公路行程）时为 null。
  final int? currentLapNumber;
  final int? referenceLapNumber;
  final int? currentLapMs;
  final int? referenceLapMs;

  /// v1.8.6：与数据页游标双向同步。
  /// [position] 非空时外部改动会 seek 回放位置；[onPositionChanged]
  /// 在回放推进 / 拖动进度条时回报当前位置（相对分析圈起点，ms）。
  final ValueListenable<int>? position;
  final ValueChanged<int>? onPositionChanged;

  const Replay3dView({
    super.key,
    required this.points,
    this.referencePoints,
    this.height = 260,
    this.currentLapNumber,
    this.referenceLapNumber,
    this.currentLapMs,
    this.referenceLapMs,
    this.position,
    this.onPositionChanged,
  });

  @override
  State<Replay3dView> createState() => _Replay3dViewState();
}

class _Replay3dViewState extends State<Replay3dView> {
  int _elapsedMs = 0;
  bool _playing = false;
  ReplaySpeed _speed = ReplaySpeed.x1;

  /// 相机模式：true = 跟随车头（默认，与记录页一致）；false = 全程俯瞰
  /// （整条轨迹固定入画，便于看整体走线）。
  bool _follow = true;
  Timer? _timer;

  List<TrackPoint>? _cachedPoints;
  List<TrackPoint>? _cachedReferencePoints;
  bool? _cachedUseGcj;
  List<(double lat, double lon)> _geo = const [];
  List<(double lat, double lon)>? _refGeo;
  int _geometryBuildCount = 0;

  /// 最近一次有效的车头方位（弧度）：低速/静止时位置差分退化，
  /// 沿用上一帧，避免相机乱转。
  double _lastHeadingRad = 0;
  bool _headingInit = false;

  /// 平滑显示样本（去噪 + Catmull-Rom + 等距重采样），只用于渲染。
  /// 缓存，避免每个播放 tick 重建整条轨迹。
  List<ReplaySample> _display = const [];
  List<ReplaySample>? _refDisplay;
  List<TrackPoint>? _displaySrc;
  List<TrackPoint>? _refDisplaySrc;

  /// 构建/复用显示样本：原始点或参考圈变化时重建。
  void _ensureDisplaySamples() {
    if (_displaySrc == null || !_sameTrack(_displaySrc!, widget.points)) {
      _display = buildReplaySamples(widget.points);
      _displaySrc = widget.points;
    }
    final ref = widget.referencePoints;
    if (ref == null) {
      _refDisplay = null;
      _refDisplaySrc = null;
    } else if (_refDisplaySrc == null || !_sameTrack(_refDisplaySrc!, ref)) {
      _refDisplay = buildReplaySamples(ref);
      _refDisplaySrc = ref;
    }
  }

  /// 显示样本中当前点的车头方位：取后方 ~12m 到前方 ~20m 的差分，
  /// 比单点相邻差分更稳，弯里不会左右甩。
  double _sampleHeadingAt(List<ReplaySample> samples, int index) {
    if (samples.length < 2) return _lastHeadingRad;
    final i = index.clamp(0, samples.length - 1);
    var back = i;
    var ahead = i;
    final origin = samples[i];
    while (back > 0 &&
        replayDistanceM(
              samples[back].lat,
              samples[back].lon,
              origin.lat,
              origin.lon,
            ) <
            12) {
      back--;
    }
    while (ahead < samples.length - 1 &&
        replayDistanceM(
              samples[ahead].lat,
              samples[ahead].lon,
              origin.lat,
              origin.lon,
            ) <
            20) {
      ahead++;
    }
    final a = samples[back];
    final b = samples[ahead];
    final dLat = b.lat - a.lat;
    final dLon =
        (b.lon - a.lon) * math.cos((a.lat + b.lat) / 2 * math.pi / 180);
    if (dLat.abs() < 1e-9 && dLon.abs() < 1e-9) return _lastHeadingRad;
    return math.atan2(dLon, dLat);
  }

  @visibleForTesting
  int get debugGeometryBuildCount => _geometryBuildCount;

  int get _totalMs => replayTotalMs(widget.points);

  int get _index => replayPointIndex(widget.points, _elapsedMs);

  TrackPoint? get _current => _index < 0 ? null : widget.points[_index];

  @override
  void initState() {
    super.initState();
    // 地图源切换（高德 ↔ 谷歌）时重建底图与坐标口径。
    mapTileSourceStore.addListener(_onMapSourceChanged);
    mapTileSourceStore.load();
    widget.position?.addListener(_onExternalPosition);
    _onExternalPosition();
  }

  void _onExternalPosition() {
    final v = widget.position?.value;
    if (v == null || !mounted) return;
    final clamped = v.clamp(0, _totalMs);
    if ((clamped - _elapsedMs).abs() < 40) return;
    setState(() => _elapsedMs = clamped);
  }

  void _emitPosition() {
    widget.onPositionChanged?.call(_elapsedMs);
  }

  void _onMapSourceChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant Replay3dView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.position, widget.position)) {
      oldWidget.position?.removeListener(_onExternalPosition);
      widget.position?.addListener(_onExternalPosition);
      _onExternalPosition();
    }
    // 切换分析圈 / 轨迹集合时从头回放，避免沿旧进度显示新轨迹。
    // 用端点内容比较而非 List 身份：父级每次 build 都会重建切片列表，
    // 若按身份比较会导致回放进度被反复清零。
    if (!_sameTrack(oldWidget.points, widget.points)) {
      _stopTimer();
      _playing = false;
      _elapsedMs = 0;
    } else if (_elapsedMs > _totalMs) {
      _elapsedMs = _totalMs;
    }
  }

  static bool _sameTrack(List<TrackPoint> a, List<TrackPoint> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length || a.isEmpty) return a.length == b.length;
    final f1 = a.first, f2 = b.first, l1 = a.last, l2 = b.last;
    return f1.timeMs == f2.timeMs &&
        f1.lat == f2.lat &&
        f1.lon == f2.lon &&
        l1.timeMs == l2.timeMs &&
        l1.lat == l2.lat &&
        l1.lon == l2.lon;
  }

  void _ensureGeometry(bool useGcj) {
    final oldRef = _cachedReferencePoints;
    final newRef = widget.referencePoints;
    final refChanged = oldRef == null
        ? newRef != null
        : newRef == null || !_sameTrack(oldRef, newRef);
    if (_cachedUseGcj == useGcj &&
        _cachedPoints != null &&
        _sameTrack(_cachedPoints!, widget.points) &&
        !refChanged) {
      return;
    }

    List<(double lat, double lon)> convert(List<TrackPoint> points) => useGcj
        ? [for (final p in points) wgsToGcjLocal(p.lat, p.lon)]
        : [for (final p in points) (p.lat, p.lon)];
    _geo = convert(widget.points);
    _refGeo = newRef == null ? null : convert(newRef);
    _cachedPoints = widget.points;
    _cachedReferencePoints = newRef;
    _cachedUseGcj = useGcj;
    _geometryBuildCount++;
  }

  @override
  void dispose() {
    mapTileSourceStore.removeListener(_onMapSourceChanged);
    widget.position?.removeListener(_onExternalPosition);
    _stopTimer();
    super.dispose();
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _startTimer() {
    _stopTimer();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted) return;
      final next = _elapsedMs + replayAdvanceMs(100, _speed);
      if (next >= _totalMs) {
        setState(() {
          _elapsedMs = _totalMs;
          _playing = false;
        });
        _emitPosition();
        _stopTimer();
      } else {
        setState(() => _elapsedMs = next);
        _emitPosition();
      }
    });
  }

  void _togglePlay() {
    if (_totalMs <= 0) return;
    if (_playing) {
      setState(() => _playing = false);
      _stopTimer();
      return;
    }
    setState(() {
      if (_elapsedMs >= _totalMs) _elapsedMs = 0;
      _playing = true;
    });
    _startTimer();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.points.length < 2) {
      return SizedBox(
        height: widget.height,
        child: const Center(
          child: Text('轨迹点不足，无法 3D 回放',
            style: TextStyle(color: Colors.white54, fontSize: 12),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final totalMs = _totalMs;
    if (totalMs <= 0) {
      return SizedBox(
        height: widget.height,
        child: const Center(
          child: Text('轨迹时长无效，无法 3D 回放',
            style: TextStyle(color: Colors.white54, fontSize: 12),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final current = _current;
    final speedKmh = current == null ? null : videoGaugeSpeedKmh(current);
    final rawG = current == null ? null : current.combinedG;
    final g = (rawG != null && rawG.isFinite) ? rawG : null;
    final hasRef =
        widget.referencePoints != null && widget.referencePoints!.length >= 2;
    final deltaLabel = replayLapDeltaLabel(
      widget.currentLapMs,
      widget.referenceLapMs,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: widget.height,
          width: double.infinity,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Stack(
              children: [
                Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final size = constraints.biggest;
                      if (size.isEmpty) return const SizedBox.shrink();
                      final useGcj = mapTileSourceStore.source.usesGcj;
                      final cur = _current;
                      // 坐标转换只在轨迹或底图坐标系变化时执行；播放 tick 复用结果。
                      _ensureGeometry(useGcj);
                      final geo = _geo;
                      final refGeo = _refGeo;
                      // 跟随模式：真正的追车 3D 视角（车头朝前 + 地面透视
                      // + 相机跟车）。之前只是在当前点周围画一个 2D 俯视
                      // 圆，看不出“车在往前走”，这里改为透视投影。
                      if (_follow) {
                        _ensureDisplaySamples();
                        if (_display.length >= 2) {
                          final idx = _index < 0
                              ? 0
                              : _index.clamp(0, geo.length - 1);
                          final targetMs =
                              widget.points.first.timeMs + _elapsedMs;
                          final sIdx = replaySampleIndexAt(_display, targetMs);
                          final targetHeading = _sampleHeadingAt(
                            _display,
                            sIdx,
                          );
                          // 相机运镜：航向按最短角差低通，弯里平滑转头，
                          // 不会跟着单点 GPS 抖动左右甩。
                          final heading = _headingInit
                              ? _lastHeadingRad +
                                    replayAngleDelta(
                                          _lastHeadingRad,
                                          targetHeading,
                                        ) *
                                        0.22
                              : targetHeading;
                          _headingInit = true;
                          _lastHeadingRad = heading;
                          final refSamples = _refDisplay;
                          final curSpeed =
                              _current?.speed != null && _current!.speed.isFinite
                              ? _current!.speed * 3.6
                              : 0.0;
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              CustomPaint(
                                painter: _ChasePainter(
                                  samples: _display,
                                  currentSample: sIdx,
                                  headingRad: heading,
                                  speedKmh: curSpeed,
                                  referenceSamples: refSamples,
                                ),
                              ),
                              // 右下角卫星小地图：固定全轨迹范围，位置点
                              // 随回放移动，避免每帧重算瓦片。
                              Positioned(
                                right: 8,
                                bottom: 8,
                                child: _ReplayMiniMap(
                                  geo: geo,
                                  currentIndex: idx,
                                  useGcj: useGcj,
                                ),
                              ),
                            ],
                          );
                        }
                      }
                      final maxZoom = useGcj
                          ? amapSatelliteMaxZoom
                          : googleTileMaxZoom;
                      List<({double lat, double lon})> named(
                        List<(double, double)> ps,
                      ) => [for (final g in ps) (lat: g.$1, lon: g.$2)];
                      // 相机：跟随 = 当前点 + 速度自适应半径（v1.8.5 test22）。
                      // 低速看细节（≈330m）、高速看远处走线（≈2.2km）；
                      // 全程 = 整条轨迹等比入画。
                      final curGeo = cur == null ? null : geo[_index];
                      final speedKmh = cur == null ? 0.0 : (cur.speed * 3.6);
                      // 半径按速度线性插值：0 km/h → 0.003°，200 km/h → 0.020°。
                      final followRadius =
                          0.003 + (speedKmh.clamp(0.0, 200.0) / 200.0) * 0.017;
                      final followNamed = curGeo == null
                          ? null
                          : [
                              (
                                lat: curGeo.$1 - followRadius,
                                lon: curGeo.$2 - followRadius,
                              ),
                              (
                                lat: curGeo.$1 + followRadius,
                                lon: curGeo.$2 + followRadius,
                              ),
                            ];
                      final bounds = (_follow && followNamed != null)
                          ? analysisGeoBounds(followNamed)
                          : analysisGeoBounds(named(geo));
                      if (bounds == null) {
                        return const Center(
                          child: Text('轨迹范围无效',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                        );
                      }
                      final zoom = analysisGeoZoom(
                        bounds: bounds,
                        widthPx: size.width,
                        heightPx: size.height,
                        maxZoom: maxZoom,
                      );
                      final projector = AnalysisGeoProjector(
                        bounds: bounds,
                        zoom: zoom,
                        size: size,
                      );
                      return ColoredBox(
                        color: const Color(0xFF0A0A0A),
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: _ReplaySatelliteLayer(
                                projector: projector,
                                useGcj: useGcj,
                              ),
                            ),
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _ReplayOverlayPainter(
                                  projector: projector,
                                  geo: geo,
                                  refGeo: refGeo,
                                  points: widget.points,
                                  currentIndex: _index,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                // 左上：当前速度 / G 值徽标（实测读数，无效不显示）。
                if (speedKmh != null || g != null)
                  Positioned(
                    left: 8,
                    top: 8,
                    child: _ReplayBadge(
                      key: const ValueKey('replay-3d-readout'),
                      text: [
                        if (speedKmh != null)
                          '${speedKmh.toStringAsFixed(0)} km/h',
                        if (g != null) '${g.toStringAsFixed(2)} G',
                      ].join(' · '),
                    ),
                  ),
                // 右上：当前视角 / 底图源（追车时为 3D，俯瞰时随设置切源）。
                Positioned(
                  right: 8,
                  top: 8,
                  child: _ReplayBadge(
                    text: _follow
                        ? '3D 第三人称'
                        : '${mapTileSourceStore.source.label}卫星',
                    color: const Color(0xFF22D3EE),
                  ),
                ),
                // 左下：VS 双轨迹图例。
                if (hasRef)
                  Positioned(
                    left: 8,
                    bottom: 8,
                    child: Row(
                      children: [
                        _ReplayBadge(
                          text:
                              '本圈${widget.currentLapNumber != null ? ' ${widget.currentLapNumber}' : ''}',
                          color: Colors.white,
                        ),
                        const SizedBox(width: 6),
                        _ReplayBadge(
                          text:
                              '对比圈${widget.referenceLapNumber != null ? ' ${widget.referenceLapNumber}' : ''}',
                          color: const Color(0xFF22D3EE),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        // VS 圈速差：有当前圈与对比圈用时才显示（不编数）。
        if (deltaLabel != null && hasRef)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text('第 ${widget.currentLapNumber ?? '-'} 圈 '
              '${replayTimeLabel(widget.currentLapMs ?? 0)} vs 第 '
              '${widget.referenceLapNumber ?? '-'} 圈 '
              '${replayTimeLabel(widget.referenceLapMs ?? 0)} · VS $deltaLabel',
              key: const ValueKey('replay-3d-lap-delta'),
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ),
        const SizedBox(height: 4),
        Row(
          children: [
            IconButton(
              key: const ValueKey('replay-3d-play-pause'),
              icon: Icon(
                _playing ? Icons.pause : Icons.play_arrow,
                color: Colors.white,
              ),
              tooltip: _playing ? '暂停' : '播放',
              onPressed: _togglePlay,
            ),
            Expanded(
              child: Slider(
                key: const ValueKey('replay-3d-slider'),
                value: _elapsedMs.toDouble().clamp(
                  0.0,
                  totalMs > 0 ? totalMs.toDouble() : 1.0,
                ),
                min: 0,
                max: totalMs > 0 ? totalMs.toDouble() : 1.0,
                onChanged: totalMs > 0
                    ? (v) {
                        setState(() => _elapsedMs = v.round());
                        _emitPosition();
                      }
                    : null,
              ),
            ),
            Text(
              '${replayTimeLabel(_elapsedMs)} / ${replayTimeLabel(totalMs)}',
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
        Row(
          children: [
            // 速度无效时不显示速度，不编数。
            if (speedKmh != null)
              Text(
                '${speedKmh.toStringAsFixed(0)} km/h',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            if (g != null)
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: Text(
                  'G ${g.toStringAsFixed(2)}',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
            const Spacer(),
            ChoiceChip(
              key: const ValueKey('replay-3d-follow'),
              label: Text(_follow ? '3D 第三人称' : '卫星俯瞰'),
              selected: _follow,
              onSelected: (v) => setState(() => _follow = v),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final s in ReplaySpeed.values)
              ChoiceChip(
                key: ValueKey('replay-3d-speed-${s.label}'),
                label: Text(s.label),
                selected: _speed == s,
                onSelected: (_) => setState(() => _speed = s),
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
      ],
    );
  }
}

/// 回放地图上的小徽标（深色半透明底 + 彩点 / 文本）。
class _ReplayBadge extends StatelessWidget {
  final String text;
  final Color? color;

  const _ReplayBadge({super.key, this.text = '', this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (color != null) ...[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 4),
          ],
          Text(text, style: const TextStyle(color: Colors.white, fontSize: 10)),
        ],
      ),
    );
  }
}

/// 回放卫星底图层：按地图源设置拉真实卫星瓦片（高德 GCJ-02 / 谷歌
/// WGS-84），与叠加层共用同一 [AnalysisGeoProjector]，保证轨迹压在
/// 真实道路上。瓦片累计失败达阈值时回落到深色网格 + 重试，绝不纯黑。
class _ReplaySatelliteLayer extends StatefulWidget {
  final AnalysisGeoProjector projector;
  final bool useGcj;

  const _ReplaySatelliteLayer({required this.projector, required this.useGcj});

  @override
  State<_ReplaySatelliteLayer> createState() => _ReplaySatelliteLayerState();
}

class _ReplaySatelliteLayerState extends State<_ReplaySatelliteLayer> {
  final Set<String> _failed = {};
  int _retryKey = 0;
  // v1.8.5 test22：谷歌源瓦片失败达阈值时自动切一次高德（国内谷歌
  // 卫星被墙是常态），只切一次避免在高德也不可达时无限来回。
  bool _autoSwitched = false;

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
    if (mounted) {
      setState(() {
        _failed.clear();
        _retryKey++;
      });
    }
  }

  void _retry() {
    setState(() {
      _failed.clear();
      _retryKey++;
    });
  }

  String _tileUrl(int z, int x, int y) => widget.useGcj
      ? amapSatelliteTileUrl(z, x, y)
      : satelliteTileUrlFor(MapTileSource.google, z, x, y);

  Widget _tile(AnalysisGeoProjector p, int x, int y) {
    final r = p.tileScreenRect(x, y);
    final url = _tileUrl(p.zoom, x, y);
    return Positioned(
      left: r.left,
      top: r.top,
      width: r.width,
      height: r.height,
      child: Image.network(
        url,
        // 重试 / 切源时换 key，强制重新发起请求。
        key: ValueKey(
          'replay-sat-${widget.useGcj ? 'gcj' : 'wgs'}'
          '-$_retryKey-${p.zoom}-$x-$y',
        ),
        fit: BoxFit.fill,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) {
          if (_failed.add(url)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() {});
            });
          }
          // 设备热点无外网时改走手机流量重拉卫星瓦片。
          return CellularImageFallback(
            url: url,
            fit: BoxFit.fill,
            background: Colors.transparent,
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final projector = widget.projector;
    // 谷歌源失败达阈值 → 自动切一次高德（v1.8.5 test22）。
    if (!_autoSwitched &&
        !widget.useGcj &&
        shouldFallbackToSchematic(_failed.length)) {
      _autoSwitched = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        mapTileSourceStore.setSource(MapTileSource.amap);
      });
    }
    if (shouldFallbackToSchematic(_failed.length)) {
      // 深色网格占位 + 重试：绝不整屏纯黑，也不贴错误码图。
      return Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _ReplayGridPainter(),
              size: Size.infinite,
            ),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.satellite_alt_outlined,
                  color: Colors.white38,
                  size: 30,
                ),
                const SizedBox(height: 6),
                Text('卫星底图加载失败',
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
                const SizedBox(height: 8),
                GestureDetector(
                  onTap: _retry,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Text('重试',
                      style: TextStyle(
                        color: Color(0xFF22D3EE),
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }
    final tr = projector.tileRange;
    return Stack(
      children: [
        Positioned.fill(child: Container(color: const Color(0xFF0A0A0A))),
        for (var x = tr.x0; x <= tr.x1; x++)
          for (var y = tr.y0; y <= tr.y1; y++) _tile(projector, x, y),
      ],
    );
  }
}

/// 回放叠加层：速度彩色轨迹（已播彩虹 / 未播暗）、参考圈 VS 对比、
/// 起终点 / 当前点标记、速度标注与图例。与底图共用同一投影。
class _ReplayOverlayPainter extends CustomPainter {
  final AnalysisGeoProjector projector;
  final List<(double lat, double lon)> geo;
  final List<(double lat, double lon)>? refGeo;
  final int currentIndex;
  final List<TrackPoint> points;

  _ReplayOverlayPainter({
    required this.projector,
    required this.geo,
    this.refGeo,
    required this.currentIndex,
    required this.points,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (geo.length < 2) return;
    Offset proj((double lat, double lon) g) => projector.project(g.$1, g.$2);
    final projected = geo.map(proj).toList();

    // 未播部分：暗色主线。
    final dimPath = Path();
    for (var i = 0; i < projected.length; i++) {
      if (i == 0) {
        dimPath.moveTo(projected[i].dx, projected[i].dy);
      } else {
        dimPath.lineTo(projected[i].dx, projected[i].dy);
      }
    }
    canvas.drawPath(
      dimPath,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.25)
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );

    // 已播部分：速度彩虹着色（区间取自本节实测速度）。
    final speedsKmh = points
        .map((p) => p.speed * 3.6)
        .where((v) => v.isFinite)
        .toList();
    final minKmh = speedsKmh.isEmpty ? 0.0 : speedsKmh.reduce(math.min);
    final maxKmh = speedsKmh.isEmpty ? 0.0 : speedsKmh.reduce(math.max);
    final playedEnd = currentIndex.clamp(0, points.length - 1);
    for (var i = 1; i <= playedEnd; i++) {
      final midKmh = (points[i - 1].speed + points[i].speed) / 2 * 3.6;
      canvas.drawLine(
        projected[i - 1],
        projected[i],
        Paint()
          ..color = speedToRainbowColor(midKmh, minKmh, maxKmh)
          ..strokeWidth = 3.5
          ..strokeCap = StrokeCap.round,
      );
    }

    // 参考圈 VS 对比：青色单色线画在本圈之上，两条轨迹同屏可辨。
    final ref = refGeo;
    if (ref != null && ref.length >= 2) {
      final rp = ref.map(proj).toList();
      final paint = Paint()
        ..color = const Color(0xFF22D3EE)
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round;
      for (var i = 1; i < rp.length; i++) {
        canvas.drawLine(rp[i - 1], rp[i], paint);
      }
    }

    // 起点绿点 / 终点白点（实测首末点，不编位置）。
    canvas.drawCircle(projected.first, 5, Paint()..color = Colors.greenAccent);
    canvas.drawCircle(projected.last, 5, Paint()..color = Colors.white);

    // 当前位置：白心红环。
    if (currentIndex >= 0 && currentIndex < projected.length) {
      final pos = projected[currentIndex];
      canvas.drawCircle(pos, 4, Paint()..color = Colors.white);
      canvas.drawCircle(
        pos,
        5,
        Paint()
          ..color = Colors.red
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }

    // 速度标注 + 图例（画在最上层，不随相机变形）。
    _paintSpeedLabels(canvas, size, projected, minKmh, maxKmh);
    // v1.8.5 test22：弯道三段速度标注（入弯红 / 弯心黄 / 出弯绿）。
    _paintCornerLabels(canvas, projected);
    _paintLegend(canvas, size, minKmh, maxKmh);
  }

  /// 弯道识别：按航向变化率找连续转弯段，在入弯 / 弯心 / 出弯三个点
  /// 画圆形标记 + 速度。阈值：连续 ≥3 个采样点航向累计变化 > 12° 视为弯道。
  /// 只标速度不偏移位置，不编数据。
  void _paintCornerLabels(Canvas canvas, List<Offset> projected) {
    if (points.length < 5 || projected.length != points.length) return;
    // 1. 计算相邻点的航向变化（°），处理 ±180° 跨界。
    final turnRates = List<double>.filled(points.length, 0);
    for (var i = 1; i < points.length; i++) {
      final prev = points[i - 1].bearing;
      final curr = points[i].bearing;
      if (!prev.isFinite || !curr.isFinite) continue;
      var diff = curr - prev;
      while (diff > 180) diff -= 360;
      while (diff < -180) diff += 360;
      turnRates[i] = diff;
    }
    // 2. 移动平均平滑（窗口 3），减少 GPS 航向抖动。
    final smoothed = List<double>.filled(points.length, 0);
    for (var i = 1; i < points.length - 1; i++) {
      smoothed[i] = (turnRates[i - 1] + turnRates[i] + turnRates[i + 1]) / 3;
    }
    // 3. 找累计变化 > 12° 的连续段（弯道）。
    var i = 1;
    while (i < points.length) {
      if (smoothed[i].abs() < 1.5) {
        i++;
        continue;
      }
      // 找到候选起点，向同向累计。
      final start = i;
      final sign = smoothed[i] > 0 ? 1 : -1;
      var cum = 0.0;
      var maxRate = 0.0;
      var apex = i;
      var j = i;
      while (j < points.length && smoothed[j] * sign > 0.3) {
        cum += smoothed[j];
        if (smoothed[j].abs() > maxRate) {
          maxRate = smoothed[j].abs();
          apex = j;
        }
        j++;
      }
      final end = j - 1;
      // 累计转角够大才视为弯道；长度 ≥3 点。
      if (cum.abs() >= 12 && end - start >= 2) {
        _drawCornerMark(
          canvas,
          projected[start],
          points[start].speed * 3.6,
          const Color(0xFFFF5252),
        ); // 入弯：红
        _drawCornerMark(
          canvas,
          projected[apex],
          points[apex].speed * 3.6,
          const Color(0xFFFFD740),
        ); // 弯心：黄
        _drawCornerMark(
          canvas,
          projected[end],
          points[end].speed * 3.6,
          const Color(0xFF69F0AE),
        ); // 出弯：绿
      }
      i = j;
    }
  }

  void _drawCornerMark(Canvas canvas, Offset pos, double kmh, Color color) {
    if (!kmh.isFinite || kmh < 0) return;
    // 圆点标记。
    canvas.drawCircle(pos, 6, Paint()..color = color);
    canvas.drawCircle(
      pos,
      6,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    // 速度文字（带半透明底）。
    final tp = TextPainter(
      text: TextSpan(
        text: kmh.toStringAsFixed(0),
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final bg = Rect.fromLTWH(
      pos.dx - tp.width / 2 - 3,
      pos.dy + 9,
      tp.width + 6,
      tp.height + 3,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(bg, const Radius.circular(3)),
      Paint()..color = Colors.black.withValues(alpha: 0.65),
    );
    tp.paint(canvas, Offset(pos.dx - tp.width / 2, pos.dy + 10));
  }

  void _paintSpeedLabels(
    Canvas canvas,
    Size size,
    List<Offset> projected,
    double minKmh,
    double maxKmh,
  ) {
    if (projected.length < 3) return;
    const ts = TextStyle(
      color: Colors.white,
      fontSize: 10,
      fontWeight: FontWeight.bold,
    );
    const samples = 5;
    final step = (projected.length / samples).floor().clamp(
      1,
      projected.length,
    );
    for (var i = 0; i < projected.length; i += step) {
      final kmh = points[i].speed * 3.6;
      if (!kmh.isFinite || kmh < 0) continue;
      final tp = TextPainter(
        text: TextSpan(text: '${kmh.toStringAsFixed(0)}', style: ts),
        textDirection: TextDirection.ltr,
      )..layout();
      final pos = projected[i];
      final bg = Rect.fromLTWH(
        pos.dx - tp.width / 2 - 2,
        pos.dy - tp.height - 6,
        tp.width + 4,
        tp.height + 2,
      );
      canvas.drawRect(
        bg,
        Paint()..color = Colors.black.withValues(alpha: 0.55),
      );
      tp.paint(canvas, Offset(pos.dx - tp.width / 2, pos.dy - tp.height - 5));
    }
  }

  void _paintLegend(Canvas canvas, Size size, double minKmh, double maxKmh) {
    const w = 110.0;
    const h = 6.0;
    final left = size.width - w - 10;
    final top = size.height - 18;
    final rect = Rect.fromLTWH(left, top, w, h);
    final shader = const LinearGradient(
      colors: [
        Color(0xFF2563EB),
        Color(0xFF22C55E),
        Color(0xFFFACC15),
        Color(0xFFE10600),
      ],
    ).createShader(rect);
    canvas.drawRect(rect, Paint()..shader = shader);
    const ts = TextStyle(color: Colors.white70, fontSize: 9);
    final a = TextPainter(
      text: TextSpan(text: '${minKmh.toStringAsFixed(0)}', style: ts),
      textDirection: TextDirection.ltr,
    )..layout();
    final b = TextPainter(
      text: TextSpan(text: '${maxKmh.toStringAsFixed(0)} km/h', style: ts),
      textDirection: TextDirection.ltr,
    )..layout();
    a.paint(canvas, Offset(left, top - 12));
    b.paint(canvas, Offset(left + w - b.width, top - 12));
  }

  @override
  bool shouldRepaint(covariant _ReplayOverlayPainter old) =>
      old.currentIndex != currentIndex ||
      old.projector != projector ||
      old.geo != geo ||
      old.refGeo != refGeo;
}

/// 瓦片失败回落：深色网格，避免纯黑。
class _ReplayGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF0A0A0A),
    );
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 1;
    const step = 40.0;
    for (double x = 0; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = 0; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _ReplayGridPainter old) => false;
}

/// 3D 第三人称相机绘制（Dragy 路线务实版）。
///
/// 决定观感的四环都落在这一层：
/// 1. 赛道几何：沿实测海拔铺出地形走廊（无海拔则为平地），道路有
///    真实宽度，不再是一根线；
/// 2. 轨迹平滑：入参已是 replay_geometry 去噪 + Catmull-Rom 等距
///    重采样样本，弯角顺滑、疏密均匀；
/// 3. 相机运镜：车头朝前的地面透视，地平线随速度略微下压（高速看
///    得更远），转向由外层低通后传入，弯里平滑转头；
/// 4. 数据可视化：速度彩虹路带、参考圈青色幽灵带、距离刻度、车标。
///
/// 只画实测（平滑显示）数据，不虚构轨迹；海拔缺失按平地画。
class _ChasePainter extends CustomPainter {
  final List<ReplaySample> samples;
  final List<ReplaySample>? referenceSamples;
  final int currentSample;
  final double headingRad;
  final double speedKmh;

  /// 相机在车后 30m、离地约 13m（高位追车：能看到车顶与前方整段走线，
  /// 不是贴在车尾的近距离视角）。
  static const double _camBackM = 30;

  /// 车身锚点落在画面高度 68% 处（中下部完整可见，前方留足赛道）。
  static const double _carAnchorY = 0.68;

  /// 地形走廊横向采样列（米，相对道路中线）。列更密，坡面与路肩
  /// 过渡更顺，不再是一块块大色块。
  static const List<double> _terrainCols = [
    -95, -65, -42, -24, -10, 0, 10, 24, 42, 65, 95, //
  ];

  _ChasePainter({
    required this.samples,
    required this.currentSample,
    required this.headingRad,
    required this.speedKmh,
    this.referenceSamples,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.length < 2 || size.isEmpty) return;
    final n = samples.length;
    final idx = currentSample.clamp(0, n - 1);
    final origin = samples[idx];
    final spd = speedKmh.isFinite ? speedKmh.clamp(0.0, 320.0) : 0.0;
    // 高速时地平线略微上移，露出更远的路段（运镜细节）。
    final horizonY =
        size.height * (0.28 - 0.04 * (spd / 240).clamp(0.0, 1.0));
    final focal = size.width * 1.02;
    // 反推相机离地高度，使车身（原点）正好落在画面 [_carAnchorY] 处：
    // y = horizon + focal * camHeight / camBack，解出 camHeight。
    final camHeightM = math.max(
      2.0,
      (size.height * _carAnchorY - horizonY) * _camBackM / focal,
    );
    final cosLat = math.cos(origin.lat * math.pi / 180);
    final sinH = math.sin(headingRad);
    final cosH = math.cos(headingRad);

    double fwdOf(ReplaySample s) =>
        ((s.lon - origin.lon) * 111320 * cosLat) * sinH +
        ((s.lat - origin.lat) * 110540) * cosH;
    double rightOf(ReplaySample s) =>
        ((s.lon - origin.lon) * 111320 * cosLat) * cosH -
        ((s.lat - origin.lat) * 110540) * sinH;

    Offset? proj(double fwd, double right, double ele) {
      final depth = fwd + _camBackM;
      if (depth < 1.5) return null;
      final relEle = (ele - origin.eleM).clamp(-60.0, 60.0);
      final y = horizonY + focal * (camHeightM - relEle) / depth;
      if (y < horizonY - 4 || y > size.height + 120) return null;
      final x = size.width / 2 + focal * right / depth;
      if (x < -size.width || x > size.width * 2) return null;
      return Offset(x, y);
    }

    final f = List<double>.generate(n, (i) => fwdOf(samples[i]));
    final r = List<double>.generate(n, (i) => rightOf(samples[i]));
    final order = <int>[];
    for (var i = 1; i < n; i++) {
      if (f[i - 1] + _camBackM < 1.5 || f[i] + _camBackM < 1.5) continue;
      order.add(i);
    }
    if (order.isEmpty) {
      // 当前点附近没有前方线段（如停在终点）：仍画天空、地面与车，
      // 不留纯黑画面。
      _paintSky(canvas, size, horizonY);
      _paintCar(canvas, size, origin, proj);
      return;
    }
    order.sort((a, b) => f[b].compareTo(f[a])); // 远 → 近

    _paintSky(canvas, size, horizonY);

    // 地形走廊：按实测海拔起伏，远处先画。
    for (final i in order) {
      _paintTerrainQuad(canvas, i, f, r, origin, proj);
    }

    // 参考圈幽灵带（青色，先画在本圈下面）。
    final ref = referenceSamples;
    if (ref != null && ref.length >= 2) {
      final refF = <double>[];
      final refR = <double>[];
      for (final s in ref) {
        refF.add(
          ((s.lon - origin.lon) * 111320 * cosLat) * sinH +
              ((s.lat - origin.lat) * 110540) * cosH,
        );
        refR.add(
          ((s.lon - origin.lon) * 111320 * cosLat) * cosH -
              ((s.lat - origin.lat) * 110540) * sinH,
        );
      }
      _paintRibbon(
        canvas,
        ref,
        refF,
        refR,
        proj,
        halfWidthM: 2.2,
        colorAt: (_) => const Color(0xFF22D3EE).withValues(alpha: 0.5),
      );
    }

    // 本圈：深灰路面 + 速度彩虹中心带。
    final finite = [
      for (final s in samples)
        if (s.speedKmh.isFinite) s.speedKmh,
    ];
    final minK = finite.isEmpty ? 0.0 : finite.reduce(math.min);
    final maxK = finite.isEmpty ? 0.0 : finite.reduce(math.max);
    _paintRibbon(
      canvas,
      samples,
      f,
      r,
      proj,
      halfWidthM: 6.0,
      baseColor: const Color(0xFF2B2E33).withValues(alpha: 0.94),
      coloredHalfWidthM: 1.8,
      colorAt: (i) {
        final v = samples[i].speedKmh;
        return speedToRainbowColor(v.isFinite ? v : minK, minK, maxK);
      },
    );

    // 路缘白线 + 中心虚线：给高位第三人称视角一个清晰的道路尺度。
    _paintRoadMarkings(canvas, samples, f, r, proj);
    _paintDistanceTicks(canvas, origin, proj);
    _paintCar(canvas, size, origin, proj);
  }

  void _paintSky(Canvas canvas, Size size, double horizonY) {
    final sky = Rect.fromLTWH(0, 0, size.width, horizonY + 1);
    canvas.drawRect(
      sky,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF070C14), Color(0xFF2A3B52)],
        ).createShader(sky),
    );
    // 地面底色（地形走廊之外的部分）。
    final ground = Rect.fromLTWH(
      0,
      horizonY,
      size.width,
      size.height - horizonY,
    );
    canvas.drawRect(
      ground,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF121A15), Color(0xFF050807)],
        ).createShader(ground),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, horizonY - 1, size.width, 2),
      Paint()..color = Colors.white.withValues(alpha: 0.15),
    );
  }

  /// 一条地形带：以相邻两个样本为前后边、横向按 [_terrainCols]
  /// 切成若干四边形。高度取样本海拔，左右列做明暗差，形成立体感。
  void _paintTerrainQuad(
    Canvas canvas,
    int i,
    List<double> f,
    List<double> r,
    ReplaySample origin,
    Offset? Function(double, double, double) proj,
  ) {
    final e0 = samples[i - 1].eleM;
    final e1 = samples[i].eleM;
    for (var c = 0; c < _terrainCols.length - 1; c++) {
      final rA = _terrainCols[c];
      final rB = _terrainCols[c + 1];
      final p1 = proj(f[i - 1], r[i - 1] + rA, e0);
      final p2 = proj(f[i - 1], r[i - 1] + rB, e0);
      final p3 = proj(f[i], r[i] + rB, e1);
      final p4 = proj(f[i], r[i] + rA, e1);
      if (p1 == null || p2 == null || p3 == null || p4 == null) continue;
      final path = Path()
        ..moveTo(p1.dx, p1.dy)
        ..lineTo(p2.dx, p2.dy)
        ..lineTo(p3.dx, p3.dy)
        ..lineTo(p4.dx, p4.dy)
        ..close();
      final relH = ((e0 + e1) / 2 - origin.eleM).clamp(-40.0, 40.0);
      final shade = (0.52 + relH / 70).clamp(0.28, 0.92);
      final base = Color.lerp(
        const Color(0xFF1B2A20),
        const Color(0xFF5D7048),
        shade,
      )!;
      // 左右列交替明暗，模拟坡面受光方向；沿赛道方向每 6 段换一次
      // 割草纹明暗，地面不再是一整片纯色。
      final side = (c.isEven ? 0.92 : 1.05).clamp(0.0, 1.0);
      final bandLight = (i ~/ 6).isEven;
      var color = Color.lerp(const Color(0xFF0B0F0C), base, side)!;
      color = Color.lerp(
        color,
        bandLight ? Colors.white : Colors.black,
        0.05,
      )!;
      // 远处加一层空气透视（向天空色靠拢），纵深更自然。
      final depth = (f[i] + f[i - 1]) / 2 + _camBackM;
      final fog = ((depth - 90) / 520).clamp(0.0, 0.45);
      if (fog > 0) {
        color = Color.lerp(color, const Color(0xFF32465C), fog)!;
      }
      canvas.drawPath(path, Paint()..color = color);
    }
  }

  /// 带宽度路带：剔除相机后方线段，远→近绘制保证遮挡关系。
  void _paintRibbon(
    Canvas canvas,
    List<ReplaySample> src,
    List<double> f,
    List<double> r,
    Offset? Function(double, double, double) proj, {
    required double halfWidthM,
    required Color Function(int) colorAt,
    Color? baseColor,
    double coloredHalfWidthM = 0,
  }) {
    final n = src.length;
    if (n < 2) return;
    final order = <int>[];
    for (var i = 1; i < n; i++) {
      if (f[i - 1] + _camBackM < 1.5 || f[i] + _camBackM < 1.5) continue;
      order.add(i);
    }
    order.sort((a, b) => f[b].compareTo(f[a]));
    for (final i in order) {
      void quad(double hw, Color color) {
        final p1 = proj(f[i - 1], r[i - 1] - hw, src[i - 1].eleM);
        final p2 = proj(f[i - 1], r[i - 1] + hw, src[i - 1].eleM);
        final p3 = proj(f[i], r[i] + hw, src[i].eleM);
        final p4 = proj(f[i], r[i] - hw, src[i].eleM);
        if (p1 == null || p2 == null || p3 == null || p4 == null) return;
        final path = Path()
          ..moveTo(p1.dx, p1.dy)
          ..lineTo(p2.dx, p2.dy)
          ..lineTo(p3.dx, p3.dy)
          ..lineTo(p4.dx, p4.dy)
          ..close();
        canvas.drawPath(path, Paint()..color = color);
      }

      if (baseColor != null) quad(halfWidthM, baseColor);
      quad(baseColor == null ? halfWidthM : coloredHalfWidthM, colorAt(i));
    }
  }

  /// 路面标线：两侧连续白边线 + 中心虚线。只画实测路段，
  /// 与地貌/走线同一投影，不做装饰性假路。
  void _paintRoadMarkings(
    Canvas canvas,
    List<ReplaySample> src,
    List<double> f,
    List<double> r,
    Offset? Function(double, double, double) proj,
  ) {
    final n = src.length;
    if (n < 2) return;
    final order = <int>[];
    for (var i = 1; i < n; i++) {
      if (f[i - 1] + _camBackM < 1.5 || f[i] + _camBackM < 1.5) continue;
      order.add(i);
    }
    order.sort((a, b) => f[b].compareTo(f[a]));
    final edge = Paint()
      ..color = const Color(0xBFE8EAED)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    final center = Paint()
      ..color = const Color(0x8AFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    for (final i in order) {
      for (final side in const <double>[-5.2, 5.2]) {
        final a = proj(f[i - 1], r[i - 1] + side, src[i - 1].eleM);
        final b = proj(f[i], r[i] + side, src[i].eleM);
        if (a != null && b != null) canvas.drawLine(a, b, edge);
      }
      // 中心虚线：每 3 段画 2 段，避免高频小线段拖慢绘制。
      if (i % 3 < 2) {
        final a = proj(f[i - 1], r[i - 1], src[i - 1].eleM);
        final b = proj(f[i], r[i], src[i].eleM);
        if (a != null && b != null) canvas.drawLine(a, b, center);
      }
    }
  }

  /// 路面横向刻度：给距离与速度一个尺度参照。
  void _paintDistanceTicks(
    Canvas canvas,
    ReplaySample origin,
    Offset? Function(double, double, double) proj,
  ) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.20)
      ..strokeWidth = 1.4;
    for (final d in const <double>[25, 50, 100, 150, 200, 300]) {
      final a = proj(d, -6.2, origin.eleM);
      final b = proj(d, 6.2, origin.eleM);
      if (a != null && b != null) canvas.drawLine(a, b, paint);
    }
  }

  /// 第三人称车模：镜头在车后上方，画面中下部完整看到车尾 + 车顶面，
  /// 不是贴在车屁股上的第一视角。纯矢量绘制（车漆渐变、高光/暗部、
  /// 后窗反光、车顶、尾翼、轮毂、LED 尾灯与地面阴影），随画布宽度
  /// 等比缩放；不给车加任何数据含义，只作观感锚点。
  void _paintCar(
    Canvas canvas,
    Size size,
    ReplaySample origin,
    Offset? Function(double, double, double) proj,
  ) {
    final c =
        proj(0, 0, origin.eleM) ??
        Offset(size.width / 2, size.height * _carAnchorY);
    final w = (size.width * 0.155).clamp(58.0, 96.0);
    final h = w * 0.62;
    final cx = c.dx;
    final bottom = c.dy + h * 0.04;
    final left = cx - w / 2;
    final right = cx + w / 2;
    final roofInset = w * 0.20;
    final beltY = bottom - h * 0.50;
    final glassTopY = bottom - h * 0.78;
    final roofRearY = bottom - h * 0.95;
    final roofFrontY = bottom - h * 1.04;

    // 1) 地面投影。
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(cx, bottom - h * 0.01),
        width: w * 1.34,
        height: h * 0.30,
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.46),
    );

    // 2) 后轮 + 轮毂（左右露出）。
    final tyreW = w * 0.14;
    final tyreH = h * 0.34;
    for (final side in [-1.0, 1.0]) {
      final tl = cx + side * (w * 0.43) - tyreW / 2;
      final rect = Rect.fromLTWH(tl, bottom - tyreH * 0.92, tyreW, tyreH);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(tyreW * 0.30)),
        Paint()..color = const Color(0xFF0A0B0D),
      );
      final rim = Rect.fromCenter(
        center: rect.center,
        width: tyreW * 0.52,
        height: tyreH * 0.52,
      );
      canvas.drawOval(rim, Paint()..color = const Color(0xFF3A3F47));
      canvas.drawOval(
        rim.deflate(tyreW * 0.08),
        Paint()..color = const Color(0xFF6B7280),
      );
      canvas.drawOval(
        Rect.fromCenter(
          center: rect.center,
          width: tyreW * 0.16,
          height: tyreW * 0.16,
        ),
        Paint()..color = const Color(0xFF1A1D22),
      );
    }

    // 3) 车身（后视梯形，下宽上窄）+ 红漆渐变。
    final body = Path()
      ..moveTo(left + w * 0.03, bottom)
      ..lineTo(left, bottom - h * 0.40)
      ..lineTo(left + roofInset * 0.42, beltY)
      ..lineTo(left + roofInset, glassTopY)
      ..lineTo(left + roofInset * 0.92, roofRearY)
      ..lineTo(right - roofInset * 0.92, roofRearY)
      ..lineTo(right - roofInset, glassTopY)
      ..lineTo(right - roofInset * 0.42, beltY)
      ..lineTo(right, bottom - h * 0.40)
      ..lineTo(right - w * 0.03, bottom)
      ..close();
    final bodyRect = Rect.fromLTRB(left, roofRearY, right, bottom);
    canvas.drawPath(
      body,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFF9B0A05),
            Color(0xFFE10600),
            Color(0xFFB00400),
            Color(0xFF5E0300),
          ],
          stops: [0.0, 0.42, 0.74, 1.0],
        ).createShader(bodyRect),
    );
    // 左侧高光 / 右侧暗部，模拟远处光源。
    canvas.save();
    canvas.clipPath(body);
    canvas.drawRect(
      Rect.fromLTRB(left, roofRearY, left + w * 0.30, bottom),
      Paint()..color = Colors.white.withValues(alpha: 0.10),
    );
    canvas.drawRect(
      Rect.fromLTRB(right - w * 0.22, roofRearY, right, bottom),
      Paint()..color = Colors.black.withValues(alpha: 0.18),
    );
    canvas.restore();
    canvas.drawPath(
      body,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeJoin = StrokeJoin.round,
    );

    // 4) 后风挡（深色玻璃 + 反光）。
    final glass = Path()
      ..moveTo(left + roofInset * 1.22, beltY - h * 0.02)
      ..lineTo(left + roofInset * 0.98, glassTopY + h * 0.02)
      ..lineTo(right - roofInset * 0.98, glassTopY + h * 0.02)
      ..lineTo(right - roofInset * 1.22, beltY - h * 0.02)
      ..close();
    canvas.drawPath(
      glass,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF1B2A3A), Color(0xFF070C12)],
        ).createShader(Rect.fromLTRB(left, glassTopY, right, beltY)),
    );
    canvas.drawPath(
      glass,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.30)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    canvas.drawLine(
      Offset(left + w * 0.30, beltY - h * 0.05),
      Offset(left + w * 0.40, glassTopY + h * 0.06),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.20)
        ..strokeWidth = 2.4,
    );

    // 5) 车顶面（从后上方看到的一小块，收窄）。
    final roof = Path()
      ..moveTo(left + roofInset * 0.98, glassTopY + h * 0.01)
      ..lineTo(left + roofInset * 1.28, roofFrontY)
      ..lineTo(right - roofInset * 1.28, roofFrontY)
      ..lineTo(right - roofInset * 0.98, glassTopY + h * 0.01)
      ..close();
    canvas.drawPath(
      roof,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF7E0501), Color(0xFFB40600)],
        ).createShader(Rect.fromLTRB(left, roofFrontY, right, glassTopY)),
    );
    canvas.drawPath(
      roof,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.28)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    // 6) 尾翼：横贯扰流板 + 端板 + 立柱。
    final wingY = beltY - h * 0.06;
    final wingH = h * 0.075;
    final strut = Paint()..color = const Color(0xFF15171B);
    for (final sx in [left + w * 0.30, right - w * 0.30]) {
      canvas.drawRect(
        Rect.fromLTWH(sx - w * 0.02, wingY + wingH, w * 0.04, h * 0.12),
        strut,
      );
    }
    final wingRect = Rect.fromLTWH(left + w * 0.10, wingY, w * 0.80, wingH);
    canvas.drawRRect(
      RRect.fromRectAndRadius(wingRect, Radius.circular(wingH * 0.4)),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF2A2D33), Color(0xFF0E0F12)],
        ).createShader(wingRect),
    );
    for (final ex in [left + w * 0.10, right - w * 0.10 - w * 0.03]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(ex, wingY - wingH * 0.35, w * 0.03, wingH * 1.9),
          const Radius.circular(1.5),
        ),
        Paint()..color = const Color(0xFF1B1E23),
      );
    }

    // 7) 尾灯：左右 LED 光带 + 微光 + 中间贯穿灯带。
    final lampY = bottom - h * 0.34;
    final lampH = h * 0.085;
    final lampW = w * 0.24;
    for (final lampLeft in [left + w * 0.06, right - w * 0.06 - lampW]) {
      final rect = Rect.fromLTWH(lampLeft, lampY, lampW, lampH);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect.inflate(lampH * 0.55),
          Radius.circular(lampH * 0.6),
        ),
        Paint()
          ..color = const Color(0xFFFF2D1F).withValues(alpha: 0.18)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(lampH * 0.45)),
        Paint()..color = const Color(0xFF6E0000),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          rect.deflate(lampH * 0.20),
          Radius.circular(lampH * 0.3),
        ),
        Paint()..color = const Color(0xFFFF3B30),
      );
      canvas.drawLine(
        Offset(rect.left + lampW * 0.14, rect.center.dy),
        Offset(rect.right - lampW * 0.14, rect.center.dy),
        Paint()
          ..color = const Color(0xFFFFC2BC)
          ..strokeWidth = lampH * 0.14,
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          left + w * 0.32,
          lampY + lampH * 0.34,
          w * 0.36,
          lampH * 0.18,
        ),
        const Radius.circular(1.5),
      ),
      Paint()..color = const Color(0xFFFF3B30).withValues(alpha: 0.55),
    );

    // 8) 后保险杠 / 扩散器 + 排气 + 牌照位。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(left + w * 0.05, bottom - h * 0.20, w * 0.90, h * 0.20),
        const Radius.circular(4),
      ),
      Paint()..color = const Color(0xFF15171B),
    );
    final diff = Paint()..color = const Color(0xFF2A2D32);
    for (var i = 0; i < 4; i++) {
      final dx = left + w * (0.30 + i * 0.10);
      canvas.drawRect(
        Rect.fromLTWH(dx, bottom - h * 0.15, w * 0.02, h * 0.12),
        diff,
      );
    }
    for (final ex in [left + w * 0.24, right - w * 0.24]) {
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(ex, bottom - h * 0.07),
          width: w * 0.06,
          height: h * 0.06,
        ),
        Paint()..color = const Color(0xFF050506),
      );
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(ex, bottom - h * 0.07),
          width: w * 0.045,
          height: h * 0.045,
        ),
        Paint()..color = const Color(0xFF3B3F46),
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(cx - w * 0.09, bottom - h * 0.175, w * 0.18, h * 0.075),
        const Radius.circular(1.5),
      ),
      Paint()..color = Colors.white.withValues(alpha: 0.16),
    );

    // 9) 车顶白色赛车条纹（livery，不写文字）。
    canvas.drawPath(
      Path()
        ..moveTo(cx - w * 0.035, glassTopY + h * 0.01)
        ..lineTo(cx - w * 0.028, roofFrontY)
        ..lineTo(cx + w * 0.028, roofFrontY)
        ..lineTo(cx + w * 0.035, glassTopY + h * 0.01)
        ..close(),
      Paint()..color = Colors.white.withValues(alpha: 0.75),
    );
  }

  @override
  bool shouldRepaint(covariant _ChasePainter old) =>
      old.currentSample != currentSample ||
      old.headingRad != headingRad ||
      old.speedKmh != speedKmh ||
      old.samples.length != samples.length ||
      old.referenceSamples?.length != referenceSamples?.length;
}

/// 小地图自绘层：整条轨迹 + 当前点（不依赖主图的显示样本）。
class _MiniMapPainter extends CustomPainter {
  final AnalysisGeoProjector projector;
  final List<(double, double)> geo;
  final int currentIndex;

  const _MiniMapPainter({
    required this.projector,
    required this.geo,
    required this.currentIndex,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (geo.length < 2) return;
    final path = Path();
    for (var i = 0; i < geo.length; i++) {
      final p = projector.project(geo[i].$1, geo[i].$2);
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.78)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..strokeJoin = StrokeJoin.round,
    );
    final i = currentIndex.clamp(0, geo.length - 1);
    final c = projector.project(geo[i].$1, geo[i].$2);
    canvas.drawCircle(c, 4.2, Paint()..color = Colors.black45);
    canvas.drawCircle(c, 3.2, Paint()..color = const Color(0xFFE10600));
    canvas.drawCircle(
      c,
      3.2,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant _MiniMapPainter old) =>
      old.currentIndex != currentIndex ||
      old.geo.length != geo.length ||
      old.projector != projector;
}

/// 右下角卫星小地图：固定整条轨迹范围，卫星底图与俯瞰模式同源，
/// 红点随回放移动；范围固定所以瓦片不会每帧重载。
class _ReplayMiniMap extends StatelessWidget {
  final List<(double, double)> geo;
  final int currentIndex;
  final bool useGcj;

  const _ReplayMiniMap({
    required this.geo,
    required this.currentIndex,
    required this.useGcj,
  });

  // 小地图放大到 132：同样范围下缩放级更高，卫星细节更清楚。
  static const Size _size = Size(132, 132);

  @override
  Widget build(BuildContext context) {
    if (geo.length < 2) return const SizedBox.shrink();
    final bounds = analysisGeoBounds([
      for (final g in geo) (lat: g.$1, lon: g.$2),
    ]);
    if (bounds == null) return const SizedBox.shrink();
    // 在整条轨迹入画的前提下再 +1 级，换取更细的卫星底图；
    // 受瓦片源最大级别约束，不会越界请求。
    final maxZoom = useGcj ? amapSatelliteMaxZoom : googleTileMaxZoom;
    final zoom = math.min(
      analysisGeoZoom(
            bounds: bounds,
            widthPx: _size.width,
            heightPx: _size.height,
            maxZoom: maxZoom,
          ) +
          1,
      maxZoom,
    );
    final projector = AnalysisGeoProjector(
      bounds: bounds,
      zoom: zoom,
      size: _size,
    );
    return Container(
      width: _size.width + 2,
      height: _size.height + 2,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: Colors.white24),
        boxShadow: const [
          BoxShadow(color: Colors.black54, blurRadius: 6, spreadRadius: 1),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _ReplaySatelliteLayer(projector: projector, useGcj: useGcj),
            CustomPaint(
              painter: _MiniMapPainter(
                projector: projector,
                geo: geo,
                currentIndex: currentIndex,
              ),
            ),
            Positioned(
              left: 4,
              top: 3,
              child: Text('卫星',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.75),
                  fontSize: 9,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
