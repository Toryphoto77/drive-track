import 'crash_log.dart';

import 'dart:convert';
import 'dart:io';

import 'atomic_file.dart';
import 'gps_source.dart';
import 'models.dart';
import 'logic.dart';
import 'native.dart';
import 'photo_points.dart';
import 'public_trip.dart';
import 'trip_storage.dart';
import 'track_timing.dart';
import 'vehicle_profile.dart';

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

class Store {
  String _dir = '';
  Future<void> init() async {
    _dir = await Native.getFilesDir();
  }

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
  Future<List<TripMeta>> loadIndex() async {
    final f = File(_indexPath);
    if (await f.exists()) {
      try {
        final list = jsonDecode(await f.readAsString()) as List;
        return list
            .map((e) => TripMeta.fromJson(e as Map<String, dynamic>))
            .toList();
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
      if (!await dir.exists()) return metas;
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
      return metas;
    }
    if (metas.isEmpty) return metas;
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

  /// 导出 Racelogic VBOX 文本格式（.vbo）：RaceChrono 与 dragy 均原生支持，
  /// 是 GPX / CSV 之外赛道数据互通性最高的公共格式。纯文本、与 CSV 同构，
  /// 不引入新依赖。列顺序取 VBOX 标准表头：velocity 单位 km/h，time 为
  /// UTC 当日秒数，date 为 dd/mm/yy。vertical velocity 暂无数据源写 0。
  /// Racelogic VBOX .vbo 文本：空格分隔、固定列宽、纬度/经度为
  /// “度分”格式（DDMM.MMMMMM）、时间为 UTC HHMMSS.SS。旧实现
  /// 用逗号分隔 + 十进制度 + 当日秒数，Circuit Tools / dragy 等
  /// 软件按标准解析时列数、坐标、时间全部对不上。
  String toVbo(Trip trip, {bool trimmed = false}) {
    final pts = trimmed ? trimmedPoints(trip) : trip.points;
    final start = DateTime.fromMillisecondsSinceEpoch(trip.startMs).toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    String ddmmyy(DateTime d) =>
        '${two(d.day)}/${two(d.month)}/${two(d.year % 100)}';
    String hms(DateTime d) =>
        '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
    String clock(DateTime d) =>
        '${two(d.hour)}${two(d.minute)}${two(d.second)}.${two((d.millisecond / 10).floor())}';
    String signedFixed(double v, int width, int decimals) {
      final s = v.abs().toStringAsFixed(decimals).padLeft(width - 1, '0');
      return '${v < 0 ? '-' : '+'}$s';
    }

    // 十进制度 → VBOX “度分”：31.123456 → +3107.407360。
    String dmm(double v, int degWidth) {
      final deg = v.abs().floor();
      final min = (v.abs() - deg) * 60;
      final m = min.toStringAsFixed(6).padLeft(9, '0');
      return '${v < 0 ? '-' : '+'}${deg.toString().padLeft(degWidth, '0')}$m';
    }

    final b = StringBuffer()
      ..writeln('File created on ${ddmmyy(start)} ${hms(start)}')
      ..writeln('[header]')
      ..writeln('satellites')
      ..writeln('time')
      ..writeln('latitude')
      ..writeln('longitude')
      ..writeln('velocity')
      ..writeln('heading')
      ..writeln('height')
      ..writeln('vertical velocity')
      ..writeln('[channel units]')
      ..writeln()
      ..writeln('[comments]')
      // 注释保持 ASCII：旧版写中文 “DriveTrack 汽车 export”，部分
      // 老工具按 ANSI 读取会乱码甚至拒绝整份文件。
      ..writeln('DriveTrack ${trip.mode.key.toUpperCase()} export')
      ..writeln('[column names]')
      ..writeln('sats time lat long velocity heading height vertvel')
      ..writeln('[data]');
    for (final p in pts) {
      final d = DateTime.fromMillisecondsSinceEpoch(p.timeMs).toUtc();
      b.writeln(
        [
          (p.satCount ?? 0).toString().padLeft(3, '0'),
          clock(d),
          dmm(p.lat, 2),
          dmm(p.lon, 3),
          (p.speed * 3.6).toStringAsFixed(3).padLeft(7, '0'),
          p.bearing.toStringAsFixed(2).padLeft(6, '0'),
          signedFixed(p.altValid ? p.alt : 0.0, 8, 2),
          signedFixed(0.0, 7, 2),
        ].join(' '),
      );
    }
    return b.toString();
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
