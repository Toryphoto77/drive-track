/// 启动图标默认方向盘回归测试（v1.5.2）。
///
/// 根因：v1.5.0 之前默认启动图标是红赛车——AndroidManifest 的
/// application 图标、默认启用的 LauncherRed alias、LauncherBlue 垫片
/// 与 Android 12+ 系统启动画面（values-v31 的
/// windowSplashScreenAnimatedIcon）全都指向 @mipmap/ic_launcher_red。
/// 后果有两处：① 更新/安装时系统显示红赛车图标；② 冷启动时系统启动
/// 画面在 Flutter 首帧之前全屏闪过一帧红赛车（OnePlus 13 / Android 15
/// 实测）。v1.5.2 起四处统一改为方向盘 @mipmap/ic_launcher_steering，
/// 红赛车 PNG（5 个密度）已删除；此处校验 Manifest 与 v31 样式文本，
/// 防红赛车图标以任何一处回来。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('默认启动图标是方向盘：application 图标与默认 alias 均指向 steering', () {
    final manifest =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    // application 图标。
    expect(manifest, contains('android:icon="@mipmap/ic_launcher_steering"'));
    expect(manifest,
        contains('android:roundIcon="@mipmap/ic_launcher_steering"'));
    // 默认启用的 LauncherRed alias（名字保留，组件身份跨升级粘性，
    // 见 Manifest 注释）图标也是方向盘。
    final redAt = manifest.indexOf('android:name=".LauncherRed"');
    expect(redAt, greaterThan(0));
    final redBlock = manifest.substring(redAt, redAt + 600);
    expect(redBlock, contains('@mipmap/ic_launcher_steering'));
    expect(redBlock, contains('android:enabled="true"'));
    // 全文不再出现红赛车图标引用。
    expect(manifest, isNot(contains('ic_launcher_red')));
  });

  test('冷启动系统启动画面不再画图标（v1.6.0）', () {
    // v1.6.0：系统 SplashScreen 的图标改为全透明 drawable，只留纯黑底。
    // 原因：系统图标 + Flutter 品牌启动页图标会连续出现两次，看起来就是
    // “进 APP 闪过一帧图标”。TEST72 起 Android 13+ 系统启动窗口改
    // iconless（values-v33），品牌图标只在 Flutter 启动页画一次。
    final styles = File('android/app/src/main/res/values-v31/styles.xml')
        .readAsStringSync();
    expect(
      styles,
      contains(
          '<item name="android:windowSplashScreenAnimatedIcon">@drawable/splash_transparent</item>'),
    );
    expect(styles, contains('<item name="android:windowSplashScreenAnimationDuration">0</item>'));
    expect(
      File('android/app/src/main/res/drawable/splash_transparent.xml').existsSync(),
      isTrue,
    );
    expect(styles, isNot(contains('ic_launcher_red')));
    expect(      styles,
      contains('<item name="android:windowSplashScreenBackground">@android:color/black</item>'));
    // TEST72：图标底板改透明，避免部分 ROM 画成白色圆角方块。
    expect(
      styles,
      contains('<item name="android:windowSplashScreenIconBackgroundColor">@android:color/transparent</item>'),
    );
  });

  test('废弃的 Flutter assets 与旧 adaptive 启动图标已清理', () {
    for (final f in [
      'assets/app_icon.png',
      'assets/app_icon_red.png',
      'assets/app_icon_rb17.png',
      'assets/app_icon_valkyrie.png',
      'android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml',
      'android/app/src/main/res/drawable/ic_launcher_background.xml',
    ]) {
      expect(File(f).existsSync(), isFalse, reason: f);
    }
    expect(File('assets/app_icon_steering.png').existsSync(), isTrue);
    expect(File('assets/app_icon_checkered.png').existsSync(), isTrue);
    for (final density in ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
      expect(
          File('android/app/src/main/res/mipmap-$density/ic_launcher_steering.png')
              .existsSync(),
          isTrue);
      expect(
          File('android/app/src/main/res/mipmap-$density/ic_launcher_checkered.png')
              .existsSync(),
          isTrue);
      // alias 粘性：rb17/valkyrie mipmap 仍保留
      expect(
          File('android/app/src/main/res/mipmap-$density/ic_launcher_rb17.png')
              .existsSync(),
          isTrue);
      expect(
          File('android/app/src/main/res/mipmap-$density/ic_launcher.png')
              .existsSync(),
          isFalse,
          reason: 'legacy ic_launcher.png should be gone');
    }
  });

  test('红赛车启动图标 PNG 已从各密度 mipmap 目录删除', () {
    for (final density in ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
      final file = File(
          'android/app/src/main/res/mipmap-$density/ic_launcher_red.png');
      expect(file.existsSync(), isFalse,
          reason: 'mipmap-$density/ic_launcher_red.png 仍在');
      // 方向盘图标各密度齐全。
      final steering = File(
          'android/app/src/main/res/mipmap-$density/ic_launcher_steering.png');
      expect(steering.existsSync(), isTrue,
          reason: 'mipmap-$density/ic_launcher_steering.png 缺失');
    }
  });
}
