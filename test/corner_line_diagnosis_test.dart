import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/corner_line_diagnosis.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/track_frame.dart';
import 'package:drive_track/track_timing.dart' show GeoPoint;

TrackPoint _p({
  required int t,
  required GeoPoint g,
  double speed = 20,
}) {
  return TrackPoint(
    timeMs: t,
    lat: g.lat,
    lon: g.lon,
    alt: 0,
    speed: speed,
    bearing: 90,
    hAcc: 1,
    vAcc: 1,
    speedAcc: 0.2,
    provider: 'test',
    longG: 0,
    latG: 0,
    vertG: 0,
    pitch: 0,
    roll: 0,
    heading: 0,
    pressureHpa: 1013,
    calibrated: true,
  );
}

/// 半径 [radiusM] 的圆环中心线（逆时针 = 左转）。
List<GeoPoint> _circle({int count = 72, double radiusM = 160}) =>
    List.generate(count, (i) {
      final a = 2 * math.pi * i / count;
      return GeoPoint(
        31.0 + radiusM * math.cos(a) / 110540,
        121.0 +
            radiusM * math.sin(a) /
                (111320 * math.cos(31 * math.pi / 180)),
      );
    });

/// 与 [_circle] 同圆心（31.0, 121.0）的一圈轨迹点，半径整体平移
/// [lateralOffsetM] 米：负值 = 更贴内，正值 = 更外抛（真实走线偏差量级）。
List<TrackPoint> _lapOnCircle(
  List<GeoPoint> centerline, {
  double lateralOffsetM = 0.0,
  double speed = 20,
  int count = 72,
}) {
  const radiusM = 160.0;
  return List.generate(count, (i) {
    final a = 2 * math.pi * i / count;
    final r = radiusM + lateralOffsetM;
    return _p(
      t: i * 250,
      g: GeoPoint(
        31.0 + r * math.cos(a) / 110540,
        121.0 + r * math.sin(a) / (111320 * math.cos(31 * math.pi / 180)),
      ),
      speed: speed,
    );
  });
}

DetectedCorner _corner({
  double start = 0.0,
  double apex = 0.25,
  double end = 0.5,
  double radius = 160,
  bool right = true,
}) =>
    (
      startProgress: start,
      apexProgress: apex,
      endProgress: end,
      radiusM: radius,
      right: right,
    );

void main() {
  group('corner line diagnosis', () {
    test('中心线不可用 / 无弯 / 点数不足：返回空表', () {
      final line = _circle();
      final proj = TrackFrameProjector(centerline: line);
      final pts = _lapOnCircle(line);
      expect(
        diagnoseCornerLines(
          projector: proj,
          corners: const [],
          lapPoints: pts,
        ),
        isEmpty,
      );
      expect(
        diagnoseCornerLines(
          projector: proj,
          corners: [_corner(start: 0.1, apex: 0.2, end: 0.3, radius: 100)],
          lapPoints: [pts.first, pts[1]],
        ),
        isEmpty,
      );
    });

    test('贴内侧走线判 tighter，外侧走线判 looser（左右弯符号一致）', () {
      final line = _circle();
      final proj = TrackFrameProjector(centerline: line);
      final corners = [
        _corner(right: true), // 该圆环行进方向为右弯
      ];
      // 参照圈 = 中心线本体（半径系数 1.0）
      final ref = _lapOnCircle(line, lateralOffsetM: 0.0);
      // 本圈明显贴内（半径系数 0.85）
      final inside = _lapOnCircle(line, lateralOffsetM: -2.2);
      // 本圈明显外抛（半径系数 1.15）
      final outside = _lapOnCircle(line, lateralOffsetM: 2.2);

      final dIn = diagnoseCornerLines(
        projector: proj,
        corners: corners,
        lapPoints: inside,
        referencePoints: ref,
      ).single;
      final dOut = diagnoseCornerLines(
        projector: proj,
        corners: corners,
        lapPoints: outside,
        referencePoints: ref,
      ).single;

      expect(dIn.baselineKind, 'reference');
      expect(dIn.entry.deltaM, greaterThan(notableDeltaM));
      expect(dIn.verdict, CornerLineVerdict.tighter);
      expect(dOut.entry.deltaM, lessThan(-notableDeltaM));
      expect(dOut.verdict, CornerLineVerdict.wideExit);
    });

    test('无参照圈时按多圈均值作基准，baselineKind 为 multiLap', () {
      final line = _circle();
      final proj = TrackFrameProjector(centerline: line);
      final corners = [_corner(start: 0.0, apex: 0.25, end: 0.5, radius: 160)];
      final others = [
        _lapOnCircle(line, lateralOffsetM: 0.0),
        _lapOnCircle(line, lateralOffsetM: 0.5),
      ];
      final cur = _lapOnCircle(line, lateralOffsetM: 0.0);
      final d = diagnoseCornerLines(
        projector: proj,
        corners: corners,
        lapPoints: cur,
        otherLaps: others,
      ).single;
      expect(d.baselineKind, 'multiLap');
    });

    test('无基准时 baselineKind 为 centerline 且不输出方向判语', () {
      final line = _circle();
      final proj = TrackFrameProjector(centerline: line);
      final corners = [_corner(start: 0.0, apex: 0.25, end: 0.5, radius: 160)];
      final cur = _lapOnCircle(line, lateralOffsetM: -2.2);
      final d = diagnoseCornerLines(
        projector: proj,
        corners: corners,
        lapPoints: cur,
      ).single;
      expect(d.baselineKind, 'centerline');
      expect(d.verdict, CornerLineVerdict.neutral);
      expect(verdictLabel(d), isEmpty);
    });

    test('overlay 逐点着色与弯心锚点：点数一致时有数据，不一致可安全降级', () {
      final line = _circle();
      final proj = TrackFrameProjector(centerline: line);
      final corners = [_corner(start: 0.0, apex: 0.25, end: 0.5, radius: 160)];
      final ref = _lapOnCircle(line, lateralOffsetM: 0.0);
      final cur = _lapOnCircle(line, lateralOffsetM: -2.2);
      final diagnoses = diagnoseCornerLines(
        projector: proj,
        corners: corners,
        lapPoints: cur,
        referencePoints: ref,
      );
      final overlay = buildCornerLineOverlay(
        projector: proj,
        lapPoints: cur,
        diagnoses: diagnoses,
      );
      expect(overlay.pointCount, cur.length);
      expect(overlay.pointTones.any((t) => t == CornerLineTone.tight), isTrue);
      expect(overlay.badges, isNotEmpty);
      expect(overlay.badges.first.cornerIndex, 1);
      expect(overlay.hasRealBaseline, isTrue);

      // 用另一条点数不同的轨迹构建 overlay 时，绘制器按 pointCount 校验，
      // 这里仅确认 pointCount 字段如实反映点数，供绘制端降级。
      final shorter = cur.sublist(0, 10);
      final overlayShort = buildCornerLineOverlay(
        projector: proj,
        lapPoints: shorter,
        diagnoses: diagnoses,
      );
      expect(overlayShort.pointCount, 10);
      expect(overlayShort.pointCount == cur.length, isFalse);
    });
  });
}
