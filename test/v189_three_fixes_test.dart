/// v1.8.9 三项修复的回归测试：
/// 1) 冷启动震动：成就检测移出 build 阶段，基线在 _init 静默建立；
/// 2) 同步视频记录接通运动相机：GoPro 快门命令字节 + GoProRecorder
///    连接状态机（bind/unbind/isConnected）；
/// 3) 动态页自己发布的动态可编辑：Store.updateTripTitle 只 patch 标题，
///    不重写轨迹 sidecar，索引同步更新。
import 'dart:io';

import 'package:drive_track/gopro_protocol.dart';
import 'package:drive_track/gopro_recorder.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('需求1 冷启动震动：成就检测不在 build 阶段', () {
    // main.dart 的 State 方法无法直接单测，用源码断言守住关键结构：
    // build 阶段不再调用 _detectNewAchievements，且 _init 调用基线建立。
    test('_buildMyPage 不再在 build 内调用 _detectNewAchievements', () {
      final src = File('lib/main.dart').readAsStringSync();
      final buildStart = src.indexOf('Widget _buildMyPage()');
      assert(buildStart >= 0, '找不到 _buildMyPage');
      final myPageReturn = src.indexOf('return MyPage(', buildStart);
      final buildBody = src.substring(buildStart, myPageReturn);
      expect(
        buildBody.contains('_detectNewAchievements'),
        isFalse,
        reason: 'build 阶段调用成就检测会导致冷启动重复震动',
      );
    });

    test('_init 建立成就基线且etect有基线守卫', () {
      final src = File('lib/main.dart').readAsStringSync();
      expect(src.contains('_primeAchievementBaseline(_achievements())'), isTrue);
      // _detectNewAchievements 首行必须有基线守卫。
      final doStart = src.indexOf('void _detectNewAchievements(');
      final doBody = src.substring(doStart, doStart + 400);
      expect(doBody.contains('_achievementBaselineReady'), isTrue);
    });
  });

  group('需求2 运动相机快门控制', () {
    test('GoPro 快门命令字节符合 Open GoPro 文档', () {
      expect(buildGoProStartRecording(), equals([0x03, 0x01, 0x01, 0x01]));
      expect(buildGoProStopRecording(), equals([0x03, 0x01, 0x01, 0x00]));
    });

    test('GoProRecorder 连接状态机：bind/isConnected/unbind', () async {
      final rec = GoProRecorder.instance;
      rec.unbind();
      expect(rec.isConnected, isFalse);

      rec.bind('AA:BB:CC:DD:EE:01');
      expect(rec.isConnected, isTrue);
      expect(rec.address, 'AA:BB:CC:DD:EE:01');

      // 空地址不应登记为已连接。
      rec.bind('');
      expect(rec.address, 'AA:BB:CC:DD:EE:01');

      rec.unbind();
      expect(rec.isConnected, isFalse);
      expect(rec.address, isNull);
      expect(rec.recording.value, isFalse);
    });

    test('未连接时下发快门返回失败而非抛错', () async {
      final rec = GoProRecorder.instance;
      rec.unbind();
      final r = await rec.startRecording();
      expect(r.ok, isFalse);
      expect(r.error, contains('未连接'));
    });
  });

  group('需求3 动态页编辑标题', () {
    late Directory tmp;
    late Store store;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('dt_feed_title_');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('drivetrack/native'),
        (c) async {
          if (c.method == 'getFilesDir' || c.method == 'getCacheDir') {
            return tmp.path;
          }
          return null;
        },
      );
      store = Store();
      await store.init();
    });

    tearDown(() async {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('updateTripTitle 更新主 JSON 与索引，trackName 生效', () async {
      final trip = await store.saveTrip(
        TripMode.car,
        1_000_000,
        1_060_000,
        const [],
        trackName: '旧标题',
      );
      final updated = await store.updateTripTitle(trip.id, '  新标题  ');
      expect(updated, isNotNull);
      expect(updated!.trackName, '新标题');

      final metas = await store.loadIndex();
      final meta = metas.firstWhere((m) => m.id == trip.id);
      expect(meta.trackName, '新标题');

      final reload = await store.loadTrip(trip.id);
      expect(reload!.trackName, '新标题');
    });

    test('updateTripTitle 空标题不落盘', () async {
      final trip = await store.saveTrip(
        TripMode.car,
        1_000_000,
        1_060_000,
        const [],
        trackName: '原标题',
      );
      final updated = await store.updateTripTitle(trip.id, '   ');
      expect(updated, isNull);
      final reload = await store.loadTrip(trip.id);
      expect(reload!.trackName, '原标题');
    });
  });
}
