import 'crash_log.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'admin_region_picker_page.dart';
import 'admin_region_service.dart';
import 'amap_service.dart';
import 'app_bar_style.dart';
import 'app_locale.dart';
import 'card_style.dart';
import 'dt_page_route.dart';
import 'manual_map_picker_page.dart';
import 'map_tile_cache.dart';
import 'map_tile_source.dart';
import 'offline_vector_map.dart';
import 'store.dart';

/// 地图资源页：按省 / 市 / 区县缓存离线矢量包与栅格瓦片。
///
/// 入口保留在「设置 → 地图源」里；高德 / 谷歌在线源不受影响，用户仍可
/// 随时切回。行程详情页只在「离线矢量地图」开启时改用 MapLibre 渲染。
class MapResourcesPage extends StatefulWidget {
  const MapResourcesPage({super.key});

  @override
  State<MapResourcesPage> createState() => _MapResourcesPageState();
}

class _MapResourcesPageState extends State<MapResourcesPage> {
  final OfflineVectorSettings _settings = offlineVectorSettings;
  final MapTileCache _cache = MapTileCache.instance;

  List<OfflineVectorRegion> _regions = const [];
  bool _loadingRegions = false;
  String? _regionError;

  double _maxZoom = 15;
  bool _downloadingVector = false;
  double _vectorProgress = 0;
  String _vectorStatus = '';
  int? _activeRegionId;

  int _cacheBytes = 0;
  bool _downloadingRaster = false;
  double _rasterProgress = 0;
  String _rasterStatus = '';
  bool _cancelRaster = false;

  @override
  void initState() {
    super.initState();
    _settings.addListener(_onSettingsChanged);
    unawaited(_settings.load());
    unawaited(_refreshRegions());
    unawaited(_refreshCacheSize());
  }

  @override
  void dispose() {
    _settings.removeListener(_onSettingsChanged);
    super.dispose();
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshRegions() async {
    if (mounted) setState(() => _loadingRegions = true);
    try {
      final regions = await OfflineVectorService.instance.list();
      if (!mounted) return;
      setState(() {
        _regions = regions;
        _regionError = null;
        _loadingRegions = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingRegions = false;
        _regionError = e.toString();
      });
    }
  }

  Future<void> _refreshCacheSize() async {
    final bytes = await _cache.sizeBytes();
    if (mounted) setState(() => _cacheBytes = bytes);
  }

  Future<void> _editStyleUrl() async {
    final s = S.of(context);
    final controller = TextEditingController(text: _settings.styleUrl);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.t('矢量样式地址', 'Vector style URL')),
        content: TextField(
          controller: controller,
          maxLines: 2,
          decoration: InputDecoration(
            hintText: kDefaultOfflineVectorStyle,
            helperText: s.t(
              '需为 http/https 的 style.json；下载与渲染都用这一份',
              'Must be an http/https style.json used for download and render',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () {
              final v = controller.text.trim();
              if (!isValidStyleUrl(v)) return;
              Navigator.pop(context, v);
            },
            child: Text(s.t('保存', 'Save')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null) await _settings.setStyleUrl(result);
  }

  Future<AdminRegion?> _pickAdminRegion() {
    return Navigator.of(context).push<AdminRegion>(
      DtPageRoute(builder: (_) => const AdminRegionPickerPage()),
    );
  }

  Future<void> _downloadAdminVector() async {
    if (_downloadingVector) return;
    final region = await _pickAdminRegion();
    if (region == null || !mounted) return;
    final b = region.wgsBounds;
    await _startVectorDownload(
      LatLngBounds(
        southwest: LatLng(b.south, b.west),
        northeast: LatLng(b.north, b.east),
      ),
      region.name,
      autoFit: true,
    );
  }

  Future<void> _downloadAdminRaster() async {
    if (_downloadingRaster) return;
    final region = await _pickAdminRegion();
    if (region == null || !mounted) return;
    final source = mapTileSourceStore.source;
    final bounds = source.usesGcj ? region.gcjBounds : region.wgsBounds;
    await _downloadRasterBounds(bounds, region.name, autoFit: true);
  }

  Future<void> _openManualPicker() async {
    if (_downloadingVector) return;
    final bounds = await Navigator.of(context).push<LatLngBounds>(
      DtPageRoute(
        builder: (_) => ManualMapPickerPage(styleUrl: _settings.styleUrl),
      ),
    );
    if (bounds == null || !mounted) return;
    await _startVectorDownload(bounds, null);
  }

  /// 下载最近一次行程的矢量离线包，供行程详情页直接使用。
  Future<void> _downloadLatestTripVector() async {
    if (_downloadingVector) return;
    final s = S.of(context);
    setState(() {
      _downloadingVector = true;
      _vectorProgress = 0;
      _vectorStatus = s.t('正在读取最近行程…', 'Reading the latest trip…');
      _activeRegionId = null;
    });
    try {
      final store = Store();
      await store.init();
      final index = await store.loadIndex();
      if (index.isEmpty) {
        if (!mounted) return;
        setState(() {
          _downloadingVector = false;
          _vectorStatus = s.t('暂无行程可下载', 'No trips to download');
        });
        return;
      }
      final trip = await store.loadTrip(index.first.id);
      if (trip == null || trip.points.isEmpty) {
        if (!mounted) return;
        setState(() {
          _downloadingVector = false;
          _vectorStatus = s.t('最近行程没有轨迹点', 'The latest trip has no points');
        });
        return;
      }
      final b = MapBounds.fromPoints(trip.points.map((p) => (p.lat, p.lon)));
      if (!b.isValid) {
        if (!mounted) return;
        setState(() {
          _downloadingVector = false;
          _vectorStatus = s.t('最近行程范围无效', 'Invalid trip bounds');
        });
        return;
      }
      final latLngBounds = LatLngBounds(
        southwest: LatLng(b.south, b.west),
        northeast: LatLng(b.north, b.east),
      );
      await _startVectorDownload(latLngBounds, s.t('最近行程', 'Latest trip'));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingVector = false;
        _activeRegionId = null;
        _vectorStatus = s.t('下载失败：$e', 'Download failed: $e');
      });
    }
  }

  /// 按当前选择自动降低层级，直到瓦片数落入上限（最低 [minZoom]）。
  ({int maxZoom, int tiles}) _fitMaxZoom(
    MapBounds bounds,
    int minZoom,
    int maxZoom,
    int limit,
  ) {
    var z = maxZoom;
    var tiles = _cache.countTiles(bounds, minZoom: minZoom, maxZoom: z);
    while (tiles > limit && z > minZoom) {
      z--;
      tiles = _cache.countTiles(bounds, minZoom: minZoom, maxZoom: z);
    }
    return (maxZoom: z, tiles: tiles);
  }

  Future<void> _startVectorDownload(
    LatLngBounds visible,
    String? customName, {
    bool autoFit = false,
  }) async {
    final s = S.of(context);
    final bounds = MapBounds(
      south: visible.southwest.latitude,
      west: visible.southwest.longitude,
      north: visible.northeast.latitude,
      east: visible.northeast.longitude,
    );
    final requestedMax = _maxZoom.toInt();
    final maxZ = autoFit
        ? _fitMaxZoom(bounds, 10, requestedMax, 20000).maxZoom
        : requestedMax;
    final estimate = _cache.countTiles(bounds, minZoom: 10, maxZoom: maxZ);
    if (estimate > 20000) {
      if (!mounted) return;
      setState(() {
        _downloadingVector = false;
        _activeRegionId = null;
        _vectorStatus = s.t(
          '范围过大（约 $estimate 张瓦片），请改选更小的行政区或放大后重试',
          'Area too large (~$estimate tiles). Pick a smaller area or zoom in',
        );
      });
      return;
    }
    setState(() {
      _downloadingVector = true;
      _vectorProgress = 0;
      _vectorStatus = s.t(
        '准备下载（z10–$maxZ，约 $estimate 张）…',
        'Preparing (z10–$maxZ, ~$estimate tiles)…',
      );
      _activeRegionId = null;
    });
    try {
      final region = await OfflineVectorService.instance.download(
        bounds: visible,
        minZoom: 10,
        maxZoom: maxZ.toDouble(),
        name:
            customName ??
            (s.zh
                ? '离线区域 ${_shortBounds(bounds)}'
                : 'Offline ${_shortBounds(bounds)}'),
        styleUrl: _settings.styleUrl,
        onProgress: (progress, bytes) {
          if (!mounted) return;
          final done = progress >= 1;
          setState(() {
            _vectorProgress = progress.clamp(0.0, 1.0);
            _vectorStatus =
                '${(progress * 100).toStringAsFixed(0)}% · ${_fmtBytes(bytes)}';
            if (done) {
              _downloadingVector = false;
              _activeRegionId = null;
            }
          });
          if (done) unawaited(_refreshRegions());
        },
      );
      if (!mounted) return;
      setState(() {
        if (_downloadingVector) {
          _activeRegionId = region.id;
          _vectorStatus = s.t(
            '下载已开始，可离开本页',
            'Download started; you can leave this page',
          );
        }
      });
      unawaited(_refreshRegions());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingVector = false;
        _activeRegionId = null;
        _vectorStatus = s.t('下载失败：$e', 'Download failed: $e');
      });
    }
  }

  Future<void> _cancelActiveDownload() async {
    final id = _activeRegionId;
    if (id == null) return;
    try {
      await OfflineVectorService.instance.delete(id);
    } catch (e, st) { CrashLog.ignore(e, st); }
    if (!mounted) return;
    setState(() {
      _activeRegionId = null;
      _downloadingVector = false;
      _vectorProgress = 0;
      _vectorStatus = '已取消';
    });
    unawaited(_refreshRegions());
  }

  Future<void> _deleteRegion(OfflineVectorRegion region) async {
    try {
      await OfflineVectorService.instance.delete(region.id);
    } catch (e, st) { CrashLog.ignore(e, st); }
    await _refreshRegions();
  }

  /// 下载最近一次行程范围的栅格瓦片。
  Future<void> _downloadLatestTripRaster() async {
    if (_downloadingRaster) return;
    final s = S.of(context);
    setState(() {
      _downloadingRaster = true;
      _cancelRaster = false;
      _rasterProgress = 0;
      _rasterStatus = s.t('正在读取最近行程…', 'Reading the latest trip…');
    });
    try {
      final store = Store();
      await store.init();
      final index = await store.loadIndex();
      if (index.isEmpty) {
        if (!mounted) return;
        setState(() {
          _downloadingRaster = false;
          _rasterStatus = s.t('暂无行程可下载', 'No trips to download');
        });
        return;
      }
      final trip = await store.loadTrip(index.first.id);
      if (trip == null || trip.points.isEmpty) {
        if (!mounted) return;
        setState(() {
          _downloadingRaster = false;
          _rasterStatus = s.t('最近行程没有轨迹点', 'The latest trip has no points');
        });
        return;
      }
      final source = mapTileSourceStore.source;
      // 高德瓦片是 GCJ-02：下载范围也要转换，否则离线包会整体偏移。
      final points = source.usesGcj
          ? trip.points.map((p) => wgsToGcjLocal(p.lat, p.lon))
          : trip.points.map((p) => (p.lat, p.lon));
      await _runRasterPrefetch(
        MapBounds.fromPoints(points),
        s.t('最近一次行程', 'the latest trip'),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingRaster = false;
        _rasterStatus = s.t('下载失败：$e', 'Download failed: $e');
      });
    }
  }

  Future<void> _downloadRasterBounds(
    MapBounds bounds,
    String name, {
    bool autoFit = false,
  }) async {
    if (_downloadingRaster) return;
    final s = S.of(context);
    setState(() {
      _downloadingRaster = true;
      _cancelRaster = false;
      _rasterProgress = 0;
      _rasterStatus = s.t('准备缓存「$name」…', 'Preparing $name…');
    });
    try {
      await _runRasterPrefetch(bounds, name, autoFit: autoFit);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingRaster = false;
        _rasterStatus = s.t('下载失败：$e', 'Download failed: $e');
      });
    }
  }

  /// 实际执行栅格预下载；调用前 [_downloadingRaster] 必须已置 true。
  Future<void> _runRasterPrefetch(
    MapBounds bounds,
    String name, {
    bool autoFit = false,
  }) async {
    final s = S.of(context);
    final source = mapTileSourceStore.source;
    final maxZ = autoFit ? _fitMaxZoom(bounds, 12, 16, 20000).maxZoom : 16;
    final total = _cache.countTiles(bounds, minZoom: 12, maxZoom: maxZ);
    if (total > 20000) {
      if (!mounted) return;
      setState(() {
        _downloadingRaster = false;
        _rasterStatus = s.t(
          '「$name」范围过大（约 $total 张），请改选更小的行政区',
          '$name is too large (~$total tiles); pick a smaller area',
        );
      });
      return;
    }
    if (autoFit && maxZ < 16) {
      setState(() {
        _rasterStatus = s.t(
          '范围较大，已按 z12–$maxZ 缓存（约 $total 张）',
          'Large area; caching z12–$maxZ (~$total tiles)',
        );
      });
    }
    final result = await _cache.prefetch(
      bounds: bounds,
      minZoom: 12,
      maxZoom: maxZ,
      source: source,
      isCancelled: () => _cancelRaster,
      onProgress: (p) {
        if (!mounted) return;
        setState(() {
          _rasterProgress = p.ratio;
          _rasterStatus =
              '${p.completed}/${p.total} · ${(p.ratio * 100).toStringAsFixed(0)}%';
        });
      },
    );
    if (!mounted) return;
    setState(() {
      _downloadingRaster = false;
      _rasterStatus = result.cancelled
          ? s.t('已取消，已下载部分保留', 'Cancelled; downloaded tiles kept')
          : s.t(
              '完成（z12–$maxZ）：${result.completed - result.failed}/$total 张，失败 ${result.failed}',
              'Done (z12–$maxZ): ${result.completed - result.failed}/$total, failed ${result.failed}',
            );
    });
    await _refreshCacheSize();
  }

  Future<void> _clearRasterCache() async {
    await _cache.clear();
    await _refreshCacheSize();
    if (mounted) setState(() {});
  }

  String _shortBounds(MapBounds b) =>
      '${b.south.toStringAsFixed(3)},${b.west.toStringAsFixed(3)}';

  String _fmtBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final source = mapTileSourceStore.source;
    final completedRegions = _regions.where((r) => r.complete).length;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(s.t('地图资源', 'Map resources'))),
      body: ListView(
        padding: withAppBarTopInset(
          context,
          const EdgeInsets.fromLTRB(16, 8, 16, 28),
        ),
        children: [
          DriveTrackCard(
            margin: const EdgeInsets.only(bottom: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(Icons.offline_pin_outlined, color: accent),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.t('离线地图', 'Offline maps'),
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            s.t(
                              '按省 / 市 / 区县缓存，断网也能看行程轨迹',
                              'Cache by province, city or district and view trips offline',
                            ),
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Colors.white54,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _statChip(
                      Icons.layers_outlined,
                      s.t(
                        '${_regions.length} 个矢量区域（完成 $completedRegions）',
                        '${_regions.length} vector areas ($completedRegions done)',
                      ),
                      accent,
                    ),
                    _statChip(
                      Icons.storage_outlined,
                      s.t(
                        '栅格缓存 ${_fmtBytes(_cacheBytes)}',
                        'Raster ${_fmtBytes(_cacheBytes)}',
                      ),
                      accent,
                    ),
                  ],
                ),
              ],
            ),
          ),
          _sectionLabel(s.t('离线矢量地图', 'Offline vector map')),
          DriveTrackCard(
            margin: const EdgeInsets.only(bottom: 6),
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                SwitchListTile(
                  value: _settings.enabled,
                  onChanged: (v) => _settings.setEnabled(v),
                  title: Text(
                    s.t(
                      '行程详情页使用离线矢量地图',
                      'Use offline vector map on trip details',
                    ),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    s.t(
                      '下载过的区域断网也能显示；关闭则继续用高德/谷歌在线底图',
                      'Downloaded areas render offline; off keeps AMap/Google online tiles',
                    ),
                    style: const TextStyle(fontSize: 11, color: Colors.white54),
                  ),
                ),
                const Divider(height: 1, color: Colors.white10),
                _actionRow(
                  icon: Icons.travel_explore,
                  title: s.t('按行政区缓存', 'Cache by administrative area'),
                  subtitle: s.t(
                    '选择省 / 市 / 区县，一键下载矢量包',
                    'Pick a province, city or district and download',
                  ),
                  onTap: _downloadingVector ? null : _downloadAdminVector,
                ),
                _actionRow(
                  icon: Icons.route_outlined,
                  title: s.t('下载最近一次行程区域', 'Download the latest trip area'),
                  subtitle: s.t(
                    '按最近行程的轨迹范围下载',
                    'Download the latest trip bounds',
                  ),
                  onTap: _downloadingVector ? null : _downloadLatestTripVector,
                ),
                _actionRow(
                  icon: Icons.crop_free,
                  title: s.t('手动框选区域', 'Frame an area manually'),
                  subtitle: s.t(
                    '全屏地图，拖动平移、双指缩放',
                    'Full-screen map: drag to pan, pinch to zoom',
                  ),
                  onTap: _downloadingVector ? null : _openManualPicker,
                ),
                const Divider(height: 1, color: Colors.white10),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.brush_outlined, size: 20),
                  title: Text(
                    s.t('矢量样式地址', 'Vector style URL'),
                    style: const TextStyle(fontSize: 13),
                  ),
                  subtitle: Text(
                    _settings.styleUrl,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: Colors.white54),
                  ),
                  trailing: const Icon(Icons.edit_outlined, size: 18),
                  onTap: _editStyleUrl,
                ),
                _zoomPicker(s),
                _vectorProgressBlock(s),
                if (_activeRegionId != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 12, bottom: 8),
                      child: TextButton(
                        onPressed: _cancelActiveDownload,
                        child: Text(s.t('取消下载', 'Cancel download')),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          _regionsHeader(s),
          if (_regionError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                s.t(
                  '读取离线区域失败：$_regionError',
                  'Failed to read offline regions: $_regionError',
                ),
                style: const TextStyle(fontSize: 11, color: Colors.white38),
              ),
            ),
          if (_regions.isEmpty && !_loadingRegions && _regionError == null)
            DriveTrackCard(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
              child: Row(
                children: [
                  const Icon(
                    Icons.cloud_download_outlined,
                    size: 22,
                    color: Colors.white38,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      s.t(
                        '还没有离线区域，先按行政区缓存一个吧。',
                        'No offline areas yet. Cache one by administrative area.',
                      ),
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white38,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          for (final r in _regions) _regionCard(r, s),
          _sectionLabel(s.t('栅格底图缓存', 'Raster tile cache')),
          DriveTrackCard(
            margin: const EdgeInsets.only(bottom: 12),
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
                  child: Row(
                    children: [
                      const Icon(Icons.storage_outlined, size: 20),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.t(
                                '已缓存 ${_fmtBytes(_cacheBytes)}',
                                'Cached ${_fmtBytes(_cacheBytes)}',
                              ),
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              s.t(
                                '${source.label}底图 · z12–16，已看过的瓦片直接复用',
                                '${source.label} tiles · z12–16; cached tiles reused',
                              ),
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.white54,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: _cacheBytes == 0 ? null : _clearRasterCache,
                        child: Text(s.t('清除', 'Clear')),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: Colors.white10),
                _actionRow(
                  icon: Icons.location_city_outlined,
                  title: s.t('按行政区缓存', 'Cache by administrative area'),
                  subtitle: _downloadingRaster
                      ? s.t('点击停止当前下载', 'Tap to stop the download')
                      : s.t(
                          '选择省 / 市 / 区县，下载对应底图瓦片',
                          'Pick a province, city or district',
                        ),
                  onTap: _downloadingRaster
                      ? () => setState(() => _cancelRaster = true)
                      : _downloadAdminRaster,
                  trailing: _downloadingRaster
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : null,
                ),
                _actionRow(
                  icon: Icons.route_outlined,
                  title: s.t('下载最近一次行程范围', 'Download the latest trip area'),
                  subtitle: _downloadingRaster
                      ? s.t('点击停止当前下载', 'Tap to stop the download')
                      : s.t(
                          '按最近行程轨迹范围下载，失败可重试',
                          'Download the latest trip bounds; retry if it fails',
                        ),
                  onTap: _downloadingRaster
                      ? () => setState(() => _cancelRaster = true)
                      : _downloadLatestTripRaster,
                ),
                _rasterProgressBlock(s),
              ],
            ),
          ),
          Text(
            s.t(
              '离线矢量包按样式地址与瓦片来源下载；高德/谷歌在线源保留，可在「地图源」随时切换。',
              'Offline packs follow the style URL and tile source; AMap/Google online sources remain switchable in Map source.',
            ),
            style: const TextStyle(
              fontSize: 11,
              color: Colors.white38,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 12,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            text,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.white70,
              letterSpacing: 0.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _statChip(IconData icon, String text, Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: accent),
          const SizedBox(width: 6),
          Text(
            text,
            style: const TextStyle(fontSize: 11, color: Colors.white70),
          ),
        ],
      ),
    );
  }

  Widget _actionRow({
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
    Widget? trailing,
  }) {
    final enabled = onTap != null;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: enabled ? Colors.white70 : Colors.white24,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: enabled ? Colors.white : Colors.white38,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 11,
                      color: enabled ? Colors.white54 : Colors.white24,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            trailing ??
                (enabled
                    ? const Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: Colors.white24,
                      )
                    : const SizedBox.shrink()),
          ],
        ),
      ),
    );
  }

  Widget _zoomPicker(S s) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: Row(
        children: [
          Text(
            s.t('层级上限', 'Zoom cap'),
            style: const TextStyle(fontSize: 12, color: Colors.white70),
          ),
          const Spacer(),
          for (final z in const [14.0, 15.0, 16.0, 17.0]) ...[
            const SizedBox(width: 6),
            ChoiceChip(
              label: Text(
                'z${z.toInt()}',
                style: const TextStyle(fontSize: 11),
              ),
              selected: _maxZoom == z,
              onSelected: _downloadingVector
                  ? null
                  : (selected) {
                      if (selected) setState(() => _maxZoom = z);
                    },
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ],
        ],
      ),
    );
  }

  Widget _vectorProgressBlock(S s) {
    if (!_downloadingVector && _vectorStatus.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_downloadingVector)
            LinearProgressIndicator(
              value: _vectorProgress > 0 ? _vectorProgress : null,
              minHeight: 4,
            ),
          if (_vectorStatus.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _vectorStatus,
                style: const TextStyle(fontSize: 11, color: Colors.white54),
              ),
            ),
        ],
      ),
    );
  }

  Widget _rasterProgressBlock(S s) {
    if (!_downloadingRaster && _rasterStatus.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_downloadingRaster)
            LinearProgressIndicator(
              value: _rasterProgress > 0 ? _rasterProgress : null,
              minHeight: 4,
            ),
          if (_rasterStatus.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _rasterStatus,
                style: const TextStyle(fontSize: 11, color: Colors.white54),
              ),
            ),
        ],
      ),
    );
  }

  Widget _regionsHeader(S s) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 12,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            s.t('已下载的离线区域', 'Downloaded areas'),
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.white70,
              letterSpacing: 0.4,
            ),
          ),
          const Spacer(),
          if (_loadingRegions)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: _refreshRegions,
            icon: const Icon(Icons.refresh, size: 18),
          ),
        ],
      ),
    );
  }

  Widget _regionCard(OfflineVectorRegion r, S s) {
    final accent = Theme.of(context).colorScheme.primary;
    return DriveTrackCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              r.complete ? Icons.offline_pin : Icons.downloading,
              size: 20,
              color: accent,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  r.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'z${r.minZoom.toInt()}–${r.maxZoom.toInt()} · '
                  '${r.complete ? s.t('已完成', 'Complete') : '${(r.progress * 100).toStringAsFixed(0)}%'}'
                  ' · ${_fmtBytes(r.bytes)}',
                  style: const TextStyle(fontSize: 11, color: Colors.white54),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: s.t('删除', 'Delete'),
            icon: const Icon(Icons.delete_outline, size: 18),
            onPressed: () => _deleteRegion(r),
          ),
        ],
      ),
    );
  }
}
