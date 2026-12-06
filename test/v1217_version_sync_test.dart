/// 版本同步测试：打包版本以 pubspec.yaml 为唯一来源，
/// build-apk*.sh 从 pubspec 解析版本后注入 APP_VERSION / APP_VERSION_CODE，
/// 关于页读取 kAppVersionName/Code；默认值来自 sync_version.sh 生成的
/// app_version.g.dart（同样由 pubspec 派生），调试包也不会显示旧基线。
///
/// 本文件不依赖跨路契约（不碰 Lap / LapTimer 新 API），
/// 可独立编译运行.

import 'dart:io';

import 'package:drive_track/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// 与 build-apk*.sh / tools/release_gate.sh 一致的版本解析。
final RegExp _versionLine = RegExp(
  r'^version:[ \t]*([^+\s]*)\+(\d+)\r?[ \t]*$',
  multiLine: true,
);

List<String> _buildScripts() {
  final names = Directory.current
      .listSync()
      .whereType<File>()
      .map((f) => f.uri.pathSegments.last)
      .where((name) => RegExp(r'^build-apk.*\.sh$').hasMatch(name))
      .toList();
  names.sort();
  return names;
}

void main() {
  test('UpdateService 对外更新基线为 1.8.4+5004', () {
    expect(UpdateService.currentVersionName, '1.8.4');
    expect(UpdateService.currentVersionCode, 5004);
  });

  test('pubspec.yaml 版本能被新正则正确解析', () {
    final content = File('pubspec.yaml').readAsStringSync();
    final match = _versionLine.firstMatch(content);
    expect(match, isNotNull, reason: 'version 行应形如 1.8.5-test47+7052');
    final name = match!.group(1)!;
    final code = match.group(2)!;
    expect(name, isNotEmpty);
    expect(int.tryParse(code), isNotNull);
  });

  test('生成的 app_version.g.dart 与 pubspec 单一来源一致', () {
    final content = File('pubspec.yaml').readAsStringSync();
    final match = _versionLine.firstMatch(content)!;
    final name = match.group(1)!;
    final code = int.parse(match.group(2)!);
    final generated = File('lib/app_version.g.dart').readAsStringSync();
    expect(generated, contains("kPubspecVersionName = '$name'"));
    expect(generated, contains('kPubspecVersionCode = $code'));
    // 未注入 --dart-define 的调试/测试包也显示真实版本。
    expect(kAppVersionName, name);
    expect(kAppVersionCode, code);
  });

  test('build-apk*.sh 都注入 APP_VERSION 且不再用旧正则', () {
    final scripts = _buildScripts();
    // 原有 6 个脚本必有；新增 build-apk-universal-release.sh 通用包入口后为 7 个。
    expect(scripts.length, greaterThanOrEqualTo(6),
        reason: '根目录至少应有 6 个 build-apk*.sh，实际 ${scripts.length}');
    for (final path in scripts) {
      final content = File(path).readAsStringSync();
      expect(content.contains('--dart-define=APP_VERSION='), isTrue,
          reason: '$path 未注入 APP_VERSION');
      expect(content.contains('--dart-define=APP_VERSION_CODE='), isTrue,
          reason: '$path 未注入 APP_VERSION_CODE');
      expect(content.contains(r'\([0-9][0-9.]*\)'), isFalse,
          reason: '$path 仍含旧的只认数字版本的正则');
    }
  });

  test('关于页不再硬编码 1.8.4，改用构建期常量', () {
    final content = File('lib/about_page.dart').readAsStringSync();
    expect(content, contains('kAppVersionName'));
    expect(content, contains('kAppVersionCode'));
    expect(content, isNot(contains('1.8.4')));
    expect(content, isNot(contains('5004')));
  });

  test('打包脚本产物名为 DriveTrack-v<版本>-release-arm64-v8a.apk', () {
    final content = File('build-apk-release.sh').readAsStringSync();
    // 文件名由脚本从 pubspec 动态读 VERSION 拼出，脚本里是模板不是字面量。
    expect(content, contains('DriveTrack-v\${VERSION}-release-arm64-v8a.apk'));
    expect(content, isNot(contains('1.3.7')));
  });

  test('当前 versionCode 高于历史分 ABI 最大值 4082', () {
    expect(UpdateService.currentVersionCode, greaterThan(4082));
  });

  test('三架构打包脚本强制统一 versionCode', () {
    for (final path in const [
      'build-apk-release.sh',
      'build-apk-armeabi-v7a-release.sh',
      'build-apk-x86_64-release.sh',
    ]) {
      final content = File(path).readAsStringSync();
      expect(content, contains('-Pforce-version-code-ignoring-abi=true'),
          reason: path);
    }
  });
}
