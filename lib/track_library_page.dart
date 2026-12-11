/// 赛道库页：数据包管理器，不是信息浏览器。
///
/// - 只列赛道数据包：每行显示赛道名、数据包版本、来源、更新状态，
///   附操作（检查更新 / 更新 / 删除 / 编辑）。
/// - 本页不显示赛道图、历史、最快圈等任何浏览信息（浏览收进
///   选赛道列表的 ⓘ 简介页）。
/// - 顶部版本卡片显示赛道库数据总版本；每条包自带自己的版本；更新按条进行。
/// - 提交入口必须隐藏：连点当前版本文本 7 次才解锁策展模式，常规界面
///   绝不出现它；策展模式不提供赛道包导出，资源改动走仓库发布流，
///   见策展区说明。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'amap_service.dart';
import 'app_bar_style.dart';
import 'app_locale.dart';
import 'app_notice.dart';
import 'card_style.dart';
import 'dt_page_route.dart';
import 'models.dart';
import 'nearby_tracks_page.dart';
import 'store.dart';
import 'track_library.dart';
import 'track_catalog.dart';
import 'track_timing.dart';
import 'track_package_editor.dart';

/// 策展模式 gate（纯逻辑，可单测）：2 秒内连点版本文本 7 次解锁。
/// tap() 返回此次点击后是否达到解锁条件；页面负责在首次解锁时
/// 置策展态并提示（仅本页会话有效由页面生命周期保证）。
class VersionTapGate {
  int _tapCount = 0;
  DateTime? _lastTap;

  bool tap({DateTime? now}) {
    final at = now ?? DateTime.now();
    if (_lastTap != null && at.difference(_lastTap!).inSeconds < 2) {
      _tapCount++;
    } else {
      _tapCount = 1;
    }
    _lastTap = at;
    return _tapCount >= 7;
  }
}

/// 赛道库页。
/// 官方包搜索匹配（v1.5.2）：中文名 / 英文名 / 地区子串匹配，不区分
/// 大小写；空查询返回 true（不过滤）。纯函数，便于测试。
bool matchesTrackSearch(TrackPackage p, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return p.nameCn.toLowerCase().contains(q) ||
      p.nameEn.toLowerCase().contains(q) ||
      p.region.toLowerCase().contains(q);
}

/// 缩略图轮廓缓存（按包对象身份）：同一份 snapshot 内滚动重建直接命中，
/// 刷新 / 编辑后 _refresh() 会 clear，旧对象一并释放，不会内存累积。
final Map<TrackPackage, List<Offset>?> _thumbOutlineCache =
    <TrackPackage, List<Offset>?>{};

void clearThumbOutlineCache() => _thumbOutlineCache.clear();

/// 赛道包缩略图轮廓：优先真实中心线投影，回落内置目录按名字匹配，
/// 都没有返回 null（画旗标占位）。结果按包缓存，滚动重建不重复投影。
List<Offset>? thumbOutlineFor(TrackPackage p) {
  if (_thumbOutlineCache.containsKey(p)) return _thumbOutlineCache[p];
  final outline = _computeThumbOutline(p);
  _thumbOutlineCache[p] = outline;
  return outline;
}

List<Offset>? _computeThumbOutline(TrackPackage p) {
  if (p.centerline.length >= 2) {
    return normalizeLatLon(p.centerline)
        .map((o) => Offset(o.x, o.y))
        .toList(growable: false);
  }
  // 仅无中心线时回落内置目录（十几条，开销可忽略）。
  final names = [
    p.nameCn.trim(),
    p.nameEn.trim(),
  ].where((e) => e.isNotEmpty).toList();
  for (final t in allTracks) {
    for (final n in names) {
      if (n == t.nameCn ||
          n == t.nameEn ||
          n.contains(t.nameCn) ||
          t.nameCn.contains(n)) {
        if (t.outline.length < 2) return null;
        return [for (final o in t.outline) Offset(o.x, o.y)];
      }
    }
  }
  return null;
}

/// 官方赛道包列表的惰性行：地区标题 或 赛道包。
sealed class OfficialListRow {
  const OfficialListRow();
}

class OfficialRegionRow extends OfficialListRow {
  final String region;
  final int count;
  const OfficialRegionRow(this.region, this.count);

  String get label => '$region · $count';
}

class OfficialPackageRow extends OfficialListRow {
  final TrackPackage pkg;
  const OfficialPackageRow(this.pkg);
}

/// 按地区分组 → 扁平化为（地区标题 + 每包一行）序列，供 SliverList.builder
/// 惰性构建。纯函数，便于用大量包做行数 / 顺序回归测试。
List<OfficialListRow> flattenOfficialPackages(
  Map<String, List<TrackPackage>> grouped,
  Iterable<String> regionOrder,
) {
  final rows = <OfficialListRow>[];
  for (final region in regionOrder) {
    final list = grouped[region];
    if (list == null || list.isEmpty) continue;
    rows.add(OfficialRegionRow(region, list.length));
    for (final p in list) {
      rows.add(OfficialPackageRow(p));
    }
  }
  return rows;
}

String _sourceLabel(S s, TrackPackageSource src) => switch (src) {
  TrackPackageSource.official => s.t('官方', 'Official'),
  TrackPackageSource.measured => s.t('实测', 'Measured'),
  TrackPackageSource.osm => 'OSM',
  TrackPackageSource.estimated => s.t('估算', 'Estimated'),
  TrackPackageSource.pending => s.t('待核', 'Unverified'),
  TrackPackageSource.community => s.t('社区', 'Community'),
  TrackPackageSource.user => s.t('用户', 'User'),
};

String _verificationLabel(S s, TrackPackageVerification v) =>
    v == TrackPackageVerification.verified
    ? s.t('已核对', 'Verified')
    : s.t('待核', 'Pending');

String _lengthLabel(S s, TrackPackage p) {
  final km = p.lengthKm;
  if (km == null) return s.t('长度待核', 'Length pending');
  if (p.source == TrackPackageSource.osm ||
      p.source == TrackPackageSource.measured ||
      p.source == TrackPackageSource.official) {
    return '${km.toStringAsFixed(3)} km';
  }
  return s.t('约 ${km.toStringAsFixed(3)} km', '~${km.toStringAsFixed(3)} km');
}

class TrackLibraryPage extends StatefulWidget {
  /// 全部行程索引（调用方已排除演示行程；导入时再按 demo 过滤一次）。
  final List<TripMeta> metas;

  /// 按行程 id 加载完整 Trip（用于从行程导入）。
  final Future<Trip?> Function(String tripId) loadTrip;

  const TrackLibraryPage({
    super.key,
    required this.metas,
    required this.loadTrip,
  });

  @override
  State<TrackLibraryPage> createState() => _TrackLibraryPageState();
}

class _TrackLibraryPageState extends State<TrackLibraryPage> {
  final _service = TrackLibraryService.instance;
  LibrarySnapshot? _snap;
  UpdateCheckResult? _check;
  bool _checking = false;
  bool _applying = false;
  int _applyDone = 0;
  int _applyTotal = 0;

  // 策展模式 gate：2 秒内连点数据总版本 7 次解锁，仅本页会话有效。
  bool _curation = false;
  final _versionTapGate = VersionTapGate();

  // v1.5.2：官方赛道包搜索（标题行右侧放大镜展开）：只过滤官方包，
  // 我的赛道不参与；按中文名 / 英文名 / 地区子串匹配（不区分大小写）。
  bool _showSearch = false;
  String _searchQuery = '';
  final _searchCtrl = TextEditingController();

  // v1.5.9：官方赛道包核对状态筛选（0=全部 1=已核对 2=待核）+ 按地区分组。
  int _verificationFilter = 0;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final snap = await _service.loadAll();
    if (!mounted) return;
    // 包对象可能已变（更新 / 编辑），旧轮廓缓存整体失效。
    clearThumbOutlineCache();
    setState(() => _snap = snap);
  }

  void _onVersionTap() {
    if (_versionTapGate.tap() && !_curation) {
      setState(() => _curation = true);
      final s = S.of(context);
      showAppNotice(
        context,
        s.t('策展模式已解锁', 'Curation mode unlocked'),
        AppNoticeKind.success,
      );
    }
  }

  Future<void> _checkUpdates() async {
    setState(() {
      _checking = true;
      _check = null;
    });
    final result = await _service.checkForUpdates();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _check = result;
    });
    // 三种状态都走卡片状态行 + 顶部自动消失提示：
    // 失败 → error，已是最新 → success，有更新 → info；文案取
    // 服务返回的 message（与卡片状态行同一口径）。
    switch (result.status) {
      case UpdateCheckStatus.error:
        showAppNotice(context, result.message, AppNoticeKind.error);
      case UpdateCheckStatus.upToDate:
        showAppNotice(context, result.message, AppNoticeKind.success);
      case UpdateCheckStatus.available:
        showAppNotice(context, result.message, AppNoticeKind.info);
    }
  }

  Future<void> _applyOne(PackageUpdate u) async {
    if (_check == null) return;
    final s = S.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('更新「${u.nameCn}」？', 'Update "${u.nameCn}"?')),
        content: Text(
          u.isNew
              ? s.t(
                  '远端新增包 v${u.remoteVersion}，下载后加入本地库。',
                  'New package v${u.remoteVersion} on the server; it will be downloaded into the local library.',
                )
              : s.t(
                  '本地 v${u.localVersion} → 远端 v${u.remoteVersion}。'
                      '用户改过的包不会被覆盖。',
                  'Local v${u.localVersion} → server v${u.remoteVersion}. Packages you edited will not be overwritten.',
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.t('更新', 'Update')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _apply([u]);
  }

  Future<void> _applyAll() async {
    final updates = _check?.updates ?? const [];
    if (updates.isEmpty) return;
    final s = S.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('更新全部可更新包？', 'Update all available packages?')),
        content: Text(
          s.t(
            '共 ${updates.length} 个包。用户改过的包不会被覆盖。',
            '${updates.length} packages in total. Packages you edited will not be overwritten.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.t('全部更新', 'Update all')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _apply(updates);
  }

  Future<void> _apply(List<PackageUpdate> updates) async {
    setState(() {
      _applying = true;
      _applyDone = 0;
      _applyTotal = updates.length;
    });
    final result = await _service.applyUpdates(
      updates: updates,
      manifestDataVersion: _check?.remoteDataVersion ?? '',
      onProgress: (done, total) {
        if (!mounted) return;
        setState(() {
          _applyDone = done;
          _applyTotal = total;
        });
      },
    );
    await _refresh();
    if (!mounted) return;
    setState(() {
      _applying = false;
      _applyDone = 0;
      _applyTotal = 0;
      _check = null;
    });
    final s = S.of(context);
    final msg = StringBuffer(
      s.t(
        '已更新 ${result.appliedIds.length} 个包',
        'Updated ${result.appliedIds.length} packages',
      ),
    );
    if (result.skippedReasons.isNotEmpty) {
      msg.write(
        s.t(
          '；跳过 ${result.skippedReasons.length} 个',
          '; skipped ${result.skippedReasons.length}',
        ),
      );
    }
    showAppNotice(
      context,
      msg.toString(),
      result.skippedReasons.isEmpty
          ? AppNoticeKind.success
          : AppNoticeKind.warning,
    );
  }

  /// 导入他人的赛道包：分享码或 JSON 文本二选一粘贴。
  /// 导入后作为“我的赛道”落库，核对状态强制待核（来源未在本机核实）。
  Future<void> _importPackage() async {
    final s = S.of(context);
    final ctrl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: Text(s.t('导入赛道包', 'Import a track package')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              s.t(
                '粘贴分享码（DTTRK1-…）或整段包 JSON。导入后出现在“我的赛道”，标注待核；不会覆盖官方包。',
                'Paste a share code (DTTRK1-…) or the package JSON. Imported tracks appear under My tracks and stay marked pending; official packages are never overwritten.',
              ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctrl,
              minLines: 4,
              maxLines: 8,
              style: const TextStyle(color: Colors.white, fontSize: 12),
              decoration: InputDecoration(
                hintText: s.t('分享码 / JSON', 'Share code / JSON'),
                hintStyle: const TextStyle(color: Colors.white30),
                filled: true,
                fillColor: const Color(0xFF141414),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(s.t('导入', 'Import')),
          ),
        ],
      ),
    );
    if (!mounted || text == null || text.isEmpty) return;
    List<TrackPackage> imported = const [];
    if (text.startsWith(kTrackShareCodePrefix)) {
      final one = await _service.importShareCode(text);
      if (one != null) imported = [one];
    } else {
      imported = await _service.importJson(text);
    }
    await _refresh();
    if (!mounted) return;
    if (imported.isEmpty) {
      showAppNotice(
        context,
        s.t(
          '没有可导入的赛道包：分享码 / JSON 格式不对或缺少轮廓与起终点',
          'Nothing to import: the share code / JSON is malformed or lacks an outline and start point',
        ),
        AppNoticeKind.error,
      );
      return;
    }
    showAppNotice(
      context,
      s.t(
        '已导入 ${imported.length} 个赛道包到“我的赛道”',
        'Imported ${imported.length} package(s) into My tracks',
      ),
      AppNoticeKind.success,
    );
  }

  /// 复制分享码（离线互传，不经过服务器）。
  Future<void> _copyShareCode(TrackPackage pkg) async {
    final s = S.of(context);
    await Clipboard.setData(ClipboardData(text: encodeTrackShareCode(pkg)));
    if (!mounted) return;
    showAppNotice(
      context,
      s.t('分享码已复制，可粘贴给他人导入', 'Share code copied; paste it to share this track'),
      AppNoticeKind.success,
    );
  }

  Future<void> _edit(TrackPackage pkg) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TrackPackageEditorPage(
          package: pkg,
          onSave: (updated) async {
            await _service.savePackage(updated);
          },
        ),
      ),
    );
    await _refresh();
  }

  Future<void> _deleteUserTrack(TrackPackage pkg) async {
    final s = S.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('删除「${pkg.nameCn}」？', 'Delete "${pkg.nameCn}"?')),
        content: Text(
          s.t(
            '该用户赛道将从本地删除，此操作不可撤销。',
            'This custom track will be deleted from this device. This cannot be undone.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.t('删除', 'Delete')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _service.deleteUserTrack(pkg.id);
    await _refresh();
  }

  Future<void> _resetOverride(TrackPackage pkg) async {
    final s = S.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          s.t('恢复「${pkg.nameCn}」默认？', 'Restore the default "${pkg.nameCn}"?'),
        ),
        content: Text(
          s.t(
            '本地版本将被删除，回到默认版本。',
            'The local version will be deleted and the default version restored.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.t('恢复默认', 'Restore default')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _service.resetOverride(pkg.id);
    await _refresh();
  }

  Future<void> _importFromTrip() async {
    final s = S.of(context);
    final trips = widget.metas.where((m) => !m.demo).toList()
      ..sort((a, b) => b.startMs.compareTo(a.startMs));
    if (trips.isEmpty) {
      showAppNotice(
        context,
        s.t(
          '暂无可导入的行程：先去首页记录一次行程',
          'No trips to import yet: record a trip on the home page first',
        ),
        AppNoticeKind.warning,
      );
      return;
    }
    final picked = await showModalBottomSheet<TripMeta>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (_, ctrl) => ListView(
          controller: ctrl,
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              s.t('选择一次行程，导成赛道', 'Pick a trip to turn into a track'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(
              s.t(
                '取该行程的 GPS 轨迹作轮廓与起终点。',
                'Uses the trip\'s GPS trace as its outline and start/finish.',
              ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
            const SizedBox(height: 12),
            for (final m in trips)
              ListTile(
                title: Text(
                  m.trackName.isNotEmpty ? m.trackName : s.t('行程', 'Trip'),
                ),
                subtitle: Text(
                  '${DateTime.fromMillisecondsSinceEpoch(m.startMs)}'
                  ' · ${(m.distanceM / 1000).toStringAsFixed(1)} km'
                  '${m.isTrackMode ? s.t(' · 赛道模式', ' · Track mode') : ''}',
                ),
                onTap: () => Navigator.pop(ctx, m),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final trip = await widget.loadTrip(picked.id);
    if (!mounted) return;
    if (trip == null) {
      showAppNotice(
        context,
        s.t('行程文件读取失败，请重试', 'Failed to read the trip file. Try again.'),
        AppNoticeKind.error,
      );
      return;
    }
    final pkg = packageFromTrip(trip);
    if (pkg == null) {
      showAppNotice(
        context,
        s.t(
          '轨迹点不足（需至少 10 点），无法导入',
          'Too few track points (at least 10 required); cannot import',
        ),
        AppNoticeKind.warning,
      );
      return;
    }
    // 目标：新建我的赛道，或更新到现有官方包（成为本地改动）。
    final snap = _snap;
    final target = await showDialog<TrackPackage?>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(s.t('导入到哪里？', 'Import to where?')),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, null),
            child: Text(s.t('新建我的赛道', 'Create a custom track')),
          ),
          if (snap != null)
            for (final p in snap.official)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, p),
                child: Text(
                  s.t(
                    '更新到「${p.nameCn}」（成为本地改动）',
                    'Update "${p.nameCn}" (becomes a local change)',
                  ),
                ),
              ),
        ],
      ),
    );
    if (!mounted) return;
    if (target == null) {
      await _service.savePackage(pkg);
      await _refresh();
      if (!mounted) return;
      showAppNotice(
        context,
        s.t('已导入我的赛道「${pkg.nameCn}」', 'Imported custom track "${pkg.nameCn}"'),
        AppNoticeKind.success,
      );
      return;
    }
    final updated = target.copyWith(
      centerline: pkg.centerline,
      start: pkg.start,
      finish: pkg.finish,
      lengthM: pkg.lengthM,
      verification: TrackPackageVerification.pending,
      verificationNote: '用户行程导入更新，待核对',
    );
    await _service.savePackage(updated);
    await _refresh();
    if (!mounted) return;
    showAppNotice(
      context,
      s.t(
        '已用行程更新「${target.nameCn}」',
        'Updated "${target.nameCn}" from the trip',
      ),
      AppNoticeKind.success,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final snap = _snap;
    final check = _check;
    final updatesById = {
      for (final u in check?.updates ?? const <PackageUpdate>[]) u.id: u,
    };
    // v1.5.2：官方包搜索过滤（snap 为空时给空列表，页面仍显示加载中）。
    // v1.5.9：叠加核对状态筛选（全部 / 已核对 / 待核）。
    final query = _searchQuery.trim().toLowerCase();
    final official = snap == null
        ? const <TrackPackage>[]
        : snap.official.where((p) {
            if (query.isNotEmpty && !matchesTrackSearch(p, query)) return false;
            if (_verificationFilter == 1 &&
                p.verification != TrackPackageVerification.verified)
              return false;
            if (_verificationFilter == 2 &&
                p.verification != TrackPackageVerification.pending)
              return false;
            return true;
          }).toList();
    // v1.5.9：按地区分组（保留原顺序，仅折叠同地区）。
    final grouped = <String, List<TrackPackage>>{};
    for (final p in official) {
      final r = p.region.isEmpty ? s.t('其他', 'Other') : p.region;
      grouped.putIfAbsent(r, () => <TrackPackage>[]).add(p);
    }
    final regionOrder = grouped.keys.toList();
    // 扁平化为（地区标题 + 每包一行），交给 SliverList.builder 惰性构建：
    // 2598 个 _packageRow 不再一次性构造，只 build 进入视口的十几行。
    final packageRows = flattenOfficialPackages(grouped, regionOrder);
    final verifiedCount =
        snap?.official
            .where((p) => p.verification == TrackPackageVerification.verified)
            .length ??
        0;
    final pendingCount =
        snap?.official
            .where((p) => p.verification == TrackPackageVerification.pending)
            .length ??
        0;
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(s.t('赛道资源', 'Track resources'))),
      body: snap == null
          ? const Center(child: CircularProgressIndicator())
          : CustomScrollView(
              slivers: [
                // 顶部固定区（版本卡片 / 附近 / 我的赛道 / 更新 / 搜索 / 筛选）
                // 数量很少，用 SliverToBoxAdapter 整块构建；2598 条官方包
                // 在下方用 SliverList.builder 惰性构建，进页面不再一次性构造。
                SliverToBoxAdapter(
                  child: Padding(
                    padding: withAppBarTopInset(
                      context,
                      const EdgeInsets.fromLTRB(12, 12, 12, 0),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                // 顶部：赛道库版本卡片（标题 + 当前版本 + 状态行 + 两个主按钮）。
                // 显示的全部是本 App 真实数据：版本取 manifest 的 dataVersion，
                // 状态与包数取真实检查结果。版本文本仍可点，策展 gate 不变。
                LibraryVersionCard(
                  dataVersion: snap.dataVersion,
                  check: check,
                  checking: _checking,
                  applying: _applying,
                  applyDone: _applyDone,
                  applyTotal: _applyTotal,
                  onVersionTap: _onVersionTap,
                  onCheck: _checkUpdates,
                  onUpdateAll: _applyAll,
                ),
                const SizedBox(height: 16),
                // v1.6.0：附近的赛道入口——用当前位置把赛道库按距离排序，
                // 地图上标出来；不依赖网络也能用（本地库 + 直线距离）。
                _nearbyEntry(snap, s),
                const SizedBox(height: 20),
                // v1.8.5：自定义录入的赛道置顶。3D 实测 / 卫星绘制 / 行程
                // 导入的包都在这里，不再沉在上百条官方包之后找不到。
                _myTracksSection(snap, s),
                if (check != null && check.updates.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(
                    s.t('可更新的包', 'Updates available'),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final u in check.updates) _updateRow(u, s),
                ],
                const SizedBox(height: 20),
                // v1.5.2：官方赛道包标题行右侧放放大镜，点按展开搜索框
                // （与 App 同款深色样式）；输入即按名称/英文名/地区过滤，
                // 只过滤官方包，我的赛道不参与。
                Row(
                  children: [
                    Text(
                      s.t('官方赛道包', 'Official packages'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: Icon(
                        _showSearch ? Icons.close : Icons.search,
                        color: Colors.white70,
                      ),
                      tooltip: _showSearch
                          ? s.t('关闭搜索', 'Close search')
                          : s.t('搜索赛道', 'Search tracks'),
                      onPressed: () {
                        setState(() {
                          _showSearch = !_showSearch;
                          if (!_showSearch) {
                            _searchQuery = '';
                            _searchCtrl.clear();
                          }
                        });
                      },
                    ),
                  ],
                ),
                if (_showSearch) ...[
                  const SizedBox(height: 8),
                  _searchField(s),
                ],
                const SizedBox(height: 8),
                // v1.5.9：核对状态筛选 chips + 已核对/待核计数。
                Wrap(
                  spacing: 8,
                  children: [
                    _filterChip(
                      s.t(
                        '全部 ${snap.official.length}',
                        'All ${snap.official.length}',
                      ),
                      0,
                    ),
                    _filterChip(
                      s.t('已核对 $verifiedCount', 'Verified $verifiedCount'),
                      1,
                    ),
                    _filterChip(
                      s.t('待核 $pendingCount', 'Pending $pendingCount'),
                      2,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (_showSearch && query.isNotEmpty) ...[
                  Text(
                    official.isEmpty
                        ? s.t(
                            '没有匹配“${_searchQuery.trim()}”的赛道',
                            'No tracks match "${_searchQuery.trim()}"',
                          )
                        : s.t(
                            '找到 ${official.length} 条（共 ${snap.official.length} 条）',
                            'Found ${official.length} of ${snap.official.length}',
                          ),
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                ],
                      ], // Column（顶部固定区）结束
                    ), // Padding 结束
                  ), // SliverToBoxAdapter 结束
                ),

                // 官方赛道包：惰性构建。2598 条只 build 进入视口的十几行。
                if (official.isEmpty &&
                    query.isEmpty &&
                    _verificationFilter != 0)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text(
                        s.t('该筛选下暂无赛道', 'No tracks under this filter'),
                        style:
                            const TextStyle(color: Colors.white54, fontSize: 13),
                      ),
                    ),
                  )
                else
                  SliverList.builder(
                    itemCount: packageRows.length,
                    itemBuilder: (context, index) {
                      final row = packageRows[index];
                      return switch (row) {
                        OfficialRegionRow(:final label) => Padding(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                            child: Text(
                              label,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        OfficialPackageRow(:final pkg) => Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: _packageRow(
                              pkg,
                              update: updatesById[pkg.id],
                              canReset: snap.overrideIds.contains(pkg.id),
                              isUser: false,
                              s: s,
                            ),
                          ),
                      };
                    },
                  ),
                // 底部固定区（策展说明 + OSM 署名），同样只构建一次。
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                const SizedBox(height: 20),
                if (_curation) ...[
                  const SizedBox(height: 24),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF2A1A00),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.orange),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.t('策展模式', 'Curation mode'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Colors.orange,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          s.t(
                            '发布流（当前）：编辑赛道包 → 提交到仓库 data/packages/ → '
                                '更新 data/tracks-manifest.json（dataVersion 升一档，如 V1.0.1 → V1.0.2；包版本 +1）→ '
                                '用户在库页检查更新即收到。应用内不提供赛道包导出，赛道资源不在本机明文摊开。',
                            'Publishing flow (current): edit the track package → commit to data/packages/ in the repo → '
                                'update data/tracks-manifest.json (bump dataVersion, e.g. V1.0.1 → V1.0.2; package version +1) → '
                                'users receive it via check-for-updates. Track package export is intentionally unavailable in the app.',
                          ),
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                // v1.6.0：OSM 署名固定放页尾（原来贴在“从行程导入”按钮下面，
                // 用户反馈那行小字碍事）。ODbL 署名要求仍然满足。
                const SizedBox(height: 24),
                Text(
                  s.t(
                    '$kOsmAttribution；OSM 数据遵循 ODbL。',
                    '$kOsmAttribution; OSM data is under ODbL.',
                  ),
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
                      ], // Column（底部固定区）结束
                    ), // Padding 结束
                  ), // SliverToBoxAdapter 结束
                ),
              ],
            ),
    );
  }

  /// 官方包搜索框（v1.5.2）：与 App 同款深色样式——卡片底色 #1E1E1E、
  /// 圆角 12、白字、灰色提示；前缀放大镜，有输入时后缀清空钮。
  Widget _searchField(S s) {
    return TextField(
      controller: _searchCtrl,
      autofocus: true,
      style: const TextStyle(color: Colors.white, fontSize: 14),
      decoration: InputDecoration(
        hintText: s.t('搜索赛道名称 / 地区', 'Search track name / region'),
        hintStyle: const TextStyle(color: Colors.white38, fontSize: 14),
        prefixIcon: const Icon(Icons.search, color: Colors.white54, size: 20),
        suffixIcon: _searchQuery.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.clear, color: Colors.white54, size: 18),
                tooltip: s.t('清空', 'Clear'),
                onPressed: () {
                  _searchCtrl.clear();
                  setState(() => _searchQuery = '');
                },
              ),
        filled: true,
        fillColor: const Color(0xFF1E1E1E),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 10,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: Theme.of(context).colorScheme.primary,
            width: 1.5,
          ),
        ),
      ),
      onChanged: (v) => setState(() => _searchQuery = v),
    );
  }

  Widget _updateRow(PackageUpdate u, S s) {
    return Card(
      color: const Color(0xFF1E1E1E),
      child: ListTile(
        title: Text(u.nameCn),
        subtitle: Text(
          u.isNew
              ? s.t(
                  '远端新增包 v${u.remoteVersion}',
                  'New package v${u.remoteVersion} on server',
                )
              : s.t(
                  '本地 v${u.localVersion} → 远端 v${u.remoteVersion}',
                  'Local v${u.localVersion} → server v${u.remoteVersion}',
                ),
          style: const TextStyle(color: Colors.white54),
        ),
        trailing: TextButton(
          onPressed: _applying ? null : () => _applyOne(u),
          child: Text(s.t('更新', 'Update')),
        ),
      ),
    );
  }

  /// v1.6.0：附近的赛道入口卡片。点开按当前位置排序并尝试在地图上标出。
  Widget _nearbyEntry(LibrarySnapshot snap, S s) {
    final total = snap.official.length + snap.userTracks.length;
    return Material(
      color: const Color(0xFF1E1E1E),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => Navigator.of(context).push(
          DtPageRoute(
            builder: (_) => NearbyTracksPage(
              official: snap.official,
              userTracks: snap.userTracks,
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(
            children: [
              const Icon(Icons.explore_outlined, color: Color(0xFFE10600), size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.t('附近的赛道', 'Nearby tracks'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.t(
                        '按当前位置排序 · 地图查看卡丁车 / 摩托 / 汽车赛道（共 $total 条）',
                        'Sorted by location · view kart / motorcycle / car tracks on the map ($total total)',
                      ),
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: Colors.white38),
            ],
          ),
        ),
      ),
    );
  }

  /// v1.8.5：「我的赛道」区块（置顶）。自定义录入（3D 实测 / 卫星绘制 /
  /// 行程导入）的赛道都在这里，并提供导入入口。
  Widget _myTracksSection(LibrarySnapshot snap, S s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              s.t(
                '我的赛道（${snap.userTracks.length}）',
                'My tracks (${snap.userTracks.length})',
              ),
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Colors.white,
              ),
            ),
            const Spacer(),
            OutlinedButton.icon(
              onPressed: _importFromTrip,
              style: OutlinedButton.styleFrom(
                backgroundColor: CardStyle.innerCardColor,
                foregroundColor: Colors.white70,
                minimumSize: const Size(0, 34),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                side: BorderSide(color: CardStyle.borderColor),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              icon: const Icon(Icons.file_open_outlined, size: 16),
              label: Text(s.t('从行程导入', 'Import from trip')),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: _importPackage,
              style: OutlinedButton.styleFrom(
                backgroundColor: CardStyle.innerCardColor,
                foregroundColor: Colors.white70,
                minimumSize: const Size(0, 34),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                side: BorderSide(color: CardStyle.borderColor),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              icon: const Icon(Icons.download_outlined, size: 16),
              label: Text(s.t('导入包', 'Import')),
            ),
          ],
        ),
        const Padding(
          padding: EdgeInsets.only(top: 2, bottom: 8),
          child: Text('3D 实测 / 卫星绘制录入的赛道都在这里，点选即可用于本次赛道计时',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ),
        if (snap.userTracks.isEmpty)
          Text(
            s.t(
              '暂无我的赛道：用“从行程导入”把一次实测行程导成赛道，或在赛道模式里实录 / 卫星绘制新建。',
              'No custom tracks yet: import a recorded trip, or create one from Track mode.',
            ),
            style: const TextStyle(color: Colors.white54, fontSize: 13),
          )
        else
          for (final p in snap.userTracks) _packageRow(p, isUser: true, s: s),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _packageRow(
    TrackPackage p, {
    PackageUpdate? update,
    bool canReset = false,
    required bool isUser,
    required S s,
  }) {
    final verified = p.verification == TrackPackageVerification.verified;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF1C1C1E),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _edit(p),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _packageThumb(p),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            p.nameCn,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        _badge('v${p.version}'),
                        const SizedBox(width: 5),
                        _badge(_sourceLabel(s, p.source), color: Colors.white),
                        if (verified) ...[
                          const SizedBox(width: 5),
                          _badge(
                            _verificationLabel(s, p.verification),
                            color: const Color(0xFF4CAF50),
                            filled: true,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      [
                        if (p.nameEn.isNotEmpty) p.nameEn,
                        if (p.region.isNotEmpty) p.region,
                        _lengthLabel(s, p),
                        if (p.userModified) s.t('本地改动', 'Local changes'),
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 3),
                    _TrackPlaceLine(track: p),
                    if (update != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        update.isNew
                            ? s.t(
                                '可更新：远端新增包 v${update.remoteVersion}',
                                'Update: new package v${update.remoteVersion}',
                              )
                            : s.t(
                                '可更新：v${update.localVersion} → v${update.remoteVersion}',
                                'Update: v${update.localVersion} → v${update.remoteVersion}',
                              ),
                        style: const TextStyle(
                          color: Colors.orange,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              _packageMenu(
                p,
                update: update,
                canReset: canReset,
                isUser: isUser,
                s: s,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 右侧“...”菜单：更新 / 编辑 / 导出 / 恢复默认 / 删除。
  Widget _packageMenu(
    TrackPackage p, {
    PackageUpdate? update,
    required bool canReset,
    required bool isUser,
    required S s,
  }) {
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_horiz, color: Colors.white54, size: 20),
      padding: EdgeInsets.zero,
      color: const Color(0xFF232326),
      onSelected: (value) {
        switch (value) {
          case 'update':
            if (update != null && !_applying) _applyOne(update);
            break;
          case 'edit':
            _edit(p);
            break;
          case 'shareCode':
            _copyShareCode(p);
            break;
          case 'reset':
            _resetOverride(p);
            break;
          case 'delete':
            _deleteUserTrack(p);
            break;
        }
      },
      itemBuilder: (_) => [
        if (update != null)
          PopupMenuItem(value: 'update', child: Text(s.t('更新', 'Update'))),
        PopupMenuItem(value: 'edit', child: Text(s.t('编辑', 'Edit'))),
        PopupMenuItem(
          value: 'shareCode',
          child: Text(s.t('复制分享码', 'Copy share code')),
        ),
        if (!isUser && canReset)
          PopupMenuItem(
            value: 'reset',
            child: Text(s.t('恢复默认', 'Restore default')),
          ),
        if (isUser)
          PopupMenuItem(
            value: 'delete',
            child: Text(
              s.t('删除', 'Delete'),
              style: const TextStyle(color: Colors.redAccent),
            ),
          ),
      ],
    );
  }

  /// 左侧赛道缩略图：画这条包自己的真实中心线轮廓。
  ///
  /// 优先用 p.centerline（包的经纬度点列）经 normalizeLatLon 等距投影，
  /// 这样每一条赛道——包括在线新增的包——显示的都是自己的真实形状，
  /// 而不是旗标占位符。仅当包没有中心线时，才回落到内置目录里按名字
  /// 匹配的示意轮廓；都没有才画旗标。
  Widget _packageThumb(TrackPackage p) {
    final outline = thumbOutlineFor(p);
    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      padding: const EdgeInsets.all(7),
      child: outline == null
          ? const Icon(Icons.flag_outlined, color: Colors.white38, size: 22)
          : CustomPaint(
              painter: _OutlineThumbPainter(
                points: outline,
                color: Colors.white.withValues(alpha: 0.85),
              ),
            ),
    );
  }

  Widget _badge(
    String label, {
    Color color = Colors.white70,
    bool filled = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: filled
            ? color.withValues(alpha: 0.16)
            : Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: filled
            ? Border.all(color: color.withValues(alpha: 0.45))
            : null,
      ),
      child: Text(
        label,
        style: TextStyle(
          color: filled ? color : Colors.white70,
          fontSize: 10.5,
        ),
      ),
    );
  }

  /// v1.5.9：核对状态筛选 chip（选中时高亮）。
  Widget _filterChip(String label, int value) {
    final selected = _verificationFilter == value;
    return GestureDetector(
      onTap: () => setState(() => _verificationFilter = value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF3B82F6)
              : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected
                ? const Color(0xFF3B82F6)
                : Colors.white.withValues(alpha: 0.15),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : Colors.white70,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}

/// 顶部版本卡片（截图样式，纯渲染，不碰服务与磁盘，可直接 widget 测试）：
/// 标题“赛道库” + 当前版本（manifest dataVersion，原样显示）+
/// 状态行（绿点已是最新 / 橙点有更新 / 灰点未检查或失败）+
/// [赛道库版本检测]（描边）与 [更新赛道库]（实心，有更新时可用）+
/// [从行程导入]（原样保留）。
class LibraryVersionCard extends StatelessWidget {
  final String dataVersion;
  final UpdateCheckResult? check;
  final bool checking;
  final bool applying;
  /// 更新进度：已处理条数 / 总条数（0 表示未知）。
  final int applyDone;
  final int applyTotal;
  final VoidCallback onVersionTap;
  final VoidCallback onCheck;
  final VoidCallback onUpdateAll;

  const LibraryVersionCard({
    super.key,
    required this.dataVersion,
    required this.check,
    required this.checking,
    required this.applying,
    this.applyDone = 0,
    this.applyTotal = 0,
    required this.onVersionTap,
    required this.onCheck,
    required this.onUpdateAll,
  });

  /// 状态标题：未检测 / 检测中 / 已是最新 / 发现新版本 / 检测失败。
  /// 版本号降级成右上角标签，状态与主操作才是这张卡的主体。
  String statusTitle(S s) {
    if (checking) return s.t('正在检测…', 'Checking…');
    final c = check;
    if (c == null) return s.t('尚未检测', 'Not checked yet');
    switch (c.status) {
      case UpdateCheckStatus.upToDate:
        return s.t('已是最新版本', 'Up to date');
      case UpdateCheckStatus.available:
        return c.remoteDataVersion.isEmpty
            ? s.t('发现新版本', 'New version available')
            : s.t(
                '发现新版本 ${c.remoteDataVersion}',
                'New version ${c.remoteDataVersion} available',
              );
      case UpdateCheckStatus.error:
        return s.t('检测失败', 'Check failed');
    }
  }

  /// 状态副文案：说明这次检测在做什么或结果含义，失败时是错误原文。
  String statusDetail(S s) {
    if (checking) return s.t('正在连接服务器', 'Connecting to server');
    if (applying) {
      if (applyTotal > 0) {
        return s.t(
          '正在下载第 $applyDone / $applyTotal 个赛道包…',
          'Downloading track package $applyDone of $applyTotal…',
        );
      }
      return s.t('正在准备下载…', 'Preparing to download…');
    }
    final c = check;
    if (c == null)
      return s.t('获取最新赛道数据与修复', 'Fetch the latest track data and fixes');
    switch (c.status) {
      case UpdateCheckStatus.upToDate:
        return s.t('本地赛道数据已与服务器一致', 'Local track data matches the server');
      case UpdateCheckStatus.available:
        return s.t(
          '${c.updates.length} 个包可更新',
          '${c.updates.length} packages can be updated',
        );
      case UpdateCheckStatus.error:
        return c.message;
    }
  }

  /// 状态圆点：已是最新绿、有更新琥珀、其余灰。
  Color get statusDotColor {
    final c = check;
    if (!checking && c != null) {
      switch (c.status) {
        case UpdateCheckStatus.upToDate:
          return const Color(0xFF34C759);
        case UpdateCheckStatus.available:
          return const Color(0xFFFFB020);
        case UpdateCheckStatus.error:
          return Colors.white38;
      }
    }
    return Colors.white38;
  }

  /// [更新赛道库] 按钮可用条件：检查出可更新包且不在检测/更新中。
  bool get updateButtonEnabled {
    final c = check;
    return !checking &&
        !applying &&
        c != null &&
        c.status == UpdateCheckStatus.available &&
        c.updates.isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final c = check;
    final available = c != null && c.status == UpdateCheckStatus.available;
    final upToDate = c != null && c.status == UpdateCheckStatus.upToDate;
    final failed = c != null && c.status == UpdateCheckStatus.error;
    final busy = checking || applying;

    // 一张卡一个主操作：检测中/更新中置灰；有更新→实心更新；
    // 已是最新→描边重检；未检测或失败→实心检测。
    final Widget action;
    if (busy) {
      action = FilledButton(
        onPressed: null,
        style: _actionStyle(accent),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white54,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              applying ? s.t('更新中…', 'Updating…') : s.t('检测中…', 'Checking…'),
            ),
          ],
        ),
      );
    } else if (available) {
      action = FilledButton(
        onPressed: updateButtonEnabled ? onUpdateAll : null,
        style: _actionStyle(accent),
        child: Text(
          c.remoteDataVersion.isEmpty
              ? s.t('更新赛道资源', 'Update track resources')
              : s.t(
                  '更新到 ${c.remoteDataVersion}',
                  'Update to ${c.remoteDataVersion}',
                ),
        ),
      );
    } else if (upToDate) {
      action = OutlinedButton(
        onPressed: onCheck,
        style: _outlineStyle(),
        child: Text(s.t('重新检测', 'Check again')),
      );
    } else {
      action = FilledButton(
        onPressed: onCheck,
        style: _actionStyle(accent),
        child: Text(
          failed
              ? s.t('重新检测', 'Check again')
              : s.t('检测更新', 'Check for updates'),
        ),
      );
    }

    return DriveTrackCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.map_outlined, color: accent, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.t('赛道资源', 'Track resources'),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.t('赛道数据与版本管理', 'Track data and version management'),
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              // 版本号降级为标签；仍可点，策展 gate 的入口不变。
              GestureDetector(
                onTap: onVersionTap,
                behavior: HitTestBehavior.opaque,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    dataVersion,
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              if (checking)
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                )
              else
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: statusDotColor,
                    shape: BoxShape.circle,
                  ),
                ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  statusTitle(s),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(left: 16),
            child: Text(
              statusDetail(s),
              style: const TextStyle(color: Colors.white38, fontSize: 12),
            ),
          ),
          // 更新中显示确定性进度：已处理 / 总数，用户能看到在动、没卡住。
          if (applying && applyTotal > 0) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: applyDone / applyTotal,
                minHeight: 5,
                backgroundColor: Colors.white.withValues(alpha: 0.08),
                color: accent,
              ),
            ),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerRight,
              child: Text(
                '$applyDone / $applyTotal',
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ),
          ],
          if (c != null && c.skippedUserModified.isNotEmpty) ...[
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.only(left: 16),
              child: Text(
                s.t(
                  '${c.skippedUserModified.length} 个包因本地改动未列入更新',
                  '${c.skippedUserModified.length} packages are excluded from updates due to local changes',
                ),
                style: const TextStyle(color: Colors.white30, fontSize: 11),
              ),
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(width: double.infinity, child: action),
        ],
      ),
    );
  }

  ButtonStyle _actionStyle(Color accent) => FilledButton.styleFrom(
    backgroundColor: accent,
    foregroundColor: Colors.white,
    disabledBackgroundColor: const Color(0xFF2A2D33),
    disabledForegroundColor: Colors.white38,
    minimumSize: const Size.fromHeight(42),
    textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  );

  ButtonStyle _outlineStyle() => OutlinedButton.styleFrom(
    foregroundColor: Colors.white,
    side: BorderSide(color: Colors.white.withValues(alpha: 0.22)),
    minimumSize: const Size.fromHeight(42),
    textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
  );
}

/// v1.6.0：赛道行里的“具体地点”。
///
/// 优先显示高德逆地理得到的短地名（区县 + 乡镇/街道），拿不到就回落成
/// 起终点经纬度；两者都没有时显示“地点待核”。同一地区的多条赛道靠这一行
/// 区分。逆地理结果按坐标千分位缓存，滚动重建不会重复请求；失败的坐标
/// 只尝试一次，避免无网络时反复打请求。
class _TrackPlaceLine extends StatefulWidget {
  const _TrackPlaceLine({required this.track});

  final TrackPackage track;

  static final Map<String, String> _cache = <String, String>{};
  static final Set<String> _tried = <String>{};

  @override
  State<_TrackPlaceLine> createState() => _TrackPlaceLineState();
}

class _TrackPlaceLineState extends State<_TrackPlaceLine> {
  String? _place;

  GeoPoint? get _anchor {
    final t = widget.track;
    if (t.start != null) return t.start;
    if (t.finish != null) return t.finish;
    if (t.centerline.isNotEmpty) return t.centerline.first;
    return null;
  }

  static String _keyFor(GeoPoint g) =>
      '${g.lat.toStringAsFixed(3)},${g.lon.toStringAsFixed(3)}';

  @override
  void initState() {
    super.initState();
    final g = _anchor;
    if (g == null) return;
    final key = _keyFor(g);
    final cached = _TrackPlaceLine._cache[key];
    if (cached != null) {
      // 首帧之前直接赋值，不走 setState。
      _place = cached;
      return;
    }
    _fetch(g, key);
  }

  Future<void> _fetch(GeoPoint g, String key) async {
    if (!_TrackPlaceLine._tried.add(key)) return;
    final r = await reverseGeocode(g.lat, g.lon);
    if (!mounted || r == null) return;
    _TrackPlaceLine._cache[key] = r.shortName;
    setState(() => _place = r.shortName);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = widget.track;
    final g = _anchor;
    final parts = <String>[
      if (t.region.isNotEmpty) t.region,
      if (_place != null && _place!.isNotEmpty) _place!,
      if (g != null) '${g.lat.toStringAsFixed(4)}, ${g.lon.toStringAsFixed(4)}',
    ];
    return Row(
      children: [
        const Icon(Icons.place_outlined, size: 13, color: Colors.white38),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            parts.isEmpty
                ? s.t('地点待核', 'Location pending')
                : s.t(
                    '地点：${parts.join(' · ')}',
                    'Location: ${parts.join(' · ')}',
                  ),
            style: const TextStyle(color: Colors.white54, fontSize: 12),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// 赛道库列表左侧缩略图：把目录归一化轮廓等比缩放到画布内。
class _OutlineThumbPainter extends CustomPainter {
  final List<Offset> points;
  final Color color;

  const _OutlineThumbPainter({required this.points, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    var minX = points.first.dx, maxX = points.first.dx;
    var minY = points.first.dy, maxY = points.first.dy;
    for (final p in points) {
      if (p.dx < minX) minX = p.dx;
      if (p.dx > maxX) maxX = p.dx;
      if (p.dy < minY) minY = p.dy;
      if (p.dy > maxY) maxY = p.dy;
    }
    final bw = (maxX - minX).abs() < 1e-6 ? 1.0 : (maxX - minX);
    final bh = (maxY - minY).abs() < 1e-6 ? 1.0 : (maxY - minY);
    final scale = (size.width / bw) < (size.height / bh)
        ? size.width / bw
        : size.height / bh;
    final dx = (size.width - bw * scale) / 2 - minX * scale;
    final dy = (size.height - bh * scale) / 2 - minY * scale;
    final path = Path()
      ..moveTo(points.first.dx * scale + dx, points.first.dy * scale + dy);
    for (var i = 1; i < points.length; i++) {
      path.lineTo(points[i].dx * scale + dx, points[i].dy * scale + dy);
    }
    path.close();
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_OutlineThumbPainter old) =>
      old.points != points || old.color != color;
}
