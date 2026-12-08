/// 动态页云端公开流测试（v1.8.7）：
/// - 云端公开行程渲染成卡片（昵称 / "云端" 标记）；
/// - 本机已上传的行程按 id 去重，不重复展示；
/// - 点云端卡走 onCloudPostTap 回调；
/// - 赛道/街道标签按类别过滤云端动态；
/// - 顶部板块左右滑动切换。
import 'dart:io';

import 'package:drive_track/feed_page.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final tempDir = await Directory.systemTemp.createTemp('dt_feed_cloud_');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('drivetrack/native'),
    (call) async {
      if (call.method == 'getFilesDir' || call.method == 'getCacheDir') {
        return tempDir.path;
      }
      return null;
    },
  );
  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('drivetrack/native'), null);
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  FeedCloudPost post(String id,
          {String author = '测试车友', bool track = false, int startMs = 1700000000000}) =>
      FeedCloudPost(
        id: id,
        ownerId: 'owner-$id',
        authorName: author,
        mode: TripMode.moto,
        startMs: startMs,
        distanceM: 3200,
        score: 88.5,
        durationS: 240,
        maxSpeedKmh: 120,
        isTrackMode: track,
        trackName: track ? '测试赛道' : '',
        startPlace: '测试地点',
      );

  testWidgets('云端公开行程渲染昵称与云端标记，点击走回调', (tester) async {
    String? tapped;
    await tester.pumpWidget(wrap(FeedPage(
      cloudPosts: [post('c1', author: '张三')],
      onCloudPostTap: (id) => tapped = id,
    )));
    await tester.pump();
    expect(find.text('张三  测试地点'), findsOneWidget);
    expect(find.text('云端'), findsOneWidget);
    await tester.tap(find.text('云端'));
    await tester.pump();
    expect(tapped, 'c1');
  });

  testWidgets('本机已公开的行程按 id 去重，云端相同 id 不再显示', (tester) async {
    final local = TripMeta(
      'same-id',
      TripMode.car,
      1700000001000,
      1700000002000,
      1500,
      70,
      false,
      isPublic: true,
    );
    await tester.pumpWidget(wrap(FeedPage(
      trips: [local],
      cloudPosts: [post('same-id', author: '云端用户')],
    )));
    await tester.pump();
    // 本机卡存在（公开范围标题），云端卡被去重（不出现"云端"标记）。
    expect(find.text('云端'), findsNothing);
    expect(find.text('云端用户  测试地点'), findsNothing);
  });

  testWidgets('赛道标签只显示赛道类别云端动态', (tester) async {
    await tester.pumpWidget(wrap(FeedPage(
      cloudPosts: [
        post('street', author: '街道用户', track: false),
        post('track', author: '赛道用户', track: true),
      ],
    )));
    await tester.pump();
    // 切到"赛道"标签（第 2 个）。
    await tester.tap(find.text('赛道'));
    await tester.pumpAndSettle();
    expect(find.text('赛道用户  测试地点'), findsOneWidget);
    expect(find.text('街道用户  测试地点'), findsNothing);
  });

  testWidgets('街道标签只显示街道类别动态', (tester) async {
    await tester.pumpWidget(wrap(FeedPage(
      cloudPosts: [
        post('street', author: '街道用户', track: false),
        post('track', author: '赛道用户', track: true),
      ],
    )));
    await tester.pump();
    await tester.tap(find.text('街道'));
    await tester.pumpAndSettle();
    expect(find.text('街道用户  测试地点'), findsOneWidget);
    expect(find.text('赛道用户  测试地点'), findsNothing);
  });

  testWidgets('顶部板块支持左右滑动切换', (tester) async {
    await tester.pumpWidget(wrap(FeedPage(
      cloudPosts: [
        post('street', author: '街道用户', track: false),
        post('track', author: '赛道用户', track: true),
      ],
    )));
    await tester.pump();
    // 推荐 → 赛道（左滑），街道动态应被过滤掉。
    await tester.fling(
      find.text('推荐'),
      const Offset(-300, 0),
      800,
    );
    await tester.pumpAndSettle();
    expect(find.text('赛道用户  测试地点'), findsOneWidget);
    expect(find.text('街道用户  测试地点'), findsNothing);
    // 赛道 → 推荐（右滑），两条都回来。
    await tester.fling(
      find.text('赛道'),
      const Offset(300, 0),
      800,
    );
    await tester.pumpAndSettle();
    expect(find.text('赛道用户  测试地点'), findsOneWidget);
    expect(find.text('街道用户  测试地点'), findsOneWidget);
  });

  testWidgets('无本机无云端时显示空态', (tester) async {
    await tester.pumpWidget(wrap(const FeedPage()));
    await tester.pump();
    expect(find.text('还没有公开的动态'), findsOneWidget);
  });
}
