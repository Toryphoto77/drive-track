import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/dem_elevation_service.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dem_test_');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  group('URL 与解析', () {
    test('URL 带全部坐标且保留 6 位小数', () {
      final url = demElevationUrl([
        (lat: 39.9042, lon: 116.4074),
        (lat: 31.2304, lon: 121.4737),
      ]);
      expect(url.host, 'api.open-meteo.com');
      expect(url.path, '/v1/elevation');
      expect(url.query, contains('latitude=39.904200,31.230400'));
      expect(url.query, contains('longitude=116.407400,121.473700'));
    });

    test('解析正常回包', () {
      final r = parseDemResponse('{"elevation":[47.0,50.5]}', 2);
      expect(r, [47.0, 50.5]);
    });

    test('长度不符或损坏返回 null', () {
      expect(parseDemResponse('{"elevation":[1]}', 2), isNull);
      expect(parseDemResponse('not json', 1), isNull);
      expect(parseDemResponse('{"x":1}', 1), isNull);
    });

    test('非数字项变 null', () {
      final r = parseDemResponse('{"elevation":[10,"bad",null]}', 3);
      expect(r![0], 10);
      expect(r[1], isNull);
      expect(r[2], isNull);
    });
  });

  group('取数与缓存', () {
    test('分批请求：超过 100 个点分两批', () async {
      var callCount = 0;
      final svc = DemElevationService(
        debugDirOverride: tmp.path,
        fetcher: (batch) async {
          callCount++;
          return batch.map((_) => 10.0).toList();
        },
      );
      final points = [
        for (var i = 0; i < 150; i++) (lat: i * 0.001, lon: 0.0),
      ];
      final result = await svc.fetchForTrack('t1', points);
      expect(callCount, 2);
      expect(result.length, 150);
      expect(result.every((v) => v == 10.0), isTrue);
    });

    test('命中缓存不再请求', () async {
      var callCount = 0;
      final svc = DemElevationService(
        debugDirOverride: tmp.path,
        fetcher: (batch) async {
          callCount++;
          return batch.map((_) => 20.0).toList();
        },
      );
      final points = [(lat: 0.0, lon: 0.0), (lat: 0.001, lon: 0.0)];
      await svc.fetchForTrack('t2', points);
      final second = await svc.fetchForTrack('t2', points);
      expect(callCount, 1);
      expect(second, [20.0, 20.0]);
    });

    test('单批失败该批留 null，不影响其他批', () async {
      var call = 0;
      final svc = DemElevationService(
        debugDirOverride: tmp.path,
        fetcher: (batch) async {
          call++;
          if (call == 2) return null; // 第二批失败
          return batch.map((_) => 5.0).toList();
        },
      );
      final points = [
        for (var i = 0; i < 120; i++) (lat: i * 0.001, lon: 0.0),
      ];
      final result = await svc.fetchForTrack('t3', points);
      expect(result.take(100).every((v) => v == 5.0), isTrue);
      expect(result.skip(100).every((v) => v == null), isTrue);
    });

    test('清缓存后重新请求', () async {
      var callCount = 0;
      final svc = DemElevationService(
        debugDirOverride: tmp.path,
        fetcher: (batch) async {
          callCount++;
          return batch.map((_) => 30.0).toList();
        },
      );
      final points = [(lat: 0.0, lon: 0.0)];
      await svc.fetchForTrack('t4', points);
      await svc.clearCache('t4');
      await svc.fetchForTrack('t4', points);
      expect(callCount, 2);
    });
  });
}
