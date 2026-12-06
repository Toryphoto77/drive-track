// 设备 BLE 私有协议：设备信息、状态、GNSS 频率、记录回传与固件升级。
//
// 这些用例先于固件行为写：任何一条失败都说明 App 侧协议与
// firmware/main/dt_api.c、dt_ota.c 对不上。
import 'dart:convert';
import 'dart:io';

import 'package:drive_track/ble_device_link.dart';
import 'package:drive_track/firmware_update_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeChannel implements DeviceBleChannel {
  _FakeChannel(this.onRequest);

  final Future<Map<String, dynamic>?> Function(Map<String, dynamic>) onRequest;
  final List<Map<String, dynamic>> commands = [];
  final List<List<int>> writes = [];

  @override
  Future<Map<String, dynamic>?> request(
    Map<String, dynamic> command, {
    Duration timeout = const Duration(seconds: 5),
  }) {
    commands.add(command);
    return onRequest(command);
  }

  @override
  Future<void> writeRaw(List<int> bytes) async {
    writes.add(bytes);
  }
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('backhaul_');
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  group('设备信息与状态', () {
    test('info 回包解析出型号 / 固件 / 电量', () async {
      final channel = _FakeChannel(
        (_) async => {
          't': 'info',
          'model': 'DT-BOX-1',
          'board': 'DriveTrack V4.6',
          'fw': '0.7.0',
          'build': 15,
          'battery': 87,
          'caps': ['info', 'files', 'ota'],
        },
      );
      final service = FirmwareUpdateService(channel: channel);
      final info = await service.probeDevice();
      expect(channel.commands.single['cmd'], 'info');
      expect(info!.model, 'DT-BOX-1');
      expect(info.version, '0.7.0');
      expect(info.build, 15);
      expect(info.batteryPercent, 87);
    });

    test('status 回包解析传感器与 SD 状态', () async {
      final channel = _FakeChannel(
        (_) async => {
          't': 'status',
          'battery': 66,
          'gnssHz': 25,
          'imuReady': 1,
          'baroReady': 1,
          'sd': 1,
          'sdState': 'ok',
          'sdTotalKb': 30515200,
          'sdFreeKb': 24117248,
          'caps': ['shutdown', 'files', 'file-backhaul', 'ota'],
        },
      );
      final service = FirmwareUpdateService(channel: channel);
      final status = await service.readStatus();
      expect(channel.commands.single['cmd'], 'status');
      expect(status!.batteryPercent, 66);
      expect(status.gnssRateHz, 25);
      expect(status.imuReady, true);
      expect(status.sdMounted, true);
      expect(status.supportsFileBackhaul, true);
      expect(status.supportsShutdown, true);
    });

    test('蓝牙未连接（回包为 null）时返回 null，不伪造读数', () async {
      final service = FirmwareUpdateService(
        channel: _FakeChannel((_) async => null),
      );
      expect(await service.probeDevice(), isNull);
      expect(await service.readStatus(), isNull);
      expect(await service.readLaps(), isEmpty);
    });
  });

  group('GNSS 输出频率', () {
    test('经 BLE 下发 25 Hz，回包 ok 才算成功', () async {
      final channel = _FakeChannel(
        (cmd) async => {
          't': 'gnss',
          'id': 1,
          'ok': 1,
          'hz': cmd['hz'],
        },
      );
      final service = FirmwareUpdateService(channel: channel);
      await service.setGnssRate(25);
      expect(channel.commands.single, {'cmd': 'gnss', 'hz': 25});
    });

    test('设备拒绝或超时都抛异常，不静默成功', () async {
      final rejected = FirmwareUpdateService(
        channel: _FakeChannel(
          (_) async => {'t': 'gnss', 'ok': 0, 'error': 'hz'},
        ),
      );
      await expectLater(
        rejected.setGnssRate(20),
        throwsA(isA<FirmwareUpdateException>()),
      );

      final offline = FirmwareUpdateService(
        channel: _FakeChannel((_) async => null),
      );
      await expectLater(
        offline.setGnssRate(10),
        throwsA(isA<FirmwareUpdateException>()),
      );
    });
  });

  group('记录回传', () {
    test('列出设备 SD 上的会话文件', () async {
      final channel = _FakeChannel(
        (_) async => {
          't': 'files',
          'ok': 1,
          'count': 2,
          'files': [
            {'name': 'session_0001.ndjson', 'size': 1234},
            {'name': 'session_0002.ndjson', 'size': 5678},
          ],
        },
      );
      final service = FirmwareUpdateService(channel: channel);
      final files = await service.listRecordings();
      expect(channel.commands.single['cmd'], 'files');
      expect(files, hasLength(2));
      expect(files.first.name, 'session_0001.ndjson');
      expect(files.first.size, 1234);
      expect(files.last.name, 'session_0002.ndjson');
    });

    test('分块下载会话文件并保留原始字节', () async {
      const payload = 'hello world!';
      final channel = _FakeChannel((cmd) async {
        final off = cmd['off'] as int;
        final tail = payload.substring(off);
        return {
          't': 'file',
          'ok': 1,
          'name': cmd['name'],
          'off': off,
          'size': payload.length,
          'len': tail.length,
          'eof': off + tail.length >= payload.length ? 1 : 0,
          'data': base64Encode(utf8.encode(tail)),
        };
      });
      final service = FirmwareUpdateService(channel: channel);
      final file = await service.downloadRecording(
        'session_0001.ndjson',
        directory: dir,
      );
      expect(await file.readAsString(), payload);
      expect(file.path, endsWith('session_0001.ndjson'));
      expect(channel.commands.first['cmd'], 'file-read');
    });

    test('拒绝路径穿越等非法文件名，不发请求', () async {
      final channel = _FakeChannel((_) async => null);
      final service = FirmwareUpdateService(channel: channel);
      await expectLater(
        service.downloadRecording('../../etc/passwd', directory: dir),
        throwsA(isA<ArgumentError>()),
      );
      expect(channel.commands, isEmpty);
    });

    test('设备不支持回传时给出明确错误', () async {
      final service = FirmwareUpdateService(
        channel: _FakeChannel((_) async => {'t': 'files', 'ok': 0}),
      );
      await expectLater(
        service.listRecordings(),
        throwsA(isA<FirmwareUpdateException>()),
      );
    });
  });

  group('BLE 固件升级', () {
    test('先 abort 清残留会话，再 begin / 写 0x01 帧 / end', () async {
      final file = File('${dir.path}/fw.bin');
      final firmware = List<int>.generate(400, (i) => i % 256);
      await file.writeAsBytes(firmware);

      final channel = _FakeChannel(
        (cmd) async => switch (cmd['cmd']) {
          'ota-begin' => {'t': 'ota', 'ev': 'begin', 'ok': 1},
          'ota-end' => {'t': 'ota', 'ev': 'done', 'ok': 1},
          _ => {'ok': 0},
        },
      );
      final service = FirmwareUpdateService(channel: channel);
      var progress = 0;
      await service.upload(
        file,
        sha256: 'a' * 64,
        onProgress: (p) => progress = p.received,
      );

      expect(channel.commands.first['cmd'], 'ota-abort');
      final beginCmd = channel.commands.firstWhere(
        (c) => c['cmd'] == 'ota-begin',
      );
      expect(beginCmd['size'], firmware.length);
      expect(channel.commands.last['cmd'], 'ota-end');

      final dataWrites = channel.writes;
      expect(dataWrites, isNotEmpty);
      final sent = <int>[];
      for (final frame in dataWrites) {
        expect(frame.first, 0x01, reason: '二进制帧首字节必须是 0x01');
        sent.addAll(frame.sublist(1));
      }
      expect(sent, firmware);
      expect(progress, firmware.length);
    });

    test('设备拒绝 begin 时立即失败，不写数据', () async {
      final file = File('${dir.path}/fw.bin');
      await file.writeAsBytes(List<int>.filled(64, 0));
      final channel = _FakeChannel(
        (_) async => {'t': 'ota', 'ev': 'begin', 'ok': 0, 'msg': 'busy'},
      );
      final service = FirmwareUpdateService(channel: channel);
      await expectLater(
        service.upload(file, sha256: 'b' * 64),
        throwsA(isA<FirmwareUpdateException>()),
      );
      expect(channel.writes, isEmpty);
    });

    test('设备校验失败时抛异常，提示摘要不符', () async {
      final file = File('${dir.path}/fw.bin');
      await file.writeAsBytes(List<int>.filled(64, 7));
      final channel = _FakeChannel(
        (cmd) async => cmd['cmd'] == 'ota-begin'
            ? {'t': 'ota', 'ev': 'begin', 'ok': 1}
            : {
                't': 'ota',
                'ev': 'error',
                'ok': 0,
                'msg': 'sha256 mismatch',
              },
      );
      final service = FirmwareUpdateService(channel: channel);
      await expectLater(
        service.upload(file, sha256: 'c' * 64),
        throwsA(
          isA<FirmwareUpdateException>().having(
            (e) => e.toString(),
            'message',
            contains('sha256 mismatch'),
          ),
        ),
      );
    });
  });
}
