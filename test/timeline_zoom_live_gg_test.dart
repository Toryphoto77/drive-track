/// 时间轴手势缩放回归（用户 2026-12-12 反馈）：
/// 「双击放大之后还是要支持手势缩放」。
///
/// 旧实现把 onScale* 与 onHorizontalDrag* 挂在同一个 GestureDetector 上，
/// 横向拖动识别器先赢下手势竞技场，双指捏合根本收不到。现在改为
/// Listener 直读原始指针：单指拖动 scrub 照旧，双指才缩放。
///
/// 覆盖：
/// - 纯函数 timelineWindowForAnchor（围绕双指中心缩放、不越界）；
/// - 双击只看一条曲线后，双指捏合仍能把时间窗放大（顶栏出现倍率）；
/// - 实时 G-G 小图默认在，菜单可关。
import 'package:drive_track/lap_timeline.dart';
import 'package:drive_track/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, double speed) => TrackPoint(
  timeMs: t,
  lat: 31.3 + t / 1e7,
  lon: 121.5,
  alt: 10,
  speed: speed,
  bearing: 0,
  hAcc: 5,
  vAcc: 8,
  speedAcc: 0.5,
  provider: 'gps',
  longG: 0.2,
  latG: 0.4,
  vertG: 0,
  pitch: 0,
  roll: 0,
  heading: 0,
  pressureHpa: 1013,
  calibrated: true,
  altValid: true,
);

List<TrackPoint> _pts() => [
  for (var i = 0; i <= 100; i++) _pt(1000 + i * 100, 20 + (i % 7)),
];

void main() {
  group('可见窗口纯函数', () {
    test('全程 scale=1', () {
      final w = timelineWindowForAnchor(
        totalMs: 10000,
        scale: 1.0,
        anchorMs: 5000,
      );
      expect(w.startMs, 0);
      expect(w.endMs, 10000);
    });

    test('围绕锚点缩放：锚点保持在同一比例位置', () {
      final w = timelineWindowForAnchor(
        totalMs: 10000,
        scale: 0.25,
        anchorMs: 6000,
        focalFrac: 0.5,
      );
      expect(w.endMs - w.startMs, 2500);
      expect(w.startMs, 4750);
      expect(w.endMs, 7250);
    });

    test('靠近边缘时钳制，不出现负起点/超尾窗口', () {
      final left = timelineWindowForAnchor(
        totalMs: 10000,
        scale: 0.2,
        anchorMs: 0,
        focalFrac: 0.5,
      );
      expect(left.startMs, 0);
      expect(left.endMs, 2000);
      final right = timelineWindowForAnchor(
        totalMs: 10000,
        scale: 0.2,
        anchorMs: 10000,
        focalFrac: 0.5,
      );
      expect(right.startMs, 8000);
      expect(right.endMs, 10000);
    });

    test('禁得住极小 scale 与空轨迹', () {
      final tiny = timelineWindowForAnchor(
        totalMs: 1000,
        scale: 0.001,
        anchorMs: 500,
      );
      expect(tiny.endMs - tiny.startMs, greaterThanOrEqualTo(1));
      final none = timelineWindowForAnchor(totalMs: 0, scale: 0.5, anchorMs: 0);
      expect(none.startMs, 0);
      expect(none.endMs, 0);
    });
  });

  test('最近点查找与分析页同口径（二分）', () {
    final el = [0, 100, 200, 300];
    expect(timelineNearestIndex(el, -50), 0);
    expect(timelineNearestIndex(el, 0), 0);
    expect(timelineNearestIndex(el, 140), 1);
    expect(timelineNearestIndex(el, 999), 3);
    expect(timelineNearestIndex(const [], 100), 0);
  });

  testWidgets('双击只看一条后，双指捏合仍能缩放时间窗', (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 500,
            child: LapTimelineView(points: _pts(), height: 360),
          ),
        ),
      ),
    );

    final plot = find.byKey(const ValueKey('timeline-plot'));
    expect(plot, findsOneWidget);

    // 先双击「放大」某一条曲线（只看这一种数据）——用户反馈的场景：
    // 双击之后还要能双指缩放。
    await tester.tap(plot);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(plot);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('timeline-isolate-hint')), findsOneWidget);

    // 双指捏开：横向拖动识别器不应再把缩放吃掉。
    final center = tester.getCenter(plot);
    final g1 = await tester.startGesture(center - const Offset(30, 0));
    final g2 = await tester.startGesture(center + const Offset(30, 0));
    await tester.pump();
    await g1.moveBy(const Offset(-60, 0));
    await g2.moveBy(const Offset(60, 0));
    await tester.pump();
    await g1.up();
    await g2.up();
    await tester.pump();
    // 双击识别器在按下时会挂一个短定时器，跑完再断言，否则测试框架报
    // “Timer is still pending”。
    await tester.pump(const Duration(seconds: 1));

    // 顶栏出现放大倍率与可见区间（scale<1）。
    expect(find.textContaining('×'), findsWidgets);
    expect(find.textContaining('可见'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('实时 G-G 小图默认显示，菜单可关闭', (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 420,
            child: LapTimelineView(points: _pts(), height: 360),
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('timeline-live-gg')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('timeline-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('实时 G-G 图（随播放头）'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('timeline-live-gg')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
