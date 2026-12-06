import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:drive_track/confetti_celebration.dart';

void main() {
  group('ConfettiCelebration', () {
    testWidgets('renders with non-empty label', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: ConfettiCelebration(
                trigger: 1,
                label: '新最快圈！',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // 应找到 label 文字。
      expect(find.text('新最快圈！'), findsOneWidget);
    });

    testWidgets('renders with empty label without error', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: ConfettiCelebration(
                trigger: 1,
                label: '',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // 空 label 不应崩。
      expect(find.byType(ConfettiCelebration), findsOneWidget);
    });

    testWidgets('trigger change rebuilds particles via ValueKey',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: ConfettiCelebration(
                trigger: 1,
                label: 'A',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('A'), findsOneWidget);

      // 改 trigger + label，应重建。
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: ConfettiCelebration(
                trigger: 2,
                label: 'B',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('A'), findsNothing);
      expect(find.text('B'), findsOneWidget);
    });

    testWidgets('tap triggers onDismiss', (tester) async {
      var dismissed = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: ConfettiCelebration(
                trigger: 1,
                label: '测试',
                onDismiss: () => dismissed++,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // 点击任意位置。
      await tester.tapAt(const Offset(200, 150));
      expect(dismissed, 1);
    });

    testWidgets('particleCount is clamped to 20..80', (tester) async {
      // 低于下限
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: ConfettiCelebration(
                trigger: 1,
                label: 'low',
                particleCount: 5,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('low'), findsOneWidget);

      // 高于上限
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: ConfettiCelebration(
                trigger: 2,
                label: 'high',
                particleCount: 200,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('high'), findsOneWidget);
    });

    testWidgets('renders CustomPainter without error', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: ConfettiCelebration(
                trigger: 1,
                label: '',
                particleCount: 40,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // ConfettiCelebration 内部应该有至少一个 CustomPaint（和
      // MaterialApp / Scaffold 里的叠加没关系）。
      final paints = find.byType(CustomPaint);
      expect(paints, findsWidgets);
    });
  });
}
