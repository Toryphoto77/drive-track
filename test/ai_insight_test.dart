/// AI 洞察（端侧为主）回归：
/// - buildAiFacts 只写实测事实，缺失通道为 null/空，不编数；
/// - localAnalysis 能在无 AI 服务时给出本地要点；
/// - 云端默认关闭（AiSettings.enabled=false）。
import 'dart:convert';

import 'package:drive_track/ai_analysis_service.dart';
import 'package:drive_track/models.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, double speedMps, {double latG = 0, double longG = 0}) =>
    TrackPoint(
      timeMs: t,
      lat: 31.3,
      lon: 121.5,
      alt: 10,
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
      calibrated: true,
    );

void main() {
  final pts = [
    _pt(1000, 20, latG: 0.3, longG: 0.5),
    _pt(2000, 30, latG: 0.8, longG: -1.0),
    _pt(3000, 10, latG: 0.2, longG: -1.5),
    _pt(4000, 25, latG: 0.4, longG: 0.6),
  ];

  test('facts 只含实测值', () {
    final json = buildAiFacts(
      mode: 'CAR',
      lapCount: 3,
      bestLapMs: 3000,
      analyzedPoints: pts,
      analyzedLapNumber: 2,
      analyzedDurationMs: 3000,
    );
    final f = jsonDecode(json) as Map<String, dynamic>;
    expect(f['mode'], 'CAR');
    expect((f['session'] as Map)['lapCount'], 3);
    final lap = f['analyzedLap'] as Map;
    expect(lap['maxSpeedKmh'], closeTo(108, 1e-6));
    expect(lap['maxBrakeG'], closeTo(1.5, 1e-6));
    // 无参照圈时不应编出 delta。
    expect(f.containsKey('speedDelta'), isFalse);
    expect(f.containsKey('referenceLap'), isFalse);
  });

  test('有参照圈时生成速度差', () {
    final ref = [_pt(1000, 18), _pt(2000, 28), _pt(3000, 12), _pt(4000, 22)];
    final json = buildAiFacts(
      mode: 'CAR',
      lapCount: 2,
      bestLapMs: 3000,
      analyzedPoints: pts,
      analyzedLapNumber: 2,
      analyzedDurationMs: 3000,
      referencePoints: ref,
      referenceLapNumber: 1,
      referenceDurationMs: 3100,
    );
    final f = jsonDecode(json) as Map<String, dynamic>;
    expect(f.containsKey('speedDelta'), isTrue);
    expect((f['speedDelta'] as Map)['avgDeltaKmh'], isA<num>());
  });

  test('localAnalysis 输出本地要点且不联网', () {
    final json = buildAiFacts(
      mode: 'CAR',
      lapCount: 1,
      bestLapMs: 3000,
      analyzedPoints: pts,
      analyzedDurationMs: 3000,
    );
    final text = localAnalysis(json, zh: true);
    expect(text, contains('本地分析'));
    expect(text, contains('数据局限'));
  });

  test('云端默认关闭', () {
    expect(AiSettings.defaults.enabled, isFalse);
    expect(AiSettings.defaults.usable, isFalse);
  });
}
