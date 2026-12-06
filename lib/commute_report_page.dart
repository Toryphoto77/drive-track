import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'card_style.dart';
import 'commute_report.dart';
import 'models.dart';
import 'store.dart';

/// 通勤与常去地点周报：识别家 / 公司 / 常走路线，给出本周通勤次数、
/// 平均耗时与环比。数据只来自本机历史行程，不联网。
class CommuteReportPage extends StatefulWidget {
  final List<TripMeta> metas;
  final Future<Trip?> Function(String id) loadTrip;

  const CommuteReportPage({
    super.key,
    required this.metas,
    required this.loadTrip,
  });

  @override
  State<CommuteReportPage> createState() => _CommuteReportPageState();
}

class _CommuteReportPageState extends State<CommuteReportPage> {
  CommuteWeekReport? _report;
  bool _loading = true;
  int _loaded = 0;
  int _failed = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final cutoff = now - 28 * 24 * 3600 * 1000;
    final recent = widget.metas
        .where((m) => m.startMs >= cutoff && !m.demo)
        .take(80)
        .toList();
    final trips = <CommuteTrip>[];
    var failed = 0;
    for (final m in recent) {
      final t = await widget.loadTrip(m.id);
      if (t == null || t.points.length < 2) {
        failed++;
        continue;
      }
      trips.add(commuteTripFromTrip(t));
    }
    if (!mounted) return;
    setState(() {
      _report = analyzeCommute(trips, nowMs: now);
      _loaded = trips.length;
      _failed = failed;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final r = _report;
    return Scaffold(
      appBar: DtAppBar(
        title: Text(s.t('通勤与常去地点', 'Commute & places')),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                _card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.t('本周通勤', 'This week'),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (r == null || !r.available)
                        Text(
                          r?.reason ??
                              s.t('近 4 周数据不足', 'Not enough data in 4 weeks'),
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 13,
                          ),
                        )
                      else ...[
                        _row(
                          s.t('通勤次数', 'Commute trips'),
                          '${r.thisWeek.trips} ${s.t('次', 'trips')}',
                          r.tripsWow == null
                              ? null
                              : wowLabel(
                                  r.tripsWow!,
                                  unit: s.t('次', 'trips'),
                                ),
                        ),
                        _row(
                          s.t('平均耗时', 'Average time'),
                          commuteDurationLabel(r.thisWeek.avgDurationMs),
                          r.durationWowMs == null
                              ? null
                              : '${r.durationWowMs! > 0 ? '+' : ''}'
                                    '${(r.durationWowMs! / 60000).round()} ${s.t('分钟', 'min')}',
                        ),
                        _row(
                          s.t('通勤里程', 'Commute distance'),
                          '${r.thisWeek.distanceKm.toStringAsFixed(1)} km',
                          null,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${s.t('家', 'Home')}：${r.home?.label ?? '—'}'
                          ' · ${s.t('公司', 'Work')}：${r.work?.label ?? '—'}',
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (r != null && r.frequentRoutes.isNotEmpty)
                  _card(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.t('常走路线', 'Frequent routes'),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        for (final route in r.frequentRoutes)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.alt_route,
                                  size: 16,
                                  color: Colors.white38,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '${route.from.label} → ${route.to.label}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                                Text(
                                  '${route.trips} ${s.t('次', 't')} · '
                                  '${commuteDurationLabel(route.avgDurationMs)}',
                                  style: const TextStyle(
                                    color: Colors.white54,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                  child: Text(
                    s.t(
                      '已分析 $_loaded 趟本机行程${_failed > 0 ? '，$_failed 趟读取失败' : ''}。只识别家/公司/常走路线，不联网、不上传。',
                      'Analyzed $_loaded local trips${_failed > 0 ? ' ($_failed failed)' : ''}. No network, no upload.',
                    ),
                    style: const TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _card({required Widget child}) => Container(
    margin: const EdgeInsets.symmetric(vertical: 4),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: CardStyle.cardColor,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: CardStyle.borderColor),
    ),
    child: child,
  );

  Widget _row(String label, String value, String? wow) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: Colors.white60, fontSize: 13),
          ),
        ),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (wow != null) ...[
          const SizedBox(width: 8),
          Text(
            wow,
            style: const TextStyle(color: Colors.white38, fontSize: 11),
          ),
        ],
      ],
    ),
  );
}
