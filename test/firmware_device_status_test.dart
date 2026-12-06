import 'dart:async';

import 'package:drive_track/ble_device_link.dart';
import 'package:drive_track/device_hardware_card.dart';
import 'package:drive_track/firmware_update_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeChannel implements DeviceBleChannel {
  _FakeChannel(this.onRequest);

  final Future<Map<String, dynamic>?> Function(Map<String, dynamic>) onRequest;
  final List<Map<String, dynamic>> commands = [];

  @override
  Future<Map<String, dynamic>?> request(
    Map<String, dynamic> command, {
    Duration timeout = const Duration(seconds: 5),
  }) {
    commands.add(command);
    return onRequest(command);
  }

  @override
  Future<void> writeRaw(List<int> bytes) async {}
}

class _RateService extends FirmwareUpdateService {
  int? requestedHz;

  @override
  Future<FirmwareDeviceInfo?> probeDevice({
    Duration timeout = const Duration(seconds: 4),
  }) async =>
      const FirmwareDeviceInfo(model: 'DT-BOX-1', version: '0.4.2', build: 12);

  @override
  Future<DeviceRuntimeStatus?> readStatus({
    Duration timeout = const Duration(seconds: 3),
  }) async => DeviceRuntimeStatus.fromJson({
    'gnssHz': 10,
    'caps': ['gnss-rate'],
  });

  @override
  Future<void> setGnssRate(
    int hz, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    requestedHz = hz;
  }
}

class _PartialStorageService extends FirmwareUpdateService {
  @override
  Future<FirmwareDeviceInfo?> probeDevice({
    Duration timeout = const Duration(seconds: 4),
  }) async =>
      const FirmwareDeviceInfo(model: 'DT-BOX-1', version: '0.4.1', build: 11);

  @override
  Future<DeviceRuntimeStatus?> readStatus({
    Duration timeout = const Duration(seconds: 3),
  }) async => DeviceRuntimeStatus.fromJson({
    'sd': 1,
    'sdState': 'ok',
    'sdTotalKb': 30515200,
  });
}

class _JitterBatteryService extends FirmwareUpdateService {
  final List<int> percentages;
  var _index = 0;

  _JitterBatteryService(this.percentages);

  @override
  Future<FirmwareDeviceInfo?> probeDevice({
    Duration timeout = const Duration(seconds: 4),
  }) async =>
      const FirmwareDeviceInfo(model: 'DT-BOX-1', version: '0.5.1', build: 13);

  @override
  Future<DeviceRuntimeStatus?> readStatus({
    Duration timeout = const Duration(seconds: 3),
  }) async => DeviceRuntimeStatus.fromJson({
    'battery': percentages[_index++ % percentages.length],
  });
}

class _SlowPollService extends FirmwareUpdateService {
  final probeCompleter = Completer<FirmwareDeviceInfo?>();
  final statusCompleter = Completer<DeviceRuntimeStatus?>();
  int probeCalls = 0;

  @override
  Future<FirmwareDeviceInfo?> probeDevice({
    Duration timeout = const Duration(seconds: 4),
  }) {
    probeCalls++;
    return probeCompleter.future;
  }

  @override
  Future<DeviceRuntimeStatus?> readStatus({
    Duration timeout = const Duration(seconds: 3),
  }) => statusCompleter.future;
}

void main() {
  group('电量解析', () {
    test('数字与带百分号的字符串都能读', () {
      expect(parseBatteryPercent({'battery': 87}), 87);
      expect(parseBatteryPercent({'battery': '87%'}), 87);
      expect(parseBatteryPercent({'batteryPct': 100}), 100);
      expect(parseBatteryPercent({'batteryPercent': 0}), 0);
    });

    test('缺字段 / 越界 / 电压不猜成百分比', () {
      expect(parseBatteryPercent({'voltage': 4.1}), isNull);
      expect(parseBatteryPercent({'battery': 101}), isNull);
      expect(parseBatteryPercent({'battery': -1}), isNull);
      expect(parseBatteryPercent(<String, dynamic>{}), isNull);
      expect(parseBatteryPercent(null), isNull);
    });
  });

  group('设备信息', () {
    test('/api/info 带电量与充电状态', () {
      final info = FirmwareDeviceInfo.fromJson({
        'model': 'DT-GPS1',
        'fw': '1.2.0',
        'build': 12,
        'battery': 64,
        'charging': true,
      });
      expect(info!.model, 'DT-GPS1');
      expect(info.version, '1.2.0');
      expect(info.build, 12);
      expect(info.batteryPercent, 64);
      expect(info.charging, true);
    });

    test('旧固件没有电量时为 null，不冒充 0', () {
      final info = FirmwareDeviceInfo.fromJson({'fw': '0.9.0'});
      expect(info!.batteryPercent, isNull);
      expect(info.charging, isNull);
    });
  });

  group('GNSS 输出频率', () {
    test('状态读取当前频率与控制能力，旧固件保持未知', () {
      final current = DeviceRuntimeStatus.fromJson({
        'gnssHz': 25,
        'caps': ['gnss-rate'],
      });
      expect(current.gnssRateHz, 25);
      expect(current.supportsGnssRate, true);

      final legacy = DeviceRuntimeStatus.fromJson({'battery': 80});
      expect(legacy.gnssRateHz, isNull);
      expect(legacy.supportsGnssRate, false);
    });

    test('只接受硬件支持的 10 / 20 / 25 Hz', () {
      expect(parseGnssRateHz(10), 10);
      expect(parseGnssRateHz('20'), 20);
      expect(parseGnssRateHz(25), 25);
      expect(parseGnssRateHz(15), isNull);
      expect(parseGnssRateHz(30), isNull);
      expect(parseGnssRateHz(null), isNull);
    });

    test('设置频率经 BLE 真正下发到设备', () async {
      final channel = _FakeChannel(
        (cmd) async => {'t': 'gnss', 'ok': 1, 'hz': cmd['hz']},
      );
      final service = FirmwareUpdateService(channel: channel);
      await service.setGnssRate(25);
      expect(channel.commands.single, {'cmd': 'gnss', 'hz': 25});
      await expectLater(service.setGnssRate(15), throwsArgumentError);
    });

    testWidgets('设备详情可切换 10 / 20 / 25 Hz 并调用设备接口', (tester) async {
      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final service = _RateService();

      await tester.pumpWidget(
        MaterialApp(
          home: DeviceManagementPage(
            deviceName: 'DriveTrack-56F6',
            address: 'AA:BB:CC:DD:56:F6',
            deviceType: '外接GPS',
            service: service,
            pollInterval: const Duration(hours: 1),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('定位输出频率'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '10 Hz'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '20 Hz'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, '25 Hz'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, '25 Hz'));
      await tester.pump();
      expect(service.requestedHz, 25);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });
  });

  group('纯 BLE 设备管理', () {
    testWidgets('进入设备详情不会发起任何 Wi-Fi / 热点调用', (tester) async {
      tester.view.physicalSize = const Size(800, 3600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const channel = MethodChannel('drivetrack/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(
        MaterialApp(
          home: DeviceManagementPage(
            deviceName: 'DriveTrack-56F6',
            address: 'AA:BB:CC:DD:56:F6',
            deviceType: '外接GPS',
            service: _RateService(),
            pollInterval: const Duration(hours: 1),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();

      expect(
        calls.where(
          (m) =>
              m == 'connectDeviceHotspot' ||
              m == 'disconnectDeviceHotspot' ||
              m == 'isDeviceHotspotConnected',
        ),
        isEmpty,
      );
    });
  });

  group('圈速文本解析', () {
    test('mm:ss.mmm / 秒 / 毫秒', () {
      expect(DeviceLap.parseLapTimeText('1:23.456'), 83456);
      expect(DeviceLap.parseLapTimeText('83.456'), 83456);
      expect(DeviceLap.parseLapTimeText(83456), 83456);
      expect(DeviceLap.parseLapTimeText('1:02:03.5'), 3723500);
    });

    test('非法文本返回 null', () {
      expect(DeviceLap.parseLapTimeText('abc'), isNull);
      expect(DeviceLap.parseLapTimeText(''), isNull);
      expect(DeviceLap.parseLapTimeText(null), isNull);
    });
  });

  group('设备圈速', () {
    test('接受 timeMs / ms / time 字段并补圈序', () {
      final a = DeviceLap.fromJson({'i': 3, 'timeMs': 61000});
      final b = DeviceLap.fromJson({'ms': 62000}, fallbackIndex: 4);
      final c = DeviceLap.fromJson({'time': '1:03.000'}, fallbackIndex: 5);
      expect(a!.index, 3);
      expect(a.timeMs, 61000);
      expect(b!.index, 4);
      expect(b.timeMs, 62000);
      expect(c!.timeMs, 63000);
    });

    test('零 / 负数 / 不可解析返回 null', () {
      expect(DeviceLap.fromJson({'timeMs': 0}), isNull);
      expect(DeviceLap.fromJson({'timeMs': -5}), isNull);
      expect(DeviceLap.fromJson({'foo': 'bar'}), isNull);
    });
  });

  group('实时状态', () {
    test('caps 声明决定关机 / 圈速接口是否可用', () {
      final s = DeviceRuntimeStatus.fromJson({
        'battery': 55,
        'sats': 12,
        'fix': true,
        'laps': 3,
        'currentLapMs': 32100,
        'bestLapMs': 60000,
        'caps': ['shutdown', 'laps'],
      });
      expect(s.batteryPercent, 55);
      expect(s.satellites, 12);
      expect(s.hasFix, true);
      expect(s.lapCount, 3);
      expect(s.currentLapMs, 32100);
      expect(s.bestLapMs, 60000);
      expect(s.supportsShutdown, true);
      expect(s.supportsLaps, true);
    });

    test('旧固件没有 caps 时按钮能力为 false', () {
      final s = DeviceRuntimeStatus.fromJson({'battery': 80});
      expect(s.supportsShutdown, false);
      expect(s.supportsLaps, false);
      expect(s.hasFix, isNull);
      expect(s.satellites, isNull);
    });

    test('0.4.1 传感器工作状态：IMU 正常、气压计异常要如实区分', () {
      final s = DeviceRuntimeStatus.fromJson({'imu': 1, 'baro': 0});
      expect(s.imuReady, true);
      expect(s.baroReady, false);
    });

    test('旧固件未上报传感器状态时保持 null，不冒充正常', () {
      final s = DeviceRuntimeStatus.fromJson({'battery': 80});
      expect(s.imuReady, isNull);
      expect(s.baroReady, isNull);
    });

    // 固件 0.4.0 起 /api/status 带 SD 字段
    test('SD 已挂载：读出总容量与剩余容量', () {
      final s = DeviceRuntimeStatus.fromJson({
        'sd': 1,
        'sdState': 'ok',
        'sdTotalKb': 30515200,
        'sdFreeKb': 24117248,
        'caps': ['shutdown', 'storage'],
      });
      expect(s.sdPresent, true);
      expect(s.sdState, 'ok');
      expect(s.sdTotalKb, 30515200);
      expect(s.sdFreeKb, 24117248);
      expect(s.sdMounted, true);
    });

    test('未插卡 / 挂载失败：sd=false 且总量为 0，界面不能当可用', () {
      final noCard = DeviceRuntimeStatus.fromJson({
        'sd': 0,
        'sdState': 'no_card',
        'sdTotalKb': 0,
        'sdFreeKb': 0,
      });
      expect(noCard.sdMounted, false);
      expect(noCard.sdState, 'no_card');

      final failed = DeviceRuntimeStatus.fromJson({
        'sd': 0,
        'sdState': 'mount_fail',
        'sdTotalKb': 0,
      });
      expect(failed.sdMounted, false);
      expect(failed.sdState, 'mount_fail');
    });

    test('0.3.0 旧固件没有 SD 字段 → 全为 null，界面隐藏该行', () {
      final s = DeviceRuntimeStatus.fromJson({'battery': 80});
      expect(s.sdPresent, isNull);
      expect(s.sdState, isNull);
      expect(s.sdTotalKb, isNull);
      expect(s.sdFreeKb, isNull);
      expect(s.sdMounted, false);
    });
  });

  group('圈速导入存档', () {
    test('toJson / fromJson 往返保留圈序与用时', () {
      final session = HardwareLapSession(
        importedAtMs: 1700000000000,
        model: 'DT-GPS1',
        laps: const [
          DeviceLap(index: 1, timeMs: 61000),
          DeviceLap(index: 2, timeMs: 60000),
        ],
      );
      final restored = HardwareLapSession.fromJson(session.toJson())!;
      expect(restored.importedAtMs, 1700000000000);
      expect(restored.model, 'DT-GPS1');
      expect(restored.laps.map((l) => l.timeMs), [61000, 60000]);
      expect(restored.laps.map((l) => l.index), [1, 2]);
    });
  });

  testWidgets('慢刷新期间不重叠轮询，旧响应不能覆盖新电量', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = _SlowPollService();
    addTearDown(() async {
      if (!service.probeCompleter.isCompleted) {
        service.probeCompleter.complete(
          const FirmwareDeviceInfo(
            model: 'DT-BOX-1',
            version: '0.5.1',
            build: 13,
          ),
        );
      }
      if (!service.statusCompleter.isCompleted) {
        service.statusCompleter.complete(
          DeviceRuntimeStatus.fromJson({'battery': 64}),
        );
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DeviceHardwareCard(
            service: service,
            pollInterval: const Duration(seconds: 1),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(service.probeCalls, 1);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(service.probeCalls, 1);
  });

  testWidgets('电量在 ±1 抖动时保持稳定，不随每次轮询来回跳', (tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DeviceHardwareCard(
            service: _JitterBatteryService(const [50, 51, 50, 51]),
            pollInterval: const Duration(hours: 1),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final refreshButton = find.ancestor(
      of: find.byIcon(Icons.refresh),
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(refreshButton).onPressed, isNotNull);
    expect(find.text('50%'), findsOneWidget);

    for (var i = 0; i < 3; i++) {
      await tester.tap(refreshButton);
      await tester.pumpAndSettle();
    }

    expect(find.text('50%'), findsOneWidget);
    expect(find.text('51%'), findsNothing);
  });

  testWidgets('存储容量缺字段时显示占位符，不伪造成 0 KB', (tester) async {
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: DeviceManagementPage(
          deviceName: 'DriveTrack-56F6',
          address: 'AA:BB:CC:DD:56:F6',
          deviceType: '外接GPS',
          service: _PartialStorageService(),
          pollInterval: const Duration(hours: 1),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('硬件存储'), findsOneWidget);
    expect(find.text('总容量'), findsOneWidget);
    expect(find.text('已用空间'), findsOneWidget);
    expect(find.text('可用空间'), findsOneWidget);
    expect(find.text('0 KB'), findsNothing);
  });

  testWidgets('设备管理页 UUID 默认星号缩略为一行，点按展开完整值；电源为图标', (tester) async {
    tester.view.physicalSize = const Size(800, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: DeviceManagementPage(
          deviceName: 'DriveTrack-56F6',
          address: 'AA:BB:CC:DD:56:F6',
          deviceType: '外接GPS',
          serviceUuid: '0000ffe0-0000-1000-8000-00805f9b34fb',
          characteristicUuid: '0000ffe1-0000-1000-8000-00805f9b34fb',
        ),
      ),
    );
    await tester.pump();

    // 第 3 项：默认星号缩略，完整 UUID 不直接出现在页面上。
    expect(find.text('UUID'), findsOneWidget);
    expect(find.text('•••• •••• ••••'), findsOneWidget);
    expect(find.textContaining('0000ffe1'), findsNothing);
    // 第 4 项：电源开关做成首卡图标，不再单独占一段「电源管理」。
    expect(find.byIcon(Icons.power_settings_new), findsOneWidget);
    expect(find.text('电源管理'), findsNothing);

    await tester.tap(find.text('UUID'));
    await tester.pump();
    expect(find.text('0000ffe0-0000-1000-8000-00805f9b34fb'), findsOneWidget);
    expect(find.text('0000ffe1-0000-1000-8000-00805f9b34fb'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
