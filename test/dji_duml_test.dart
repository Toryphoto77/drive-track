import 'dart:typed_data';

import 'package:drive_track/dji_duml.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List hex(String s) {
  final out = <int>[];
  for (var i = 0; i < s.length; i += 2) {
    out.add(int.parse(s.substring(i, i + 2), radix: 16));
  }
  return Uint8List.fromList(out);
}

void main() {
  group('DJI DUML 帧', () {
    test('构造录像帧与 dji-vcam 真实抓包一致', () {
      // 文档真实帧 seq 字段为 34 12（按大端写即 msgId=0x3412）。
      final start = dumlRecordControl(1, msgId: 0x3412);
      expect(
        start.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        '550e04660201341240020201bc31',
      );
      final stop = dumlRecordControl(0, msgId: 0x3412);
      expect(
        stop.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        '550e046602013412400202003520',
      );
    });

    test('解析真实帧并校验 CRC', () {
      final f = parseDumlFrame(hex('550e04660201341240020201bc31'));
      expect(f, isNotNull);
      expect(f!.sender, dumlApp);
      expect(f.receiver, dumlCamera);
      expect(f.target, dumlToCamera);
      expect(f.cmdSet, 0x02);
      expect(f.cmdId, 0x02);
      expect(f.payload.single, 1);
    });

    test('CRC 损坏时拒绝解析', () {
      final bad = hex('550e04660201341240020201bc32');
      expect(parseDumlFrame(bad), isNull);
    });

    test('失败 ACK 不当作成功', () {
      final frame = buildDumlFrame(
        target: dumlToApp,
        flags: dumlResponse,
        cmdSet: 0x02,
        cmdId: 0x02,
        payload: [0xdf],
      );
      final parsed = parseDumlFrame(frame);
      expect(parsed!.isResponse, isTrue);
      expect(parsed.isSuccess, isFalse);
    });

    test('PackString 响应解析', () {
      final p = Uint8List.fromList([0, 4, ...'osmo'.codeUnits]);
      expect(parseDumlPackedString(p), 'osmo');
    });

    group('BLE 连不上的回归：target 必须两字节小端', () {
      test('配对帧接收方是 WiFi(0x07)，不是 App(0x02)', () {
        final f = dumlSetPairingPin('284ae5b8d76b3375a04a6417ad71bea3');
        // 之前 receiver 单字节被 &0xff 截成 0x02，帧发给自己。
        expect(f[4], dumlApp, reason: '低字节是发送方 App');
        expect(f[5], dumlWifiAddr, reason: '高字节是接收方 WiFi');
        expect(f[9], 0x07);
        expect(f[10], 0x45);
        final parsed = parseDumlFrame(f);
        expect(parsed!.target, dumlToWifi);
        expect(parsed.receiver, dumlWifiAddr);
      });

      test('配对 payload 顺序为 identifier 再 osmo', () {
        const id = '284ae5b8d76b3375a04a6417ad71bea3';
        final f = dumlSetPairingPin(id);
        final parsed = parseDumlFrame(f)!;
        expect(parsed.payload[0], 32);
        expect(String.fromCharCodes(parsed.payload.sublist(1, 33)), id);
        expect(parsed.payload[33], 4);
        expect(String.fromCharCodes(parsed.payload.sublist(34, 38)), 'osmo');
      });

      test('唤醒帧/ACK/录像帧 target 各自正确', () {
        expect(parseDumlFrame(dumlSessionWake())!.target, dumlToSession);
        expect(parseDumlFrame(dumlSessionWake())!.payload, [0x04, 0x00]);
        final ack = parseDumlFrame(dumlPairApprovalAck())!;
        expect(ack.target, dumlToWifi);
        expect(ack.isResponse, isTrue);
        expect(ack.payload.single, 0);
        expect(parseDumlFrame(dumlGetWifiSsid())!.target, dumlToWifi);
        expect(parseDumlFrame(dumlRecordControl(1))!.target, dumlToCamera);
      });
    });
  });
}
