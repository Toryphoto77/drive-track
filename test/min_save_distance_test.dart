import 'package:drive_track/models.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _p(double lat, double lon) =>
    TrackPoint.fromJson({'t': 0, 'lat': lat, 'lon': lon});

void main() {
  test('保存前距离判定与落盘里程同口径', () {
    expect(trackDistanceM(const <TrackPoint>[]), 0);
    expect(trackDistanceM([_p(31.23, 121.47)]), 0);

    // 纬度 0.0001° ≈ 11 m：误触级别，低于门槛不保存。
    final short = [_p(31.23, 121.47), _p(31.2301, 121.47)];
    expect(trackDistanceM(short), lessThan(kMinSaveDistanceM));

    // 纬度 0.001° ≈ 111 m：真实移动，超过门槛可保存。
    final long = [_p(31.23, 121.47), _p(31.231, 121.47)];
    expect(trackDistanceM(long), greaterThan(kMinSaveDistanceM));
  });
}
