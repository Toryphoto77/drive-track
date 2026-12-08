import 'dart:io';

import 'package:drive_track/app_locale.dart';
import 'package:drive_track/dt_page_route.dart';
import 'package:drive_track/feed_page.dart';
import 'package:drive_track/hold_to_end_button.dart';
import 'package:drive_track/settings_home_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> main() async {
  // 只隔离测试环境：语言切换会写 app_language.txt，widget 测试里没有原生
  // channels，真实 getFilesDir 会卡住；这里把目录指向临时目录即可。
  TestWidgetsFlutterBinding.ensureInitialized();
  final tempDir = await Directory.systemTemp.createTemp('dt_locale_i18n_');
  const nativeChannel = MethodChannel('drivetrack/native');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(nativeChannel, (call) async {
    if (call.method == 'getFilesDir' || call.method == 'getCacheDir') {
      return tempDir.path;
    }
    return null;
  });
  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  tearDown(() async {
    await LocaleController.instance.setLang(AppLang.zh);
  });

  test('no saved preference stays Chinese', () {
    expect(LocaleController.instance.lang, AppLang.zh);
    expect(const S(true).t('首页', 'Home'), '首页');
    expect(const S(false).t('首页', 'Home'), 'Home');
  });

  test('page transition is a short fade-slide', () {
    // 240ms：转场够短，点开页面不把等待感算进加载时间。
    expect(kDtPageTransition.inMilliseconds, inInclusiveRange(220, 260));
    final route = DtPageRoute<void>(builder: (_) => const SizedBox());
    expect(route.transitionDuration, kDtPageTransition);
  });

  testWidgets('language switch rebuilds visible copy without restart', (
    tester,
  ) async {
    await LocaleController.instance.setLang(AppLang.zh);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => LocaleScope(
          controller: LocaleController.instance,
          child: child ?? const SizedBox.shrink(),
        ),
        home: Builder(
          builder: (context) {
            return Column(
              children: [
                Text(S.of(context).t('首页', 'Home')),
                const LanguageSwitch(),
              ],
            );
          },
        ),
      ),
    );
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('中文'), findsOneWidget);
    await tester.tap(find.text('English'));
    await tester.pump();
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('首页'), findsNothing);
    expect(LocaleController.instance.lang, AppLang.en);
  });

  testWidgets('settings language row opens a plain secondary list', (
    tester,
  ) async {
    await LocaleController.instance.setLang(AppLang.zh);
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => LocaleScope(
          controller: LocaleController.instance,
          child: child ?? const SizedBox.shrink(),
        ),
        home: SettingsHomePage(
          onOpenPermission: () {},
          onOpenTheme: () {},
          onOpenVoice: () {},
          onOpenTrack: () {},
          onOpenLocation: () {},
          onOpenMapImport: () {},
          countdownVibration: false,
          onCountdownVibrationChanged: (_) {},
          videoRecording: false,
          onVideoRecordingChanged: (_) {},
          trimPrivacy: true,
          onTrimPrivacyChanged: (_) {},
        ),
      ),
    );
    await tester.tap(find.text('语言'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('选择界面语言'), findsOneWidget);
    expect(find.byType(LanguageSwitch), findsNothing);
    expect(find.text('中文'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);

    await tester.tap(find.text('English'));
    await tester.pump();
    expect(LocaleController.instance.lang, AppLang.en);
    expect(find.text('Choose app language'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
  });

  testWidgets('language list fits 320 width with larger text', (tester) async {
    await LocaleController.instance.setLang(AppLang.zh);
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => LocaleScope(
          controller: LocaleController.instance,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: LanguageSettingsPage(),
        ),
      ),
    );

    expect(find.text('选择界面语言'), findsOneWidget);
    expect(find.text('中文'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('feed page and shared UI texts follow language switch', (
    tester,
  ) async {
    await LocaleController.instance.setLang(AppLang.zh);
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Widget app() => MaterialApp(
      builder: (context, child) => LocaleScope(
        controller: LocaleController.instance,
        child: child ?? const SizedBox.shrink(),
      ),
      home: const Scaffold(body: FeedPage()),
    );
    await tester.pumpWidget(app());
    await tester.pump();
    // TEST83 动态页：顶部四个文字标签（推荐/赛道/街道/关注），无统计 hero 卡。
    expect(find.text('推荐'), findsOneWidget);
    expect(find.text('赛道'), findsOneWidget);
    expect(find.text('街道'), findsOneWidget);
    expect(find.text('关注'), findsOneWidget);
    // 切英文后核心文案随语言更新（LocaleScope 监听 controller 重建子树）。
    // setLang 会写 app_language.txt；widget 测试里文件 I/O 必须走 runAsync。
    await tester.runAsync(() => LocaleController.instance.setLang(AppLang.en));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('For you'), findsOneWidget);
    expect(find.text('Track'), findsOneWidget);
    expect(find.text('Street'), findsOneWidget);
    expect(find.text('Followed'), findsOneWidget);
    expect(find.text('推荐'), findsNothing);
  });

  testWidgets('hold to end fills only while held and cancels on release', (
    tester,
  ) async {
    var ended = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HoldToEndButton(
            label: '长按结束',
            onComplete: () => ended++,
            holdDuration: const Duration(milliseconds: 700),
          ),
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('长按结束')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(ended, 0);
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 500));
    expect(ended, 0);

    final held = await tester.startGesture(tester.getCenter(find.text('长按结束')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(ended, 1);
    await held.up();
  });
}
