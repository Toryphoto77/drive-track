/// 导出互操作性回归测试：保护标准格式，避免第三方软件读不出来。
/// 覆盖 GPX 1.1 合法性、CSV 单一表结构、VBOX 空格分隔/度分坐标。
import 'dart:math' as math;

import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPoint _pt(int t, {double? lat, double? lon}) => TrackPoint(
  timeMs: t,
  lat: lat ?? 31.123456,
  lon: lon ?? 121.234567,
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
    final lines = vbo.split('\n').map((l) => l.replaceAll('\r', '')).toList();
    final dataLine = lines.lastWhere((l) => l.trim().isNotEmpty);
    final cols = dataLine.split(' ');
    expect(cols.length, 11);
    expect(cols[0], '009');
    expect(RegExp(r'^\d{6}\.\d{2}$').hasMatch(cols[1]), isTrue);
    // 31.123456° => +3107.407360′（度分）；VBOX 经度反向半球：
    // 东经 +121.234567° 必须写成 -12114.074020′，否则 CT3 会把轨迹
    // 放到西半球，表现为“导入成功但什么都不显示”。
    expect(cols[2], '+3107.407360');
    expect(cols[3], '-12114.074020');
    expect(cols[4], '072.000');
    // 速度质量 = speedAcc (m/s)，位置质量 = hAcc (m)，距离 = 速度积分。
    expect(cols[5], '001.000');
    expect(cols[10], '005.00');
    expect(cols[9], '20.00');
    expect(vbo, isNot(contains('汽车')));
  });

  test('VBOX: Circuit Tools 标准通道名 + 分节空行 + CRLF 行尾', () {
    final vbo = store.toVbo(_trip(), trimmed: false);
    // CT3 按 Racelogic 规范解析：每个 [section] 前必须有空行。旧版
    // 连续写 [header]/[channel units]/[comments] 会被整份拒绝。
    final lines = vbo.split('\r\n');
    for (final section in const [
      '[header]',
      '[channel units]',
      '[comments]',
      '[column names]',
      '[data]',
    ]) {
      final i = lines.indexOf(section);
      expect(i, greaterThan(0), reason: '缺少 $section');
      expect(lines[i - 1].trim(), isEmpty, reason: '$section 前缺少空行');
    }
    final unitsIndex = lines.indexOf('[channel units]');
    final commentsIndex = lines.indexOf('[comments]');
    expect(
      lines.sublist(unitsIndex + 1, commentsIndex).every((l) => l.trim().isEmpty),
      isTrue,
      reason: '全部是标准通道，[channel units] 不应有单位行',
    );
    expect(
      vbo,
      matches(RegExp(r'^File created on \d{2}/\d{2}/\d{4} @ \d{2}:\d{2}:\d{2}\r\n')),
    );
    expect(vbo, contains('UTC Date Started : 14/11/2023 22:13:20\r\n'));
    expect(vbo, contains('Log Rate (Hz) : 1.00\r\n'));

    // Circuit Tools 靠 [header] 里的通道名精确匹配标准通道；速度单位
    // 必须写进名字。写 `velocity` 会被当成未知 CAN 通道，连带报缺
    // velocity kmh 与 Elapsed time（后者由 time 列推导）。
    expect(vbo, contains('velocity kmh\r\n'));
    expect(vbo, contains('vertical velocity kmh\r\n'));
    expect(vbo, contains('velocity quality m/s\r\n'));
    expect(vbo, contains('distance m\r\n'));
    expect(vbo, contains('gps_latacc\r\n'));
    expect(vbo, contains('time\r\n'));
    expect(vbo, isNot(contains('velocity\r\n')));
    // CT 对行尾挑剔，必须 Windows CRLF，纯 LF 会被拒。
    expect(vbo.contains('\r\n'), isTrue);
    expect(vbo.replaceAll('\r\n', '').contains('\n'), isFalse);
    // [column names] 列名不含空格，列数与 header 标准通道一致。
    expect(
      vbo,
      contains(
        'sats time lat long velocity velqual heading height vertvel dist hacc',
      ),
    );
  });

  test('VBOX: 赛道行程写入起终点门，避免 CT3 只报赛道无法识别', () {
    final pts = [
      for (var i = 0; i < 30; i++)
        _pt(1_700_000_000_000 + i * 1000, lat: 31.1 + i * 0.0001),
    ];
    final trip = _trip().copyWith(
      points: pts,
      isTrackMode: true,
      lapsJson: [
        {
          'n': 1,
          's': pts[15].timeMs,
          'e': pts[29].timeMs,
          'd': 14000,
          'paused': 0,
          'dwell': false,
          'sec': [7000, 7000],
        },
      ],
    );
    final vbo = store.toVbo(trip, trimmed: false);
    expect(vbo, contains('[laptiming]\r\n'));
    final gate = vbo
        .split('\r\n')
        .firstWhere((l) => l.startsWith('Start '));
    // 门坐标顺序是 经度 纬度 经度 纬度；东经按 VBOX 约定写负。
    expect(gate, startsWith('Start -'));
    expect(gate, endsWith('¬ StartFinish'));
    expect(gate.split(' ').length, 7);
  });

  test('VBOX: 真实闭合环线在无圈速时也推导起终点门', () {
    final pts = <TrackPoint>[];
    const n = 400;
    for (var i = 0; i < n; i++) {
      final a = i * 2 * math.pi / 200; // 两圈
      pts.add(
        _pt(
          1_700_000_000_000 + i * 200,
          lat: 31.1 + 0.0009 * math.sin(a),
          lon: 121.2 + 0.0011 * math.cos(a),
        ),
      );
    }
    final vbo = store.toVbo(_trip().copyWith(points: pts), trimmed: false);
    expect(vbo, contains('[laptiming]\r\n'));
    expect(vbo, contains('¬ StartFinish'));
  });

  test('VBOX: 点到点街道行程不伪造起终点门', () {
    final pts = [
      for (var i = 0; i < 200; i++)
        _pt(1_700_000_000_000 + i * 200, lat: 31.1 + i * 0.00001),
    ];
    final vbo = store.toVbo(_trip().copyWith(points: pts), trimmed: false);
    expect(vbo, isNot(contains('[laptiming]')));
  });
}
