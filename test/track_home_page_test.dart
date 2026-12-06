import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:drive_track/track_home_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TripMeta _trackTrip(String id, int startMs) => TripMeta(
  id,
  TripMode.car,
  startMs,
  startMs + 600000,
  12345,
  0,
  false,
  isTrackMode: true,
  trackId: 'test-track',
  trackName: '测试赛道',
);

Widget _page() => MaterialApp(
  home: TrackHomePage(
    metas: [_trackTrip('old', 1000), _trackTrip('latest', 2000)],
    bestLapMsByTripId: const {'old': 84000, 'latest': 83000},
    loadTrip: (_) async => null,
  ),
);

void main() {
  testWidgets('首屏以最近一次真实记录为主，不再单设分析入口卡', (tester) async {
    await tester.pumpWidget(_page());
    await tester.pump();
    expect(find.text('最近一次记录'), findsOneWidget);
    expect(find.text('分析入口'), findsNothing);
    expect(find.text('赛道分析 · 最新一趟'), findsNothing);
  });

  testWidgets('长篇赛道模式说明默认不占首屏，点说明按钮后展开', (tester) async {
    await tester.pumpWidget(_page());
    await tester.pump();
    expect(find.text('赛道模式说明'), findsNothing);
    await tester.tap(find.byTooltip('赛道模式说明'));
    await tester.pumpAndSettle();
    expect(find.text('赛道模式说明'), findsOneWidget);
    expect(find.textContaining('赛道行程不评分'), findsOneWidget);
  });

  testWidgets('同赛道有前次有效圈时显示真实成绩变化', (tester) async {
    await tester.pumpWidget(_page());
    await tester.pump();
    expect(find.text('较上次快 1.000 秒'), findsOneWidget);
  });
}
