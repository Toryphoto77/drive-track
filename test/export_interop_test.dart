/// 导出互操作性回归测试：保护标准格式，避免第三方软件读不出来。
/// 覆盖 GPX 1.1 合法性、CSV 单一表结构、VBOX 空格分隔/度分坐标。
import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t) => TrackPoint(
  timeMs: t,
  lat: 31.123456,
  lon: 121.234567,
  alt: 12.3,
  speed: 20,
  bearing: 90,
  hAcc: 5,
  vAcc: 5,
  speedAcc: 1,
  provider: 'gps',
  longG: 0.1,
  latG: 0.2,
  vertG: 0,
  pitch: 0,
  roll: 0,
  heading: 90,
  pressureHpa: 1013,
  calibrated: true,
  satCount: 9,
);

Trip _trip() => Trip(
  id: 't1',
  mode: TripMode.car,
  startMs: 1_700_000_000_000,
  endMs: 1_700_000_010_000,
  points: [_pt(1_700_000_000_000), _pt(1_700_000_001_000)],
  events: const [],
  score: 0,
  subScores: const {},
  scoreReasons: const [],
);

void main() {
  final store = Store();

  test('GPX 1.1: trkseg 无非法 name 属性，时间为 UTC ISO8601', () {
    final gpx = store.toGpx(_trip(), trimmed: false);
    expect(gpx, startsWith('<?xml version="1.0" encoding="UTF-8"?>'));
    expect(gpx, contains('<gpx version="1.1"'));
    expect(gpx, isNot(contains('<trkseg name=')));
    expect(gpx, contains('<time>2023-11-14T22:13:20.000Z</time>'));
    expect('<trk>'.allMatches(gpx).length, 1);
  });

  test('CSV 只有一种列结构，圈速在独立文件', () {
    final trip = _trip();
    final csv = store.toCsv(trip, trimmed: false);
    expect(csv.split('\n').first.split(',').length, 16);
    for (final line in csv.trim().split('\n')) {
      expect(line.split(',').length, 16);
    }
    expect(csv, isNot(contains('lap,total_ms')));
    expect(store.toLapsCsv(trip), isEmpty);
  });

  test('VBOX: 必需段、空格分隔、度分坐标与 HHMMSS.SS 时间', () {
    final vbo = store.toVbo(_trip(), trimmed: false);
    for (final section in [
      '[header]',
      '[channel units]',
      '[comments]',
      '[column names]',
      '[data]',
    ]) {
      expect(vbo, contains(section));
    }
    expect(vbo, startsWith('File created on '));
    final dataLine = vbo.split('\n').lastWhere((l) => l.trim().isNotEmpty);
    final cols = dataLine.split(' ');
    expect(cols.length, 8);
    expect(cols[0], '009');
    expect(RegExp(r'^\d{6}\.\d{2}$').hasMatch(cols[1]), isTrue);
    // 31.123456° => 3107.407360′（度分，带符号）；121.234567° => 12114.074020′
    expect(cols[2], '+3107.407360');
    expect(cols[3], '+12114.074020');
    expect(cols[4], '072.000');
    expect(vbo, isNot(contains('汽车')));
  });
}
