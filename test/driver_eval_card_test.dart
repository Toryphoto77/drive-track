/// 驾驶评估卡接线回归（分析页）。
///
/// 目标：
/// - 有 ≥2 圈可比时，页面出现「驾驶评估」卡：潜力摘要、四个达成率、
///   逐弯行（T1/T2…）都在，且等级字母合法；
/// - 点一行能把播放头跳到该弯入口（不抛错）；
/// - 只有一圈时不出「能省多少」的假结论（卡片仍可展示画像，但潜力 0）。
import 'dart:math' as math;

import 'package:drive_track/models.dart';
import 'package:drive_track/track_analysis_page.dart';
import 'package:drive_track/track_timing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, double lat, double lon, double speed, double bearing) =>
    TrackPoint(
      timeMs: t,
      lat: lat,
      lon: lon,
      alt: 10,
      speed: speed,
      bearing: bearing,
      hAcc: 5,
      vAcc: 8,
      speedAcc: 0.5,
      provider: 'gps',
      longG: 0,
      latG: 0.8,
      vertG: 0,
      pitch: 0,
      roll: 0,
      heading: bearing,
      pressureHpa: 1013,
      calibrated: true,
    );

/// 一条「200m 直道 → 90° 左弯（半径 40m）→ 200m 直道」的路径：
/// 每 5m 一个点，时间按该段车速累加（弯里慢、直道快）。
/// 这样两圈可以做到「总圈速快、但弯更慢」，正好验证「同一个弯比自己
/// 最好的一次慢多少」——真实场景里最常见的就是这种情况。
List<TrackPoint> _pathLap({
  required int startMs,
  required double straightSpeed,
  required double cornerSpeed,
  required double centerLat,
  required double centerLon,
}) {
  const step = 5.0; // 米
  const r = 40.0; // 弯半径，米
  const straight = 200.0;
  const arcLen = 90 * math.pi / 180 * r; // 90° 弧长
  var x = 0.0, y = 0.0;
  var heading = 0.0; // 0 = 北，顺时针为正（弧度）
  var t = startMs.toDouble();
  final out = <TrackPoint>[];
  void emit(double speed, bool inCorner) {
    final lat = centerLat + y / 111320.0;
    final lon = centerLon +
        x / (111320.0 * math.cos(centerLat * math.pi / 180));
    out.add(_pt(t.round(), lat, lon, speed,
        ((heading * 180 / math.pi) % 360 + 360) % 360));
  }

  var travelled = 0.0;
  // 直道 1
  while (travelled < straight) {
    emit(straightSpeed, false);
    x += step * math.sin(heading);
    y += step * math.cos(heading);
    t += step / straightSpeed * 1000;
    travelled += step;
  }
  // 左弯
  travelled = 0;
  while (travelled < arcLen) {
    emit(cornerSpeed, true);
    heading -= step / r;
    x += step * math.sin(heading);
    y += step * math.cos(heading);
    t += step / cornerSpeed * 1000;
    travelled += step;
  }
  // 直道 2
  travelled = 0;
  while (travelled < straight) {
    emit(straightSpeed, false);
    x += step * math.sin(heading);
    y += step * math.cos(heading);
    t += step / straightSpeed * 1000;
    travelled += step;
  }
  return out;
}

Lap _lap(int number, int start, int end) => Lap(
      number: number,
      startMs: start,
      endMs: end,
      durationMs: end - start,
      pausedMs: 0,
      dwellNotCounted: false,
      sectorsMs: const [8000, 8000, 8000],
    );

Trip _trip(List<TrackPoint> points) => Trip(
      id: 'driver-eval',
      mode: TripMode.car,
      startMs: points.first.timeMs,
      endMs: points.last.timeMs,
      points: points,
      events: const [],
      score: 0,
      subScores: const {},
      scoreReasons: const [],
      trackId: 'oval',
      trackName: '测试环道',
      isTrackMode: true,
    );

void main() {
  testWidgets('两圈可比：驾驶评估卡给出理论圈、达成率与逐弯行', (tester) async {
    // 页面内容很长（圈速板 → 驾驶评估 → 归因 → 教练），给足高度，
    // 让「点一行跳回放」真的能点到，而不是落在屏幕外。
    tester.view.physicalSize = const Size(900, 3400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 第 1 圈总圈速更快（直道 30 m/s），但弯里更慢（12 m/s）；
    // 第 2 圈整体慢（直道 22 m/s），弯里更快（16 m/s）。
    // 默认分析圈是最快的第 1 圈——它在弯上照样有潜力可挖。
    final lap1 = _pathLap(
        startMs: 0,
        straightSpeed: 30,
        cornerSpeed: 12,
        centerLat: 31.30,
        centerLon: 121.50);
    final lap2 = _pathLap(
        startMs: 100000,
        straightSpeed: 22,
        cornerSpeed: 16,
        centerLat: 31.32,
        centerLon: 121.52);
    final trip = _trip([...lap1, ...lap2]);
    final laps = [
      _lap(1, lap1.first.timeMs, lap1.last.timeMs),
      _lap(2, lap2.first.timeMs, lap2.last.timeMs),
    ];

    await tester.pumpWidget(
      MaterialApp(home: TrackAnalysisPage(trip: trip, laps: laps)),
    );
    await tester.pumpAndSettle();

    // 卡片与潜力摘要存在。
    expect(find.byKey(const ValueKey('driver-eval-potential')), findsOneWidget);
    expect(find.text('驾驶评估'), findsOneWidget);
    expect(find.text('你的理论圈'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 逐弯行：至少一行，点它不抛错（跳到该弯回放位置）。
    final rows = find.byWidgetPredicate(
      (w) => w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('driver-eval-corner-'),
    );
    expect(rows, findsWidgets);
    // 卡片在页面下方，先滚到可见位置再点（否则点击落在屏幕外）。
    await tester.ensureVisible(rows.first);
    await tester.pumpAndSettle();
    await tester.tap(rows.first);
    // 点击会弹一条「已跳到 T1」提示，把它的计时器跑完再结束用例。
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('只有一圈：不给跨圈潜力结论，卡片也不冒充理论圈', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final only = _pathLap(
        startMs: 0,
        straightSpeed: 30,
        cornerSpeed: 12,
        centerLat: 31.30,
        centerLon: 121.50);
    final trip = _trip(only);
    await tester.pumpWidget(
      MaterialApp(
        home: TrackAnalysisPage(
          trip: trip,
          laps: [_lap(1, only.first.timeMs, only.last.timeMs)],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // 卡片仍在（单圈也有画像），但潜力说明里写清只有一圈。
    expect(find.byKey(const ValueKey('driver-eval-potential')), findsOneWidget);
    expect(
      find.textContaining('只有这一圈'),
      findsOneWidget,
    );
  });
}
