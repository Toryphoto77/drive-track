/// 赛道资源里的分段候选工作台。
///
/// 两条候选来源：
/// 1. 本机该赛道的多圈实测 → Max-Speed 速度峰聚类（A）；
/// 2. 赛道包中心线 → 低曲率直道末端几何估算（B）。
///
/// 候选只展示，不自动覆盖赛道库；用户点“确认采纳”后才写成本机
/// 已审核证据（含 gates / confidence / evidenceRef），并把分段点
/// 回传给赛道包编辑器保存。
import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'models.dart';
import 'store.dart';
import 'track_library.dart';
import 'track_sector_auto.dart';
import 'track_sector_data.dart';
import 'track_sector_evidence.dart';
import 'track_timing.dart';

class TrackSectorWorkbenchPage extends StatefulWidget {
  final TrackPackage package;

  const TrackSectorWorkbenchPage({super.key, required this.package});

  @override
  State<TrackSectorWorkbenchPage> createState() =>
      _TrackSectorWorkbenchPageState();
}

class _TrackSectorWorkbenchPageState extends State<TrackSectorWorkbenchPage> {
  bool _busy = false;
  String? _error;
  AutoSectorResult? _candidate;
  TrackSectorSource _candidateSource = TrackSectorSource.autoMaxSpeed;
  String _sourceRef = '';

  Future<void> _generateFromTrips() async {
    setState(() {
      _busy = true;
      _error = null;
      _candidate = null;
    });
    try {
      final store = Store();
      await store.init();
      final index = await store.loadIndex();
      final matched = index
          .where(
            (m) =>
                m.isTrackMode &&
                (m.trackId == widget.package.id ||
                    (m.trackId == null && m.trackName == widget.package.nameCn)),
          )
          .toList();
      if (matched.isEmpty) {
        throw const FormatError('本机还没有这条赛道的赛道模式行程');
      }
      final points = <TrackPoint>[];
      final laps = <Lap>[];
      for (final m in matched) {
        final trip = await store.loadTrip(m.id);
        if (trip == null) continue;
        points.addAll(trip.points);
        laps.addAll(trip.lapsJson.map(Lap.fromJson));
      }
      points.sort((a, b) => a.timeMs.compareTo(b.timeMs));
      if (laps.isEmpty && points.length >= 2) {
        laps.add(
          Lap(
            number: 1,
            startMs: points.first.timeMs,
            endMs: points.last.timeMs,
            durationMs: points.last.timeMs - points.first.timeMs,
            pausedMs: 0,
            dwellNotCounted: false,
            sectorsMs: const [],
          ),
        );
      }
      final result = autoMaxSpeedSplits(points, laps: laps);
      if (result == null) {
        throw const FormatError(
          '本机行程不足以聚类出稳定速度峰，请至少跑两圈再试',
        );
      }
      setState(() {
        _candidate = result;
        _candidateSource = TrackSectorSource.autoMaxSpeed;
        _sourceRef =
            '本机 ${matched.length} 条赛道行程 / ${laps.length} 圈 Max-Speed 聚类';
      });
    } on FormatError catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = '生成候选失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _generateFromCenterline() {
    setState(() {
      _busy = true;
      _error = null;
      _candidate = null;
    });
    try {
      final result = autoGeometricSplitsFromCenterline(widget.package.centerline);
      if (result == null) {
        throw const FormatError(
          '中心线不足或没有明显直道，不能生成几何估算分段',
        );
      }
      setState(() {
        _candidate = result;
        _candidateSource = TrackSectorSource.estimated;
        _sourceRef = '赛道包 ${widget.package.id} 中心线几何估算';
      });
    } on FormatError catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = '生成候选失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _approve() async {
    final candidate = _candidate;
    if (candidate == null) return;
    setState(() => _busy = true);
    try {
      final data = candidate.toTrackSectorData(
        widget.package.id,
        layoutId: widget.package.id,
        evidenceRef: _sourceRef,
        source: _candidateSource,
      );
      final kind = switch (_candidateSource) {
        TrackSectorSource.autoMaxSpeed => SectorEvidenceKind.autoMaxSpeed,
        TrackSectorSource.estimated => SectorEvidenceKind.geometryEstimated,
        TrackSectorSource.official => SectorEvidenceKind.officialSource,
        TrackSectorSource.measured => SectorEvidenceKind.measured,
        TrackSectorSource.pending => SectorEvidenceKind.measured,
      };
      final evidence = await SectorEvidenceService.instance.submit(
        trackId: widget.package.id,
        kind: kind,
        boundaries: data.fractionsFromGates,
        sourceRef: _sourceRef,
        submitterNote: candidate.note,
        gates: data.gates,
        confidence: data.confidence,
        layoutId: widget.package.id,
      );
      await SectorEvidenceService.instance.review(
        evidence.id,
        status: SectorEvidenceStatus.approved,
        reviewNote: '赛道资源页人工确认',
      );
      if (!mounted) return;
      Navigator.of(context).pop(data);
    } catch (e) {
      if (mounted) setState(() => _error = '保存候选失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.current;
    final candidate = _candidate;
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: DtAppBar(title: Text(s.t('分段候选', 'Sector candidates'))),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.package.nameCn,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '候选不会自动覆盖赛道库；确认采纳后才写入本机证据并回传赛道包。',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('sectorCandidateFromTrips'),
                  onPressed: _busy ? null : _generateFromTrips,
                  icon: const Icon(Icons.timeline),
                  label: Text(s.t('本机多圈生成', 'From my laps')),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('sectorCandidateFromCenterline'),
                  onPressed: _busy || !widget.package.hasCenterline
                      ? null
                      : _generateFromCenterline,
                  icon: const Icon(Icons.route_outlined),
                  label: Text(s.t('中心线估算', 'From centerline')),
                ),
              ],
            ),
            if (_busy) ...[
              const SizedBox(height: 16),
              const Center(child: CircularProgressIndicator()),
            ],
            if (_error != null) ...[
              const SizedBox(height: 16),
              Text(
                _error!,
                style: const TextStyle(color: Colors.amber, fontSize: 13),
              ),
            ],
            if (candidate != null) ...[
              const SizedBox(height: 16),
              _card(
                title: _candidateSource == TrackSectorSource.autoMaxSpeed
                    ? '实测自动分段（Max-Speed）'
                    : '估算分段（几何直道末端）',
                children: [
                  _line('置信度 ${(candidate.confidence * 100).round()}%'),
                  _line(_sourceRef),
                  const SizedBox(height: 6),
                  _line(candidate.note),
                  const SizedBox(height: 8),
                  for (final g in candidate.gates)
                    _line(
                      '${g.label} · 圈内 ${(g.fraction * 100).toStringAsFixed(1)}% · '
                      '${g.point.lat.toStringAsFixed(5)}, '
                      '${g.point.lon.toStringAsFixed(5)}',
                    ),
                ],
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const ValueKey('sectorCandidateApprove'),
                onPressed: _busy ? null : _approve,
                child: Text(s.t('确认采纳并应用', 'Approve and apply')),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _card({required String title, required List<Widget> children}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1C1C1E),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  Widget _line(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
      text,
      style: const TextStyle(color: Colors.white70, fontSize: 13),
    ),
  );
}

class FormatError implements Exception {
  final String message;
  const FormatError(this.message);

  @override
  String toString() => message;
}
