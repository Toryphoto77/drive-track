/// 附近赛道导航按钮回归测试：
/// 1. 按钮是纯箭头图标，不再带“导航”文字；
/// 2. Dart 侧 startNavigation 参数透传且把原生 bool 正确解析；
/// 3. Android 侧确实实现了 MethodChannel 分支，并显式支持
///    高德 / 百度 / 腾讯 / Google Maps + geo: 兜底；
/// 4. Android 11+ 的 <queries> 包可见性声明齐全（否则 resolveActivity
///    会误判未安装，表现为“点了没反应”）。
import 'dart:io';

import 'package:drive_track/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('drivetrack/native');
  Map<dynamic, dynamic>? lastArgs;

  setUp(() {
    lastArgs = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'startNavigation') {
        lastArgs = call.arguments as Map<dynamic, dynamic>;
        return true;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  String read(String rel) =>
      File('${Directory.current.path}/$rel').readAsStringSync();

  test('Native.startNavigation 透传坐标与名称，并把 true 解析为成功', () async {
    final ok = await Native.startNavigation(
      lat: 31.2304,
      lon: 121.4737,
      name: '上海国际赛车场',
    );
    expect(ok, isTrue);
    expect(lastArgs!['lat'], equals(31.2304));
    expect(lastArgs!['lon'], equals(121.4737));
    expect(lastArgs!['name'], equals('上海国际赛车场'));
  });

  test('附近赛道导航按钮只有箭头图标，没有文字', () {
    final src = read('lib/nearby_tracks_page.dart');
    expect(src, contains('Icons.navigation'));
    expect(src, contains('Tooltip('));
    expect(src, isNot(contains("Text('导航'")));
    expect(src, contains('_navigateTo(hit)'));
  });

  test('Dart 侧对调起失败有 SnackBar 兜底，不再静默无反应', () {
    final src = read('lib/nearby_tracks_page.dart');
    expect(src, contains('try {'));
    expect(src, contains("catch (_)"));
    expect(src, contains('showSnackBar'));
  });

  test('Android 原生实现 startNavigation 并覆盖四个地图 App + geo 兜底', () {
    final kt = read(
      'android/app/src/main/kotlin/com/chixi/drive_track/MainActivity.kt',
    );
    expect(kt, contains('"startNavigation" ->'));
    expect(kt, contains('private fun startMapNavigation'));
    expect(kt, contains('com.autonavi.minimap'));
    expect(kt, contains('com.baidu.BaiduMap'));
    expect(kt, contains('com.tencent.map'));
    expect(kt, contains('com.google.android.apps.maps'));
    expect(kt, contains('amapuri://route/plan/'));
    expect(kt, contains('baidumap://map/direction'));
    expect(kt, contains('qqmap://map/routeplan'));
    expect(kt, contains('www.google.com/maps/dir/'));
    expect(kt, contains('geo:'));
    expect(kt, contains('Intent.createChooser'));
  });

  test('Manifest 声明四个地图 App 的包可见性', () {
    final xml = read('android/app/src/main/AndroidManifest.xml');
    expect(xml, contains('<queries>'));
    for (final pkg in [
      'com.autonavi.minimap',
      'com.baidu.BaiduMap',
      'com.tencent.map',
      'com.google.android.apps.maps',
    ]) {
      expect(xml, contains('<package android:name="$pkg" />'), reason: '$pkg 必须可见');
    }
  });
}
