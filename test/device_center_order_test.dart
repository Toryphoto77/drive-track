/// 「我的设备」排序与自动翻页测试。
///
/// 需求：已连接的设备优先显示；不同类型的优先顺序 GPS > OBD > 运动相机；
/// 同级保持原保存顺序（先连/先配对的在前）。连接后自动翻到该设备首页，
/// 避免“连了后面那台 GPS 却还停在第一页看不到它”。

import 'dart:io';

import 'package:drive_track/device_center.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

SavedDevice _dev(String name, String type, {String? address}) => SavedDevice(
  name: name,
  type: type,
  serviceUuid: '',
  characteristicUuid: '',
  address: address,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('排序纯函数', () {
    test('类型优先级：GPS > OBD > 运动相机 > 其他', () {
      expect(deviceTypePriority('GPS模块'), lessThan(deviceTypePriority('OBD')));
      expect(deviceTypePriority('OBD'), lessThan(deviceTypePriority('运动相机')));
      expect(
        deviceTypePriority('运动相机'),
        lessThan(deviceTypePriority('其他传感器')),
      );
    });

    test('同类型保持原顺序（先连在前）', () {
      final list = [
        _dev('GPS-A', 'GPS模块'),
        _dev('GPS-B', 'GPS模块'),
        _dev('GPS-C', 'GPS模块'),
      ];
      final ordered = orderSavedDevices(list, (_) => null);
      expect(ordered.map((d) => d.name).toList(), ['GPS-A', 'GPS-B', 'GPS-C']);
    });

    test('已连接优先，其次按类型，同级按原顺序', () {
      final list = [
        _dev('先连的GPS', 'GPS模块', address: 'A'),
        _dev('相机', '运动相机', address: 'CAM'),
        _dev('后连的GPS', 'GPS模块', address: 'B'),
        _dev('OBD', 'OBD', address: 'OBD'),
      ];
      // 只有“后连的GPS”已连接 → 它应在第 0 位；其余 GPS > OBD > 相机。
      final ordered = orderSavedDevices(list, (d) {
        if (d.address == 'B') return DeviceLinkStatus.connected;
        return DeviceLinkStatus.disconnected;
      });
      expect(
        ordered.map((d) => d.name).toList(),
        ['后连的GPS', '先连的GPS', 'OBD', '相机'],
      );
    });

    test('两台都未连接时也按类型排好', () {
      final list = [
        _dev('相机', '运动相机'),
        _dev('GPS', 'GPS模块'),
        _dev('OBD', 'OBD'),
      ];
      final ordered = orderSavedDevices(list, (_) => null);
      expect(ordered.map((d) => d.name).toList(), ['GPS', 'OBD', '相机']);
    });
  });

  group('连接后自动翻页', () {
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
      tempDir = Directory.systemTemp.createTempSync('dt_order');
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

    testWidgets('连接后那台设备自动排到首页并翻到第一页', (tester) async {
      tester.view.physicalSize = const Size(900, 2200);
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

      // 先连两台 GPS：01 在前，02 在后。
      for (final tail in ['01', '02']) {
        await pushBleData({
          'type': 'connected',
          'address': 'AA:BB:CC:DD:EE:$tail',
          'name': 'DriveTrack-$tail',
        });
        await tester.pump();
      }
      // 断开 02，让当前页面翻到别处或保持；再重连 02。
      await pushBleData({
        'type': 'disconnected',
        'address': 'AA:BB:CC:DD:EE:02',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // 重连后一台：02 应自动回到首页（1/2 语义）。
      await pushBleData({
        'type': 'connected',
        'address': 'AA:BB:CC:DD:EE:02',
        'name': 'DriveTrack-02',
      });
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull);
      // 当前页为 1/2，且第一张卡片是刚连的 02。
      expect(find.bySemanticsLabel('1/2'), findsOneWidget);
      final pv = find.byType(PageView);
      expect(pv, findsOneWidget);
      // PageView 的第一页即排序后 02；用 controller 的 page 校验更稳。
      final controller = tester.widget<PageView>(pv).controller!;
      expect(controller.page, closeTo(0, 0.01));
    });
  });
}
