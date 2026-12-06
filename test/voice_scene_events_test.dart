// 语音双场景配置 + 街道驾驶事件播报回归测试。
// 全部走 MethodChannel fake，不依赖真机 TTS，不发网络请求。
import 'dart:convert';
import 'dart:io';

import 'package:drive_track/voice_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _spoken = <String>[];
late Directory _filesDir;

void _installMocks() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('drivetrack/native'),
    (call) async {
      switch (call.method) {
        case 'getFilesDir':
          return _filesDir.path;
        case 'audioMuted':
          return {'muted': false, 'ringerMode': 'normal', 'musicVolume': 10};
        case 'ttsSpeak':
          final args = call.arguments as Map;
          _spoken.add(args['text'] as String);
          final uid = args['utteranceId'] as String?;
          if (uid != null) {
            Future.microtask(() {
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                  .handlePlatformMessage(
                'drivetrack/tts',
                const StandardMethodCodec().encodeSuccessEnvelope(
                  {'type': 'done', 'utteranceId': uid},
                ),
                (_) {},
              );
            });
          }
          return {'ok': true};
        default:
          return null;
      }
    },
  );
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('drivetrack/tts'),
    (call) async => null,
  );
}

Future<void> _flushSpeech() =>
    Future<void>.delayed(const Duration(milliseconds: 120));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    _filesDir = Directory.systemTemp.createTempSync('dt_voice_scene_test_');
    _installMocks();
    final svc = VoiceService.instance;
    await svc.cancelAll();
    await svc.setScene(VoiceScene.street);
    await svc.updateSettings(VoiceSettings.defaults);
    await svc.updateSettings(VoiceSettings.defaults, scene: VoiceScene.track);
    _spoken.clear();
  });

  tearDown(() async {
    await VoiceService.instance.cancelAll();
    VoiceService.instance.setTripActive(false);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('drivetrack/native'),
          null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('drivetrack/tts'), null);
    // setTripActive 里的 save 是 fire-and-forget，等它落完再删临时目录。
    await Future<void>.delayed(const Duration(milliseconds: 100));
    try {
      if (_filesDir.existsSync()) _filesDir.deleteSync(recursive: true);
    } catch (_) {
      // 临时目录清理失败不影响测试结论。
    }
  });

  group('VoiceSettings 新字段', () {
    test('默认值、范围钳制与 JSON 往返', () {
      const s = VoiceSettings.defaults;
      expect(s.announceLaneChange, isTrue);
      expect(s.announceHighGCorner, isTrue);
      expect(s.streetEventMinSpeedKmh, 25);
      expect(s.copyWith(streetEventMinSpeedKmh: 200).streetEventMinSpeedKmh, 80);
      expect(s.copyWith(streetEventMinSpeedKmh: 1).streetEventMinSpeedKmh, 10);
      final round = VoiceSettings.fromJson(s.toJson());
      expect(round.announceLaneChange, isTrue);
      expect(round.announceHighGCorner, isTrue);
      expect(round.streetEventMinSpeedKmh, 25);
    });
  });

  group('街道 / 赛道双场景配置', () {
    test('旧版单套配置：街道原样继承，赛道只继承公共声音项', () async {
      await File('${_filesDir.path}/${VoiceService.fileName}').writeAsString(
        jsonEncode({
          'enabled': true,
          'rate': 1.5,
          'pitch': 1.1,
          'volume': 0.7,
          'announceEvents': false,
          'announceSpeeding': false,
          'announceLaps': false,
          'speedLimitKmh': 80,
          'detailLevel': 'detailed',
          'announceIntervalSec': 30,
        }),
      );
      await VoiceService.instance.load();
      final svc = VoiceService.instance;
      expect(svc.streetSettings.rate, closeTo(1.5, 0.001));
      expect(svc.streetSettings.announceSpeeding, isFalse);
      expect(svc.streetSettings.speedLimitKmh, 80);
      expect(svc.trackSettings.rate, closeTo(1.5, 0.001));
      expect(svc.trackSettings.detailLevel, VoiceDetailLevel.detailed);
      // 赛道不继承街道专属开关，恢复默认。
      expect(svc.trackSettings.announceSpeeding, isTrue);
      expect(svc.trackSettings.announceLaps, isTrue);
      expect(svc.trackSettings.speedLimitKmh, 120);
    });

    test('两套配置独立保存并重新加载', () async {
      final svc = VoiceService.instance;
      await svc.setScene(VoiceScene.street);
      await svc.updateSettings(
        VoiceSettings.defaults.copyWith(
          rate: 1.2,
          announceLaneChange: false,
        ),
      );
      await svc.setScene(VoiceScene.track);
      await svc.updateSettings(
        VoiceSettings.defaults.copyWith(rate: 0.8, announceLaps: false),
      );
      await svc.setScene(VoiceScene.street);
      await svc.load();
      expect(svc.scene, VoiceScene.street);
      expect(svc.streetSettings.rate, closeTo(1.2, 0.001));
      expect(svc.streetSettings.announceLaneChange, isFalse);
      expect(svc.trackSettings.rate, closeTo(0.8, 0.001));
      expect(svc.trackSettings.announceLaps, isFalse);
      expect(svc.trackSettings.announceLaneChange, isTrue);
    });

    test('开始记录自动切到对应场景的配置', () async {
      final svc = VoiceService.instance;
      await svc.setScene(VoiceScene.street);
      svc.setTripActive(true, isTrack: true);
      expect(svc.scene, VoiceScene.track);
      svc.setTripActive(true, isTrack: false);
      expect(svc.scene, VoiceScene.street);
    });
  });

  group('街道驾驶事件播报', () {
    Future<VoiceService> prepare({VoiceSettings? settings}) async {
      final svc = VoiceService.instance;
      await svc.setScene(VoiceScene.street);
      await svc.updateSettings(
        settings ??
            VoiceSettings.defaults.copyWith(
              streetEventMinSpeedKmh: 10,
              announceIntervalSec: 5,
            ),
      );
      svc.setTripActive(true);
      return svc;
    }

    test('急加速 / 急刹 / 高G过弯播报实测数值', () async {
      final svc = await prepare();
      await svc.noteStreetDynamics(
        latG: 0.05,
        longG: 0.62,
        speedKmh: 66,
        harshAccelG: 0.35,
        harshBrakeG: -0.4,
        harshCornerG: 0.5,
      );
      await svc.noteStreetDynamics(
        latG: 0.05,
        longG: -0.71,
        speedKmh: 66,
        harshAccelG: 0.35,
        harshBrakeG: -0.4,
        harshCornerG: 0.5,
      );
      await svc.noteStreetDynamics(
        latG: 0.64,
        longG: 0.05,
        speedKmh: 72,
        harshAccelG: 0.35,
        harshBrakeG: -0.4,
        harshCornerG: 0.5,
      );
      await _flushSpeech();
      expect(
        _spoken.any((t) => t.contains('急加速') && t.contains('0.62g')),
        isTrue,
        reason: '实际播报：$_spoken',
      );
      expect(
        _spoken.any((t) => t.contains('急刹车') && t.contains('0.71g')),
        isTrue,
        reason: '实际播报：$_spoken',
      );
      expect(
        _spoken.any((t) => t.contains('高G过弯') && t.contains('0.64g')),
        isTrue,
        reason: '实际播报：$_spoken',
      );
    });

    test('急变线：横向 G 短时间内反向才播报', () async {
      final svc = await prepare();
      await svc.noteStreetDynamics(
        latG: 0.24,
        longG: 0.05,
        speedKmh: 60,
        harshAccelG: 0.35,
        harshBrakeG: -0.4,
        harshCornerG: 0.5,
      );
      await svc.noteStreetDynamics(
        latG: -0.27,
        longG: 0.05,
        speedKmh: 60,
        harshAccelG: 0.35,
        harshBrakeG: -0.4,
        harshCornerG: 0.5,
      );
      await _flushSpeech();
      expect(
        _spoken.any((t) => t.contains('急变线') && t.contains('0.27g')),
        isTrue,
        reason: '实际播报：$_spoken',
      );
    });

    test('持续同向横向 G 不会误判为急变线', () async {
      final svc = await prepare();
      for (var i = 0; i < 4; i++) {
        await svc.noteStreetDynamics(
          latG: 0.2 + i * 0.01,
          longG: 0.05,
          speedKmh: 60,
          harshAccelG: 0.35,
          harshBrakeG: -0.4,
          harshCornerG: 0.5,
        );
      }
      await _flushSpeech();
      expect(_spoken.any((t) => t.contains('急变线')), isFalse);
    });

    test('低于最低车速时所有驾驶事件都不播', () async {
      final svc = await prepare(
        settings: VoiceSettings.defaults.copyWith(streetEventMinSpeedKmh: 25),
      );
      await svc.noteStreetDynamics(
        latG: 0.9,
        longG: 0.9,
        speedKmh: 15,
        harshAccelG: 0.35,
        harshBrakeG: -0.4,
        harshCornerG: 0.5,
      );
      await _flushSpeech();
      expect(_spoken, isEmpty);
    });

    test('单项开关关闭后对应事件不播', () async {
      final svc = await prepare(
        settings: VoiceSettings.defaults.copyWith(
          streetEventMinSpeedKmh: 10,
          announceLaneChange: false,
          announceHighGCorner: false,
        ),
      );
      await svc.noteStreetDynamics(
        latG: 0.64,
        longG: 0.05,
        speedKmh: 60,
        harshAccelG: 0.35,
        harshBrakeG: -0.4,
        harshCornerG: 0.5,
      );
      await svc.noteStreetDynamics(
        latG: 0.24,
        longG: 0.05,
        speedKmh: 60,
        harshAccelG: 0.35,
        harshBrakeG: -0.4,
        harshCornerG: 0.5,
      );
      await svc.noteStreetDynamics(
        latG: -0.27,
        longG: 0.05,
        speedKmh: 60,
        harshAccelG: 0.35,
        harshBrakeG: -0.4,
        harshCornerG: 0.5,
      );
      await _flushSpeech();
      expect(_spoken.any((t) => t.contains('高G过弯')), isFalse);
      expect(_spoken.any((t) => t.contains('急变线')), isFalse);
    });

    test('赛道模式不跑街道事件播报', () async {
      final svc = await prepare();
      svc.setTripActive(true, isTrack: true);
      await svc.noteStreetDynamics(
        latG: 0.64,
        longG: 0.9,
        speedKmh: 80,
        harshAccelG: 0.35,
        harshBrakeG: -0.4,
        harshCornerG: 0.5,
      );
      await _flushSpeech();
      expect(_spoken, isEmpty);
    });
  });

  group('低电量提醒', () {
    test('新字段默认值、范围钳制与 JSON 往返', () {
      const s = VoiceSettings.defaults;
      expect(s.announceLowBattery, isTrue);
      expect(s.lowBatteryPercent, 20);
      expect(s.copyWith(lowBatteryPercent: 1).lowBatteryPercent, 5);
      expect(s.copyWith(lowBatteryPercent: 99).lowBatteryPercent, 50);
      final round = VoiceSettings.fromJson(s.toJson());
      expect(round.announceLowBattery, isTrue);
      expect(round.lowBatteryPercent, 20);
    });

    test('手机与设备各算一路，文案带百分比', () async {
      final svc = VoiceService.instance;
      svc.setTripActive(true);
      await svc.noteBatteryLevel(18);
      await svc.noteBatteryLevel(15, isHardware: true);
      await _flushSpeech();
      expect(
        _spoken.any((t) => t.contains('手机电量 18%')),
        isTrue,
        reason: '实际播报：$_spoken',
      );
      expect(
        _spoken.any((t) => t.contains('设备电量 15%')),
        isTrue,
        reason: '实际播报：$_spoken',
      );
    });

    test('同一路持续低电量不重复补报', () async {
      final svc = VoiceService.instance;
      svc.setTripActive(true);
      await svc.noteBatteryLevel(18);
      await svc.noteBatteryLevel(17);
      await _flushSpeech();
      expect(
        _spoken.where((t) => t.contains('手机电量')).length,
        1,
        reason: '实际播报：$_spoken',
      );
    });

    test('回升到阈值 +5 或充电后复位可再播', () async {
      final svc = VoiceService.instance;
      svc.setTripActive(true);
      await svc.noteBatteryLevel(18);
      await svc.noteBatteryLevel(26);
      await svc.noteBatteryLevel(30, charging: true);
      await svc.noteBatteryLevel(19);
      await _flushSpeech();
      expect(
        _spoken.where((t) => t.contains('手机电量')).length,
        2,
        reason: '实际播报：$_spoken',
      );
    });

    test('关闭开关后不播', () async {
      final svc = VoiceService.instance;
      await svc.updateSettings(
        VoiceSettings.defaults.copyWith(announceLowBattery: false),
      );
      svc.setTripActive(true);
      await svc.noteBatteryLevel(18);
      await _flushSpeech();
      expect(_spoken, isEmpty);
    });

    test('关键档与夜间静默照播', () async {
      final svc = VoiceService.instance;
      await svc.updateSettings(
        VoiceSettings.defaults.copyWith(
          detailLevel: VoiceDetailLevel.key,
          nightSilence: true,
          nightStartHour: 0,
          nightEndHour: 23,
        ),
      );
      svc.setTripActive(true);
      await svc.noteBatteryLevel(18);
      await _flushSpeech();
      expect(_spoken.any((t) => t.contains('手机电量 18%')), isTrue);
    });

    test('阈值与开关改动同步到两个场景', () async {
      final svc = VoiceService.instance;
      await svc.setScene(VoiceScene.street);
      await svc.updateSettings(
        VoiceSettings.defaults.copyWith(lowBatteryPercent: 15),
      );
      expect(svc.trackSettings.lowBatteryPercent, 15);
      await svc.setScene(VoiceScene.track);
      await svc.updateSettings(
        svc.trackSettings.copyWith(announceLowBattery: false),
      );
      expect(svc.streetSettings.announceLowBattery, isFalse);
    });
  });
}
