import 'package:flutter_test/flutter_test.dart';

import 'package:drive_track/corner_analysis.dart';
import 'package:drive_track/corner_loss.dart';
import 'package:drive_track/models.dart';

// 12 个点、每点相距 10m 的直线轨迹，只用于验证归因规则。
List<TrackPoint> _pts(List<double> speedsMs) => [
  for (var i = 0; i < speedsMs.length; i++)
    TrackPoint(
      timeMs: i * 1000,
      lat: 30.0 + i * 10 / 110540,
      lon: 121.0,
      alt: 0,
      speed: speedsMs[i],
      bearing: 0,
      hAcc: 3,
      vAcc: 3,
      speedAcc: 0.5,
      provider: 'gps',
      longG: 0,
      latG: 0,
      vertG: 0,
      pitch: 0,
      roll: 0,
      heading: 0,
      pressureHpa: 1013,
      calibrated: false,
    ),
];

List<double> _dists(int n) => [for (var i = 0; i < n; i++) i * 10.0];

CornerAnalysis _corner({
  int entry = 3,
  int apex = 5,
  int exit = 7,
  double apexDistance = 50,
  List<double>? speeds,
}) {
  final p = _pts(speeds ?? const [20, 25, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30]);
  final d = _dists(p.length);
  return CornerAnalysis(
    index: 1,
    direction: CornerDirection.right,
    entryIndex: entry,
    apexIndex: apex,
    exitIndex: exit,
    entryKmh: p[entry].speed * 3.6,
    apexKmh: p[apex].speed * 3.6,
    exitKmh: p[exit].speed * 3.6,
    minKmh: p[apex].speed * 3.6,
    durationMs: 2000,
    lengthM: d[exit] - d[entry],
    lineSpanM: 3,
    apexDistanceM: apexDistance,
  );
}

const _selSpeeds = <double>[20, 25, 30, 28, 24, 20, 24, 28, 30, 30, 30, 30];
const _refSpeeds = <double>[20, 25, 30, 30, 28, 24, 28, 32, 34, 34, 34, 34];
const _delta = <double>[0, 0, 0, 0, 0, 0, 50, 120, 200, 250, 300, 350];

CornerLossReport _report({
  CornerAnalysis? selCorner,
  CornerAnalysis? refCorner,
  List<double> delta = _delta,
  List<double> selSpeeds = _selSpeeds,
  List<double> refSpeeds = _refSpeeds,
}) => buildCornerLossReport(
  selPoints: _pts(selSpeeds),
  selDistances: _dists(12),
  selCorners: [selCorner ?? _corner(speeds: selSpeeds)],
  refPoints: _pts(refSpeeds),
  refDistances: _dists(12),
  refCorners: [refCorner ?? _corner(speeds: refSpeeds)],
  deltaMs: delta,
);

void main() {
  group('弯道损失归因', () {
    test('逐弯损失取累计得失在入弯→出弯的变化，主因可解释', () {
      final r = _report();
      expect(r.corners.length, 1);
      expect(r.matchedCount, 1);
      final c = r.corners.single;
      expect(c.lossMs, closeTo(120, 0.001));
      expect(c.entryDiffKmh, lessThan(0));
      expect(c.minDiffKmh, lessThan(0));
      expect(c.exitDiffKmh, lessThan(0));
      // 入弯 / 弯心 / 出弯都更慢时，取加权最大的弯心速度低。
      expect(c.cause, CornerLossCause.apexSlow);
      expect(r.totalLossMs, closeTo(350, 0.001));
      expect(r.cornerLossMs, closeTo(120, 0.001));
    });

    test('刹车区间更长时归因“刹车早”，不把差距都算到入弯', () {
      const selSpeeds = <double>[
        24, 30, 36, 36, 24, 20, 22, 26, 28, 28, 28, 28,
      ];
      const refSpeeds = <double>[
        24, 30, 34, 36, 38, 20, 22, 26, 28, 28, 28, 28,
      ];
      final r = _report(
        selCorner: _corner(speeds: selSpeeds),
        refCorner: _corner(speeds: refSpeeds),
        selSpeeds: selSpeeds,
        refSpeeds: refSpeeds,
      );
      final c = r.corners.single;
      expect(c.brakeZoneDeltaM, greaterThan(10));
      expect(c.cause, CornerLossCause.brakeEarly);
    });

    test('参照弯匹配不上时不编造归因', () {
      final r = _report(refCorner: _corner(apexDistance: 500));
      expect(r.corners.single.hasReference, isFalse);
      expect(r.matchedCount, 0);
    });

    test('分段账本按弯角边界切分并排序：弯段 + 前后直道', () {
      final r = _report();
      expect(r.segments.length, 3);
      final byKind = {
        for (final s in r.segments) s.kind: s,
      };
      expect(byKind[SegmentKind.leadIn]!.lossMs, closeTo(0, 0.001));
      expect(byKind[SegmentKind.corner]!.lossMs, closeTo(120, 0.001));
      expect(byKind[SegmentKind.runOut]!.lossMs, closeTo(230, 0.001));
      // 按损失从大到小排序，摘要取前几条即可。
      expect(r.segments.first.kind, SegmentKind.runOut);
      expect(r.segments.first.lengthM, closeTo(40, 0.001));
    });
  });
}
