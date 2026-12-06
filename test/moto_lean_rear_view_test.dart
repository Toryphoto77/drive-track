import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:drive_track/lean_estimator.dart';
import 'package:drive_track/lean_gauge.dart';

Widget _wrap(Widget child) => MaterialApp(
  home: Scaffold(
    backgroundColor: Colors.black,
    body: SizedBox(width: 340, height: 220, child: child),
  ),
);

void main() {
  group('MotoLeanRearView 摩托后视图倾角', () {
    testWidgets('右倾显示角度与“右倾”', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const MotoLeanRearView(
            leanDeg: 32,
            available: true,
            quality: LeanQuality.good,
          ),
        ),
      );
      expect(find.text('32°'), findsOneWidget);
      expect(find.text('右倾'), findsOneWidget);
      expect(find.text('后视图'), findsOneWidget);
    });

    testWidgets('左倾显示角度与“左倾”', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const MotoLeanRearView(
            leanDeg: -18,
            available: true,
            quality: LeanQuality.good,
          ),
        ),
      );
      expect(find.text('18°'), findsOneWidget);
      expect(find.text('左倾'), findsOneWidget);
    });

    testWidgets('接近垂直显示“直立”', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const MotoLeanRearView(
            leanDeg: 0.8,
            available: true,
            quality: LeanQuality.good,
          ),
        ),
      );
      expect(find.text('0°'), findsOneWidget);
      expect(find.text('直立'), findsOneWidget);
    });

    testWidgets('未标定不编角度，显示占位与“未标定”', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const MotoLeanRearView(
            leanDeg: 40,
            available: false,
            quality: LeanQuality.unreliable,
          ),
        ),
      );
      expect(find.text('—'), findsOneWidget);
      expect(find.text('未标定'), findsOneWidget);
      expect(find.text('40°'), findsNothing);
      expect(find.text('右倾'), findsNothing);
    });
  });
}
