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
/// 相机：镜头跟随式全览（默认）——锚点跟随当前位置、场景按车头旋转，
/// 同时把整条轨迹等比入画；也可切固定全览。当前位置用蓝色带光晕箭头。
/// 不引入重型 3D 引擎，瓦片与投影复用分析页既有能力，保持流畅。

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'amap_service.dart';
import 'map_tile_source.dart';
import 'models.dart';
import 'native_replay_3d.dart';
import 'perspective_projection.dart';
import 'recording_map_page.dart';
import 'replay_camera.dart';
import 'replay_cinematic.dart';
import 'replay_geometry.dart';
import 'replay_scene.dart';
import 'satellite_replay.dart';
import 'satellite_tiles.dart';
import 'track_analysis_geo.dart';
import 'vehicle_markers.dart';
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

  /// 交互式运镜回放（默认开）。关闭时回到旧版固定全览画笔。
  final bool cinematic;

  /// 车模（复用车库选择）；不传时按汽车默认车标显示。
  final TripMode vehicleMode;
  final String? vehicleStyleKey;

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
    this.cinematic = true,
    this.vehicleMode = TripMode.car,
    this.vehicleStyleKey,
  });

  @override
  State<Replay3dView> createState() => _Replay3dViewState();
}

class _Replay3dViewState extends State<Replay3dView>
    with TickerProviderStateMixin {
  int _elapsedMs = 0;
  bool _playing = false;
  ReplaySpeed _speed = ReplaySpeed.x1;

  /// 60fps 帧驱动（替代旧 100ms Timer）。只在播放时启动。
  Ticker? _ticker;
  int _lastTickUs = 0;

  /// 运镜状态：自动导演 + 用户手势临时接管。
  final ReplayCameraRig _cameraRig = ReplayCameraRig();
  ReplayCameraMode _cameraMode = ReplayCameraMode.chase;
  bool _autoDirecting = true;
  bool _useNative3d = false;
  /// 底图模式：true = 卫星底图回放（轨迹贴合真实道路，默认）；
  /// false = 旧版纯矢量伪 3D 运镜（深色网格，弱网/偏好时可选）。
  bool _satelliteBase = true;
  int _manualUntilMs = 0;
  double _manualYaw = 0;
  double _manualZoom = 1;
  double _gestureStartX = 0;
  double _gestureBaseYaw = 0;
  double _gestureBaseZoom = 1;
  String _shotReason = '';
  double _samplePos = 0;

  /// 场景几何缓存（只在样本变化时重建）。
  ReplayScene? _scene;
  ReplayScene? _refScene;
  List<ReplaySample>? _sceneSrc;
  List<ReplaySample>? _refSceneSrc;

  /// 相机模式：true = 镜头跟随式全览（默认，锚点跟车 + 整条轨迹入画）；
  /// false = 固定全览（整条轨迹固定入画，不跟车旋转）。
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

  /// 场景几何按需重建；播放 tick 只复用结果。
  void _ensureScene() {
    if (!widget.cinematic) return;
    if (_sceneSrc == null || !identical(_sceneSrc, _display)) {
      _scene = buildReplayScene(_display);
      _sceneSrc = _display;
    }
    final ref = _refDisplay;
    if (ref == null) {
      _refScene = null;
      _refSceneSrc = null;
    } else if (_refSceneSrc == null || !identical(_refSceneSrc, ref)) {
      _refScene = buildReplayScene(ref);
      _refSceneSrc = ref;
    }
  }

  /// 已播毫秒 → 显示样本的小数下标（两个实测点间只做显示插值，
  /// 速度/G/时间读数仍取原始实测点，不生成新数据）。
  double _samplePositionFor(int elapsedMs) {
    if (_display.length < 2) return 0;
    final targetMs = widget.points.first.timeMs + elapsedMs;
    final i = replaySampleIndexAt(_display, targetMs);
    final j = math.min(i + 1, _display.length - 1);
    final span = _display[j].timeMs - _display[i].timeMs;
    final t = span <= 0
        ? 0.0
        : ((targetMs - _display[i].timeMs) / span).clamp(0.0, 1.0);
    return i + t;
  }

  /// 每帧更新运镜：自动模式下按曲率/速度切镜头，手动模式下保持用户视角。
  void _updateCamera({required int nowMs, required bool force}) {
    if (!widget.cinematic || _display.length < 2) return;
    _ensureScene();
    _samplePos = _samplePositionFor(_elapsedMs);
    final idx = _samplePos.round().clamp(0, _display.length - 1);
    final heading = _sampleHeadingAt(_display, idx);
    final speed = _display[idx].speedKmh;
    if (_autoDirecting && nowMs >= _manualUntilMs) {
      final decision = chooseReplayShot(
        speedKmh: speed,
        curvatureDegPerM: replayCurvatureDegPerM(_display, idx),
        progress: replayProgressMs(_elapsedMs, _totalMs),
        atStart: true,
        atFinish: true,
      );
      _cameraMode = decision.mode;
      _shotReason = decision.reason;
    } else {
      // 用户手势/手动选镜头期间保持所选机位，自动导演不抢回去。
      _shotReason = '手动视角';
    }
    final target = replayFrameForMode(
      _cameraMode,
      yawRad: heading + _manualYaw,
      speedKmh: speed,
    );
    final adjusted = target.copyWith(zoom: target.zoom * _manualZoom);
    if (force) {
      _cameraRig.reset(adjusted);
    } else {
      _cameraRig.update(adjusted, nowMs: nowMs);
    }
  }

  void _onFrame(Duration elapsed) {
    if (!mounted || !_playing) return;
    final dtUs = elapsed.inMicroseconds - _lastTickUs;
    _lastTickUs = elapsed.inMicroseconds;
    if (dtUs <= 0) return;
    final next = _elapsedMs + (dtUs / 1000 * _speed.factor).round();
    if (next >= _totalMs) {
      setState(() {
        _elapsedMs = _totalMs;
        _playing = false;
      });
      _emitPosition();
      _stopTimer();
      return;
    }
    setState(() => _elapsedMs = next);
    _updateCamera(nowMs: elapsed.inMilliseconds, force: false);
    _emitPosition();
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

  /// 相机航向平滑：最短角差低通（0.18）+ 单帧最大转角限幅。
  /// 低通让 GPS 抖动不传导到镜头；限幅（≈10°/帧）让拖动滑块跨越大弯时
  /// 镜头逐帧转过去而不是瞬间跳转，过弯观感连续。首次直接取目标角。
  double _smoothHeading(double target) {
    if (!_headingInit) {
      _headingInit = true;
      _lastHeadingRad = target;
      return target;
    }
    final heading = replaySmoothHeading(_lastHeadingRad, target);
    _lastHeadingRad = heading;
    return heading;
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
    _updateCamera(
      nowMs: DateTime.now().millisecondsSinceEpoch,
      force: true,
    );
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
      _headingInit = false; // 新赛道重新初始化相机朝向，不沿用旧角度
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
    _ticker?.stop();
    _ticker = null;
    _timer?.cancel();
    _timer = null;
    _lastTickUs = 0;
  }

  void _startTimer() {
    _stopTimer();
    _updateCamera(
      nowMs: DateTime.now().millisecondsSinceEpoch,
      force: true,
    );
    _lastTickUs = 0;
    _ticker = createTicker(_onFrame)..start();
  }

  void _togglePlay() {
    if (_totalMs <= 0) return;
    if (_playing) {
      setState(() => _playing = false);
      _stopTimer();
      return;
    }
    setState(() {
      if (_elapsedMs >= _totalMs) {
        _elapsedMs = 0;
        _headingInit = false; // 从头重播，相机朝向重新对齐起点
      }
      _playing = true;
    });
    _updateCamera(
      nowMs: DateTime.now().millisecondsSinceEpoch,
      force: true,
    );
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
    final rawG = current?.combinedG;
    final g = (rawG != null && rawG.isFinite) ? rawG : null;
    final hasRef = (widget.referencePoints?.length ?? 0) >= 2;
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
                      // 交互式运镜回放：60fps + 规则导演 + 三维车模 +
                      // 可点小地图。cinematic=false 时保留旧版画笔。
                      if (_follow && widget.cinematic) {
                        _ensureDisplaySamples();
                        _ensureScene();
                        if (_display.length >= 2 && _scene != null) {
                          _updateCamera(
                            nowMs: DateTime.now().millisecondsSinceEpoch,
                            force: false,
                          );
                          final styleKey =
                              widget.vehicleStyleKey ??
                              VehicleMarkerSelection().keyFor(
                                widget.vehicleMode,
                              );
                          // 卫星底图回放：GPS 轨迹压在真实卫星影像上，车模贴
                          // 真实轨迹点（修复横躺/比例错误），高程剖面融入画面。
                          // 复用本控件的播放引擎/进度条/倍速，只换画面渲染。
                          if (_satelliteBase) {
                            final styleKeySat =
                                widget.vehicleStyleKey ??
                                VehicleMarkerSelection().keyFor(
                                  widget.vehicleMode,
                                );
                            return SatelliteReplayView(
                              key: const ValueKey('replay-3d-satellite'),
                              points: widget.points,
                              referencePoints: widget.referencePoints,
                              height: widget.height,
                              elapsedMs: _elapsedMs,
                              totalMs: _totalMs,
                              vehicleMode: widget.vehicleMode,
                              vehicleStyleKey: styleKeySat,
                              showElevation: true,
                              onSeekMs: (ms) {
                                setState(() => _elapsedMs =
                                    ms.clamp(0, _totalMs));
                                _emitPosition();
                              },
                            );
                          }
                          return GestureDetector(
                            key: const ValueKey('replay-3d-cinematic'),
                            behavior: HitTestBehavior.opaque,
                            onScaleStart: (d) {
                              _gestureStartX = d.focalPoint.dx;
                              _gestureBaseYaw = _manualYaw;
                              _gestureBaseZoom = _manualZoom;
                            },
                            onScaleUpdate: (d) {
                              if (!mounted) return;
                              final now =
                                  DateTime.now().millisecondsSinceEpoch;
                              _autoDirecting = false;
                              _manualUntilMs = now + 5000;
                              if (d.pointerCount >= 2) {
                                _manualZoom =
                                    (_gestureBaseZoom * d.scale).clamp(
                                      0.65,
                                      3.0,
                                    );
                              } else {
                                _manualYaw =
                                    _gestureBaseYaw +
                                    (d.focalPoint.dx - _gestureStartX) /
                                        size.width *
                                        2.4;
                              }
                              setState(() => _updateCamera(
                                nowMs: now,
                                force: false,
                              ));
                            },
                            onDoubleTap: () {
                              _manualYaw = 0;
                              _manualZoom = 1;
                              _autoDirecting = true;
                              _manualUntilMs = 0;
                              setState(() => _updateCamera(
                                nowMs: DateTime.now().millisecondsSinceEpoch,
                                force: true,
                              ));
                            },
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (_useNative3d && nativeReplay3dAvailable)
                                  Positioned.fill(
                                    child: NativeReplay3dView(
                                      samples: _display,
                                      scene: _scene!,
                                      samplePos: _samplePos,
                                      camera: _cameraRig.current,
                                    ),
                                  )
                                else
                                  CustomPaint(
                                    painter: ReplayCinematicPainter(
                                      samples: _display,
                                      referenceSamples: _refDisplay,
                                      scene: _scene!,
                                      refScene: _refScene,
                                      samplePos: _samplePos,
                                      camera: _cameraRig.current,
                                      vehicleMode: widget.vehicleMode,
                                      vehicleStyleKey: styleKey,
                                      autoDirecting: _autoDirecting,
                                      shotReason: _shotReason,
                                    ),
                                  ),
                                Positioned(
                                  right: 8,
                                  bottom: 8,
                                  child: ReplayMiniMap(
                                    scene: _scene!,
                                    samples: _display,
                                    samplePos: _samplePos,
                                    onSeekMs: (ms) {
                                      setState(() => _elapsedMs =
                                          ms.clamp(0, _totalMs));
                                      _updateCamera(
                                        nowMs: DateTime.now()
                                            .millisecondsSinceEpoch,
                                        force: true,
                                      );
                                      _emitPosition();
                                    },
                                  ),
                                ),
                              ],
                            ),
                          );
                        }
                      }
                      if (_follow) {
                        _ensureDisplaySamples();
                        if (_display.length >= 2) {
                          final targetMs =
                              widget.points.first.timeMs + _elapsedMs;
                          final sIdx = replaySampleIndexAt(_display, targetMs);
                          final targetHeading = _sampleHeadingAt(
                            _display,
                            sIdx,
                          );
                          final heading = _smoothHeading(targetHeading);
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
                      // v1.8.6：3D 回放整体去卫星化——俯瞰也改深色网格底
                      // + 自绘赛道轮廓/走线，不再拉卫星瓦片（弱网秒开、
                      // 无瓦片错位、与 3D 跟随视角观感一致）。
                      return ColoredBox(
                        color: const Color(0xFF0A0A0A),
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _ReplayGridPainter(),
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
                // 右上：视角说明。轮廓小地图已移除，徽标回到右上角。
                Positioned(
                  right: 8,
                  top: 8,
                  child: _ReplayBadge(
                    text: widget.cinematic && _follow
                        ? '${_cameraMode.label} · ${_autoDirecting ? "自动" : "手动"}'
                        : (_follow ? '镜头跟随全览' : '固定全览'),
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
                        _updateCamera(
                          nowMs: DateTime.now().millisecondsSinceEpoch,
                          force: false,
                        );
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
              label: Text(_follow ? '镜头跟随全览' : '固定全览'),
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
        if (widget.cinematic && _follow) ...[
          const SizedBox(height: 2),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final m in ReplayCameraMode.values)
                ChoiceChip(
                  key: ValueKey('replay-3d-camera-${m.name}'),
                  label: Text(m.label),
                  selected: !_autoDirecting && _cameraMode == m,
                  onSelected: (_) {
                    _autoDirecting = false;
                    _manualUntilMs =
                        DateTime.now().millisecondsSinceEpoch + 5000;
                    _cameraMode = m;
                    setState(() => _updateCamera(
                      nowMs: DateTime.now().millisecondsSinceEpoch,
                      force: true,
                    ));
                  },
                  visualDensity: VisualDensity.compact,
                ),
              ChoiceChip(
                key: const ValueKey('replay-3d-auto-director'),
                label: const Text('自动运镜'),
                selected: _autoDirecting,
                onSelected: (_) => setState(() {
                  _autoDirecting = !_autoDirecting;
                  _manualUntilMs = 0;
                  _manualYaw = 0;
                  _manualZoom = 1;
                  _updateCamera(
                    nowMs: DateTime.now().millisecondsSinceEpoch,
                    force: true,
                  );
                }),
                visualDensity: VisualDensity.compact,
              ),
              ChoiceChip(
                key: const ValueKey('replay-3d-base-toggle'),
                label: Text(_satelliteBase ? '卫星底图' : '矢量运镜'),
                selected: _satelliteBase,
                onSelected: (_) =>
                    setState(() => _satelliteBase = !_satelliteBase),
                visualDensity: VisualDensity.compact,
              ),
              if (nativeReplay3dAvailable)
                ChoiceChip(
                  key: const ValueKey('replay-3d-native-toggle'),
                  label: Text(_useNative3d ? 'GPU 真 3D' : '矢量运镜'),
                  selected: _useNative3d,
                  onSelected: (_) =>
                      setState(() => _useNative3d = !_useNative3d),
                  visualDensity: VisualDensity.compact,
                ),
              ActionChip(
                key: const ValueKey('replay-3d-fullscreen'),
                label: const Text('全屏沉浸'),
                avatar: const Icon(Icons.fullscreen, size: 14),
                onPressed: () => showReplay3dFullscreen(
                  context: context,
                  points: widget.points,
                  referencePoints: widget.referencePoints,
                  currentLapNumber: widget.currentLapNumber,
                  referenceLapNumber: widget.referenceLapNumber,
                  currentLapMs: widget.currentLapMs,
                  referenceLapMs: widget.referenceLapMs,
                  vehicleMode: widget.vehicleMode,
                  vehicleStyleKey: widget.vehicleStyleKey,
                ),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// 全屏沉浸回放入口（分析页小窗点「全屏沉浸」进入）。
Future<void> showReplay3dFullscreen({
  required BuildContext context,
  required List<TrackPoint> points,
  List<TrackPoint>? referencePoints,
  int? currentLapNumber,
  int? referenceLapNumber,
  int? currentLapMs,
  int? referenceLapMs,
  TripMode vehicleMode = TripMode.car,
  String? vehicleStyleKey,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => Scaffold(
        backgroundColor: const Color(0xFF0E1116),
        appBar: AppBar(
          title: const Text('沉浸式赛道回放'),
          backgroundColor: const Color(0xFF0E1116),
        ),
        body: SingleChildScrollView(
          child: Replay3dView(
            points: points,
            referencePoints: referencePoints,
            currentLapNumber: currentLapNumber,
            referenceLapNumber: referenceLapNumber,
            currentLapMs: currentLapMs,
            referenceLapMs: referenceLapMs,
            height:
                MediaQuery.of(context).size.height - 160,
            vehicleMode: vehicleMode,
            vehicleStyleKey: vehicleStyleKey,
          ),
        ),
      ),
    ),
  );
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

    // 当前位置：与地图页一致的蓝色带光晕箭头（不再是白心红环）。
    if (currentIndex >= 0 && currentIndex < projected.length) {
      final pos = projected[currentIndex];
      var headingDeg = 0.0;
      if (currentIndex > 0) {
        final a = points[currentIndex - 1];
        final b = points[currentIndex];
        final dLat = (b.lat - a.lat) * math.pi / 180;
        final dLon = (b.lon - a.lon) *
            math.cos((a.lat + b.lat) / 2 * math.pi / 180) *
            math.pi /
            180;
        if (dLat.abs() > 1e-10 || dLon.abs() > 1e-10) {
          headingDeg = math.atan2(dLon, dLat) * 180 / math.pi;
        }
      } else if (points[currentIndex].bearing.isFinite) {
        headingDeg = points[currentIndex].bearing;
      }
      final v = recordingMapArrowVertices(pos, headingDeg);
      final rad = headingDeg * math.pi / 180;
      final fwd = Offset(math.sin(rad), -math.cos(rad));
      final notch = pos - fwd * 4;
      const haloR = 14.0;
      canvas.drawCircle(
        pos,
        haloR,
        Paint()
          ..shader = const RadialGradient(
            colors: [Color(0x590A84FF), Color(0x000A84FF)],
          ).createShader(Rect.fromCircle(center: pos, radius: haloR)),
      );
      final path = Path()
        ..moveTo(v.tip.dx, v.tip.dy)
        ..lineTo(v.baseRight.dx, v.baseRight.dy)
        ..lineTo(notch.dx, notch.dy)
        ..lineTo(v.baseLeft.dx, v.baseLeft.dy)
        ..close();
      canvas.drawPath(path, Paint()..color = const Color(0xFF0A84FF));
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

/// 镜头跟随式全览绘制（TEST83 起）。
///
/// 与旧贴地第三人称不同：相机锚点恒为当前位置，按车头朝向旋转场景，
/// 缩放按整条轨迹入画计算。既能跟随，也能看到完整走线；不再用贴地
/// 地形走廊，避免急弯路面扭曲、弯角路宽消失。
///
/// 当前位置用地图页同款蓝色带光晕箭头，不再画车辆模型。入参仍是
/// replay_geometry 去噪 + Catmull-Rom 等距重采样样本，只画实测数据。
class _ChasePainter extends CustomPainter {
  final List<ReplaySample> samples;
  final List<ReplaySample>? referenceSamples;
  final int currentSample;
  final double headingRad;
  final double speedKmh;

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

    // 镜头跟随式全览：相机锚点始终是当前位置，并按车头朝向旋转场景；
    // 缩放按“整条轨迹入画”计算。这样既能跟随，又不会贴地透视把路面
    // 拉成扭曲的带状，也不会在弯角把路宽挤没。
    const pitchDeg = 42.0;
    final headingDeg = headingRad * 180 / math.pi;

    (double, double) frOf(ReplaySample s) => forwardRightMeters(
          centerLat: origin.lat,
          centerLon: origin.lon,
          headingDeg: headingDeg,
          headingUp: true,
          lat: s.lat,
          lon: s.lon,
        );
    final f = List<double>.generate(n, (i) => frOf(samples[i]).$1);
    final r = List<double>.generate(n, (i) => frOf(samples[i]).$2);

    // 以 1 px/m 先投影全部点求包围盒，再等比缩放到画布内，
    // 保证跟随过程中全程走线始终可见。
    var minX = double.infinity;
    var maxX = double.negativeInfinity;
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    for (var i = 0; i < n; i++) {
      final p = perspectiveProject(
        size: size,
        forward: f[i],
        right: r[i],
        pxPerM: 1,
        is3d: true,
        pitchDeg: pitchDeg,
      );
      if (p.dx < minX) minX = p.dx;
      if (p.dx > maxX) maxX = p.dx;
      if (p.dy < minY) minY = p.dy;
      if (p.dy > maxY) maxY = p.dy;
    }
    final spanX = math.max(maxX - minX, 1.0);
    final spanY = math.max(maxY - minY, 1.0);
    final pxPerM = math
        .min(size.width * 0.86 / spanX, size.height * 0.62 / spanY)
        .clamp(0.02, 200.0);

    Offset proj(double fwd, double right, double ele) => perspectiveProject(
          size: size,
          forward: fwd,
          right: right,
          pxPerM: pxPerM,
          is3d: true,
          pitchDeg: pitchDeg,
        );

    final horizonY = size.height * perspectiveHorizonFractionForPitch(pitchDeg);
    _paintSky(canvas, size, horizonY);
    final grid = Paint()
      ..color = Colors.white.withValues(alpha: 0.06)
      ..strokeWidth = 1;
    for (double x = 0; x < size.width; x += 40) {
      canvas.drawLine(Offset(x, horizonY), Offset(x, size.height), grid);
    }
    for (double y = horizonY; y < size.height; y += 40) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    // 画家算法：按段中心的前向距离从远到近画，遮挡关系稳定。
    double depthAt(int i) => i <= 0 ? f[0] : (f[i] + f[i - 1]) / 2;
    final order = List<int>.generate(n - 1, (k) => k + 1)
      ..sort((a, b) => depthAt(b).compareTo(depthAt(a)));

    // 参考圈幽灵带（青色，先画在本圈下面）。
    final ref = referenceSamples;
    if (ref != null && ref.length >= 2) {
      final refF = <double>[];
      final refR = <double>[];
      for (final s in ref) {
        final fr = frOf(s);
        refF.add(fr.$1);
        refR.add(fr.$2);
      }
      double refDepth(int i) =>
          i <= 0 ? refF[0] : (refF[i] + refF[i - 1]) / 2;
      final refOrder = List<int>.generate(ref.length - 1, (k) => k + 1)
        ..sort((a, b) => refDepth(b).compareTo(refDepth(a)));
      _paintRibbon(
        canvas,
        ref,
        refF,
        refR,
        proj,
        drawOrder: refOrder,
        halfWidthM: 3.0,
        colorAt: (_) => const Color(0xFF22D3EE).withValues(alpha: 0.55),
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
      drawOrder: order,
      halfWidthM: 7.5,
      baseColor: const Color(0xFF2B2E33).withValues(alpha: 0.94),
      coloredHalfWidthM: 3.0,
      colorAt: (i) {
        final v = samples[i].speedKmh;
        return speedToRainbowColor(v.isFinite ? v : minK, minK, maxK);
      },
    );

    _paintRoadMarkings(canvas, samples, f, r, proj, drawOrder: order);
    _paintChaseCornerLabels(canvas, size, samples, f, r, proj, order);
    // 车模已移除：改用地图页同款蓝色带光晕箭头，常驻屏幕锚点。
    _paintReplayArrow(canvas, size, pitchDeg);
  }

  /// 复用地图页的蓝色带光晕箭头。场景已按车头朝向旋转，箭头恒朝屏幕上方。
  void _paintReplayArrow(Canvas canvas, Size size, double pitchDeg) {
    final center = Offset(
      size.width / 2,
      size.height * perspectiveVehicleFractionForPitch(pitchDeg),
    );
    const headingDeg = 0.0;
    final v = recordingMapArrowVertices(center, headingDeg);
    final rad = headingDeg * math.pi / 180;
    final fwd = Offset(math.sin(rad), -math.cos(rad));
    final notch = center - fwd * 4;
    const haloR = 16.0;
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

  /// 段的单位法线（在 (f,r) 平面里垂直于路径走向）。
  ///
  /// 路面宽度必须沿法线外扩，不能沿全局 r 轴 ±hw——急弯处段走向本身
  /// 趋近 r 轴，沿 r 外扩会把宽度加到行进方向上，路带折叠、弯角宽度
  /// 消失。法线取 (-dr, df)/len，宽度恒垂直于路段。
  (double nf, double nr) _segmentNormal(
    int i,
    List<double> f,
    List<double> r,
  ) {
    final df = f[i] - f[i - 1];
    final dr = r[i] - r[i - 1];
    final len = math.sqrt(df * df + dr * dr);
    if (len < 1e-6) return (0.0, 1.0); // 零长段退化为横向。
    return (-dr / len, df / len);
  }

  /// 带宽度路带：[drawOrder] 由调用方给出（沿路径远→近），本函数不再
  /// 按 f 排序——那是急弯断裂/堆积的根因。每段四边形的相邻边共用投影，
  /// 近裁剪由 proj 保证，不再出现整段消失。
  void _paintRibbon(
    Canvas canvas,
    List<ReplaySample> src,
    List<double> f,
    List<double> r,
    Offset Function(double, double, double) proj, {
    required List<int> drawOrder,
    required double halfWidthM,
    required Color Function(int) colorAt,
    Color? baseColor,
    double coloredHalfWidthM = 0,
  }) {
    final n = src.length;
    if (n < 2) return;
    for (final i in drawOrder) {
      if (i <= 0 || i >= n) continue;
      // 本段法线：宽度沿法线外扩，弯道才不会折叠、丢宽度。
      final (nf, nr) = _segmentNormal(i, f, r);
      void quad(double hw, Color color) {
        final p1 = proj(
          f[i - 1] - nf * hw,
          r[i - 1] - nr * hw,
          src[i - 1].eleM,
        );
        final p2 = proj(
          f[i - 1] + nf * hw,
          r[i - 1] + nr * hw,
          src[i - 1].eleM,
        );
        final p3 = proj(f[i] + nf * hw, r[i] + nr * hw, src[i].eleM);
        final p4 = proj(f[i] - nf * hw, r[i] - nr * hw, src[i].eleM);
        final path = Path()
          ..moveTo(p1.dx, p1.dy)
          ..lineTo(p2.dx, p2.dy)
          ..lineTo(p3.dx, p3.dy)
          ..lineTo(p4.dx, p4.dy)
          ..close();
        // 描边同色，填补相邻四边形间的抗锯齿缝隙，路带连续不断裂。
        canvas.drawPath(
          path,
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

  /// 路面标线：两侧连续白边线 + 中心虚线。只画实测路段，
  /// 与地貌/走线同一投影，不做装饰性假路。
  void _paintRoadMarkings(
    Canvas canvas,
    List<ReplaySample> src,
    List<double> f,
    List<double> r,
    Offset Function(double, double, double) proj, {
    required List<int> drawOrder,
  }) {
    final edge = Paint()
      ..color = const Color(0xBFE8EAED)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    final center = Paint()
      ..color = const Color(0x8AFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    for (final i in drawOrder) {
      if (i <= 0 || i >= src.length) continue;
      // 路缘宽度沿本段法线外扩（与路带同口径），弯道边线才不扭曲。
      final (nf, nr) = _segmentNormal(i, f, r);
      for (final side in const <double>[-6.8, 6.8]) {
        final a = proj(
          f[i - 1] + nf * side,
          r[i - 1] + nr * side,
          src[i - 1].eleM,
        );
        final b = proj(f[i] + nf * side, r[i] + nr * side, src[i].eleM);
        canvas.drawLine(a, b, edge);
      }
      // 中心虚线：每 3 段画 2 段，避免高频小线段拖慢绘制。
      if (i % 3 < 2) {
        final a = proj(f[i - 1], r[i - 1], src[i - 1].eleM);
        final b = proj(f[i], r[i], src[i].eleM);
        canvas.drawLine(a, b, center);
      }
    }
  }

  /// 3D 跟随视角的弯道三段速度标注：入弯红 / 弯心黄 / 出弯绿。
  ///
  /// 弯道识别用显示样本的经纬度航向变化（ReplaySample 无 bearing 字段），
  /// 窗口 3 平滑、累计转角 ≥ 12° 视为弯。只标当前车头前方 [drawOrder]
  /// 可见的弯段，标签画在轨迹点旁的投影位置，带深色胶囊底保证可读。
  /// 速度取实测 speedKmh，无效不画，不编数。
  void _paintChaseCornerLabels(
    Canvas canvas,
    Size size,
    List<ReplaySample> src,
    List<double> f,
    List<double> r,
    Offset Function(double, double, double) proj,
    List<int> drawOrder,
  ) {
    final n = src.length;
    if (n < 5) return;
    double bearingAt(int i) {
      if (i <= 0 || i >= n) return double.nan;
      final a = src[i - 1];
      final b = src[i];
      final dLat = (b.lat - a.lat) * math.pi / 180;
      final dLon = (b.lon - a.lon) *
          math.cos((a.lat + b.lat) / 2 * math.pi / 180) *
          math.pi /
          180;
      if (dLat.abs() < 1e-10 && dLon.abs() < 1e-10) return double.nan;
      return math.atan2(dLon, dLat) * 180 / math.pi;
    }

    final turns = List<double>.filled(n, 0.0);
    for (var i = 1; i < n; i++) {
      final prev = bearingAt(i - 1);
      final curr = bearingAt(i);
      if (!prev.isFinite || !curr.isFinite) continue;
      var diff = curr - prev;
      while (diff > 180) diff -= 360;
      while (diff < -180) diff += 360;
      turns[i] = diff;
    }
    final smooth = List<double>.filled(n, 0.0);
    for (var i = 1; i < n - 1; i++) {
      smooth[i] = (turns[i - 1] + turns[i] + turns[i + 1]) / 3;
    }
    final visible = drawOrder.toSet();
    var i = 1;
    while (i < n) {
      if (smooth[i].abs() < 1.5 || !visible.contains(i)) {
        i++;
        continue;
      }
      final start = i;
      final sign = smooth[i] > 0 ? 1 : -1;
      var cum = 0.0;
      var apex = i;
      var maxRate = 0.0;
      var j = i;
      while (j < n && smooth[j] * sign > 0.3) {
        cum += smooth[j];
        if (smooth[j].abs() > maxRate) {
          maxRate = smooth[j].abs();
          apex = j;
        }
        j++;
      }
      final end = j - 1;
      if (cum.abs() >= 12 && end - start >= 2) {
        _drawChaseCornerMark(
          canvas,
          size,
          proj(f[start], r[start], src[start].eleM),
          src[start].speedKmh,
          const Color(0xFFFF5252),
          '入弯',
        );
        _drawChaseCornerMark(
          canvas,
          size,
          proj(f[apex], r[apex], src[apex].eleM),
          src[apex].speedKmh,
          const Color(0xFFFFD740),
          '弯心',
        );
        _drawChaseCornerMark(
          canvas,
          size,
          proj(f[end], r[end], src[end].eleM),
          src[end].speedKmh,
          const Color(0xFF69F0AE),
          '出弯',
        );
      }
      i = j;
    }
  }

  /// 3D 弯道标签：轨迹点旁画「阶段 + 速度」胶囊，越界不画。
  void _drawChaseCornerMark(
    Canvas canvas,
    Size size,
    Offset pos,
    double kmh,
    Color color,
    String phase,
  ) {
    if (pos.dx < -40 || pos.dx > size.width + 40) return;
    if (pos.dy < 0 || pos.dy > size.height) return;
    final valid = kmh.isFinite && kmh >= 0;
    final text = valid ? '$phase ${kmh.toStringAsFixed(0)}' : phase;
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
    // 标签放在轨迹点上方偏右，避免压住车与路带。
    final left = (pos.dx + 6).clamp(0.0, size.width - tp.width - 8);
    final top = (pos.dy - tp.height - 8).clamp(0.0, size.height - tp.height - 4);
    final bg = Rect.fromLTWH(left - 3, top - 2, tp.width + 6, tp.height + 4);
    canvas.drawRRect(
      RRect.fromRectAndRadius(bg, const Radius.circular(4)),
      Paint()..color = color.withValues(alpha: 0.88),
    );
    tp.paint(canvas, Offset(left, top));
  }

  @override
  bool shouldRepaint(covariant _ChasePainter old) =>
      old.currentSample != currentSample ||
      old.headingRad != headingRad ||
      old.speedKmh != speedKmh ||
      old.samples.length != samples.length ||
      old.referenceSamples?.length != referenceSamples?.length;
}
