import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:drive_track/lean_estimator.dart';
import 'package:drive_track/lean_gauge.dart';

Widget _wrap(Widget child) => MaterialApp(
  home: Scaffold(
    backgroundColor: Colors.black,
    body: Center(child: SizedBox(width: 340, height: 220, child: child)),
  ),
);

void main() {
  group('LeanAttitudeGauge 街道飞机姿态地平仪（数字在圆内）', () {
    testWidgets('标定后右倾渲染正常，语义读出正角度', (tester) async {
      await tester.pumpWidget(_wrap(const LeanAttitudeGauge(
        leanDeg: 32,
        available: true,
        quality: LeanQuality.good,
      )));
      expect(tester.takeException(), isNull);
      expect(find.byType(LeanAttitudeGauge), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
      expect(find.bySemanticsLabel('倾角 +32.0 度'), findsOneWidget);
    });

    testWidgets('左倾渲染正常，语义读出负角度', (tester) async {
      await tester.pumpWidget(_wrap(const LeanAttitudeGauge(
        leanDeg: -18,
        available: true,
        quality: LeanQuality.good,
      )));
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('倾角 -18.0 度'), findsOneWidget);
    });

    testWidgets('未标定不编角度：渲染不抛错且尺寸固定', (tester) async {
      await tester.pumpWidget(_wrap(const LeanAttitudeGauge(
        leanDeg: 40,
        available: false,
        quality: LeanQuality.unreliable,
      )));
      expect(tester.takeException(), isNull);
      final gauge = tester.widget<LeanAttitudeGauge>(find.byType(LeanAttitudeGauge));
      expect(gauge.size, 118);
      expect(find.bySemanticsLabel('倾角未标定'), findsOneWidget);
    });

    testWidgets('超量程倾角不抛错（显示钳制在 ±maxDeg）', (tester) async {
      await tester.pumpWidget(_wrap(const LeanAttitudeGauge(
        leanDeg: 200,
        available: true,
        quality: LeanQuality.good,
      )));
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('倾角 +60.0 度'), findsOneWidget);
    });
  });

  group('LeanAttitudeGauge 俯仰（翘头 / 翘尾）', () {
    testWidgets('出弯翘头渲染正常，语义读出抬头', (tester) async {
      await tester.pumpWidget(_wrap(const LeanAttitudeGauge(
        leanDeg: 38,
        pitchDeg: 12,
        available: true,
        quality: LeanQuality.good,
        size: 176,
      )));
      expect(tester.takeException(), isNull);
      expect(
        find.bySemanticsLabel('倾角 +38.0 度 · 抬头 12 度'),
        findsOneWidget,
      );
      final gauge = tester.widget<LeanAttitudeGauge>(
        find.byType(LeanAttitudeGauge),
      );
      expect(gauge.pitchDeg, 12);
      expect(gauge.size, 176);
    });

    testWidgets('重刹翘尾渲染正常，语义读出低头', (tester) async {
      await tester.pumpWidget(_wrap(const LeanAttitudeGauge(
        leanDeg: -25,
        pitchDeg: -8,
        available: true,
        quality: LeanQuality.good,
        size: 176,
      )));
      expect(tester.takeException(), isNull);
      expect(
        find.bySemanticsLabel('倾角 -25.0 度 · 低头 8 度'),
        findsOneWidget,
      );
    });

    testWidgets('俯仰超量程钳制在 ±35°，未标定不编俯仰', (tester) async {
      await tester.pumpWidget(_wrap(const LeanAttitudeGauge(
        leanDeg: 10,
        pitchDeg: 80,
        available: true,
        quality: LeanQuality.good,
      )));
      expect(tester.takeException(), isNull);
      expect(
        find.bySemanticsLabel('倾角 +10.0 度 · 抬头 35 度'),
        findsOneWidget,
      );
      await tester.pumpWidget(_wrap(const LeanAttitudeGauge(
        leanDeg: 10,
        pitchDeg: 80,
        available: false,
        quality: LeanQuality.unreliable,
      )));
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('倾角未标定'), findsOneWidget);
    });
  });

  group('LeanStreetBar 街道摩托实时倾角长条', () {
    testWidgets('标定后读数带符号，语义可读', (tester) async {
      await tester.pumpWidget(_wrap(const LeanStreetBar(
        leanDeg: -23.4,
        available: true,
        quality: LeanQuality.good,
      )));
      expect(tester.takeException(), isNull);
      expect(find.byType(LeanStreetBar), findsOneWidget);
      expect(find.text('-23.4°'), findsOneWidget);
      expect(find.bySemanticsLabel('实时倾角 -23.4 度'), findsOneWidget);
    });

    testWidgets('未标定不编数字，量程保持 60°', (tester) async {
      await tester.pumpWidget(_wrap(const LeanStreetBar(
        leanDeg: 50,
        available: false,
        quality: LeanQuality.unreliable,
      )));
      expect(tester.takeException(), isNull);
      expect(find.text('未标定'), findsOneWidget);
      expect(find.bySemanticsLabel('实时倾角未标定'), findsOneWidget);
      expect(
        tester.widget<LeanStreetBar>(find.byType(LeanStreetBar)).maxDeg,
        60,
      );
    });

    testWidgets('超量程倾角钳制显示 +60.0°', (tester) async {
      await tester.pumpWidget(_wrap(const LeanStreetBar(
        leanDeg: 120,
        available: true,
        quality: LeanQuality.good,
      )));
      expect(tester.takeException(), isNull);
      expect(find.text('+60.0°'), findsOneWidget);
    });
  });

  group('LeanArcPro 赛道 MotoGP 风格圆形倾角表', () {
    testWidgets('标定带峰值渲染并读出带符号角度', (tester) async {
      await tester.pumpWidget(_wrap(LeanArcPro(
        leanDeg: -41,
        available: true,
        quality: LeanQuality.good,
        peakDeg: -47,
        height: 190,
      )));
      expect(tester.takeException(), isNull);
      expect(find.byType(LeanArcPro), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
      expect(
        find.bySemanticsLabel('赛道倾角 -41 度，峰值 -47 度'),
        findsOneWidget,
      );
      final gauge = tester.widget<LeanArcPro>(find.byType(LeanArcPro));
      expect(gauge.height, 190);
      expect(gauge.maxDeg, 90);
    });

    testWidgets('信号弱仍渲染但不抛错', (tester) async {
      await tester.pumpWidget(_wrap(const LeanArcPro(
        leanDeg: 25,
        available: true,
        quality: LeanQuality.degraded,
        height: 190,
      )));
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('赛道倾角 +25 度'), findsOneWidget);
    });

    testWidgets('未标定不编角度', (tester) async {
      await tester.pumpWidget(_wrap(const LeanArcPro(
        leanDeg: 60,
        available: false,
        quality: LeanQuality.unreliable,
        peakDeg: 60,
        height: 190,
      )));
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('赛道倾角未标定'), findsOneWidget);
    });

    testWidgets('超量程按 ±90° 钳制', (tester) async {
      await tester.pumpWidget(_wrap(const LeanArcPro(
        leanDeg: 120,
        available: true,
        quality: LeanQuality.good,
        peakDeg: 150,
        height: 190,
      )));
      expect(tester.takeException(), isNull);
      expect(
        find.bySemanticsLabel('赛道倾角 +90 度，峰值 +90 度'),
        findsOneWidget,
      );
    });
  });
}
