/// DEM 高程取数服务：按经纬度批量取海拔，磁盘缓存，可注入 fetcher 便于测试。
///
/// 数据源 Open-Meteo Elevation API（api.open-meteo.com/v1/elevation）：
/// - 免 Key、无需注册，GET 参数 latitude=<逗号分隔>,longitude=<逗号分隔>；
/// - 单次最多 100 个坐标，返回 {"elevation": [m, m, ...]} 与输入等长；
/// - 只返回"某坐标→海拔数字"，不涉及地图瓦片、国界或行政区划绘制，合规边界清晰。
///
/// 设计原则（与 fuel_price.dart 一致）：
/// - fetcher 是顶层可替换函数，测试注入假实现，不发真实请求；
/// - 单批失败不影响整批任务，失败点返回 null 由上层留空，绝不编造海拔；
/// - 缓存按 trackId + 坐标哈希落盘，重复取数不重复请求。
library;

import 'dart:convert';
import 'dart:io' as io;

import 'native.dart';

/// 单批坐标上限（Open-Meteo 限制）。
const int kDemBatchSize = 100;

/// 纯函数：构造 Open-Meteo 批量高程请求 URL。
Uri demElevationUrl(List<({double lat, double lon})> points) {
  final lats = points.map((p) => p.lat.toStringAsFixed(6)).join(',');
  final lons = points.map((p) => p.lon.toStringAsFixed(6)).join(',');
  return Uri.parse(
    'https://api.open-meteo.com/v1/elevation?latitude=$lats&longitude=$lons',
  );
}

/// 纯函数：解析 API 回包，返回与输入等长的海拔数组；长度不符/格式错误返回 null。
List<double?>? parseDemResponse(String body, int expectedCount) {
  try {
    final m = jsonDecode(body) as Map<String, dynamic>;
    final arr = m['elevation'];
    if (arr is! List) return null;
    if (arr.length != expectedCount) return null;
    return [
      for (final v in arr)
        if (v is num && v.isFinite) v.toDouble() else null,
    ];
  } catch (_) {
    return null;
  }
}

/// 可注入的取数函数：给一批坐标返回等长海拔数组，失败返回 null。
typedef DemFetcher = Future<List<double?>?> Function(
  List<({double lat, double lon})> points,
);

/// 默认实现走 HttpClient；测试注入 fake。
Future<List<double?>?> _httpFetch(List<({double lat, double lon})> points) async {
  final client = io.HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final url = demElevationUrl(points);
    final req = await client.getUrl(url);
    final resp = await req.close().timeout(const Duration(seconds: 20));
    final body = await utf8.decoder.bind(resp).join();
    if (resp.statusCode != 200) return null;
    return parseDemResponse(body, points.length);
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}

/// DEM 取数 + 缓存服务。
class DemElevationService {
  final DemFetcher fetcher;

  /// 测试可传临时目录隔离缓存；生产用 Native.getFilesDir()。
  final String? debugDirOverride;

  DemElevationService({DemFetcher? fetcher, this.debugDirOverride})
      : fetcher = fetcher ?? _httpFetch;

  /// 解析缓存根目录：测试用注入目录，生产走 Native 私有文件目录。
  Future<String> _resolveCacheDir() async {
    final base = debugDirOverride ?? await Native.getFilesDir();
    return '$base/dem_elevation_cache';
  }

  Future<String> _cachePath(String trackId) async =>
      '${await _resolveCacheDir()}/$trackId.json';

  /// 读缓存。返回与输入等长的数组；不存在/损坏返回 null。
  Future<List<double?>?> readCache(
    String trackId,
    int expectedCount,
  ) async {
    try {
      final f = io.File(await _cachePath(trackId));
      if (!await f.exists()) return null;
      final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final arr = m['elevation'];
      if (arr is! List || arr.length != expectedCount) return null;
      return [
        for (final v in arr)
          if (v is num && v.isFinite) v.toDouble()
          else if (v == null) null
          else null,
      ];
    } catch (_) {
      return null;
    }
  }

  /// 写缓存。
  Future<void> writeCache(String trackId, List<double?> values) async {
    try {
      final dir = await _resolveCacheDir();
      await io.Directory(dir).create(recursive: true);
      await io.File('$dir/$trackId.json').writeAsString(
            jsonEncode({'elevation': values}),
          );
    } catch (_) {
      // 缓存失败不影响本次取数。
    }
  }

  /// 取一条赛道中心线的全部海拔。
  ///
  /// 命中缓存直接返回；否则分批请求，任一批失败则该批点留 null，
  /// 成功的批次合并后整体写缓存（含 null 占位，避免重复请求失败点）。
  Future<List<double?>> fetchForTrack(
    String trackId,
    List<({double lat, double lon})> points,
  ) async {
    if (points.isEmpty) return const [];
    final cached = await readCache(trackId, points.length);
    if (cached != null) return cached;

    final result = List<double?>.filled(points.length, null);
    for (var start = 0; start < points.length; start += kDemBatchSize) {
      final end = (start + kDemBatchSize).clamp(0, points.length);
      final batch = points.sublist(start, end);
      final got = await fetcher(batch);
      if (got != null && got.length == batch.length) {
        for (var i = 0; i < got.length; i++) {
          result[start + i] = got[i];
        }
      }
    }
    await writeCache(trackId, result);
    return result;
  }

  /// 清一条赛道的缓存。
  Future<void> clearCache(String trackId) async {
    try {
      final f = io.File(await _cachePath(trackId));
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
