import 'package:flutter/material.dart';

import 'admin_region_service.dart';
import 'app_bar_style.dart';
import 'app_locale.dart';
import 'card_style.dart';

/// 行政区选择页：省 → 市 → 区县逐级选择，返回要缓存的区域。
///
/// 点击有下级的行进入下一级；行尾的下载按钮可直接缓存当前级别（例如
/// 整个市）；区县行点击即返回。
class AdminRegionPickerPage extends StatefulWidget {
  const AdminRegionPickerPage({super.key});

  @override
  State<AdminRegionPickerPage> createState() => _AdminRegionPickerPageState();
}

class _AdminRegionPickerPageState extends State<AdminRegionPickerPage> {
  final List<AdminRegion> _path = [];
  List<AdminRegion> _items = const [];
  bool _loading = true;
  String? _error;

  int get _adcode =>
      _path.isEmpty ? AdminRegionService.countryAdcode : _path.last.adcode;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await AdminRegionService.instance.childrenOf(_adcode);
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } on AdminRegionException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  void _drill(AdminRegion region) {
    setState(() {
      _path.add(region);
      _items = const [];
    });
    _load();
  }

  void _upTo(int index) {
    if (index >= _path.length - 1) return;
    setState(() {
      _path.removeRange(index + 1, _path.length);
      _items = const [];
    });
    _load();
  }

  void _select(AdminRegion region) {
    Navigator.of(context).pop(region);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(s.t('选择缓存区域', 'Choose an area'))),
      body: ListView(
        padding: withAppBarTopInset(
          context,
          const EdgeInsets.fromLTRB(16, 8, 16, 28),
        ),
        children: [
          _breadcrumbs(s),
          if (_path.isNotEmpty) ...[
            const SizedBox(height: 10),
            _currentCard(s),
          ],
          const SizedBox(height: 12),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            _errorCard(s)
          else if (_items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 30),
              child: Center(
                child: Text(
                  s.t('该区域没有可选的下级行政区', 'No sub-regions available'),
                  style: const TextStyle(fontSize: 12, color: Colors.white38),
                ),
              ),
            )
          else
            for (final region in _items) _regionCard(region, s),
          const SizedBox(height: 18),
          Text(
            s.t(
              '行政区边界来自阿里 DataV，首次选择需要联网；已拉取过的数据会留在本机，之后可离线复用。',
              'Boundaries come from Alibaba DataV. The first pick needs a network; '
                  'fetched boundaries are kept on this device for offline reuse.',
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

  Widget _breadcrumbs(S s) {
    final crumbs = <(String, int)>[
      (s.t('全国', 'China'), -1),
      for (var i = 0; i < _path.length; i++) (_path[i].name, i),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < crumbs.length; i++) ...[
            if (i > 0)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 2),
                child: Icon(
                  Icons.chevron_right,
                  size: 16,
                  color: Colors.white24,
                ),
              ),
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: i == crumbs.length - 1 ? null : () => _upTo(crumbs[i].$2),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Text(
                  crumbs[i].$1,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: i == crumbs.length - 1
                        ? FontWeight.w600
                        : FontWeight.w400,
                    color: i == crumbs.length - 1
                        ? Colors.white
                        : Colors.white54,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _currentCard(S s) {
    final current = _path.last;
    return DriveTrackCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                _levelIcon(current),
                size: 20,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  s.t('当前：${current.name}', 'Current: ${current.name}'),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            s.t(
              '可直接缓存整个区域，也可以继续选择下级。',
              'Cache the whole area, or keep choosing a sub-region.',
            ),
            style: const TextStyle(fontSize: 11, color: Colors.white54),
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: () => _select(current),
            icon: const Icon(Icons.download_for_offline_outlined, size: 18),
            label: Text(s.t('缓存「${current.name}」', 'Cache ${current.name}')),
          ),
        ],
      ),
    );
  }

  Widget _errorCard(S s) {
    return DriveTrackCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.cloud_off_outlined,
                size: 20,
                color: Colors.white54,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _error ?? '',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(s.t('重试', 'Retry')),
            ),
          ),
        ],
      ),
    );
  }

  Widget _regionCard(AdminRegion region, S s) {
    final accent = Theme.of(context).colorScheme.primary;
    return DriveTrackCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: EdgeInsets.zero,
      onTap: () => region.hasChildren ? _drill(region) : _select(region),
      child: Padding(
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
              child: Icon(_levelIcon(region), size: 20, color: accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    region.name,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    region.hasChildren
                        ? s.t(
                            '含 ${region.children} 个下级区域',
                            '${region.children} sub-regions',
                          )
                        : s.t('区县，可直接缓存', 'District, ready to cache'),
                    style: const TextStyle(fontSize: 11, color: Colors.white54),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: s.t('缓存此区域', 'Cache this area'),
              onPressed: () => _select(region),
              icon: const Icon(Icons.download_outlined, size: 20),
            ),
            if (region.hasChildren)
              const Icon(Icons.chevron_right, size: 18, color: Colors.white24),
          ],
        ),
      ),
    );
  }

  IconData _levelIcon(AdminRegion region) {
    if (region.hasChildren && _path.isEmpty) return Icons.public;
    if (region.hasChildren) return Icons.location_city;
    return Icons.place_outlined;
  }
}
