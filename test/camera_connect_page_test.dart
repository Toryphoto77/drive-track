import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/camera_connect_page.dart';
import 'package:drive_track/camera_guide.dart';
import 'package:drive_track/device_center.dart';

void main() {
  group('v1.2.12 camera brand identification (pure)', () {
    test('FEA6 broadcast identifies GoPro', () {
      expect(
        identifyCameraBrand({
          'address': 'AA:BB:CC:DD:EE:01',
          'name': 'GP-1234',
          'serviceUuids': ['0000fea6-0000-1000-8000-00805f9b34fb'],
        }),
        CameraBrand.gopro,
      );
      // 大小写不敏感。
      expect(
        identifyCameraBrand({
          'address': 'AA:BB:CC:DD:EE:01',
          'name': '',
          'serviceUuids': ['0000FEA6-0000-1000-8000-00805F9B34FB'],
        }),
        CameraBrand.gopro,
      );
    });

    test('name identifies GoPro / Insta360 / DJI without FEA6', () {
      expect(
        identifyCameraBrand({
          'address': 'AA:BB:CC:DD:EE:02',
          'name': 'GoPro Hero 12',
          'serviceUuids': <String>[],
        }),
        CameraBrand.gopro,
      );
      expect(
        identifyCameraBrand({
          'address': 'AA:BB:CC:DD:EE:03',
          'name': 'Insta360 X4',
          'serviceUuids': <String>[],
        }),
        CameraBrand.insta360,
      );
      expect(
        identifyCameraBrand({
          'address': 'AA:BB:CC:DD:EE:04',
          'name': 'DJI Osmo Action 5',
          'serviceUuids': <String>[],
        }),
        CameraBrand.dji,
      );
    });

    test('无过滤扫描发现的空名 DJI（btGpsDeviceStream ble 事件）能进候选列表', () {
      // 回归：DJI Osmo 不广播 FEA6，只能靠无过滤扫描发现；其事件走
      // btGpsDeviceStream（type=ble），空名 + FFF0。相机页必须把它当作 DJI
      // 候选，而不是 unknown 被过滤掉。
      final scanEvent = <String, dynamic>{
        'type': 'ble',
        'address': 'AA:BB:CC:DD:EE:FF',
        'name': '',
        'rssi': -55,
        'serviceUuids': ['0000fff0-0000-1000-8000-00805f9b34fb'],
      };
      final cam = ScannedCamera.fromScan(scanEvent);
      expect(cam.brand, CameraBrand.dji);
      expect(cam.address, 'AA:BB:CC:DD:EE:FF');
      // 与相机页 _cameras 的过滤条件一致：品牌非 unknown 即可进列表。
      expect(cam.brand != CameraBrand.unknown || looksLikeActionCamera(cam.name),
          isTrue);
    });

    test('DJI Action 6 / Nano names and empty-name FFF0 are identified', () {
      for (final name in ['OSMO ACTION 6', 'DJI Nano', 'Action6-1234']) {
        expect(
          identifyCameraBrand({
            'address': 'AA:BB:CC:DD:EE:06',
            'name': name,
            'serviceUuids': <String>[],
          }),
          CameraBrand.dji,
          reason: name,
        );
      }
      // FFF0 + 空名 → DJI；FFF0 + 普通设备名 → 仍未知，避免列表被小家电淹没。
      expect(
        identifyCameraBrand({
          'address': 'AA:BB:CC:DD:EE:07',
          'name': '',
          'serviceUuids': ['0000fff0-0000-1000-8000-00805f9b34fb'],
        }),
        CameraBrand.dji,
      );
      expect(
        identifyCameraBrand({
          'address': 'AA:BB:CC:DD:EE:08',
          'name': 'Smart Lamp',
          'serviceUuids': ['0000fff0-0000-1000-8000-00805f9b34fb'],
        }),
        CameraBrand.unknown,
      );
    });

    test('Action 5 Pro 广播名 XtraEdgePro-XXXX 识别为 DJI 并进候选列表', () {
      // 回归：Action 5 Pro 的 BLE 广播名是 XtraEdgePro-XXXX（与 Wi-Fi SSID
      // 同名），不含 osmo/action 字样。识别表里缺这个关键词时会被判 unknown，
      // 又被 _cameras 过滤，导致开机扫描根本看不到相机。
      for (final name in [
        'XtraEdgePro-2DCA16',
        'XTRAEdgepro-1234',
        'xtraedgepro abcd',
        'Xtra Edge Pro',
      ]) {
        final cam = ScannedCamera.fromScan({
          'address': 'AA:BB:CC:DD:EE:9A',
          'name': name,
          'rssi': -48,
          'serviceUuids': <String>[],
        });
        expect(cam.brand, CameraBrand.dji, reason: name);
        expect(
          cam.brand != CameraBrand.unknown || looksLikeActionCamera(cam.name),
          isTrue,
          reason: '$name 必须能进相机候选列表',
        );
        // 识别为 DJI 后走 BLE 直连，不再落向导页。
        expect(cameraBrandIsGuideOnly(cam.brand), isFalse);
      }
      // 仍不能误伤无关设备。
      expect(
        identifyCameraBrand({
          'address': 'AA:BB:CC:DD:EE:9B',
          'name': 'XtraEdge headphones',
          'serviceUuids': <String>[],
        }),
        CameraBrand.unknown,
      );
    });

    test('DJI 遥控器模式靠厂商数据识别（无可读名字也能进候选列表）', () {
      // 竞品连的是大疆 BLE 遥控器模式，不是相机 Wi-Fi（热点不开放给第三方）。
      // 广播名可能为空/奇怪，但厂商数据一定带 DJI company id。
      for (final id in [0x08AA, 0xAA08, 0xAAF7]) {
        final cam = ScannedCamera.fromScan({
          'address': 'AA:BB:CC:DD:EE:F0',
          'name': '',
          'rssi': -52,
          'serviceUuids': <String>[],
          'manufacturerData': [
            {'companyId': id, 'data': [0x15, 0, 0, 1, 2, 3, 4, 5, 3]},
          ],
        });
        expect(cam.brand, CameraBrand.dji, reason: 'companyId=$id');
        expect(cameraBrandIsGuideOnly(cam.brand), isFalse);
      }
      // Xtra Edge Pro 用型号字节 0x15 而非 DJI 官方 id 也能识别。
      expect(
        identifyCameraBrand({
          'name': 'unknown remote',
          'serviceUuids': <String>[],
          'manufacturerData': [
            {'companyId': 0xAAF7, 'data': [0x15, 0, 0]},
          ],
        }),
        CameraBrand.dji,
      );
      // 无关厂商数据不应误伤。
      expect(
        identifyCameraBrand({
          'name': 'AirPods',
          'serviceUuids': <String>[],
          'manufacturerData': [
            {'companyId': 0x004C, 'data': [0x15, 0, 0]},
          ],
        }),
        CameraBrand.unknown,
      );
    });

    test('unrecognized device is unknown and never a camera', () {
      expect(
        identifyCameraBrand({
          'address': 'AA:BB:CC:DD:EE:05',
          'name': 'AirPods Pro',
          'serviceUuids': <String>[],
        }),
        CameraBrand.unknown,
      );
      expect(
        ScannedCamera.fromScan({
          'address': 'AA:BB:CC:DD:EE:05',
          'name': 'AirPods Pro',
          'serviceUuids': <String>[],
        }).brand,
        CameraBrand.unknown,
      );
    });

    test('connection labels never fake direct connect for guide brands', () {
      expect(cameraConnectionLabel(CameraBrand.gopro), 'BLE 直连');
      expect(cameraConnectionLabel(CameraBrand.insta360), '向导连接');
      // v1.8.8-test95：DJI 已支持 BLE 直连（配对+遥控），不再标为向导。
      expect(cameraConnectionLabel(CameraBrand.dji), 'BLE 直连');
      expect(cameraBrandIsGuideOnly(CameraBrand.gopro), isFalse);
      expect(cameraBrandIsGuideOnly(CameraBrand.insta360), isTrue);
      expect(cameraBrandIsGuideOnly(CameraBrand.dji), isFalse);
      expect(cameraGuideBrandFor(CameraBrand.gopro), isNull);
      expect(
        cameraGuideBrandFor(CameraBrand.insta360),
        CameraGuideBrand.insta360,
      );
      expect(cameraGuideBrandFor(CameraBrand.dji), CameraGuideBrand.dji);
      expect(cameraBrandLabel(CameraBrand.insta360), 'Insta360');
      expect(cameraBrandLabel(CameraBrand.dji), 'DJI');
    });

    test('guide summaries state no direct connect (verbatim source)', () {
      expect(
        cameraGuides[CameraGuideBrand.insta360]!.connectionSummary,
        contains('本 App 目前不直连相机'),
      );
      // DJI 向导页保留为“用 Mimo 导出”的备用路径；主路径已是 BLE 直连。
      expect(cameraGuides.containsKey(CameraGuideBrand.dji), isTrue);
    });

    test('ScannedCamera.fromScan keeps address / name / rssi', () {
      final cam = ScannedCamera.fromScan({
        'address': 'AA:BB:CC:DD:EE:06',
        'name': 'Insta360 X4',
        'rssi': -55,
        'serviceUuids': <String>[],
      });
      expect(cam.address, 'AA:BB:CC:DD:EE:06');
      expect(cam.name, 'Insta360 X4');
      expect(cam.brand, CameraBrand.insta360);
      expect(cam.rssi, -55);
    });
  });

  testWidgets('v1.2.12 camera connect page renders one big scan card', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: const ColorScheme.dark(primary: Color(0xFFE10600)),
        ),
        home: const CameraConnectPage(),
      ),
    );
    await tester.pump();
    // AppBar 标题与大卡片标题同名，共 2 处。
    expect(find.text('连接运动相机'), findsNWidgets(2));
    expect(find.text('扫描相机'), findsOneWidget);
    expect(find.text('搜到的相机'), findsNothing);
    // 空态只在扫描卡出现一次，不再重复列表标题、空态与长说明。
    expect(find.text('打开相机后点扫描'), findsOneWidget);
    expect(find.textContaining('一次只能连一台蓝牙设备'), findsNothing);
    // 未扫描时不出现假的已连接 / 假的同步录像入口。
    expect(find.text('已连接相机'), findsNothing);
    expect(find.text('开始同步录像（待接入）'), findsNothing);
    // 扫描按钮在测试环境（无原生通道）下点按不抛异常，只提示权限失败。
    await tester.tap(find.text('扫描相机'));
    await tester.pump();
    expect(find.text('扫描相机'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('v1.2.12 device center entry opens the unified page', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: const ColorScheme.dark(primary: Color(0xFFE10600)),
        ),
        home: const DeviceCenterPage(),
      ),
    );
    await tester.pump();
    expect(find.text('匹配设备'), findsOneWidget);
    expect(find.text('运动相机'), findsNothing);
    expect(find.text('扫描 GoPro 设备'), findsNothing);
    await tester.tap(find.text('匹配设备'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(CameraConnectPage), findsOneWidget);
    expect(find.text('扫描相机'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
