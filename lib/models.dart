import 'dart:math' as math;

import 'photo_points.dart';

/// 出行模式。阈值与指标按模式分开，绝不混用。
///
/// v1.5.7：首页模式行只保留 car / moto / kart（见 [kHomeModes]），
/// bike 下线但枚举值保留——历史行程按 name 序列化，删掉会解析不了。
enum TripMode { car, moto, kart, bike }

/// 首页模式行顺序（骑行已下线，卡丁车占用原骑行档位）。
const List<TripMode> kHomeModes = [TripMode.car, TripMode.moto, TripMode.kart];

extension TripModeLabel on TripMode {
  String get label => switch (this) {
    TripMode.car => '汽车',
    TripMode.moto => '摩托',
    TripMode.kart => '卡丁车',
    TripMode.bike => '骑行',
  };
  String get key => name;
  static TripMode fromKey(String k) => TripMode.values.firstWhere(
    (e) => e.name == k,
    orElse: () => TripMode.car,
  );
}

/// 模式阈值（g）。骑行不套用汽车急加速那套。
class ModeThresholds {
  final double harshAccel;
  final double harshBrake; // 负值
  final double harshCorner;
  const ModeThresholds(this.harshAccel, this.harshBrake, this.harshCorner);
  static const car = ModeThresholds(0.30, -0.35, 0.40);
  static const moto = ModeThresholds(0.35, -0.40, 0.50);
  static const kart = ModeThresholds(0.35, -0.40, 0.50);
  static const bike = ModeThresholds(0.20, -0.20, 0.30);
  static ModeThresholds of(TripMode m) => switch (m) {
    TripMode.car => car,
    TripMode.moto => moto,
    TripMode.kart => kart,
    TripMode.bike => bike,
  };
}

/// 1Hz 轨迹点。速度单位 m/s，G 单位 g，角度单位度。
class TrackPoint {
  final int timeMs;
  final double lat, lon, alt;
  final double speed, bearing;
  final double hAcc, vAcc, speedAcc;
  final String provider;
  final double longG, latG, vertG; // 车身坐标，标定后才有效
  final double pitch, roll, heading;
  final double pressureHpa;
  final bool calibrated;
  final double? powerW; // null=无传感器；实测与估算由 powerEstimated 区分
  final bool powerEstimated;
  final double? cadenceRpm;
  final int? heartRate;
  final String sensorStatus; // ok / disconnected / none
  final int? satCount; // 参与解算的卫星数，JSON 键 'sat'，无数据为 null
  final String locSource; // 定位来源，JSON 键 'locSrc'，默认 ''
  /// 海拔是否可信，JSON 键 'altOk'。false 表示该点没有海拔来源
  /// （如 NETWORK 定位无海拔、旧版 BleDIY 外接点恒写 0），alt 字段
  /// 此时存的 0 只是占位，绝不是海平面 0 米，画剖面/算爬升时必须排除。
  final bool altValid;

  /// 推算点（隧道补段 / 实时推算）：JSON 键 'est'，缺省 false。
  /// 老行程无此键仍能加载。推算点绝不冒充实测：统计、评分、
  /// GPX 导出与爬升一律排除，见 Trip 的 measured* getter。
  final bool estimated;

  /// v1.8.5 test22：GPS 质量（GGA 字段 6）：1=GPS、2=DGPS、4=RTK 固定、
  /// 5=RTK 浮动、6=估算；null = 非外置 GPS 或设备未上报。
  final int? fixQuality;

  /// GSA 位置精度因子（含海拔方向）；null = 无 GSA。
  final double? pdop;

  /// GSA 垂直精度因子；null = 无 GSA。
  final double? vdop;

  /// GSV 可见星平均信噪比（dB-Hz）；null = 无 GSV。
  final double? snrAvg;
  const TrackPoint({
    required this.timeMs,
    required this.lat,
    required this.lon,
    required this.alt,
    required this.speed,
    required this.bearing,
    required this.hAcc,
    required this.vAcc,
    required this.speedAcc,
    required this.provider,
    required this.longG,
    required this.latG,
    required this.vertG,
    required this.pitch,
    required this.roll,
    required this.heading,
    required this.pressureHpa,
    required this.calibrated,
    this.powerW,
    this.powerEstimated = false,
    this.cadenceRpm,
    this.heartRate,
    this.sensorStatus = 'none',
    this.satCount,
    this.locSource = '',
    this.altValid = true,
    this.estimated = false,
    this.fixQuality,
    this.pdop,
    this.vdop,
    this.snrAvg,
  });

  /// 只改时间的副本：理想圈拼接复用真实坐标，不生成假点。
  TrackPoint copyWith({int? timeMs}) => TrackPoint(
    timeMs: timeMs ?? this.timeMs,
    lat: lat,
    lon: lon,
    alt: alt,
    speed: speed,
    bearing: bearing,
    hAcc: hAcc,
    vAcc: vAcc,
    speedAcc: speedAcc,
    provider: provider,
    longG: longG,
    latG: latG,
    vertG: vertG,
    pitch: pitch,
    roll: roll,
    heading: heading,
    pressureHpa: pressureHpa,
    calibrated: calibrated,
    powerW: powerW,
    powerEstimated: powerEstimated,
    cadenceRpm: cadenceRpm,
    heartRate: heartRate,
    sensorStatus: sensorStatus,
    satCount: satCount,
    locSource: locSource,
    altValid: altValid,
    estimated: estimated,
    fixQuality: fixQuality,
    pdop: pdop,
    vdop: vdop,
    snrAvg: snrAvg,
  );

  Map<String, dynamic> toJson() => {
    't': timeMs,
    'lat': lat,
    'lon': lon,
    'alt': alt,
    'v': speed,
    'brg': bearing,
    'hAcc': hAcc,
    'vAcc': vAcc,
    'sAcc': speedAcc,
    'prov': provider,
    'lg': longG,
    'tg': latG,
    'vg': vertG,
    'pitch': pitch,
    'roll': roll,
    'hdg': heading,
    'hpa': pressureHpa,
    'cal': calibrated,
    'pw': powerW,
    'pwEst': powerEstimated,
    'cad': cadenceRpm,
    'hr': heartRate,
    'sen': sensorStatus,
    'sat': satCount,
    'locSrc': locSource,
    'altOk': altValid,
    'est': estimated,
    'fixQ': fixQuality,
    'pdop': pdop,
    'vdop': vdop,
    'snr': snrAvg,
  };

  static TrackPoint fromJson(Map<String, dynamic> j) => TrackPoint(
    timeMs: (j['t'] as num).toInt(),
    lat: (j['lat'] as num).toDouble(),
    lon: (j['lon'] as num).toDouble(),
    alt: (j['alt'] as num?)?.toDouble() ?? 0,
    speed: (j['v'] as num?)?.toDouble() ?? 0,
    bearing: (j['brg'] as num?)?.toDouble() ?? 0,
    hAcc: (j['hAcc'] as num?)?.toDouble() ?? 999,
    vAcc: (j['vAcc'] as num?)?.toDouble() ?? 999,
    speedAcc: (j['sAcc'] as num?)?.toDouble() ?? 999,
    provider: (j['prov'] as String?) ?? '',
    longG: (j['lg'] as num?)?.toDouble() ?? 0,
    latG: (j['tg'] as num?)?.toDouble() ?? 0,
    vertG: (j['vg'] as num?)?.toDouble() ?? 0,
    pitch: (j['pitch'] as num?)?.toDouble() ?? 0,
    roll: (j['roll'] as num?)?.toDouble() ?? 0,
    heading: (j['hdg'] as num?)?.toDouble() ?? 0,
    pressureHpa: (j['hpa'] as num?)?.toDouble() ?? 0,
    calibrated: (j['cal'] as bool?) ?? false,
    powerW: (j['pw'] as num?)?.toDouble(),
    powerEstimated: (j['pwEst'] as bool?) ?? false,
    cadenceRpm: (j['cad'] as num?)?.toDouble(),
    heartRate: (j['hr'] as num?)?.toInt(),
    sensorStatus: (j['sen'] as String?) ?? 'none',
    satCount: (j['sat'] as num?)?.toInt(),
    locSource: (j['locSrc'] as String?) ?? '',
    // 旧数据无 'altOk' 键时做遗留推断：旧版外接点与 NETWORK 点
    // 的 alt 恒为占位 0，一律判为无效；新数据一律带 'altOk'，
    // 不走这条启发式（沿海真 0 米的新点不会被误杀）。
    altValid:
        (j['altOk'] as bool?) ??
        !(((j['alt'] as num?)?.toDouble() ?? 0) == 0 &&
            ((j['prov'] as String?) == 'network' ||
                (j['prov'] as String?) == 'external' ||
                (j['locSrc'] as String?) == 'external')),
    estimated: (j['est'] as bool?) ?? false,
    fixQuality: (j['fixQ'] as num?)?.toInt(),
    pdop: (j['pdop'] as num?)?.toDouble(),
    vdop: (j['vdop'] as num?)?.toDouble(),
    snrAvg: (j['snr'] as num?)?.toDouble(),
  );

  double get combinedG => math.sqrt(longG * longG + latG * latG);
}

/// 实时定位快照：25Hz 定位只更新这个 ValueNotifier，
/// 地图/速度表用 ValueListenableBuilder 订阅，避免整页重建。
class LiveFix {
  final int timeMs;
  final double lat;
  final double lon;
  final double speedMs;
  final double bearingDeg;
  final double hAccM;
  final bool external;
  final bool estimated;

  const LiveFix({
    required this.timeMs,
    required this.lat,
    required this.lon,
    required this.speedMs,
    required this.bearingDeg,
    required this.hAccM,
    this.external = false,
    this.estimated = false,
  });
}

/// 事件：弯 / 急加速 / 急刹车 / 断线（传感器）。
class TripEvent {
  final String kind; // corner / harshAccel / harshBrake / sensorDrop
  final int startMs, endMs;
  final int startIndex, endIndex;
  final double peakLongG, peakLatG;
  final double entrySpeed, minSpeed, exitSpeed;
  final double maxLeanLeft, maxLeanRight, leanAtApex;
  final String note;
  const TripEvent({
    required this.kind,
    required this.startMs,
    required this.endMs,
    required this.startIndex,
    required this.endIndex,
    required this.peakLongG,
    required this.peakLatG,
    required this.entrySpeed,
    required this.minSpeed,
    required this.exitSpeed,
    this.maxLeanLeft = 0,
    this.maxLeanRight = 0,
    this.leanAtApex = 0,
    this.note = '',
  });
  String get label => switch (kind) {
    'corner' => '过弯',
    'harshAccel' => '急加速',
    'harshBrake' => '急刹车',
    'sensorDrop' => '传感器断线',
    _ => kind,
  };
  Map<String, dynamic> toJson() => {
    'kind': kind,
    's': startMs,
    'e': endMs,
    'si': startIndex,
    'ei': endIndex,
    'plg': peakLongG,
    'ptg': peakLatG,
    'vIn': entrySpeed,
    'vMin': minSpeed,
    'vOut': exitSpeed,
    'leanL': maxLeanLeft,
    'leanR': maxLeanRight,
    'leanApex': leanAtApex,
    'note': note,
  };
  static TripEvent fromJson(Map<String, dynamic> j) => TripEvent(
    kind: j['kind'] as String,
    startMs: (j['s'] as num).toInt(),
    endMs: (j['e'] as num).toInt(),
    startIndex: (j['si'] as num).toInt(),
    endIndex: (j['ei'] as num).toInt(),
    peakLongG: (j['plg'] as num?)?.toDouble() ?? 0,
    peakLatG: (j['ptg'] as num?)?.toDouble() ?? 0,
    entrySpeed: (j['vIn'] as num?)?.toDouble() ?? 0,
    minSpeed: (j['vMin'] as num?)?.toDouble() ?? 0,
    exitSpeed: (j['vOut'] as num?)?.toDouble() ?? 0,
    maxLeanLeft: (j['leanL'] as num?)?.toDouble() ?? 0,
    maxLeanRight: (j['leanR'] as num?)?.toDouble() ?? 0,
    leanAtApex: (j['leanApex'] as num?)?.toDouble() ?? 0,
    note: (j['note'] as String?) ?? '',
  );
}

class Trip {
  final String id;
  final TripMode mode;
  final int startMs, endMs;
  final List<TrackPoint> points;
  final List<TripEvent> events;
  final double score;
  final Map<String, double> subScores;
  final List<String> scoreReasons;
  final bool trimPrivacy; // 默认 true：分享时截掉首尾
  final double riderBikeKg; // 骑行估算功率用
  final String weatherSummary; // 结束时天气一句话（分享卡用）
  // v0.1.2 社交骨架：视频路径、公开标记、本机点赞计数/是否已点赞。
  // 公开仅指本机标记 + 对外分享，不宣称有服务器社区。
  final List<String> videoPaths;
  final bool isPublic;
  final int likes;
  final bool liked;
  // v0.1.3 赛道模式：null/空 = 非赛道行程；lapsJson 为 Lap.toJson() 列表。
  final String? trackId;
  final String trackName;
  final bool isTrackMode;
  final List<Map<String, dynamic>> lapsJson;
  // 旧版手动标记仅作数据兼容：旧行程 JSON 的 'photos' 键仍可读取；
  // 新行程默认空列表，界面不再创建或展示这些标记。
  final List<PhotoPoint> photoPoints;

  /// OBD 实测采样（JSON 键 'obd'）：每秒一条
  /// {t, vKmh, rpm, thr, cool}，只存实测、绝不推算。
  /// 老行程缺键读空列表。复盘页 OBD 通道读它。
  final List<Map<String, dynamic>> obdSamples;
  // v1.2.0：绑定车辆 id（JSON 键 'vehicleId'）；缺键 = null =
  // 回退全局油耗/油价。排量/车重绝不参与油耗计算（见 vehicle_profile）。
  final String? vehicleId;
  final double? startFinishLat;
  final double? startFinishLon;
  // 高德第一批（纠偏 + 逆地理编码）：派生层单独存，绝不覆盖 points。
  // correctedPoints 为纠偏后轨迹（WGS-84 经纬度对列）；correctionStatus：
  // none=未尝试、pending=进行中、done=已完成、failed=失败、skipped=不适用
  // （骑行/赛道/境外/无 Key 时不纠偏）；startPlace/endPlace 为逆地理
  // 编码的中文短地名（空 = 未获取，界面回落坐标显示）。旧 JSON 缺键时
  // 读默认值，不破坏旧数据。
  final List<(double lat, double lon)> correctedPoints;
  final String correctionStatus;
  final String startPlace;
  final String endPlace;

  /// 赛道日节次号（JSON 键 'session'）：同一赛道同一自然日内从 1 递增，
  /// 由保存赛道行程时写入；旧行程缺键 = null，不补号、不推测。
  final int? sessionNo;
  const Trip({
    required this.id,
    required this.mode,
    required this.startMs,
    required this.endMs,
    required this.points,
    required this.events,
    required this.score,
    required this.subScores,
    required this.scoreReasons,
    this.trimPrivacy = true,
    this.riderBikeKg = 85,
    this.weatherSummary = '',
    this.videoPaths = const [],
    this.isPublic = false,
    this.likes = 0,
    this.liked = false,
    this.trackId,
    this.trackName = '',
    this.isTrackMode = false,
    this.lapsJson = const [],
    this.photoPoints = const [],
    this.obdSamples = const [],
    this.vehicleId,
    this.startFinishLat,
    this.startFinishLon,
    this.correctedPoints = const [],
    this.correctionStatus = 'none',
    this.startPlace = '',
    this.endPlace = '',
    this.sessionNo,
  });

  /// 复制并替换部分字段。所有改写行程的地方都必须走这里，
  /// 保证新增字段（如 obdSamples、起终点地名）不会在重建时被
  /// 静默丢掉。可空字段要置 null 时用对应的 clearXxx 标志。
  Trip copyWith({
    String? id,
    TripMode? mode,
    int? startMs,
    int? endMs,
    List<TrackPoint>? points,
    List<TripEvent>? events,
    double? score,
    Map<String, double>? subScores,
    List<String>? scoreReasons,
    bool? trimPrivacy,
    double? riderBikeKg,
    String? weatherSummary,
    List<String>? videoPaths,
    bool? isPublic,
    int? likes,
    bool? liked,
    String? trackId,
    bool clearTrackId = false,
    String? trackName,
    bool? isTrackMode,
    List<Map<String, dynamic>>? lapsJson,
    List<PhotoPoint>? photoPoints,
    List<Map<String, dynamic>>? obdSamples,
    String? vehicleId,
    bool clearVehicleId = false,
    double? startFinishLat,
    double? startFinishLon,
    bool clearStartFinish = false,
    List<(double lat, double lon)>? correctedPoints,
    String? correctionStatus,
    String? startPlace,
    String? endPlace,
    int? sessionNo,
    bool clearSessionNo = false,
  }) => Trip(
    id: id ?? this.id,
    mode: mode ?? this.mode,
    startMs: startMs ?? this.startMs,
    endMs: endMs ?? this.endMs,
    points: points ?? this.points,
    events: events ?? this.events,
    score: score ?? this.score,
    subScores: subScores ?? this.subScores,
    scoreReasons: scoreReasons ?? this.scoreReasons,
    trimPrivacy: trimPrivacy ?? this.trimPrivacy,
    riderBikeKg: riderBikeKg ?? this.riderBikeKg,
    weatherSummary: weatherSummary ?? this.weatherSummary,
    videoPaths: videoPaths ?? this.videoPaths,
    isPublic: isPublic ?? this.isPublic,
    likes: likes ?? this.likes,
    liked: liked ?? this.liked,
    trackId: clearTrackId ? null : (trackId ?? this.trackId),
    trackName: trackName ?? this.trackName,
    isTrackMode: isTrackMode ?? this.isTrackMode,
    lapsJson: lapsJson ?? this.lapsJson,
    photoPoints: photoPoints ?? this.photoPoints,
    obdSamples: obdSamples ?? this.obdSamples,
    vehicleId: clearVehicleId ? null : (vehicleId ?? this.vehicleId),
    startFinishLat: clearStartFinish
        ? null
        : (startFinishLat ?? this.startFinishLat),
    startFinishLon: clearStartFinish
        ? null
        : (startFinishLon ?? this.startFinishLon),
    correctedPoints: correctedPoints ?? this.correctedPoints,
    correctionStatus: correctionStatus ?? this.correctionStatus,
    startPlace: startPlace ?? this.startPlace,
    endPlace: endPlace ?? this.endPlace,
    sessionNo: clearSessionNo ? null : (sessionNo ?? this.sessionNo),
  );

  double get distanceM {
    var d = 0.0;
    for (var i = 1; i < points.length; i++) {
      d += haversineM(
        points[i - 1].lat,
        points[i - 1].lon,
        points[i].lat,
        points[i].lon,
      );
    }
    return d;
  }

  /// VBOX 口径里程（m）：对实测多普勒速度按时间积分，位置抖动不计入。
  /// 地图/显示仍用 [distanceM]（haversine）；圈距离、导出与跨圈对比
  /// 统一用本字段。无有效速度或数据异常时逐段回退 haversine，
  /// 见 [speedIntegratedDistances]。
  double get speedDistanceM {
    final d = speedIntegratedDistances(points);
    return d.isEmpty ? 0 : d.last;
  }

  double get maxSpeed => measuredPoints.isEmpty
      ? 0
      : measuredPoints.map((p) => p.speed).reduce(math.max);
  double get maxG => measuredPoints.isEmpty
      ? 0
      : measuredPoints.map((p) => p.combinedG).reduce(math.max);
  double get maxLean {
    var m = 0.0;
    for (final p in measuredPoints) {
      m = math.max(m, p.roll.abs());
    }
    return m;
  }

  /// 实测点（estimated=false）。maxSpeed / maxG / maxLean /
  /// climbM 与驾驶评分一律只看实测，推算点绝不参与。
  List<TrackPoint> get measuredPoints =>
      points.where((p) => !p.estimated).toList();

  /// 实测里程：只计两端都是实测点的段。
  double get measuredDistanceM {
    var d = 0.0;
    for (var i = 1; i < points.length; i++) {
      if (!points[i].estimated && !points[i - 1].estimated) {
        d += haversineM(
          points[i - 1].lat,
          points[i - 1].lon,
          points[i].lat,
          points[i].lon,
        );
      }
    }
    return d;
  }

  /// 行程总时长（毫秒）。
  int get durationMs => endMs - startMs;

  /// 行驶时长（毫秒）：只累计速度 ≥ 3.6 km/h 且间隔 ≤ 5 秒的实测段。
  /// 停车、等灯、休息不计入，与“行驶均速”同口径。
  int get movingDurationMs {
    var total = 0;
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1];
      final b = points[i];
      if (a.estimated || b.estimated) continue;
      final dt = b.timeMs - a.timeMs;
      if (dt <= 0 || dt > 5000) continue;
      if (a.speed >= 1.0 || b.speed >= 1.0) total += dt;
    }
    return total;
  }

  /// 行驶均速（km/h）：实测里程 ÷ 行驶时长。无行驶时间返回 null。
  double? get movingAverageSpeedKmh {
    final ms = movingDurationMs;
    if (ms <= 0) return null;
    return measuredDistanceM / 1000 / (ms / 3600000.0);
  }

  /// 总均速（km/h）：总里程 ÷ 总时长，含停车。无时长返回 null。
  double? get overallAverageSpeedKmh {
    if (durationMs <= 0) return null;
    return distanceM / 1000 / (durationMs / 3600000.0);
  }

  /// 推算里程：任一端是推算点的段。详情页与实测里程分开列。
  double get estimatedDistanceM {
    var d = 0.0;
    for (var i = 1; i < points.length; i++) {
      if (points[i].estimated || points[i - 1].estimated) {
        d += haversineM(
          points[i - 1].lat,
          points[i - 1].lon,
          points[i].lat,
          points[i].lon,
        );
      }
    }
    return d;
  }

  /// 累计爬升（去噪口径，v0.1.7 起取代原始逐点正差求和）：
  /// 只取 altValid 点，先 5 点滑动平均平滑，再按阈值分段累计
  /// （见 thresholdClimbM）。旧口径会把 GPS 垂直抖动与“手机 GPS
  /// 有海拔 → 旧外接点占位 0 → 手机 GPS”的人为跳变全算成爬升。
  double get climbM {
    final valid = points
        .where((p) => p.altValid && !p.estimated)
        .map((p) => p.alt)
        .toList();
    return thresholdClimbM(smoothAltitudes(valid));
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'mode': mode.name,
    'start': startMs,
    'end': endMs,
    'score': score,
    'sub': subScores,
    'reasons': scoreReasons,
    'trim': trimPrivacy,
    'kg': riderBikeKg,
    'weather': weatherSummary,
    'videos': videoPaths,
    'pub': isPublic,
    'likes': likes,
    'liked': liked,
    'trackId': trackId,
    'trackName': trackName,
    'trackMode': isTrackMode,
    'laps': lapsJson,
    'photos': photoPoints.map((p) => p.toJson()).toList(),
    'obd': obdSamples,
    'vehicleId': vehicleId,
    'sfLat': startFinishLat,
    'sfLon': startFinishLon,
    'corrPts': correctedPoints.map((p) => [p.$1, p.$2]).toList(),
    'corrStatus': correctionStatus,
    'startPlace': startPlace,
    'endPlace': endPlace,
    'session': sessionNo,
    'points': points.map((p) => p.toJson()).toList(),
    'events': events.map((e) => e.toJson()).toList(),
  };
  static Trip fromJson(Map<String, dynamic> j) => Trip(
    id: j['id'] as String,
    mode: TripModeLabel.fromKey(j['mode'] as String),
    startMs: (j['start'] as num).toInt(),
    endMs: (j['end'] as num).toInt(),
    score: (j['score'] as num?)?.toDouble() ?? 0,
    subScores: ((j['sub'] as Map?) ?? {}).map(
      (k, v) => MapEntry(k.toString(), (v as num).toDouble()),
    ),
    scoreReasons: ((j['reasons'] as List?) ?? [])
        .map((e) => e.toString())
        .toList(),
    trimPrivacy: (j['trim'] as bool?) ?? true,
    riderBikeKg: (j['kg'] as num?)?.toDouble() ?? 85,
    weatherSummary: (j['weather'] as String?) ?? '',
    videoPaths: ((j['videos'] as List?) ?? [])
        .map((e) => e.toString())
        .toList(),
    trackId: j['trackId'] as String?,
    trackName: (j['trackName'] as String?) ?? '',
    isTrackMode: (j['trackMode'] as bool?) ?? false,
    lapsJson: ((j['laps'] as List?) ?? [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList(),
    photoPoints: ((j['photos'] as List?) ?? [])
        .map((e) => PhotoPoint.fromJson(e as Map<String, dynamic>))
        .toList(),
    obdSamples: ((j['obd'] as List?) ?? [])
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList(),
    vehicleId: j['vehicleId'] as String?,
    startFinishLat: (j['sfLat'] as num?)?.toDouble(),
    startFinishLon: (j['sfLon'] as num?)?.toDouble(),
    correctedPoints: ((j['corrPts'] as List?) ?? []).map((e) {
      final pair = e as List;
      return ((pair[0] as num).toDouble(), (pair[1] as num).toDouble());
    }).toList(),
    correctionStatus: (j['corrStatus'] as String?) ?? 'none',
    startPlace: (j['startPlace'] as String?) ?? '',
    endPlace: (j['endPlace'] as String?) ?? '',
    sessionNo: (j['session'] as num?)?.toInt(),
    isPublic: (j['pub'] as bool?) ?? false,
    likes: (j['likes'] as num?)?.toInt() ?? 0,
    liked: (j['liked'] as bool?) ?? false,
    points: ((j['points'] as List?) ?? [])
        .map((e) => TrackPoint.fromJson(e as Map<String, dynamic>))
        .toList(),
    events: ((j['events'] as List?) ?? [])
        .map((e) => TripEvent.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

double haversineM(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  final dLat = _rad(lat2 - lat1), dLon = _rad(lon2 - lon1);
  final a =
      math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(_rad(lat1)) *
          math.cos(_rad(lat2)) *
          math.sin(dLon / 2) *
          math.sin(dLon / 2);
  return 2 * r * math.asin(math.sqrt(a));
}

double _rad(double d) => d * math.pi / 180;

/// OSM 路网宽度解析（纯函数）。
/// 回落顺序：显式 width 标签 → lanes × 3.5m → 按 highway 等级的经验值。
/// 返回 0 表示"未知"：调用方必须回退旧的中心线行为，绝不编造路面。
final RegExp _roadWidthTagPattern = RegExp(r'^(\d+(?:\.\d+)?)\s*(?:m|meter|meters|metre|metres)?$');

double resolveRoadWidthM({
  String? widthTag,
  int lanes = 0,
  String highway = '',
}) {
  final tag = (widthTag ?? '').trim().toLowerCase();
  if (tag.isNotEmpty) {
    final m = _roadWidthTagPattern.firstMatch(tag);
    if (m != null) {
      final v = double.tryParse(m.group(1) ?? '');
      if (v != null && v >= 2 && v <= 60) return v;
    }
  }
  if (lanes > 0 && lanes <= 20) {
    final v = lanes * 3.5;
    if (v >= 2 && v <= 60) return v;
  }
  // 经验值只覆盖明确的可行驶等级；空 highway（旧缓存 / OSM API
  // 兜底解析）返回 0，让上层回退旧贴路逻辑，不猜。
  switch (highway) {
    case 'motorway':
    case 'motorway_link':
    case 'trunk':
    case 'trunk_link':
      return 14;
    case 'primary':
    case 'primary_link':
      return 12;
    case 'secondary':
    case 'secondary_link':
      return 10;
    case 'tertiary':
    case 'tertiary_link':
      return 9;
    case 'unclassified':
    case 'residential':
    case 'living_street':
    case 'road':
      return 7;
    default:
      return 0;
  }
}

/// 行程保存的最低行进里程（米）：误触 / 原地未移动一律不落盘。
/// 街道与赛道共用同一门槛，避免两套口径。
const double kMinSaveDistanceM = 20.0;

/// 轨迹累计里程，与 [Trip.distanceM] 同一口径（逐点 haversine 累加）。
/// 保存前的“距离不足”判定与落盘后的行程里程必须一致，不能用别的算法。
double trackDistanceM(List<TrackPoint> points) {
  var d = 0.0;
  for (var i = 1; i < points.length; i++) {
    d += haversineM(
      points[i - 1].lat,
      points[i - 1].lon,
      points[i].lat,
      points[i].lon,
    );
  }
  return d;
}

/// 累计距离序列（m，首点 0），与 VBOX 距离口径一致：
/// 对多普勒对地速度用梯形积分 `((v0+v1)/2)·Δt`，而不是逐点 haversine。
/// 位置抖动（隧道多路径 / 静止漂点）不会虚增里程，这是 VBOX 0.05%
/// 距离精度的核心；我们只做到“同口径”，不标称同精度。
///
/// 以下情况逐段回退 haversine，绝不把推算/异常数据伪装成实测积分：
/// - 间隔 ≤ 0 或 > 5s（暂停后恢复、丢点补段）；
/// - 任一端是推算点；
/// - 速度或速度精度数据无效；
/// - 积分值远小于位置位移（< 20%，且位移 > 100m）：速度明显不可信，
///   典型是定位跳点或速度与轨迹不同源，回退位移以防里程被低估。
///
/// 无数据时返回空表（调用方按 0 处理）。
List<double> speedIntegratedDistances(List<TrackPoint> points) {
  if (points.isEmpty) return const [];
  final out = <double>[0.0];
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1];
    final b = points[i];
    final h = haversineM(a.lat, a.lon, b.lat, b.lon);
    final dt = b.timeMs - a.timeMs;
    double? seg;
    if (dt > 0 &&
        dt <= 5000 &&
        !a.estimated &&
        !b.estimated &&
        a.speed.isFinite &&
        b.speed.isFinite) {
      final integral = (a.speed + b.speed) * 0.5 * dt / 1000.0;
      // 积分值与位移同一量级才采信积分。位移远大于积分说明速度数据
      // 缺失/异常（如旧行程只有位置没有速度），回退位置位移；
      // 积分远大于位移则相信速度——定位丢点时位置不动但速度仍有效。
      if (integral >= 0 && !(h > 100 && integral < h * 0.2)) {
        seg = integral;
      }
    }
    out.add(out.last + (seg ?? h));
  }
  return out;
}

/// 海拔平滑：居中 5 点滑动平均（1Hz 采样 ≈ 5 秒窗口），边缘窗口
/// 缩小。只压单点毛刺，不改变趋势；剖面图与爬升共用同一序列，
/// 图上峰值与统计数字一致。调用方须先过滤掉 altValid=false 的点。
List<double> smoothAltitudes(List<double> values, {int window = 5}) {
  if (values.length < 2) return List<double>.from(values);
  final half = window ~/ 2;
  final out = <double>[];
  for (var i = 0; i < values.length; i++) {
    var sum = 0.0;
    var n = 0;
    for (var k = i - half; k <= i + half; k++) {
      if (k >= 0 && k < values.length) {
        sum += values[k];
        n++;
      }
    }
    out.add(sum / n);
  }
  return out;
}

/// 阈值累计爬升：把平滑序列切成上升段 / 下降段，只累计总上升量
/// ≥ [thresholdM] 的上升段；不足阈值的起伏视为 GPS 抖动丢弃。
/// 阈值 3.0 米：消费级 GPS 垂直误差常在数米量级，平路 1Hz 抖动
/// 的单段起伏多在 3 米内；代价是真实小起伏（< 3 米的坡）也会被
/// 丢弃，累计值是保守下限，不是精确爬升。下降段不计入、不抵扣。
double thresholdClimbM(List<double> smoothed, {double thresholdM = 3.0}) {
  if (smoothed.length < 2) return 0;
  var climb = 0.0;
  var runStart = smoothed[0];
  var runPeak = smoothed[0];
  var rising = false;
  for (var i = 1; i < smoothed.length; i++) {
    final v = smoothed[i];
    if (v > smoothed[i - 1]) {
      if (!rising) {
        runStart = smoothed[i - 1];
        runPeak = v;
        rising = true;
      } else if (v > runPeak) {
        runPeak = v;
      }
    } else if (v < smoothed[i - 1] && rising) {
      if (runPeak - runStart >= thresholdM) climb += runPeak - runStart;
      rising = false;
    }
  }
  if (rising && runPeak - runStart >= thresholdM) climb += runPeak - runStart;
  return climb;
}

/// 骑行估算功率（明确标注“估算”，不是实测）。
/// 模型：空气阻力 + 滚动阻力 + 坡度做功，除以传动效率。
double estimatePowerW(double speedMs, double slope, double massKg) {
  const rho = 1.225, cdA = 0.32, crr = 0.004, g = 9.81;
  final v = speedMs;
  final p =
      0.5 * rho * cdA * v * v * v +
      crr * massKg * g * v +
      massKg * g * v * slope;
  return (p / 0.97).clamp(0, 2000).toDouble();
}
