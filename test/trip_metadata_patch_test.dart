/// 元数据 patch / 大文件 compute 编解码 / 导出 compute 回归测试。
///
/// 覆盖：
/// - 只 patch 元数据时轨迹 sidecar 不被重写（mtime + 字节都未变）；
/// - patch 后 pointsFile / pointCount 保留，轨迹点仍可完整 load；
/// - 小行程仍内联，patch 后 points 原样保留；
/// - compute 导出任务与 Store.toGpx/toCsv/toVbo 同步结果逐字节一致。
import 'dart:convert';
import 'dart:io';

import 'package:drive_track/models.dart';
import 'package:drive_track/store.dart';
import 'package:drive_track/track_timing.dart';
import 'package:drive_track/trip_export_tasks.dart';
import 'package:drive_track/trip_storage.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

List<TrackPoint> line(int n, {int t0 = 1_000_000}) => List.generate(
  n,
  (i) => TrackPoint(
    timeMs: t0 + 1000 * i,
    lat: 31.2 + i * 0.0005,
    lon: 121.4,
    alt: 10,
    speed: 15,
    bearing: 0,
    hAcc: 3,
    vAcc: 3,
    speedAcc: 1,
    provider: 'gps',
    longG: 0,
    latG: 0,
    vertG: 0,
    pitch: 0,
    roll: 0,
    heading: 0,
    pressureHpa: 0,
    calibrated: true,
  ),
);

Trip bigTrip(int n) => Trip(
  id: 'big-patch',
  mode: TripMode.car,
  startMs: 1,
  endMs: 2,
  points: line(n),
  events: const [],
  score: 0,
  subScores: const {},
  scoreReasons: const [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late Store store;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('trip_patch_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('drivetrack/native'), (
          c,
        ) async {
          if (c.method == 'getFilesDir' || c.method == 'getCacheDir') {
            return tmp.path;
          }
          return null;
        });
    store = Store();
    await store.init();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('drivetrack/native'),
          null,
        );
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('patch 元数据不重写轨迹 sidecar，points 仍可完整 load', () async {
    final trip = bigTrip(kTripPointsSidecarThreshold + 100);
    await encodeTripForDisk(tmp.path, trip);
    final side = File(tripPointsPath(tmp.path, trip.id));
    expect(await side.exists(), isTrue);
    final beforeBytes = await side.readAsBytes();
    // 人为回拨 mtime：若 patch 重写 sidecar，mtime 一定变化。
    await side.setLastModified(DateTime(2020, 1, 1));
    final beforeMtime = await side.lastModified();
    final mainPath = tripJsonPath(tmp.path, trip.id);
    final beforeMain =
        jsonDecode(await File(mainPath).readAsString()) as Map<String, dynamic>;
    expect(beforeMain['pointsFile'], 'trip_${trip.id}.points.ndjson');
    expect(beforeMain['pointCount'], trip.points.length);

    await store.updateTripSocial(trip.id, isPublic: true, toggleLike: true);
    await store.updateTripEnrichment(
      trip.id,
      correctionStatus: 'done',
      correctedPoints: const [(31.2, 121.4)],
      startPlace: 'A',
      endPlace: 'B',
    );
    await store.updateTripVideoPaths(trip.id, const ['/videos/a.mp4']);

    // sidecar 既没被重写（mtime），内容也逐字节未变。
    expect(await side.lastModified(), beforeMtime);
    expect(await side.readAsBytes(), beforeBytes);

    final after =
        jsonDecode(await File(mainPath).readAsString()) as Map<String, dynamic>;
    expect(after['pointsFile'], beforeMain['pointsFile']);
    expect(after['pointCount'], beforeMain['pointCount']);
    expect(after['points'], isEmpty);
    expect(after['pub'], isTrue);
    expect(after['likes'], 1);
    expect(after['liked'], isTrue);
    expect(after['corrStatus'], 'done');
    expect(after['corrPts'], [
      [31.2, 121.4],
    ]);
    expect(after['startPlace'], 'A');
    expect(after['endPlace'], 'B');
    expect(after['videos'], ['/videos/a.mp4']);

    final loaded = await store.loadTrip(trip.id);
    expect(loaded, isNotNull);
    expect(loaded!.points, hasLength(trip.points.length));
    expect(loaded.points.first.lat, trip.points.first.lat);
    expect(loaded.points.last.lat, trip.points.last.lat);
    expect(loaded.isPublic, isTrue);
    expect(loaded.liked, isTrue);
    expect(loaded.correctionStatus, 'done');
    expect(loaded.videoPaths, ['/videos/a.mp4']);
  });

  test('小行程内联 points 在 patch 后原样保留', () async {
    final trip = await store.saveTrip(TripMode.car, 0, 60000, line(50));
    await store.updateTripSocial(trip.id, isPublic: true);

    final mainPath = tripJsonPath(tmp.path, trip.id);
    final j = jsonDecode(await File(mainPath).readAsString()) as Map;
    expect((j['points'] as List), hasLength(50));
    expect(j['pointsFile'], isNull);
    expect(await File(tripPointsPath(tmp.path, trip.id)).exists(), isFalse);

    final loaded = await store.loadTrip(trip.id);
    expect(loaded!.points, hasLength(50));
    expect(loaded.isPublic, isTrue);
  });

  test('compute 导出任务与同步旧实现逐字节一致', () async {
    final laps = [
      Lap(
        number: 1,
        startMs: 100000,
        endMs: 200000,
        durationMs: 100000,
        pausedMs: 0,
        dwellNotCounted: false,
        sectorsMs: const [30000, 30000, 40000],
      ).toJson(),
    ];
    final trip = Trip(
      id: 'export-1',
      mode: TripMode.car,
      startMs: 100000,
      endMs: 200000,
      points: line(30),
      events: const [],
      score: 0,
      subScores: const {},
      scoreReasons: const [],
      isPublic: true,
      isTrackMode: true,
      lapsJson: laps,
    );
    final local = Store();
    const startFinish = GeoPoint(31.0, 121.0);
    const sectors = [GeoPoint(31.005, 121.005), GeoPoint(31.008, 121.008)];
    final tripJson = trip.toJson();

    for (final trimmed in [true, false]) {
      final gpxOld = local.toGpx(
        trip,
        trimmed: trimmed,
        startFinish: startFinish,
        sectorPoints: sectors,
      );
      final gpxNew = await compute(exportGpxTask, <String, Object?>{
        'trip': tripJson,
        'trimmed': trimmed,
        'startFinish': [startFinish.lat, startFinish.lon],
        'sectorPoints': sectors.map((p) => [p.lat, p.lon]).toList(),
      });
      expect(gpxNew, gpxOld);
    }

    for (final hasSectorPoints in [true, false, null]) {
      final csvOld = local.toCsv(
        trip,
        trimmed: false,
        hasSectorPoints: hasSectorPoints,
      );
      final csvNew = await compute(exportCsvTask, <String, Object?>{
        'trip': tripJson,
        'trimmed': false,
        'hasSectorPoints': hasSectorPoints,
      });
      expect(csvNew, csvOld);
    }

    final lapsOld = local.toLapsCsv(trip, hasSectorPoints: true);
    final lapsNew = await compute(exportLapsCsvTask, <String, Object?>{
      'trip': tripJson,
      'hasSectorPoints': true,
    });
    expect(lapsNew, lapsOld);

    final vboOld = local.toVbo(trip, trimmed: false);
    final vboNew = await compute(exportVboTask, <String, Object?>{
      'trip': tripJson,
      'trimmed': false,
    });
    expect(vboNew, vboOld);
  });
}
