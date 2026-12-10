/// 走线对比配色与赛道分析页边界测试。
///
/// 覆盖：
/// - compareLineColor 圈号→固定色：同圈稳定、不同圈色相分散、绝不与金色撞色；
/// - 赛道分析页：走线分析（理想圈/叠加圈/诊断）已移到进阶页，赛道图恢复原样，
///   不再有叠加菜单 / 诊断开关 / 点按全屏入口，但页内缩放手势保留；
/// - AnalysisViewTransform 手势缩放/平移/复位（卫星与示意图共用状态机）。
///
/// 全屏走线视图与弯号/分段标注见 fullscreen_line_view_test.dart。
/// 不测计时、Delta、诊断判语（其余测试覆盖）。

import 'package:drive_track/models.dart';
import 'package:drive_track/track_analysis_geo.dart';
import 'package:drive_track/track_analysis_page.dart';
import 'package:drive_track/track_timing.dart' show Lap;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _kIdealColor = Color(0xFFFFD54F);

TrackPoint _pt(int t, double lat, double lon, double speedMs) {
  return TrackPoint(
    timeMs: t,
    lat: lat,
    lon: lon,
    alt: 10,
    speed: speedMs,
    bearing: 0,
    hAcc: 5,
    vAcc: 5,
    speedAcc: 0,
    provider: 'gps',
    longG: 0.1,
    latG: 0.2,
    vertG: 0,
    pitch: 0,
    roll: 0,
    heading: 0,
    pressureHpa: 1013,
    calibrated: true,
  );
}

Trip _twoLapTrip() {
  final pts = <TrackPoint>[];
  for (var i = 0; i <= 26; i++) {
    pts.add(
      _pt(
        i * 5000,
        31.3380 + 0.0002 * i,
        121.2180 + 0.0004 * i,
        15 + (i % 5) * 3,
      ),
    );
  }
  return Trip(
    id: 'tOverlay',
    mode: TripMode.car,
    startMs: 0,
    endMs: 130000,
    points: pts,
    events: const [],
    score: 0,
    subScores: const {},
    scoreReasons: const [],
    trackId: 'shanghai',
    trackName: '上海',
    isTrackMode: true,
  );
}

Lap _lap(int number, int start, int end, int duration) => Lap(
  number: number,
  startMs: start,
  endMs: end,
  durationMs: duration,
  pausedMs: 0,
  dwellNotCounted: false,
  sectorsMs: [duration ~/ 3, duration ~/ 3, duration - 2 * (duration ~/ 3)],
);

Future<void> _pumpAnalysis(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      home: TrackAnalysisPage(
        trip: _twoLapTrip(),
        laps: [_lap(1, 0, 60000, 60000), _lap(2, 60000, 130000, 70000)],
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('compareLineColor 圈配色', () {
    test('同圈稳定、不同圈色相分散、不与金色撞色', () {
      expect(compareLineColor(1), compareLineColor(1));
      expect(compareLineColor(7), compareLineColor(1)); // 6 色轮转
      final colors = {for (var i = 1; i <= 6; i++) compareLineColor(i)};
      expect(colors.length, 6); // 六圈内不重复
      for (var i = 1; i <= 12; i++) {
        expect(compareLineColor(i), isNot(_kIdealColor));
      }
    });

    test('圈号取模不产生负索引', () {
      expect(() => compareLineColor(0), returnsNormally);
      expect(compareLineColor(0), compareLineColor(6));
    });
  });

  group('赛道分析页：走线分析已移到进阶页', () {
    testWidgets('赛道分析页不再有叠加圈菜单与走线诊断开关', (tester) async {
      await _pumpAnalysis(tester);
      // 走线分析（理想圈常驻 / 自选圈叠加 / 逐弯诊断）已整体移到进阶分析页，
      // 赛道分析页的赛道图恢复原样：不再出现这些入口。
      expect(find.byKey(const ValueKey('overlay-laps-menu')), findsNothing);
      expect(find.byKey(const ValueKey('line-diagnosis-toggle')), findsNothing);
      expect(find.byKey(const ValueKey('track-line-tap-fullscreen')), findsNothing);
    });

    testWidgets('赛道图仍保留页内手势（双指缩放提示存在）', (tester) async {
      await _pumpAnalysis(tester);
      // 恢复原样后页内手势仍可用，不依赖全屏页。
      expect(find.textContaining('双指缩放'), findsWidgets);
    });
  });

  group('AnalysisViewTransform 手势状态机', () {
    test('缩放钳制在 min..max', () {
      final v = AnalysisViewTransform();
      v.start(const Offset(100, 100));
      v.update(10.0, const Offset(100, 100));
      expect(v.scale, AnalysisViewTransform.maxScale);
      v.start(Offset.zero);
      v.update(0.01, Offset.zero);
      expect(v.scale, AnalysisViewTransform.minScale);
    });

    test('单指拖动产生位移，双击复位回单位视图', () {
      final v = AnalysisViewTransform();
      v.start(const Offset(100, 100));
      v.update(1.0, const Offset(160, 140), viewport: const Size(300, 200));
      expect(v.translate, isNot(Offset.zero));
      expect(v.isIdentity, isFalse);
      v.reset();
      expect(v.isIdentity, isTrue);
      expect(v.translate, Offset.zero);
      expect(v.scale, 1.0);
    });
  });
}
