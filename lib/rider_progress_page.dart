/// 车手进步曲线页。
///
/// 从本机赛道行程里，按赛道分组抽出每场“最佳计入圈”，画成时间趋势曲线：
/// 个人最佳 / 最近一场 / 趋势方向 / 近段 vs 早段平均。数据全部来自本机
/// 真实行程（经 loadTrip 回调），本页不联网、不编未测到的圈速。
///
/// 口径与 [rider_progress.dart] 一致：只统计计入成绩的圈（Lap.counted），
/// 样本不足不给趋势结论；演示行程排除。
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'card_style.dart';
import 'models.dart';
import 'rider_progress.dart';
import 'store.dart';
import 'track_timing.dart';

/// 进步曲线页。行程元数据由调用方传入，完整行程经 [loadTrip] 提供。
class RiderProgressPage extends StatefulWidget {
  final List<TripMeta> metas;
  final Future<Trip?> Function(String id) loadTrip;

  const RiderProgressPage({
    super.key,
    required this.metas,
    required this.loadTrip,
  });

  @override
  State<RiderProgressPage> createState() => _RiderProgressPageState();
}

class _RiderProgressPageState extends State<RiderProgressPage> {
  bool _loading = true;

  /// 按赛道分组的场次（trackId 为空的赛道行程归到 trackName，仍可比较）。
  final Map<String, List<RiderSession>> _byTrack = {};
  String? _selectedKey;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    for (final m in widget.metas) {
      if (m.demo || !m.isTrackMode) continue;
      final trip = await widget.loadTrip(m.id);
      if (trip == null) continue;
      final laps = trip.lapsJson
          .map((j) => Lap.fromJson(j))
          .where((l) => l.counted)
          .map((l) => l.durationMs)
          .toList();
      if (laps.isEmpty) continue;
      final best = laps.reduce(math.min);
      final key = (m.trackId ?? '').isNotEmpty
          ? m.trackId!
          : (m.trackName.isNotEmpty ? 'name:${m.trackName}' : 'id:${m.id}');
      final name = m.trackName.isNotEmpty ? m.trackName : '赛道';
      _byTrack.putIfAbsent(key, () => []).add(
            RiderSession(
              id: m.id,
              startMs: m.startMs,
              trackId: m.trackId,
              trackName: name,
              bestLapMs: best,
              score: m.score,
            ),
          );
    }
    // 默认选场次最多的赛道（最可能看出趋势）。
    if (_byTrack.isNotEmpty) {
      final sorted = _byTrack.entries.toList()
        ..sort((a, b) => b.value.length.compareTo(a.value.length));
      _selectedKey = sorted.first.key;
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      appBar: DtAppBar(title: Text(s.t('车手进步曲线', 'Progress curve'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _byTrack.isEmpty
          ? _empty(context, s)
          : _content(s),
    );
  }

  Widget _empty(BuildContext context, S s) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: DriveTrackCard(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.trending_up, size: 40, color: Colors.white30),
                const SizedBox(height: 12),
                Text(
                  s.t('还没有足够的赛道圈速', 'Not enough lap data yet'),
                  style: const TextStyle(color: Colors.white70, fontSize: 14),
                ),
                const SizedBox(height: 6),
                Text(
                  s.t(
                    '在同一条赛道记录至少 3 场、每场有计入成绩的圈，就能看到进步曲线。',
                    'Record 3+ sessions with counted laps on the same track to see your progress.',
                  ),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white38, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _content(S s) {
    final sessions = _byTrack[_selectedKey] ?? const <RiderSession>[];
    final trackName = sessions.isNotEmpty ? sessions.first.trackName : '';
    final series = buildLapProgress(sessions, trackName: trackName);
    final recent = movingAverageBestLap(series.points, window: 5);
    final vsEarly = recentVsEarlierMs(series.points, segment: 3);

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      children: [
        // 赛道选择（横向 chip，按场次降序）。
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final entry in _byTrack.entries.toList()
                ..sort((a, b) => b.value.length.compareTo(a.value.length)))
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(
                      '${entry.value.first.trackName} · ${entry.value.length}',
                    ),
                    selected: entry.key == _selectedKey,
                    onSelected: (_) =>
                        setState(() => _selectedKey = entry.key),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _statCard(s, series),
        const SizedBox(height: 10),
        DriveTrackCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                s.t('圈速趋势', 'Lap time trend'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                s.t(
                  '纵轴为每场最佳圈（越短越好），点越低越快。',
                  'Each point is the session best (lower is faster).',
                ),
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 180,
                child: series.isEmpty
                    ? Center(
                        child: Text(
                          s.t('暂无可绘制的圈速', 'No lap to chart'),
                          style: const TextStyle(color: Colors.white38),
                        ),
                      )
                    : _TrendChart(points: series.points),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _insightCard(s, series, recent, vsEarly),
      ],
    );
  }

  Widget _statCard(S s, LapProgressSeries series) => DriveTrackCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              series.trackName,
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
                  child: _stat(
                    s.t('个人最佳', 'Personal best'),
                    formatLapMs(series.personalBestMs),
                    const Color(0xFF4ADE80),
                  ),
                ),
                Expanded(
                  child: _stat(
                    s.t('最近一场', 'Latest'),
                    formatLapMs(series.lastLapMs),
                    Colors.white,
                  ),
                ),
                Expanded(
                  child: _stat(
                    s.t('趋势', 'Trend'),
                    s.t(
                      series.direction.label,
                      switch (series.direction) {
                        TrendDirection.improving => 'Improving',
                        TrendDirection.declining => 'Slipping',
                        TrendDirection.flat => 'Steady',
                      },
                    ),
                    switch (series.direction) {
                      TrendDirection.improving => const Color(0xFF4ADE80),
                      TrendDirection.declining => Colors.orangeAccent,
                      TrendDirection.flat => Colors.white70,
                    },
                  ),
                ),
              ],
            ),
            if (series.sampleCount < 3)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  s.t(
                    '仅 ${series.sampleCount} 场，样本不足以下趋势结论；多跑几场再看。',
                    'Only ${series.sampleCount} session(s); need 3+ for a trend.',
                    ),
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ),
          ],
        ),
      );

  Widget _stat(String label, String value, Color color) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: Colors.white54, fontSize: 11)),
          const SizedBox(height: 3),
          Text(
            value,
            style: TextStyle(color: color, fontSize: 15, fontWeight: FontWeight.bold),
          ),
        ],
      );

  Widget _insightCard(
    S s,
    LapProgressSeries series,
    double? recent,
    double? vsEarly,
  ) {
    final lastVsBest = series.lastVsBestMs;
    final buffer = <String>[];
    if (lastVsBest != null) {
      if (lastVsBest <= 0) {
        buffer.add(s.t('最近一场刷新了个人最佳，保持住！', 'Latest session set a new PB. Nice!'));
      } else {
        buffer.add(
          s.t(
            '最近一场比个人最佳慢 ${(lastVsBest / 1000).toStringAsFixed(2)} 秒。',
            'Latest session is ${(lastVsBest / 1000).toStringAsFixed(2)}s off your PB.',
          ),
        );
      }
    }
    if (vsEarly != null) {
      if (vsEarly < -50) {
        buffer.add(
          s.t(
            '近 3 场均速比早期快 ${(-vsEarly / 1000).toStringAsFixed(2)} 秒，进步明显。',
            'Last 3 avg ${(-vsEarly / 1000).toStringAsFixed(2)}s faster than early — clear progress.',
          ),
        );
      } else if (vsEarly > 50) {
        buffer.add(
          s.t(
            '近 3 场均速比早期慢 ${(vsEarly / 1000).toStringAsFixed(2)} 秒，注意休息与胎况。',
            'Last 3 avg ${(vsEarly / 1000).toStringAsFixed(2)}s slower — check rest and tyres.',
          ),
        );
      }
    }
    if (buffer.isEmpty) {
      buffer.add(
        s.t(
          '跑满 6 场后，这里会对比你早期与近期的平均圈速。',
          'After 6 sessions, this compares your early vs recent average laps.',
        ),
      );
    }
    return DriveTrackCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t('解读', 'Insight'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          for (final line in buffer)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.lightbulb_outline, size: 15, color: Colors.amber),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      line,
                      style: const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          if (recent != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                s.t(
                  '近 5 场平均：${formatLapMs(recent.round())}',
                  'Last 5 average: ${formatLapMs(recent.round())}',
                ),
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }
}

/// 圈速趋势折线图：点越低越快。只画传进来的实测最佳圈，不插值、不补数。
class _TrendChart extends StatelessWidget {
  final List<ProgressPoint> points;
  const _TrendChart({required this.points});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return CustomPaint(
          size: Size(constraints.maxWidth, constraints.maxHeight),
          painter: _TrendPainter(points),
        );
      },
    );
  }
}

class _TrendPainter extends CustomPainter {
  final List<ProgressPoint> points;
  _TrendPainter(this.points);

  @override
  void paint(Canvas canvas, Size size) {
    final padL = 8.0, padR = 8.0, padT = 12.0, padB = 18.0;
    final w = size.width - padL - padR;
    final h = size.height - padT - padB;
    if (w <= 0 || h <= 0) return;

    final values = points.map((p) => p.bestLapMs.toDouble()).toList();
    var minV = values.reduce(math.min);
    var maxV = values.reduce(math.max);
    // 留出上下边距，避免点贴边；全平时人为撑开区间。
    final span = maxV - minV;
    if (span < 1) {
      minV -= 500;
      maxV += 500;
    } else {
      minV -= span * 0.15;
      maxV += span * 0.15;
    }

    final xOf = (int i) => padL + (points.length == 1 ? w / 2 : w * i / (points.length - 1));
    final yOf = (double v) => padT + h * (1 - (v - minV) / (maxV - minV));

    // 网格基线。
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 1;
    for (var i = 0; i <= 2; i++) {
      final y = padT + h * i / 2;
      canvas.drawLine(Offset(padL, y), Offset(size.width - padR, y), gridPaint);
    }

    // 折线（越快=点越低，用绿→红渐变感受趋势）。
    final linePaint = Paint()
      ..color = const Color(0xFF60A5FA)
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final x = xOf(i), y = yOf(points[i].bestLapMs.toDouble());
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, linePaint);

    // 数据点：个人最佳用绿色高亮，其余白色。
    final best = points.map((p) => p.bestLapMs).reduce(math.min);
    for (var i = 0; i < points.length; i++) {
      final isBest = points[i].bestLapMs == best;
      final dot = Paint()
        ..color = isBest ? const Color(0xFF4ADE80) : Colors.white70
        ..style = PaintingStyle.fill;
      canvas.drawCircle(
        Offset(xOf(i), yOf(points[i].bestLapMs.toDouble())),
        isBest ? 5 : 3.5,
        dot,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TrendPainter old) => old.points != points;
}
