/// v1.2.1：赛道专门入口页（新建）。
///
/// 赛道相关的信息全部收进这一个页面，记录页只留一个醒目的
/// “赛道记录数据分析”入口跳过来，不再把赛道卡片、赛道分析散落
/// 在记录页各处。本页不再提供赛道库入口（左抽屉的库入口保留）。
///
/// 内容：
/// - 我的赛道行程列表：按赛道分组，每组含该赛道的最佳圈
///   （组内各行程最佳圈的最小值；无计入圈时写“暂无圈速”，不编数）。
/// - 赛道分析入口（最新赛道行程分析；点组内某条行程进该行程的
///   赛道分析页，即赛道结束页）。
/// - 赛道模式说明（含 OBD 通道说明与扇区诚实口径）。
///
/// 数据口径：
/// - 演示行程不进本页：调用方传入的 metas 应已排除 demo，
///   本页再按 isTrackMode 过滤一次，双保险；演示行程不计入
///   任何一组的最佳圈与行程数。
/// - 扇区口径：官方扇区 0 条可核实（track_sector_data.dart 文件头：
///   本轮 21 条全部空缺）；估算的标“估算分段”、待核的标“扇区待核”，
///   绝不冒充官方。赛道行程不评分。

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'models.dart';
import 'store.dart';
import 'track_analysis_page.dart';
import 'track_day_summary_page.dart';
import 'track_sector_data.dart';
import 'track_sector_evidence.dart';
import 'track_timing.dart';

const Color _kBg = Color(0xFF121212);
const Color _kCard = Color(0xFF1E1E1E);
const Color _kBorder = Color(0xFFFFFFFF);

/// 赛道页。
class TrackHomePage extends StatefulWidget {
  /// 全部行程索引（调用方已排除演示行程；本页仍按 demo 再过滤一次）。
  final List<TripMeta> metas;

  /// 行程 id → 该行程最佳圈（毫秒；null = 无计入圈），由调用方
  /// 的 _refreshTrackBestLaps 维护，加载中/无圈时均为 null。
  final Map<String, int?> bestLapMsByTripId;

  /// 按行程 id 加载完整 Trip（用于进赛道分析页与从行程导入赛道）。
  final Future<Trip?> Function(String tripId) loadTrip;

  /// 删除一条赛道行程（真实落盘由调用方完成）；返回 true 时本页移除。
  final Future<bool> Function(TripMeta meta)? onDeleteTrip;

  /// v1.8.7：透传给赛道分析页的视频同步入口；不传则隐藏该入口。
  final Store? store;

  const TrackHomePage({
    super.key,
    required this.metas,
    required this.bestLapMsByTripId,
    required this.loadTrip,
    this.onDeleteTrip,
    this.store,
  });

  @override
  State<TrackHomePage> createState() => _TrackHomePageState();
}

class _TrackHomePageState extends State<TrackHomePage> {
  /// 已删除的行程 id：删除成功后立即从本页移除，不必等整页重载。
  final Set<String> _deleted = {};

  /// 本机分段证据（异步读入）：用于把“已采纳”的证据覆盖到分段标注。
  List<SectorEvidence> _evidence = const [];

  @override
  void initState() {
    super.initState();
    _loadEvidence();
  }

  Future<void> _loadEvidence() async {
    try {
      final list = await SectorEvidenceService.instance.loadAll();
      if (!mounted) return;
      setState(() => _evidence = list);
    } catch (_) {
      // 本机证据文件损坏时保持空，分组卡片按内置估算 / 待核显示。
    }
  }

  TrackSectorData? _sectorFor(String? trackId) {
    if (trackId == null) return null;
    return resolveSectorData(trackId, _evidence);
  }

  List<TripMeta> get _trackTrips {
    final list = widget.metas
        .where(
          (m) =>
              m.isTrackMode && !m.demo && !_deleted.contains(m.id),
        )
        .toList()
      ..sort((a, b) => b.startMs.compareTo(a.startMs));
    return list;
  }

  /// 删除一条赛道行程（测试留下的空记录多，需要就地清理）。
  /// 先二次确认；真实落盘失败时保留行并提示，不假装删掉。
  Future<void> _confirmDelete(BuildContext context, TripMeta m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        title: Text(S.current.t('删除这条赛道记录？', 'Delete this track record?')),
        content: Text(
          '${_fmtDate(m.startMs)}\n'
          '${(m.distanceM / 1000).toStringAsFixed(2)} km\n'
          '删除后不可恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(S.current.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('删除',
              style: TextStyle(color: Color(0xFFFF5252)),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final done = await widget.onDeleteTrip?.call(m) ?? false;
    if (!mounted) return;
    if (done) {
      setState(() => _deleted.add(m.id));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.current.t('删除失败，记录仍在', 'Delete failed, record kept'))),
      );
    }
  }

  /// v1.8.5 test27：点按即进（零等待）。行程与圈速在读入页异步加载，
  /// 不再在点击处 await loadTrip + 全量 Lap.fromJson（此前 3~5 秒无反馈）。
  void _openTripAnalysis(BuildContext context, TripMeta m) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            _TrackAnalysisLauncher(
              meta: m,
              metas: widget.metas,
              loadTrip: widget.loadTrip,
              store: widget.store,
            ),
      ),
    );
  }

  /// 赛道日汇总：按该赛道当天各节聚合（节次 / 圈数 / 最佳圈 / setup）。
  void _openTrackDay(BuildContext context, TripMeta m) {
    final trackId = m.trackId;
    if (trackId == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TrackDaySummaryPage(
          trackId: trackId,
          trackName: m.trackName,
          dayMs: m.startMs,
          metas: widget.metas,
          loadTrip: widget.loadTrip,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final trackTrips = _trackTrips;
    // 按赛道分组：key 为 trackId（无 id 时按赛道名兜底）。
    final groups = <String, List<TripMeta>>{};
    for (final m in trackTrips) {
      final key = (m.trackId != null && m.trackId!.isNotEmpty)
          ? m.trackId!
          : m.trackName;
      (groups[key] ??= []).add(m);
    }
    final groupKeys = groups.keys.toList()
      ..sort(
        (a, b) => groups[b]!.first.startMs.compareTo(groups[a]!.first.startMs),
      );

    return Scaffold(
      backgroundColor: _kBg,
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        title: Text(s.t('赛道记录数据分析', 'Track analysis')),
        actions: [
          IconButton(
            tooltip: s.t('赛道模式说明', 'Track mode guide'),
            onPressed: _showModeGuide,
            icon: const Icon(Icons.info_outline, color: Colors.white54),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: withAppBarTopInset(
          context,
          const EdgeInsets.fromLTRB(16, 12, 16, 24),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (trackTrips.isNotEmpty) ...[
              _latestCard(context, trackTrips),
              const SizedBox(height: 18),
            ],
            Text(
              s.t('我的赛道行程 · 按赛道分组', 'My sessions · by track'),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            if (trackTrips.isEmpty)
              Text(
                s.t(
                  '暂无赛道行程\n去首页选赛道开始一次记录',
                  'No track sessions yet\nChoose a track on Home to start',
                ),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white54, fontSize: 13),
              )
            else
              for (final key in groupKeys) ...[
                _groupCard(context, groups[key]!),
                const SizedBox(height: 12),
              ],
          ],
        ),
      ),
    );
  }

  /// 最近一次记录就是主分析入口，避免再单列一张功能重复的分析卡。
  Widget _latestCard(BuildContext context, List<TripMeta> trackTrips) {
    final s = S.of(context);
    final latest = trackTrips.first;
    final latestKey = (latest.trackId?.isNotEmpty ?? false)
        ? latest.trackId!
        : latest.trackName;
    TripMeta? previous;
    for (final m in trackTrips.skip(1)) {
      final key = (m.trackId?.isNotEmpty ?? false) ? m.trackId! : m.trackName;
      if (key == latestKey && widget.bestLapMsByTripId[m.id] != null) {
        previous = m;
        break;
      }
    }
    final best = widget.bestLapMsByTripId[latest.id];
    final previousBest = previous == null
        ? null
        : widget.bestLapMsByTripId[previous.id];
    final deltaMs = best == null || previousBest == null
        ? null
        : best - previousBest;
    final deltaText = deltaMs == null
        ? null
        : deltaMs == 0
        ? s.t('与上次最佳圈持平', 'Same best lap as last time')
        : deltaMs < 0
        ? s.t(
            '较上次快 ${(-deltaMs / 1000).toStringAsFixed(3)} 秒',
            '${(-deltaMs / 1000).toStringAsFixed(3)}s faster than last time',
          )
        : s.t(
            '较上次慢 ${(deltaMs / 1000).toStringAsFixed(3)} 秒',
            '${(deltaMs / 1000).toStringAsFixed(3)}s slower than last time',
          );
    final trackName = latest.trackName.isEmpty
        ? s.t('赛道行程', 'Track session')
        : latest.trackName;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _openTripAnalysis(context, latest),
        borderRadius: BorderRadius.circular(14),
        child: _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.flag_outlined,
                    size: 17,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    s.t('最近一次记录', 'Latest session'),
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                  const Spacer(),
                  Text(
                    s.t('点按分析', 'Analyze'),
                    style: const TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                  const Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: Colors.white38,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                trackName,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${_fmtDate(latest.startMs)}'
                '${latest.sessionNo == null ? '' : s.t(' · 第 ${latest.sessionNo} 节', ' · Session ${latest.sessionNo}')}',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.t('最佳圈', 'BEST LAP'),
                          style: const TextStyle(
                            color: Colors.white38,
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          best == null
                              ? s.t('暂无圈速', 'No lap')
                              : LapTimer.formatLapTime(best),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 30,
                            height: 1,
                            fontWeight: FontWeight.bold,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '${(latest.distanceM / 1000).toStringAsFixed(2)} km\n'
                    '${_fmtDur(latest.endMs - latest.startMs)}',
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                      height: 1.6,
                    ),
                  ),
                ],
              ),
              if (deltaText != null) ...[
                const SizedBox(height: 12),
                Text(
                  deltaText,
                  style: TextStyle(
                    color: deltaMs! < 0
                        ? Colors.greenAccent
                        : deltaMs > 0
                        ? Colors.orangeAccent
                        : Colors.white54,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 长篇规则说明默认折叠，需要时从顶栏展开，不挤占成绩首屏。
  void _showModeGuide() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _kCard,
      showDragHandle: true,
      builder: (ctx) {
        final s = S.of(ctx);
        final items = [
          s.t(
            '赛道模式在汽车 / 摩托 / 卡丁车下计时，骑行不进赛道计时；开始记录前仍需外接定位就绪。',
            'Track timing supports car, moto and kart. External GPS must be ready before recording.',
          ),
          s.t('赛道行程不评分。', 'Track sessions are not scored.'),
          s.t(
            'OBD 通道：连接 ELM327 后记录实测车速 / 转速 / 油门 / 水温；未连接时不反推曲线。',
            'OBD: an ELM327 supplies measured speed, RPM, throttle and coolant data. Missing channels are never inferred.',
          ),
          s.t(
            '扇区：估算的标“估算分段”，待核的标“扇区待核”。',
            'Estimated and unverified sectors are labelled explicitly.',
          ),
        ];
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.t('赛道模式说明', 'Track mode guide'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 14),
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      '· $item',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                        height: 1.5,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _groupCard(BuildContext context, List<TripMeta> trips) {
    final first = trips.first;
    final name = first.trackName.isEmpty ? '赛道行程' : first.trackName;
    final bests = trips
        .map((m) => widget.bestLapMsByTripId[m.id])
        .whereType<int>()
        .toList();
    final groupBest = bests.isEmpty
        ? null
        : bests.reduce((a, b) => a < b ? a : b);
    final sector = _sectorFor(first.trackId);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Text('${trips.length} 趟',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
              IconButton(
                tooltip: '赛道日汇总',
                visualDensity: VisualDensity.compact,
                onPressed: () => _openTrackDay(context, first),
                icon: const Icon(
                  Icons.event_note_outlined,
                  size: 18,
                  color: Colors.white54,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            groupBest == null
                ? '最佳圈：暂无圈速'
                : '最佳圈：${LapTimer.formatLapTime(groupBest)}',
            style: TextStyle(
              color: Theme.of(context).colorScheme.primary,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            sector == null
                ? '扇区待核：未查到该赛道扇区数据'
                : '${sector.sourceLabel}：${sector.note}',
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
          const Divider(color: Colors.white12, height: 20),
          for (final m in trips)
            InkWell(
              onTap: () => _openTripAnalysis(context, m),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${_fmtDate(m.startMs)}'
                            '${m.sessionNo == null ? '' : ' · 第 ${m.sessionNo} 节'}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${(m.distanceM / 1000).toStringAsFixed(2)} km · ${_fmtDur(m.endMs - m.startMs)}',
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      widget.bestLapMsByTripId[m.id] == null
                          ? '暂无圈速'
                          : LapTimer.formatLapTime(
                              widget.bestLapMsByTripId[m.id]!,
                            ),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    IconButton(
                      tooltip: '删除记录',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _confirmDelete(context, m),
                      icon: const Icon(
                        Icons.delete_outline,
                        size: 18,
                        color: Colors.white38,
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: Colors.white54,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _card({required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _kCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _kBorder.withValues(alpha: 0.14)),
      ),
      child: child,
    );
  }
}

String _fmtDate(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

String _fmtDur(int ms) {
  final s = ms ~/ 1000;
  if (s < 60) return '$s 秒';
  final m = s ~/ 60;
  if (m < 60) return '$m 分 ${s % 60} 秒';
  return '${m ~/ 60} 时 ${m % 60} 分';
}

/// v1.8.5 test27：赛道分析零等待入口。
///
/// 点按先 push 本页（骨架 + 加载态），行程文件与全部圈速在页面内
/// 异步读取；读完原地换成 [TrackAnalysisPage]（不再二次路由）。
/// 之前在看板上 await loadTrip + Lap.fromJson 全量解析，点按后
/// 3~5 秒无任何反馈。
class _TrackAnalysisLauncher extends StatefulWidget {
  final TripMeta meta;
  final List<TripMeta> metas;
  final Future<Trip?> Function(String tripId) loadTrip;
  final Store? store;

  const _TrackAnalysisLauncher({
    required this.meta,
    required this.metas,
    required this.loadTrip,
    this.store,
  });

  @override
  State<_TrackAnalysisLauncher> createState() => _TrackAnalysisLauncherState();
}

class _TrackAnalysisLauncherState extends State<_TrackAnalysisLauncher> {
  Trip? _trip;
  List<Lap>? _laps;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _failed = false;
    try {
      final trip = await widget.loadTrip(widget.meta.id);
      if (!mounted) return;
      if (trip == null) {
        setState(() => _failed = true);
        return;
      }
      final laps = trip.lapsJson.map((j) => Lap.fromJson(j)).toList();
      if (!mounted) return;
      setState(() {
        _trip = trip;
        _laps = laps;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final trip = _trip;
    final laps = _laps;
    if (trip != null && laps != null) {
      return TrackAnalysisPage(
        trip: trip,
        laps: laps,
        sameTrackTrips: widget.metas,
        loadTrip: widget.loadTrip,
        store: widget.store,
      );
    }
    return Scaffold(
      backgroundColor: _kBg,
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(S.of(context).t('赛道分析', 'Track analysis'))),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_failed) ...[
              const Icon(Icons.error_outline, color: Colors.white54, size: 36),
              const SizedBox(height: 12),
              Text('行程文件读取失败',
                style: TextStyle(color: Colors.white, fontSize: 15),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () {
                  setState(() {});
                  _load();
                },
                child: Text(S.of(context).t('重试', 'Retry')),
              ),
            ] else ...[
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(height: 14),
              Text('正在读取行程…',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
