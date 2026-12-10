import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/device_center.dart';

/// TEST77：设备中心「我的设备」多台设备不再竖直平铺，改为横向可滑动
/// 卡片轮播 + 分页指示点；单台设备保持原卡片，不引入多余滑动手势。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const nativeChannel = MethodChannel('drivetrack/native');
  late Directory tempDir;

  Future<void> pushBleData(Map<String, dynamic> event) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'drivetrack/bleData',
      const StandardMethodCodec().encodeSuccessEnvelope(event),
      (_) {},
    );
  }

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dt_carousel');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (MethodCall call) async {
      switch (call.method) {
        case 'getFilesDir':
          return tempDir.path;
        case 'checkPermissions':
          return {
            'bluetooth': true,
            'location': true,
            'foreground': true,
            'background': true,
            'notifications': true,
            'permanentlyDenied': <String>[],
          };
        case 'listBondedSppDevices':
          return <Map<String, dynamic>>[];
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: const ColorScheme.dark(primary: Color(0xFFE10600)),
        ),
        home: const Scaffold(body: DeviceCenterPage()),
      ),
    );
    await tester.pump();
  }

  testWidgets('多台设备走横向 PageView 轮播，出现分页指示点', (tester) async {
    await pumpPage(tester);
    // 注入三台已连接设备（_rememberDevice 按地址去重落盘）。
    for (final a in ['01', '02', '03']) {
      await pushBleData({
        'type': 'connected',
        'address': 'AA:BB:CC:DD:EE:$a',
        'name': 'DriveTrack-$a',
      });
      await tester.pump();
    }

    // 多台：内层轮播出现，且只有“我的设备”这一张 PageView。
    expect(find.byType(PageView), findsOneWidget);
    expect(find.text('DriveTrack-01'), findsWidgets);
    // 全为已连接、同级按原顺序：01/02/03，最后连的 03 自动翻到首页 1/3
    // 的语义由连接动画落地后给出；这里等动画跑完再断言当前页。
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    final controller = tester.widget<PageView>(find.byType(PageView)).controller!;
    expect(controller.page, closeTo(2, 0.01));
    expect(find.bySemanticsLabel('3/3'), findsOneWidget);

    // 从最后一页往回滑一页：指示点语义更新为 2/3。
    await tester.drag(find.byType(PageView), const Offset(600, 0));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
    expect(find.bySemanticsLabel('2/3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单台设备保持原卡片，不引入 PageView', (tester) async {
    await pumpPage(tester);
    await pushBleData({
      'type': 'connected',
      'address': 'AA:BB:CC:DD:EE:01',
      'name': 'DriveTrack-01',
    });
    await tester.pump();

    expect(find.byType(PageView), findsNothing);
    expect(find.text('DriveTrack-01'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
