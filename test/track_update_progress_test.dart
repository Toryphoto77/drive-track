/// 赛道资源更新下载进度测试：
/// 每条包（含成功、跳过、失败）都推进一次进度回调，UI 据此显示「第 N/M 个」。

import 'dart:convert';
import 'dart:io';

import 'package:drive_track/track_library.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    tmp = await Directory.systemTemp.createTemp('track_update_progress_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('drivetrack/native'), (
          call,
        ) async {
          if (call.method == 'getFilesDir') return tmp.path;
          return null;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('drivetrack/native'), null);
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Map<String, dynamic> pkgJson(String id, int version) => {
    'id': id,
    'nameCn': '赛道 $id',
    'nameEn': 'Track $id',
    'region': '中国',
    'version': version,
    'source': 'community',
    'sourceDetail': 'test',
    'verification': 'pending',
    'verificationNote': '',
    'centerline': [
      {'lat': 31.0, 'lon': 121.0},
      {'lat': 31.1, 'lon': 121.1},
      {'lat': 31.0, 'lon': 121.0},
    ],
    'lengthM': 1000,
    'publishedLengthM': null,
    'corners': [],
    'cornerSource': null,
    'sectorPoints': [],
    'sectorNote': '',
    'gantry': null,
    'start': {'lat': 31.0, 'lon': 121.0},
    'finish': {'lat': 31.0, 'lon': 121.0},
    'startNote': '',
    'userModified': false,
    'isUserTrack': false,
  };

  List<PackageUpdate> updates(List<String> ids) => [
    for (final id in ids)
      PackageUpdate(
        id: id,
        nameCn: '赛道 $id',
        localVersion: -1,
        remoteVersion: 1,
        url: 'https://example.com/$id.json',
        isNew: true,
      ),
  ];

  test('下载成功：每条都推进进度，最终 done==total', () async {
    final progress = <(int, int)>[];
    final ids = ['a', 'b', 'c'];
    Future<String> fake(Uri uri) async {
      final id = uri.pathSegments.last.replaceFirst('.json', '');
      return jsonEncode(pkgJson(id, 1));
    }

    final result = await TrackLibraryService.instance.applyUpdates(
      updates: updates(ids),
      manifestDataVersion: 'V9.9.9',
      fetcher: fake,
      onProgress: (done, total) => progress.add((done, total)),
    );

    expect(result.appliedIds, unorderedEquals(ids));
    expect(progress.length, 3);
    expect(progress.map((e) => e.$1).toList(), [1, 2, 3]);
    expect(progress.every((e) => e.$2 == 3), isTrue);
  });

  test('下载失败也推进进度，不卡在中间', () async {
    final progress = <(int, int)>[];
    Future<String> fake(Uri uri) async {
      if (uri.path.contains('bad')) throw Exception('network down');
      final id = uri.pathSegments.last.replaceFirst('.json', '');
      return jsonEncode(pkgJson(id, 1));
    }

    final result = await TrackLibraryService.instance.applyUpdates(
      updates: updates(['ok1', 'bad', 'ok2']),
      manifestDataVersion: 'V9.9.9',
      fetcher: fake,
      onProgress: (done, total) => progress.add((done, total)),
    );

    expect(result.appliedIds, unorderedEquals(['ok1', 'ok2']));
    expect(result.skippedReasons.containsKey('bad'), isTrue);
    expect(progress.map((e) => e.$1).toList(), [1, 2, 3]);
  });

  test('不传 onProgress 时行为不变（向后兼容）', () async {
    Future<String> fake(Uri uri) async {
      final id = uri.pathSegments.last.replaceFirst('.json', '');
      return jsonEncode(pkgJson(id, 1));
    }

    final result = await TrackLibraryService.instance.applyUpdates(
      updates: updates(['x']),
      manifestDataVersion: 'V9.9.9',
      fetcher: fake,
    );

    expect(result.appliedIds, ['x']);
  });
}
