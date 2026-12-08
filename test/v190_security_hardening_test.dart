/// v1.9.0 安全加固第一批 + 第二批回归测试（只改代码、不打包）：
/// - Manifest 接线网络安全配置，公网禁明文；
/// - release 开 R8 混淆与资源压缩，保留 Flutter 引擎；
/// - 原生实现签名完整性、Root/调试/Frida 检测、云端证书锁定（TOFU）；
/// - Dart 侧暴露安全接口，证书锁定为旁路检测不阻断请求。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  String read(String rel) =>
      File('${Directory.current.path}/$rel').readAsStringSync();

  group('明文流量收紧', () {
    test('Manifest 引用网络安全配置且关闭全局明文', () {
      final xml = read('android/app/src/main/AndroidManifest.xml');
      expect(xml, contains('android:networkSecurityConfig="@xml/network_security_config"'));
      expect(xml, contains('android:usesCleartextTraffic="false"'));
      expect(xml, isNot(contains('android:usesCleartextTraffic="true"')));
    });

    test('网络安全配置默认禁明文，仅放行回环与本地相机网关', () {
      final xml = read('android/app/src/main/res/xml/network_security_config.xml');
      expect(xml, contains('cleartextTrafficPermitted="false"'));
      expect(xml, contains('cleartextTrafficPermitted="true"'));
      expect(xml, contains('192.168.2.1')); // DJI 相机 AP
      expect(xml, contains('10.5.5.1')); // GoPro AP
    });
  });

  group('release 混淆与资源压缩', () {
    test('build.gradle 开启 minify / shrink 并挂 proguard 规则', () {
      final gradle = read('android/app/build.gradle.kts');
      expect(gradle, contains('isMinifyEnabled = true'));
      expect(gradle, contains('isShrinkResources = true'));
      expect(gradle, contains('proguard-rules.pro'));
    });

    test('R8 规则保留 Flutter 引擎与四大组件', () {
      final pro = read('android/app/proguard-rules.pro');
      expect(pro, contains('-keep class io.flutter.** { *; }'));
      expect(pro, contains('extends android.app.Activity'));
      expect(pro, contains('extends android.app.Service'));
      expect(pro, contains('MainActivity'));
    });
  });

  group('签名完整性与运行环境检测', () {
    test('原生实现签名 SHA-256 与双白名单', () {
      final kt = read(
        'android/app/src/main/kotlin/com/chixi/drive_track/MainActivity.kt',
      );
      expect(kt, contains('currentSignatureSha256'));
      expect(kt, contains('isSignatureTrusted'));
      expect(kt, contains('TRUSTED_SIGNATURES'));
      // release 与 debug 两个指纹都在白名单
      expect(kt, contains('5ba8fb8fdb0cd7bfe9058c550e5d1f80f1fe7bb17b6a82079a5021e7b7cd6114'));
      expect(kt, contains('44fa2ac13c3c1a5b8c7e312571c235e456bdc8cc2712730b228ce4bf316'));
    });

    test('检测 Root / 调试器 / Frida，只上报不私自杀进程', () {
      final kt = read(
        'android/app/src/main/kotlin/com/chixi/drive_track/MainActivity.kt',
      );
      expect(kt, contains('isDeviceRooted'));
      expect(kt, contains('detectDebugAndHooks'));
      expect(kt, contains('fridaDetected'));
      expect(kt, contains('debuggerConnected'));
      expect(kt, contains('"getAppIntegrity"'));
    });

    test('Dart 侧暴露 getAppIntegrity 接口', () {
      final native = read('lib/native.dart');
      expect(native, contains('getAppIntegrity'));
      expect(native, contains("invokeMethod('getAppIntegrity')"));
    });
  });

  group('证书锁定（TOFU）', () {
    test('原生只认云端网关域名，变更只上报不阻断', () {
      final kt = read(
        'android/app/src/main/kotlin/com/chixi/drive_track/MainActivity.kt',
      );
      expect(kt, contains('checkCloudCertPin'));
      expect(kt, contains('api.tcloudbasegateway.com'));
      expect(kt, contains('"changed"'));
      expect(kt, contains('"status" to "new"'));
    });

    test('云端请求以旁路方式触发 pin 校验，不 await', () {
      final cloud = read('lib/cloud_service.dart');
      expect(cloud, contains('_pinHostIfNeeded'));
      expect(cloud, contains('unawaited(_pinHostIfNeeded())'));
      expect(cloud, contains('Native.checkCloudCertPin(host)'));
      expect(cloud, contains("_pinnedHosts.add(host)"));
    });
  });
}
