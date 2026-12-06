/// MapLibre 离线矢量地图（离线地图第二步）。
///
/// 在线栅格（高德 / 谷歌）保留不动：本文件只提供“离线矢量”这一可选渲染
/// 后端，用于行程结束后的详情页。用户在「地图资源」页用 MapLibre 的
/// OfflineManager 下载当前视图对应的区域（样式、矢量瓦片、字体、雪碧图
/// 一并进本地数据库），下载完成后同一份 style 在详情页直接从本地读取，
/// 不再依赖在线瓦片请求。
library;

import 'crash_log.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'track_timing.dart';
import 'native.dart';

/// 默认样式：OpenFreeMap Liberty（OSM 矢量瓦片，免 Key）。
/// 可在「地图资源」页改成自建样式地址；不写死用户不可见的私有服务。
const String kDefaultOfflineVectorStyle =
    'https://tiles.openfreemap.org/styles/liberty';

/// 离线矢量地图设置（本机持久化）。
class OfflineVectorSettings extends ChangeNotifier {
  static const String _fileName = 'offline_vector_map.json';

  bool _enabled = false;
  String _styleUrl = kDefaultOfflineVectorStyle;
  bool _loaded = false;
  bool _loading = false;

  bool get enabled => _enabled;
  String get styleUrl => _styleUrl;
  bool get loaded => _loaded;

  Future<void> load() async {
    if (_loaded || _loading) return;
    _loading = true;
    try {
      final f = File('${await Native.getFilesDir()}/$_fileName');
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        _enabled = j['enabled'] == true;
        final url = (j['styleUrl'] as String?)?.trim();
        if (url != null && isValidStyleUrl(url)) _styleUrl = url;
      }
    } catch (_) {
      // 读盘失败回落默认：关闭 + 默认样式。
    }
    _loaded = true;
    _loading = false;
    notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    _loaded = true;
    notifyListeners();
    await _save();
  }

  Future<void> setStyleUrl(String value) async {
    final url = value.trim();
    if (!isValidStyleUrl(url) || url == _styleUrl) return;
    _styleUrl = url;
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    try {
      final f = File('${await Native.getFilesDir()}/$_fileName');
      await f.writeAsString(
        jsonEncode({'enabled': _enabled, 'styleUrl': _styleUrl}),
      );
    } catch (_) {
      // 写盘失败不阻塞；本次会话内仍然生效。
    }
  }

  @visibleForTesting
  void resetForTest() {
    _enabled = false;
    _styleUrl = kDefaultOfflineVectorStyle;
    _loaded = false;
    _loading = false;
  }
}

/// 样式地址只接受 http / https 的完整 URL。
bool isValidStyleUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// 全局单例：设置页写、详情页读。
final OfflineVectorSettings offlineVectorSettings = OfflineVectorSettings();

/// 一个已下载 / 下载中的离线区域（UI 用快照）。
class OfflineVectorRegion {
  final int id;
  final String name;
  final LatLngBounds bounds;
  final double minZoom;
  final double maxZoom;
  final bool complete;
  final int bytes;
  final double progress;
  final int completedResources;
  final int requiredResources;

  const OfflineVectorRegion({
    required this.id,
    required this.name,
    required this.bounds,
    required this.minZoom,
    required this.maxZoom,
    required this.complete,
    required this.bytes,
    required this.progress,
    required this.completedResources,
    required this.requiredResources,
  });

  bool covers(double lat, double lon) => bounds.contains(LatLng(lat, lon));
}

/// 离线区域后端：默认走 maplibre_gl 的平台通道，测试可注入假实现。
abstract class OfflineVectorBackend {
  Future<List<OfflineRegion>> listRegions();
  Future<OfflineRegionStatus> status(int id);
  Future<OfflineRegion> download(
    OfflineRegionDefinition definition, {
    Map<String, dynamic> metadata,
    Function(DownloadRegionStatus event)? onEvent,
  });
  Future<void> pause(int id);
  Future<void> resume(int id);
  Future<void> delete(int id);
}

class _MapLibreBackend implements OfflineVectorBackend {
  const _MapLibreBackend();

  @override
  Future<List<OfflineRegion>> listRegions() => getListOfRegions();

  @override
  Future<OfflineRegionStatus> status(int id) => getOfflineRegionStatus(id);

  @override
  Future<OfflineRegion> download(
    OfflineRegionDefinition definition, {
    Map<String, dynamic> metadata = const {},
    Function(DownloadRegionStatus event)? onEvent,
  }) => downloadOfflineRegion(definition, metadata: metadata, onEvent: onEvent);

  @override
  Future<void> pause(int id) => pauseOfflineRegionDownload(id);

  @override
  Future<void> resume(int id) => resumeOfflineRegionDownload(id);

  @override
  Future<void> delete(int id) => deleteOfflineRegion(id);
}

/// 离线矢量区域管理。
class OfflineVectorService {
  OfflineVectorService._();

  static final OfflineVectorService instance = OfflineVectorService._();

  @visibleForTesting
  OfflineVectorBackend backend = const _MapLibreBackend();

  /// 读取全部区域并补上下载状态。单个区域状态失败不影响其它区域。
  Future<List<OfflineVectorRegion>> list() async {
    final regions = await backend.listRegions();
    final out = <OfflineVectorRegion>[];
    for (final r in regions) {
      OfflineRegionStatus? st;
      try {
        st = await backend.status(r.id);
      } catch (e, st) { CrashLog.ignore(e, st); }
      final meta = r.metadata;
      out.add(
        OfflineVectorRegion(
          id: r.id,
          name: (meta['name'] as String?)?.trim().isNotEmpty == true
              ? meta['name'] as String
              : '离线区域 ${r.id}',
          bounds: r.definition.bounds,
          minZoom: r.definition.minZoom,
          maxZoom: r.definition.maxZoom,
          complete: st?.isComplete ?? meta['complete'] == true,
          bytes: st?.completedResourceSize ?? 0,
          progress: st?.downloadProgress ?? (meta['complete'] == true ? 1 : 0),
          completedResources: st?.completedResourceCount ?? 0,
          requiredResources: st?.requiredResourceCount ?? 0,
        ),
      );
    }
    out.sort((a, b) => b.id.compareTo(a.id));
    return out;
  }

  /// 下载一块区域；[onProgress] 汇总为 0–1。
  Future<OfflineVectorRegion> download({
    required LatLngBounds bounds,
    required double minZoom,
    required double maxZoom,
    required String name,
    required String styleUrl,
    void Function(double progress, int downloadedBytes)? onProgress,
  }) async {
    final definition = OfflineRegionDefinition(
      bounds: bounds,
      mapStyleUrl: styleUrl,
      minZoom: minZoom,
      maxZoom: maxZoom,
      includeIdeographs: true,
    );
    var lastBytes = 0;
    var lastProgress = 0.0;
    final region = await backend.download(
      definition,
      metadata: {
        'name': name,
        'createdAt': DateTime.now().millisecondsSinceEpoch,
      },
      onEvent: (event) {
        if (event is InProgress) {
          lastProgress = event.progress;
          lastBytes = event.completedResourceSize;
          onProgress?.call(lastProgress, lastBytes);
        } else if (event is Success) {
          lastProgress = 1;
          onProgress?.call(1, lastBytes);
        }
      },
    );
    return OfflineVectorRegion(
      id: region.id,
      name: name,
      bounds: bounds,
      minZoom: minZoom,
      maxZoom: maxZoom,
      complete: false,
      bytes: lastBytes,
      progress: lastProgress,
      completedResources: 0,
      requiredResources: 0,
    );
  }

  Future<void> pause(int id) => backend.pause(id);
  Future<void> resume(int id) => backend.resume(id);
  Future<void> delete(int id) => backend.delete(id);
}

/// 行程详情页的离线矢量地图。
///
/// 轨迹、起终点都以 GeoJSON 叠加在 MapLibre 上；样式加载失败时只显示
/// 深色占位，不伪造地图内容。
class OfflineVectorMapView extends StatefulWidget {
  const OfflineVectorMapView({
    super.key,
    required this.points,
    required this.height,
    this.styleUrl = kDefaultOfflineVectorStyle,
    this.accentColor = const Color(0xFFE10600),
  });

  final List<GeoPoint> points;
  final double height;
  final String styleUrl;
  final Color accentColor;

  @override
  State<OfflineVectorMapView> createState() => _OfflineVectorMapViewState();
}

class _OfflineVectorMapViewState extends State<OfflineVectorMapView> {
  MapLibreMapController? _controller;
  bool _routeAdded = false;

  LatLngBounds? get _bounds {
    if (widget.points.isEmpty) return null;
    var minLat = double.infinity;
    var maxLat = -double.infinity;
    var minLon = double.infinity;
    var maxLon = -double.infinity;
    for (final p in widget.points) {
      if (!p.lat.isFinite || !p.lon.isFinite) continue;
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lon < minLon) minLon = p.lon;
      if (p.lon > maxLon) maxLon = p.lon;
    }
    if (!minLat.isFinite || minLat > maxLat) return null;
    // 单点行程给一个可读的最小范围，避免 MapLibre 断言失败。
    final dLat = (maxLat - minLat).abs() < 1e-5 ? 0.002 : 0.0;
    final dLon = (maxLon - minLon).abs() < 1e-5 ? 0.002 : 0.0;
    return LatLngBounds(
      southwest: LatLng(minLat - dLat, minLon - dLon),
      northeast: LatLng(maxLat + dLat, maxLon + dLon),
    );
  }

  Future<void> _ensureRoute() async {
    final c = _controller;
    if (c == null || _routeAdded) return;
    _routeAdded = true;
    try {
      final coords = [
        for (final p in widget.points)
          if (p.lat.isFinite && p.lon.isFinite) [p.lon, p.lat],
      ];
      if (coords.length >= 2) {
        await c.addGeoJsonSource('drivetrack_route', {
          'type': 'Feature',
          'properties': <String, dynamic>{},
          'geometry': {'type': 'LineString', 'coordinates': coords},
        });
        await c.addLineLayer(
          'drivetrack_route',
          'drivetrack_route_line',
          LineLayerProperties(
            lineColor:
                '#${widget.accentColor.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}',
            lineWidth: 4,
            lineOpacity: 0.95,
          ),
        );
      }
      final ends = <Map<String, dynamic>>[];
      if (widget.points.isNotEmpty) {
        final first = widget.points.first;
        final last = widget.points.last;
        ends.add({
          'type': 'Feature',
          'properties': {'kind': 'start'},
          'geometry': {
            'type': 'Point',
            'coordinates': [first.lon, first.lat],
          },
        });
        if (widget.points.length > 1) {
          ends.add({
            'type': 'Feature',
            'properties': {'kind': 'end'},
            'geometry': {
              'type': 'Point',
              'coordinates': [last.lon, last.lat],
            },
          });
        }
      }
      if (ends.isNotEmpty) {
        await c.addGeoJsonSource('drivetrack_ends', {
          'type': 'FeatureCollection',
          'features': ends,
        });
        await c.addCircleLayer(
          'drivetrack_ends',
          'drivetrack_ends_circle',
          CircleLayerProperties(
            circleRadius: 6,
            circleColor: [
              'match',
              ['get', 'kind'],
              'start',
              '#22C55E',
              '#EF4444',
            ],
            circleStrokeColor: '#FFFFFF',
            circleStrokeWidth: 2,
          ),
        );
      }
    } catch (_) {
      // 样式未就绪 / 平台不支持：保留底图，不抛异常。
    }
  }

  @override
  Widget build(BuildContext context) {
    final bounds = _bounds;
    if (bounds == null) {
      return SizedBox(
        height: widget.height,
        child: ColoredBox(
          color: Color(0xFF0A0F1E),
          child: Center(
            child: Text('暂无轨迹', style: TextStyle(color: Colors.white38)),
          ),
        ),
      );
    }
    return SizedBox(
      height: widget.height,
      child: Stack(
        children: [
          MapLibreMap(
            styleString: widget.styleUrl,
            // 详情页外层是可滚动列表，需显式让地图赢得手势竞争，
            // 否则单指拖动会被列表抢走，表现为地图拖不动。
            gestureRecognizers: {
              Factory<OneSequenceGestureRecognizer>(
                () => EagerGestureRecognizer(),
              ),
            },
            initialCameraPosition: CameraPosition(
              target: LatLng(
                (bounds.southwest.latitude + bounds.northeast.latitude) / 2,
                (bounds.southwest.longitude + bounds.northeast.longitude) / 2,
              ),
              zoom: 12,
            ),
            onMapCreated: (controller) {
              _controller = controller;
              unawaited(_ensureRoute());
            },
            onStyleLoadedCallback: () {
              _routeAdded = false;
              unawaited(_ensureRoute());
            },
          ),
          const Positioned(
            left: 8,
            bottom: 6,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Color(0x99000000),
                  borderRadius: BorderRadius.all(Radius.circular(4)),
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    '© OpenStreetMap · MapLibre',
                    style: TextStyle(color: Colors.white70, fontSize: 9),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
