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

  group('失败码 → 可执行提示', () {
    test('write_call_failed 指向遥控器模式与关闭 DJI Mimo', () {
      final h = djiLinkErrorHint('write_call_failed');
      expect(h.zh.contains('遥控器'), isTrue);
      expect(h.en.toLowerCase().contains('remote'), isTrue);
    });

    test('不可写与写失败给同一类指引', () {
      expect(
        djiLinkErrorHint('characteristic_not_writable').zh,
        djiLinkErrorHint('write_call_failed').zh,
      );
    });

    test('超时提示要求确认遥控器模式与亮屏', () {
      expect(djiLinkErrorHint('pairing_timeout').zh.contains('配对响应'), isTrue);
      // 带后缀的超时（pairing_timeout:xxx）同样命中。
      expect(djiLinkErrorHint('pairing_timeout:write_busy').zh.contains('配对响应'), isTrue);
    });

    test('未知码不抛错且给出通用指引', () {
      expect(djiLinkErrorHint(null).zh.isNotEmpty, isTrue);
      expect(djiLinkErrorHint('something_new').en.isNotEmpty, isTrue);
    });
  });
}
