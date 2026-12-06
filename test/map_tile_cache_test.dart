import 'dart:io';
import 'dart:typed_data';

import 'package:drive_track/map_tile_cache.dart';
import 'package:drive_track/map_tile_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('瓦片坐标换算', () {
    test('经度 / 纬度在 z1 的瓦片编号', () {
      expect(lonToTileX(0, 1), 1);
      expect(lonToTileX(-180, 1), 0);
      expect(latToTileY(0, 1), 0);
      expect(latToTileY(85, 1), 0);
      expect(lonToTileX(181, 1), 1); // 夹到合法范围
    });

    test('小范围只覆盖少量瓦片，且 min ≤ max', () {
      const b = MapBounds(
        south: 31.20,
        west: 121.45,
        north: 31.25,
        east: 121.50,
      );
      final r = tileRangeForBounds(b, 14)!;
      expect(r.minX, lessThanOrEqualTo(r.maxX));
      expect(r.minY, lessThanOrEqualTo(r.maxY));
      // 0.05° 在 z14 约 2–3 个瓦片宽；边界对齐后最多跨 6 个编号。
      expect(r.maxX - r.minX, lessThan(6));
      expect(r.maxY - r.minY, lessThan(6));
    });

    test('非法范围返回 null', () {
      const bad = MapBounds(south: 40, west: 120, north: 30, east: 121);
      expect(tileRangeForBounds(bad, 12), isNull);
    });
  });

  group('MapBounds', () {
    test('由轨迹点生成并留白，中心点命中', () {
      final b = MapBounds.fromPoints([(31.20, 121.45), (31.24, 121.49)]);
      expect(b.isValid, isTrue);
      expect(b.south, lessThan(31.20));
      expect(b.north, greaterThan(31.24));
      expect(b.contains(31.22, 121.47), isTrue);
      expect(b.contains(31.30, 121.47), isFalse);
    });

    test('空点集返回零范围（不可用）', () {
      final b = MapBounds.fromPoints(const []);
      expect(b.isValid, isFalse);
      expect(b.contains(0, 0), isFalse);
    });
  });

  group('MapTileCache 文件缓存', () {
    late Directory temp;
    final cache = MapTileCache.instance;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('dt_tile_cache_');
      cache.debugDirOverride = temp.path;
      cache.debugFetchOverride = null;
      await cache.clear();
    });

    tearDown(() async {
      await cache.clear();
      cache.debugFetchOverride = null;
      cache.debugDirOverride = null;
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('写入后可读、占用统计正确，clear 后归零', () async {
      const url = 'https://example.com/1/2/3.png';
      await cache.write(url, Uint8List.fromList([1, 2, 3, 4]));
      final got = await cache.read(url);
      expect(got, isNotNull);
      expect(got!.length, 4);
      expect(await cache.sizeBytes(), 4);
      await cache.clear();
      expect(await cache.sizeBytes(), 0);
      expect(await cache.read(url), isNull);
    });

    test('重复写入同一 URL 不会重复计数', () async {
      const url = 'https://example.com/a.png';
      await cache.write(url, Uint8List(10));
      await cache.write(url, Uint8List(6));
      expect(await cache.sizeBytes(), 6);
    });

    test('prefetch 统计成功 / 失败，二次读取不再走网络', () async {
      var calls = 0;
      cache.debugFetchOverride = (url) async {
        calls++;
        if (url.contains('fail')) return null;
        return Uint8List(8);
      };
      const b = MapBounds(
        south: 31.20,
        west: 121.45,
        north: 31.22,
        east: 121.47,
      );
      final total = cache.countTiles(b, minZoom: 14, maxZoom: 14);
      expect(total, greaterThan(0));
      final progress = <double>[];
      final result = await cache.prefetch(
        bounds: b,
        minZoom: 14,
        maxZoom: 14,
        source: MapTileSource.amap,
        concurrency: 2,
        onProgress: (p) => progress.add(p.ratio),
      );
      expect(result.total, total);
      expect(result.completed, total);
      expect(result.failed, 0);
      expect(calls, total);
      expect(progress.length, total);
      expect(progress.last, 1.0);

      final before = calls;
      final again = await cache.prefetch(
        bounds: b,
        minZoom: 14,
        maxZoom: 14,
        source: MapTileSource.amap,
        concurrency: 2,
      );
      expect(again.completed, total);
      expect(calls, before, reason: '已缓存的瓦片不应再次请求');
    });

    test('取消后停止，已下载部分保留', () async {
      var calls = 0;
      cache.debugFetchOverride = (_) async {
        calls++;
        return Uint8List(4);
      };
      const b = MapBounds(
        south: 31.20,
        west: 121.45,
        north: 31.22,
        east: 121.47,
      );
      var cancelled = false;
      final result = await cache.prefetch(
        bounds: b,
        minZoom: 14,
        maxZoom: 14,
        source: MapTileSource.google,
        concurrency: 1,
        isCancelled: () {
          if (calls >= 2) cancelled = true;
          return cancelled;
        },
      );
      expect(result.cancelled, isTrue);
      expect(result.completed, lessThan(result.total));
      expect(await cache.sizeBytes(), greaterThan(0));
    });
  });
}
