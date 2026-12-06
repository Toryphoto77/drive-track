/// TEST82：街道记录页「地图」分页的行车数据 HUD + 高德深色地图配置。
///
/// 覆盖：
/// - StreetDriveHud 读数（车速 / 里程 / 用时 / 精度 / 限速）与语义标签；
/// - 车速颜色由调用方注入，组件不自行判定；
/// - 源码 pin：3D 天空色近黑、showLabels 打开时带 point 特征、
///   地图页调用处确实打开 showLabels，且 HUD 用 IgnorePointer 不吞横划。

import 'dart:io';

import 'package:drive_track/recording_map_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  group('StreetDriveHud 街道地图页行车数据 HUD', () {
    testWidgets('车速 / 里程 / 用时 / 精度 / 限速全部显示', (tester) async {
      await tester.pumpWidget(_wrap(const StreetDriveHud(
        speedKmh: 88.6,
        speedColor: Colors.yellow,
        distanceKm: 12.34,
        elapsedLabel: '01:23:45',
        accuracyLabel: '精度 2.4 m',
        limitLabel: '限速 80',
      )));

      expect(find.text('89'), findsOneWidget); // 四舍五入
      expect(find.text('km/h'), findsOneWidget);
      expect(find.text('12.34 km · 01:23:45'), findsOneWidget);
      expect(find.text('精度 2.4 m · 限速 80'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('语义标签带完整读数', (tester) async {
      await tester.pumpWidget(_wrap(const StreetDriveHud(
        speedKmh: 0,
        speedColor: Colors.white,
        distanceKm: 0,
        elapsedLabel: '00:00:00',
        accuracyLabel: '精度 —',
        limitLabel: '限速 60',
      )));
      expect(
        find.bySemanticsLabel(
          '实时车速 0 公里每小时 · 里程 0.00 公里 · 用时 00:00:00',
        ),
        findsOneWidget,
      );
    });

    testWidgets('速度颜色按注入值着色（组件不自行判档）', (tester) async {
      await tester.pumpWidget(_wrap(const StreetDriveHud(
        speedKmh: 130,
        speedColor: Colors.red,
        distanceKm: 1,
        elapsedLabel: '00:00:10',
        accuracyLabel: '精度 3 m',
        limitLabel: '限速 120',
      )));
      final text = tester.widget<Text>(
        find.text('130'),
      );
      expect(text.style?.color, Colors.red);
    });
  });

  group('源码 pin：深色地图 + 注记 + HUD 接线', () {
    final mapWeb = File('lib/nearby_map_web.dart').readAsStringSync();
    final mainSrc = File('lib/main.dart').readAsStringSync();

    test('3D 天空色默认近黑且作为地图初始化参数注入', () {
      expect(mapWeb, contains("defaultValue: '#0B0B0C'"));
      expect(mapWeb, contains('skyColor: \$skyColor'));
    });

    test('showLabels 打开时 features 带 point（地名/路名/水域名）', () {
      expect(
        mapWeb,
        contains("['bg', 'road', 'building', 'point']"),
      );
      expect(mapWeb, contains('features: \$features'));
      expect(mapWeb, contains('showLabel: \$labels'));
    });

    test('街道记录地图页打开 showLabels，且两处地图分支都叠加 HUD', () {
      // 调用处打开注记（附近赛道页未传，保持默认极简）。
      expect(mainSrc, contains('showLabels: true'));
      // WebView 分支 + fallback 分支各一处 StreetDriveHud。
      expect(
        'StreetDriveHud('.allMatches(mainSrc).length,
        2,
        reason: '两个地图分支都要显示行车 HUD',
      );
      // HUD 必须被 IgnorePointer 包住，不吞横划手势。
      final hudIndices = <int>[];
      for (final m in 'StreetDriveHud('.allMatches(mainSrc)) {
        hudIndices.add(m.start);
      }
      for (final i in hudIndices) {
        final before = mainSrc.substring(
          i > 200 ? i - 200 : 0,
          i,
        );
        expect(before, contains('IgnorePointer'));
      }
    });
  });

  group('源码 pin：蓝色光晕车标 + 高频朝向通道', () {
    final mapWeb = File('lib/nearby_map_web.dart').readAsStringSync();
    final fallbackSrc = File('lib/recording_map_page.dart').readAsStringSync();

    test('WebView 车标 SVG 使用用户指定的光晕渐变与箭头路径', () {
      expect(mapWeb, contains('M24 8 L34 38 L24 32 L14 38 Z'));
      expect(mapWeb, contains('#0a84ff'));
      expect(mapWeb, contains('id="dtCarHalo"'));
      expect(mapWeb, contains('viewBox="0 0 48 48"'));
      // 旋转轴对准光晕中心 (24,26)，不是容器几何中心。
      expect(mapWeb, contains('transform-origin:50% 54.17%'));
    });

    test('朝向走独立 10Hz 通道，非法角度归零且不被轨迹节流', () {
      expect(mapWeb, contains('_kHeadingIntervalMs = 100'));
      expect(mapWeb, contains('void _syncHeading()'));
      // _sync() 每次都尝试推朝向，内部按 100ms 自行限流。
      expect(
        mapWeb.indexOf('_syncHeading();'),
        lessThan(mapWeb.indexOf('String _payload()')),
      );
      expect(mapWeb, contains('function setVehicleHeading(heading, headingUp)'));
      expect(mapWeb, contains("heading = isFinite(heading) ? heading % 360 : 0;"));
      // 角度通道只改 transform / 底图旋转，不重设中心。
      final fnStart = mapWeb.indexOf('function setVehicleHeading(');
      final fnEnd = mapWeb.indexOf('function setVehicle(', fnStart);
      final fn = mapWeb.substring(fnStart, fnEnd);
      expect(fn, isNot(contains('setZoomAndCenter')));
    });

    test('兜底地图车标同步为蓝色光晕箭头，朝向约定不变', () {
      expect(fallbackSrc, contains('Color(0xFF0A84FF)'));
      expect(fallbackSrc, contains('RadialGradient('));
      expect(fallbackSrc, contains('final notch = center - f * 4;'));
      // 朝向计算仍复用同一函数，0°=北 / 顺时针为正。
      expect(fallbackSrc, contains('recordingMapArrowVertices(center, curHeading)'));
    });
  });
}
