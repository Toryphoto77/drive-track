/// 3D 回放的规则式「运镜导演」（纯 Dart，无 Flutter / 无网络 / 无依赖）。
///
/// 目标：让回放看起来像有摄像师在跟拍，而不是一个固定俯视图。
/// 全部决策只用已有的实测数据（速度、航向变化率、回放进度），
/// 不使用神经网络、不识别人/车/地标、不新增任何同步锚点。
///
/// 镜头切换带最短角差低通 + 单帧限幅 + 缓动，拖动进度条跨越整条赛道
/// 时镜头也是逐帧转过去，不会瞬间甩镜。自动运镜可被用户手势打断，
/// 双击画面后 5 秒内回到自动导演。
library;

import 'dart:math' as math;

import 'replay_geometry.dart';

/// 镜头语言。含义固定，UI 上用中文标签展示。
enum ReplayCameraMode {
  /// 低机位追车：看车尾、路面和前方走线，速度感最强。
  chase,

  /// 航拍：抬高俯角、拉远，过弯前后看整段弯道形状。
  drone,

  /// 侧机位：弯心附近从侧后方看车身姿态，强调压弯与走线。
  side,

  /// 建立镜头：整条赛道入画，用于起终点与手动全览。
  overview,
}

extension ReplayCameraModeLabel on ReplayCameraMode {
  String get label => switch (this) {
    ReplayCameraMode.chase => '追车',
    ReplayCameraMode.drone => '航拍',
    ReplayCameraMode.side => '侧机位',
    ReplayCameraMode.overview => '全览',
  };
}

/// 一帧相机参数。[yawRad] 为镜头朝向（场景按它旋转，车头恒朝上），
/// [pitchDeg] 为俯仰角（越大越贴地），[zoom] 为相对「全览入画」的放大倍率，
/// [lookAheadM] 为视点相对车辆的前探距离。
class ReplayCameraFrame {
  final double yawRad;
  final double pitchDeg;
  final double zoom;
  final double lookAheadM;
  final ReplayCameraMode mode;

  const ReplayCameraFrame({
    required this.yawRad,
    required this.pitchDeg,
    required this.zoom,
    required this.lookAheadM,
    required this.mode,
  });

  ReplayCameraFrame copyWith({
    double? yawRad,
    double? pitchDeg,
    double? zoom,
    double? lookAheadM,
    ReplayCameraMode? mode,
  }) => ReplayCameraFrame(
    yawRad: yawRad ?? this.yawRad,
    pitchDeg: pitchDeg ?? this.pitchDeg,
    zoom: zoom ?? this.zoom,
    lookAheadM: lookAheadM ?? this.lookAheadM,
    mode: mode ?? this.mode,
  );
}

/// 一次镜头决策及原因（原因只用于 UI 说明，不参与渲染）。
class ReplayShotDecision {
  final ReplayCameraMode mode;
  final String reason;

  const ReplayShotDecision(this.mode, this.reason);
}

/// 显示样本在 [index] 附近的弯曲率（度/米）。
///
/// 取后方约 12m 到前方约 20m 的航向差，除以两点距离；低速/静止时
/// 位置差分退化，返回 0（直行），避免镜头因 GPS 抖动乱切。
double replayCurvatureDegPerM(List<ReplaySample> samples, int index) {
  if (samples.length < 3) return 0;
  final i = index.clamp(0, samples.length - 1);
  final origin = samples[i];
  var back = i;
  var ahead = i;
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
  final dist = replayDistanceM(a.lat, a.lon, b.lat, b.lon);
  if (dist < 3) return 0;
  double heading(ReplaySample s) {
    var k = 0;
    while (k < samples.length - 2) {
      final n = k + 1;
      final dLat = (samples[n].lat - s.lat) * math.pi / 180;
      final dLon =
          (samples[n].lon - s.lon) *
          math.cos((s.lat + samples[n].lat) / 2 * math.pi / 180) *
          math.pi /
          180;
      if (dLat.abs() > 1e-10 || dLon.abs() > 1e-10) {
        return math.atan2(dLon, dLat);
      }
      k++;
    }
    return double.nan;
  }

  final h0 = heading(a);
  final h1 = heading(b);
  if (!h0.isFinite || !h1.isFinite) return 0;
  return (replayAngleDelta(h0, h1).abs() * 180 / math.pi) / dist;
}

/// 规则导演：只用速度、曲率、进度和起终点决定镜头。
///
/// 阈值来自常见赛道复盘习惯，不是对任何竞品协议的复刻：
/// - 起跑 / 冲线前后用全览建立镜头；
/// - 明显弯道（>0.28°/m）且速度足够时切侧机位看压弯；
/// - 中等弯道（>0.12°/m）抬高成航拍看弯道形状；
/// - 其余用追车，直道高速时自然把视点往前探。
ReplayShotDecision chooseReplayShot({
  required double speedKmh,
  required double curvatureDegPerM,
  required double progress,
  required bool atStart,
  required bool atFinish,
}) {
  if (atStart && progress < 0.04) {
    return const ReplayShotDecision(ReplayCameraMode.overview, '起跑建立镜头');
  }
  if (atFinish && progress > 0.96) {
    return const ReplayShotDecision(ReplayCameraMode.overview, '冲线全览');
  }
  if (curvatureDegPerM > 0.28 && speedKmh > 35) {
    return const ReplayShotDecision(ReplayCameraMode.side, '弯心侧机位');
  }
  if (curvatureDegPerM > 0.12) {
    return const ReplayShotDecision(ReplayCameraMode.drone, '入弯航拍');
  }
  return ReplayShotDecision(
    ReplayCameraMode.chase,
    speedKmh > 110 ? '高速直道追车' : '常规追车',
  );
}

/// 每种镜头的固定机位参数。追车视点随速度前探，速度越快看得越远。
ReplayCameraFrame replayFrameForMode(
  ReplayCameraMode mode, {
  required double yawRad,
  required double speedKmh,
}) => switch (mode) {
  ReplayCameraMode.chase => ReplayCameraFrame(
    yawRad: yawRad,
    pitchDeg: 46,
    zoom: 2.05,
    lookAheadM: 24 + (speedKmh.clamp(0, 260) / 260) * 46,
    mode: mode,
  ),
  ReplayCameraMode.drone => ReplayCameraFrame(
    yawRad: yawRad,
    pitchDeg: 62,
    zoom: 1.35,
    lookAheadM: 58,
    mode: mode,
  ),
  ReplayCameraMode.side => ReplayCameraFrame(
    yawRad: yawRad + 0.24,
    pitchDeg: 38,
    zoom: 2.35,
    lookAheadM: 12,
    mode: mode,
  ),
  ReplayCameraMode.overview => ReplayCameraFrame(
    yawRad: yawRad,
    pitchDeg: 70,
    zoom: 1.0,
    lookAheadM: 0,
    mode: mode,
  ),
};

/// 缓动：先慢后快再慢，用于镜头切换的俯仰/缩放过渡。
double replayCameraEase(double t) {
  final x = t.clamp(0.0, 1.0);
  return x < 0.5
      ? 4 * x * x * x
      : 1 - math.pow(-2 * x + 2, 3) / 2;
}

/// 镜头状态机。每帧喂入目标帧，内部做 700ms 缓动与单帧限幅。
class ReplayCameraRig {
  ReplayCameraFrame _current;
  ReplayCameraFrame _from;
  int _transitionStartMs = 0;
  ReplayCameraMode? _lastMode;
  static const _transitionMs = 700.0;

  ReplayCameraRig({ReplayCameraFrame? initial})
    : _current = initial ??
          replayFrameForMode(
            ReplayCameraMode.chase,
            yawRad: 0,
            speedKmh: 0,
          ),
      _from = initial ??
          replayFrameForMode(
            ReplayCameraMode.chase,
            yawRad: 0,
            speedKmh: 0,
          );

  ReplayCameraFrame get current => _current;

  /// 重置到某一机位（切换轨迹、从头重播时调用，不做缓动）。
  void reset(ReplayCameraFrame frame) {
    _current = frame;
    _from = frame;
    _lastMode = frame.mode;
    _transitionStartMs = 0;
  }

  /// 目标变了才重新开始一段过渡；同一镜头只更新目标值，
  /// 让航向/速度变化连续跟住，不会每帧重启缓动。
  void update(ReplayCameraFrame target, {required int nowMs}) {
    if (_lastMode != target.mode) {
      _from = _current;
      _lastMode = target.mode;
      _transitionStartMs = nowMs;
    }
    final t = _transitionStartMs <= 0
        ? 1.0
        : ((nowMs - _transitionStartMs) / _transitionMs).clamp(0.0, 1.0);
    final e = replayCameraEase(t);
    // 航向用最短角差，再套一层逐帧限幅（最坏 ±10°/帧）。
    final yawTarget = _from.yawRad + replayAngleDelta(_from.yawRad, target.yawRad) * e;
    final yaw = _current.yawRad +
        (replayAngleDelta(_current.yawRad, yawTarget) * 0.35).clamp(
          -10 * math.pi / 180,
          10 * math.pi / 180,
        );
    _current = ReplayCameraFrame(
      yawRad: yaw,
      pitchDeg: _from.pitchDeg + (target.pitchDeg - _from.pitchDeg) * e,
      zoom: _from.zoom + (target.zoom - _from.zoom) * e,
      lookAheadM:
          _from.lookAheadM + (target.lookAheadM - _from.lookAheadM) * e,
      mode: target.mode,
    );
  }
}
