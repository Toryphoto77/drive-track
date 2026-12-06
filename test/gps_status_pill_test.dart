/// 首页三个设备状态药丸：GPS模块 / OBD / 运动相机。
/// 无大卡、无重复开始按钮；状态只用图标颜色表达，状态项不可点。
import 'package:drive_track/camera_connect_page.dart';
import 'package:drive_track/cloud_service.dart';
import 'package:drive_track/device_center.dart';
import 'package:drive_track/gps_source.dart';
import 'package:drive_track/home_status_card.dart';
import 'package:drive_track/main.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/obd_service.dart';
import 'package:drive_track/store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TripMeta _trackMeta(
  String id,
  int startMs, {
  bool demo = false,
  bool track = true,
}) => TripMeta(
  id,
  TripMode.car,
  startMs,
  startMs + 600000,
  12000,
  0,
  demo,
  isTrackMode: track,
  trackName: '测试赛道',
);

void main() {
  debugAllowUnsignedMainUi = true;

  Future<void> pumpHome(WidgetTester tester) async {
    await tester.pumpWidget(const DriveTrackApp());
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Color iconColor(WidgetTester tester, String label) {
    final row = find.ancestor(of: find.text(label), matching: find.byType(Row));
    final icon = tester.widget<Icon>(
      find.descendant(of: row.first, matching: find.byType(Icon)),
    );
    return icon.color!;
  }

  test('上次记录只选择开始时间最新的真实赛道行程', () {
    final latest = latestTrackTrip([
      _trackMeta('old', 1000),
      _trackMeta('street', 5000, track: false),
      _trackMeta('demo', 6000, demo: true),
      _trackMeta('latest', 3000),
    ]);
    expect(latest?.id, 'latest');
    expect(latestTrackTrip([_trackMeta('street', 5000, track: false)]), isNull);
  });

  testWidgets('上次记录回顾展示真实成绩并可打开，空态不编造成绩', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          // 紧凑卡只保留赛道名与最快圈速，不再传日期/距离/时长。
          body: HomeLastTrackReview(
            trackName: '上海国际赛车场',
            bestLapText: '2:18.345',
            onTap: () => opened++,
          ),
        ),
      ),
    );
    expect(find.text('最快'), findsOneWidget);
    expect(find.text('上海国际赛车场'), findsOneWidget);
    expect(find.textContaining('2:18.345'), findsOneWidget);
    // 日期 / 距离 / 时长已不在回顾卡上。
    expect(find.textContaining('km'), findsNothing);
    await tester.tap(find.text('上海国际赛车场'));
    expect(opened, 1);

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: HomeLastTrackReview())),
    );
    expect(find.text('暂无赛道记录'), findsOneWidget);
    expect(find.textContaining('0:00'), findsNothing);
  });

  group('首页三个设备药丸', () {
    testWidgets('文字统一 12px，窄屏排版不溢出', (tester) async {
      tester.view.physicalSize = const Size(320, 240);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HomeStatusPills(
              items: [
                HomeStatusItem(
                  icon: Icons.satellite_alt,
                  label: 'GPS模块',
                  tone: HomeStatusTone.off,
                ),
                HomeStatusItem(
                  icon: Icons.speed,
                  label: 'OBD',
                  tone: HomeStatusTone.off,
                ),
                HomeStatusItem(
                  icon: Icons.videocam,
                  label: '运动相机',
                  tone: HomeStatusTone.off,
                ),
              ],
            ),
          ),
        ),
      );
      for (final label in ['GPS模块', 'OBD', '运动相机']) {
        expect(tester.widget<Text>(find.text(label)).style?.fontSize, 12);
      }
      expect(tester.takeException(), isNull);
    });

    setUp(() {
      externalGpsStatus.value = ExternalGpsStatus.disconnected;
      cameraLinkStatus.value = DeviceLinkStatus.disconnected;
      obdStatus.value = ObdStatus.disconnected;
    });

    tearDown(() {
      externalGpsStatus.value = ExternalGpsStatus.disconnected;
      cameraLinkStatus.value = DeviceLinkStatus.disconnected;
      obdStatus.value = ObdStatus.disconnected;
    });

    testWidgets('只保留 GPS模块 / OBD / 运动相机，不含重复开始按钮', (tester) async {
      await pumpHome(tester);
      expect(find.text('GPS模块'), findsOneWidget);
      expect(find.text('OBD'), findsOneWidget);
      expect(find.text('运动相机'), findsOneWidget);
      expect(find.text('手机 GPS'), findsNothing);
      expect(find.text('外接 GPS'), findsNothing);
      expect(find.text('存储'), findsNothing);
      final pills = find.byType(HomeStatusPills);
      expect(pills, findsOneWidget);
      expect(
        find.descendant(of: pills, matching: find.text('开始记录')),
        findsNothing,
      );
      expect(
        find.descendant(of: pills, matching: find.textContaining('上次')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('状态项不可点：点按不进设备中心', (tester) async {
      await pumpHome(tester);
      await tester.tap(find.text('GPS模块'), warnIfMissed: false);
      await tester.pump();
      expect(find.text('外接设备中心'), findsNothing);
      await tester.tap(find.text('运动相机'), warnIfMissed: false);
      await tester.pump();
      expect(find.text('外接设备中心'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('GPS 模块已连接为绿，断联为黄，未连接为灰', (tester) async {
      await pumpHome(tester);
      expect(iconColor(tester, 'GPS模块'), Colors.white38);
      updateExternalGpsStatus(
        ExternalGpsStatus(
          connected: true,
          deviceName: 'DEXIAN D1',
          channel: 'ble',
          lastFixAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await tester.pump();
      expect(find.text('DEXIAN D1'), findsNothing);
      expect(iconColor(tester, 'GPS模块'), Colors.green);
      updateExternalGpsStatus(
        ExternalGpsStatus(
          connected: true,
          deviceName: 'DEXIAN D1',
          channel: 'ble',
          lastFixAtMs: 0,
        ),
      );
      await tester.pump();
      expect(iconColor(tester, 'GPS模块'), Colors.amber);
      updateExternalGpsStatus(ExternalGpsStatus.disconnected);
      await tester.pump();
      expect(iconColor(tester, 'GPS模块'), Colors.white38);
    });

    testWidgets('相机连接中为黄，已连接为绿，未连接为灰', (tester) async {
      await pumpHome(tester);
      expect(iconColor(tester, '运动相机'), Colors.white38);
      updateCameraLinkStatus(DeviceLinkStatus.connecting);
      await tester.pump();
      expect(iconColor(tester, '运动相机'), Colors.amber);
      updateCameraLinkStatus(DeviceLinkStatus.connected);
      await tester.pump();
      expect(iconColor(tester, '运动相机'), Colors.green);
      updateCameraLinkStatus(DeviceLinkStatus.unavailable);
      await tester.pump();
      expect(iconColor(tester, '运动相机'), Colors.amber);
    });

    testWidgets('OBD 已连接为绿，连接中或失败为黄，未连接为灰', (tester) async {
      await pumpHome(tester);
      expect(iconColor(tester, 'OBD'), Colors.white38);
      obdStatus.value = const ObdStatus(connecting: true);
      await tester.pump();
      expect(iconColor(tester, 'OBD'), Colors.amber);
      obdStatus.value = const ObdStatus(connected: true, deviceName: 'OBD-II');
      await tester.pump();
      expect(iconColor(tester, 'OBD'), Colors.green);
      obdStatus.value = const ObdStatus(error: '连接失败');
      await tester.pump();
      expect(iconColor(tester, 'OBD'), Colors.amber);
      obdStatus.value = ObdStatus.disconnected;
      await tester.pump();
      expect(iconColor(tester, 'OBD'), Colors.white38);
    });
  });
}
