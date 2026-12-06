import 'dart:io';

import 'package:drive_track/ble_device_link.dart';
import 'package:drive_track/firmware_update_service.dart';
import 'package:drive_track/sha256.dart';
import 'package:flutter_test/flutter_test.dart';

/// 模拟设备侧 OTA 会话：前 [busyBegins] 次 ota-begin 返回 busy。
class _FakeOtaChannel implements DeviceBleChannel {
  _FakeOtaChannel({this.busyBegins = 0});

  final int busyBegins;
  final List<Map<String, dynamic>> commands = [];
  final List<List<int>> rawWrites = [];
  int _beginCount = 0;

  int get abortCount =>
      commands.where((c) => c['cmd'] == 'ota-abort').length;
  int get beginCount =>
      commands.where((c) => c['cmd'] == 'ota-begin').length;
  int get endCount =>
      commands.where((c) => c['cmd'] == 'ota-end').length;

  @override
  Future<Map<String, dynamic>?> request(
    Map<String, dynamic> command, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    commands.add(Map<String, dynamic>.from(command));
    switch (command['cmd']) {
      case 'ota-abort':
        return {'t': 'ota', 'ev': 'abort', 'ok': 1};
      case 'ota-begin':
        _beginCount++;
        if (_beginCount <= busyBegins) {
          return {'t': 'ota', 'ev': 'begin', 'ok': 0, 'msg': 'busy'};
        }
        return {'t': 'ota', 'ev': 'begin', 'ok': 1, 'total': 6};
      case 'ota-end':
        return {'t': 'ota', 'ev': 'done', 'ok': 1};
      default:
        return {'ok': 0, 'error': 'unknown'};
    }
  }

  @override
  Future<void> writeRaw(List<int> bytes) async {
    rawWrites.add(List<int>.from(bytes));
  }
}

void main() {
  late Directory dir;
  late File file;
  late String sha;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dt_ota_busy_');
    file = File('${dir.path}/fw.bin');
    final bytes = <int>[0xE9, 0x01, 0x02, 0x03, 0x04, 0x05];
    await file.writeAsBytes(bytes);
    final digest = Sha256()..add(bytes);
    sha = digest.hexDigest();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('上传前先清残留会话，再 begin / 写入 / end', () async {
    final channel = _FakeOtaChannel();
    final service = FirmwareUpdateService(channel: channel);
    addTearDown(service.close);

    await service.upload(file, sha256: sha);

    expect(channel.commands.first['cmd'], 'ota-abort');
    expect(channel.abortCount, 1);
    expect(channel.beginCount, 1);
    expect(channel.endCount, 1);
    expect(channel.rawWrites, hasLength(1));
    expect(channel.rawWrites.first.first, 0x01);
  });

  test('begin 仍报 busy 时再清一次并重试，第二次成功', () async {
    final channel = _FakeOtaChannel(busyBegins: 1);
    final service = FirmwareUpdateService(channel: channel);
    addTearDown(service.close);

    await service.upload(file, sha256: sha);

    expect(channel.abortCount, 2);
    expect(channel.beginCount, 2);
    expect(channel.endCount, 1);
    expect(channel.rawWrites, hasLength(1));
  });

  test('busy 持续时给出断电重启提示而不是含糊的未知原因', () async {
    final channel = _FakeOtaChannel(busyBegins: 99);
    final service = FirmwareUpdateService(channel: channel);
    addTearDown(service.close);

    await expectLater(
      service.upload(file, sha256: sha),
      throwsA(
        isA<FirmwareUpdateException>().having(
          (e) => e.toString(),
          'message',
          allOf(contains('busy'), contains('断电重启')),
        ),
      ),
    );
    expect(channel.abortCount, 2);
    expect(channel.beginCount, 2);
    expect(channel.endCount, 0);
  });
}
