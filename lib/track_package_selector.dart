/// 赛道模式选赛道列表（赛道库版）：按包选择，不再只走目录 14 条。
///
/// - 行首一个 ⓘ：点开是赛道信息简介（办赛历史 + 按车型分栏的
///   最快圈速），点 ⓘ 不选中该赛道；点行内其他区域才选中。
/// - 分组：附近赛道（定位自动匹配）/ 我的赛道 / 国内 / 国外；
///   组内按中文名排序，附近组按距离排序。
/// - 示意图：有经纬度中心线的包用真实中心线归一化显示；无中心线的
///   回落旧目录示意；都没有时显示“轮廓待补”，绝不编造轮廓。
///
/// 性能：赛道资源涨到 2598 包后，旧实现把全部包一次性 map 成卡片，
/// 每张卡片都构建 TrackSchematicDiagram 自绘，进出列表必然卡顿。
/// 现改为 ListView.builder 惰性构建——只有进入视口的卡片才计算轮廓，
/// 并加搜索框把候选面收窄；传 [scrollController] 时列表自身滚动，
/// 不传（如单测里）则 shrinkWrap 平铺，行为与旧版一致。

import 'package:flutter/material.dart';

import 'track_creation.dart' show GeoPoint;
import 'track_library.dart';
import 'track_match.dart';
import 'track_widgets.dart';

/// 选赛道列表（包版）。
class TrackPackageSelector extends StatefulWidget {
  final List<TrackPackage> packages;

  /// 用户赛道（单独成组，排在前面）。
  final List<TrackPackage> userTracks;
  final String? selectedId;
  final ValueChanged<TrackPackage> onSelected;
  final ValueChanged<TrackPackage> onInfo;

  /// 由底部表传入的滚动控制器；给定时列表自行惰性滚动。
  final ScrollController? scrollController;

  /// 当前定位。非空时在顶部展示“附近赛道（自动匹配）”。
  final GeoPoint? here;

  /// 是否允许展示定位自动匹配面板；无定位权限时可显式关闭。
  final bool autoMatchEnabled;

  const TrackPackageSelector({
    super.key,
    required this.packages,
    this.userTracks = const [],
    required this.selectedId,
    required this.onSelected,
    required this.onInfo,
    this.scrollController,
    this.here,
    this.autoMatchEnabled = true,
  });

  @override
  State<TrackPackageSelector> createState() => _TrackPackageSelectorState();
}

class _TrackPackageSelectorState extends State<TrackPackageSelector> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  bool _matches(TrackPackage p) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return p.nameCn.toLowerCase().contains(q) ||
        p.nameEn.toLowerCase().contains(q) ||
        p.region.toLowerCase().contains(q);
  }

  @override
  Widget build(BuildContext context) {
    final columns = MediaQuery.of(context).size.width >= 520 ? 3 : 2;
    final q = _query.trim().toLowerCase();

    // 附近赛道：只在没有搜索词时展示（搜索时按关键词精确找，不混入距离结果）。
    final List<TrackMatch> nearby = (widget.autoMatchEnabled && q.isEmpty)
        ? matchTracksNear(widget.here, widget.packages,
            maxDistanceM: 3000, limit: 5)
        : const [];
    final nearbyIds = nearby.map((m) => m.package.id).toSet();

    final mine = widget.userTracks.where(_matches).toList()
      ..sort((a, b) => a.nameCn.compareTo(b.nameCn));
    final domestic = widget.packages
        .where((p) => p.region == '中国' && _matches(p) && !nearbyIds.contains(p.id))
        .toList()
      ..sort((a, b) => a.nameCn.compareTo(b.nameCn));
    final overseas = widget.packages
        .where((p) => p.region != '中国' && _matches(p) && !nearbyIds.contains(p.id))
        .toList()
      ..sort((a, b) => a.nameCn.compareTo(b.nameCn));

    // 扁平化成 (标题 / 卡片) 序列，交给 ListView.builder 惰性构建。
    final rows = <_Row>[];
    if (nearby.isNotEmpty) {
      rows.add(_HeaderRow('附近赛道 · 自动匹配',
          subtitle: '按当前定位匹配，点选即用；不在附近请下滑或搜索'));
      for (final m in nearby) {
        rows.add(_TrackRow(m.package, distanceM: m.distanceM, nearby: true));
      }
    }
    if (mine.isNotEmpty) {
      rows.add(const _HeaderRow('我的赛道'));
      for (final p in mine) {
        rows.add(_TrackRow(p));
      }
    }
    if (domestic.isNotEmpty) {
      rows.add(const _HeaderRow('国内'));
      for (final p in domestic) {
        rows.add(_TrackRow(p));
      }
    }
    if (overseas.isNotEmpty) {
      rows.add(const _HeaderRow('国外'));
      for (final p in overseas) {
        rows.add(_TrackRow(p));
      }
    }
    if (rows.isEmpty) {
      rows.add(const _EmptyRow());
    }

    final list = ListView.builder(
      key: const ValueKey('track-package-list'),
      controller: widget.scrollController,
      shrinkWrap: widget.scrollController == null,
      physics: widget.scrollController == null
          ? const NeverScrollableScrollPhysics()
          : null,
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final row = rows[index];
        return switch (row) {
          _HeaderRow(:final title, :final subtitle) =>
            _sectionTitle(title, subtitle: subtitle),
          _TrackRow(:final pkg, :final distanceM, :final nearby) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _tile(pkg,
                  distanceM: distanceM, nearby: nearby, columns: columns),
            ),
          _EmptyRow() => const Padding(
              padding: EdgeInsets.all(16),
              child: Text('没有匹配的赛道，换个关键词试试',
                style: TextStyle(color: TrackTheme.textDim, fontSize: 14),
                textAlign: TextAlign.center,
              ),
            ),
        };
      },
    );

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Text('点 ⓘ 看赛道简介，点其他区域选中。卫星预览仅作示意，不用于导航与计时',
            style: TextStyle(color: TrackTheme.textDim, fontSize: 11),
          ),
        ),
        TextField(
          controller: _searchCtrl,
          onChanged: (v) => setState(() => _query = v),
          decoration: InputDecoration(
            hintText: '搜索赛道',
            prefixIcon: const Icon(Icons.search, size: 18),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close, size: 16),
                    tooltip: '清空',
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() => _query = '');
                    },
                  ),
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            filled: true,
            fillColor: TrackTheme.card,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(999),
              borderSide: const BorderSide(color: TrackTheme.cardBorder),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(999),
              borderSide: const BorderSide(color: TrackTheme.cardBorder),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(999),
              borderSide: const BorderSide(color: TrackTheme.red),
            ),
          ),
        ),
        const SizedBox(height: 10),
        if (widget.scrollController != null)
          Expanded(child: list)
        else
          list,
      ],
    );

    // 底部表场景：外层已给有界高度，padding 由本组件统一收口。
    return widget.scrollController == null
        ? body
        : Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 16), child: body);
  }

  Widget _sectionTitle(String title, {String? subtitle}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (subtitle != null) ...[
                const Icon(Icons.my_location, size: 16, color: TrackTheme.red),
                const SizedBox(width: 6),
              ],
              Text(
                title,
                style: const TextStyle(
                  color: TrackTheme.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(subtitle,
                  style: const TextStyle(
                      color: TrackTheme.textDim, fontSize: 11)),
            ),
        ],
      ),
    );
  }

  Widget _tile(TrackPackage pkg,
      {double? distanceM, bool nearby = false, required int columns}) {
    final selected = pkg.id == widget.selectedId;
    final info = trackInfoForPackage(pkg);
    return Material(
      color: TrackTheme.card,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? TrackTheme.red : TrackTheme.cardBorder,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            // 行首 ⓘ：只打开简介，不选中。
            IconButton(
              icon: const Icon(Icons.info_outline, size: 22),
              color: TrackTheme.textDim,
              tooltip: '赛道简介',
              onPressed: () => widget.onInfo(pkg),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            ),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => widget.onSelected(pkg),
                child: Row(
                  children: [
                    SizedBox(
                      width: 96,
                      child: pkg.hasCenterline
                          ? TrackSchematicDiagram(
                              track: info,
                              height: 64,
                              showCaption: false,
                            )
                          : Container(
                              height: 64,
                              alignment: Alignment.center,
                              child: const Text('轮廓待补',
                                style: TextStyle(
                                  color: TrackTheme.textDim,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            pkg.nameCn,
                            style: const TextStyle(
                              color: TrackTheme.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              if (pkg.nameEn.isNotEmpty) pkg.nameEn,
                              if (pkg.region.isNotEmpty) pkg.region,
                              pkg.lengthLabel,
                            ].join(' · '),
                            style: const TextStyle(
                              color: TrackTheme.textDim,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            children: [
                              if (nearby && distanceM != null)
                                _badge('距你 ${_fmtDistance(distanceM)}',
                                    highlight: true),
                              _badge(
                                '${pkg.sourceLabel} · ${pkg.verificationLabel}',
                              ),
                              _badge('v${pkg.version}'),
                              if (pkg.hasCenterline) _badge('经纬度'),
                              if (pkg.hasStartFinish) _badge('起终点'),
                              if (pkg.hasSectors) _badge('分段'),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (selected)
                      const Icon(
                        Icons.check_circle,
                        color: TrackTheme.red,
                        size: 22,
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge(String label, {bool highlight = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: highlight
            ? TrackTheme.red.withValues(alpha: 0.18)
            : TrackTheme.cardBorder.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: highlight ? TrackTheme.red : TrackTheme.textDim,
          fontSize: 11,
        ),
      ),
    );
  }

  static String _fmtDistance(double meters) {
    if (meters < 1000) return '${meters.round()} m';
    return '${(meters / 1000).toStringAsFixed(1)} km';
  }
}

sealed class _Row {
  const _Row();
}

class _HeaderRow extends _Row {
  final String title;
  final String? subtitle;
  const _HeaderRow(this.title, {this.subtitle});
}

class _TrackRow extends _Row {
  final TrackPackage pkg;
  final double? distanceM;
  final bool nearby;
  const _TrackRow(this.pkg, {this.distanceM, this.nearby = false});
}

class _EmptyRow extends _Row {
  const _EmptyRow();
}
