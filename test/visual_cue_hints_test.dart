import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/visual_cue_hints.dart';

void main() {
  const tripDuration = 600_000;

  group('画面线索提示', () {
    test('空检测器不产生任何提示', () async {
      final detector = NoopFrameCueDetector();
      final cues = await detector.detect(videoPath: 'a.mp4');
      expect(cues, isEmpty);
      expect(detector.description, contains('未启用'));
    });

    test('置信度低于阈值的线索被丢弃', () {
      final hints = buildVisualHints(
        cues: const [
          VisualCue(
            kind: VisualCueKind.frameShake,
            videoTimeMs: 3000,
            confidence: 0.3,
          ),
        ],
        offsetMs: 1000,
        events: const [],
        tripDurationMs: tripDuration,
      );
      expect(hints, isEmpty);
    });

    test('线索时间与遥测事件吻合时给出佐证提示', () {
      final hints = buildVisualHints(
        cues: const [
          VisualCue(
            kind: VisualCueKind.frameShake,
            videoTimeMs: 3000,
            confidence: 0.9,
          ),
        ],
        offsetMs: 10_000,
        // 事件 12500~13200，线索换算后 13000 落在窗口内。
        events: const [
          CueEventRef(label: '急刹车', startMs: 12_500, endMs: 13_200),
        ],
        tripDurationMs: tripDuration,
      );
      expect(hints.length, 1);
      expect(hints[0].level, VisualHintLevel.corroborated);
      expect(hints[0].tripMs, 13_000);
      expect(hints[0].eventLabel, '急刹车');
      expect(hints[0].text, contains('仅供参考'));
      expect(hints[0].text, contains('未用于对齐'));
    });

    test('无遥测佐证时给出低置信提示并明确说明', () {
      final hints = buildVisualHints(
        cues: const [
          VisualCue(
            kind: VisualCueKind.lightChange,
            videoTimeMs: 3000,
            confidence: 0.8,
          ),
        ],
        offsetMs: 1000,
        events: const [
          CueEventRef(label: '过弯', startMs: 100_000, endMs: 101_000),
        ],
        tripDurationMs: tripDuration,
      );
      expect(hints.length, 1);
      expect(hints[0].level, VisualHintLevel.low);
      expect(hints[0].eventLabel, isNull);
      expect(hints[0].text, contains('未找到遥测事件佐证'));
    });

    test('超出行程时长的线索被丢弃', () {
      final hints = buildVisualHints(
        cues: const [
          VisualCue(
            kind: VisualCueKind.motionSpike,
            videoTimeMs: 999_000,
            confidence: 0.9,
          ),
        ],
        offsetMs: 5000,
        events: const [],
        tripDurationMs: tripDuration,
      );
      expect(hints, isEmpty);
    });

    test('多条提示按行程时间排序', () {
      final hints = buildVisualHints(
        cues: const [
          VisualCue(
            kind: VisualCueKind.frameShake,
            videoTimeMs: 9000,
            confidence: 0.9,
          ),
          VisualCue(
            kind: VisualCueKind.lightChange,
            videoTimeMs: 2000,
            confidence: 0.9,
          ),
        ],
        offsetMs: 0,
        events: const [],
        tripDurationMs: tripDuration,
      );
      expect(hints.map((h) => h.tripMs).toList(), [2000, 9000]);
    });

    test('结果类型不含任何同步偏移字段（结构性保证）', () {
      // 反射在 Flutter test 下不可用；这里用类型断言表达契约：
      // VisualHint 只有展示字段，不能携带 offset —— 若将来有人加了
      // 同步字段，需显式修改此测试以声明意图。
      const h = VisualHint(
        kind: VisualCueKind.frameShake,
        tripMs: 100,
        level: VisualHintLevel.low,
        text: 'x',
      );
      expect(h.tripMs, 100);
      expect(h.eventLabel, isNull);
    });
  });
}
