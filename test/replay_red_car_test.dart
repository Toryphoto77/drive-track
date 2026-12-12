/// 3D 回放「小红车」回归（2026-12-12）：
/// - 用户反馈回放当前位置是小黑车：根因是 911 车漆在画笔里被硬编码黑色、
///   忽略 bodyColor；回放改用 replayBodyColor 强制覆盖成红色。
/// - 验证：911 回放画笔车身红色像素显著多于默认 911；地图车库语义不变；
///   三条回放路径（卫星 / 跟随运镜 / 全览）统一走红车画笔。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drive_track/models.dart';
import 'package:drive_track/vehicle_markers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _render(VehicleMarkerPainter p, double s) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder, Offset.zero & Size(s, s));
  p.paint(canvas, Size(s, s));
  return recorder.endRecording().toImage(s.toInt(), s.toInt());
}

Future<List<int>> _rgba(ui.Image img) async {
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return data!.buffer.asUint8List();
}

/// 统计车体区域（中央）里“偏红”像素：r 明显大于 g、b。
int _redPixels(List<int> px, int n) {
  var red = 0;
  for (var y = (n * 0.15).round(); y < (n * 0.85).round(); y++) {
    for (var x = (n * 0.2).round(); x < (n * 0.8).round(); x++) {
      final i = (y * n + x) * 4;
      if (px[i + 3] == 0) continue;
      final r = px[i], g = px[i + 1], b = px[i + 2];
      if (r > 90 && r > g * 1.6 && r > b * 1.6) red++;
    }
  }
  return red;
}

void main() {
  group('回放小红车画笔', () {
    test('911 回放覆盖后车身偏红，默认 911 仍是深色车漆', () async {
      const n = 48;
      final default911 = VehicleMarkerPainter(
        mode: TripMode.car,
        styleKey: 'porsche911',
      );
      final replayRed = replayVehicleMarkerPainter(
        mode: TripMode.car,
        styleKey: 'porsche911',
      );
      final pxDefault = await _rgba(await _render(default911, n.toDouble()));
      final pxRed = await _rgba(await _render(replayRed, n.toDouble()));
      final redDefault = _redPixels(pxDefault, n);
      final redReplay = _redPixels(pxRed, n);

      expect(
        redReplay,
        greaterThan(redDefault),
        reason: '回放覆盖后红色车身像素应明显多于默认黑色 911',
      );
      expect(redReplay, greaterThan(80), reason: '红车要在 48px 下清晰可见');
    });

    test('红色覆盖色常量是 F1 红', () {
      expect(kReplayVehicleRed, const Color(0xFFE10600));
    });

    test('各车型回放画笔都能渲染（car / kart / moto / bike）', () {
      for (final e in [
        (TripMode.car, 'porsche911'),
        (TripMode.car, 'ferrari488Pista'),
        (TripMode.kart, 'sport'),
        (TripMode.moto, 'ducati'),
        (TripMode.bike, 'road'),
      ]) {
        final p = replayVehicleMarkerPainter(
          mode: e.$1,
          styleKey: e.$2,
          headingDeg: 37,
        );
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder, Offset.zero & const Size(52, 52));
        p.paint(canvas, const Size(52, 52));
        recorder.endRecording();
      }
    });

    test('尾后视角渲染不抛错（跟随运镜路径）', () {
      final p = replayVehicleMarkerPainter(
        mode: TripMode.car,
        styleKey: 'porsche911',
        viewFromRear: true,
        viewYawDeg: 12,
      );
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, Offset.zero & const Size(58, 58));
      p.paint(canvas, const Size(58, 58));
      recorder.endRecording();
    });
  });

  group('源码契约：三条回放路径统一红车画笔', () {
    String src(String rel) => File(rel).readAsStringSync();

    test('卫星回放用 replayVehicleMarkerPainter 且不再单独判 car', () {
      final s = src('lib/satellite_replay.dart');
      expect(s, contains('replayVehicleMarkerPainter('));
      expect(s, isNot(contains('bodyColor: vehicleMode == TripMode.car')));
    });

    test('跟随运镜与全览两条路径都用红车画笔、不再画蓝箭头', () {
      final s = src('lib/replay_3d.dart');
      // 两处调用：_ChasePainter 与 _ReplayOverlayPainter。
      expect(
        'replayVehicleMarkerPainter('.allMatches(s).length,
        greaterThanOrEqualTo(2),
      );
      expect(s, isNot(contains('Color(0xFF0A84FF)')));
      expect(s, isNot(contains('recordingMapArrowVertices')));
    });

    test('地图车库语义不变：不传覆盖色时 911 仍固定黑漆', () {
      final s = src('lib/vehicle_markers.dart');
      expect(s, contains("'911' => const Color(0xFF262B31)"));
      expect(s, contains("'pista' => const Color(0xFFD40808)"));
      // 覆盖只在显式传 replayBodyColor 时生效。
      expect(s, contains('final base = replayBodyColor ??'));
    });
  });
}
