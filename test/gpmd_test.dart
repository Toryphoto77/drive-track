import 'dart:convert';
import 'dart:typed_data';

import 'package:drive_track/gpmd.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _tag(
  String fourcc,
  String type,
  int size,
  List<int> payload, {
  int? count,
}) {
  final c = count ?? payload.length ~/ size;
  final dataLen = size * c;
  final padded = (dataLen + 3) & ~3;
  final b = Uint8List(8 + padded);
  for (var i = 0; i < 4; i++) {
    b[i] = fourcc.codeUnitAt(i);
  }
  b[4] = type.codeUnitAt(0);
  b[5] = size;
  b[6] = (c >> 8) & 0xff;
  b[7] = c & 0xff;
  for (var i = 0; i < payload.length && i < dataLen; i++) {
    b[8 + i] = payload[i];
  }
  return b;
}

Uint8List _concat(List<Uint8List> parts) {
  final total = parts.fold(0, (s, p) => s + p.length);
  final out = Uint8List(total);
  var o = 0;
  for (final p in parts) {
    out.setRange(o, o + p.length, p);
    o += p.length;
  }
  return out;
}

Uint8List _floats(List<double> vals) {
  final bd = ByteData(vals.length * 4);
  for (var i = 0; i < vals.length; i++) {
    bd.setFloat32(i * 4, vals[i], Endian.big);
  }
  return bd.buffer.asUint8List();
}

void main() {
  group('GPMD 元数据解析', () {
    test('解析顶层标签：类型/数量/大端浮点', () {
      final gps5 = _tag('GPS5', 'f', 4, _floats([31.2304, 121.4737, 12.5, 20.0, 20.1]));
      final tags = parseGpmd(gps5);
      expect(tags.length, 1);
      expect(tags.first.fourcc, 'GPS5');
      expect(tags.first.type, 'f');
      expect(tags.first.count, 5);
      final nums = tags.first.numbers();
      expect(nums[0], closeTo(31.2304, 1e-4));
      expect(nums[1], closeTo(121.4737, 1e-4));
    });

    test('4字节对齐：非整长度标签后仍能解析下一个', () {
      // SIUN 是 3 字节字符串 "m/s"，padding 到 4 字节后跟 GPSU。
      final siun = _tag('SIUN', 'c', 1, utf8.encode('m/s'));
      expect(siun.length % 4, 0);
      final gpsu = _tag('GPSU', 'c', 1, utf8.encode('2026-12-07T12:34:56.789Z'));
      final tags = parseGpmd(_concat([siun, gpsu]));
      expect(tags.map((t) => t.fourcc), containsAll(['SIUN', 'GPSU']));
      final utc = gpmdUtcTime(tags);
      expect(utc, isNotNull);
      expect(utc!.toIso8601String(), contains('2026-12-07T12:34:56'));
    });

    test('嵌套 DEVC 内的 GPSU 也能展开', () {
      final gpsu = _tag('GPSU', 'c', 1, utf8.encode('2026-12-07T09:00:00.000Z'));
      final devc = _tag('DEVC', 'c', 1, gpsu);
      final tags = parseGpmd(devc);
      final utc = gpmdUtcTime(tags);
      expect(utc, isNotNull);
      expect(utc!.toUtc().hour, 9);
    });

    test('提取对齐锚点：UTC 时间 + 位置', () {
      final gpsu = _tag('GPSU', 'c', 1, utf8.encode('2026-12-07T08:15:30.000Z'));
      final gps5 = _tag('GPS5', 'f', 4, _floats([39.9, 116.4, 50.0, 15.0, 15.2]));
      final anchor = gpmdAlignAnchor(_concat([gpsu, gps5]));
      expect(anchor, isNotNull);
      expect(
        DateTime.fromMillisecondsSinceEpoch(anchor!.utcMs, isUtc: true).hour,
        8,
      );
      expect(anchor.position!.lat, closeTo(39.9, 1e-4));
      expect(anchor.position!.lon, closeTo(116.4, 1e-4));
    });

    test('畸形/截断数据不崩溃，返回 null', () {
      expect(parseGpmd(Uint8List(3)), isEmpty);
      final truncated = Uint8List.fromList([0x47, 0x50, 0x53, 0x35, 0x66, 0x04, 0x00, 0x20]);
      expect(() => parseGpmd(truncated), returnsNormally);
      expect(gpmdAlignAnchor(truncated), isNull);
      expect(gpmdAlignAnchor(Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8])), isNull);
    });

    test('没有 GPSU 时返回 null（如只录了加速度）', () {
      final gyro = _tag('GYRO', 's', 2, [0, 0, 0, 1, 1, 1]);
      expect(gpmdAlignAnchor(gyro), isNull);
    });
  });
}
