import 'package:drive_track/my_page.dart';
import 'package:drive_track/profile_home_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('我的主页使用大车手卡与整面数据墙，真实统计完整显示', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        home: ProfileHomePage(
          username: '柴西',
          userId: '10001',
          bio: '记录每一次出发',
          vehicleLabel: '测试车辆',
          stats: [
            MyStat(label: '行程', value: '12'),
            MyStat(label: '总里程', value: '1234 km'),
            MyStat(label: '总时长', value: '18:20:00'),
            MyStat(label: '平均评分', value: '86'),
          ],
          trackStats: [
            MyStat(label: '赛道行程', value: '2'),
            MyStat(label: '赛道里程', value: '20 km'),
          ],
          totalTrips: 12,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('DRIVER PROFILE'), findsOneWidget);
    expect(find.text('柴西'), findsOneWidget);
    expect(find.text('DRIVING DISTANCE'), findsOneWidget);
    expect(find.text('1234 km'), findsOneWidget);
    expect(find.text('1234'), findsNothing);
    expect(find.text('测试车辆'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无行程与无圈速时不编数据，页面仍可正常滚动', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ProfileHomePage(username: '新用户', userId: '0', bio: ''),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('新用户'), findsOneWidget);
    expect(find.text('DRIVING DISTANCE'), findsNothing);
    expect(find.textContaining('1:'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
