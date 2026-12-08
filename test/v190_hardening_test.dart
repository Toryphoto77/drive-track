/// 本轮只改代码、不打包的回归测试：
/// - 赛道资源不再以明文 JSON 打进 APK，内置种子改为校验过的加密包；
/// - 赛道库 UI 与服务不再提供导出；
/// - 动态页用户名下方展示车型（本机 + 云端）；
/// - 车型库扩充且新增条目有核验标记，未核实参数不冒充真值。
import 'dart:io';

import 'package:drive_track/vehicle_catalog.dart';
import 'package:drive_track/vehicle_profile.dart' show VehicleMode;
import 'package:flutter_test/flutter_test.dart';

void main() {
  String read(String rel) =>
      File('${Directory.current.path}/$rel').readAsStringSync();

  group('赛道资源加密种子', () {
    test('pubspec 不再把明文 manifest / packages 打进 APK', () {
      final yaml = read('pubspec.yaml');
      expect(yaml, contains('assets/tracks/tracks_bundle.dat'));
      expect(yaml, isNot(contains('- data/tracks-manifest.json')));
      expect(yaml, isNot(contains('- data/packages/')));
    });

    test('内置加密包存在且带自定义魔数', () {
      final f = File('${Directory.current.path}/assets/tracks/tracks_bundle.dat');
      expect(f.existsSync(), isTrue);
      final head = f.openSync().readByteSync();
      expect(head, equals(0x44)); // 'D'
    });

    test('Dart 侧解密器校验魔数、长度和校验和', () {
      final src = read('lib/track_library.dart');
      expect(src, contains("kBundledTrackBundleAsset"));
      expect(src, contains('_decodeTrackBundle'));
      expect(src, contains('track bundle magic mismatch'));
      expect(src, contains('track bundle length mismatch'));
      expect(src, contains('track bundle checksum mismatch'));
      expect(src, isNot(contains('rootBundle.loadString(kBundledManifestAsset)')));
    });

    test('Manifest 禁止系统备份应用私有数据', () {
      final xml = read('android/app/src/main/AndroidManifest.xml');
      expect(xml, contains('android:allowBackup="false"'));
    });
  });

  group('赛道资源导出已移除', () {
    test('库页没有导出全部按钮 / 导出菜单项 / 导出实现', () {
      final page = read('lib/track_library_page.dart');
      expect(page, isNot(contains('_exportAll')));
      expect(page, isNot(contains("value: 'export'")));
      expect(page, isNot(contains('导出全部包')));
    });

    test('服务层不再保留 exportPackage 方法', () {
      final svc = read('lib/track_library.dart');
      expect(svc, isNot(contains('Future<String> exportPackage')));
    });
  });

  group('动态页车型展示', () {
    test('云端动态数据模型带车型字段并从公开资料透传', () {
      final feed = read('lib/feed_page.dart');
      final main = read('lib/main.dart');
      expect(feed, contains('final String vehicleModel;'));
      expect(main, contains('vehicleModel: profile?.vehicleModel'));
      expect(feed, contains('vehicleText.isEmpty ? baseLine : vehicleText'));
    });
  });

  group('车型库扩充与核验标记', () {
    test('车系规模覆盖主流汽车与摩托', () {
      expect(vehicleCatalogModels.length, greaterThanOrEqualTo(681));
      final moto = vehicleCatalogModels
          .where((m) => m.mode == VehicleMode.moto)
          .length;
      expect(moto, greaterThanOrEqualTo(140));
    });

    test('新增车系有来源且默认未核实', () {
      final extra = vehicleCatalogModels.where((m) => m.id.contains('-extra-'));
      expect(extra.length, greaterThan(300));
      for (final m in extra) {
        expect(m.trims, isNotEmpty);
        for (final t in m.trims) {
          expect(t.sourceUrl, isNotEmpty);
          expect(t.dataVerified, isFalse);
        }
      }
    });

    test('核验脚本存在，能清点待核实参数', () {
      final tool = File(
        '${Directory.current.path}/tools/verify_vehicle_catalog.py',
      );
      expect(tool.existsSync(), isTrue);
      expect(tool.readAsStringSync(), contains('dataVerified: true'));
    });
  });
}
