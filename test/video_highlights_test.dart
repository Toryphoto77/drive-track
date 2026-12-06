import 'package:drive_track/highlight_detect.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/recorder.dart';
import 'package:drive_track/track_timing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('HighlightDetector', () {
    test('空数据返回空列表，不崩', () {
      expect(HighlightDetector.detect(tripPoints: []), isEmpty);
      expect(HighlightDetector.detect(tripPoints: [], laps: []), isEmpty);
    });

    test('急刹检测：longG < -0.5 的段被识别', () {
      final pts = <TrackPoint>[
        for (var i = 0; i < 10; i++) _pt(1000 + i * 100, longG: 0.0),
        for (var i = 0; i < 5; i++) _pt(2000 + i * 100, longG: -0.7),
        for (var i = 0; i < 10; i++) _pt(3000 + i * 100, longG: 0.0),
      ];
      final hits = HighlightDetector.detect(tripPoints: pts);
      final brakes = hits.where((e) => e.kind == HighlightKind.hardBrake).toList();
      expect(brakes, isNotEmpty);
    });

    test('全油门检测：longG > 0.5 的段被识别', () {
      final pts = <TrackPoint>[
        for (var i = 0; i < 10; i++) _pt(1000 + i * 100, longG: 0.0),
        for (var i = 0; i < 5; i++) _pt(2000 + i * 100, longG: 0.8),
        for (var i = 0; i < 10; i++) _pt(3000 + i * 100, longG: 0.0),
      ];
      final hits = HighlightDetector.detect(tripPoints: pts);
      final accels = hits.where((e) => e.kind == HighlightKind.hardAccel).toList();
      expect(accels, isNotEmpty);
    });

    test('最快分段检测：有 laps 时识别全局最快的每个 sector', () {
      final laps = [
        Lap(
          number: 1, startMs: 1000, endMs: 2000, durationMs: 1000,
          pausedMs: 0, dwellNotCounted: false, sectorsMs: [400, 300, 300],
        ),
        Lap(
          number: 2, startMs: 2000, endMs: 2900, durationMs: 900,
          pausedMs: 0, dwellNotCounted: false, sectorsMs: [350, 250, 300],
        ),
      ];
      final hits = HighlightDetector.detect(tripPoints: [], laps: laps);
      final sectors = hits.where((e) => e.kind == HighlightKind.fastestSector).toList();
      expect(sectors.length, 3); // S1=350(L2), S2=250(L2), S3=300(并列取先)
    });

    test('破 PB 检测：session best 比历史最快快 > 0 时识别', () {
      final bestLapMs = 100000; // 历史最快
      final laps = [
        Lap(
          number: 1, startMs: 1000, endMs: 50000, durationMs: 49000,
          pausedMs: 0, dwellNotCounted: false, sectorsMs: const [16000, 16000, 17000],
        ),
      ];
      final hits = HighlightDetector.detect(
        tripPoints: [], laps: laps, bestLapMs: bestLapMs,
      );
      final pb = hits.where((e) => e.kind == HighlightKind.brokenPb).toList();
      expect(pb.length, 1);
    });

    test('强度范围 0-1', () {
      final pts = <TrackPoint>[
        for (var i = 0; i < 10; i++) _pt(1000 + i * 100, longG: 0.0),
        for (var i = 0; i < 10; i++) _pt(2000 + i * 100, longG: 0.9),
        for (var i = 0; i < 10; i++) _pt(3000 + i * 100, longG: 0.0),
      ];
      final hits = HighlightDetector.detect(tripPoints: pts, topN: 100);
      for (final h in hits) {
        expect(h.intensity, greaterThanOrEqualTo(0.0));
        expect(h.intensity, lessThanOrEqualTo(1.0));
      }
    });

    test('Top N 选取正确', () {
      // 造 4 段，强度从 0.6 到 0.9。段之间 gap 60s 避免被合并。
      final pts = <TrackPoint>[];
      final thresholds = [0.6, 0.7, 0.8, 0.9];
      final int gapMs = 60000;
      int t = 1000;
      for (final th in thresholds) {
        for (var i = 0; i < 10; i++) pts.add(_pt(t++, longG: 0));
        for (var i = 0; i < 10; i++) pts.add(_pt(t++, longG: th));
        t += gapMs;
      }
      final hits = HighlightDetector.detect(tripPoints: pts, topN: 2);
      expect(hits.length, 2);
      expect(hits[0].intensity, greaterThanOrEqualTo(hits[1].intensity));
    });

    test('相邻高光合并：< 2s 的同类型（硬刹/全油）合并成一段', () {
      final pts = <TrackPoint>[
        // 第一波急刹
        for (var i = 0; i < 5; i++) _pt(1000 + i * 100, longG: -0.7),
        // 间隔 300ms 空白（<2s 合并条件）
        for (var i = 0; i < 3; i++) _pt(1500 + i * 100, longG: 0),
        // 第二波急刹（应被合并）
        for (var i = 0; i < 5; i++) _pt(1800 + i * 100, longG: -0.7),
        // 远间隔（>2s）的第三波——单独一段
        for (var i = 0; i < 20; i++) _pt(3000 + i * 100, longG: 0),
        for (var i = 0; i < 5; i++) _pt(5000 + i * 100, longG: -0.7),
      ];
      final hits = HighlightDetector.detect(tripPoints: pts, topN: 100);
      final brakes = hits.where((e) => e.kind == HighlightKind.hardBrake).toList();
      expect(brakes.length, 2); // 前两段合并，第三段单独
    });

    test('不同类型不会合并', () {
      final pts = <TrackPoint>[
        for (var i = 0; i < 5; i++) _pt(1000 + i * 100, longG: -0.7), // 急刹
        for (var i = 0; i < 3; i++) _pt(1500 + i * 100, longG: 0),
        for (var i = 0; i < 5; i++) _pt(1800 + i * 100, longG: 0.7), // 全油门
      ];
      final hits = HighlightDetector.detect(tripPoints: pts, topN: 100);
      expect(hits.length, 2); // 一个急刹 + 一个全油门
    });

    test('gsample 输入也能检测', () {
      final samples = <GSample>[
        for (var i = 0; i < 10; i++) GSample(1000 + i * 100, 0, 0),
        for (var i = 0; i < 5; i++) GSample(2000 + i * 100, -0.8, 0),
        for (var i = 0; i < 10; i++) GSample(3000 + i * 100, 0, 0),
      ];
      final hits = HighlightDetector.detect(tripPoints: [], gHistory: samples, topN: 10);
      expect(hits, isNotEmpty);
    });

    test('ghost delta 翻转检测', () {
      final deltas = <(int, double)>[
        (0, 3000),
        (500, 2000),
        (1000, 500),
        (1500, -200),   // 从正变负
        (2000, -1000),
      ];
      final hits = HighlightDetector.detect(
        tripPoints: [], ghostDeltas: deltas, topN: 10,
      );
      final flips = hits.where((e) => e.kind == HighlightKind.ghostDeltaFlip).toList();
      expect(flips.length, 1);
    });

    test('导出 padding 计算', () {
      const events = [
        HighlightEvent(
          startMs: 5000, endMs: 7000,
          kind: HighlightKind.hardBrake, intensity: 0.9,
        ),
      ];
      final padded = HighlightDetector.paddedRanges(events);
      expect(padded.length, 1);
      expect(padded.first.$1, 4500); // -0.5s
      expect(padded.first.$2, 8000);  // +1.0s
    });

    test('空数据 paddedRanges 返回空', () {
      expect(HighlightDetector.paddedRanges([]), isEmpty);
    });
  });
}

/// 帮助函数：构造一个 TrackPoint。
TrackPoint _pt(int timeMs, {double longG = 0}) {
  return TrackPoint(
    timeMs: timeMs,
    lat: 30 + (timeMs % 1000) / 100000,
    lon: 120 + (timeMs % 1000) / 100000,
    alt: 0,
    speed: 15,
    bearing: 0,
    hAcc: 5,
    vAcc: 5,
    speedAcc: 0,
    provider: 'test',
    longG: longG,
    latG: 0,
    vertG: 0,
    pitch: 0,
    roll: 0,
    heading: 0,
    pressureHpa: 1013,
    calibrated: false,
  );
}
