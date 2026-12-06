import 'package:drive_track/offline_vector_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

class _FakeBackend implements OfflineVectorBackend {
  _FakeBackend(this.regions, this.statuses);

  final List<OfflineRegion> regions;
  final Map<int, OfflineRegionStatus> statuses;
  final List<int> deleted = [];
  final List<int> paused = [];
  final List<int> resumed = [];

  @override
  Future<List<OfflineRegion>> listRegions() async => regions;

  @override
  Future<OfflineRegionStatus> status(int id) async => statuses[id]!;

  @override
  Future<OfflineRegion> download(
    OfflineRegionDefinition definition, {
    Map<String, dynamic> metadata = const {},
    Function(DownloadRegionStatus event)? onEvent,
  }) async {
    onEvent?.call(InProgress(0.5, completedResourceSize: 128));
    onEvent?.call(Success());
    return OfflineRegion(id: 99, definition: definition, metadata: metadata);
  }

  @override
  Future<void> pause(int id) async => paused.add(id);

  @override
  Future<void> resume(int id) async => resumed.add(id);

  @override
  Future<void> delete(int id) async => deleted.add(id);
}

OfflineRegion _region(int id, {String? name, bool complete = false}) =>
    OfflineRegion(
      id: id,
      definition: OfflineRegionDefinition(
        bounds: LatLngBounds(
          southwest: const LatLng(31.20, 121.45),
          northeast: const LatLng(31.26, 121.52),
        ),
        mapStyleUrl: kDefaultOfflineVectorStyle,
        minZoom: 10,
        maxZoom: 15,
      ),
      metadata: {
        if (name != null) 'name': name,
        if (complete) 'complete': true,
      },
    );

void main() {
  test('样式地址只接受 http/https 且带主机', () {
    expect(
      isValidStyleUrl('https://tiles.openfreemap.org/styles/liberty'),
      isTrue,
    );
    expect(isValidStyleUrl('http://127.0.0.1:8080/style.json'), isTrue);
    expect(isValidStyleUrl('assets/style.json'), isFalse);
    expect(isValidStyleUrl('ftp://example.com/style.json'), isFalse);
    expect(isValidStyleUrl(''), isFalse);
  });

  test('区域快照：名称回退、进度与覆盖判断', () async {
    final service = OfflineVectorService.instance;
    final original = service.backend;
    addTearDown(() => service.backend = original);
    service.backend = _FakeBackend(
      [_region(2, name: '上海卡丁场', complete: true), _region(1)],
      {
        2: const OfflineRegionStatus(
          completedResourceCount: 10,
          requiredResourceCount: 10,
          completedResourceSize: 2048,
          isComplete: true,
          downloadProgress: 1,
        ),
        1: const OfflineRegionStatus(
          completedResourceCount: 3,
          requiredResourceCount: 10,
          completedResourceSize: 512,
          isComplete: false,
          downloadProgress: 0.3,
        ),
      },
    );

    final list = await service.list();
    expect(list.length, 2);
    expect(list.first.id, 2);
    expect(list.first.name, '上海卡丁场');
    expect(list.first.complete, isTrue);
    expect(list.first.bytes, 2048);
    expect(list.last.name, contains('离线区域'));
    expect(list.last.progress, closeTo(0.3, 1e-9));
    expect(list.first.covers(31.23, 121.48), isTrue);
    expect(list.first.covers(30.0, 120.0), isFalse);
  });

  test('下载事件汇总为进度，并透传暂停 / 继续 / 删除', () async {
    final service = OfflineVectorService.instance;
    final original = service.backend;
    addTearDown(() => service.backend = original);
    final fake = _FakeBackend(const [], const {});
    service.backend = fake;

    final progresses = <double>[];
    final region = await service.download(
      bounds: LatLngBounds(
        southwest: const LatLng(31.20, 121.45),
        northeast: const LatLng(31.26, 121.52),
      ),
      minZoom: 10,
      maxZoom: 15,
      name: '测试区域',
      styleUrl: kDefaultOfflineVectorStyle,
      onProgress: (p, _) => progresses.add(p),
    );
    expect(region.id, 99);
    expect(progresses, isNotEmpty);
    expect(progresses.last, 1.0);

    await service.pause(99);
    await service.resume(99);
    await service.delete(99);
    expect(fake.paused, [99]);
    expect(fake.resumed, [99]);
    expect(fake.deleted, [99]);
  });
}
