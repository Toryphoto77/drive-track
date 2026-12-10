/// 首圈计入口径回归测试。
///
/// 背景：LapTimer 自带“发车圈”（第一次过线前不计时、不产生 Lap），
/// 它天然就是那一圈出场圈。旧版 TrackSettings 又把首个计时圈默认排除，
/// 两者叠加导致“前两圈都不算、第三圈才正式”。
///
/// 新口径：只留发车圈做出场圈，第一次过线后的第 1 个计时圈计入成绩。
/// 覆盖：默认开启、v2 老设置迁移、v3 显式关闭仍生效、LapTimer 端到端。

import 'package:drive_track/track_settings_page.dart';
import 'package:drive_track/track_timing.dart';
import 'package:flutter_test/flutter_test.dart';

/// 米制东 / 北坐标（米）转 GeoPoint（与 track_timing_pit_test 同口径）。
GeoPoint _g(double east, double north) =>
    GeoPoint(north / 110540, east / 111320);

TimedPoint _pt(int t, double east, double north, [double speed = 25]) =>
    TimedPoint(
      timeMs: t,
      lat: north / 110540,
      lon: east / 111320,
      speed: speed,
    );

/// 矩形环线中心线：A(-400,-100)→B(400,-100)→C(400,100)→D(-400,100)→A，
/// 起终点 (0,-100)，行车方向向东出发。
List<GeoPoint> _loopCenterline() => [
  _g(-400, -100),
  _g(0, -100),
  _g(400, -100),
  _g(400, 0),
  _g(400, 100),
  _g(0, 100),
  _g(-400, 100),
  _g(-400, 0),
  _g(-400, -100),
];

void main() {
  group('TrackSettings 首圈默认计入', () {
    test('新默认：首个计时圈计入', () {
      expect(TrackSettings.defaults.countFirstLap, isTrue);
      expect(TrackSettings.defaults.lapTimerArgs.countFirstLap, isTrue);
    });

    test('v2 老设置（首圈关闭）升级后迁移为计入', () {
      final migrated = TrackSettings.fromJson({
        'v': 2,
        'count_first_lap': false,
      });
      expect(migrated.countFirstLap, isTrue);
    });

    test('无版本号的更老设置也迁移为计入', () {
      final migrated = TrackSettings.fromJson({'count_first_lap': false});
      expect(migrated.countFirstLap, isTrue);
    });

    test('v3 显式关闭仍被尊重（用户可手动排除首圈）', () {
      final off = TrackSettings.fromJson({
        'v': 3,
        'count_first_lap': false,
      });
      expect(off.countFirstLap, isFalse);
    });

    test('v3 缺省时回落到计入', () {
      final def = TrackSettings.fromJson({'v': 3});
      expect(def.countFirstLap, isTrue);
    });

    test('写出版本为 v3，往返保持显式值', () {
      final s = TrackSettings.defaults.copyWith(countFirstLap: false);
      final json = s.toJson();
      expect(json['v'], 3);
      expect(TrackSettings.fromJson(json).countFirstLap, isFalse);
    });
  });

  group('LapTimer 端到端：只留一圈出场圈', () {
    LapTimer _timer({required bool countFirstLap}) => LapTimer(
      startFinish: _g(0, -100),
      crossingRadiusM: 30,
      minLapMs: 10000,
      centerline: _loopCenterline(),
      countFirstLap: countFirstLap,
    );

    /// 从起点 (0,-100) 沿环线走 [laps] 整圈，25 m/s、1 秒一点。
    /// 第一圈起点即起终点，第一次穿越发生在绕回时的最后一段；
    /// 因此走 2 整圈会得到 1 个完成的 Lap，走 3 整圈得 2 个。
    void _feedLaps(LapTimer timer, int laps) {
      var t = 0;
      final path = <(double, double)>[
        (0, -100),
        (400, -100),
        (400, 0),
        (400, 100),
        (0, 100),
        (-400, 100),
        (-400, 0),
        (-400, -100),
        (0, -100),
      ];
      for (var lap = 0; lap < laps; lap++) {
        for (var i = 0; i + 1 < path.length; i++) {
          final (x0, y0) = path[i];
          final (x1, y1) = path[i + 1];
          final len = ((x1 - x0).abs() + (y1 - y0).abs()).toDouble();
          final steps = (len / 25).round();
          for (var s = 1; s <= steps; s++) {
            t += 1000;
            final f = s / steps;
            timer.addPoint(_pt(t, x0 + (x1 - x0) * f, y0 + (y1 - y0) * f));
          }
        }
      }
    }

    test('countFirstLap=true：第一次过线后的第 1 圈即计入成绩', () {
      final t = _timer(countFirstLap: true);
      _feedLaps(t, 3);
      expect(t.laps.length, 2);
      expect(t.laps[0].number, 1);
      expect(
        t.laps[0].counted,
        isTrue,
        reason: '第一圈正式圈应计入成绩，不再有第二圈出场圈',
      );
      expect(t.laps[1].number, 2);
      expect(t.laps[1].counted, isTrue);
    });

    test('countFirstLap=false：仅第 1 圈被排除（保留手动口径）', () {
      final t = _timer(countFirstLap: false);
      _feedLaps(t, 3);
      expect(t.laps.length, 2);
      expect(t.laps[0].counted, isFalse);
      expect(t.laps[1].counted, isTrue);
    });
  });
}
