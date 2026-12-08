/// v1.8.9 独立相机 GATT 通道回归测试：
/// 目标——GoPro 与自研硬件 BLE 真正共存。原生新增 cameraGatt 专用连接，
/// GoPro 的验证/快门全走它，绝不碰遥测硬件占用的主 gatt，
/// 也绝不触发断线自动重连（否则会把硬件挤掉）。
import 'dart:io';

import 'package:drive_track/gopro_recorder.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('drivetrack/native');
  final calls = <String>[];
  final written = <List<int>>[];

  setUp(() {
    calls.clear();
    written.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'connectCameraBle':
          return {'ok': true};
        case 'subscribeCameraBleCharacteristic':
          return {'ok': true};
        case 'writeCameraBleCharacteristic':
          final args = call.arguments as Map<dynamic, dynamic>;
          final raw = args['bytes'];
          if (raw is List) written.add(raw.map((e) => (e as num).toInt()).toList());
          return {'ok': true};
        case 'disconnectCameraBle':
          return null;
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('GoProRecorder 走独立相机通道', () {
    test('connect 只用 camera 系列方法，绝不碰主 gatt', () async {
      final rec = GoProRecorder.instance;
      await rec.disconnect();
      calls.clear();

      // 直接 bind 模拟已验证会话后下发快门，检查方法名。
      rec.bind('AA:BB:CC:DD:EE:02');
      expect(rec.isConnected, isTrue);

      await rec.startRecording();
      expect(calls, contains('writeCameraBleCharacteristic'));
      expect(calls, isNot(contains('writeBleCharacteristic')),
          reason: '快门必须走独立通道，不能用主 gatt 挤掉硬件');
      expect(calls, isNot(contains('connectBle')));
      expect(calls, isNot(contains('disconnectBle')));
    });

    test('快门命令字节正确（start/stop）', () async {
      final rec = GoProRecorder.instance;
      rec.bind('AA:BB:CC:DD:EE:03');
      written.clear();
      await rec.startRecording();
      expect(written, isNotEmpty);
      expect(written.last, equals([0x03, 0x01, 0x01, 0x01]));

      await rec.stopRecording();
      expect(written.last, equals([0x03, 0x01, 0x01, 0x00]));
    });

    test('disconnect 只断独立通道，不动硬件主连接', () async {
      final rec = GoProRecorder.instance;
      rec.bind('AA:BB:CC:DD:EE:04');
      calls.clear();
      await rec.disconnect();
      expect(calls, contains('disconnectCameraBle'));
      expect(calls, isNot(contains('disconnectBle')));
      expect(rec.isConnected, isFalse);
    });
  });

  group('原生层独立通道结构性断言', () {
    test('MainActivity 有独立 cameraGatt 且断开不重连', () {
      final src = File('android/app/src/main/kotlin/com/chixi/drive_track/MainActivity.kt')
          .readAsStringSync();
      expect(src.contains('private var cameraGatt: BluetoothGatt?'), isTrue);
      expect(src.contains('cameraGattCallback'), isTrue);
      expect(src.contains('"connectCameraBle"'), isTrue);
      expect(src.contains('"writeCameraBleCharacteristic"'), isTrue);

      // cameraGattCallback 的断线分支不得调用 autoReconnect 相关逻辑，
      // 也不得改 lastBleAddress（那是硬件主连接的重连锚点）。
      final cbStart = src.indexOf('private val cameraGattCallback');
      final cbEnd = src.indexOf('// 写完回调才完成 MethodChannel 结果', cbStart);
      final cb = src.substring(cbStart, cbEnd);
      expect(cb.contains('lastBleAddress'), isFalse,
          reason: '相机通道断线绝不能改硬件的重连锚点');
      expect(cb.contains('reconnectAttempts'), isFalse,
          reason: '相机通道断线绝不能触发自动重连');
    });

    test('connectCameraBle 不 close 主 gatt', () {
      final src = File('android/app/src/main/kotlin/com/chixi/drive_track/MainActivity.kt')
          .readAsStringSync();
      final start = src.indexOf('"connectCameraBle" ->');
      final end = src.indexOf('"subscribeCameraBleCharacteristic" ->', start);
      final branch = src.substring(start, end);
      expect(branch.contains('gatt?.close()'), isFalse,
          reason: 'connectCameraBle 不能关闭遥测硬件占用的主 gatt');
      expect(branch.contains('cameraGatt?.close()'), isTrue);
    });
  });

  group('相机页状态镜像自 recorder', () {
    test('相机页监听 recorder.status 且不再从主 gatt 改 GoPro 状态', () {
      final src = File('lib/camera_connect_page.dart').readAsStringSync();
      expect(src.contains('GoProRecorder.instance.status.addListener'), isTrue);
      // 相机页不应再从主 gatt 的 connected/disconnected 事件处理 GoPro。
      final dataStart = src.indexOf('_dataSub = Native.bleDataStream.listen');
      final dataEnd = src.indexOf('// 紧凑模式', dataStart);
      final dataBody = src.substring(dataStart, dataEnd);
      expect(dataBody.contains("type == 'connected'"), isFalse);
      expect(dataBody.contains("type == 'disconnected'"), isFalse);
      expect(dataBody.contains('handleNotification'), isFalse);
    });
  });
}
