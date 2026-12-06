/// 行政区边界与范围（按省 / 市 / 区县缓存离线地图用）。
///
/// 数据来源：阿里 DataV 公开的全国行政区 GeoJSON
/// （`https://geo.datav.aliyun.com/areas_v3/bound/<adcode>_full.json`），
/// 每个要素同时带本区域边界与下级区域列表，一次请求即可拿到“列表 +
/// 范围”，不需要额外的地理编码 Key。坐标系为 GCJ-02（与高德一致）。
///
/// 本文件只负责取数、解析与范围换算：[gcjBounds] 直接给高德栅格用，
/// [wgsBounds] 给谷歌栅格 / MapLibre 矢量用（逐点做 GCJ→WGS 后取包围盒）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'amap_service.dart';
import 'cellular_net.dart';
import 'map_tile_cache.dart';
import 'native.dart';

/// 行政区数据拉取 / 解析失败（界面直接展示 [message]）。
class AdminRegionException implements Exception {
  final String message;

  const AdminRegionException(this.message);

  @override
  String toString() => message;
}

/// 一个行政区：名称、下级数量、GCJ-02 / WGS-84 两种范围。
class AdminRegion {
  final int adcode;
  final String name;
  final int children;
  final MapBounds gcjBounds;
  final MapBounds wgsBounds;

  const AdminRegion({
    required this.adcode,
    required this.name,
    required this.children,
    required this.gcjBounds,
    required this.wgsBounds,
  });

  bool get hasChildren => children > 0;

  @override
  String toString() => 'AdminRegion($adcode $name, children=$children)';
}

/// 行政区边界服务（单例）。
///
/// 只做磁盘缓存不做过期：行政区边界很少调整，缓存可离线复用；需要刷新
/// 时删除 `<files>/admin_regions/` 即可。
class AdminRegionService {
  AdminRegionService._();

  static final AdminRegionService instance = AdminRegionService._();

  /// 全国（省级列表的父级）。
  static const int countryAdcode = 100000;

  static const String _base = 'https://geo.datav.aliyun.com/areas_v3/bound';
  static const String _ua = 'DriveTrack/1.8.5';

  /// 测试注入：替代原生文件目录。
  @visibleForTesting
  String? debugDirOverride;

  /// 测试注入：替代真实网络取字节（返回 null 表示失败）。
  @visibleForTesting
  Future<Uint8List?> Function(String url)? debugFetchOverride;

  /// 全国省级列表。
  Future<List<AdminRegion>> provinces() => childrenOf(countryAdcode);

  /// 指定行政区的下级列表（省 → 市，市 → 区县）。
  ///
  /// [adcode] 为 100000 时返回省级列表；区县没有下级，调用方不要对它调用。
  Future<List<AdminRegion>> childrenOf(int adcode) async {
    final bytes = await _loadBytes(adcode);
    if (bytes == null) {
      throw const AdminRegionException('行政区数据拉取失败，请检查网络后重试');
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const AdminRegionException('行政区数据格式异常，请稍后重试');
    }
    final regions = parseFeatureCollection(json);
    if (regions.isEmpty) {
      throw const AdminRegionException('该区域暂无下级行政区数据');
    }
    return regions;
  }

  /// 解析 DataV 的 FeatureCollection（公开静态方法便于单测）。
  @visibleForTesting
  static List<AdminRegion> parseFeatureCollection(Object? json) {
    if (json is! Map) return const [];
    final features = json['features'];
    if (features is! List) return const [];
    final out = <AdminRegion>[];
    for (final feature in features) {
      if (feature is! Map) continue;
      final props = feature['properties'];
      final geometry = feature['geometry'];
      if (props is! Map || geometry is! Map) continue;
      final adcode = _toInt(props['adcode']);
      final name = props['name']?.toString().trim() ?? '';
      if (adcode == null || name.isEmpty) continue;
      // 真实数据里 childrenNum 偶尔是字符串（如 "16" / ""），统一容错。
      final children = _toInt(props['childrenNum']) ?? 0;
      final bounds = _boundsOf(geometry);
      if (bounds == null) continue;
      out.add(
        AdminRegion(
          adcode: adcode,
          name: name,
          children: children,
          gcjBounds: bounds.gcj,
          wgsBounds: bounds.wgs,
        ),
      );
    }
    return out;
  }

  /// 数字字段容错：DataV 的 adcode / childrenNum 可能是数值或字符串。
  static int? _toInt(Object? value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  /// 遍历边界算出 GCJ / WGS 两个包围盒。
  static ({MapBounds gcj, MapBounds wgs})? _boundsOf(Map geometry) {
    var gs = double.infinity, gw = double.infinity;
    var gn = -double.infinity, ge = -double.infinity;
    var ws = double.infinity, ww = double.infinity;
    var wn = -double.infinity, we = -double.infinity;
    var any = false;
    _forEachCoordinate(geometry, (lon, lat) {
      any = true;
      if (lat < gs) gs = lat;
      if (lat > gn) gn = lat;
      if (lon < gw) gw = lon;
      if (lon > ge) ge = lon;
      final (wLat, wLon) = gcjToWgsLocal(lat, lon);
      if (wLat < ws) ws = wLat;
      if (wLat > wn) wn = wLat;
      if (wLon < ww) ww = wLon;
      if (wLon > we) we = wLon;
    });
    if (!any ||
        !gs.isFinite ||
        !gn.isFinite ||
        !gw.isFinite ||
        !ge.isFinite ||
        !ws.isFinite ||
        !wn.isFinite ||
        !ww.isFinite ||
        !we.isFinite) {
      return null;
    }
    return (
      gcj: MapBounds(south: gs, west: gw, north: gn, east: ge),
      wgs: MapBounds(south: ws, west: ww, north: wn, east: we),
    );
  }

  /// 支持 Polygon / MultiPolygon（DataV 边界只有这两种），其余类型忽略。
  static void _forEachCoordinate(
    Map geometry,
    void Function(double lon, double lat) visit,
  ) {
    final type = geometry['type'];
    final coords = geometry['coordinates'];
    if (coords is! List) return;

    void point(Object? p) {
      if (p is! List || p.length < 2) return;
      final lon = (p[0] as num?)?.toDouble();
      final lat = (p[1] as num?)?.toDouble();
      if (lon == null || lat == null || !lon.isFinite || !lat.isFinite) return;
      visit(lon, lat);
    }

    void ring(Object? r) {
      if (r is! List) return;
      for (final p in r) {
        point(p);
      }
    }

    switch (type) {
      case 'Polygon':
        for (final r in coords) {
          ring(r);
        }
      case 'MultiPolygon':
        for (final poly in coords) {
          if (poly is! List) continue;
          for (final r in poly) {
            ring(r);
          }
        }
      case 'LineString':
        ring(coords);
      case 'MultiLineString':
        for (final line in coords) {
          ring(line);
        }
      case 'Point':
        point(coords);
      case 'MultiPoint':
        for (final p in coords) {
          point(p);
        }
      default:
        break;
    }
  }

  Future<Uint8List?> _loadBytes(int adcode) async {
    final file = await _cacheFile(adcode);
    if (await file.exists()) {
      try {
        final cached = await file.readAsBytes();
        if (cached.isNotEmpty) return cached;
      } catch (_) {
        // 缓存损坏：继续走网络。
      }
    }
    final bytes = await _fetch('$_base/${adcode}_full.json');
    if (bytes == null || bytes.isEmpty) return null;
    try {
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      await file.writeAsBytes(bytes, flush: false);
    } catch (_) {
      // 写盘失败不影响本次使用。
    }
    return bytes;
  }

  Future<File> _cacheFile(int adcode) async {
    final base = debugDirOverride ?? await Native.getFilesDir();
    return File('$base/admin_regions/${adcode}_full.json');
  }

  Future<Uint8List?> _fetch(String url) async {
    final override = debugFetchOverride;
    if (override != null) return override(url);

    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.userAgentHeader, _ua);
      final resp = await req.close().timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return null;
      final builder = BytesBuilder(copy: false);
      await resp.forEach(builder.add).timeout(const Duration(seconds: 20));
      return builder.takeBytes();
    } catch (_) {
      // 默认网络失败（常见于手机连设备热点）时走蜂窝兜底。
      return CellularNet.fetchBytes(url, headers: const {'User-Agent': _ua});
    } finally {
      client?.close(force: true);
    }
  }
}
