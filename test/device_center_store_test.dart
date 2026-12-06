import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/device_center.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const nativeChannel = MethodChannel('drivetrack/native');
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dt_store');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (MethodCall call) async {
          if (call.method == 'getFilesDir') return tempDir.path;
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('DeviceCenterStore.save 后 load 能读回（含地址与类型）', () async {
    const dev = SavedDevice(
      name: 'Test GPS',
      serviceUuid: '',
      characteristicUuid: '',
      type: '外接GPS',
      address: 'AA:BB:CC:DD:EE:01',
    );
    final ok = await DeviceCenterStore.save(<SavedDevice>[dev]);
    expect(ok, isTrue);

    final loaded = await DeviceCenterStore.load();
    expect(loaded.length, 1);
    expect(loaded.first.name, 'Test GPS');
    expect(loaded.first.type, 'GPS模块');
    expect(loaded.first.address, 'AA:BB:CC:DD:EE:01');
  });

  test('空清单 load 返回空列表，不抛异常', () async {
    final loaded = await DeviceCenterStore.load();
    expect(loaded, isEmpty);
  });

  test('自定义名称落盘可回读，蓝牙广播名保持不变', () async {
    const dev = SavedDevice(
      name: 'DriveTrack V4.6-1234',
      serviceUuid: '0000180f-0000-1000-8000-00805f9b34fb',
      characteristicUuid: '',
      type: '外接GPS',
      address: 'AA:BB:CC:DD:EE:02',
      displayName: '我的赛车',
    );
    final ok = await DeviceCenterStore.save(<SavedDevice>[dev]);
    expect(ok, isTrue);

    final loaded = await DeviceCenterStore.load();
    expect(loaded.length, 1);
    // 展示名走 displayName；广播名仍原样保存，用于硬件识别 / 配对。
    expect(loaded.first.label, '我的赛车');
    expect(loaded.first.name, 'DriveTrack V4.6-1234');
    expect(loaded.first.displayName, '我的赛车');
  });

  test('未设置自定义名称时展示名回落到广播名', () async {
    const dev = SavedDevice(
      name: 'RaceBox Mini',
      serviceUuid: '',
      characteristicUuid: '',
      type: '外接GPS',
    );
    expect(dev.label, 'RaceBox Mini');
    expect(dev.toJson().containsKey('displayName'), isFalse);

    final renamed = SavedDevice(
      name: dev.name,
      displayName: '   ',
      serviceUuid: '',
      characteristicUuid: '',
      type: dev.type,
    );
    // 空白自定义名等同于没改，展示名仍回落到广播名。
    expect(renamed.label, 'RaceBox Mini');
  });
}
