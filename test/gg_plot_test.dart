/// G-G 散点图组件回归（2026-12-12 改版）：
/// - 量程纯函数：默认 ±1g，超出按 0.25 向上取整；
/// - 点色随合成 G 变亮（不是按速度）；
/// - 整段图渲染不报错、齿轮菜单可切换显示项；
/// - 实时小图（时间轴右侧）在游标越界时也不崩。
import 'package:drive_track/gg_plot.dart';
import 'package:drive_track/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, double latG, double longG) => TrackPoint(
  timeMs: t,
  lat: 31.3,
  lon: 121.5,
  alt: 10,
  speed: 20,
  bearing: 0,
  hAcc: 5,
  vAcc: 8,
  speedAcc: 0.5,
  provider: 'gps',
  longG: longG,
  latG: latG,
  vertG: 0,
  pitch: 0,
  roll: 0,
  heading: 0,
  pressureHpa: 1013,
  calibrated: true,
  altValid: true,
);

void main() {
  group('量程', () {
    test('默认 ±1g（保证 1g 圆与刻度可读）', () {
      final s = ggSamplesOf([_pt(0, 0.3, -0.4), _pt(1, 0.2, 0.5)]);
      expect(ggRangeFor(s), 1.0);
    });

    test('超出时按 0.25 向上取整', () {
      final s = ggSamplesOf([_pt(0, 1.1, -0.2)]);
      expect(ggRangeFor(s), 1.25);
      final big = ggSamplesOf([_pt(0, -1.62, 0.2)]);
      expect(ggRangeFor(big), 1.75);
    });

    test('无数据仍是 1g，不返回 0/NaN', () {
      expect(ggRangeFor(const []), 1.0);
    });
  });

  test('点色随合成 G 变亮', () {
    final light = ggDotColor(0.05);
    final heavy = ggDotColor(1.2);
    // 亮度（近似）：重踩点明显更亮。
    expect(
      (heavy.r + heavy.g + heavy.b),
      greaterThan(light.r + light.g + light.b),
    );
    // 极端值不越界。
    final over = ggDotColor(9);
    expect(over.a, 1.0);
  });

  testWidgets('整段图渲染 + 齿轮切换显示项', (tester) async {
    final pts = [
      for (var i = 0; i < 40; i++)
        _pt(i * 100, 0.8 * (i % 5) / 4 - 0.4, 0.6 * (i % 3) / 2 - 0.3),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: GgPlot(points: pts, height: 220)),
      ),
    );
    expect(find.byType(GgPlot), findsOneWidget);
    expect(find.byKey(const ValueKey('gg-settings')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('gg-settings')));
    await tester.pumpAndSettle();
    expect(find.text('点间连线（看走线形状）'), findsOneWidget);
    expect(find.text('按合成 G 着色'), findsOneWidget);
    expect(find.text('网格与刻度'), findsOneWidget);

    // 关掉连线：菜单收起后不抛错，画面按同一份实测点重绘。
    await tester.tap(find.text('点间连线（看走线形状）'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('实时小图：游标越界钳制，不崩', (tester) async {
    final pts = [for (var i = 0; i < 10; i++) _pt(i * 100, 0.1, 0.2)];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GgLiveDot(points: pts, cursorIndex: 999, size: 90),
          ),
        ),
      ),
    );
    expect(find.byType(GgLiveDot), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 空点集（该圈无标定数据）同样不崩。
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: GgLiveDot(points: [], cursorIndex: 0)),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
