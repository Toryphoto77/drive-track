import 'dart:io';

import 'package:drive_track/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final projectRoot = Directory.current.path;
  final activity = File(
    '$projectRoot/android/app/src/main/kotlin/com/chixi/drive_track/MainActivity.kt',
  ).readAsStringSync();
  final manifest = File(
    '$projectRoot/android/app/src/main/AndroidManifest.xml',
  ).readAsStringSync();

  test('相机真正可用、断开和释放时都同步真实录像状态到前台服务', () {
    expect(
      activity,
      contains('TrackService.updateVideoRecordingState(this, active)'),
    );
    expect(
      activity,
      contains(
        'nativeChannel?.invokeMethod("videoRecordingState", mapOf("active" to active))',
      ),
    );
    final disconnected = RegExp(
      r'override fun onDisconnected[\s\S]*?override fun onError',
    ).firstMatch(activity)?.group(0);
    expect(disconnected, isNotNull);
    expect(disconnected, contains('videoRecording = false'));
    expect(
      disconnected,
      contains('updateVideoRecordingState(false)'),
    );
  });

  test('前台服务声明并在录像时启用 camera 类型', () {
    expect(
      manifest,
      contains('android.permission.FOREGROUND_SERVICE_CAMERA'),
    );
    expect(
      manifest,
      contains('android:foregroundServiceType="location|camera"'),
    );
    expect(activity, contains('ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA'));
  });

  test('相机会话配置后实际启动 MediaRecorder，再回报 REC', () {
    expect(activity, contains('rec.start()'));
    expect(activity, contains('createVideoSession(onStarted ='));
    final opened = RegExp(
      r'override fun onOpened[\s\S]*?override fun onDisconnected',
    ).firstMatch(activity)?.group(0);
    expect(opened, isNotNull);
    expect(opened, isNot(contains('updateVideoRecordingState(true)\n                    createVideoSession()')));
  });

  test('相机会话配置失败会清除真实录像状态', () {
    final failures = RegExp(
      r'override fun onConfigureFailed[\s\S]*?\n\s*}',
    ).allMatches(activity).map((m) => m.group(0)!).join('\n');
    expect(failures, contains('videoRecording = false'));
    expect(failures, contains('updateVideoRecordingState(false)'));
  });

  test('原生录像状态变化会回传到 Dart 广播流', () async {
    final events = <bool>[];
    final subscription = Native.videoRecordingState.listen(events.add);
    addTearDown(subscription.cancel);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const codec = StandardMethodCodec();
    Future<void> emit(bool active) => messenger.handlePlatformMessage(
      'drivetrack/native',
      codec.encodeMethodCall(
        MethodCall('videoRecordingState', {'active': active}),
      ),
      (_) {},
    );
    await emit(true);
    await emit(false);
    await Future<void>.delayed(Duration.zero);
    expect(events, [true, false]);
  });

  test('后台通知只在真实录像时显示 REC 和计时', () {
    expect(activity, contains('● REC · 驰迹视频记录中'));
    expect(activity, contains('setUsesChronometer(videoRecordingActive)'));
    expect(activity, contains('fun updateVideoRecordingState('));
    expect(activity, contains('fun refreshNotification()'));
  });
}
