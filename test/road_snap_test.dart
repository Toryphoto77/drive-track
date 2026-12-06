/// 街道模式 GPS 精度测试（v1.5.3 攒版）。
///
/// 覆盖：贴路只认同向路段（对向车道不贴）、单线双向路反向节点
/// 仍能贴、无路网/超距/垂直方向不贴；外接高精度 GPS 不贴路；
/// 低速锁方向、停车定点、跳变过滤与重采纳（手机定位与外接定位两路）。

import 'package:drive_track/models.dart';
import 'package:drive_track/recorder.dart';
import 'package:drive_track/road_snap.dart';
import 'package:flutter_test/flutter_test.dart';

// 东西向双向路：A 车道（东向，lat 39.0）与 B 车道（西向，
// lat 39.0001，约 11 米北）——中间相当于隔离带。
final List<(double, double)> laneEast = [(39.0, 116.0), (39.0, 116.01)];
final List<(double, double)> laneWest = [(39.0001, 116.01), (39.0001, 116.0)];
// 单线双向路：节点顺序与行进方向相反。
final List<(double, double)> twoWayReversed = [(39.0, 116.01), (39.0, 116.0)];

void main() {
  group('snapToRoad', () {
    test('同向路段：偏北 8.8 米的点贴回东向车道', () {
      final out = snapToRoad(
        lat: 39.00008,
        lon: 116.005,
        headingDeg: 90,
        ways: [laneEast, laneWest],
      );
      expect(out.lat, closeTo(39.0, 1e-6));
      expect(out.lon, closeTo(116.005, 1e-6));
    });

    test('对向车道不贴：离西向车道仅 2.2 米，仍贴回东向车道', () {
      // 点离 B 车道（西向）只有 2.2 米、离 A 车道 8.8 米；
      // 行进方向东，第一遍排除对向车道，必须贴 A 而不是更近的 B。
      final out = snapToRoad(
        lat: 39.00008,
        lon: 116.005,
        headingDeg: 90,
        ways: [laneEast, laneWest],
      );
      expect(out.lat, closeTo(39.0, 1e-6));
      expect(out.lat, isNot(closeTo(39.0001, 1e-6)));
    });

    test('单线双向路节点反向：第二遍按直线方向仍能贴', () {
      final out = snapToRoad(
        lat: 39.00005,
        lon: 116.005,
        headingDeg: 90,
        ways: [twoWayReversed],
      );
      expect(out.lat, closeTo(39.0, 1e-6));
    });

    test('无路网 / 超距 / 垂直方向：原样返回', () {
      const orig = (lat: 39.00005, lon: 116.005);
      final noWays = snapToRoad(
        lat: orig.lat,
        lon: orig.lon,
        headingDeg: 90,
        ways: const [],
      );
      expect((noWays.lat, noWays.lon), (orig.lat, orig.lon));
      final tooFar = snapToRoad(
        lat: 39.001,
        lon: 116.005,
        headingDeg: 90,
        ways: [laneEast],
      );
      expect((tooFar.lat, tooFar.lon), (39.001, 116.005));
      final perpendicular = snapToRoad(
        lat: orig.lat,
        lon: orig.lon,
        headingDeg: 0,
        ways: [laneEast],
      );
      expect((perpendicular.lat, perpendicular.lon), (orig.lat, orig.lon));
    });
  });

  group('RoadSnapper', () {
    test('注入路网可贴，reset 后不贴', () {
      final snapper = RoadSnapper();
      expect(snapper.snap(39.00008, 116.005, 90), (
        lat: 39.00008,
        lon: 116.005,
      ));
      snapper.setWaysForTest([laneEast, laneWest]);
      expect(snapper.hasRoads, isTrue);
      final out = snapper.snap(39.00008, 116.005, 90);
      expect(out.lat, closeTo(39.0, 1e-6));
      snapper.reset();
      expect(snapper.hasRoads, isFalse);
      expect(snapper.snap(39.00008, 116.005, 90), (
        lat: 39.00008,
        lon: 116.005,
      ));
    });
  });

  group('Recorder 街道 GPS 精度', () {
    late Recorder rec;

    setUp(() {
      rec = Recorder();
      rec.state = RecState.recording;
    });

    void feedLocation({
      required double lat,
      required double lon,
      required double speed,
      required double bearing,
      required int t,
      double hAcc = 5,
    }) {
      rec.onLocation({
        'lat': lat,
        'lon': lon,
        'speed': speed,
        'bearing': bearing,
        'timeMs': t,
        'hAcc': hAcc,
      });
    }

    test('低速锁方向：低于 5km/h 时航向沿用上个可靠值', () {
      feedLocation(lat: 39.0, lon: 116.0, speed: 10, bearing: 90, t: 1000);
      expect(rec.curHeading, 90);
      // 3.6km/h 停车瞬间航向跳到 200°：不跟，仍锁 90°。
      feedLocation(lat: 39.0, lon: 116.00002, speed: 1, bearing: 200, t: 2000);
      expect(rec.curHeading, 90);
      expect(rec.points.last.bearing, 90);
      expect(rec.points.last.heading, 90);
      // 速度回来后重新采纳新航向。
      feedLocation(lat: 39.0, lon: 116.00004, speed: 10, bearing: 180, t: 3000);
      expect(rec.curHeading, 180);
    });

    test('停车定点：速度归零后漂移的点不再落点', () {
      feedLocation(lat: 39.0, lon: 116.0, speed: 10, bearing: 90, t: 1000);
      feedLocation(lat: 39.0001, lon: 116.0001, speed: 0, bearing: 90, t: 2000);
      feedLocation(
        lat: 38.9999,
        lon: 115.9999,
        speed: 0,
        bearing: 270,
        t: 3000,
      );
      feedLocation(
        lat: 39.00005,
        lon: 116.00005,
        speed: 0,
        bearing: 45,
        t: 4000,
      );
      expect(rec.points.length, 4);
      for (var i = 1; i < rec.points.length; i++) {
        expect(rec.points[i].lat, 39.0);
        expect(rec.points[i].lon, 116.0);
      }
      expect(rec.curLat, 39.0);
      expect(rec.curLon, 116.0);
    });

    test('跳变过滤：单次 111 米跳变被拒，连续 3 次同位置重采纳', () {
      feedLocation(lat: 39.0, lon: 116.0, speed: 10, bearing: 90, t: 1000);
      feedLocation(lat: 39.0, lon: 116.0001, speed: 10, bearing: 90, t: 2000);
      // 1 秒内跳 111 米：不可能的速度，拒收，留在上个接受点。
      feedLocation(lat: 39.001, lon: 116.0002, speed: 10, bearing: 90, t: 3000);
      expect(rec.points.length, 3);
      expect(rec.points.last.lat, 39.0);
      expect(rec.points.last.lon, closeTo(116.0001, 1e-9));
      // 同一新位置第 2 次：仍拒收。
      feedLocation(lat: 39.001, lon: 116.0002, speed: 10, bearing: 90, t: 4000);
      expect(rec.points.last.lat, 39.0);
      // 第 3 次：重采纳为新位置。
      feedLocation(lat: 39.001, lon: 116.0002, speed: 10, bearing: 90, t: 5000);
      expect(rec.points.last.lat, closeTo(39.001, 1e-9));
      expect(rec.points.last.lon, closeTo(116.0002, 1e-9));
    });

    test('贴路：注入路网后，偏向对向车道的点贴回同向车道', () {
      rec.setRoadWaysForTest([laneEast, laneWest]);
      feedLocation(
        lat: 39.00008,
        lon: 116.005,
        speed: 10,
        bearing: 90,
        t: 1000,
      );
      expect(rec.points.length, 1);
      expect(rec.points.last.lat, closeTo(39.0, 1e-6));
      expect(rec.points.last.lon, closeTo(116.005, 1e-6));
    });

    test('贴路关闭（赛道）时不贴', () {
      rec.roadSnapEnabled = false;
      rec.setRoadWaysForTest([laneEast, laneWest]);
      feedLocation(
        lat: 39.00008,
        lon: 116.005,
        speed: 10,
        bearing: 90,
        t: 1000,
      );
      expect(rec.points.last.lat, closeTo(39.00008, 1e-9));
    });

    test('外接定位同样锁方向', () {
      rec.onExternalFix(39.0, 116.0, 10, 90, 1000);
      expect(rec.curHeading, 90);
      rec.onExternalFix(39.0, 116.00002, 1, 200, 2000);
      expect(rec.curHeading, 90);
      expect(rec.points.last.bearing, 90);
    });

    test('外接定位精度 / 卫星数写入轨迹点与当前状态', () {
      rec.onExternalFix(39.0, 116.0, 10, 90, 1000, hAccM: 0.8, satCount: 18);
      expect(rec.curHAcc, closeTo(0.8, 1e-9));
      final p = rec.points.last;
      expect(p.hAcc, closeTo(0.8, 1e-9));
      expect(p.satCount, 18);
    });

    test('外接高精度 GPS（≤10m）不贴路，保留真实车道位置', () {
      rec.setRoadWaysForTest([laneEast, laneWest]);
      // 点在两条车道之间偏北 8.8m；精度 1.2m 时应保持原始坐标，
      // 不能被 OSM 单线双向路的中心线拉过去。
      rec.onExternalFix(
        39.00008,
        116.005,
        10,
        90,
        1000,
        hAccM: 1.2,
        satCount: 20,
      );
      expect(rec.points.last.lat, closeTo(39.00008, 1e-9));
      expect(rec.points.last.lon, closeTo(116.005, 1e-9));
    });
  });

  group('路面走廊吸附', () {
    final wideEast = [
      SnapWay([(39.0, 116.0), (39.0, 116.01)], widthM: 20),
    ];

    test('宽度回落：显式 width → lanes → highway → 未知', () {
      expect(resolveRoadWidthM(widthTag: '12'), 12);
      expect(resolveRoadWidthM(widthTag: '14 m'), 14);
      expect(resolveRoadWidthM(lanes: 4), 14);
      expect(resolveRoadWidthM(highway: 'primary'), 12);
      expect(resolveRoadWidthM(highway: 'residential'), 7);
      expect(resolveRoadWidthM(), 0);
    });

    test('走廊内保留横向车道偏移，不拉到中心线', () {
      final out = snapToRoadCorridor(
        lat: 39.00005,
        lon: 116.005,
        headingDeg: 90,
        ways: wideEast,
      );
      expect(out.lat, closeTo(39.00005, 1e-9));
      expect(out.lon, closeTo(116.005, 1e-9));
    });

    test('走廊外只夹到路面边缘，不贴中心线', () {
      final out = snapToRoadCorridor(
        lat: 39.0002,
        lon: 116.005,
        headingDeg: 90,
        ways: wideEast,
      );
      // 半宽 10m ≈ 0.0000898°，保留在路面北边缘；
      // 若错误贴中心线会变成 39.0。
      expect(out.lat, closeTo(39.0000898, 2e-5));
      expect(out.lat, isNot(closeTo(39.0, 1e-5)));
    });

    test('有宽度数据时不再吸到对向车道', () {
      final reverse = [
        SnapWay([(39.0, 116.01), (39.0, 116.0)], widthM: 20),
      ];
      final out = snapToRoadCorridor(
        lat: 39.00005,
        lon: 116.005,
        headingDeg: 90,
        ways: reverse,
      );
      expect((out.lat, out.lon), (39.00005, 116.005));
    });

    test('无宽度数据回退旧中心线行为（含反向单线路）', () {
      final out = snapToRoadCorridor(
        lat: 39.00005,
        lon: 116.005,
        headingDeg: 90,
        ways: [SnapWay(twoWayReversed)],
      );
      expect(out.lat, closeTo(39.0, 1e-6));
    });

    test('外接高精度 GPS：落盘保留原始点，显示夹到路边', () {
      final rec = Recorder();
      rec.state = RecState.recording;
      rec.setCorridorWaysForTest(wideEast, lat: 39.0, lon: 116.005);
      rec.onExternalFix(
        39.0002,
        116.005,
        10,
        90,
        1000,
        hAccM: 1.2,
      );
      // 落盘是高精度的真实位置，一个像素都不改。
      expect(rec.points.last.lat, closeTo(39.0002, 1e-9));
      // 显示被约束到 20m 宽路面的北边缘。
      expect(rec.curLat, closeTo(39.0000898, 2e-5));
      expect(rec.liveFix.value?.lat, closeTo(rec.curLat, 1e-9));
    });
  });
}
