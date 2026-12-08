import 'dart:typed_data';

import 'package:drive_track/video_metadata_probe.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _box(String type, List<int> payload) {
  final b = BytesBuilder();
  final size = 8 + payload.length;
  b.add([
    (size >> 24) & 0xff,
    (size >> 16) & 0xff,
    (size >> 8) & 0xff,
    size & 0xff,
  ]);
  b.add(type.codeUnits);
  b.add(payload);
  return b.takeBytes();
}

Uint8List _u32(int v) => Uint8List.fromList([
      (v >> 24) & 0xff,
      (v >> 16) & 0xff,
      (v >> 8) & 0xff,
      v & 0xff,
    ]);

Uint8List _trak({
  required String handlerType,
  required String format,
}) {
  final mdhd = _box('mdhd', [
    0, 0, 0, 0, // version + flags
    0, 0, 0, 0, // creation
    0, 0, 0, 0, // modification
    ..._u32(90000), // timescale
    ..._u32(90000), // duration = 1s
  ]);
  final name = BytesBuilder()
    ..add([0, 0, 0, 0]) // version + flags
    ..add([0, 0, 0, 0]) // pre_defined
    ..add(handlerType.codeUnits)
    ..add(List<int>.filled(12, 0))
    ..add((format == 'gpmd'
        ? 'GoPro MET'
        : format == 'djmd'
            ? 'DJI meta'
            : 'VideoHandler').codeUnits);
  final hdlr = _box('hdlr', name.takeBytes());
  final sampleEntry = _box(format, [
    ...format.codeUnits,
    ...List<int>.filled(6, 0),
    0, 1,
  ]);
  final stsd = _box('stsd', [
    0, 0, 0, 0,
    ..._u32(1),
    ...sampleEntry,
  ]);
  final stsz = _box('stsz', [
    0, 0, 0, 0,
    ..._u32(0),
    ..._u32(30),
  ]);
  final stbl = _box('stbl', [...stsd, ...stsz]);
  final minf = _box('minf', stbl);
  final mdia = _box('mdia', [...mdhd, ...hdlr, ...minf]);
  return _box('trak', mdia);
}

Uint8List _transcodeMeta() {
  final keys = _box('keys', [
    0, 0, 0, 0,
    ..._u32(2),
    ..._box('mdta', 'wxMeta'.codeUnits),
    ..._box('mdta', 'encoder'.codeUnits),
  ]);
  final data1 = _box('data', [
    0, 0, 0, 1,
    0, 0, 0, 0,
    ...'{"WXVer":671109393}'.codeUnits,
  ]);
  final data2 = _box('data', [
    0, 0, 0, 1,
    0, 0, 0, 0,
    ...'Lavf58.20.100'.codeUnits,
  ]);
  final ilst = _box('ilst', [
    ..._box('mdta', data1),
    ..._box('mdta', data2),
  ]);
  return _box('udta', _box('meta', [
        0, 0, 0, 0,
        ...keys,
        ...ilst,
      ]));
}

void main() {
  group('视频元数据轨探测', () {
    test('识别 DJI djmd 轨', () {
      final moov = Uint8List.fromList([
        ..._trak(handlerType: 'vide', format: 'hvc1'),
        ..._trak(handlerType: 'meta', format: 'djmd'),
      ]);
      final r = parseMoovAtoms(moov);
      expect(r.hasDjmd, isTrue);
      expect(r.hasGpmd, isFalse);
      expect(r.tracks.last.durationMs, 1000);
      expect(r.diagnosisHint, contains('djmd'));
    });

    test('识别 GoPro GPMD 轨', () {
      final moov = Uint8List.fromList([
        ..._trak(handlerType: 'vide', format: 'hvc1'),
        ..._trak(handlerType: 'meta', format: 'gpmd'),
      ]);
      final r = parseMoovAtoms(moov);
      expect(r.hasGpmd, isTrue);
      expect(r.hasDjmd, isFalse);
      expect(r.diagnosisHint, isNull);
    });

    test('识别微信转码件并提示用原片', () {
      final moov = Uint8List.fromList([
        ..._trak(handlerType: 'vide', format: 'hvc1'),
        ..._trak(handlerType: 'soun', format: 'mp4a'),
        ..._transcodeMeta(),
      ]);
      final r = parseMoovAtoms(moov);
      expect(r.wechatTranscoded, isTrue);
      expect(r.encoder, 'Lavf58.20.100');
      expect(r.hasMetadataTrack, isFalse);
      expect(r.diagnosisHint, contains('微信压缩'));
    });

    test('空 moov 不抛异常', () {
      final r = parseMoovAtoms(Uint8List(8));
      expect(r.tracks, isEmpty);
      expect(r.diagnosisHint, isNull);
    });
  });
}
