import 'dart:typed_data';

import 'package:drive_track/djmd.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> _varint(int v) {
  final out = <int>[];
  var n = v;
  while (n >= 0x80) {
    out.add((n & 0x7f) | 0x80);
    n >>= 7;
  }
  out.add(n);
  return out;
}

List<int> _tag(int field, int wire) => _varint((field << 3) | wire);

List<int> _len(int field, List<int> payload) =>
    [..._tag(field, 2), ..._varint(payload.length), ...payload];

List<int> _f32(int field, double value) {
  final b = ByteData(4)..setFloat32(0, value, Endian.little);
  return [..._tag(field, 5), ...b.buffer.asUint8List()];
}

List<int> _f64(int field, double value) {
  final b = ByteData(8)..setFloat64(0, value, Endian.little);
  return [..._tag(field, 1), ...b.buffer.asUint8List()];
}

List<int> _frameInfo(int id) => [..._tag(1, 0), ..._varint(id)];

List<int> _accel(double x, double y, double z) => [
      ..._f32(2, x),
      ..._f32(3, y),
      ..._f32(4, z),
    ];

List<int> _gpsInfo({
  required int frameId,
  required double ax,
  required double ay,
  required double az,
  double? lat,
  double? lon,
}) {
  final frame = [
    ..._len(1, _frameInfo(frameId)),
    ..._len(2, _len(10, _accel(ax, ay, az))),
  ];
  if (lat != null && lon != null) {
    frame.addAll(_len(4, _len(2, [
          ..._len(1, [
            ..._f64(2, lat),
            ..._f64(3, lon),
          ]),
        ])));
  }
  return frame;
}

void main() {
  group('DJI djmd 解析', () {
    test('读取帧号和相机加速度', () {
      final top = _len(3, _gpsInfo(frameId: 12, ax: 0.1, ay: -0.2, az: -0.98));
      final d = parseDjmd(Uint8List.fromList(top));
      expect(d.frames.length, 1);
      expect(d.frames.first.frameId, 12);
      expect(d.frames.first.accelX, closeTo(0.1, 1e-6));
      expect(d.frames.first.accelY, closeTo(-0.2, 1e-6));
      expect(d.frames.first.accelZ, closeTo(-0.98, 1e-6));
      expect(d.frames.first.hasAccel, isTrue);
    });

    test('读取 GPS 经纬度', () {
      final top = _len(3, _gpsInfo(
            frameId: 1,
            ax: 0,
            ay: 0,
            az: 0,
            lat: 31.23,
            lon: 121.47,
          ));
      final d = parseDjmd(Uint8List.fromList(top));
      expect(d.frames.first.latitude, closeTo(31.23, 1e-9));
      expect(d.frames.first.longitude, closeTo(121.47, 1e-9));
      expect(d.frames.first.hasGps, isTrue);
    });

    test('畸形数据不抛异常', () {
      final d = parseDjmd(Uint8List.fromList([0xff, 0xff, 0xff, 0xff, 1, 2]));
      expect(d.frames, isEmpty);
    });
  });
}
