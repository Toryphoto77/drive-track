/// 栅格瓦片磁盘缓存 + 区域预下载（离线地图第一步）。
///
/// 记录结束后的行程详情页（refined_map.dart）原先只靠 `Image.network`，
/// 网络一抖整块地图就空。这里把每一张成功拿到的瓦片落到本机文件，并按
/// URL 建索引：再次打开同一行程时先读磁盘，断网也能出图；网络仍可用时
/// 继续在线源（高德 / 谷歌），不改变用户的地图源选择。
///
/// 只做纯 Dart 文件缓存，不引入新的原生 SDK；瓦片来源仍是现有
/// [roadTileUrl] / [satelliteTileUrlFor]，高德 / 谷歌的署名与坐标口径
/// 保持原样。
library;

import 'crash_log.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'cellular_net.dart';
import 'map_tile_source.dart';
import 'native.dart';

/// 经纬度矩形范围（WGS-84，用于按区域下载）。
class MapBounds {
  final double south;
  final double west;
  final double north;
  final double east;

  const MapBounds({
    required this.south,
    required this.west,
    required this.north,
    required this.east,
  });

  /// 由一组经纬度点生成范围；[padRatio] 为四周留白比例（默认 5%）。
  factory MapBounds.fromPoints(
    Iterable<(double, double)> points, {
    double padRatio = 0.05,
  }) {
    var minLat = double.infinity;
    var maxLat = -double.infinity;
    var minLon = double.infinity;
    var maxLon = -double.infinity;
    var any = false;
    for (final (lat, lon) in points) {
      if (!lat.isFinite || !lon.isFinite) continue;
      any = true;
      if (lat < minLat) minLat = lat;
      if (lat > maxLat) maxLat = lat;
      if (lon < minLon) minLon = lon;
      if (lon > maxLon) maxLon = lon;
    }
    if (!any) {
      // 空点集：给 NaN 范围，isValid / contains 均为 false，避免被当成
      // 有效区域去下载或画图。
      return const MapBounds(
        south: double.nan,
        west: double.nan,
        north: double.nan,
        east: double.nan,
      );
    }
    final dLat = (maxLat - minLat) * padRatio;
    final dLon = (maxLon - minLon) * padRatio;
    return MapBounds(
      south: (minLat - dLat).clamp(-85.0, 85.0).toDouble(),
      west: (((minLon - dLon) + 540) % 360 - 180).toDouble(),
      north: (maxLat + dLat).clamp(-85.0, 85.0).toDouble(),
      east: (((maxLon + dLon) + 540) % 360 - 180).toDouble(),
    );
  }

  bool get isValid =>
      south.isFinite &&
      west.isFinite &&
      north.isFinite &&
      east.isFinite &&
      south <= north &&
      west <= east;

  bool contains(double lat, double lon) {
    if (!isValid) return false;
    if (lat < south || lat > north) return false;
    // 跨 180° 经线时按两段判断。
    if (west <= east) return lon >= west && lon <= east;
    return lon >= west || lon <= east;
  }

  Map<String, dynamic> toJson() => {
    'south': south,
    'west': west,
    'north': north,
    'east': east,
  };

  static MapBounds? fromJson(Object? json) {
    if (json is! Map) return null;
    final s = (json['south'] as num?)?.toDouble();
    final w = (json['west'] as num?)?.toDouble();
    final n = (json['north'] as num?)?.toDouble();
    final e = (json['east'] as num?)?.toDouble();
    if (s == null || w == null || n == null || e == null) return null;
    return MapBounds(south: s, west: w, north: n, east: e);
  }

  @override
  String toString() =>
      'MapBounds(${south.toStringAsFixed(5)},${west.toStringAsFixed(5)} – '
      '${north.toStringAsFixed(5)},${east.toStringAsFixed(5)})';
}

/// 经度 → 瓦片 x（slippy-map）。
int lonToTileX(double lon, int z) {
  final n = 1 << z;
  final x = ((lon + 180) / 360 * n).floor();
  return x.clamp(0, n - 1).toInt();
}

/// 纬度 → 瓦片 y（Web Mercator）。
int latToTileY(double lat, int z) {
  final n = 1 << z;
  final rad = lat * 3.141592653589793 / 180;
  final y =
      ((1 - (math.tan(rad) + 1 / math.cos(rad)) / 3.141592653589793) / 2 * n)
          .floor();
  return y.clamp(0, n - 1).toInt();
}

/// 范围在指定层级覆盖的瓦片编号区间（含端点）。
({int minX, int maxX, int minY, int maxY})? tileRangeForBounds(
  MapBounds bounds,
  int zoom,
) {
  if (!bounds.isValid || zoom < 0 || zoom > 22) return null;
  final minX = lonToTileX(bounds.west, zoom);
  final maxX = lonToTileX(bounds.east, zoom);
  final minY = latToTileY(bounds.north, zoom);
  final maxY = latToTileY(bounds.south, zoom);
  return (
    minX: minX <= maxX ? minX : maxX,
    maxX: minX <= maxX ? maxX : minX,
    minY: minY <= maxY ? minY : maxY,
    maxY: minY <= maxY ? maxY : minY,
  );
}

/// 区域下载进度。
class MapTileDownloadProgress {
  final int completed;
  final int total;
  final int failed;
  final bool cancelled;

  const MapTileDownloadProgress({
    required this.completed,
    required this.total,
    this.failed = 0,
    this.cancelled = false,
  });

  double get ratio => total <= 0 ? 0 : (completed / total).clamp(0.0, 1.0);
}

/// 栅格瓦片文件缓存。
///
/// - 目录：`<files>/map_tile_cache/tiles/`，文件名是 URL 的 base64url，
///   可逆、无哈希冲突；
/// - 索引：`<files>/map_tile_cache/index.json`，记录每张瓦片的大小与
///   最近访问时间，用于 LRU 淘汰和统计占用；
/// - 上限默认 400 MB，超过按最久未用删除。
class MapTileCache {
  MapTileCache._();

  /// 全局单例（地图组件与资源页共用）。
  static final MapTileCache instance = MapTileCache._();

  static const int maxBytes = 400 * 1024 * 1024;
  static const String _ua = 'DriveTrack/1.8.5';

  Directory? _root;
  bool _indexLoaded = false;
  int _bytes = 0;
  int _writesSinceSave = 0;
  bool _saving = false;
  bool _saveAgain = false;

  final Map<String, _TileMeta> _index = {};

  /// 测试注入：替代原生文件目录。
  @visibleForTesting
  String? debugDirOverride;

  /// 测试注入：替代真实 HTTP / 蜂窝取字节。
  @visibleForTesting
  Future<Uint8List?> Function(String url)? debugFetchOverride;

  Future<Directory> _ensureRoot() async {
    final existing = _root;
    if (existing != null) return existing;
    final base = debugDirOverride ?? await Native.getFilesDir();
    final root = Directory('$base/map_tile_cache');
    if (!await root.exists()) await root.create(recursive: true);
    _root = root;
    return root;
  }

  Future<File> _indexFile() async =>
      File('${(await _ensureRoot()).path}/index.json');

  Future<File> _tileFile(String url) async {
    final name = base64Url.encode(utf8.encode(url));
    return File('${(await _ensureRoot()).path}/tiles/$name');
  }

  Future<void> _loadIndex() async {
    if (_indexLoaded) return;
    _indexLoaded = true;
    try {
      final f = await _indexFile();
      if (!await f.exists()) return;
      final raw = jsonDecode(await f.readAsString());
      if (raw is! Map) return;
      for (final e in raw.entries) {
        final url = e.key.toString();
        final m = e.value;
        if (m is! Map) continue;
        final size = (m['s'] as num?)?.toInt() ?? 0;
        final at = (m['t'] as num?)?.toInt() ?? 0;
        if (size <= 0) continue;
        _index[url] = _TileMeta(size, DateTime.fromMillisecondsSinceEpoch(at));
        _bytes += size;
      }
    } catch (_) {
      // 索引损坏不阻塞使用：按空索引重建，文件仍在磁盘上。
    }
  }

  Future<void> _saveIndex() async {
    if (_saving) {
      _saveAgain = true;
      return;
    }
    _saving = true;
    try {
      final map = <String, dynamic>{};
      for (final e in _index.entries) {
        map[e.key] = {'s': e.value.bytes, 't': e.value.accessedMs};
      }
      final f = await _indexFile();
      await f.writeAsString(jsonEncode(map), flush: false);
      _writesSinceSave = 0;
    } catch (_) {
      // 写索引失败不影响本次内存缓存。
    } finally {
      _saving = false;
      if (_saveAgain) {
        _saveAgain = false;
        await _saveIndex();
      }
    }
  }

  /// 读缓存；未命中返回 null。
  Future<Uint8List?> read(String url) async {
    await _loadIndex();
    final meta = _index[url];
    if (meta == null) return null;
    try {
      final f = await _tileFile(url);
      if (!await f.exists()) {
        _removeMeta(url);
        return null;
      }
      final bytes = await f.readAsBytes();
      if (bytes.isEmpty) {
        await f.delete();
        _removeMeta(url);
        return null;
      }
      meta.accessedMs = DateTime.now().millisecondsSinceEpoch;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// 写入缓存；空字节忽略。
  Future<void> write(String url, Uint8List bytes) async {
    if (bytes.isEmpty) return;
    await _loadIndex();
    try {
      final dir = Directory('${(await _ensureRoot()).path}/tiles');
      if (!await dir.exists()) await dir.create(recursive: true);
      final f = await _tileFile(url);
      await f.writeAsBytes(bytes, flush: false);
      _removeMeta(url);
      _index[url] = _TileMeta(bytes.length, DateTime.now());
      _bytes += bytes.length;
      await _trimIfNeeded();
      _writesSinceSave++;
      if (_writesSinceSave >= 25) await _saveIndex();
    } catch (_) {
      // 磁盘满 / 无权限：本次仍可显示，不抛给界面。
    }
  }

  void _removeMeta(String url) {
    final old = _index.remove(url);
    if (old != null) _bytes -= old.bytes;
  }

  Future<void> _trimIfNeeded() async {
    if (_bytes <= maxBytes) return;
    final entries = _index.entries.toList()
      ..sort((a, b) => a.value.accessedMs.compareTo(b.value.accessedMs));
    for (final e in entries) {
      if (_bytes <= maxBytes) break;
      try {
        final f = await _tileFile(e.key);
        if (await f.exists()) await f.delete();
      } catch (e, st) { CrashLog.ignore(e, st); }
      _removeMeta(e.key);
    }
    await _saveIndex();
  }

  /// 取瓦片：磁盘优先 → 普通 HTTP → 蜂窝兜底；成功即落盘。
  Future<Uint8List?> fetch(
    String url, {
    Map<String, String> headers = const {},
    int timeoutMs = 8000,
  }) async {
    final hit = await read(url);
    if (hit != null) return hit;

    final override = debugFetchOverride;
    if (override != null) {
      final bytes = await override(url);
      if (bytes != null && bytes.isNotEmpty) await write(url, bytes);
      return bytes;
    }

    final direct = await _httpGet(url, headers: headers, timeoutMs: timeoutMs);
    if (direct != null && direct.isNotEmpty) {
      await write(url, direct);
      return direct;
    }

    final fallback = await CellularNet.fetchBytes(
      url,
      headers: headers,
      timeoutMs: timeoutMs,
    );
    if (fallback != null && fallback.isNotEmpty) {
      await write(url, fallback);
      return fallback;
    }
    return null;
  }

  Future<Uint8List?> _httpGet(
    String url, {
    required Map<String, String> headers,
    required int timeoutMs,
  }) async {
    HttpClient? client;
    try {
      client = HttpClient()
        ..connectionTimeout = Duration(milliseconds: timeoutMs);
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(Duration(milliseconds: timeoutMs));
      req.headers.set(
        HttpHeaders.userAgentHeader,
        headers['User-Agent'] ?? _ua,
      );
      final res = await req.close().timeout(Duration(milliseconds: timeoutMs));
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final bytes = await consolidateHttpClientResponseBytes(res)
          .timeout(Duration(milliseconds: timeoutMs));
      return bytes;
    } catch (_) {
      return null;
    } finally {
      client?.close(force: true);
    }
  }

  /// 当前缓存占用（字节）。
  Future<int> sizeBytes() async {
    await _loadIndex();
    return _bytes;
  }

  /// 清空全部缓存与索引。
  Future<void> clear() async {
    await _loadIndex();
    try {
      final root = await _ensureRoot();
      if (await root.exists()) await root.delete(recursive: true);
    } catch (e, st) { CrashLog.ignore(e, st); }
    _root = null;
    _index.clear();
    _bytes = 0;
    _indexLoaded = false;
    _writesSinceSave = 0;
  }

  /// 统计某范围在 [minZoom]–[maxZoom] 内的瓦片数量。
  int countTiles(
    MapBounds bounds, {
    required int minZoom,
    required int maxZoom,
  }) {
    var total = 0;
    for (var z = minZoom; z <= maxZoom; z++) {
      final r = tileRangeForBounds(bounds, z);
      if (r == null) continue;
      total += (r.maxX - r.minX + 1) * (r.maxY - r.minY + 1);
    }
    return total;
  }

  /// 预下载指定范围的瓦片（z 层级闭区间）。
  ///
  /// [onProgress] 每完成一张回调一次；[isCancelled] 返回 true 时停止并
  /// 保留已下载部分。失败不抛异常，计入 failed。
  Future<MapTileDownloadProgress> prefetch({
    required MapBounds bounds,
    required int minZoom,
    required int maxZoom,
    required MapTileSource source,
    bool satellite = false,
    int concurrency = 6,
    void Function(MapTileDownloadProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final jobs = <String>[];
    for (var z = minZoom; z <= maxZoom; z++) {
      final r = tileRangeForBounds(bounds, z);
      if (r == null) continue;
      for (var x = r.minX; x <= r.maxX; x++) {
        for (var y = r.minY; y <= r.maxY; y++) {
          jobs.add(
            satellite
                ? satelliteTileUrlFor(source, z, x, y)
                : roadTileUrl(source, z, x, y),
          );
        }
      }
    }
    var next = 0;
    var completed = 0;
    var failed = 0;
    var cancelled = false;
    final total = jobs.length;

    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() ?? false) {
          cancelled = true;
          return;
        }
        final i = next++;
        if (i >= total) return;
        final bytes = await fetch(jobs[i]);
        if (bytes == null) failed++;
        completed++;
        onProgress?.call(
          MapTileDownloadProgress(
            completed: completed,
            total: total,
            failed: failed,
            cancelled: cancelled,
          ),
        );
      }
    }

    await Future.wait(
      List.generate(concurrency < 1 ? 1 : concurrency, (_) => worker()),
    );
    await _saveIndex();
    return MapTileDownloadProgress(
      completed: completed,
      total: total,
      failed: failed,
      cancelled: cancelled,
    );
  }

  @visibleForTesting
  Future<void> flushIndexForTest() => _saveIndex();
}

class _TileMeta {
  final int bytes;
  int accessedMs;
  _TileMeta(this.bytes, DateTime at) : accessedMs = at.millisecondsSinceEpoch;
}
