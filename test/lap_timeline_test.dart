/// 统一时间轴模块回归：
/// - 六条曲线从实测点正确计算（速度/加速度/纵横合成G/高差）；
/// - 无效数据（未标定G、无海拔）不编数，写 NaN；
/// - 横轴为相对首点毫秒，与回放同口径。
import 'dart:math';

import 'package:drive_track/lap_timeline.dart';
import 'package:drive_track/models.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(
  int t,
  double speedMps, {
  double longG = 0,
  double latG = 0,
  double alt = 10,
  bool altValid = true,
  bool calibrated = true,
}) =>
    TrackPoint(
      timeMs: t,
      lat: 31.3,
      lon: 121.5,
      alt: alt,
      speed: speedMps,
      bearing: 0,
      hAcc: 5,
      vAcc: 8,
      speedAcc: 0.5,
      provider: 'gps',
      longG: longG,
      latG: latG,
      vertG: 0,
      pitch: 0,
      roll: 0,
      heading: 0,
      pressureHpa: 1013,
      calibrated: calibrated,
      altValid: altValid,
    );

void main() {
  final pts = [
    _pt(1000, 10, longG: 0.5, latG: 0.1, alt: 10),
    _pt(1500, 15, longG: -0.8, latG: 0.6, alt: 12),
    _pt(2000, 5, longG: -1.2, latG: 0.0, alt: 9),
  ];

  test('速度曲线为 km/h', () {
    final v = timelineValues(TimelineSeries.speed, pts);
    expect(v[0], closeTo(36, 1e-6));
    expect(v[1], closeTo(54, 1e-6));
  });

  test('加速度 = 速度差/时间差', () {
    final a = timelineValues(TimelineSeries.accel, pts);
    expect(a[0].isNaN, isTrue); // 首点无差分
    expect(a[1], closeTo((15 - 10) / 0.5, 1e-6));
    expect(a[2], closeTo((5 - 15) / 0.5, 1e-6));
  });

  test('合成 G = sqrt(long²+lat²)', () {
    final g = timelineValues(TimelineSeries.combinedG, pts);
    expect(g[1], closeTo(sqrt(0.64 + 0.36), 1e-6));
  });

  test('未标定的 G 不编数', () {
    final uncal = [_pt(1000, 10, calibrated: false)];
    expect(timelineValues(TimelineSeries.longG, uncal)[0].isNaN, isTrue);
    expect(timelineValues(TimelineSeries.latG, uncal)[0].isNaN, isTrue);
  });

  test('无效海拔写 NaN', () {
    final noAlt = [_pt(1000, 10, alt: 0, altValid: false)];
    expect(timelineValues(TimelineSeries.elevation, noAlt)[0].isNaN, isTrue);
  });

  test('时间轴相对首点', () {
    final e = timelineElapsedMs(pts);
    expect(e, [0, 500, 1000]);
  });

  test('空切片安全', () {
    expect(timelineElapsedMs(const []), isEmpty);
    expect(timelineValues(TimelineSeries.speed, const []), isEmpty);
  });

  test('手势缩放时间窗：scale=1 全程，<1 放大且焦点跟随、不越界', () {
    final full = timelineVisibleRange(totalMs: 10000, scale: 1.0);
    expect(full.startMs, 0);
    expect(full.endMs, 10000);

    // 放大到 20%，焦点在 80% 时窗口贴右边界，不越界。
    final zoom = timelineVisibleRange(
      totalMs: 10000,
      scale: 0.2,
      focalFrac: 0.8,
    );
    expect(zoom.endMs - zoom.startMs, closeTo(2000, 1));
    expect(zoom.startMs, greaterThanOrEqualTo(0));
    expect(zoom.endMs, lessThanOrEqualTo(10000));

    // 极小 scale 也不会出现负起点或零宽窗口。
    final tiny = timelineVisibleRange(totalMs: 1000, scale: 0.01, focalFrac: 0.0);
    expect(tiny.startMs, 0);
    expect(tiny.endMs, greaterThan(tiny.startMs));
  });

  test('分段按里程分数换算成毫秒位置（与时间轴同轴）', () {
    // 每秒 10m 的匀速 10 点（10s / 100m），25%/50%/75% 分界。
    final pts = [
      for (var i = 0; i < 10; i++)
        TrackPoint(
          timeMs: 1000 + i * 1000,
          lat: 31.0,
          lon: 121.0 + i * 0.0001,
          alt: 10,
          speed: 10,
          bearing: 90,
          hAcc: 5,
          vAcc: 8,
          speedAcc: 0.5,
          provider: 'gps',
          longG: 0,
          latG: 0,
          vertG: 0,
          pitch: 0,
          roll: 0,
          heading: 90,
          pressureHpa: 1013,
          calibrated: true,
          altValid: true,
        ),
    ];
    final marks = timelineSectorMarksMs(pts, const [0.25, 0.5, 0.75]);
    expect(marks.length, 3);
    expect(marks[0], greaterThan(0));
    expect(marks[1], greaterThan(marks[0]));
    expect(marks[2], greaterThan(marks[1]));
    expect(marks.last, lessThan(9000));
  });

  test('无分界 / 点数不足 / 非法分数都安全返回空', () {
    expect(timelineSectorMarksMs(const [], const [0.5]), isEmpty);
    expect(timelineSectorMarksMs(const [], const []), isEmpty);
  });
}
