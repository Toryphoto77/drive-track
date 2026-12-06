import 'package:drive_track/settings_home_page.dart';
import 'package:drive_track/track_settings_page.dart';
import 'package:drive_track/vehicle_profile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('settings home does not list Device Center', (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsHomePage(
          onOpenPermission: () {},
          onOpenTheme: () {},
          onOpenVoice: () {},
          onOpenTrack: () {},
          onOpenLocation: () {},
          onOpenMapImport: () {},
          countdownVibration: false,
          onCountdownVibrationChanged: (_) {},
          videoRecording: false,
          onVideoRecordingChanged: (_) {},
          trimPrivacy: true,
          onTrimPrivacyChanged: (_) {},
        ),
      ),
    );
    await tester.pump();
    expect(find.text('设备中心'), findsNothing);
    expect(find.text('Devices'), findsNothing);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('语言'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('车库行已添加车辆时显示当前车辆信息', (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsHomePage(
          onOpenPermission: () {},
          onOpenTheme: () {},
          onOpenVoice: () {},
          onOpenTrack: () {},
          onOpenLocation: () {},
          onOpenMapImport: () {},
          onOpenVehicle: () {},
          currentVehicle: const VehicleProfile(
            id: 'v1',
            name: '保时捷 911',
            brand: '保时捷',
            model: '911',
          ),
          countdownVibration: false,
          onCountdownVibrationChanged: (_) {},
          videoRecording: false,
          onVideoRecordingChanged: (_) {},
          trimPrivacy: true,
          onTrimPrivacyChanged: (_) {},
        ),
      ),
    );
    await tester.pump();
    expect(find.text('我的车库'), findsOneWidget);
    expect(find.text('保时捷 911 · 汽车'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('赛道设置不再保存未生效的定位频率', () {
    final settings = TrackSettings.fromJson({'sample_rate_hz': 10});
    expect(settings.toJson().containsKey('sample_rate_hz'), isFalse);
  });

  test('增强设置完整持久化并接入 LapTimer 参数', () {
    final settings = TrackSettings.defaults.copyWith(
      minLapSec: 45,
      lapVoiceMode: TrackLapVoiceMode.bestOnly,
      sectorDeltaVoice: false,
      countFirstLap: false,
      countOutLaps: false,
      countInLaps: false,
      deltaReference: TrackDeltaReference.trackBest,
      referenceLapNumber: 3,
      targetLapMs: 90123,
      sessionGoalType: TrackSessionGoalType.laps,
      sessionGoalLaps: 12,
      liveLayout: TrackLiveLayout.dataFirst,
      autoStart: true,
      autoStop: true,
    );
    final restored = TrackSettings.fromJson(settings.toJson());
    expect(restored.minLapSec, 45);
    expect(restored.lapTimerArgs.minLapMs, 45000);
    expect(restored.lapTimerArgs.countFirstLap, isFalse);
    expect(restored.lapTimerArgs.countOutLaps, isFalse);
    expect(restored.lapTimerArgs.countInLaps, isFalse);
    expect(restored.lapVoiceMode, TrackLapVoiceMode.bestOnly);
    expect(restored.deltaReference, TrackDeltaReference.trackBest);
    expect(restored.referenceLapNumber, 3);
    expect(restored.targetLapMs, 90123);
    expect(restored.sessionGoalLaps, 12);
    expect(restored.liveLayout, TrackLiveLayout.dataFirst);
    expect(restored.autoStart, isTrue);
    expect(restored.autoStop, isTrue);
  });

  test('旧最佳圈语音开关迁移到新的语音策略', () {
    expect(
      TrackSettings.fromJson({'best_lap_voice': false}).lapVoiceMode,
      TrackLapVoiceMode.off,
    );
    expect(
      TrackSettings.fromJson({'best_lap_voice': true}).lapVoiceMode,
      TrackLapVoiceMode.everyLap,
    );
  });

  test('目标圈速只接受 mm:ss.mmm', () {
    expect(parseTargetLapMs('01:30.000'), 90000);
    expect(parseTargetLapMs('2:05.678'), 125678);
    expect(parseTargetLapMs('01:60.000'), isNull);
    expect(parseTargetLapMs('90.000'), isNull);
    expect(parseTargetLapMs('01:30'), isNull);
  });

  test('本节目标只在最后一圈或最后一分钟到期', () {
    final laps = TrackSettings.defaults.copyWith(
      sessionGoalType: TrackSessionGoalType.laps,
      sessionGoalLaps: 10,
    );
    expect(
      trackSessionGoalProgress(
        laps,
        completedLaps: 8,
        elapsedMs: 0,
      ).reminderDue,
      isFalse,
    );
    expect(
      trackSessionGoalProgress(
        laps,
        completedLaps: 9,
        elapsedMs: 0,
      ).reminderDue,
      isTrue,
    );
    final duration = TrackSettings.defaults.copyWith(
      sessionGoalType: TrackSessionGoalType.duration,
      sessionGoalMinutes: 20,
    );
    expect(
      trackSessionGoalProgress(
        duration,
        completedLaps: 0,
        elapsedMs: 18 * 60000,
      ).reminderDue,
      isFalse,
    );
    expect(
      trackSessionGoalProgress(
        duration,
        completedLaps: 0,
        elapsedMs: 19 * 60000,
      ).reminderDue,
      isTrue,
    );
  });

  testWidgets('自动开始开关可滚动到达并回传新配置', (tester) async {
    tester.view.physicalSize = const Size(500, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    TrackSettings? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: TrackSettingsPage(
          initial: TrackSettings.defaults,
          onChanged: (s) => changed = s,
        ),
      ),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('起终点围栏自动开始'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('起终点围栏自动开始'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, '起终点围栏自动开始'),
          )
          .value,
      isTrue,
    );
    expect(changed?.autoStart, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('频率控制只保留在设备详情，不显示旧假入口', (tester) async {
    tester.view.physicalSize = const Size(500, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        home: TrackSettingsPage(initial: TrackSettings.defaults),
      ),
    );
    await tester.pump();
    expect(find.text('定位采样率（待固件支持）'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, '10 Hz'), findsNothing);
    // v1.8.5-test36：赛道设置页已移除「外置设备与采样」整段，
    // 不再出现指向设备中心的定位频率说明。
    expect(find.textContaining('请在设备中心'), findsNothing);
  });
}
