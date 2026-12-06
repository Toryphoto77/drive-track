import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drive_track/admin_region_picker_page.dart';
import 'package:drive_track/admin_region_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const String _featureCollection = '''
{
  "type": "FeatureCollection",
  "features": [
    {
      "type": "Feature",
      "properties": {
        "adcode": 330000,
        "name": "浙江省",
        "childrenNum": 11,
        "level": "province",
        "center": [120.153576, 30.287459]
      },
      "geometry": {
        "type": "Polygon",
        "coordinates": [[
          [118.0, 27.0], [122.0, 27.0], [122.0, 31.0], [118.0, 31.0], [118.0, 27.0]
        ]]
      }
    },
    {
      "type": "Feature",
      "properties": {
        "adcode": 330100,
        "name": "杭州市",
        "childrenNum": 13,
        "level": "city",
        "center": [120.153576, 30.287459]
      },
      "geometry": {
        "type": "MultiPolygon",
        "coordinates": [
          [[[119.0, 29.0], [121.0, 29.0], [121.0, 30.5], [119.0, 30.5], [119.0, 29.0]]],
          [[[118.2, 29.2], [118.4, 29.2], [118.4, 29.4], [118.2, 29.4], [118.2, 29.2]]]
        ]
      }
    }
  ]
}
''';

void main() {
  group('AdminRegion 解析', () {
    test('解析要素名称、下级数量与范围', () {
      final regions = AdminRegionService.parseFeatureCollection(
        jsonDecode(_featureCollection),
      );
      expect(regions, hasLength(2));

      final zhejiang = regions[0];
      expect(zhejiang.adcode, 330000);
      expect(zhejiang.name, '浙江省');
      expect(zhejiang.children, 11);
      expect(zhejiang.hasChildren, isTrue);
      expect(zhejiang.gcjBounds.south, closeTo(27.0, 1e-9));
      expect(zhejiang.gcjBounds.north, closeTo(31.0, 1e-9));
      expect(zhejiang.gcjBounds.west, closeTo(118.0, 1e-9));
      expect(zhejiang.gcjBounds.east, closeTo(122.0, 1e-9));

      // MultiPolygon 也要完整覆盖所有环。
      final hangzhou = regions[1];
      expect(hangzhou.gcjBounds.south, closeTo(29.0, 1e-9));
      expect(hangzhou.gcjBounds.east, closeTo(121.0, 1e-9));
      expect(hangzhou.children, 13);
    });

    test('WGS 范围由 GCJ 逐点换算，与 GCJ 范围有明显偏移', () {
      final regions = AdminRegionService.parseFeatureCollection(
        jsonDecode(_featureCollection),
      );
      final r = regions.first;
      // 国内 GCJ 与 WGS 相差数百米：换算后的边界不能和原值相同。
      final dLon = (r.wgsBounds.west - r.gcjBounds.west).abs();
      final dLat = (r.wgsBounds.north - r.gcjBounds.north).abs();
      expect(dLon, inInclusiveRange(0.002, 0.012));
      expect(dLat, inInclusiveRange(0.001, 0.006));
    });

    test('空 / 异常数据返回空列表', () {
      expect(AdminRegionService.parseFeatureCollection(null), isEmpty);
      expect(AdminRegionService.parseFeatureCollection('x'), isEmpty);
      expect(
        AdminRegionService.parseFeatureCollection(<String, dynamic>{}),
        isEmpty,
      );
    });

    test('字符串型 adcode / childrenNum 也能解析', () {
      final regions = AdminRegionService.parseFeatureCollection(
        jsonDecode('''
{
  "type": "FeatureCollection",
  "features": [
    {
      "type": "Feature",
      "properties": {"adcode": "330100", "name": "杭州市", "childrenNum": "13"},
      "geometry": {"type": "Polygon", "coordinates": [[[119.0, 29.0], [121.0, 29.0], [121.0, 30.5], [119.0, 29.0]]]}
    }
  ]
}
'''),
      );
      expect(regions.single.adcode, 330100);
      expect(regions.single.children, 13);
      expect(regions.single.hasChildren, isTrue);
    });
  });

  group('AdminRegionService 取数与缓存', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('admin-region-test-');
    });

    tearDown(() async {
      AdminRegionService.instance.debugDirOverride = null;
      AdminRegionService.instance.debugFetchOverride = null;
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    test('首次走网络，第二次直接读磁盘缓存', () async {
      var calls = 0;
      String? requested;
      AdminRegionService.instance.debugDirOverride = dir.path;
      AdminRegionService.instance.debugFetchOverride = (url) async {
        calls++;
        requested = url;
        return Uint8List.fromList(utf8.encode(_featureCollection));
      };

      final first = await AdminRegionService.instance.childrenOf(330000);
      expect(first, hasLength(2));
      expect(calls, 1);
      expect(requested, endsWith('/330000_full.json'));

      final second = await AdminRegionService.instance.childrenOf(330000);
      expect(second, hasLength(2));
      expect(calls, 1, reason: '第二次应命中磁盘缓存');
      expect(
        File('${dir.path}/admin_regions/330000_full.json').existsSync(),
        isTrue,
      );
    });

    test('网络失败时抛出可读异常', () async {
      AdminRegionService.instance.debugDirOverride = dir.path;
      AdminRegionService.instance.debugFetchOverride = (url) async => null;

      await expectLater(
        AdminRegionService.instance.childrenOf(110000),
        throwsA(
          isA<AdminRegionException>().having(
            (e) => e.message,
            'message',
            contains('行政区数据拉取失败'),
          ),
        ),
      );
    });

    test('损坏的 JSON 抛出格式异常', () async {
      AdminRegionService.instance.debugDirOverride = dir.path;
      AdminRegionService.instance.debugFetchOverride = (url) async =>
          Uint8List.fromList(utf8.encode('not json'));

      await expectLater(
        AdminRegionService.instance.childrenOf(330000),
        throwsA(
          isA<AdminRegionException>().having(
            (e) => e.message,
            'message',
            contains('格式异常'),
          ),
        ),
      );
    });
  });

  group('AdminRegionPickerPage', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('admin-picker-test-');
      AdminRegionService.instance.debugDirOverride = dir.path;
      AdminRegionService.instance.debugFetchOverride = (url) async {
        if (url.endsWith('/100000_full.json')) {
          return Uint8List.fromList(utf8.encode(_provinces));
        }
        if (url.endsWith('/330000_full.json')) {
          return Uint8List.fromList(utf8.encode(_cities));
        }
        return null;
      };
    });

    tearDown(() async {
      AdminRegionService.instance.debugDirOverride = null;
      AdminRegionService.instance.debugFetchOverride = null;
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    testWidgets('省 → 市逐级选择并返回区划', (tester) async {
      // 服务里带真实文件缓存 IO，widget 测试的假时钟不会推进它，
      // 因此用 runAsync 让磁盘操作跑完，再手动 pump。
      Future<void> settle() async {
        for (var i = 0; i < 16; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      AdminRegion? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    selected = await Navigator.of(context).push<AdminRegion>(
                      MaterialPageRoute(
                        builder: (_) => const AdminRegionPickerPage(),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await settle();

      expect(find.text('浙江省'), findsWidgets);
      await tester.tap(find.text('浙江省').last);
      await settle();

      expect(find.text('杭州市'), findsOneWidget);
      await tester.tap(find.text('杭州市'));
      await settle();

      expect(selected, isNotNull);
      expect(selected!.name, '杭州市');
      expect(selected!.adcode, 330100);
    });
  });
}

const String _provinces = '''
{
  "type": "FeatureCollection",
  "features": [
    {
      "type": "Feature",
      "properties": {"adcode": 330000, "name": "浙江省", "childrenNum": 1, "level": "province"},
      "geometry": {"type": "Polygon", "coordinates": [[[118.0, 27.0], [122.0, 27.0], [122.0, 31.0], [118.0, 27.0]]]}
    }
  ]
}
''';

const String _cities = '''
{
  "type": "FeatureCollection",
  "features": [
    {
      "type": "Feature",
      "properties": {"adcode": 330100, "name": "杭州市", "childrenNum": 0, "level": "city"},
      "geometry": {"type": "Polygon", "coordinates": [[[119.0, 29.0], [121.0, 29.0], [121.0, 30.5], [119.0, 29.0]]]}
    }
  ]
}
''';
