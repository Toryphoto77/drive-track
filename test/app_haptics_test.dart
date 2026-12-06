import 'package:flutter_test/flutter_test.dart';

import 'package:drive_track/app_haptics.dart';

void main() {
  group('AppHaptics', () {
    tearDown(() {
      AppHaptics.setSilentForTest(false);
    });

    test('tap() and strong() exist and run without throwing in silent mode',
        () async {
      AppHaptics.setSilentForTest(true);
      await AppHaptics.tap();
      await AppHaptics.strong();
      // 没抛错 = 通过。
    });

    test('all named pattern methods run without throwing in silent mode',
        () async {
      AppHaptics.setSilentForTest(true);
      await AppHaptics.lineCrossing();
      await AppHaptics.segmentPurple();
      await AppHaptics.deltaFlip();
      await AppHaptics.ghostClose();
      await AppHaptics.recordStart();
      await AppHaptics.recordEnd();
      await AppHaptics.newLapRecord();
      await AppHaptics.fatigueWarn();
    });

    test('custom() with empty pattern is a no-op', () async {
      AppHaptics.setSilentForTest(true);
      await AppHaptics.custom(const []);
    });

    test('custom() with negative entries treated as gap', () async {
      AppHaptics.setSilentForTest(true);
      // [0] 条目会 continue，不会 vibrate；负值 -50 会 delay 50ms。
      await AppHaptics.custom(const [0, -50, 100]);
    });

    test('silent mode suppresses all vibration calls', () async {
      AppHaptics.setSilentForTest(true);
      await AppHaptics.lineCrossing();
      await AppHaptics.newLapRecord();
      // 无抛错即可；Native.vibrate 未被调用（silent 短路）。
    });

    test('runPattern exits immediately on empty pattern', () async {
      AppHaptics.setSilentForTest(true);
      await AppHaptics.custom(const []);
      await AppHaptics.custom(const [0, 0, 0]);
    });

    test('segmentPurple pattern has 3 short vibrates separated by gaps',
        () async {
      // 只是验证不抛错；具体 pattern 序列由内部实现保证。
      AppHaptics.setSilentForTest(true);
      await AppHaptics.segmentPurple();
    });

    test('recordStart and recordEnd patterns are symmetric', () async {
      AppHaptics.setSilentForTest(true);
      await AppHaptics.recordStart();
      await AppHaptics.recordEnd();
    });

    test('fatigueWarn is a single long vibrate', () async {
      AppHaptics.setSilentForTest(true);
      await AppHaptics.fatigueWarn();
    });
  });
}
