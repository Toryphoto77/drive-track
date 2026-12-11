import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/frame_cue_detector.dart';
import 'package:drive_track/visual_cue_hints.dart';

Uint8List _gray(int fill, {int? spikeAt}) {
  final f = Uint8List(FrameExtractSpec.bytesPerFrame);
  for (var i = 0; i < f.length; i++) {
    f[i] = fill;
  }
  if (spikeAt != null) f[spikeAt] = (fill + 100).clamp(0, 255);
  return f;
}

void main() {
  group('灰度帧画面线索分析', () {
    test('抽帧参数正确', () {
      final a = FrameExtractSpec.args();
      expect(a, contains('fps=2.0,scale=64:36'));
      expect(a, contains('gray'));
      expect(a, contains('rawvideo'));
      expect(FrameExtractSpec.bytesPerFrame, 64 * 36);
    });

    test('帧数不足时无线索', () {
      expect(
        analyzeGrayFrames([_gray(100)], frameIntervalMs: 500),
        isEmpty,
      );
    });

    test('恒定画面无线索', () {
      final frames = List.generate(10, (_) => _gray(100));
      expect(
        analyzeGrayFrames(frames, frameIntervalMs: 500),
        isEmpty,
      );
    });

    test('整体亮度突变检测为光线变化', () {
      final frames = [
        _gray(60),
        _gray(60),
        _gray(200), // 亮度骤升 → 光线突变
        _gray(200),
      ];
      final cues = analyzeGrayFrames(frames, frameIntervalMs: 500);
      expect(cues.map((c) => c.kind), contains(VisualCueKind.lightChange));
      final light = cues.firstWhere(
        (c) => c.kind == VisualCueKind.lightChange,
      );
      expect(light.videoTimeMs, 1000);
    });

    test('帧内像素差突增检测为画面抖动', () {
      // 前几帧平滑，后一帧出现大量相邻像素差。
      final frames = <Uint8List>[
        _gray(100),
        _gray(100),
        _gray(100),
        _gray(100),
      ];
      final last = _gray(100);
      for (var i = 0; i < last.length; i += 2) {
        last[i] = 200;
      }
      frames.add(last);
      final cues = analyzeGrayFrames(frames, frameIntervalMs: 500);
      expect(cues.map((c) => c.kind), contains(VisualCueKind.frameShake));
    });

    test('检测器包装把原始字节切成帧并分析', () async {
      // 两帧：暗 → 亮，应产出光线变化线索。
      final raw = Uint8List.fromList([
        ..._gray(50),
        ..._gray(220),
      ]);
      final detector = FrameDiffCueDetector(extractor: (_) async => raw);
      final cues = await detector.detect(videoPath: 'a.mp4');
      expect(cues, isNotEmpty);
      expect(
        cues.map((c) => c.kind),
        contains(VisualCueKind.lightChange),
      );
      expect(detector.description, contains('仅提示'));
    });

    test('抽帧失败返回空线索', () async {
      final detector = FrameDiffCueDetector(extractor: (_) async => null);
      expect(await detector.detect(videoPath: 'a.mp4'), isEmpty);
    });

    test('线索接入提示引擎后不产生同步字段', () {
      final cues = analyzeGrayFrames(
        [_gray(60), _gray(60), _gray(200), _gray(200)],
        frameIntervalMs: 500,
      );
      final hints = buildVisualHints(
        cues: cues,
        offsetMs: 5000,
        events: const [],
        tripDurationMs: 600_000,
      );
      expect(hints, isNotEmpty);
      // 提示里的时间是展示位置（视频时间 + 既有 offset），不是新算出的同步量。
      expect(hints.first.tripMs, 6000);
      for (final h in hints) {
        expect(h.text, contains('未用于对齐'));
      }
    });
  });
}
