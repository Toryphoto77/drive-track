/// 个人页分段控件与资料卡测试（v1.5.1 / v1.7.2）。
///
/// 覆盖：行程/动态/收藏/成就四段均渲染，标签与数字分开显示
/// （居中、无混排错位）；关注/粉丝/获赞已删除；赛道模式与日常驾驶
/// 用按钮切换，各自只展示本模式的数据；点“动态”切换分区。

import 'package:drive_track/app_locale.dart';
import 'package:drive_track/home_layout.dart';
import 'package:drive_track/my_page.dart';
import 'package:drive_track/track_widgets.dart';
import 'package:drive_track/vehicle_markers.dart';
import 'package:drive_track/vehicle_profile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _page({List<MyTripItem> trips = const []}) {
  return MaterialApp(
    home: Scaffold(
      body: MyPage(
        username: '柴西',
        userId: 'DT-1234',
        bio: 'hello',
        stats: const [],
        trips: trips,
        posts: const [],
        favorites: const [],
        achievements: const [],
      ),
    ),
  );
}

void main() {
  group('MyPage 分段控件与资料卡', () {
    testWidgets('四段 + 赛道/日常切换，社交行显示动态/关注/粉丝', (tester) async {
      await tester.pumpWidget(_page());
      await tester.pump();
      expect(find.text('行程'), findsOneWidget);
      expect(find.text('动态'), findsOneWidget);
      expect(find.text('收藏'), findsOneWidget);
      expect(find.text('成就'), findsOneWidget);
      // 社交行：公开动态数取真实行程，关注/粉丝云端未开放显示 0。
      expect(find.text('柴西'), findsOneWidget);
      expect(find.text('公开动态'), findsOneWidget);
      expect(find.text('关注'), findsOneWidget);
      expect(find.text('粉丝'), findsOneWidget);
      expect(find.text('获赞'), findsNothing);
      // 赛道模式 / 日常驾驶用按钮切换，默认（无圈速）在日常驾驶。
      expect(find.text('赛道模式'), findsOneWidget);
      expect(find.text('日常驾驶'), findsOneWidget);
      expect(find.text('还没有赛道圈速'), findsNothing);
      await tester.tap(find.text('赛道模式'));
      await tester.pump();
      expect(find.text('还没有赛道圈速'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点“动态”切换分区', (tester) async {
      await tester.pumpWidget(_page());
      await tester.pump();
      await tester.tap(find.text('动态'));
      await tester.pump();
      expect(find.textContaining('暂无动态'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('个人页没有语言开关，行程区打开记录页并保留公开开关', (tester) async {
      tester.view.physicalSize = const Size(400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var opened = 0;
      var toggled = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MyPage(
              username: '柴西',
              userId: 'DT-1234',
              bio: 'hello',
              stats: const [],
              trips: [
                MyTripItem(
                  id: 't1',
                  title: '汽车 · 1.20 km',
                  subtitle: '今天',
                  onTogglePublic: () => toggled++,
                ),
              ],
              posts: const [],
              favorites: const [],
              achievements: const [],
              onOpenTripsTab: () => opened++,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(LanguageSwitch), findsNothing);
      expect(find.text('语言'), findsNothing);
      // 上个版本前置的主操作已移除：记录入口只在首页 / 记录页。
      expect(find.text('开始记录'), findsNothing);
      expect(find.text('行程记录'), findsNothing);
      expect(find.text('打开行程记录'), findsOneWidget);
      await tester.tap(find.text('打开行程记录'));
      expect(opened, 1);
      expect(find.text('仅自己'), findsOneWidget);
      await tester.tap(find.text('仅自己'));
      expect(toggled, 1);
      // 个人页已改为 CustomScrollView + 吸顶分区栏：底部留白落在
      // 列表段的 SliverPadding 上，不再是 SingleChildScrollView.padding。
      final pads = tester
          .widgetList<SliverPadding>(find.byType(SliverPadding))
          .toList();
      expect(pads, isNotEmpty);
      final pad = pads.last.padding as EdgeInsets;
      expect(pad.bottom, greaterThanOrEqualTo(kPillNavHeight + 12));
      expect(tester.takeException(), isNull);
    });

    testWidgets('资料卡只保留编辑，不再显示我的主页与分享入口', (tester) async {
      await tester.pumpWidget(_page());
      await tester.pump();
      // 分享按钮不再出现在「我的」页，改到「我的主页」顶栏。
      expect(find.byIcon(Icons.share), findsNothing);
      expect(find.text('通过分享邀请'), findsNothing);
      // 编辑入口改为 40×40 图标按钮，文案放在 tooltip/semantics 里。
      expect(find.byTooltip('编辑资料'), findsOneWidget);
      // 头行：头像 + 名字/ID；简介移到头行下方通栏。
      expect(find.text('柴西'), findsOneWidget);
      expect(find.text('hello'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('资料卡下方展示我的座驾模型，整块进入车库', (tester) async {
      tester.view.physicalSize = const Size(500, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MyPage(
              username: '柴西',
              userId: '12345678',
              bio: '',
              stats: const [],
              trips: const [],
              posts: const [],
              favorites: const [],
              achievements: const [],
              vehicle: const VehicleProfile(
                id: 'car-1',
                name: '保时捷 911',
                brand: '保时捷',
                model: '911',
              ),
              vehicleSelection: const VehicleMarkerSelection(),
              onOpenGarage: () => opened++,
              garageCount: 1,
            ),
          ),
        ),
      );
      await tester.pump();
      // 座驾展示从大图收成紧凑入口行，用稳定 key 定位整块。
      expect(find.byKey(const ValueKey('my-vehicle-showcase')), findsOneWidget);
      expect(find.text('我的车库'), findsOneWidget);
      expect(find.text('当前车辆'), findsOneWidget);
      expect(find.text('保时捷 911'), findsOneWidget);
      expect(find.text('汽车'), findsOneWidget);
      expect(find.text('我的主页'), findsNothing);
      expect(find.text('车库'), findsNothing);
      // 车辆剪影图已取消：车库卡片改为文字信息 + 左右滑动切换。
      expect(find.byType(PageView), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('my-vehicle-showcase')));
      expect(opened, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('车库绑定多辆车时可左右滑动切换，按当前位置显示计数', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(500, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MyPage(
              username: '柴西',
              userId: '12345678',
              bio: '',
              stats: const [],
              trips: const [],
              posts: const [],
              favorites: const [],
              achievements: const [],
              vehicles: const [
                VehicleProfile(id: 'c1', name: '保时捷 911', brand: '保时捷', model: '911'),
                VehicleProfile(id: 'm1', name: '雅马哈 R1', brand: '雅马哈', model: 'R1', mode: VehicleMode.moto),
              ],
              onOpenGarage: () {},
              garageCount: 2,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(PageView), findsOneWidget);
      expect(find.text('保时捷 911'), findsOneWidget);
      expect(find.textContaining('1/2'), findsOneWidget);
      // 向左滑到第二辆（摩托）
      await tester.drag(find.byType(PageView), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.text('雅马哈 R1'), findsOneWidget);
      expect(find.textContaining('2/2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('没有座驾时显示真实添加空态，不展示虚构模型', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MyPage(
              username: '柴西',
              userId: '12345678',
              bio: '',
              stats: const [],
              trips: const [],
              posts: const [],
              favorites: const [],
              achievements: const [],
              onOpenGarage: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('添加我的第一辆车'), findsOneWidget);
      expect(
        tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .any((paint) => paint.painter is VehicleMarkerPainter),
        isFalse,
      );
    });

    testWidgets('最佳圈成绩显示完整赛道图，并按分段着色标注最佳分段', (tester) async {
      tester.view.physicalSize = const Size(500, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MyPage(
              username: '柴西',
              userId: 'DT-1234',
              bio: 'hello',
              stats: const [],
              trips: const [],
              posts: const [],
              favorites: const [],
              achievements: const [],
              bestLap: const MyBestLap(
                trackName: '测试赛道',
                time: '1:23.456',
                meta: '今天 · 汽车',
                outline: [
                  Offset(0, 0),
                  Offset(1, 0),
                  Offset(1, 1),
                  Offset(0, 1),
                ],
                sectorPoints: [Offset(1, 0), Offset(0, 1)],
                sectorBestMs: [25123, 33456, 45000],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('赛道模式'));
      await tester.pump();
      expect(find.byType(BestLapSectorMap), findsOneWidget);
      expect(find.text('S1'), findsOneWidget);
      expect(find.text('0:25.123'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('最佳圈速卡不再使用主题色外框', (tester) async {
      const accent = Color(0xFFE10600);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark().copyWith(
            colorScheme: const ColorScheme.dark(primary: accent),
          ),
          home: const Scaffold(
            body: MyPage(
              username: '柴西',
              userId: '12345678',
              bio: '',
              accentColor: accent,
              stats: [],
              trips: [],
              posts: [],
              favorites: [],
              achievements: [],
              bestLap: MyBestLap(
                trackName: '测试赛道',
                time: '1:23.456',
                meta: '今天 · 汽车',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('赛道模式'));
      await tester.pump();
      final containers = tester.widgetList<Container>(
        find.ancestor(
          of: find.text('1:23.456'),
          matching: find.byType(Container),
        ),
      );
      final hasAccentOutline = containers.any((container) {
        final decoration = container.decoration;
        if (decoration is! BoxDecoration) return false;
        final border = decoration.border;
        return border is Border &&
            border.top.color == accent.withValues(alpha: 0.55);
      });
      expect(hasAccentOutline, isFalse);
    });

    testWidgets('成就区改为居中徽章，不再显示列表行状态文案', (tester) async {
      tester.view.physicalSize = const Size(500, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MyPage(
              username: '柴西',
              userId: 'DT-1234',
              bio: 'hello',
              stats: const [],
              trips: const [],
              posts: const [],
              favorites: const [],
              achievements: const [
                MyAchievement(title: '首圈达成', achieved: true),
              ],
              initialSection: MyPageSection.achievements,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('首圈达成'), findsOneWidget);
      expect(find.text('已达成'), findsNothing);
      expect(find.byIcon(Icons.emoji_events), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
