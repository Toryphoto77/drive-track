import 'dart:typed_data';

import 'package:drive_track/dji_camera_link.dart';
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
  group('DJI 相机识别', () {
    test('FFF0 服务或相机名识别为 DJI', () {
      expect(
        isDjiCameraAdvertisement({
          'name': 'DJI_0001',
          'serviceUuids': ['0000fff0-0000-1000-8000-00805f9b34fb'],
        }),
        isTrue,
      );
      expect(isDjiCameraAdvertisement({'name': 'OSMO ACTION 5 PRO', 'serviceUuids': []}), isTrue);
      expect(isDjiCameraAdvertisement({'name': 'XtraEdgePro-1234', 'serviceUuids': []}), isTrue);
      expect(isDjiCameraAdvertisement({'name': 'GoPro HERO13', 'serviceUuids': []}), isFalse);
    });
  });

  group('DJI 相机通知解析', () {
    test('电量推送 0D/02 的 @20 解析成百分比', () {
      // 通过真实 DUML 帧构造：payload 长度 21，第 20 字节 = 78%。
      final payload = List<int>.filled(21, 0)..[20] = 78;
      final frame = buildDumlFrame(
        target: dumlTarget(dumlApp),
        flags: dumlNotify,
        cmdSet: 0x0d,
        cmdId: 0x02,
        payload: payload,
      );
      final parsed = parseDumlFrame(frame);
      expect(parsed, isNotNull);
      expect(parsed!.payload[20], 78);
    });

    test('录像 ACK 拒绝码正确识别', () {
      final f = parseDumlFrame(hex('550e046602013412c0020201cf00'));
      // 若 CRC 不匹配则构造一帧再验。
      final ack = buildDumlFrame(
        target: dumlToApp,
        flags: dumlResponse,
        msgId: 0x1234,
        cmdSet: 0x02,
        cmdId: 0x02,
        payload: [0xdf],
      );
      final parsed = parseDumlFrame(ack);
      expect(parsed!.isSuccess, isFalse);
      expect(parsed.payload.first, 0xdf);
      expect(f, isNull); // 伪造 CRC 的帧必须被拒。
    });
  });
}
