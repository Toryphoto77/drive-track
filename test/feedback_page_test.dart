import 'dart:io';

import 'package:drive_track/about_page.dart';
import 'package:drive_track/app_locale.dart';
import 'package:drive_track/app_notice.dart';
import 'package:drive_track/feedback_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _descriptionKey = Key('feedbackDescriptionField');
const _contactKey = Key('feedbackContactField');
const _submitKey = Key('feedbackSubmitButton');

void _useLargeTestSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(600, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _pumpFeedback(
  WidgetTester tester, {
  Future<bool> Function(String url)? openUrl,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: FeedbackPage(
        versionName: '1.8.5-test61',
        packageName: 'com.drivetrack.test',
        openUrl: openUrl,
      ),
    ),
  );
}

Future<void> _submit(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(_submitKey));
  await tester.tap(find.byKey(_submitKey));
  await tester.pump();
}

void main() {
  setUp(() {
    LocaleController.instance.lang = AppLang.zh;
  });

  tearDown(() {
    dismissAppNotice(animate: false);
  });

  group('反馈邮件纯函数', () {
    test('mailto 固定收件人，并正确编码主题和正文', () {
      const s = S(true);
      const subject = 'DriveTrack 意见反馈 · 功能建议';
      final body = buildFeedbackBody(
        type: '功能建议',
        description: '增加赛道导出 & 分享\n第二行',
        contact: 'driver+test@example.com',
        versionName: '1.8.5-test61',
        packageName: 'com.drivetrack.test',
        operatingSystem: 'android',
        s: s,
      );
      final uri = buildFeedbackMailto(subject: subject, body: body);

      expect(uri.scheme, 'mailto');
      expect(uri.path, kFeedbackRecipient);
      expect(kFeedbackRecipient, 'tao.wangcnh@foxmail.com');
      expect(uri.queryParameters['subject'], subject);
      expect(uri.queryParameters['body'], body);
      expect(uri.toString(), contains(Uri.encodeQueryComponent(subject)));
      expect(uri.toString(), contains('%0A'));
      expect(uri.toString(), isNot(contains('导出 & 分享')));
    });

    test('正文保留真实输入并附版本、包名和平台摘要', () {
      final body = buildFeedbackBody(
        type: '问题反馈',
        description: '  回放时速度显示异常。  ',
        contact: '  tester@example.com  ',
        versionName: '9.8.7-test',
        packageName: 'cn.drivetrack.feedback',
        operatingSystem: 'test-platform',
        s: const S(true),
      );

      expect(body, contains('问题反馈'));
      expect(body, contains('回放时速度显示异常。'));
      expect(body, isNot(contains('  回放时速度显示异常。  ')));
      expect(body, contains('tester@example.com'));
      expect(body, contains('9.8.7-test'));
      expect(body, contains('cn.drivetrack.feedback'));
      expect(body, contains('test-platform'));
    });

    test('联系方式为空时正文不写联系方式行', () {
      final body = buildFeedbackBody(
        type: '其他',
        description: '详细内容',
        contact: '   ',
        versionName: '1.0.0',
        packageName: 'com.example.app',
        operatingSystem: 'android',
        s: const S(true),
      );

      expect(body, isNot(contains('联系方式')));
      expect(body, isNot(contains('Contact')));
    });
  });

  testWidgets('详细描述为空或全为空白时阻止调起邮件并提示必填', (tester) async {
    _useLargeTestSurface(tester);
    var openCount = 0;
    await _pumpFeedback(
      tester,
      openUrl: (_) async {
        openCount++;
        return true;
      },
    );

    await _submit(tester);
    expect(find.text('请填写详细描述'), findsOneWidget);
    expect(openCount, 0);

    await tester.enterText(find.byKey(_descriptionKey), '  \n\t  ');
    await _submit(tester);
    expect(find.text('请填写详细描述'), findsOneWidget);
    expect(openCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('成功调起后只提示在邮件应用中确认发送', (tester) async {
    _useLargeTestSurface(tester);
    String? openedUrl;
    await _pumpFeedback(
      tester,
      openUrl: (url) async {
        openedUrl = url;
        return true;
      },
    );
    await tester.enterText(find.byKey(_descriptionKey), '希望支持数据导出');
    await _submit(tester);

    expect(openedUrl, isNotNull);
    expect(Uri.parse(openedUrl!).path, kFeedbackRecipient);
    expect(Uri.parse(openedUrl!).queryParameters['body'], contains('希望支持数据导出'));
    expect(find.text('已打开邮件应用，请在邮件应用中确认发送'), findsOneWidget);
    expect(find.textContaining('已发送'), findsNothing);
    dismissAppNotice(animate: false);
    await tester.pump();
  });

  testWidgets('无邮件应用时复制收件人、主题和正文并明确提示', (tester) async {
    _useLargeTestSurface(tester);
    String? clipboardText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardText = (call.arguments as Map)['text'] as String;
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await _pumpFeedback(tester, openUrl: (_) async => false);
    await tester.enterText(find.byKey(_descriptionKey), '闪退发生在回放页');
    await tester.enterText(find.byKey(_contactKey), 'driver@example.com');
    await _submit(tester);

    expect(find.text('未找到可用邮件应用，收件人、主题和正文已复制到剪贴板。'), findsOneWidget);
    expect(clipboardText, contains(kFeedbackRecipient));
    expect(clipboardText, contains('主题'));
    expect(clipboardText, contains('正文'));
    expect(clipboardText, contains('闪退发生在回放页'));
    expect(clipboardText, contains('driver@example.com'));
    dismissAppNotice(animate: false);
    await tester.pump();
  });

  testWidgets('页面显示真实版本、包名与当前平台摘要', (tester) async {
    _useLargeTestSurface(tester);
    await _pumpFeedback(tester);

    expect(find.textContaining('1.8.5-test61'), findsWidgets);
    expect(find.textContaining('com.drivetrack.test'), findsOneWidget);
    expect(find.textContaining(Platform.operatingSystem), findsOneWidget);
  });

  testWidgets('关于页意见反馈入口推送独立页面并传递版本信息', (tester) async {
    _useLargeTestSurface(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const AboutPage(
          versionName: '7.6.5-feedback',
          packageName: 'cn.drivetrack.about_test',
        ),
      ),
    );
    await tester.pump();

    await tester.scrollUntilVisible(
      find.text('意见反馈'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('意见反馈'));
    await tester.pumpAndSettle();

    expect(find.byType(FeedbackPage), findsOneWidget);
    final page = tester.widget<FeedbackPage>(find.byType(FeedbackPage));
    expect(page.versionName, '7.6.5-feedback');
    expect(page.packageName, 'cn.drivetrack.about_test');
    expect(find.text('详细描述'), findsOneWidget);
  });
}
