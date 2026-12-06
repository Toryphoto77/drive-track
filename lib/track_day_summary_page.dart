/// 赛道日汇总页：把同一条赛道、同一个自然日的各节记录聚合在一页。
///
/// 数据口径（全部本机）：
/// - 节次 = 当天该赛道的每条赛道行程（Trip），按 sessionNo 排序；
///   旧行程没有 sessionNo 时按时间顺序显示“第 N 节（未编号）”，
///   不回写数据；
/// - 圈数 / 计入圈 / 最佳圈来自每条的 lapsJson，与赛道分析页同口径；
/// - 每节的 setup（胎压 / 油量 / 天气）来自 track_day_logs.json，
///   未填的字段显示“未填”，不编默认值；
/// - 当日最佳圈 = 各节最佳圈的最小值；没有计入圈时显示占位。
import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'models.dart';
import 'store.dart';
import 'track_day_log.dart';
import 'track_timing.dart';

const Color _kBg = Color(0xFF121212);
const Color _kCard = Color(0xFF1E1E1E);

class TrackDaySummaryPage extends StatefulWidget {
  const TrackDaySummaryPage({
    super.key,
    required this.trackId,
    required this.trackName,
    required this.dayMs,
    required this.metas,
    required this.loadTrip,
  });

  final String trackId;
  final String trackName;

  /// 该赛道日里任意一节的时间戳（用于取自然日）。
  final int dayMs;
  final List<TripMeta> metas;
  final Future<Trip?> Function(String tripId) loadTrip;

  @override
  State<TrackDaySummaryPage> createState() => _TrackDaySummaryPageState();
}

class _TrackDaySummaryPageState extends State<TrackDaySummaryPage> {
  TrackDaySummary? _summary;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _failed = false);
    final setups = await TrackDayLogService.instance.loadAll();
    final byId = {for (final s in setups) s.tripId: s};
    final entries = <TrackDayEntry>[];
    for (final m in widget.metas) {
      if (m.demo || m.trackId != widget.trackId) continue;
      if (trackDayKey(m.startMs) != trackDayKey(widget.dayMs)) continue;
      final trip = await widget.loadTrip(m.id);
      if (trip == null) continue;
      entries.add(
        TrackDayEntry(
          meta: m,
          laps: trip.lapsJson.map((j) => Lap.fromJson(j)).toList(),
          setup: byId[m.id],
        ),
      );
    }
    if (!mounted) return;
    if (entries.isEmpty) {
      setState(() => _failed = true);
      return;
    }
    setState(() {
      _summary = summarizeTrackDay(
        trackId: widget.trackId,
        trackName: widget.trackName,
        dayMs: widget.dayMs,
        entries: entries,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final summary = _summary;
    return Scaffold(
      backgroundColor: _kBg,
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        title: Text(
          s.t(
            '${widget.trackName.isEmpty ? '赛道日' : widget.trackName} · 赛道日',
            '${widget.trackName.isEmpty ? 'Track day' : widget.trackName} · Track day',
          ),
        ),
      ),
      body: summary == null
          ? Center(
              child: _failed
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.event_busy,
                          color: Colors.white38,
                          size: 36,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          s.t('这一天没有可汇总的赛道记录', 'No track sessions on this day'),
                          style: const TextStyle(color: Colors.white70),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: _load,
                          child: Text(s.t('重新读取', 'Reload')),
                        ),
                      ],
                    )
                  : const CircularProgressIndicator(strokeWidth: 2.5),
            )
          : ListView(
              padding: withAppBarTopInset(
                context,
                const EdgeInsets.fromLTRB(16, 12, 16, 24),
              ),
              children: [
                _overviewCard(summary, s),
                const SizedBox(height: 12),
                for (final e in summary.entries) ...[
                  _sessionCard(e, s),
                  const SizedBox(height: 10),
                ],
                const SizedBox(height: 4),
                Text(
                  s.t(
                    '口径：全部为本机实测记录；节次按当天该赛道记录时间排序，'
                        'setup 未填字段显示“未填”，不编默认值。',
                    'All data is local. Sessions are ordered by time on this track; '
                        'empty setup fields show as "not set" and are never filled with defaults.',
                  ),
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ],
            ),
    );
  }

  Widget _overviewCard(TrackDaySummary sum, S s) {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t('${sum.dayKey} 赛道日', 'Track day ${sum.dayKey}'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _stat(s.t('节数', 'Sessions'), '${sum.entries.length}'),
              ),
              Expanded(
                child: _stat(
                  s.t('总圈数', 'Laps'),
                  '${sum.countedLaps} / ${sum.totalLaps}',
                ),
              ),
              Expanded(
                child: _stat(
                  s.t('当日最佳圈', 'Best lap'),
                  sum.bestLapMs == null
                      ? '--:--.---'
                      : LapTimer.formatLapTime(sum.bestLapMs!),
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sessionCard(TrackDayEntry e, S s) {
    final no = e.meta.sessionNo;
    final setup = e.setup;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                no == null
                    ? s.t('第 ${_orderOf(e)} 节（未编号）', 'Session ${_orderOf(e)} (unnumbered)')
                    : s.t('第 $no 节', 'Session $no'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              Text(
                _fmtTime(e.meta.startMs),
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: _stat(s.t('圈数', 'Laps'), '${e.countedLaps} / ${e.laps.length}'),
              ),
              Expanded(
                child: _stat(
                  s.t('最佳圈', 'Best'),
                  e.bestLapMs == null
                      ? '--:--.---'
                      : LapTimer.formatLapTime(e.bestLapMs!),
                ),
              ),
              Expanded(
                child: _stat(
                  s.t('时长', 'Duration'),
                  _fmtDur(e.meta.endMs - e.meta.startMs),
                ),
              ),
            ],
          ),
          const Divider(color: Colors.white12, height: 18),
          if (setup == null || !setup.hasAnyValue)
            Text(
              s.t('setup：未记录', 'Setup: not recorded'),
              style: const TextStyle(color: Colors.white38, fontSize: 12),
            )
          else
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                _setupItem(
                  s.t('前胎压', 'Front'),
                  setup.tireFrontKpa == null
                      ? s.t('未填', 'n/a')
                      : '${setup.tireFrontKpa!.toStringAsFixed(0)} kPa',
                ),
                _setupItem(
                  s.t('后胎压', 'Rear'),
                  setup.tireRearKpa == null
                      ? s.t('未填', 'n/a')
                      : '${setup.tireRearKpa!.toStringAsFixed(0)} kPa',
                ),
                _setupItem(
                  s.t('油量', 'Fuel'),
                  setup.fuelPercent == null
                      ? s.t('未填', 'n/a')
                      : '${setup.fuelPercent!.toStringAsFixed(0)}%',
                ),
                if (setup.weather.trim().isNotEmpty)
                  _setupItem(s.t('天气', 'Weather'), setup.weather.trim()),
              ],
            ),
        ],
      ),
    );
  }

  /// 未编号行程在当日列表中的位置（1-based），仅用于展示。
  int _orderOf(TrackDayEntry e) =>
      (_summary?.entries.indexOf(e) ?? 0) + 1;

  Widget _setupItem(String label, String value) => Text(
    '$label：$value',
    style: const TextStyle(color: Colors.white70, fontSize: 12),
  );

  Widget _stat(String label, String value, {Color? color}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: const TextStyle(color: Colors.white54, fontSize: 11)),
      const SizedBox(height: 2),
      Text(
        value,
        style: TextStyle(
          color: color ?? Colors.white,
          fontSize: 15,
          fontWeight: FontWeight.bold,
        ),
      ),
    ],
  );

  Widget _card({required Widget child}) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: _kCard,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
    ),
    child: child,
  );
}

String _fmtTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

String _fmtDur(int ms) {
  final min = ms ~/ 60000;
  if (min < 60) return '$min 分';
  return '${min ~/ 60} 时 ${min % 60} 分';
}
