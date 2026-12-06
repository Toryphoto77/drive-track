import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drive_track/performance_challenge.dart';
import 'package:drive_track/recorder.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/sensor_fusion.dart';

SpeedSample s(
  int t,
  double kmh, {
  double? hAcc,
  double? sAcc,
  double? pressurePa,
  double? temperatureC,
}) => SpeedSample(
  timeMs: t,
  speedKmh: kmh,
  hAccM: hAcc,
  speedAccMps: sAcc,
  pressurePa: pressurePa,
  temperatureC: temperatureC,
);

void main() {
  test('0-100: starts at first >=3 sample, finishes at first >=100', () {
    final e = PerformanceChallengeEngine(ChallengeType.accel0100);
    e.arm();
    e.feed(s(1000, 0, hAcc: 5));
    e.feed(s(2000, 2, hAcc: 5));
    e.feed(s(3000, 5, hAcc: 5)); // start
    e.feed(s(4000, 50, hAcc: 5));
    e.feed(s(5000, 80, hAcc: 5));
    e.feed(s(6000, 100, hAcc: 5)); // finish
    expect(e.phase, ChallengePhase.finished);
    expect(e.outcome.durationMs, 3000);
    expect(e.outcome.valid, isTrue);
  });

  test('0-100: bad accuracy during run invalidates, no valid outcome', () {
    final e = PerformanceChallengeEngine(ChallengeType.accel0100);
    e.arm();
    e.feed(s(1000, 5, hAcc: 5));
    e.feed(s(2000, 50, hAcc: 35)); // hAcc > 20 during run
    expect(e.phase, ChallengePhase.invalid);
    expect(e.outcome.valid, isFalse);
    expect(e.outcome.durationMs, isNull);
  });

  test('0-100: no accuracy info at all finishes as unverified invalid', () {
    final e = PerformanceChallengeEngine(ChallengeType.accel0100);
    e.arm();
    e.feed(s(1000, 5));
    e.feed(s(2000, 100));
    expect(e.phase, ChallengePhase.invalid);
    expect(e.outcome.valid, isFalse);
  });

  test('0-100: gap over 2s during run invalidates', () {
    final e = PerformanceChallengeEngine(ChallengeType.accel0100);
    e.arm();
    e.feed(s(1000, 5, hAcc: 5));
    e.feed(s(4000, 50, hAcc: 5)); // 3000 ms gap
    expect(e.phase, ChallengePhase.invalid);
  });

  test('100-0: must reach 100 first, starts below 100, finishes at <=2', () {
    final e = PerformanceChallengeEngine(ChallengeType.brake1000);
    e.arm();
    e.feed(s(1000, 80, hAcc: 5)); // not ready yet
    e.feed(s(2000, 60, hAcc: 5)); // still not a run
    expect(e.phase, ChallengePhase.armed);
    e.feed(s(3000, 105, hAcc: 5)); // ready
    e.feed(s(4000, 99, hAcc: 5)); // start
    e.feed(s(5000, 50, hAcc: 5));
    e.feed(s(7000, 2, hAcc: 5)); // finish
    expect(e.phase, ChallengePhase.finished);
    expect(e.outcome.durationMs, 3000);
  });

  test('bestFor picks the shortest valid record per type', () {
    final records = [
      ChallengeRunRecord(
        type: ChallengeType.accel0100,
        durationMs: 8200,
        createdMs: 1,
      ),
      ChallengeRunRecord(
        type: ChallengeType.accel0100,
        durationMs: 7500,
        createdMs: 2,
      ),
      ChallengeRunRecord(
        type: ChallengeType.brake1000,
        durationMs: 3000,
        createdMs: 3,
      ),
    ];
    expect(
      PerformanceChallengeStore.bestFor(
        records,
        ChallengeType.accel0100,
      )!.durationMs,
      7500,
    );
    expect(
      PerformanceChallengeStore.bestFor(
        records,
        ChallengeType.brake1000,
      )!.durationMs,
      3000,
    );
  });

  test('空气密度与密度高度使用标准大气基准，热天不是 0 米', () {
    final standard = airDensityKgM3(pressurePa: 101325, temperatureC: 15);
    expect(standard, closeTo(1.225, 0.001));
    expect(
      densityAltitudeM(pressurePa: 101325, temperatureC: 15),
      closeTo(0, 1),
    );
    expect(
      densityAltitudeM(pressurePa: 101325, temperatureC: 35),
      greaterThan(300),
    );
    expect(
      airDensityKgM3(pressurePa: 101325, temperatureC: 35),
      lessThan(standard),
    );
  });

  test('加速成绩归一化保留标准天气不变，并修正空气密度差异', () {
    const raw = 6000;
    final standard = normalizeAccelerationDurationMs(
      durationMs: raw,
      airDensityKgM3: 1.225,
    );
    final dense = normalizeAccelerationDurationMs(
      durationMs: raw,
      airDensityKgM3: 1.30,
    );
    final thin = normalizeAccelerationDurationMs(
      durationMs: raw,
      airDensityKgM3: 1.10,
    );
    expect(standard, raw);
    expect(dense!, lessThan(raw));
    expect(thin!, greaterThan(raw));
    expect(
      normalizeAccelerationDurationMs(durationMs: raw, airDensityKgM3: 0),
      isNull,
    );
  });

  test('计时期间环境样本形成平均密度和标准天气估算成绩', () {
    final e = PerformanceChallengeEngine(ChallengeType.accel0100);
    e.arm();
    e.feed(s(1000, 5, hAcc: 5, pressurePa: 101325, temperatureC: 15));
    e.feed(s(2000, 50, hAcc: 5, pressurePa: 101325, temperatureC: 15));
    e.feed(s(3000, 100, hAcc: 5, pressurePa: 101325, temperatureC: 15));
    expect(e.outcome.airDensityKgM3, closeTo(1.225, 0.001));
    expect(e.outcome.densityAltitudeM, closeTo(0, 1));
    expect(e.outcome.normalizedDurationMs, e.outcome.durationMs);
  });

  test('成绩 JSON 保留环境数据与归一化结果', () {
    final record = ChallengeRunRecord(
      type: ChallengeType.accel0100,
      durationMs: 6000,
      createdMs: 1,
      airDensityKgM3: 1.1,
      densityAltitudeM: 900,
      normalizedDurationMs: 6300,
    );
    final restored = ChallengeRunRecord.fromJson(record.toJson())!;
    expect(restored.airDensityKgM3, 1.1);
    expect(restored.densityAltitudeM, 900);
    expect(restored.normalizedDurationMs, 6300);
  });

  test('0-100 按首次到达阈值输出真实速度分段', () {
    final e = PerformanceChallengeEngine(ChallengeType.accel0100);
    e.arm();
    e.feed(s(1000, 5, hAcc: 5));
    e.feed(s(2000, 50, hAcc: 5));
    e.feed(s(3000, 80, hAcc: 5));
    e.feed(s(4000, 100, hAcc: 5));

    expect(e.outcome.splits.map((split) => split.label), ['0–50', '50–100']);
    expect(e.outcome.splits.map((split) => split.durationMs), [1000, 2000]);
  });

  test('速度曲线只保留起表后的真实样本并相对起表归零', () {
    final e = PerformanceChallengeEngine(ChallengeType.accel0100);
    e.arm();
    e.feed(s(500, 0, hAcc: 5));
    e.feed(s(1000, 5, hAcc: 5));
    e.feed(s(2000, 50, hAcc: 5));
    e.feed(s(3000, 100, hAcc: 5));

    expect(e.outcome.curve.map((point) => point.elapsedMs), [0, 1000, 2000]);
    expect(e.outcome.curve.map((point) => point.speedKmh), [5, 50, 100]);
  });

  test('成绩 JSON 往返保留分段和速度曲线', () {
    final record = ChallengeRunRecord(
      type: ChallengeType.accel0100,
      durationMs: 3000,
      createdMs: 1,
      splits: const [
        PerformanceSplit(label: '0–50', targetKmh: 50, durationMs: 1000),
        PerformanceSplit(label: '50–100', targetKmh: 100, durationMs: 2000),
      ],
      curve: const [
        PerformanceCurvePoint(elapsedMs: 0, speedKmh: 5),
        PerformanceCurvePoint(elapsedMs: 3000, speedKmh: 100),
      ],
    );

    final restored = ChallengeRunRecord.fromJson(record.toJson())!;
    expect(restored.splits, hasLength(2));
    expect(restored.splits[1].label, '50–100');
    expect(restored.splits[1].durationMs, 2000);
    expect(restored.curve, hasLength(2));
    expect(restored.curve[1].elapsedMs, 3000);
    expect(restored.curve[1].speedKmh, 100);
  });

  test('旧成绩 JSON 缺少分段和曲线时兼容为空', () {
    final restored = ChallengeRunRecord.fromJson({
      'type': 'accel0100',
      'durationMs': 6000,
      'createdMs': 1,
    })!;

    expect(restored.splits, isEmpty);
    expect(restored.curve, isEmpty);
  });

  test('本次与历史成绩差值负数为更快、正数为更慢', () {
    const current = ChallengeRunRecord(
      type: ChallengeType.accel0100,
      durationMs: 8000,
      createdMs: 2,
    );
    const previous = ChallengeRunRecord(
      type: ChallengeType.accel0100,
      durationMs: 8500,
      createdMs: 1,
    );

    expect(current.deltaMsAgainst(previous), -500);
    expect(previous.deltaMsAgainst(current), 500);
  });

  testWidgets('Recorder 样本读取气压温度并显示实时环境', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('challenge_env_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('drivetrack/native'),
          (call) async => call.method == 'getFilesDir' ? tempDir.path : null,
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('drivetrack/native'),
            null,
          );
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上未完成的异步保存可能短暂占用文件，临时目录由系统清理。
      }
    });
    final recorder = _TestRecorder();
    addTearDown(recorder.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: PerformanceChallengePage(
          recorder: recorder,
          environmentReader: () => const BaroSample(
            tsUs: 1,
            temperatureC: 35,
            pressurePa: 101325,
            altitudeM: 100,
          ),
        ),
      ),
    );
    await tester.pump();
    recorder.emit(12);
    await tester.pump();

    expect(find.textContaining('空气密度'), findsOneWidget);
    expect(find.textContaining('密度高度'), findsOneWidget);
  });

  testWidgets('标准天气估算展示并随有效成绩保存', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('challenge_save_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('drivetrack/native'),
          (call) async => call.method == 'getFilesDir' ? tempDir.path : null,
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('drivetrack/native'),
            null,
          );
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上未完成的异步保存可能短暂占用文件，临时目录由系统清理。
      }
    });
    final controller = StreamController<SpeedSample>(sync: true);
    addTearDown(controller.close);
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: PerformanceChallengePage(speedSampleStream: controller.stream),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    await tester.tap(find.text('我已阅读并确认仅在封闭场地测试'));
    await tester.pump();
    await tester.tap(find.text('开始待命：0-100'));
    await tester.pump();

    for (final sample in [
      s(1000, 5, hAcc: 5, pressurePa: 90000, temperatureC: 35),
      s(2000, 50, hAcc: 5, pressurePa: 90000, temperatureC: 35),
      s(3000, 100, hAcc: 5, pressurePa: 90000, temperatureC: 35),
    ]) {
      controller.add(sample);
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('标准天气估算'), findsWidgets);
  });

  testWidgets('本次结果显示分段曲线并与历史最佳对比，旧记录无曲线时明示降级', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('challenge_analysis_');
    const previous = ChallengeRunRecord(
      type: ChallengeType.accel0100,
      durationMs: 3500,
      createdMs: 1,
    );
    File('${tempDir.path}/${PerformanceChallengeStore.fileName}')
        .writeAsStringSync(jsonEncode([previous.toJson()]));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('drivetrack/native'),
          (call) async => call.method == 'getFilesDir' ? tempDir.path : null,
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('drivetrack/native'),
            null,
          );
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上未完成的异步保存可能短暂占用文件，临时目录由系统清理。
      }
    });
    final controller = StreamController<SpeedSample>(sync: true);
    addTearDown(controller.close);
    tester.view.physicalSize = const Size(1000, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: PerformanceChallengePage(speedSampleStream: controller.stream),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    await tester.tap(find.text('我已阅读并确认仅在封闭场地测试'));
    await tester.pump();
    await tester.tap(find.text('开始待命：0-100'));
    await tester.pump();
    controller.add(s(1000, 5, hAcc: 5));
    controller.add(s(2000, 50, hAcc: 5));
    controller.add(s(4000, 100, hAcc: 5));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    expect(find.text('分段成绩'), findsOneWidget);
    expect(find.text('0–50'), findsOneWidget);
    expect(find.text('50–100'), findsOneWidget);
    expect(find.byKey(const Key('performance-speed-chart')), findsOneWidget);
    expect(find.text('本次 vs 历史最佳'), findsOneWidget);
    expect(find.textContaining('快 0.50 秒'), findsOneWidget);
    expect(find.textContaining('历史成绩没有速度曲线'), findsOneWidget);
  });

  testWidgets('历史最佳曲线传入对比图，删除或清空后不留悬空对比', (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('challenge_curves_');
    const previous = ChallengeRunRecord(
      type: ChallengeType.accel0100,
      durationMs: 3500,
      createdMs: 1,
      curve: [
        PerformanceCurvePoint(elapsedMs: 0, speedKmh: 3),
        PerformanceCurvePoint(elapsedMs: 1500, speedKmh: 55),
        PerformanceCurvePoint(elapsedMs: 3500, speedKmh: 100),
      ],
    );
    const older = ChallengeRunRecord(
      type: ChallengeType.accel0100,
      durationMs: 4000,
      createdMs: 2,
      curve: [
        PerformanceCurvePoint(elapsedMs: 0, speedKmh: 3),
        PerformanceCurvePoint(elapsedMs: 2000, speedKmh: 50),
        PerformanceCurvePoint(elapsedMs: 4000, speedKmh: 100),
      ],
    );
    File('${tempDir.path}/${PerformanceChallengeStore.fileName}')
        .writeAsStringSync(jsonEncode([previous.toJson(), older.toJson()]));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('drivetrack/native'),
          (call) async => call.method == 'getFilesDir' ? tempDir.path : null,
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('drivetrack/native'),
            null,
          );
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上未完成的异步保存可能短暂占用文件，临时目录由系统清理。
      }
    });
    final controller = StreamController<SpeedSample>(sync: true);
    addTearDown(controller.close);
    tester.view.physicalSize = const Size(1000, 3400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: PerformanceChallengePage(speedSampleStream: controller.stream),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    await tester.tap(find.text('我已阅读并确认仅在封闭场地测试'));
    await tester.pump();
    await tester.tap(find.text('开始待命：0-100'));
    await tester.pump();
    controller.add(s(1000, 5, hAcc: 5));
    controller.add(s(2000, 50, hAcc: 5));
    controller.add(s(4000, 100, hAcc: 5));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    PerformanceSpeedChart chart() => tester.widget<PerformanceSpeedChart>(
      find.byKey(const Key('performance-speed-chart'), skipOffstage: false),
    );
    List<Map<String, dynamic>> curveJson(List<PerformanceCurvePoint> points) =>
        points.map((point) => point.toJson()).toList();

    expect(chart().comparison, isNotEmpty);
    expect(curveJson(chart().comparison), curveJson(previous.curve));
    expect(find.text('历史最佳'), findsOneWidget);

    // 历史顺序为本次、原历史最佳、较早成绩；删除原历史最佳后应回退到较早成绩。
    final previousRow = find
        .ancestor(
          of: find.text('0-100 加速 · 3.50 秒'),
          matching: find.byType(Row),
        )
        .first;
    final deletePrevious = find.descendant(
      of: previousRow,
      matching: find.text('删除'),
    );
    expect(deletePrevious, findsOneWidget);
    await tester.ensureVisible(deletePrevious);
    await tester.pump();
    await tester.tap(deletePrevious);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    final savedAfterDelete = await tester.runAsync(
      PerformanceChallengeStore.load,
    );
    expect(savedAfterDelete, hasLength(2));
    expect(
      savedAfterDelete!.any((record) => record.durationMs == 3500),
      isFalse,
    );
    await tester.pumpAndSettle();
    expect(find.text('删除', skipOffstage: false), findsNWidgets(2));
    expect(find.text('0-100 加速 · 3.50 秒', skipOffstage: false), findsNothing);
    expect(curveJson(chart().comparison), curveJson(older.curve));

    await tester.ensureVisible(find.text('清空'));
    await tester.pump();
    await tester.tap(find.text('清空'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(chart().comparison, isEmpty);
    expect(find.text('历史最佳'), findsNothing);
  });

  testWidgets('性能页使用统一的项目、实时状态、最佳成绩和历史卡片', (tester) async {
    tester.view.physicalSize = const Size(1000, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        const MaterialApp(home: PerformanceChallengePage()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();

    expect(
      find.byKey(const Key('performance-project-selector')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('performance-live-panel')), findsOneWidget);
    expect(find.byKey(const Key('performance-best-panel')), findsOneWidget);
    expect(find.byKey(const Key('performance-history-panel')), findsOneWidget);
  });
}

class _TestRecorder extends Recorder {
  void emit(double speedKmh) {
    curSpeed = speedKmh / 3.6;
    curHAcc = 5;
    notifyListeners();
  }
}
