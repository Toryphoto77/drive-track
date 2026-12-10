/// 今日油价板块：数据模型 / 解析 / 多源拉取 / 手动录入。
/// 红线：模块绝不编造价格；拿不到数据一律返回 null / 空。
import 'dart:io';

import 'package:drive_track/fuel_price.dart';
import 'package:flutter_test/flutter_test.dart';

const _sampleSheet = '''
{
  "publishDate": "2026-12-10",
  "source": "测试发布源",
  "provinces": [
    {"province": "广东", "prices": {"diesel0": 7.1, "gas92": 7.6, "gas95": 8.2, "gas98": 9.5}},
    {"province": "北京", "prices": {"gas92": 7.7, "gas95": 8.3}}
  ]
}
''';

void main() {
  group('FuelPriceSheet.parse', () {
    test('正确解析发布日 / 来源 / 各省各标号', () {
      final sheet = FuelPriceSheet.parse(_sampleSheet);
      expect(sheet, isNotNull);
      expect(sheet!.publishDate, '2026-12-10');
      expect(sheet.source, '测试发布源');
      expect(sheet.provinceNames, containsAll(['广东', '北京']));
      final gd = sheet.forProvince('广东')!;
      expect(gd.priceOf('gas92'), 7.6);
      expect(gd.priceOf('gas101'), isNull, reason: '缺失标号不补数');
      expect(sheet.forProvince('不存在'), isNull);
    });

    test('坏 JSON / 缺发布日 / 无有效省份均返回 null', () {
      expect(FuelPriceSheet.parse('not json'), isNull);
      expect(FuelPriceSheet.parse('{"provinces":[]}'), isNull);
      expect(
        FuelPriceSheet.parse('{"publishDate":"2026-01-01","provinces":[]}'),
        isNull,
      );
      // 非正数价格被丢弃；某省全非正数则该省无效。
      expect(
        FuelPriceSheet.parse(
          '{"publishDate":"2026-01-01","provinces":[{"province":"X","prices":{"gas92":0}}]}',
        ),
        isNull,
      );
    });
  });

  group('fetchFuelPriceSheet', () {
    test('依次尝试多源，取第一个成功的表', () async {
      final urls = <Uri>[];
      Future<String?> fake(Uri url) async {
        urls.add(url);
        if (url.host.contains('jsdmirror')) return 'bad json';
        if (url.host.contains('jsdelivr')) return _sampleSheet;
        return _sampleSheet;
      }

      final sheet = await fetchFuelPriceSheet(fetcher: fake);
      expect(sheet, isNotNull);
      expect(sheet!.forProvince('广东')?.priceOf('gas95'), 8.2);
      expect(urls.length, 2, reason: '第一个源解析失败才试第二个');
    });

    test('全部源失败返回 null，不编造价格', () async {
      final sheet = await fetchFuelPriceSheet(fetcher: (_) async => null);
      expect(sheet, isNull);
    });

    test('FuelPriceService 禁用时不发任何请求', () async {
      var called = false;
      final service = FuelPriceService(
        enabled: false,
        fetcher: (_) async {
          called = true;
          return _sampleSheet;
        },
      );
      expect(await service.fetchSheet(), isNull);
      expect(called, isFalse);
    });

    test('每次请求带时间戳绕过 CDN 缓存，自动更新才生效', () async {
      final urls = <Uri>[];
      Future<String?> fake(Uri url) async {
        urls.add(url);
        return null;
      }

      await fetchFuelPriceSheet(fetcher: fake);
      expect(urls, hasLength(kFuelPriceSources.length));
      for (final uri in urls) {
        expect(uri.host, isNotEmpty);
        expect(uri.queryParameters['t'], isNotEmpty);
      }
    });

    test('指定 sheetUrl 时只请求该源', () async {
      final urls = <Uri>[];
      Future<String?> fake(Uri url) async {
        urls.add(url);
        return _sampleSheet;
      }

      final sheet = await fetchFuelPriceSheet(
        fetcher: fake,
        sheetUrl: 'https://example.com/oil.json',
      );
      expect(sheet, isNotNull);
      expect(urls, hasLength(1));
      expect(urls.single.host, 'example.com');
      expect(urls.single.queryParameters['t'], isNotEmpty);
    });
  });

  group('运营方发布的真实油价表', () {
    test('data/fuel-prices.json 可解析且不含编造价格', () {
      final file = File('data/fuel-prices.json');
      expect(file.existsSync(), isTrue, reason: '运营方需发布真实油价表');
      final sheet = FuelPriceSheet.parse(file.readAsStringSync());
      expect(sheet, isNotNull);
      expect(RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(sheet!.publishDate), isTrue);
      expect(sheet.source, isNotEmpty);
      expect(sheet.provinces.length, greaterThanOrEqualTo(25));
      for (final p in sheet.provinces) {
        expect(p.priceOf('gas92'), greaterThan(0));
        expect(p.priceOf('gas95'), greaterThan(0));
      }
    });
  });

  group('自动定位省份匹配', () {
    test('从逆地理地址匹配已知省份，长名优先', () {
      const known = ['广东', '北京', '内蒙古', '黑龙江'];
      expect(matchProvinceFromAddress('中国广东省深圳市南山区', known), '广东');
      expect(matchProvinceFromAddress('北京市朝阳区', known), '北京');
      expect(matchProvinceFromAddress('内蒙古自治区呼和浩特市', known), '内蒙古');
      expect(matchProvinceFromAddress('黑龙江省哈尔滨市', known), '黑龙江');
    });

    test('地址为空 / 无已知省份 / 都不命中返回 null', () {
      expect(matchProvinceFromAddress(null, ['广东']), isNull);
      expect(matchProvinceFromAddress('   ', ['广东']), isNull);
      expect(matchProvinceFromAddress('中国广东省', const []), isNull);
      expect(matchProvinceFromAddress('中国江苏省', ['广东']), isNull);
    });

    test('全国省份常量含 31 个省级行政区且能匹配', () {
      expect(kChinaProvinceNames.length, 31);
      expect(kChinaProvinceNames, containsAll(['广东', '北京', '内蒙古', '新疆']));
      expect(
        matchProvinceFromAddress('中国广西壮族自治区南宁市', kChinaProvinceNames),
        '广西',
      );
    });
  });

  group('手动录入', () {
    test('解析与回环：非正数丢弃、坏数据整条跳过', () {
      final list = parseManualPrices(
        '[{"province":"广东","prices":{"gas92":7.6,"gas95":-1},"updatedDate":"2026-12-10"},'
        '{"province":"","prices":{"gas92":7.6}},'
        '{"province":"北京","prices":{}},'
        '"garbage"]',
      );
      expect(list.length, 1);
      expect(list.first.province, '广东');
      expect(list.first.priceOf('gas92'), 7.6);
      expect(list.first.priceOf('gas95'), isNull);
      final roundTrip = parseManualPrices(encodeManualPrices(list));
      expect(roundTrip.length, 1);
      expect(roundTrip.first.priceOf('gas92'), 7.6);
    });
  });
}
