import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'crash_log.dart';
import 'lean_estimator.dart';
import 'models.dart';
import 'mount_calibration.dart';
import 'native.dart';
import 'road_snap.dart';
import 'tunnel_gap.dart';

// ---------- 四元数（w,x,y,z），用于把设备加速度转到车身坐标 ----------
class Quat {
  final double w, x, y, z;
  const Quat(this.w, this.x, this.y, this.z);
  static Quat fromRotationVector(List<double> v) {
    // rotation vector: x,y,z 为轴*角度，另附 w（部分设备给 4 个分量）
    if (v.length >= 4) return Quat(v[3], v[0], v[1], v[2]);
    final angle = math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    if (angle < 1e-6) return const Quat(1, 0, 0, 0);
    final s = math.sin(angle / 2) / angle;
    return Quat(math.cos(angle / 2), v[0] * s, v[1] * s, v[2] * s);
  }

  Quat get inv {
    final n = w * w + x * x + y * y + z * z;
    return Quat(w / n, -x / n, -y / n, -z / n);
  }

  Quat operator *(Quat o) => Quat(
    w * o.w - x * o.x - y * o.y - z * o.z,
    w * o.x + x * o.w + y * o.z - z * o.y,
    w * o.y - x * o.z + y * o.w + z * o.x,
    w * o.z + x * o.y - y * o.x + z * o.w,
  );

  // 旋转向量 v（世界坐标系 ENU：x 东，y 北，z 上）
  List<double> rotate(List<double> v) {
    final qv = Quat(0, v[0], v[1], v[2]);
    final r = this * qv * inv;
    return [r.x, r.y, r.z];
  }
}

double _clamp(double v, double lo, double hi) =>
    v < lo ? lo : (v > hi ? hi : v);

class GSample {
  final int timeMs;
  final double longG, latG;
  const GSample(this.timeMs, this.longG, this.latG);
}

enum RecState { idle, calibrating, recording, paused }

class Recorder extends ChangeNotifier {
  TripMode mode = TripMode.car;
  RecState state = RecState.idle;
  final List<TrackPoint> points = [];
  final List<GSample> gHistory = []; // 最近 60 秒，供波形图
  int startMs = 0;
  int pausedTotalMs = 0;
  int _pauseStartMs = 0;

  // 标定
  bool calibrated = false;
  bool waitingCalibration = false;
  int? calibratedAtMs; // v0.1.3：标定完成时间，供大方块按钮第二行显示
  // v0.1.3 外接 GPS：为 true 时手机定位流只更新显示，不再落点；
  // 轨迹点改由 onExternalFix 注入（provider='external'）。
  bool externalGpsActive = false;

  // ---- 赛道自动暂停（v1.5.4 攒版，赛道模式专用；街道模式不用）----
  /// main 在赛道模式下置 true、街道置 false（见 _buildRecording）。
  bool trackAutoPauseEnabled = false;

  /// main 在 LapTimer 第一次过起终点线后置 true（见 _drainLapTimer）：
  /// 自动暂停只在计时真正开始后才允许，起跑线前等待不暂停。
  bool trackTimingStarted = false;

  /// 当前暂停是否由赛道自动暂停触发（手动暂停 / 5 分钟自动暂停为 false）。
  bool _autoPaused = false;

  /// 自动暂停前那条标定提示，恢复时还回去（不编“已标定”）。
  String? _noteBeforeAutoPause;
  bool get isAutoPaused => state == RecState.paused && _autoPaused;

  /// 自开始后是否至少动过一次（车速 > 5 km/h）：未动过不自动暂停。
  bool _trackHasMoved = false;
  int? _trackStoppedSinceMs;

  /// 自动暂停门槛：停车低于 2 km/h 满 3 秒暂停，车速回升到 5 km/h
  /// 以上恢复（与 LapTimer 的自动暂停参数同口径，见 _buildLapTimer）。
  static const double _autoPauseStopMs = 2 / 3.6;
  static const double _autoResumeMs = 5 / 3.6;
  static const int _autoPauseDelayMs = 3000;

  /// 赛道自动暂停 / 恢复节拍：onLocation / onExternalFix 每次定位
  /// 后调。只在 [trackAutoPauseEnabled] 且 [trackTimingStarted] 时
  /// 生效；须先动过一次才允许暂停。暂停 = 计时暂停（elapsedMs
  /// 冻结、LapTimer 靠喂点自行暂停扣时），定位 / 传感器数据继续
  /// 落点不断流，恢复靠车速回升自动触发，全程无需手动。
  void trackAutoPauseTick({required double speedMs, required int nowMs}) {
    if (!trackAutoPauseEnabled || !trackTimingStarted) return;
    if (speedMs >= _autoResumeMs) _trackHasMoved = true;
    if (state == RecState.recording) {
      if (!_trackHasMoved) return;
      if (speedMs < _autoPauseStopMs) {
        _trackStoppedSinceMs ??= nowMs;
        if (nowMs - _trackStoppedSinceMs! >= _autoPauseDelayMs) {
          state = RecState.paused;
          _autoPaused = true;
          _pauseStartMs = nowMs;
          _trackStoppedSinceMs = null;
          _noteBeforeAutoPause = calibrationNote;
          calibrationNote = '已自动暂停 · 等待起步';
          notifyListeners();
        }
      } else {
        _trackStoppedSinceMs = null;
      }
    } else if (isAutoPaused) {
      // 自动暂停中：车速回升到恢复门槛以上即自动恢复计时；
      // 低于门槛继续停着，不抖动。
      if (speedMs >= _autoResumeMs) {
        pausedTotalMs += nowMs - _pauseStartMs;
        state = RecState.recording;
        _autoPaused = false;
        _trackStoppedSinceMs = null;
        _lowSpeedSinceMs = null;
        _lastFixMs = nowMs;
        if (_noteBeforeAutoPause != null) {
          calibrationNote = _noteBeforeAutoPause!;
          _noteBeforeAutoPause = null;
        }
        notifyListeners();
      }
    }
  }

  /// 缺口/推算状态：录制页药丸、地图、语音服务读同一份。
  final ValueNotifier<GapStatus> gapStatus = ValueNotifier<GapStatus>(
    GapStatus.ok,
  );

  /// 25Hz 实时定位快照：只在地图车标 / 速度表订阅，不触发整页重建。
  final ValueNotifier<LiveFix?> liveFix = ValueNotifier<LiveFix?>(null);

  /// 轨迹版本号：每落一个点 +1，地图只在版本变化时重建静态轨迹层。
  final ValueNotifier<int> trailRevision = ValueNotifier<int>(0);

  /// 测试注入时钟（默认真实时间）；生产代码不设。
  int Function() nowProvider = () => DateTime.now().millisecondsSinceEpoch;

  /// 路网获取回调（main 侧注入 fetchRoadWaysAround 的隧道优先
  /// 折线；未注入 = 无路网，走弦补段）。返回折线点列或 null。
  Future<List<(double, double)>?> Function(double lat, double lon)?
  gapRoadFetcher;

  // ---- 街道模式 GPS 精度（v1.5.3 攒版）：低速锁方向 + 停车定点 +
  // 跳变过滤 + 贴路。只改实测定位的落点与显示，不碰隧道缺口与 OBD。
  /// 街道模式贴路开关：街道默认开；赛道由 main 在切换面时关
  /// （赛道不在 OSM highway 路网上，贴路无意义）。
  bool roadSnapEnabled = true;

  /// 路网获取回调（main 侧注入 fetchRoadWaysAround 的全部 ways，
  /// 含 OSM width/lanes/oneway 解析出的路面宽度；未注入 = 无路网）。
  /// 只读缓存，不直接碰网络。
  RoadCorridorFetcher? roadWaysFetcher;
  final RoadSnapper _roadSnapper = RoadSnapper();

  /// 低速锁方向：速度低于 5km/h 时 GPS 航向不可信，沿用上个可靠航向。
  double? _lastReliableHeading;

  /// 停车定点：停车时冻结的位置（速度 <0.5m/s 时沿用，不跟漂移走）。
  double? _parkedLat, _parkedLon;

  /// 跳变过滤基准：上一个被接受的定位点。
  double? _lastAcceptedLat, _lastAcceptedLon;
  int _lastAcceptedMs = 0;
  double _lastAcceptedSpeedMs = 0;

  /// 跳变重采纳：同一新位置连续出现 3 次即采纳（真跳变后不永久卡住）。
  int _spikeCount = 0;
  double? _spikeLat, _spikeLon;

  /// OBD 车速（m/s，OBD 服务写入；null = 未接 OBD）。
  /// 接入时实时推算用它做速度模型，否则用保持+衰减模型。
  double? obdSpeedMs;

  /// OBD 实测采样（每秒一条，随行程存；只存实测）。
  final List<Map<String, dynamic>> obdSamples = [];
  int _lastFixMs = 0;

  /// 最近一个定位点的样本时标（毫秒）。外接设备重连补传时用它判断
  /// 补传帧是否已经落后于当前轨迹，避免把旧点追加到时间轴末尾。
  int get lastFixTimeMs => _lastFixMs;
  TrackPoint? _gapStart;
  List<(double, double)>? _gapRoad;
  double _gapDistanceM = 0;

  /// 气压高度读取（main 注入融合层最新气压高度）；缺口期间用
  /// 它锁定推算点高度，避免隧道内高度掉成常数或乱跳。
  double? Function()? baroAltitudeReader; // 返回 null 表示当前没有可信气压高度。
  // 自研硬件气压（hPa）：硬件 IMU 接管期间传感器数据必须来自设备。
  double? Function()? baroPressureReader;
  double? _gapStartBaroAlt;
  Timer? _gapTimer;
  int _lastObdSampleMs = 0;
  String calibrationNote = '未标定：点“标定车头方向”，直线行驶至 18 km/h 以上';
  // v0.1.9 传感器校准页：零偏记录与罗盘提示状态位。注意：零偏只记录，
  // 不参与 onSensor 的 G 值计算（G 值计算仍只用标定车头方向），
  // 本页绝不在设置侧发明第二套 G 值计算。
  double? zeroBiasAx, zeroBiasAy, zeroBiasAz;
  int? zeroBiasAtMs;
  bool compassHintDone = false;

  /// 设备安装标定（方向 + 补偿角）。未确认时为零补偿，车头方向
  /// 仍按标定姿态计算，不凭空猜测。
  MountCalibration mountCalibration = const MountCalibration();

  /// 设置安装标定并立即作用于后续姿态解算。
  void setMountCalibration(MountCalibration calibration) {
    mountCalibration = calibration;
    notifyListeners();
  }

  /// 记录水平静置校零均值（仅存储与展示，不改 G 值计算）。
  void recordZeroBias(double ax, double ay, double az) {
    zeroBiasAx = ax;
    zeroBiasAy = ay;
    zeroBiasAz = az;
    zeroBiasAtMs = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
  }

  /// 罗盘 8 字提示完成：仅状态位，不代表任何罗盘精度结果。
  void markCompassHintDone() {
    compassHintDone = true;
    notifyListeners();
  }

  Quat? _q0;
  List<double> _forward0 = [0, 1, 0];
  List<double> _right0 = [1, 0, 0];

  // 实时
  double curLongG = 0, curLatG = 0, curVertG = 0;
  // 原始陀螺仪（rad/s，机体系，原生透传；只存诊断与后续融合精修，
  // 不参与 lg/tg 计算——姿态仍走 rotation vector）。
  double curGyroX = 0, curGyroY = 0, curGyroZ = 0;
  double smoothLong = 0, smoothLat = 0;
  double peakHoldLong = 0, peakHoldLat = 0;
  int _peakHoldMs = 0;
  double tripPeakLong = 0, tripPeakLat = 0;
  // 本趟四向峰值（G 表盘四边读数）：加速 / 刹车 / 右 / 左，均为非负值。
  double tripMaxAccelG = 0, tripMaxBrakeG = 0;
  double tripMaxRightG = 0, tripMaxLeftG = 0;
  double pitchDeg = 0, rollDeg = 0; // 相对标定姿态：俯仰 / 横滚（摩托=压弯角）
  // v1.5.3 压弯倾角融合估计器（原始加速度计 + 陀螺仪，互补滤波）：
  // 标定完成时建立，喂 onSensor 的 rax/ray/raz + gx/gy/gz；
  // 仅驱动实时倾角显示，不改已录 TrackPoint.roll（仍走 rotation vector）。
  LeanEstimator? _leanEstimator;
  int? _lastSensorMs;

  /// 压弯倾角（融合估计器，度；>0 右倾，<0 左倾；未标定为 0）。
  double get leanDeg {
    if (hardwareSensorsActive) {
      // 硬件接管：压弯角由硬件横向 G 直接换算，符号与既有约定一致（右倾为正）。
      return math.asin(_clamp(_hardwareLatG, -1, 1)) * 180 / math.pi;
    }
    return _leanEstimator?.leanDeg ?? 0;
  }

  /// 压弯倾角可信度（未标定为 unreliable）。
  LeanQuality get leanQuality => hardwareSensorsActive
      ? LeanQuality.good
      : (_leanEstimator?.quality ?? LeanQuality.unreliable);

  /// 是否已有倾角估计（已标定且估计器就绪）。
  bool get leanAvailable => hardwareSensorsActive || _leanEstimator != null;
  double curSpeed = 0, curHeading = 0;
  double curLat = 0, curLon = 0, curHAcc = 999;
  double? powerW;
  bool powerEstimated = false;
  double? cadenceRpm;
  int? heartRate;
  String sensorStatus = 'none';
  String? bleBatteryNote;

  // 1 秒聚合桶
  double _sumLong = 0, _sumLat = 0, _sumVert = 0;
  int _bucketCount = 0;
  Quat? _latestQ;
  double _latestPressure = 0;

  // ---- 自研硬件 IMU 接管 ----
  /// 最近一次收到硬件 IMU 帧的时间（nowProvider 时基）。
  int? _hardwareImuAtMs;
  double _hardwareLatG = 0;
  double _hardwareVertG = 0;
  double _hardwareRollDeg = 0;
  double _hardwarePitchDeg = 0;
  bool _hardwareSpeedInit = false;
  double _hardwareSpeedFiltered = 0;
  double _hardwarePrevSpeedFiltered = 0;
  int? _hardwareLastFixMs;
  int? _lowSpeedSinceMs;
  int _lastNotifyMs = 0;

  // ---- 过减速带纵向 G 假峰值抑制（TEST79）----
  // 固件上报的 pitch 是陀螺原始积分、没做低通；过减速带时车身俯仰角
  // 剧烈跳变，onHardwareImu 里 ax + sin(pitch) 会把这个跳变直接算成
  // 0.3~0.55g 的假纵向加速度，并被落盘成“最大加速 G”。
  // 判据：垂直比力 vertG = az - cos(pitch)cos(roll)。平整路面这个值
  // 接近 0；过减速带/坑洼时 az 冲击会让它明显偏离。冲击期间 pitch 的
  // 瞬时值不可信，冻结补偿基准、并把纵向 G 锁在低通值上，尖峰既不进
  // 峰值统计也不落盘。真实加减速时 vertG≈0，响应语义完全不变。
  double _hardwarePitchCompDeg = 0; // 用于 sin() 重力补偿的俯仰基准
  bool _hardwarePitchCompInit = false;
  bool _bumpActive = false;
  int _bumpClearSinceMs = 0;

  bool get isRecording => state == RecState.recording;
  int get elapsedMs {
    if (state == RecState.idle) return 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final paused = state == RecState.paused ? now - _pauseStartMs : 0;
    return now - startMs - pausedTotalMs - paused;
  }

  double _cachedDistanceM = 0;
  int _cachedDistancePointCount = 0;
  TrackPoint? _cachedDistanceLastPoint;

  double get distanceM {
    final lastPoint = points.isEmpty ? null : points.last;
    if (_cachedDistancePointCount == points.length &&
        identical(_cachedDistanceLastPoint, lastPoint)) {
      return _cachedDistanceM;
    }
    var d = _cachedDistanceM;
    var start = 1;
    final canAppend =
        _cachedDistancePointCount > 0 &&
        points.length > _cachedDistancePointCount &&
        identical(
          _cachedDistanceLastPoint,
          points[_cachedDistancePointCount - 1],
        );
    if (!canAppend) {
      d = 0;
    } else {
      start = _cachedDistancePointCount;
    }
    for (var i = start; i < points.length; i++) {
      d += haversineM(
        points[i - 1].lat,
        points[i - 1].lon,
        points[i].lat,
        points[i].lon,
      );
    }
    _cachedDistanceM = d;
    _cachedDistancePointCount = points.length;
    _cachedDistanceLastPoint = lastPoint;
    return d;
  }

  void setMode(TripMode m) {
    if (state == RecState.idle) mode = m;
    notifyListeners();
  }

  /// 硬件 IMU 是否已接管（3 秒内收到过自研硬件 IMU 帧）。
  /// 超时自动回落手机传感器，避免外接设备断流后整段记录没有 G 值。
  bool get hardwareSensorsActive {
    final at = _hardwareImuAtMs;
    return at != null && nowProvider() - at <= 3000;
  }

  /// 自研硬件 IMU 帧（20 Hz）。
  ///
  /// 接管后手机传感器不再参与 G 值 / 姿态 / 轨迹点聚合：横向 G 用固件
  /// 按滤波车速×陀螺算出的 latg，纵向 G 由加速度计 x 轴扣除重力投影
  /// （速度差分只作 IMU 断流兜底），俯仰/横滚用固件姿态角，垂直 G 由
  /// 加速度计 z 轴扣除重力投影得到。
  void onHardwareImu({
    required double latG,
    required double rollDeg,
    required double pitchDeg,
    required double ax,
    required double ay,
    required double az,
  }) {
    final now = nowProvider();
    _hardwareImuAtMs = now;
    _hardwareLatG = _clamp(latG, -3, 3);
    _hardwareRollDeg = rollDeg;
    _hardwarePitchDeg = pitchDeg;
    final rollRad = rollDeg * math.pi / 180;
    final pitchRad = pitchDeg * math.pi / 180;
    // 垂直比力：平整路面 az ≈ cos(pitch)cos(roll)，差值接近 0；
    // 过减速带/坑洼时 az 出现冲击，差值明显偏离——用它与 pitch 的跳变
    // 共同判定“车身正在被颠”，而不是真的在加减速。
    final vertRaw = az - math.cos(pitchRad) * math.cos(rollRad);
    _hardwareVertG = _clamp(vertRaw, -3, 3);

    // pitch 补偿基准：固件 pitch 没做低通，直接 sin(pitch) 会把俯仰
    // 跳变写成假纵向 G。平整路面（vertG 小）缓慢跟随真实俯仰，保证
    // 上坡/下坡的重力补偿正确；颠簸时冻结基准，不让跳变污染补偿项。
    final bumpVert = vertRaw.abs() > 0.28; // 0.28g 垂向冲击门限
    // pitch 基准跟随规则：只有垂向冲击出现时才冻结（减速带 = az 冲击 +
    // 俯仰猛跳同时发生）；vertG≈0 的坡度变化必须立即跟随，否则上坡静止
    // 时 ax=-sin(pitch) 的重力补偿会失效。固件 pitch 本身是姿态积分、
    // 平缓路面已足够平滑，无需 APP 再低通。
    if (!_hardwarePitchCompInit || !bumpVert) {
      _hardwarePitchCompDeg = pitchDeg;
      _hardwarePitchCompInit = true;
    }

    // 纵向：固件 ax 是车头方向、含重力（上坡静止时 ax=-sin(pitch)）。
    // 用低通后的补偿基准扣重力，避免把俯仰抖动算成纵向 G。
    final longRaw = _clamp(ax + math.sin(_hardwarePitchCompDeg * math.pi / 180), -3, 3);

    // 颠簸状态机：垂向冲击或俯仰跳变 → 进入颠簸，持续 SHOCK_HOLD_MS；
    // 之后需连续 CLEAR_MS 平静才退出（快进慢出，避免减速带尾段抖动反复
    // 开关）。颠簸期间的尖峰不进峰值统计、不落盘，G 值用低通平滑值。
    if (bumpVert) {
      _bumpActive = true;
      _bumpClearSinceMs = now;
    } else if (_bumpActive && now - _bumpClearSinceMs >= 250) {
      _bumpActive = false;
    }

    // 颠簸期间完全冻结纵向 G：既不跟随 ax 假峰，也不更新平滑值。
    // 只用进入颠簸前最后一帧的可信值，尖峰无法爬升、也不会残留到退出后。
    final longG = _bumpActive ? smoothLong : longRaw;

    curLatG = _hardwareLatG;
    curLongG = longG;
    curVertG = _hardwareVertG;
    this.pitchDeg = _hardwarePitchDeg;
    this.rollDeg = _hardwareRollDeg;
    smoothLat = smoothLat + 0.35 * (_hardwareLatG - smoothLat);
    if (!_bumpActive) {
      smoothLong = smoothLong + 0.35 * (longRaw - smoothLong);
    }

    final nowWall = DateTime.now().millisecondsSinceEpoch;
    gHistory.add(GSample(nowWall, smoothLong, smoothLat));
    while (gHistory.isNotEmpty && nowWall - gHistory.first.timeMs > 60000) {
      gHistory.removeAt(0);
    }
    if (smoothLat.abs() > peakHoldLat.abs()) peakHoldLat = smoothLat;
    tripPeakLat = tripPeakLat.abs() > _hardwareLatG.abs()
        ? tripPeakLat
        : _hardwareLatG;
    if (_hardwareLatG > tripMaxRightG) tripMaxRightG = _hardwareLatG;
    if (-_hardwareLatG > tripMaxLeftG) tripMaxLeftG = -_hardwareLatG;
    if (smoothLong.abs() > peakHoldLong.abs() || now - _peakHoldMs > 2000) {
      peakHoldLong = smoothLong;
      _peakHoldMs = now;
    }
    // 峰值统计与落盘统一用抑制后的 longG：颠簸尖峰不计入。
    tripPeakLong = tripPeakLong.abs() > longG.abs() ? tripPeakLong : longG;
    if (longG > tripMaxAccelG) tripMaxAccelG = longG;
    if (-longG > tripMaxBrakeG) tripMaxBrakeG = -longG;

    // 硬件姿态与固件 latg 不依赖手机标定，收到第一帧即可开始记 G 值。
    if (!calibrated) {
      calibrated = true;
      waitingCalibration = false;
      calibratedAtMs = now;
      calibrationNote = '已切换硬件传感器：G 值来自外接设备';
    }
    _throttledNotify();
  }

  /// 硬件接管时用最新 IMU 值填满 1 秒聚合桶：每次定位只落一个样本，
  /// 避免和手机传感器的高频样本混在一起把平均值稀释。
  void _useHardwareBucket() {
    _sumLong = curLongG;
    _sumLat = curLatG;
    _sumVert = curVertG;
    _bucketCount = 1;
  }

  /// 硬件纵向 G 兜底：对滤波车速做差分（与固件 latg 的 0.7/0.3 滤波同口径）。
  /// 仅在 IMU 断流（>0.5s 无帧）时使用；IMU 正常时纵向 G 来自 ax。
  void _updateHardwareLongitudinal(double speed, int timeMs) {
    if (!_hardwareSpeedInit) {
      _hardwareSpeedInit = true;
      _hardwareSpeedFiltered = speed;
    } else {
      _hardwareSpeedFiltered += 0.3 * (speed - _hardwareSpeedFiltered);
    }
    final lastMs = _hardwareLastFixMs;
    final imuAt = _hardwareImuAtMs;
    final imuFresh = imuAt != null && (timeMs - imuAt).abs() < 500;
    if (!imuFresh && lastMs != null) {
      final dt = (timeMs - lastMs) / 1000.0;
      if (dt > 0.05 && dt < 5) {
        final acc =
            (_hardwareSpeedFiltered - _hardwarePrevSpeedFiltered) /
            dt /
            9.80665;
        if (acc.abs() < 3) {
          curLongG = acc;
          smoothLong = smoothLong + 0.35 * (acc - smoothLong);
          if (smoothLong.abs() > peakHoldLong.abs() ||
              timeMs - _peakHoldMs > 2000) {
            peakHoldLong = smoothLong;
            _peakHoldMs = timeMs;
          }
          tripPeakLong = tripPeakLong.abs() > acc.abs() ? tripPeakLong : acc;
          if (acc > tripMaxAccelG) tripMaxAccelG = acc;
          if (-acc > tripMaxBrakeG) tripMaxBrakeG = -acc;
        }
      }
    }
    _hardwarePrevSpeedFiltered = _hardwareSpeedFiltered;
    _hardwareLastFixMs = timeMs;
  }

  void beginCalibration() {
    waitingCalibration = true;
    calibrated = false;
    calibrationNote = '标定中：直线行驶至 18 km/h 以上';
    // v1.5.3 重标定即丢弃旧倾角估计，标定完成时重建。
    _leanEstimator = null;
    _lastSensorMs = null;
    notifyListeners();
  }

  void onSensor(Map<String, dynamic> e) {
    final rv = ((e['rv'] as List?) ?? [])
        .map((v) => (v as num).toDouble())
        .toList();
    if (rv.length >= 3) _latestQ = Quat.fromRotationVector(rv);
    if (hardwareSensorsActive) {
      // 硬件已接管：手机传感器数据一律不参与任何记录字段，
      // 只保留上面的姿态解析，外接设备断流时能立即回落且无需重新标定。
      return;
    }
    final ax = (e['ax'] as num?)?.toDouble() ?? 0;
    final ay = (e['ay'] as num?)?.toDouble() ?? 0;
    final az = (e['az'] as num?)?.toDouble() ?? 0;
    // 陀螺仪是原始机体系数据，与标定无关，放标定检查之前解析：
    // 即使未标定也照常存（老版本原生不发 gx/gy/gz 时保持旧值）。
    final gx = (e['gx'] as num?)?.toDouble();
    final gy = (e['gy'] as num?)?.toDouble();
    final gz = (e['gz'] as num?)?.toDouble();
    if (gx != null && gy != null && gz != null) {
      curGyroX = gx;
      curGyroY = gy;
      curGyroZ = gz;
    }
    // v1.5.3 原始加速度计（含重力，设备系），供压弯倾角融合估计器；
    // 与陀螺仪一样放标定检查之前解析（估计器只在已标定时才喂）。
    final rax = (e['rax'] as num?)?.toDouble();
    final ray = (e['ray'] as num?)?.toDouble();
    final raz = (e['raz'] as num?)?.toDouble();
    _latestPressure = (e['pressure'] as num?)?.toDouble() ?? _latestPressure;
    // 硬件接管期间标定过、但手机姿态尚未锁定：速度足够时补锁方向。
    if (calibrated && _q0 == null && _latestQ != null && curSpeed > 5) {
      final br = curHeading * math.pi / 180;
      _forward0 = [math.sin(br), math.cos(br), 0];
      _right0 = [_forward0[1], -_forward0[0], 0];
      _q0 = _latestQ;
      _leanEstimator ??= LeanEstimator(
        forward: _q0!.inv.rotate(_forward0),
        gravityRef: _q0!.inv.rotate([0, 0, -1]),
      );
    }
    if (_latestQ == null || !calibrated || _q0 == null) {
      // 未标定：只显示原始合成 G 的参考值，不进评分（points 里 calibrated=false）
      curLongG = 0;
      curLatG = 0;
      _throttledNotify();
      return;
    }
    // v1.5.3 压弯倾角融合：喂原始加速度计 + 陀螺仪，dt 取原生 timeMs。
    if (_leanEstimator != null &&
        rax != null &&
        ray != null &&
        raz != null &&
        gx != null &&
        gy != null &&
        gz != null) {
      final evMs = (e['timeMs'] as num?)?.toInt();
      if (evMs != null) {
        final prevMs = _lastSensorMs;
        _lastSensorMs = evMs;
        if (prevMs != null) {
          final dt = (evMs - prevMs) / 1000.0;
          if (dt > 0 && dt <= 0.5) {
            _leanEstimator!.update([rax, ray, raz], [gx, gy, gz], dt);
          }
        }
      }
    }
    final q = _latestQ!;
    final aw = q.rotate([ax, ay, az]);
    final delta = q * _q0!.inv;
    var f = delta.rotate(_forward0);
    var r = delta.rotate(_right0);
    final u = delta.rotate([0, 0, 1]);
    // 安装补偿：设备装歪时车头/横向基向量整体绕竖直轴旋转。
    // 补偿角由用户在标定页输入，未确认时恒为 0，不做任何猜测。
    final mountYaw = mountCalibration.yawOffsetDeg;
    if (mountYaw != 0) {
      f = rotateHorizontalDeg(f, mountYaw);
      r = rotateHorizontalDeg(r, mountYaw);
    }
    const g = 9.81;
    final lg = (aw[0] * f[0] + aw[1] * f[1] + aw[2] * f[2]) / g;
    final tg = (aw[0] * r[0] + aw[1] * r[1] + aw[2] * r[2]) / g;
    final vg = (aw[0] * u[0] + aw[1] * u[1] + aw[2] * u[2]) / g;
    curLongG = lg;
    curLatG = tg;
    curVertG = vg;
    smoothLong = smoothLong + 0.35 * (lg - smoothLong);
    smoothLat = smoothLat + 0.35 * (tg - smoothLat);
    pitchDeg = math.asin(_clamp(f[2], -1, 1)) * 180 / math.pi;
    rollDeg = -math.asin(_clamp(r[2], -1, 1)) * 180 / math.pi;
    final now = DateTime.now().millisecondsSinceEpoch;
    gHistory.add(GSample(now, smoothLong, smoothLat));
    while (gHistory.isNotEmpty && now - gHistory.first.timeMs > 60000) {
      gHistory.removeAt(0);
    }
    if (smoothLong.abs() > peakHoldLong.abs() || now - _peakHoldMs > 2000) {
      peakHoldLong = smoothLong;
      _peakHoldMs = now;
    }
    if (smoothLat.abs() > peakHoldLat.abs()) peakHoldLat = smoothLat;
    tripPeakLong = tripPeakLong.abs() > lg.abs() ? tripPeakLong : lg;
    tripPeakLat = tripPeakLat.abs() > tg.abs() ? tripPeakLat : tg;
    if (lg > tripMaxAccelG) tripMaxAccelG = lg;
    if (-lg > tripMaxBrakeG) tripMaxBrakeG = -lg;
    if (tg > tripMaxRightG) tripMaxRightG = tg;
    if (-tg > tripMaxLeftG) tripMaxLeftG = -tg;
    if (state == RecState.recording) {
      _sumLong += lg;
      _sumLat += tg;
      _sumVert += vg;
      _bucketCount++;
    }
    _throttledNotify();
  }

  /// 低速锁方向门槛：5km/h（与隧道 minSpeedKmh 一致）。
  static const double _lowSpeedHeadingMs = 5 / 3.6;

  /// 停车定点门槛（m/s，与自动暂停的 0.5 一致）。
  static const double _parkedSpeedMs = 0.5;

  /// 跳变过滤：超出“末速度×时间 + 30m + hAcc（封顶 30m）”即判跳变。
  static const double _spikeMarginM = 30;
  static const double _spikeHAccCapM = 30;

  /// 跳变重采纳：同一新位置连续出现次数 / 聚类半径。
  static const int _spikeReacquireCount = 3;
  static const double _spikeClusterM = 15;

  /// 街道 GPS 精度处理（onLocation / onExternalFix 共用）：
  /// 低速锁方向 → 跳变过滤 → 停车定点 → 贴路。
  /// [lat]/[lon] 是落盘口径（保持旧行为；外接高精度 GPS 永不贴）；
  /// [displayLat]/[displayLon] 是显示口径：精度够且路网有宽度时
  /// 用路面走廊约束（走廊内保留车道偏移，走廊外夹到路边），
  /// 避免车标在细线底图上看起来飘到绿化带 / 对向车道。
  /// 无路网 / 无宽度数据时显示口径回退落盘口径，不编造位置。
  ({double lat, double lon, double bearing, double displayLat, double displayLon})
  _processLiveFix({
    required double lat,
    required double lon,
    required double speed,
    required double bearing,
    required int timeMs,
    required double hAcc,
    bool external = false,
    bool speedValid = true,
  }) {
    var outLat = lat;
    var outLon = lon;
    var outBrg = bearing;

    // 1) 低速锁方向：速度够才更新可靠航向，否则沿用上一个
    // （停车瞬间 GPS 航向乱跳，不再让车头跟着偏到路旁）。
    if (speedValid && speed >= _lowSpeedHeadingMs) {
      _lastReliableHeading = bearing;
    } else if (_lastReliableHeading != null) {
      outBrg = _lastReliableHeading!;
    }

    // 2) 跳变过滤：单次跳变过大时不采纳，留在上个接受点；
    // 同一新位置连续出现 3 次即重采纳（真跳变后不永久卡住）。
    final lastLat = _lastAcceptedLat;
    final lastLon = _lastAcceptedLon;
    var accepted = true;
    if (lastLat != null && lastLon != null && timeMs > _lastAcceptedMs) {
      final dtSec = (timeMs - _lastAcceptedMs) / 1000;
      // 可靠的外接高精度源（hAcc ≤10m）按精度收紧跳变容差：
      // 固定 30m 余量对米级 GPS 来说等于不设防，单帧 20~30m 的
      // 多路径跳点会原样落进轨迹并可能误触发过线。手机 / 精度未知
      // 的源仍保留原来的 30m 余量，避免把真实位移当跳点丢掉。
      final marginM = external && hAcc.isFinite && hAcc > 0 && hAcc <= 10
          ? math.min(_spikeMarginM, math.max(8.0, 4 * hAcc))
          : _spikeMarginM + math.min(hAcc, _spikeHAccCapM);
      final maxJump = _lastAcceptedSpeedMs * dtSec + marginM;
      final jump = haversineM(lastLat, lastLon, outLat, outLon);
      if (jump > maxJump) {
        if (_spikeLat != null &&
            _spikeLon != null &&
            haversineM(_spikeLat!, _spikeLon!, outLat, outLon) <=
                _spikeClusterM) {
          _spikeCount++;
        } else {
          _spikeLat = outLat;
          _spikeLon = outLon;
          _spikeCount = 1;
        }
        if (_spikeCount >= _spikeReacquireCount) {
          _spikeCount = 0;
          _spikeLat = null;
          _spikeLon = null;
        } else {
          accepted = false;
          outLat = lastLat;
          outLon = lastLon;
        }
      } else {
        _spikeCount = 0;
        _spikeLat = null;
        _spikeLon = null;
      }
    }
    if (accepted) {
      _lastAcceptedLat = outLat;
      _lastAcceptedLon = outLon;
      _lastAcceptedMs = timeMs;
      if (speedValid) _lastAcceptedSpeedMs = speed;
    }

    // 3) 停车定点：停车时冻结在上个移动位置，不跟漂移走；
    // 移动中冻结位置跟随最新接受点（下次停车即以此为准）。
    // 速度缺失（外接源只发位置）时无法判断是否停车，绝不能按 0 冻结。
    if (!speedValid) {
      _parkedLat = outLat;
      _parkedLon = outLon;
    } else if (speed < _parkedSpeedMs) {
      if (_parkedLat != null && _parkedLon != null) {
        outLat = _parkedLat!;
        outLon = _parkedLon!;
      } else {
        _parkedLat = outLat;
        _parkedLon = outLon;
      }
    } else {
      _parkedLat = outLat;
      _parkedLon = outLon;
    }

    // 4) 落盘口径：街道模式且有缓存路网时贴到同向最近路段；
    // 外接高精度 GPS（≤10m）不贴路，保留硬件的米级真实位置。
    final rawLat = outLat, rawLon = outLon;
    final skipSnap = external && hAcc <= 10;
    if (roadSnapEnabled) {
      unawaited(_roadSnapper.refreshIfNeeded(rawLat, rawLon, roadWaysFetcher));
      if (!skipSnap) {
        final snapped = _roadSnapper.snap(rawLat, rawLon, outBrg);
        outLat = snapped.lat;
        outLon = snapped.lon;
      }
    }

    // 5) 显示口径：精度可靠时用路面走廊约束车标。外接高精度 GPS
    // 同样适用——落盘仍是原始点，只是车标不再因 OSM 单线中心线
    // 看起来落在绿化带 / 对向车道；无宽度数据时自动回退。
    var displayLat = outLat;
    var displayLon = outLon;
    if (roadSnapEnabled && hAcc <= 15) {
      final corridor = _roadSnapper.snapDisplay(rawLat, rawLon, outBrg);
      displayLat = corridor.lat;
      displayLon = corridor.lon;
    }

    return (
      lat: outLat,
      lon: outLon,
      bearing: outBrg,
      displayLat: displayLat,
      displayLon: displayLon,
    );
  }

  /// 测试入口：注入路网（跳过网络），供贴路单测。
  @visibleForTesting
  void setRoadWaysForTest(
    List<List<(double, double)>> ways, {
    double lat = 0,
    double lon = 0,
  }) {
    _roadSnapper.setWaysForTest(ways, lat: lat, lon: lon);
  }

  /// 测试入口：注入带路面宽度的路网。
  @visibleForTesting
  void setCorridorWaysForTest(
    List<SnapWay> ways, {
    double lat = 0,
    double lon = 0,
  }) {
    _roadSnapper.setCorridorWaysForTest(ways, lat: lat, lon: lon);
  }

  void _resetLiveFixState() {
    _lastReliableHeading = null;
    _parkedLat = null;
    _parkedLon = null;
    _lastAcceptedLat = null;
    _lastAcceptedLon = null;
    _lastAcceptedMs = 0;
    _lastAcceptedSpeedMs = 0;
    _spikeCount = 0;
    _spikeLat = null;
    _spikeLon = null;
  }

  /// 车头方向标定完成判定：手机定位与外接 GPS（硬件）共用同一份逻辑。
  /// 之前只写在 onLocation 里，用硬件 GPS 时永远不会触发，导致
  /// waitingCalibration 一直挂着、G 值恒为 0（分析页“最大 G 0.00g”）。
  void _tryFinishHeadingCalibration(double speedMps, double bearingDeg) {
    if (!waitingCalibration || speedMps <= 5 || _latestQ == null) return;
    final br = bearingDeg * math.pi / 180;
    _forward0 = [math.sin(br), math.cos(br), 0];
    _right0 = [_forward0[1], -_forward0[0], 0];
    _q0 = _latestQ;
    calibrated = true;
    calibratedAtMs = DateTime.now().millisecondsSinceEpoch;
    waitingCalibration = false;
    calibrationNote = '已标定：车头方向已锁定';
    // v1.5.3 压弯倾角融合：以标定姿态建立设备系参考
    //（前进方向与重力方向均转到设备系，估计器只做设备系运算）。
    _leanEstimator = LeanEstimator(
      forward: _q0!.inv.rotate(_forward0),
      gravityRef: _q0!.inv.rotate([0, 0, -1]),
    );
    _lastSensorMs = null;
  }

  void onLocation(Map<String, dynamic> e) {
    final lat = (e['lat'] as num?)?.toDouble() ?? 0;
    final lon = (e['lon'] as num?)?.toDouble() ?? 0;
    if (lat == 0 && lon == 0) return;
    final speed = (e['speed'] as num?)?.toDouble() ?? 0;
    final bearing = (e['bearing'] as num?)?.toDouble() ?? 0;
    final timeMs =
        (e['timeMs'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch;
    _lastFixMs = timeMs;
    // 外接 GPS 接管期间：手机定位不得参与显示与落点过滤。
    // 之前这里先用手机点跑 _processLiveFix 并覆盖 curLat / curSpeed /
    // curHAcc 再 return，导致两个精度问题：
    // ① HUD 的当前精度/速度每秒被手机点覆盖一次，徽标却标着外接源；
    // ② 手机点污染外接点的跳变过滤状态（_lastAccepted* 共享），
    //    可能把正常外接点误判为跳点。这里直接早退，只保留自动暂停节拍。
    if (externalGpsActive) {
      trackAutoPauseTick(speedMs: speed, nowMs: timeMs);
      _throttledNotify();
      return;
    }
    final phoneHAcc = (e['hAcc'] as num?)?.toDouble() ?? 999;
    curHAcc = phoneHAcc;
    // 街道 GPS 精度处理：锁方向 / 跳变过滤 / 停车定点 / 贴路。
    final fix = _processLiveFix(
      lat: lat,
      lon: lon,
      speed: speed,
      bearing: bearing,
      timeMs: timeMs,
      hAcc: phoneHAcc,
    );
    curLat = fix.displayLat;
    curLon = fix.displayLon;
    curSpeed = speed;
    curHeading = fix.bearing;
    liveFix.value = LiveFix(
      timeMs: timeMs,
      lat: fix.displayLat,
      lon: fix.displayLon,
      speedMs: speed,
      bearingDeg: fix.bearing,
      hAccM: curHAcc,
      external: false,
    );

    if (waitingCalibration && speed > 5 && _latestQ != null) {
      _tryFinishHeadingCalibration(speed, fix.bearing);
    }

    // 赛道自动暂停节拍（赛道模式专用；街道模式开关关着，不跑）。
    trackAutoPauseTick(speedMs: speed, nowMs: timeMs);
    if (state != RecState.recording && !isAutoPaused) {
      _throttledNotify();
      return;
    }
    if (hardwareSensorsActive) {
      _updateHardwareLongitudinal(speed, timeMs);
      _useHardwareBucket();
    }
    final n = _bucketCount > 0 ? _bucketCount : 1;
    final pt = TrackPoint(
      timeMs: timeMs,
      lat: fix.lat,
      lon: fix.lon,
      // 原生自 v0.1.7 起附带 hasAlt（Location.hasAltitude()）；无海拔
      // 时 alt 仍是占位 0，但 altValid=false，剖面/爬升/GPX 必须排除。
      alt: (e['alt'] as num?)?.toDouble() ?? 0,
      altValid: (e['hasAlt'] as bool?) ?? true,
      speed: speed,
      bearing: fix.bearing,
      hAcc: curHAcc,
      vAcc: (e['vAcc'] as num?)?.toDouble() ?? 999,
      speedAcc: (e['sAcc'] as num?)?.toDouble() ?? 999,
      provider: (e['provider'] as String?) ?? '',
      longG: _sumLong / n,
      latG: _sumLat / n,
      vertG: _sumVert / n,
      pitch: pitchDeg,
      roll: rollDeg,
      heading: fix.bearing,
      pressureHpa: _latestPressure,
      calibrated: calibrated,
      powerW: powerW,
      powerEstimated: powerEstimated,
      cadenceRpm: cadenceRpm,
      heartRate: heartRate,
      sensorStatus: sensorStatus,
      satCount: ((e['satCount'] as num?)?.toInt() ?? -1) < 0
          ? null
          : (e['satCount'] as num?)!.toInt(),
      locSource: (e['provider'] as String?) ?? '',
    );
    _noteFix(pt);
    _sumLong = 0;
    _sumLat = 0;
    _sumVert = 0;
    _bucketCount = 0;

    // 停车超 5 分钟自动暂停（只暂停，不结束；恢复需手动点恢复）。
    // 赛道自动暂停中不跑这里（已是暂停态，pause() 也会直接返回）。
    final now = DateTime.now().millisecondsSinceEpoch;
    if (state == RecState.recording) {
      if (speed < 0.5) {
        _lowSpeedSinceMs ??= now;
        if (now - _lowSpeedSinceMs! > 5 * 60 * 1000) {
          pause(auto: true);
        }
      } else {
        _lowSpeedSinceMs = null;
      }
    }
    _throttledNotify();
  }

  /// v0.1.3 外接 GPS（BleDIY 等）注入的轨迹点。
  /// G 值取当前 1 秒聚合桶均值；hAcc 无可靠米值时传 999（界面显示 —）。
  /// v0.1.7：[altM] 为 GGA 海拔（平均海平面以上米数），null 表示
  /// 该路无海拔（RMC 单独定位时），此时 alt 存占位 0 但 altValid=false，
  /// 绝不画进剖面图、绝不计入爬升；旧版恒写 alt: 0 且无标记是 bug。
  void onExternalFix(
    double lat,
    double lon,
    double speed,
    double bearing,
    int timeMs, {
    double? altM,
    double? hAccM,
    double? vAccM,
    int? satCount,
    bool speedValid = true,
  }) {
    // 0,0 是无定位占位符（与 onLocation 的守卫镜像）：绝不进轨迹、
    // 绝不移动显示。外置源断线/无效时调用方负责回落手机 GPS。
    if (lat == 0 && lon == 0) return;
    // 街道 GPS 精度处理：锁方向 / 跳变过滤 / 停车定点 / 贴路
    // （外接源有可靠 hAcc 时用真实值，无则封顶 30m）。
    final fix = _processLiveFix(
      lat: lat,
      lon: lon,
      speed: speed,
      bearing: bearing,
      timeMs: timeMs,
      hAcc: hAccM ?? 30,
      external: true,
      speedValid: speedValid,
    );
    curLat = fix.displayLat;
    curLon = fix.displayLon;
    // 速度缺失时保持上一次已知速度，不把 HUD 打成 0。
    if (speedValid) curSpeed = speed;
    curHeading = fix.bearing;
    curHAcc = hAccM ?? 999;
    _lastFixMs = timeMs;
    liveFix.value = LiveFix(
      timeMs: timeMs,
      lat: fix.displayLat,
      lon: fix.displayLon,
      speedMs: speedValid ? speed : curSpeed,
      bearingDeg: fix.bearing,
      hAccM: curHAcc,
      external: true,
    );
    if (speedValid) {
      // 外接 GPS 同样可以完成车头方向标定（G 值仍来自手机 IMU）。
      _tryFinishHeadingCalibration(speed, fix.bearing);
      // 赛道自动暂停节拍（赛道模式专用；街道模式开关关着，不跑）。
      trackAutoPauseTick(speedMs: speed, nowMs: timeMs);
    }
    if (state != RecState.recording && !isAutoPaused) {
      _throttledNotify();
      return;
    }
    if (hardwareSensorsActive) {
      _updateHardwareLongitudinal(speed, timeMs);
      _useHardwareBucket();
    }
    final n = _bucketCount > 0 ? _bucketCount : 1;
    _noteFix(
      TrackPoint(
        timeMs: timeMs,
        lat: fix.lat,
        lon: fix.lon,
        alt: altM ?? 0,
        altValid: altM != null,
        speed: speedValid ? speed : curSpeed,
        bearing: fix.bearing,
        hAcc: hAccM ?? 999,
        // 外接源的垂直精度（UBX vAcc / VDOP×2.5）同样落库，不再一律写 999。
        vAcc: vAccM ?? 999,
        speedAcc: 999,
        provider: 'external',
        satCount: satCount,
        longG: _sumLong / n,
        latG: _sumLat / n,
        vertG: _sumVert / n,
        pitch: pitchDeg,
        roll: rollDeg,
        heading: fix.bearing,
        pressureHpa: hardwareSensorsActive
            ? (baroPressureReader?.call() ?? _latestPressure)
            : _latestPressure,
        calibrated: calibrated,
        powerW: powerW,
        powerEstimated: powerEstimated,
        cadenceRpm: cadenceRpm,
        heartRate: heartRate,
        sensorStatus: sensorStatus,
        locSource: 'external',
      ),
    );
    _sumLong = 0;
    _sumLat = 0;
    _sumVert = 0;
    _bucketCount = 0;
    _throttledNotify();
  }

  void onBleData(Map<String, dynamic> e) {
    final type = e['type'] as String? ?? '';
    switch (type) {
      case 'power':
        powerW = (e['value'] as num?)?.toDouble();
        powerEstimated = false;
        sensorStatus = 'ok';
        break;
      case 'cadence':
        cadenceRpm = (e['value'] as num?)?.toDouble();
        sensorStatus = 'ok';
        break;
      case 'hr':
        heartRate = (e['value'] as num?)?.toInt();
        break;
      case 'battery':
        final v = (e['value'] as num?)?.toInt() ?? 100;
        if (v < 20) bleBatteryNote = '传感器电量低：$v%';
        break;
      case 'disconnected':
        sensorStatus = 'disconnected';
        powerW = null;
        cadenceRpm = null;
        notifyListeners();
        return;
      case 'connected':
        sensorStatus = 'ok';
        notifyListeners();
        return;
      default:
        return;
    }
    _throttledNotify();
  }

  /// 骑行无传感器时的估算功率（界面必须标“估算”）。
  void applyEstimatedPower(double slope, double massKg) {
    if (sensorStatus == 'ok') return;
    if (mode != TripMode.bike) return;
    powerW = estimatePowerW(curSpeed, slope, massKg);
    powerEstimated = true;
  }

  Future<void> start() async {
    points.clear();
    gHistory.clear();
    obdSamples.clear();
    tripPeakLong = 0;
    tripPeakLat = 0;
    tripMaxAccelG = 0;
    tripMaxBrakeG = 0;
    tripMaxRightG = 0;
    tripMaxLeftG = 0;
    startMs = DateTime.now().millisecondsSinceEpoch;
    pausedTotalMs = 0;
    state = RecState.recording;
    // 用硬件 GPS 时不会再弹手机标定页，标定流程没人启动 → G 值恒为 0。
    // 开录时若还没标定，自动进入车头方向标定（直线到 18 km/h 自动完成）。
    // 硬件 IMU 已接管时无需手机标定，等下一帧硬件数据自动置为已就绪。
    if (!calibrated && !hardwareSensorsActive) beginCalibration();
    // 新一趟记录从首个定位重新建立硬件车速滤波，避免沿用上一趟的差分。
    _hardwareSpeedInit = false;
    _hardwarePrevSpeedFiltered = 0;
    _hardwareLastFixMs = null;
    // 新一趟重置颠簸抑制状态与 pitch 补偿基准，避免沿用上一趟的跳变值。
    _hardwarePitchCompDeg = 0;
    _hardwarePitchCompInit = false;
    _bumpActive = false;
    _bumpClearSinceMs = 0;
    _lowSpeedSinceMs = null;
    _autoPaused = false;
    _noteBeforeAutoPause = null;
    _trackHasMoved = false;
    _trackStoppedSinceMs = null;
    trackTimingStarted = false;
    _lastFixMs = startMs;
    _gapStart = null;
    _gapRoad = null;
    _gapDistanceM = 0;
    _gapStartBaroAlt = null;
    _resetLiveFixState();
    gapStatus.value = GapStatus.ok;
    _gapTimer?.cancel();
    _gapTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _gapTick(nowProvider());
    });
    try {
      await Native.startForeground();
      await Native.startLocation();
      await Native.startSensors();
    } catch (e, st) {
      // v1.6.1：前台服务在某些机型/系统版本上会被拒（Android 12+ 后台启动
      // 限制、Android 14+ 定位型 FGS 权限），原生已兜住不崩溃，这里必须
      // 回滚成 idle，否则会出现「界面在录、实际没采点」的幽灵记录。
      CrashLog.record(e, st, tag: 'recorder.start');
      _gapTimer?.cancel();
      _gapTimer = null;
      state = RecState.idle;
      calibrationNote = '启动记录失败：请检查「后台运行」与「定位」权限后重试';
      try {
        await Native.stopForeground();
      } catch (e, st) { CrashLog.ignore(e, st); }
      notifyListeners();
      rethrow;
    }
    notifyListeners();
  }

  Future<void> pause({bool auto = false}) async {
    if (state != RecState.recording) return;
    _gapTimer?.cancel();
    _gapTimer = null;
    state = RecState.paused;
    _autoPaused = false;
    _trackStoppedSinceMs = null;
    _pauseStartMs = DateTime.now().millisecondsSinceEpoch;
    if (auto) calibrationNote = '已自动暂停：停车超过 5 分钟，点恢复可继续';
    notifyListeners();
  }

  Future<void> resume() async {
    if (state != RecState.paused) return;
    pausedTotalMs += DateTime.now().millisecondsSinceEpoch - _pauseStartMs;
    state = RecState.recording;
    _autoPaused = false;
    _noteBeforeAutoPause = null;
    _trackStoppedSinceMs = null;
    _lowSpeedSinceMs = null;
    _lastFixMs = DateTime.now().millisecondsSinceEpoch;
    _resetLiveFixState();
    _gapTimer?.cancel();
    _gapTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _gapTick(nowProvider());
    });
    notifyListeners();
  }

  // ---- 隧道缺口：检测 / 实时推算 / 出口补段替换 ----

  /// OBD 实测采样入口（OBD 服务每秒调一次；只在录制中存）。
  void noteObdSample({
    required double speedKmh,
    double? rpm,
    double? throttlePct,
    double? coolantC,
  }) {
    obdSpeedMs = speedKmh / 3.6;
    if (state != RecState.recording) return;
    final now = nowProvider();
    if (now - _lastObdSampleMs < 1000) return;
    _lastObdSampleMs = now;
    obdSamples.add({
      't': now,
      'vKmh': speedKmh,
      'rpm': rpm,
      'thr': throttlePct,
      'cool': coolantC,
    });
  }

  void clearObdSpeed() {
    obdSpeedMs = null;
  }

  /// 每次实测定位落点时调：无缺口直接追加；缺口内到达出口时
  /// 用事后补段替换缺口内的实时推算点（每时间戳只留一套）。
  void _noteFix(TrackPoint pt) {
    final gapStart = _gapStart;
    if (gapStart == null) {
      points.add(pt);
    } else {
      final fill = fillGap(start: gapStart, end: pt, roadPolyline: _gapRoad);
      final replaced = replaceLiveEstimates(
        points: points,
        gapStartMs: gapStart.timeMs,
        gapEndMs: pt.timeMs,
        fill: fill,
      );
      points
        ..clear()
        ..addAll(replaced)
        ..add(pt);
      _gapStart = null;
      _gapRoad = null;
      _gapDistanceM = 0;
      _gapStartBaroAlt = null;
      gapStatus.value = GapStatus.ok;
    }
    trailRevision.value++;
  }

  /// 测试入口：以假时钟驱动缺口心跳（生产代码走 1 秒 Timer）。
  @visibleForTesting
  void gapTickForTest(int nowMs) => _gapTick(nowMs);

  /// 1 秒缺口心跳（Timer 调，测试直接调）：检测缺口、发实时
  /// 推算点、上限停发。只在录制中跑。
  void _gapTick(int nowMs) {
    if (state != RecState.recording || points.isEmpty) return;
    final last = points.last;
    final elapsedMs = nowMs - _lastFixMs;
    final gapStart = _gapStart;
    if (gapStart == null) {
      if (!shouldStartGap(elapsedMs: elapsedMs, lastSpeedMs: last.speed)) {
        if (elapsedMs > GapConstants.gapAfterSeconds * 1000) {
          gapStatus.value = GapStatus.lost;
        }
        return;
      }
      _gapStart = last;
      _gapStartBaroAlt = baroAltitudeReader?.call();
      _gapDistanceM = 0;
      gapStatus.value = GapStatus.estimating;
      // 有路网时拉隧道折线（失败/无路网 = null，走弦；不阻塞推算）。
      final fetcher = gapRoadFetcher;
      if (fetcher != null) {
        unawaited(
          fetcher(last.lat, last.lon).then((poly) {
            if (_gapStart != null) _gapRoad = poly;
          }),
        );
      }
      _emitEstimate(nowMs);
      return;
    }
    final elapsedSec = (nowMs - gapStart.timeMs) / 1000;
    if (elapsedSec > GapConstants.maxEstimateSeconds ||
        _gapDistanceM > GapConstants.maxEstimateMeters) {
      // 上限到：停发实时推算，留给事后补段；缺口起点保留。
      gapStatus.value = GapStatus.lost;
      return;
    }
    _emitEstimate(nowMs);
  }

  void _emitEstimate(int nowMs) {
    final gapStart = _gapStart;
    if (gapStart == null || points.isEmpty) return;
    final last = points.last;
    final elapsedSec = (nowMs - gapStart.timeMs) / 1000;
    final speed = estimateSpeed(
      initialMs: gapStart.speed,
      elapsedSec: elapsedSec,
      obdSpeedMs: obdSpeedMs,
    );
    final heading = _estimateHeading();
    var pos = destPoint(last.lat, last.lon, heading, speed);
    if (_gapRoad != null && _gapRoad!.length >= 2) {
      pos = projectOntoPolyline(pos.lat, pos.lon, _gapRoad!);
    }
    _gapDistanceM += haversineM(last.lat, last.lon, pos.lat, pos.lon);
    // 气压锁高：以缺口起点的 GPS 海拔为基准，叠加气压高度相对变化。
    // 缺气压或缺可信起点海拔时保持 altValid=false，不冒充真实海拔。
    var alt = gapStart.alt;
    var altValid = false;
    final baroNow = baroAltitudeReader?.call();
    final baroBase = _gapStartBaroAlt;
    if (gapStart.altValid && baroNow != null && baroBase != null) {
      alt = gapStart.alt + (baroNow - baroBase);
      altValid = true;
    }
    points.add(
      TrackPoint(
        timeMs: nowMs,
        lat: pos.lat,
        lon: pos.lon,
        alt: alt,
        altValid: altValid,
        speed: speed,
        bearing: heading,
        hAcc: 999,
        vAcc: 999,
        speedAcc: 999,
        provider: 'estimated',
        longG: 0,
        latG: 0,
        vertG: 0,
        pitch: 0,
        roll: 0,
        heading: heading,
        pressureHpa: 0,
        calibrated: false,
        estimated: true,
      ),
    );
    curLat = pos.lat;
    curLon = pos.lon;
    curSpeed = speed;
    curHeading = heading;
    trailRevision.value++;
    liveFix.value = LiveFix(
      timeMs: nowMs,
      lat: pos.lat,
      lon: pos.lon,
      speedMs: speed,
      bearingDeg: heading,
      hAccM: 999,
      estimated: true,
    );
    _throttledNotify();
  }

  /// 实时推算航向：旋转向量相对标定姿态的偏航（onSensor 已有
  /// 的数学）。未标定/无四元数时沿用缺口起点航向。
  double _estimateHeading() {
    final q = _latestQ;
    final q0 = _q0;
    if (q == null || q0 == null || !calibrated) {
      return _gapStart?.bearing ?? curHeading;
    }
    final delta = q * q0.inv;
    final f = delta.rotate(_forward0);
    return (math.atan2(f[0], f[1]) * 180 / math.pi + 360) % 360;
  }

  Future<void> stop() async {
    _gapTimer?.cancel();
    _gapTimer = null;
    _gapStart = null;
    _gapStartBaroAlt = null;
    gapStatus.value = GapStatus.ok;
    state = RecState.idle;
    _autoPaused = false;
    _noteBeforeAutoPause = null;
    _trackHasMoved = false;
    _trackStoppedSinceMs = null;
    trackTimingStarted = false;
    await Native.stopLocation();
    await Native.stopSensors();
    await Native.stopForeground();
    notifyListeners();
  }

  void _throttledNotify() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastNotifyMs >= 100) {
      _lastNotifyMs = now;
      notifyListeners();
    }
  }
}
