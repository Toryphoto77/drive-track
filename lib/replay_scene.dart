/// 3D 回放的场景几何（纯 Dart，无 Flutter / 无渲染）。
///
/// 把显示样本一次性转成以起点为原点的局部米坐标（东 x / 北 y）
/// 和累计里程，供渲染层每帧复用：
/// - 不再每帧对全部点做经纬度 → 米制换算；
/// - 用累计里程裁剪「车前后可见段」，避免长行程每帧画几万个线段；
/// - 小数下标用于两个实测显示样本之间的**显示插值**，读数仍取实测点。
///
/// 所有坐标都来自 `ReplaySample`（由实测 Trip.points 派生），
/// 本模块不生成、不补齐不存在的轨迹。
library;

import 'dart:math' as math;

import 'replay_geometry.dart';

class ReplayScene {
  /// 以首个样本为原点的东向米坐标。
  final List<double> x;

  /// 以首个样本为原点的北向米坐标。
  final List<double> y;

  /// 累计里程（米），与 x/y 等长，首点为 0。
  final List<double> distanceM;

  /// 相对首点的海拔差（米）。全段海拔无效时全 0。
  final List<double> elevationM;

  final double totalLengthM;

  const ReplayScene({
    required this.x,
    required this.y,
    required this.distanceM,
    required this.elevationM,
    required this.totalLengthM,
  });

  int get length => x.length;
}

/// 由显示样本构建局部米坐标场景。
ReplayScene buildReplayScene(List<ReplaySample> samples) {
  if (samples.isEmpty) {
    return const ReplayScene(
      x: [],
      y: [],
      distanceM: [],
      elevationM: [],
      totalLengthM: 0,
    );
  }
  final lat0 = samples.first.lat;
  final lon0 = samples.first.lon;
  final cosLat0 = math.max(1e-6, math.cos(lat0 * math.pi / 180));
  final x = <double>[0];
  final y = <double>[0];
  final dist = <double>[0];
  final ele = <double>[0];
  final ele0 = samples.first.eleM.isFinite ? samples.first.eleM : 0;
  for (var i = 1; i < samples.length; i++) {
    x.add((samples[i].lon - lon0) * 111320.0 * cosLat0);
    y.add((samples[i].lat - lat0) * 110540.0);
    dist.add(
      dist.last +
          math.sqrt(
            math.pow(x[i] - x[i - 1], 2) + math.pow(y[i] - y[i - 1], 2),
          ),
    );
    ele.add(samples[i].eleM.isFinite ? samples[i].eleM - ele0 : 0);
  }
  return ReplayScene(
    x: x,
    y: y,
    distanceM: dist,
    elevationM: ele,
    totalLengthM: dist.last,
  );
}

/// 小数下标处的局部坐标（相邻两个实测显示样本之间线性插值）。
/// 仅用于渲染位置，不产生新的数据点。
({double x, double y, double eleM}) replaySceneLocalAt(
  ReplayScene scene,
  double samplePos,
) {
  if (scene.isEmpty) return (x: 0, y: 0, eleM: 0);
  final p = samplePos.clamp(0.0, (scene.length - 1).toDouble());
  final i = p.floor();
  final j = math.min(i + 1, scene.length - 1);
  final t = p - i;
  return (
    x: scene.x[i] + (scene.x[j] - scene.x[i]) * t,
    y: scene.y[i] + (scene.y[j] - scene.y[i]) * t,
    eleM: scene.elevationM[i] + (scene.elevationM[j] - scene.elevationM[i]) * t,
  );
}

extension on ReplayScene {
  bool get isEmpty => length == 0;
}

/// 把局部米坐标按相机航向转成（前向，右向）米制坐标。
/// [yawRad] 与 `forwardRightMeters(headingUp: true)` 同口径。
(double, double) replaySceneForwardRight(
  ReplayScene scene,
  double samplePos,
  double index,
  double yawRad,
) {
  if (scene.isEmpty) return (0, 0);
  final o = replaySceneLocalAt(scene, samplePos);
  final i = index.clamp(0, scene.length - 1).round();
  final dx = scene.x[i] - o.x;
  final dy = scene.y[i] - o.y;
  final s = math.sin(yawRad);
  final c = math.cos(yawRad);
  return (dx * s + dy * c, dx * c - dy * s);
}

/// 车前后可见段的下标区间：[behindM] 米后到 [aheadM] 米前。
/// 返回闭区间 [start, end]，保证至少 1 段；全览时传 0/∞ 画全程。
({int start, int end}) replayVisibleRange(
  ReplayScene scene,
  double samplePos, {
  double behindM = 140,
  double aheadM = 900,
}) {
  if (scene.length < 2) return (start: 0, end: 0);
  final center = replaySceneLocalAt(scene, samplePos);
  var start = 0;
  var end = scene.length - 1;
  for (var i = 0; i < scene.length; i++) {
    final d = math.sqrt(
      math.pow(scene.x[i] - center.x, 2) +
          math.pow(scene.y[i] - center.y, 2),
    );
    if (d <= behindM) start = i;
    if (d <= aheadM) end = i;
  }
  if (end <= start) end = math.min(scene.length - 1, start + 1);
  return (start: start, end: end);
}

/// 小地图上一点（局部米坐标）对应的最近显示样本下标。
/// 用于「点画中画全览直接 seek」。
int replayNearestSampleIndex(ReplayScene scene, double x, double y) {
  if (scene.isEmpty) return 0;
  var best = 0;
  var bestD2 = double.infinity;
  for (var i = 0; i < scene.length; i++) {
    final dx = scene.x[i] - x;
    final dy = scene.y[i] - y;
    final d2 = dx * dx + dy * dy;
    if (d2 < bestD2) {
      bestD2 = d2;
      best = i;
    }
  }
  return best;
}

/// 显示样本下标 → 行程时间轴毫秒（与 Replay3dView 的 elapsedMs 同口径）。
int replaySampleElapsedMs(List<ReplaySample> samples, double samplePos) {
  if (samples.isEmpty) return 0;
  final p = samplePos.clamp(0.0, (samples.length - 1).toDouble());
  final i = p.floor();
  final j = math.min(i + 1, samples.length - 1);
  final t = p - i;
  final ms = samples[i].timeMs + (samples[j].timeMs - samples[i].timeMs) * t;
  return (ms - samples.first.timeMs).round();
}
