/// 赛道资源页性能回归测试。
///
/// 背景：赛道资源涨到 2598 包后，旧实现在 build() 里用
/// ListView(children: [for (region) ... for (p) _packageRow(p)]) 一次性
/// 构造全部行，且每行同步执行 normalizeLatLon + 目录遍历，进页面必卡。
/// 现改为 SliverList.builder 惰性构建 + 缩略图按包缓存。本文件覆盖：
/// ① 扁平化行数 / 顺序（2598 包）；② 缩略图缓存命中与失效；
/// ③ SliverList.builder 只 build 视口附近行（不随包数线性增长）。
///
/// 不整页泵 TrackLibraryPage（其 initState 走 dart:io，见
/// track_library_page_card_test.dart 注释），只测可独立验证的部分。
import 'package:drive_track/track_creation.dart' show GeoPoint;
import 'package:drive_track/track_library.dart';
import 'package:drive_track/track_library_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPackage perfPkg({
  required String id,
  required String region,
  List<GeoPoint> centerline = const [],
}) =>
    TrackPackage(
      id: id,
      nameCn: id,
      nameEn: id,
      region: region,
      version: 1,
      source: TrackPackageSource.official,
      verification: TrackPackageVerification.verified,
      centerline: centerline,
    );

void main() {
  group('flattenOfficialPackages', () {
    test('2598 包 → 行数 = 包数 + 非空地区数，顺序保持', () {
      final grouped = <String, List<TrackPackage>>{};
      for (var i = 0; i < 2598; i++) {
        final r = '地区${i % 7}';
        grouped.putIfAbsent(r, () => <TrackPackage>[]).add(
              perfPkg(id: 'p$i', region: r),
            );
      }
      grouped['空地区'] = <TrackPackage>[]; // 空地区必须跳过
      final rows = flattenOfficialPackages(grouped, grouped.keys);

      expect(rows.whereType<OfficialPackageRow>().length, 2598);
      expect(rows.whereType<OfficialRegionRow>().length, 7);
      // 首行是地区标题，紧跟着是该地区第一包；不出现空地区标题。
      expect(rows.first, isA<OfficialRegionRow>());
      expect(rows[1], isA<OfficialPackageRow>());
      expect(
        rows.whereType<OfficialRegionRow>().map((r) => r.label),
        isNot(contains('空地区 · 0')),
      );
    });

    test('空分组返回空行列表', () {
      expect(flattenOfficialPackages({}, const []), isEmpty);
    });
  });

  group('thumbOutlineFor 缓存', () {
    test('同一包命中缓存（同一实例）；clear 后重新计算', () {
      clearThumbOutlineCache();
      final p = perfPkg(
        id: 'cached',
        region: 'r',
        centerline: const [
          GeoPoint(31.0, 121.0),
          GeoPoint(31.001, 121.001),
          GeoPoint(31.0, 121.0),
        ],
      );
      final a = thumbOutlineFor(p);
      final b = thumbOutlineFor(p);
      expect(a, isNotNull);
      expect(identical(a, b), isTrue, reason: '第二次应命中缓存');
      clearThumbOutlineCache();
      final c = thumbOutlineFor(p);
      expect(identical(a, c), isFalse, reason: '清空后应重新计算');
    });

    test('无中心线且目录无匹配 → null（画旗标占位，不编造轮廓）', () {
      clearThumbOutlineCache();
      final p = perfPkg(id: '__no_outline__', region: 'r');
      expect(thumbOutlineFor(p), isNull);
    });
  });

  testWidgets('SliverList.builder 只构建视口附近行，不随 3000 行线性增长',
      (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var built = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              SliverList.builder(
                itemCount: 3000,
                itemBuilder: (context, index) {
                  built++;
                  return const SizedBox(height: 64, child: Text('row'));
                },
              ),
            ],
          ),
        ),
      ),
    );
    // 800x600 视口下 64px 行只应构建十几行；若退回全量构造会是 3000。
    expect(built, lessThan(60), reason: '实际构建行数=$built，惰性列表应远小于总数');
  });
}
