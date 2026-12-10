import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:drive_track/blediy_gps.dart';
import 'package:drive_track/kart_prep_page.dart';
import 'package:drive_track/track_creation.dart';
import 'package:drive_track/track_creation_page.dart';

void main() {
  group('卡丁车自动采集建赛', () {
    testWidgets('准备页在提供回调时显示自动采集入口并可点击', (tester) async {
      var auto = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: KartPrepPage(
            selectedTrackName: '测试卡丁场',
            onPickTrack: () {},
            onConnectDevice: () {},
            onCreateMeasuredTrack: () {},
            onCreateSatelliteTrack: () {},
            onCreateAutoTrack: () => auto++,
          ),
        ),
      );
      expect(find.textContaining('自动采集建赛（免操作）'), findsOneWidget);
      await tester.tap(find.textContaining('自动采集建赛（免操作）'));
      expect(auto, 1);
    });

    testWidgets('未注入自动回调时不显示自动入口（兼容旧调用）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: KartPrepPage(
            selectedTrackName: '',
            onPickTrack: () {},
            onConnectDevice: () {},
            onCreateMeasuredTrack: () {},
            onCreateSatelliteTrack: () {},
          ),
        ),
      );
      expect(find.textContaining('自动采集建赛（免操作）'), findsNothing);
    });

    testWidgets('自动模式进入后显示布防待命页，3D 就绪后提示可离开手机', (tester) async {
      final controller = StreamController<ExternalGpsFix>.broadcast();
      addTearDown(controller.close);
      await tester.pumpWidget(
        MaterialApp(
          home: CustomTrackCreatePage(
            initialMethod: CustomTrackMethod.measured,
            fixStream: controller.stream,
            autoMode: true,
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('已布防'), findsNothing);
      expect(find.text('开始 3D 定位实测'), findsNothing);

      // 3D 定位就绪 → 布防完成，提示可穿戴装备离开手机。
      controller.add(
        const ExternalGpsFix(lat: 31.2304, lon: 121.4737, fixMode: 3),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('已布防'), findsOneWidget);
      // 低速原地不触发开始：仍停留布防页。
      controller.add(
        const ExternalGpsFix(
          lat: 31.2304,
          lon: 121.4737,
          fixMode: 3,
          speedMps: 0.5,
        ),
      );
      await tester.pump();
      expect(find.textContaining('已布防'), findsOneWidget);
    });

    test('自动模式常量：起步 3m/s 持续 3 秒、停车 0.8m/s 持续 8 秒', () {
      // 常量以源码形式固定，防止后续误改成易误触的低阈值。
      final source = 'lib/track_creation_page.dart';
      final text = File(source).readAsStringSync();
      expect(text, contains('_kStartSpeedMps = 3.0'));
      expect(text, contains('Duration(seconds: 3)'));
      expect(text, contains('_kStopSpeedMps = 0.8'));
      expect(text, contains('Duration(seconds: 8)'));
    });
  });
}
