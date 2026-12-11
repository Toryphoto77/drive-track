import 'crash_log.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'atomic_file.dart';
import 'gps_source.dart';
import 'index_cache.dart';
import 'models.dart';
import 'logic.dart';
import 'track_sector_auto.dart';
import 'track_sector_evidence.dart';
import 'native.dart';
import 'photo_points.dart';
import 'public_trip.dart';
import 'trip_storage.dart';
import 'track_timing.dart';
import 'vehicle_profile.dart';
import 'video_lap_link.dart';

/// XML 文本节点转义：赛道名 / 模式名进入 GPX 前必须转义。
String _xmlEscape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

/// RFC 4180 单格转义：含逗号 / 引号 / 换行时用双引号包裹并双写引号。
String _csvCell(Object? value) {
  if (value == null) return '';
  final s = value.toString();
  if (!s.contains(',') &&
      !s.contains('"') &&
      !s.contains('\n') &&
      !s.contains('\r')) {
    return s;
  }
  return '"${s.replaceAll('"', '""')}"';
}

class TripMeta {
  final String id;
  final TripMode mode;
  final int startMs, endMs;
  final double distanceM, score;
  final bool demo;
  final bool isPublic;
  final int likes;
  // v1.8.7：索引里保留视频路径与本机点赞标记，动态页卡片直接读索引，
  // 不必为了缩略图全量反序列化行程；旧索引缺键时回退空 / false。
  final List<String> videoPaths;
  final bool liked;
  // v1.2.0：赛道 / 车辆绑定（JSON 键见 toJson）。旧索引缺这些键时
  // fromJson 回退为街道 / 未绑定；真正的旧数据回填见
  // migrateIndexTrackFields（读不到时回退全量加载 Trip 判断）。
  final bool isTrackMode;
  final String? trackId;
  final String trackName;
  final String? vehicleId;
  // 高德逆地理编码的起终点中文短地名（空 = 未获取，列表回落日期显示）。
  final String startPlace;
  final String endPlace;
  // v1.2.16：GPS 来源（JSON 键 'gps'，存 enum name）。只在保存新
  // 行程时由轨迹点 provider 统计后写入；旧索引缺键时 fromJson 回退
  // unknown，不回填、不编造来源。
  final GpsSource gpsSource;

  /// 赛道日节次号（JSON 键 'session'）；旧索引缺键 = null。
  final int? sessionNo;
  const TripMeta(
    this.id,
    this.mode,
    this.startMs,
    this.endMs,
    this.distanceM,
    this.score,
    this.demo, {
    this.isPublic = false,
    this.likes = 0,
    this.videoPaths = const [],
    this.liked = false,
    this.isTrackMode = false,
    this.trackId,
    this.trackName = '',
    this.vehicleId,
    this.startPlace = '',
    this.endPlace = '',
    this.gpsSource = GpsSource.unknown,
    this.sessionNo,
  });
  Map<String, dynamic> toJson() => {
    'id': id,
    'mode': mode.name,
    'start': startMs,
    'end': endMs,
    'dist': distanceM,
    'score': score,
    'demo': demo,
    'pub': isPublic,
    'likes': likes,
    'videos': videoPaths,
    'liked': liked,
    'trackMode': isTrackMode,
    'trackId': trackId,
    'trackName': trackName,
    'vehicleId': vehicleId,
    'startPlace': startPlace,
    'endPlace': endPlace,
    'gps': gpsSource.name,
    'session': sessionNo,
  };

  /// 复制并替换部分字段（改写索引条目一律走这里，不丢字段）。
  TripMeta copyWith({
    TripMode? mode,
    int? startMs,
    int? endMs,
    double? distanceM,
    double? score,
    bool? demo,
    bool? isPublic,
    int? likes,
    List<String>? videoPaths,
    bool? liked,
    bool? isTrackMode,
    String? trackId,
    bool clearTrackId = false,
    String? trackName,
    String? vehicleId,
    bool clearVehicleId = false,
    String? startPlace,
    String? endPlace,
    GpsSource? gpsSource,
    int? sessionNo,
  }) => TripMeta(
    id,
    mode ?? this.mode,
    startMs ?? this.startMs,
    endMs ?? this.endMs,
    distanceM ?? this.distanceM,
    score ?? this.score,
    demo ?? this.demo,
    isPublic: isPublic ?? this.isPublic,
    likes: likes ?? this.likes,
    videoPaths: videoPaths ?? this.videoPaths,
    liked: liked ?? this.liked,
    isTrackMode: isTrackMode ?? this.isTrackMode,
    trackId: clearTrackId ? null : (trackId ?? this.trackId),
    trackName: trackName ?? this.trackName,
    vehicleId: clearVehicleId ? null : (vehicleId ?? this.vehicleId),
    startPlace: startPlace ?? this.startPlace,
    endPlace: endPlace ?? this.endPlace,
    gpsSource: gpsSource ?? this.gpsSource,
    sessionNo: sessionNo ?? this.sessionNo,
  );

  /// 由完整行程重建索引条目（索引损坏 / 丢失时的恢复用）。
  static TripMeta fromTrip(Trip t) => TripMeta(
    t.id,
    t.mode,
    t.startMs,
    t.endMs,
    t.distanceM,
    t.score,
    t.id.startsWith('demo-'),
    isPublic: t.isPublic,
    likes: t.likes,
    videoPaths: t.videoPaths,
    liked: t.liked,
    isTrackMode: t.isTrackMode,
    trackId: t.trackId,
    trackName: t.trackName,
    vehicleId: t.vehicleId,
    startPlace: t.startPlace,
    endPlace: t.endPlace,
    gpsSource: classifyGpsSource(t.points.map((p) => p.provider)),
    sessionNo: t.sessionNo,
  );

  static TripMeta fromJson(Map<String, dynamic> j) => TripMeta(
    j['id'] as String,
    TripModeLabel.fromKey(j['mode'] as String),
    (j['start'] as num).toInt(),
    (j['end'] as num).toInt(),
    (j['dist'] as num?)?.toDouble() ?? 0,
    (j['score'] as num?)?.toDouble() ?? 0,
    (j['demo'] as bool?) ?? false,
    isPublic: (j['pub'] as bool?) ?? false,
    likes: (j['likes'] as num?)?.toInt() ?? 0,
    videoPaths: ((j['videos'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList(),
    liked: (j['liked'] as bool?) ?? false,
    isTrackMode: (j['trackMode'] as bool?) ?? false,
    trackId: j['trackId'] as String?,
    trackName: (j['trackName'] as String?) ?? '',
    vehicleId: j['vehicleId'] as String?,
    startPlace: (j['startPlace'] as String?) ?? '',
    endPlace: (j['endPlace'] as String?) ?? '',
    gpsSource: GpsSourceLabel.fromKey(j['gps'] as String?),
    sessionNo: (j['session'] as num?)?.toInt(),
  );
}

/// 点 [i] 的气压垂直速度（km/h）。
///
/// 用前后各一点的中心差分，气压比经国际标准大气公式换成相对高度差，
/// 不依赖开机零点，也不受天气缓变影响。气压缺失时回落融合高度的
/// 时间差分（仅当 altValid），都没有时返回 0——这里是“没有数据写 0”，
/// 不是假装测到了 0 垂直速度。
double _vboVerticalSpeedKmh(List<TrackPoint> pts, int i) {
  if (pts.isEmpty) return 0;
  final a = pts[i > 0 ? i - 1 : 0];
  final b = pts[i + 1 < pts.length ? i + 1 : i];
  final dt = (b.timeMs - a.timeMs) / 1000.0;
  if (dt <= 0 || dt > 5) return 0;
  final pa = a.pressureHpa;
  final pb = b.pressureHpa;
  if (pa > 0 && pb > 0 && pa.isFinite && pb.isFinite) {
    // h2-h1 = 44330·(1-(p2/p1)^0.190263)，标准大气近似。
    final ratio = (pb / pa).clamp(0.5, 2.0);
    final dh = 44330.0 * (1 - math.pow(ratio, 0.190263));
    return (dh / dt * 3.6).clamp(-200.0, 200.0);
  }
  if (a.altValid && b.altValid) {
    return (((b.alt - a.alt) / dt) * 3.6).clamp(-200.0, 200.0);
  }
  return 0;
}

/// 把「点 + 行进方向切线」变成 Racelogic `[laptiming]` 的一行门。
/// 门由两点确定：中心线点 + 沿切线反方向约 10m 的点，
/// CT 据此生成与行进方向垂直的计时线。
String _vboGateLine(
  String kind,
  double lat,
  double lon,
  TrackDirection tangent,
  String label, {
  required String Function(double, int, {bool reverseSign}) dmm,
}) {
  const backM = 10.0;
  final cosLat = math.cos(lat * math.pi / 180.0);
  final backLat = lat - tangent.north * backM / 110540.0;
  final backLon = lon - tangent.east * backM / (cosLat * 111320.0);
  return '$kind ${dmm(lon, 3, reverseSign: true)} ${dmm(lat, 2)} '
      '${dmm(backLon, 3, reverseSign: true)} ${dmm(backLat, 2)} ¬ $label';
}

/// 写入 VBO 的 Split 门。优先用赛道库里已审核的门；没有时用多圈实测
/// 速度峰聚类自动生成。街道行程不写分段门。
List<String> _vboSplitLines(Trip trip, List<TrackPoint> pts) {
  if (!trip.isTrackMode || pts.length < 30) return const [];

  final resolved = resolveSectorData(
    trip.trackId ?? '',
    SectorEvidenceService.instance.cached,
  );
  final stored = resolved.gates.where((g) => g.kind == 'split').toList();
  if (stored.isNotEmpty) {
    return stored
        .map(
          (g) => _vboGateLine(
            'Split',
            g.point.lat,
            g.point.lon,
            g.tangent,
            g.label,
            dmm: _vboDmm,
          ),
        )
        .toList(growable: false);
  }

  var laps = trip.lapsJson.map(Lap.fromJson).toList();
  // 没有圈速但轨迹是闭合环线时，把整段当一圈找速度峰：
  // Max-Speed 点只依赖速度曲线，不依赖圈号，仍可给出可用分段。
  if (laps.isEmpty) {
    laps = [
      Lap(
        number: 1,
        startMs: pts.first.timeMs,
        endMs: pts.last.timeMs,
        durationMs: pts.last.timeMs - pts.first.timeMs,
        pausedMs: 0,
        dwellNotCounted: false,
        sectorsMs: const [],
      ),
    ];
  }
  final auto = autoMaxSpeedSplits(pts, laps: laps);
  if (auto == null) return const [];
  return auto.gates
      .map(
        (g) => _vboGateLine(
          'Split',
          g.point.lat,
          g.point.lon,
          g.tangent,
          g.label,
          dmm: _vboDmm,
        ),
      )
      .toList(growable: false);
}

/// VBO 度分格式化（经度反向半球），供门与数据列共用。
String _vboDmm(double v, int degWidth, {bool reverseSign = false}) {
  final deg = v.abs().floor();
  final min = (v.abs() - deg) * 60;
  final m = min.toStringAsFixed(6).padLeft(9, '0');
  final negative = reverseSign ? v > 0 : v < 0;
  return '${negative ? '-' : '+'}${deg.toString().padLeft(degWidth, '0')}$m';
}

/// VBO 起终点门：返回 [中心纬度, 中心经度, 后向纬度, 后向经度]。
/// Racelogic 的 [laptiming] 门由两个点确定：中心线点 + 约 10 个采样前
/// 的位置，CT 会在中心线点生成一条与行驶方向垂直的门。这里只从真实
/// 轨迹推导，不虚构赛道轮廓。
List<double>? _vboGateFromIndices(
  List<TrackPoint> pts,
  int center,
  int back,
) {
  if (pts.isEmpty || center < 0 || center >= pts.length) return null;
  if (back < 0 || back >= pts.length || back == center) return null;

  double meanLat(int a, int b) {
    var sum = 0.0;
    var n = 0;
    for (var i = a; i <= b && i < pts.length; i++) {
      if (i < 0) continue;
      sum += pts[i].lat;
      n++;
    }
    return n == 0 ? pts[center].lat : sum / n;
  }

  double meanLon(int a, int b) {
    var sum = 0.0;
    var n = 0;
    for (var i = a; i <= b && i < pts.length; i++) {
      if (i < 0) continue;
      sum += pts[i].lon;
      n++;
    }
    return n == 0 ? pts[center].lon : sum / n;
  }

  // 单点低速时坐标抖动大，取中心附近与约 10 点前的均值稳定门方向。
  final lat = meanLat(center - 2, center + 2);
  final lon = meanLon(center - 2, center + 2);
  final backLat = meanLat(back - 2, back + 2);
  final backLon = meanLon(back - 2, back + 2);
  if ((lat - backLat).abs() + (lon - backLon).abs() < 1e-9) return null;
  return [lat, lon, backLat, backLon];
}

/// 优先用 APP 自己判定的第一圈起点生成门。
List<double>? _vboGateFromLap(Trip trip, List<TrackPoint> pts) {
  if (trip.lapsJson.isEmpty || pts.isEmpty) return null;
  final startMs = Lap.fromJson(trip.lapsJson.first).startMs;
  var best = -1;
  var bestDiff = 1 << 62;
  for (var i = 0; i < pts.length; i++) {
    final diff = (pts[i].timeMs - startMs).abs();
    if (diff < bestDiff) {
      bestDiff = diff;
      best = i;
    }
  }
  if (best < 1 || bestDiff > 3000) return null;
  return _vboGateFromIndices(pts, best, best - 10);
}

/// 无圈速数据时，只在“真实闭合环线”上推导一个起终点门：
/// 要求轨迹至少 500m、有两个相隔 25% 以上的采样点回到 20m 内，且候选门
/// 必须能把整条轨迹切成至少两圈（而不是在掉头/慢速抖动处乱切）。
/// 街道点到点行程不会被误加门。
List<double>? _vboGateFromClosedLoop(List<TrackPoint> pts) {
  final n = pts.length;
  if (n < 120) return null;
  const latM = 110540.0;
  final cosLat = math.cos(pts.first.lat * math.pi / 180.0) * 111320.0;
  final xs = List<double>.generate(n, (i) => pts[i].lon * cosLat);
  final ys = List<double>.generate(n, (i) => pts[i].lat * latM);

  var total = 0.0;
  for (var i = 1; i < n; i++) {
    final dx = xs[i] - xs[i - 1];
    final dy = ys[i] - ys[i - 1];
    total += math.sqrt(dx * dx + dy * dy);
  }
  if (total < 500) return null;

  final minSep = (n * 0.25).round();
  if (minSep < 30) return null;
  final step = math.max(1, n ~/ 1500);

  // 先按“回到同一点”的距离筛候选，优先看最接近的；再用整条轨迹的
  // 穿越次数淘汰掉头/停车抖动点。真实两圈赛道会得到恰好 2 次穿越。
  final candidates = <List<double>>[];
  for (var i = 0; i < n - minSep; i += step) {
    if (pts[i].speed < 5) continue;
    for (var j = i + minSep; j < n; j += step) {
      if (pts[j].speed < 5) continue;
      final dx = xs[j] - xs[i];
      final dy = ys[j] - ys[i];
      final d = math.sqrt(dx * dx + dy * dy);
      if (d <= 20) candidates.add([d, i.toDouble(), j.toDouble()]);
    }
  }
  if (candidates.isEmpty) return null;
  candidates.sort((a, b) => a[0].compareTo(b[0]));

  double meanX(int a, int b) {
    var sum = 0.0;
    var count = 0;
    for (var k = a; k <= b; k++) {
      if (k < 0 || k >= n) continue;
      sum += xs[k];
      count++;
    }
    return count == 0 ? 0.0 : sum / count;
  }

  double meanY(int a, int b) {
    var sum = 0.0;
    var count = 0;
    for (var k = a; k <= b; k++) {
      if (k < 0 || k >= n) continue;
      sum += ys[k];
      count++;
    }
    return count == 0 ? 0.0 : sum / count;
  }

  List<double>? bestGate;
  var bestCrossings = 1 << 30;
  var bestDistance = double.infinity;
  for (final c in candidates.take(400)) {
    final j = c[2].toInt();
    final cx = meanX(j - 2, j + 2);
    final cy = meanY(j - 2, j + 2);
    final bx = meanX(j - 12, j - 8);
    final by = meanY(j - 12, j - 8);
    if (math.sqrt((cx - bx) * (cx - bx) + (cy - by) * (cy - by)) < 1) {
      continue;
    }
    var crossings = 0;
    for (var k = 1; k < n; k++) {
      final s0 = (bx - cx) * (ys[k - 1] - cy) - (by - cy) * (xs[k - 1] - cx);
      final s1 = (bx - cx) * (ys[k] - cy) - (by - cy) * (xs[k] - cx);
      if (s0 * s1 < 0) crossings++;
    }
    if (crossings < 2) continue;
    if (crossings < bestCrossings ||
        (crossings == bestCrossings && c[0] < bestDistance)) {
      bestCrossings = crossings;
      bestDistance = c[0];
      bestGate = [cy / latM, cx / cosLat, by / latM, bx / cosLat];
    }
  }
  return bestGate;
}

class Store {
  String _dir = '';
  Future<void> init() async {
    _dir = await Native.getFilesDir();
  }

  /// 行程索引内存缓存（v1.9.0-test11）。
  /// 所有索引写经 [_saveIndex] 同步刷新，写操作在 [_mutex] 内串行。
  final IndexCache<TripMeta> _indexCache = IndexCache<TripMeta>();

  /// 旧版事件标记相册保存：兼容旧 main.dart 调用，实际已禁用。
  Future<({Trip? trip, bool truncated})> updateTripPhotoPointsChecked(
    String id,
    List<PhotoPoint> pts,
  ) async {
    return (trip: null, truncated: false);
  }

  String get dir => _dir;
  Future<String> cacheDir() => Native.getCacheDir();

  /// 索引 / 行程文件的改写全部串行执行（见 [AsyncMutex]），避免
  /// 后台纠偏与用户操作交错时互相覆盖。
  final AsyncMutex _mutex = AsyncMutex();

  String get _indexPath => '$_dir/trips_index.json';

  /// 读行程索引。索引缺失但磁盘上有行程文件、或索引 JSON 损坏时，
  /// 从 trip_*.json 重建索引（损坏的旧索引改名留底，不删任何行程文件），
  /// 而不是返回空列表——否则下一次保存会把只剩一条的索引写回去，
  /// 之前的行程在列表里全部“消失”。
  /// 索引文件指纹（size|mtime）。用于让内存缓存感知外部改动，
  /// 微秒级 stat，比读盘 + jsonDecode 便宜得多。
  Future<String> _indexFingerprint() async {
    final f = File(_indexPath);
    try {
      if (!await f.exists()) return 'missing';
      final st = await f.stat();
      return '${st.size}|${st.modified.microsecondsSinceEpoch}';
    } catch (_) {
      return 'stat-failed';
    }
  }

  Future<List<TripMeta>> loadIndex() async {
    // v1.9.0-test11：命中内存缓存直接返回副本（调用方会原地改列表）。
    // 但先用文件 stat 指纹校验——若索引文件被外部改动（另一个进程、
    // 用户手改、测试模拟写一半被杀），指纹变化会让缓存失效并重读，
    // 保证"损坏索引 self-heal"能力不被缓存破坏。
    final fingerprint = await _indexFingerprint();
    final cached = _indexCache.read(_dir, fingerprint);
    if (cached != null) return cached;
    final f = File(_indexPath);
    if (await f.exists()) {
      try {
        final list = jsonDecode(await f.readAsString()) as List;
        final metas = list
            .map((e) => TripMeta.fromJson(e as Map<String, dynamic>))
            .toList();
        _indexCache.write(_dir, metas, fingerprint);
        return metas;
      } catch (_) {
        try {
          await f.rename(
            '$_dir/trips_index.corrupt-${DateTime.now().millisecondsSinceEpoch}.json',
          );
        } catch (e, st) {
          CrashLog.ignore(e, st);
        }
        return _rebuildIndexFromTripFiles();
      }
    }
    return _rebuildIndexFromTripFiles();
  }

  Future<List<TripMeta>> _rebuildIndexFromTripFiles() async {
    final metas = <TripMeta>[];
    try {
      final dir = Directory(_dir);
      if (!await dir.exists()) {
        _indexCache.invalidate(); // 空/异常路径不缓存，保持 self-heal 能力
        return metas;
      }
      final re = RegExp(r'^trip_(.+)\.json$');
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.last;
        final m = re.firstMatch(name);
        if (m == null) continue;
        final t = await loadTrip(m.group(1)!);
        if (t != null) metas.add(TripMeta.fromTrip(t));
      }
    } catch (_) {
      _indexCache.invalidate();
      return metas;
    }
    if (metas.isEmpty) {
      _indexCache.invalidate();
      return metas;
    }
    metas.sort((x, y) => y.startMs.compareTo(x.startMs));
    try {
      await _saveIndex(metas);
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
    return metas;
  }

  Future<void> _saveIndex(List<TripMeta> metas) async {
    await writeStringAtomic(
      _indexPath,
      jsonEncode(metas.map((m) => m.toJson()).toList()),
    );
    // 写盘成功后同步内存缓存（存副本 + 新指纹，防入参之后被改动）。
    final fp = await _indexFingerprint();
    _indexCache.write(_dir, metas, fp);
  }

  Future<void> _writeTrip(Trip trip) => encodeTripForDisk(_dir, trip);

  Future<Trip?> loadTrip(String id) => decodeTripFromDisk(_dir, id);

  Future<Trip> saveTrip(
    TripMode mode,
    int startMs,
    int endMs,
    List<TrackPoint> points, {
    bool demo = false,
    double riderKg = 85,
    bool trim = true,
    String weatherSummary = '',
    List<String> videoPaths = const [],
    String? trackId,
    String trackName = '',
    bool isTrackMode = false,
    List<Map<String, dynamic>> lapsJson = const [],
    List<PhotoPoint> photoPoints = const [],
    List<Map<String, dynamic>> obdSamples = const [],
    double? startFinishLat,
    double? startFinishLon,
    String? vehicleId,
    int? sessionNo,
  }) async {
    // 评分与事件检测只看实测点：推算点绝不参与（速度/G/压弯角
    // 都是补出来的，拿来评分等于给假数据打分）。
    final measured = points.where((p) => !p.estimated).toList();
    final events = detectEvents(measured, mode);
    final sc = isTrackMode
        ? ScoreResult(0, {'圈速稳定性': 0.0}, ['赛道模式不评分'])
        : scoreTrip(mode, measured, events);
    final id = '${demo ? 'demo-' : ''}${DateTime.now().millisecondsSinceEpoch}';
    // 兼容旧草稿恢复：旧手动标记仍沿用前 50 条的落盘上限；
    // 新录制不再传入手动标记。
    final cappedPhotoPoints = photoPoints.length > kMaxPhotoPointsPerTrip
        ? photoPoints.sublist(0, kMaxPhotoPointsPerTrip)
        : photoPoints;
    final trip = Trip(
      id: id,
      mode: mode,
      startMs: startMs,
      endMs: endMs,
      points: points,
      events: events,
      score: sc.total,
      subScores: sc.sub,
      scoreReasons: sc.reasons,
      trimPrivacy: trim,
      riderBikeKg: riderKg,
      weatherSummary: weatherSummary,
      videoPaths: videoPaths,
      trackId: trackId,
      trackName: trackName,
      isTrackMode: isTrackMode,
      lapsJson: lapsJson,
      photoPoints: cappedPhotoPoints,
      vehicleId: vehicleId,
      obdSamples: obdSamples,
      startFinishLat: startFinishLat,
      startFinishLon: startFinishLon,
      sessionNo: sessionNo,
    );
    // v1.2.16：GPS 来源由本次轨迹点的 provider 统计后存入索引；
    // 老行程不回填（索引缺 'gps' 键时读作 unknown）。
    final gpsSource = classifyGpsSource(points.map((p) => p.provider));
    return _mutex.run(() async {
      await _writeTrip(trip);
      final metas = await loadIndex();
      metas.removeWhere((m) => m.id == id); // 索引刚从行程文件重建时可能已含本条
      metas.insert(
        0,
        TripMeta(
          id,
          mode,
          startMs,
          endMs,
          trip.distanceM,
          sc.total,
          demo,
          isTrackMode: isTrackMode,
          trackId: trackId,
          trackName: trackName,
          vehicleId: vehicleId,
          gpsSource: gpsSource,
          sessionNo: sessionNo,
        ),
      );
      await _saveIndex(metas);
      return trip;
    });
  }

  /// 旧索引迁移：只对索引 JSON 里既无 'trackMode' 又无 'trackId' 键
  /// 的条目回退全量加载对应 Trip 文件，用 Trip 的真实字段回填
  /// isTrackMode/trackId/trackName/vehicleId；其余条目原样保留，
  /// 不丢旧数据。回填后把索引写回（一次性），返回回填后的列表。
  /// 任一步失败时回退到普通 loadIndex，不抛错、不丢索引。
  Future<List<TripMeta>> migrateIndexTrackFields() =>
      _mutex.run(_migrateIndexTrackFields);

  Future<List<TripMeta>> _migrateIndexTrackFields() async {
    try {
      final f = File(_indexPath);
      if (!await f.exists()) return await loadIndex(); // 索引丢失时从行程文件重建
      final raw = jsonDecode(await f.readAsString()) as List;
      var changed = false;
      final metas = <TripMeta>[];
      for (final e in raw) {
        final j = e as Map<String, dynamic>;
        var meta = TripMeta.fromJson(j);
        if (!j.containsKey('trackMode') && !j.containsKey('trackId')) {
          final t = await loadTrip(meta.id);
          if (t != null) {
            meta = TripMeta(
              meta.id,
              meta.mode,
              meta.startMs,
              meta.endMs,
              meta.distanceM,
              meta.score,
              meta.demo,
              isPublic: meta.isPublic,
              likes: meta.likes,
              isTrackMode: t.isTrackMode,
              trackId: t.trackId,
              trackName: t.trackName,
              vehicleId: t.vehicleId,
              startPlace: meta.startPlace,
              endPlace: meta.endPlace,
              gpsSource: meta.gpsSource,
              sessionNo: meta.sessionNo ?? t.sessionNo,
            );
            changed = true;
          }
        }
        metas.add(meta);
      }
      if (changed) await _saveIndex(metas);
      return metas;
    } catch (_) {
      return loadIndex();
    }
  }

  /// 改写行程的公开/点赞字段（本机 JSON，不走服务器）。
  Future<Trip?> updateTripSocial(
    String id, {
    bool? isPublic,
    bool? toggleLike,
  }) => _mutex.run(() async {
    final old = await loadTrip(id);
    if (old == null) return null;
    var likes = old.likes;
    var liked = old.liked;
    if (toggleLike == true) {
      liked = !liked;
      likes = (likes + (liked ? 1 : -1)).clamp(0, 1000000);
    }
    final trip = old.copyWith(
      isPublic: isPublic ?? old.isPublic,
      likes: likes,
      liked: liked,
    );
    // 纯元数据改写：只 patch 主 JSON，绝不重写整条轨迹 sidecar。
    await patchTripJson(_dir, id, {
      'pub': trip.isPublic,
      'likes': trip.likes,
      'liked': trip.liked,
    });
    final metas = await loadIndex();
    final idx = metas.indexWhere((m) => m.id == id);
    if (idx >= 0) {
      metas[idx] = metas[idx].copyWith(
        isPublic: trip.isPublic,
        likes: trip.likes,
        liked: trip.liked,
      );
      await _saveIndex(metas);
    }
    return trip;
  });

  /// 高德第一批：改写行程的高德派生层（纠偏轨迹、纠偏状态、起终点
  /// 地名），其余字段原样保留。纠偏轨迹只写 'corrPts'，绝不碰
  /// 'points' 原始轨迹；地名同时写回索引（列表显示用）。未传的
  /// 字段保持旧值；行程不存在时返回 null。
  Future<Trip?> updateTripEnrichment(
    String id, {
    List<(double lat, double lon)>? correctedPoints,
    String? correctionStatus,
    String? startPlace,
    String? endPlace,
  }) => _mutex.run(() async {
    final old = await loadTrip(id);
    if (old == null) return null;
    final trip = old.copyWith(
      correctedPoints: correctedPoints,
      correctionStatus: correctionStatus,
      startPlace: startPlace,
      endPlace: endPlace,
    );
    // 只 patch 传入的元数据键：纠偏轨迹写 'corrPts'，绝不碰 'points'，
    // 也不重写轨迹 sidecar。未传的字段保持主 JSON 里的旧值。
    final patch = <String, Object?>{};
    if (correctedPoints != null) {
      patch['corrPts'] = correctedPoints.map((p) => [p.$1, p.$2]).toList();
    }
    if (correctionStatus != null) patch['corrStatus'] = correctionStatus;
    if (startPlace != null) patch['startPlace'] = startPlace;
    if (endPlace != null) patch['endPlace'] = endPlace;
    await patchTripJson(_dir, id, patch);
    final metas = await loadIndex();
    final idx = metas.indexWhere((m) => m.id == id);
    if (idx >= 0) {
      metas[idx] = metas[idx].copyWith(
        startPlace: startPlace,
        endPlace: endPlace,
      );
      await _saveIndex(metas);
    }
    return trip;
  });

  /// v1.8.9 动态页「编辑」：改写行程显示标题 trackName（主 JSON + 索引）。
  /// 纯元数据改写，只 patch 'trackName' 键，绝不重写轨迹 sidecar；
  /// 未传/空标题时返回 null 不落盘。
  Future<Trip?> updateTripTitle(String id, String title) => _mutex.run(() async {
    final clean = title.trim();
    if (clean.isEmpty) return null;
    final old = await loadTrip(id);
    if (old == null) return null;
    final trip = old.copyWith(trackName: clean);
    await patchTripJson(_dir, id, {'trackName': clean});
    final metas = await loadIndex();
    final idx = metas.indexWhere((m) => m.id == id);
    if (idx >= 0) {
      metas[idx] = metas[idx].copyWith(trackName: clean);
      await _saveIndex(metas);
    }
    return trip;
  });

  /// v1.7.x 导入运动相机视频：改写行程的 videoPaths（追加 / 移除关联视频）。
  /// 只换 videoPaths，其余字段原样保留；文件重命名 / 删除由调用方负责。
  Future<Trip?> updateTripVideoPaths(String id, List<String> videoPaths) =>
      _mutex.run(() async {
        final old = await loadTrip(id);
        if (old == null) return null;
        final trip = old.copyWith(videoPaths: videoPaths);
        await patchTripJson(_dir, id, {'videos': videoPaths});
        // 同步索引，动态页缩略图与「已关联视频」状态直接读索引即可。
        final metas = await loadIndex();
        final idx = metas.indexWhere((m) => m.id == id);
        if (idx >= 0) {
          metas[idx] = metas[idx].copyWith(videoPaths: videoPaths);
          await _saveIndex(metas);
        }
        return trip;
      });

  /// v0.1.7 删行程：删行程 JSON + 索引条目，并删该行程照片点的
  /// 本 App 副本。只删 photo_points/ 目录下的路径（守卫见
  /// photo_points.dart），用户相册原图、头像、视频一律不动。
  /// 注意：此前 App 内没有删除行程入口，本方法为删行程行为预留的
  /// 唯一钩子，调用方接删除 UI 时必须走它，不得只删 JSON。
  Future<void> deleteTrip(String id) => _mutex.run(() => _deleteTrip(id));

  Future<void> _deleteTrip(String id) async {
    final old = await loadTrip(id);
    await deleteTripFiles(_dir, id);
    final metas = await loadIndex();
    metas.removeWhere((m) => m.id == id);
    await _saveIndex(metas);
    // v1.2.0：同步清理 favorites.json 里的孤儿 id，不留死收藏。
    final fav = await loadFavorites();
    if (fav.remove(id)) await _saveFavorites(fav);
    if (old == null) return;
    for (final p in old.photoPoints) {
      await deleteManagedPhotoCopy(p.photoPath, _dir);
    }
  }

  /// v1.2.0 批量删除：逐条走 deleteTrip（索引 + 收藏孤儿清理 +
  /// 照片副本清理同一口径），返回去重后的处理 id 列表。
  /// 视频文件保留：deleteTrip 本来就不删视频，本方法同样不删。
  Future<List<String>> deleteTrips(List<String> ids) async {
    final unique = ids.toSet().toList();
    for (final id in unique) {
      await deleteTrip(id);
    }
    return unique;
  }

  /// v1.2.0 车辆档案持久化：vehicles.json，与 trips_index.json
  /// 同目录，内容即 VehicleLibrary.toJson()；无旧文件返回空集合。
  Future<VehicleLibrary> loadVehicleLibrary() async {
    try {
      final f = File('$_dir/vehicles.json');
      if (!await f.exists()) return const VehicleLibrary();
      return VehicleLibrary.fromJson(
        jsonDecode(await f.readAsString()) as Map<String, dynamic>,
      );
    } catch (_) {
      return const VehicleLibrary();
    }
  }

  Future<void> saveVehicleLibrary(VehicleLibrary library) async {
    await writeStringAtomic(
      '$_dir/vehicles.json',
      jsonEncode(library.toJson()),
    );
  }

  /// 删除车辆后批量回退绑定行程：vehicleId 等于被删车辆的行程
  /// 改为 null（回退全局油耗/油价），行程本身不删除、不转给别的车；
  /// 索引同步改写。返回回退的行程数。
  Future<int> rebindTripsAfterVehicleDeleted(String deletedVehicleId) =>
      _mutex.run(() => _rebindTripsAfterVehicleDeleted(deletedVehicleId));

  Future<int> _rebindTripsAfterVehicleDeleted(String deletedVehicleId) async {
    final metas = await loadIndex();
    var changed = 0;
    for (var i = 0; i < metas.length; i++) {
      final m = metas[i];
      final next = tripVehicleIdAfterVehicleDeleted(
        deletedVehicleId,
        m.vehicleId,
      );
      if (next != m.vehicleId) {
        final t = await loadTrip(m.id);
        if (t != null && t.vehicleId == deletedVehicleId) {
          await patchTripJson(_dir, m.id, {'vehicleId': null});
        }
        metas[i] = next == null
            ? m.copyWith(clearVehicleId: true)
            : m.copyWith(vehicleId: next);
        changed++;
      }
    }
    if (changed > 0) await _saveIndex(metas);
    return changed;
  }

  /// 收藏是用户本机的一组行程 id（favorites.json），不混进行程文件。
  Future<Set<String>> loadFavorites() async {
    try {
      final f = File('$_dir/favorites.json');
      if (!await f.exists()) return {};
      return (jsonDecode(await f.readAsString()) as List)
          .map((e) => e.toString())
          .toSet();
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveFavorites(Set<String> fav) async {
    await writeStringAtomic('$_dir/favorites.json', jsonEncode(fav.toList()));
  }

  Future<Set<String>> toggleFavorite(String id) => _mutex.run(() async {
    final fav = await loadFavorites();
    if (fav.contains(id)) {
      fav.remove(id);
    } else {
      fav.add(id);
    }
    await _saveFavorites(fav);
    return fav;
  });

  /// 分享时默认截掉首尾各约 400 米（按累计里程切），不显示具体家庭地址。
  List<TrackPoint> trimmedPoints(Trip trip) {
    if (!trip.trimPrivacy) return trip.points;
    final r = privacyTrimRange(trip.points);
    if (!r.ok) return trip.points;
    return trip.points.sublist(r.start, r.end + 1);
  }

  /// v1.2.18：赛道分段航点。调用方仅在查到赛道包且包有起终点 /
  /// 分段点时传 [startFinish]/[sectorPoints]；默认不传 = 老行为
  /// （不加任何航点）。航点按 GPX 1.1 XSD 顺序写在 <trk> 之前；
  /// 命名只用“起终点/S1/S2”，不写来源字样；分段点按传入顺序编号
  /// S1、S2…。无航点时输出与改前逐字节一致。
  String toGpx(
    Trip trip, {
    bool trimmed = true,
    GeoPoint? startFinish,
    List<GeoPoint> sectorPoints = const [],
  }) {
    final pts = trimmed ? trimmedPoints(trip) : trip.points;
    final b = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
      ..writeln(
        '<gpx version="1.1" creator="DriveTrack" xmlns="http://www.topografix.com/GPX/1/1">',
      );
    if (startFinish != null) {
      b.writeln(
        '<wpt lat="${startFinish.lat}" lon="${startFinish.lon}"><name>${_xmlEscape('起终点')}</name></wpt>',
      );
    }
    for (var i = 0; i < sectorPoints.length; i++) {
      final p = sectorPoints[i];
      b.writeln(
        '<wpt lat="${p.lat}" lon="${p.lon}"><name>S${i + 1}</name></wpt>',
      );
    }
    // GPX 1.1 XSD：<trkseg> 没有 name 属性。原来写
    // <trkseg name="推算"> 会让严格校验器（Garmin / 部分导航软件）直接
    // 拒绝整份文件。改为把推算点拆成独立 <trk><name>推算</name>，
    // 语义仍在、文件仍是合法 GPX 1.1。无推算点时输出与旧版逐字节一致。
    final runName =
        '${trip.mode.label} '
        '${DateTime.fromMillisecondsSinceEpoch(trip.startMs)}';
    if (pts.isEmpty) {
      b.write('<trk><name>${_xmlEscape(runName)}</name><trkseg>\n</trkseg>');
      b.writeln('</trk></gpx>');
      return b.toString();
    }
    final runs = <({bool estimated, List<TrackPoint> points})>[];
    for (final p in pts) {
      if (runs.isEmpty || runs.last.estimated != p.estimated) {
        runs.add((estimated: p.estimated, points: <TrackPoint>[]));
      }
      runs.last.points.add(p);
    }
    for (var r = 0; r < runs.length; r++) {
      final run = runs[r];
      final name = r == 0 ? runName : '推算';
      b.writeln('<trk><name>${_xmlEscape(name)}</name><trkseg>');
      for (final p in run.points) {
        // 无海拔点不写 <ele>，不把占位 0 导出成海平面数据。
        final ele = p.altValid ? '<ele>${p.alt.toStringAsFixed(1)}</ele>' : '';
        b.writeln(
          '<trkpt lat="${p.lat}" lon="${p.lon}">$ele'
          '<time>${DateTime.fromMillisecondsSinceEpoch(p.timeMs).toUtc().toIso8601String()}</time></trkpt>',
        );
      }
      b.write('</trkseg>');
      if (r < runs.length - 1) b.write('\n');
    }
    b.writeln('</trk></gpx>');
    return b.toString();
  }

  /// v1.2.18：赛道行程（isTrackMode 且 lapsJson 非空）时，在逐点行
  /// 末尾追加分段小节（空行 + 表头 + 每圈一行；圈号从 1 起按
  /// lapsJson 顺序；缺失的段留空，绝不填 0、绝不估算）。街道行程
  /// 与无 laps 的行程输出字节级不变。
  /// [hasSectorPoints] 为调用方告知的“该行程赛道包有无真实分段点”：
  /// false 时三列一律留空（无分段点的圈在 Lap 层仍带 2 段退化半圈，
  /// 见 track_timing.dart，不得把半圈当分段成绩导出）；null（未告
  /// 知）时只在 sectorsMs 长度 ≥3 时写值（3 段只能来自 2 个真实
  /// 分段点），2 段一律留空，宁可少写也不冒充；true 时按实际长度写。
  String toCsv(Trip trip, {bool trimmed = false, bool? hasSectorPoints}) {
    final pts = trimmed ? trimmedPoints(trip) : trip.points;
    final b = StringBuffer()
      ..writeln(
        'time,lat,lon,alt_m,speed_kmh,bearing,hAcc_m,longG,latG,pitch_deg,roll_deg,powerW,powerEstimated,cadenceRpm,heartRate,sensorStatus',
      );
    for (final p in pts) {
      // 统一 UTC + RFC 3339，避免同一份文件里既有本地时间又有 UTC；
      // 字段按 RFC 4180 转义，防止传感器状态里的逗号把列数打乱。
      b.writeln(
        [
          DateTime.fromMillisecondsSinceEpoch(p.timeMs)
              .toUtc()
              .toIso8601String(),
          p.lat,
          p.lon,
          p.alt.toStringAsFixed(1),
          (p.speed * 3.6).toStringAsFixed(1),
          p.bearing.toStringAsFixed(0),
          p.hAcc.toStringAsFixed(1),
          p.longG.toStringAsFixed(3),
          p.latG.toStringAsFixed(3),
          p.pitch.toStringAsFixed(1),
          p.roll.toStringAsFixed(1),
          p.powerW,
          p.powerEstimated,
          p.cadenceRpm,
          p.heartRate,
          p.sensorStatus,
        ].map(_csvCell).join(','),
      );
    }
    // 圈速小节不再混进逐点 CSV：一张表只能有一种列结构，否则
    // Excel / pandas / 车机软件会把第二段当成脏数据或直接解析失败。
    // 需要圈速时导出独立的 *_laps.csv（见 toLapsCsv）。
    return b.toString();
  }

  /// 赛道圈速单独一张 CSV，列结构与逐点文件互不干扰。
  /// 返回空字符串表示这条行程没有圈速数据，调用方不必生成文件。
  String toLapsCsv(Trip trip, {bool? hasSectorPoints}) {
    if (!trip.isTrackMode || trip.lapsJson.isEmpty) return '';
    final b = StringBuffer()..writeln('lap,total_ms,s1_ms,s2_ms,s3_ms');
    for (var i = 0; i < trip.lapsJson.length; i++) {
      final lap = Lap.fromJson(trip.lapsJson[i]);
      final showSectors =
          hasSectorPoints == true ||
          (hasSectorPoints == null && lap.sectorsMs.length >= 3);
      String sec(int idx) => showSectors && idx < lap.sectorsMs.length
          ? '${lap.sectorsMs[idx]}'
          : '';
      b.writeln('${i + 1},${lap.durationMs},${sec(0)},${sec(1)},${sec(2)}');
    }
    return b.toString();
  }

  /// 导出 Racelogic VBOX 文本格式（.vbo），用于 Circuit Tools 3 等工具互通。
  ///
  /// 严格按 Racelogic Developer Portal 的 VBO file structure：
  /// - 首行 `File created on DD/MM/YYYY @ HH:MM:SS`；
  /// - 每个 `[section]` 之间必须空一行（旧版少了空行，CT3 直接不加载）；
  /// - `[header]` 只写标准通道名，速度单位写进名字：`velocity kmh`；
  /// - 标准通道在 `[channel units]` 里不能有单位行（空行合法）；
  /// - `[column names]` 一行、空格分隔、列名不含空格；
  /// - `[data]` 空格分隔固定宽度；时间为 UTC `HHMMSS.SS`；
  /// - 经度为 VBOX 历史约定：东经写负、西经写正（`minutes * -100000`）；
  /// - 能通过圈速或真实闭合环线推导起终点时写 `[laptiming]`，让 CT3 在
  ///   赛道库没有该场地时也能自行切圈，而不是只弹“赛道无法识别”；
  /// - 新增 Racelogic 标准通道：`velocity quality m/s`（速度精度）、
  ///   `distance m`（速度积分里程，与 VBOX 距离同口径）、
  ///   `gps_latacc`（水平位置精度）；垂直速度来自气压融合而非多普勒；
  /// - 行尾必须是 CRLF。
  String toVbo(Trip trip, {bool trimmed = false}) {
    final pts = trimmed ? trimmedPoints(trip) : trip.points;
    final start = DateTime.fromMillisecondsSinceEpoch(trip.startMs).toUtc();
    final spanMs = pts.length > 1 ? pts.last.timeMs - pts.first.timeMs : 0;
    final logRate = spanMs > 0
        ? (pts.length - 1) * 1000.0 / spanMs
        : 10.0;
    String two(int v) => v.toString().padLeft(2, '0');
    String ddmmyyyy(DateTime d) =>
        '${two(d.day)}/${two(d.month)}/${d.year}';
    String hms(DateTime d) =>
        '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
    String clock(DateTime d) =>
        '${two(d.hour)}${two(d.minute)}${two(d.second)}.${two((d.millisecond / 10).floor())}';
    String signedFixed(double v, int width, int decimals) {
      final s = v.abs().toStringAsFixed(decimals).padLeft(width - 1, '0');
      return '${v < 0 ? '-' : '+'}$s';
    }

    // 十进制度 → VBOX “度分”。经度必须用 VBOX 反向半球约定：
    // 东经 +121.234567° → -12114.074020′，西经 -121.234567° → +12114.074020′。
    String dmm(double v, int degWidth, {bool reverseSign = false}) {
      final deg = v.abs().floor();
      final min = (v.abs() - deg) * 60;
      final m = min.toStringAsFixed(6).padLeft(9, '0');
      final negative = reverseSign ? v > 0 : v < 0;
      return '${negative ? '-' : '+'}${deg.toString().padLeft(degWidth, '0')}$m';
    }

    // CT3 只会从自带赛道库自动识别场地；不在库里的场地必须靠文件内的
    // [laptiming] 门才能分析。优先用 APP 自己判定的圈起点，退化时才从
    // 真实闭合轨迹推导，点到点街道行程不会产生伪门。
    final gate = _vboGateFromLap(trip, pts) ?? _vboGateFromClosedLoop(pts);
    final gateLine = gate == null
        ? null
        : 'Start ${dmm(gate[1], 3, reverseSign: true)} ${dmm(gate[0], 2)} '
            '${dmm(gate[3], 3, reverseSign: true)} ${dmm(gate[2], 2)} ¬ StartFinish';
    // Split 门：赛道库已审核门优先，否则多圈速度峰自动聚类。
    final splitLines = _vboSplitLines(trip, pts);

    final b = StringBuffer()
      ..writeln('File created on ${ddmmyyyy(start)} @ ${hms(start)}')
      ..writeln()
      ..writeln('[header]')
      ..writeln('satellites')
      ..writeln('time')
      ..writeln('latitude')
      ..writeln('longitude')
      // 标准通道靠名字精确匹配：速度单位必须写进通道名。写成
      // `velocity` / `vertical velocity` 时 Circuit Tools 3 不识别，
      // 会连带报缺 velocity kmh 与 Elapsed time（后者由 time 列推导）。
      ..writeln('velocity kmh')
      ..writeln('velocity quality m/s')
      ..writeln('heading')
      ..writeln('height')
      ..writeln('vertical velocity kmh')
      ..writeln('distance m')
      ..writeln('gps_latacc')
      ..writeln()
      ..writeln('[channel units]')
      // 全部是标准通道，单位段只能留空行，不能写 m/s、km/h 等。
      ..writeln()
      ..writeln('[comments]')
      // 注释保持 ASCII：旧版写中文 “DriveTrack 汽车 export”，部分
      // 老工具按 ANSI 读取会乱码甚至拒绝整份文件。
      ..writeln('DriveTrack ${trip.mode.key.toUpperCase()} export')
      ..writeln('Serial Number : 000000')
      ..writeln('Log Rate (Hz) : ${logRate.toStringAsFixed(2)}')
      ..writeln(
        'UTC Date Started : ${ddmmyyyy(start)} ${two(start.hour)}:${two(start.minute)}:${two(start.second)}',
      );
    // v1.9.0：VBO 带入视频关联信息，写入 [comments]（ASCII，旧工具按
    // ANSI 读取也不乱码；Circuit Tools/RaceChrono 会忽略注释段，不改标准列）。
    // 每段的行程时间轴起点与 video_lap_link 同口径，便于外部工具把视频
    // 与这一份数据对齐回放。
    final videoSpans = videoSegmentSpans(trip);
    if (videoSpans.isNotEmpty) {
      b.writeln('Video Segments : ${videoSpans.length}');
      for (final sp in videoSpans) {
        final raw = trip.videoPaths.length > sp.index
            ? trip.videoPaths[sp.index].split(RegExp(r'[\\/]')).last
            : 'segment_${sp.index}';
        // 文件名可能含中文/空格：只保留 ASCII 可打印字符，避免 ANSI 乱码。
        final asciiName = raw
            .replaceAll(RegExp(r'[^\x20-\x7E]'), '_')
            .replaceAll(' ', '_');
        b.writeln(
          'Video $asciiName : start=${sp.offsetMs}ms '
          '${sp.estimated ? "(estimated)" : "(from filename)"}',
        );
      }
    }
    b.writeln();
    if (gateLine != null || splitLines.isNotEmpty) {
      b.writeln('[laptiming]');
      if (gateLine != null) b.writeln(gateLine);
      for (final line in splitLines) {
        b.writeln(line);
      }
      b.writeln();
    }
    b
      ..writeln('[column names]')
      ..writeln(
        'sats time lat long velocity velqual heading height vertvel dist hacc',
      )
      ..writeln()
      ..writeln('[data]');
    // 距离通道是 Racelogic "distance m"：GPS 距起点累计里程。
    // 用速度积分而不是位置累加，才与 VBOX 的 0.05% 距离口径同义。
    final cumulative = speedIntegratedDistances(pts);
    for (var i = 0; i < pts.length; i++) {
      final p = pts[i];
      final d = DateTime.fromMillisecondsSinceEpoch(p.timeMs).toUtc();
      b.writeln(
        [
          (p.satCount ?? 0).toString().padLeft(3, '0'),
          clock(d),
          dmm(p.lat, 2),
          dmm(p.lon, 3, reverseSign: true),
          (p.speed * 3.6).toStringAsFixed(3).padLeft(7, '0'),
          p.speedAcc.toStringAsFixed(3).padLeft(7, '0'),
          p.bearing.toStringAsFixed(2).padLeft(6, '0'),
          signedFixed(p.altValid ? p.alt : 0.0, 8, 2),
          signedFixed(_vboVerticalSpeedKmh(pts, i), 7, 2),
          (i < cumulative.length ? cumulative[i] : 0).toStringAsFixed(2),
          p.hAcc.toStringAsFixed(2).padLeft(6, '0'),
        ].join(' '),
      );
    }
    // Circuit Tools 对行尾特别挑剔：必须用 Windows CRLF (0x0D 0x0A)，
    // 纯 LF 会导致整份文件被拒或解析出错。writeln 产出的是 LF，这里统一
    // 转成 CRLF；先归一避免重复转换。
    return b.toString().replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
  }
}

// ---------- 天气（Open-Meteo，无需 key） ----------
class WeatherInfo {
  final double temp, windSpeed, windDir, visibility;
  final int code;
  final double precipProb;
  final String summary;
  const WeatherInfo(
    this.temp,
    this.windSpeed,
    this.windDir,
    this.visibility,
    this.code,
    this.precipProb,
    this.summary,
  );
  static String codeText(int c) {
    if (c == 0) return '晴';
    if (c == 1 || c == 2) return '多云';
    if (c == 3) return '阴';
    if (c == 45 || c == 48) return '雾';
    if (c >= 51 && c <= 67) return '雨';
    if (c >= 71 && c <= 77) return '雪';
    if (c >= 80 && c <= 82) return '阵雨';
    if (c >= 95) return '雷阵雨';
    return '未知';
  }

  String get alert {
    if (code >= 71 && code <= 77) return '降雪预警';
    if (code >= 51 && code <= 67 || code >= 80 && code <= 82) return '降雨预警';
    if (code == 45 || code == 48) return '大雾预警';
    if (windSpeed >= 50) return '大风预警';
    if (precipProb >= 70) return '降水概率高';
    return '';
  }
}

/// v1.2.0 天气新鲜度口径（纯函数，可单测）：10 分钟内且位置
/// 移动不超过 10 km 时算新鲜，不重拉；无旧天气、超 10 分钟、
/// 或移动超 10 km 时需要重拉。旧天气坐标为空时只看时间。
const int kWeatherFreshMs = 10 * 60 * 1000;
const double kWeatherMoveM = 10000;

bool weatherNeedsRefresh({
  required bool hasWeather,
  required int weatherMs,
  required int nowMs,
  double? cachedLat,
  double? cachedLon,
  double? lat,
  double? lon,
}) {
  if (!hasWeather) return true;
  if (nowMs - weatherMs > kWeatherFreshMs) return true;
  if (cachedLat != null && cachedLon != null && lat != null && lon != null) {
    if (haversineM(cachedLat, cachedLon, lat, lon) > kWeatherMoveM) return true;
  }
  return false;
}

Future<WeatherInfo?> fetchWeather(double lat, double lon) async {
  // v1.2.0：超时包住整个请求（建连 + 发请求 + 读 body），不再只
  // 包 close()；弱网下 10 秒必返回 null，不拖住调用方。client
  // 在 finally 里关闭，避免泄漏。
  final client = HttpClient();
  try {
    final uri = Uri.parse(
      'https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lon'
      '&current=temperature_2m,weather_code,wind_speed_10m,wind_direction_10m,visibility'
      '&hourly=precipitation_probability&forecast_days=1',
    );
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 10));
    final resp = await req.close().timeout(const Duration(seconds: 10));
    final body = await resp
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 10));
    final j = jsonDecode(body) as Map<String, dynamic>;
    final cur = j['current'] as Map<String, dynamic>;
    final code = (cur['weather_code'] as num?)?.toInt() ?? 0;
    final hourly = j['hourly'] as Map<String, dynamic>?;
    double prob = 0;
    final probs = hourly?['precipitation_probability'] as List?;
    if (probs != null && probs.isNotEmpty) {
      prob = (probs.first as num?)?.toDouble() ?? 0;
    }
    final text = WeatherInfo.codeText(code);
    return WeatherInfo(
      (cur['temperature_2m'] as num?)?.toDouble() ?? 0,
      (cur['wind_speed_10m'] as num?)?.toDouble() ?? 0,
      (cur['wind_direction_10m'] as num?)?.toDouble() ?? 0,
      (cur['visibility'] as num?)?.toDouble() ?? 0,
      code,
      prob,
      '$text ${(cur['temperature_2m'] as num?)?.toDouble() ?? 0}°C',
    );
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}
