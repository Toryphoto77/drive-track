import 'dart:convert';
import 'dart:typed_data';

import 'package:drive_track/video_camera_metadata.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _gpsuTag(String iso) {
  final payload = utf8.encode(iso);
  final padded = (payload.length + 3) & ~3;
  final b = Uint8List(8 + padded);
  for (var i = 0; i < 4; i++) {
    b[i] = 'GPSU'.codeUnitAt(i);
  }
  b[4] = 'c'.codeUnitAt(0);
  b[5] = 1;
  b[6] = (payload.length >> 8) & 0xff;
  b[7] = payload.length & 0xff;
  b.setRange(8, 8 + payload.length, payload);
  return b;
}

void main() {
  final cameraUtc = DateTime.utc(2026, 12, 7, 10, 0, 0);
  final tripStart = cameraUtc.millisecondsSinceEpoch - 3000; // 相机晚开录 3s

  group('相机元数据锚点', () {
    test('GPMD GPSU 给出可信开录时间并算出修正量', () {
      final bytes = _gpsuTag('2026-12-07T10:00:00.000Z');
      // 文件名时间比真实开录早 2s → 修正量应为 +2000ms。
      final fileCreatedMs = cameraUtc.millisecondsSinceEpoch - 2000;
      final a = analyzeGpmdForAnchor(
        bytes,
        fileCreatedMs: fileCreatedMs,
        tripStartMs: tripStart,
        videoDurationMs: 600000,
      );
      expect(a, isNotNull);
      expect(a!.cameraStartUtcMs, cameraUtc.millisecondsSinceEpoch);
      expect(a.correctionMs, 2000);
      expect(a.source, contains('GPMD'));
    });

    test('相机时间落在行程窗口外时回退', () {
      final bytes = _gpsuTag('2026-12-07T10:00:00.000Z');
      final a = analyzeGpmdForAnchor(
        bytes,
        fileCreatedMs: cameraUtc.millisecondsSinceEpoch,
        tripStartMs: tripStart + 3600 * 1000, // 行程在 1 小时后
        videoDurationMs: 600000,
      );
      expect(a, isNull);
    });

    test('无 GPSU（只有加速度）时回退', () {
      final bytes = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
      final a = analyzeGpmdForAnchor(
        bytes,
        fileCreatedMs: cameraUtc.millisecondsSinceEpoch,
        tripStartMs: tripStart,
        videoDurationMs: 600000,
      );
      expect(a, isNull);
    });

    test('修正量超过一天视为元数据错配，回退', () {
      final bytes = _gpsuTag('2026-12-07T10:00:00.000Z');
      final a = analyzeGpmdForAnchor(
        bytes,
        fileCreatedMs: cameraUtc.millisecondsSinceEpoch - 2 * 24 * 3600 * 1000,
        tripStartMs: tripStart,
        videoDurationMs: 600000,
      );
      expect(a, isNull);
    });
  });
}
