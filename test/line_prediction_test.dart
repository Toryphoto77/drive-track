import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/line_prediction.dart';
import 'package:drive_track/models.dart';
import 'package:drive_track/track_frame.dart';
import 'package:drive_track/track_timing.dart' show GeoPoint;

TrackPoint _p({
  required int t,
  required GeoPoint g,
}) {
  return TrackPoint(
    timeMs: t,
    lat: g.lat,
    lon: g.lon,
    alt: 0,
    speed: 20,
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

void main() {
  test('走线预测基线：样本充足时给出 MAE 与覆盖率', () {
    final centerline = syntheticCenterline(count: 48, radiusM: 180);
    final projector = TrackFrameProjector(centerline: centerline);
    final corners = detectCornersByCurvature(centerline);
    expect(corners, isNotEmpty);

    final laps = <List<TrackPoint>>[];
    for (var lap = 0; lap < 8; lap++) {
      final offset = 2.0 + lap * 0.4;
      laps.add([
        for (var i = 0; i < centerline.length; i++)
          _p(
            t: i * 100,
            g: GeoPoint(
              centerline[i].lat + offset / 110540,
              centerline[i].lon,
            ),
          ),
      ]);
    }
    final metrics = evaluateLinePrediction(
      projector: projector,
      laps: laps,
      corners: corners,
    );
    expect(metrics.samples, greaterThanOrEqualTo(8));
    expect(metrics.maeM.isFinite, isTrue);
    expect(metrics.coverage, greaterThanOrEqualTo(0.0));
    expect(metrics.coverage, lessThanOrEqualTo(1.0));
    expect(metrics.usable, isTrue);
  });

  test('数据不足时不可用，不冒充预测结果', () {
    final centerline = syntheticCenterline(count: 48, radiusM: 180);
    final projector = TrackFrameProjector(centerline: centerline);
    final metrics = evaluateLinePrediction(
      projector: projector,
      laps: const [],
      corners: detectCornersByCurvature(centerline),
    );
    expect(metrics.samples, 0);
    expect(metrics.usable, isFalse);
    expect(metrics.maeM.isInfinite, isTrue);
  });
}
