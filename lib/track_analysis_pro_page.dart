/// 赛道分析增强页（P0/P1）：多圈对比、理想圈、对齐轴、走线热力图、
/// 区间测量、报告导出、分段方式选择与双视频入口。
///
/// 这是分析页之上的独立工作台：不改原分析页的计时与统计口径，所有
/// 候选分段都标注来源，不自动覆盖赛道库，也不冒充官方计时线。
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:video_player/video_player.dart';

import 'app_bar_style.dart';
import 'app_notice.dart';
import 'fullscreen_line_view.dart';
import 'models.dart';
import 'native.dart';
import 'store.dart';
import 'track_analysis_pro_data.dart';
import 'track_frame.dart';
import 'track_library.dart';
import 'track_progress.dart';
import 'track_sector_data.dart';
import 'track_sector_evidence.dart';
import 'track_timing.dart';

class TrackAnalysisProPage extends StatefulWidget {
  final Trip trip;
  final List<Lap> laps;
  final TrackSectorData? sectorData;
  final List<TripMeta> sameTrackTrips;
  final Future<Trip?> Function(String id)? loadTrip;
  final Lap? referenceLap;

  const TrackAnalysisProPage({
    super.key,
    required this.trip,
    required this.laps,
    this.sectorData,
    this.sameTrackTrips = const [],
    this.loadTrip,
    this.referenceLap,
  });

  @override
  State<TrackAnalysisProPage> createState() => _TrackAnalysisProPageState();
}

class _ProLapRef {
  final String key;
  final String label;
  final Trip trip;
  final Lap lap;
  final Color color;

  const _ProLapRef({
    required this.key,
    required this.label,
    required this.trip,
    required this.lap,
    required this.color,
  });
}

class _ProSlice implements LapSliceLike {
  @override
  final List<TrackPoint> points;
  @override
  final List<double> distances;
  @override
  final List<int> elapsedMs;

  _ProSlice(this.points, this.distances, this.elapsedMs);

  double get total => distances.isEmpty ? 0 : distances.last;
}

class _TracePath {
  final List<Offset> points;
  final Color color;
  final List<double>? values;

  const _TracePath({
    required this.points,
    required this.color,
    this.values,
  });
}

class _TracePainter extends CustomPainter {
  final List<_TracePath> paths;
  final List<Offset>? idealPoints;
  final double Function(double) heatColor;
  final bool heatmap;

  _TracePainter({
    required this.paths,
    required this.idealPoints,
    required this.heatColor,
    required this.heatmap,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()
      ..color = const Color(0xFF17171A)
      ..style = PaintingStyle.fill;
    canvas.drawRect(Offset.zero & size, bg);
    final grid = Paint()
      ..color = const Color(0xFF2B2B30)
      ..strokeWidth = 0.5;
    for (var i = 1; i < 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    for (final path in paths) {
      if (path.points.length < 2) continue;
      if (heatmap && path.values != null) {
        // 复用同一个 Paint：旧版每段都新建一个，25Hz 长圈会瞬间产生
        // 上万个对象并在滚动/切通道时反复栅格化，容易把 UI 线程拖死。
        final paint = Paint()
          ..strokeWidth = 3.0
          ..strokeCap = StrokeCap.round;
        for (var i = 1; i < path.points.length; i++) {
          paint.color = Color(heatColor(path.values![i]).toInt());
          canvas.drawLine(path.points[i - 1], path.points[i], paint);
        }
      } else {
        final paint = Paint()
          ..color = path.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round;
        canvas.drawPoints(ui.PointMode.polygon, path.points, paint);
      }
    }
    final ideal = idealPoints;
    if (ideal != null && ideal.length >= 2) {
      final paint = Paint()
        ..color = const Color(0xFFD08CFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5;
      for (var i = 1; i < ideal.length; i++) {
        if (i.isOdd) {
          canvas.drawLine(ideal[i - 1], ideal[i], paint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _TracePainter old) => true;
}

/// 横向走线带：中部为多圈均值，半透明带为 ±1 标准差，细线为单圈走线。
class _LateralBandPainter extends CustomPainter {
  final List<LateralBucket> buckets;
  final List<List<({double progress, double lateralM})>> lapLines;
  final List<Color> colors;
  final double maxAbsM;
  final double cursor;

  _LateralBandPainter({
    required this.buckets,
    required this.lapLines,
    required this.colors,
    required this.maxAbsM,
    required this.cursor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF17171A),
    );
    final mid = size.height / 2;
    final half = size.height / 2 - 12;
    final span = maxAbsM <= 0 ? 1.0 : maxAbsM;
    final grid = Paint()
      ..color = const Color(0xFF2B2B30)
      ..strokeWidth = 0.5;
    for (final f in const [0.25, 0.5, 0.75]) {
      canvas.drawLine(Offset(0, size.height * f), Offset(size.width, size.height * f), grid);
    }
    canvas.drawLine(
      Offset(0, mid),
      Offset(size.width, mid),
      Paint()
        ..color = const Color(0xFF5A5A62)
        ..strokeWidth = 1,
    );

    double y(double d) => mid - (d / span).clamp(-1.0, 1.0) * half;

    if (buckets.length >= 2) {
      final sorted = [...buckets]
        ..sort((a, b) => a.progress.compareTo(b.progress));
      final band = Path();
      band.moveTo(sorted.first.progress * size.width,
          y(sorted.first.meanM + sorted.first.stdM));
      for (final b in sorted) {
        band.lineTo(b.progress * size.width, y(b.meanM + b.stdM));
      }
      for (final b in sorted.reversed) {
        band.lineTo(b.progress * size.width, y(b.meanM - b.stdM));
      }
      band.close();
      canvas.drawPath(band, Paint()..color = const Color(0x334DD0E1));
      final mean = Paint()
        ..color = const Color(0xFF4DD0E1)
        ..strokeWidth = 2;
      for (var i = 1; i < sorted.length; i++) {
        canvas.drawLine(
          Offset(sorted[i - 1].progress * size.width, y(sorted[i - 1].meanM)),
          Offset(sorted[i].progress * size.width, y(sorted[i].meanM)),
          mean,
        );
      }
    }

    canvas.drawLine(
      Offset(cursor * size.width, 0),
      Offset(cursor * size.width, size.height),
      Paint()
        ..color = const Color(0xFFFFFFFF)
        ..strokeWidth = 1,
    );

    for (var li = 0; li < lapLines.length; li++) {
      final line = lapLines[li];
      if (line.length < 2) continue;
      final paint = Paint()
        ..color = colors[li % colors.length]
        ..strokeWidth = 1.4;
      for (var i = 1; i < line.length; i++) {
        canvas.drawLine(
          Offset(line[i - 1].progress * size.width, y(line[i - 1].lateralM)),
          Offset(line[i].progress * size.width, y(line[i].lateralM)),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LateralBandPainter old) => true;
}

class _TrackAnalysisProPageState extends State<TrackAnalysisProPage> {
  /// 进阶页只用于对比/展示，超过这个点数会对单圈等距抽样。
  /// 原始 Trip.points 不改动，VBO 导出和成绩统计仍用全量点。
  static const int _maxPointsPerLap = 1200;

  static const _palette = <Color>[
    Color(0xFFFF5C5C),
    Color(0xFF4DD0E1),
    Color(0xFFFFD166),
    Color(0xFF8BD450),
    Color(0xFFC28CFF),
    Color(0xFFFF9F6E),
  ];

  final List<_ProLapRef> _extraLaps = [];
  final Set<String> _selected = {};
  final Map<String, double> _gateOverrides = {};
  final Map<String, _ProSlice> _sliceCache = {};
  final Map<String, List<double>> _deltaCache = {};
  final Map<String, bool> _deltaFallbackCache = {};
  /// 参照圈的预计算索引。逐点 Delta 曾每次重算整条参照圈的距离/进度，
  /// 多条对比圈叠加会造成 30 秒级卡顿；这里按参照圈 + 中心线版本缓存。
  final Map<String, ProReferenceIndex> _referenceIndexCache = {};
  final GlobalKey _reportKey = GlobalKey();

  ProAlignAxis _axis = ProAlignAxis.position;
  int _channel = 0;
  double _measureFrom = 0.15;
  double _measureTo = 0.85;
  double _lineCursor = 0.5;
  int _sectorMode = 0;
  TrackSectorData? _customSector;
  bool _loading = false;
  bool _positionFallback = false;
  String? _error;
  int _sectorCount = 3;
  int _centerlineRevision = 0;
  String? _idealCacheKey;
  IdealLapTrace? _idealCache;

  List<GeoPoint> _centerline = const [];

  /// 完整赛道包：弯号 / 分段点取自这里，只用已核数据，不自动编号。
  TrackPackage? _package;

  TrackFrameProjector? _frameProjector;
  int _frameRevision = -1;
  List<DetectedCorner>? _cornerCache;
  int _cornerRevision = -1;

  /// 赛道坐标投影层：只在中心线变化时重建，避免每帧重复扫全部分段。
  TrackFrameProjector? get _frame {
    if (_frameRevision != _centerlineRevision) {
      _frameProjector = _centerline.length >= 2
          ? TrackFrameProjector(centerline: _centerline)
          : null;
      _frameRevision = _centerlineRevision;
    }
    return _frameProjector;
  }

  List<DetectedCorner> get _corners {
    if (_cornerRevision != _centerlineRevision) {
      _cornerCache = detectCornersByCurvature(_centerline);
      _cornerRevision = _centerlineRevision;
    }
    return _cornerCache ?? const [];
  }

  /// 赛道包里已核的弯角号 → 全屏走线图标注。
  /// 只认包里的数据（number>0 的弯），不用曲率识别结果冒充。
  List<FullscreenTrackMark> get _packageMarks {
    final pkg = _package;
    if (pkg == null) return const [];
    final out = <FullscreenTrackMark>[];
    for (final c in pkg.corners) {
      if (c.number <= 0) continue;
      out.add(
        FullscreenTrackMark(
          c.point.lat,
          c.point.lon,
          '${c.number}',
          corner: true,
        ),
      );
    }
    return out;
  }

  /// 分段门位置：起终点 + S1/S2 计时线。全屏视图据此把 S1/S2/S3 标签
  /// 画在各段弧长中点，而不是压在计时线上。
  List<GeoPoint> get _sectorGates {
    final cl = _centerline;
    if (cl.isEmpty) return const [];
    final gates = <GeoPoint>[cl.first];
    final pkg = _package;
    if (pkg != null) {
      for (final p in pkg.sectorPoints.take(2)) {
        gates.add(GeoPoint(p.lat, p.lon));
      }
    }
    return gates;
  }

  Future<void> _loadCenterline() async {
    final id = widget.trip.trackId;
    if (id == null) return;
    try {
      final pkg = (await TrackLibraryService.instance.loadAll()).packageById(id);
      if (!mounted) return;
      setState(() {
        _package = pkg;
        _centerline = pkg?.centerline ?? const [];
        _centerlineRevision++;
        _deltaCache.clear();
      });
    } catch (_) {
      // 赛道包损坏时位置轴自动回退距离轴。
    }
  }

  TrackSectorData? get _effectiveSector =>
      _sectorMode == 3 ? _customSector : widget.sectorData;

  /// 用户对门位置的手动微调：只改圈内分数，并按中心线重算门坐标。
  TrackSectorData? _adjustedSector(TrackSectorData? data) {
    if (data == null || _gateOverrides.isEmpty) return data;
    final gates = data.gates.map((g) {
      if (g.kind != 'split') return g;
      final f = _gateOverrides[g.label] ?? g.fraction;
      final pos = gateAtCenterlineFraction(_centerline, f);
      return SectorGate(
        kind: g.kind,
        point: pos?.point ?? g.point,
        tangent: pos?.tangent ?? g.tangent,
        gateWidthM: g.gateWidthM,
        fraction: f,
        label: g.label,
      );
    }).toList()
      ..sort((a, b) => a.fraction.compareTo(b.fraction));
    final splitFractions = gates
        .where((g) => g.kind == 'split')
        .map((g) => g.fraction)
        .toList();
    return TrackSectorData(
      trackId: data.trackId,
      layoutId: data.layoutId,
      source: data.source,
      boundaries: splitFractions.length == 2 ? splitFractions : data.boundaries,
      note: '${data.note}（本机已手动微调门位置）',
      gates: gates,
      confidence: data.confidence,
      evidenceRef: data.evidenceRef,
    );
  }

  List<_ProLapRef> get _allLaps {
    final local = <_ProLapRef>[
      for (final lap in widget.laps)
        _ProLapRef(
          key: 'local:${lap.number}:${lap.startMs}',
          label: '第 ${lap.number} 圈',
          trip: widget.trip,
          lap: lap,
          color: _palette[0],
        ),
    ];
    final all = [...local, ..._extraLaps];
    for (var i = 0; i < all.length; i++) {
      all[i] = _ProLapRef(
        key: all[i].key,
        label: all[i].label,
        trip: all[i].trip,
        lap: all[i].lap,
        color: _palette[i % _palette.length],
      );
    }
    return all;
  }

  @override
  void initState() {
    super.initState();
    final all = _allLaps;
    for (final ref in all.take(3)) {
      _selected.add(ref.key);
    }
    _loadCenterline();
    _loadExtras();
  }

  Future<void> _loadExtras() async {
    final loader = widget.loadTrip;
    if (loader == null || widget.sameTrackTrips.isEmpty) return;
    setState(() => _loading = true);
    final loaded = <_ProLapRef>[];
    for (final meta in widget.sameTrackTrips
        .where((m) => m.id != widget.trip.id)
        .take(4)) {
      try {
        final trip = await loader(meta.id);
        if (trip == null) continue;
        final date = DateTime.fromMillisecondsSinceEpoch(trip.startMs);
        final tag = '${date.month.toString().padLeft(2, '0')}-'
            '${date.day.toString().padLeft(2, '0')} '
            '${date.hour.toString().padLeft(2, '0')}:'
            '${date.minute.toString().padLeft(2, '0')}';
        for (final lap in trip.lapsJson.map(Lap.fromJson)) {
          loaded.add(
            _ProLapRef(
              key: '${trip.id}:${lap.number}:${lap.startMs}',
              label: '$tag · 第 ${lap.number} 圈',
              trip: trip,
              lap: lap,
              color: Colors.grey,
            ),
          );
        }
      } catch (_) {
        // 单条记录损坏不影响其它对比数据。
      }
    }
    if (!mounted) return;
    setState(() {
      _extraLaps.addAll(loaded);
      _loading = false;
    });
  }

  _ProSlice _slice(_ProLapRef ref) => _sliceCache.putIfAbsent(ref.key, () {
    final pts = <TrackPoint>[];
    for (final p in ref.trip.points) {
      if (p.timeMs >= ref.lap.startMs && p.timeMs <= ref.lap.endMs) {
        pts.add(p);
      }
    }
    if (pts.isEmpty) return _ProSlice(const [], const [], const []);
    final dists = speedIntegratedDistances(pts);
    final elapsed = [for (final p in pts) p.timeMs - ref.lap.startMs];
    if (pts.length <= _maxPointsPerLap) {
      return _ProSlice(pts, dists, elapsed);
    }
    // 只在展示/对比层等距抽样；原始点、成绩、VBO 导出都不受影响。
    final step = (pts.length / _maxPointsPerLap).ceil();
    final sampledPts = <TrackPoint>[];
    final sampledD = <double>[];
    final sampledT = <int>[];
    for (var i = 0; i < pts.length; i += step) {
      sampledPts.add(pts[i]);
      sampledD.add(dists[i]);
      sampledT.add(elapsed[i]);
    }
    if (sampledPts.isNotEmpty && sampledPts.last != pts.last) {
      sampledPts.add(pts.last);
      sampledD.add(dists.last);
      sampledT.add(elapsed.last);
    }
    return _ProSlice(sampledPts, sampledD, sampledT);
  });

  _ProLapRef get _referenceRef {
    final all = _allLaps;
    for (final r in all) {
      if (r.trip.id == widget.trip.id &&
          r.lap.number == widget.referenceLap?.number) {
        return r;
      }
    }
    final local = all.where((r) => r.trip.id == widget.trip.id).toList();
    final counted = local
        .where((r) => lapInvalidReason(r.lap) == null)
        .toList()
      ..sort((a, b) => a.lap.durationMs.compareTo(b.lap.durationMs));
    return counted.isNotEmpty ? counted.first : all.first;
  }

  double _elapsedAtSliceDistance(_ProSlice ref, double d) {
    if (ref.points.isEmpty) return 0;
    if (d <= 0) return 0;
    if (d >= ref.total) return ref.elapsedMs.last.toDouble();
    for (var i = 1; i < ref.distances.length; i++) {
      if (ref.distances[i] >= d) {
        final span = ref.distances[i] - ref.distances[i - 1];
        final t0 = ref.elapsedMs[i - 1].toDouble();
        final t1 = ref.elapsedMs[i].toDouble();
        if (span <= 0) return t1;
        return t0 + (t1 - t0) * (d - ref.distances[i - 1]) / span;
      }
    }
    return ref.elapsedMs.last.toDouble();
  }

  List<double> _deltaFor(_ProLapRef ref, _ProSlice slice, _ProLapRef base) {
    final key = '${ref.key}|${base.key}|${_axis.index}|'
        '$_centerlineRevision|${slice.points.length}';
    final cached = _deltaCache[key];
    if (cached != null) {
      _positionFallback = _positionFallback ||
          (_deltaFallbackCache[key] ?? false);
      return cached;
    }
    final refSlice = _slice(base);
    if (refSlice.points.isEmpty) {
      final zeros = List<double>.filled(slice.points.length, 0);
      _deltaCache[key] = zeros;
      _deltaFallbackCache[key] = false;
      return zeros;
    }
    final centerline = _centerline;
    final start = refSlice.points.first;
    final usePosition = _axis == ProAlignAxis.position;
    final indexKey = '${base.key}|$_centerlineRevision|$usePosition';
    final index = _referenceIndexCache.putIfAbsent(
      indexKey,
      () => ProReferenceIndex.build(
        points: refSlice.points,
        distances: refSlice.distances,
        centerline: centerline,
        start: GeoPoint(start.lat, start.lon),
        withProgress: usePosition,
      ),
    );
    // Position 轴：把选中圈的进度投影也只算一次，逐点查询退化为二分。
    final selectedProgress = usePosition && centerline.length >= 2
        ? trackProgressSeries(
            centerline: centerline,
            start: GeoPoint(start.lat, start.lon),
            points: slice.points,
          )
        : null;
    final out = <double>[];
    var fallback = false;
    for (var i = 0; i < slice.points.length; i++) {
      var refMs = referenceElapsedAtAxis(
        axis: _axis,
        referencePoints: refSlice.points,
        selected: slice,
        selectedIndex: i,
        centerline: centerline,
        start: GeoPoint(start.lat, start.lon),
        referenceIndex: index,
        selectedProgress: selectedProgress != null &&
                i < selectedProgress.length
            ? selectedProgress[i].progress
            : null,
      );
      if (refMs == null) {
        if (usePosition) fallback = true;
        refMs = _elapsedAtSliceDistance(refSlice, slice.distances[i]).round();
      }
      out.add(slice.elapsedMs[i].toDouble() - refMs);
    }
    _deltaCache[key] = out;
    _deltaFallbackCache[key] = fallback;
    _positionFallback = _positionFallback || fallback;
    return out;
  }

  List<double> _channelValues(_ProSlice slice, List<double> delta) {
    switch (_channel) {
      case 1:
        return slice.points.map((p) => p.latG).toList();
      case 2:
        return slice.points.map((p) => p.longG).toList();
      case 3:
        return slice.points.map((p) => p.alt).toList();
      case 4:
        return delta.map((d) => d / 1000).toList();
      case 5:
        final frame = _frame;
        if (frame == null) {
          return List<double>.filled(slice.points.length, 0);
        }
        return slice.points
            .map(
              (p) => frame.project(GeoPoint(p.lat, p.lon))?.lateralM ?? 0.0,
            )
            .toList();
      default:
        return slice.points.map((p) => p.speed * 3.6).toList();
    }
  }

  String get _channelLabel => const [
    '速度 km/h',
    '横向 G',
    '纵向 G',
    '海拔 m',
    'Delta s',
    '横向偏差 m',
  ][_channel];

  ({double min, double max}) _range(
    List<_ProLapRef> refs,
    Map<String, _ProSlice> slices,
    Map<String, List<double>> deltas,
  ) {
    var lo = double.infinity;
    var hi = -double.infinity;
    for (final ref in refs) {
      final values = _channelValues(slices[ref.key]!, deltas[ref.key]!);
      for (final v in values) {
        if (!v.isFinite) continue;
        lo = math.min(lo, v);
        hi = math.max(hi, v);
      }
    }
    if (!lo.isFinite || !hi.isFinite || (hi - lo).abs() < 1e-6) {
      return (min: 0, max: 1);
    }
    return (min: lo, max: hi);
  }

  Color _heat(double t) {
    const stops = <Color>[
      Color(0xFF42A5F5),
      Color(0xFF66BB6A),
      Color(0xFFFFD166),
      Color(0xFFFF5C5C),
    ];
    final x = t.clamp(0.0, 1.0) * (stops.length - 1);
    final i = math.min(x.floor(), stops.length - 2);
    return Color.lerp(stops[i], stops[i + 1], x - i) ?? stops[i];
  }

  Future<void> _openCustomSectorDialog() async {
    final controller = TextEditingController(
      text: widget.sectorData == null
          ? ''
          : encodeUserSectors(widget.sectorData!),
    );
    final parsed = await showDialog<TrackSectorData?>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1E),
        title: const Text('用户自定义分段门'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: controller,
            maxLines: 10,
            style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
            decoration: const InputDecoration(
              hintText: '粘贴 dt-sector-gates-v1 JSON',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(
              decodeUserSectors(
                controller.text,
                trackId: widget.trip.trackId ?? 'unknown',
              ),
            ),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    if (parsed == null) {
      if (mounted && controller.text.trim().isNotEmpty) {
        setState(() => _error = '门文件格式不符，或没有两个合法 Split 门');
      }
      return;
    }
    setState(() {
      _customSector = parsed;
      _sectorMode = 3;
      _error = null;
    });
  }

  Future<void> _adoptSector(TrackSectorData data) async {
    setState(() => _loading = true);
    try {
      final service = SectorEvidenceService.instance;
      final evidence = await service.submit(
        trackId: widget.trip.trackId ?? data.trackId,
        kind: SectorEvidenceKind.measured,
        boundaries: data.fractionsFromGates,
        sourceRef: data.evidenceRef ?? '赛道分析增强页',
        submitterNote: data.note,
        gates: data.gates,
        confidence: data.confidence,
        layoutId: data.layoutId,
      );
      await service.review(
        evidence.id,
        status: SectorEvidenceStatus.approved,
        reviewNote: '赛道分析增强页人工确认',
      );
      if (mounted) {
        showAppNotice(context, '已采纳为本机分段证据', AppNoticeKind.success);
      }
    } catch (e) {
      if (mounted) setState(() => _error = '采纳失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _shareReport() async {
    try {
      final boundary = _reportKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 2);
      final byteData =
          await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final dir = await Native.getFilesDir();
      final path = '$dir/drivetrack-track-report-${DateTime.now().millisecondsSinceEpoch}.png';
      await File(path).writeAsBytes(
        Uint8List.sublistView(byteData),
        flush: true,
      );
      await Native.shareFiles(
        [path],
        'image/png',
        'DriveTrack 赛道日报告',
      );
    } catch (e) {
      if (mounted) setState(() => _error = '报告导出失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = _allLaps;
    // 没有本地圈、也没有跨会话圈时，不能取 all.first 当参照圈；
    // 直接给空态，避免一点进进阶页就抛 StateError 闪退。
    if (all.isEmpty) {
      return Scaffold(
        backgroundColor: const Color(0xFF121212),
        appBar: DtAppBar(title: const Text('进阶赛道分析')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              '当前记录没有可分析的圈。\n先完成至少一圈，或关联其它同赛道记录后再进入。',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white54, fontSize: 14),
            ),
          ),
        ),
      );
    }
    final selectedRefs = all.where((r) => _selected.contains(r.key)).toList();
    if (selectedRefs.isEmpty && all.isNotEmpty) selectedRefs.add(all.first);
    final base = _referenceRef;
    _positionFallback = false;
    final slices = <String, _ProSlice>{};
    final deltas = <String, List<double>>{};
    for (final ref in selectedRefs) {
      final slice = _slice(ref);
      slices[ref.key] = slice;
      deltas[ref.key] = _deltaFor(ref, slice, base);
    }
    final range = _range(selectedRefs, slices, deltas);
    // 理想圈只依赖圈数据/分段门/本机微调，切换通道或区间时无需重拼。
    final adjustedSector = _adjustedSector(_effectiveSector);
    final idealKey = '${widget.trip.id}|$_sectorMode|'
        '${_customSector?.hashCode}|'
        '${_gateOverrides.entries.map((e) => '${e.key}:${e.value}').join(',')}|'
        '$_centerlineRevision';
    final ideal = _idealCacheKey == idealKey
        ? _idealCache
        : buildIdealLapTrace(
          points: widget.trip.points,
          laps: widget.laps,
          sectorData: adjustedSector,
        );
    if (_idealCacheKey != idealKey) {
      _idealCacheKey = idealKey;
      _idealCache = ideal;
    }

    // 走线分析：先投影到赛道坐标 (s, d)，再做一致性与事件统计。
    final lineFrame = _frame;
    final lapPointLists = [
      for (final ref in selectedRefs) slices[ref.key]!.points,
    ];
    final lateralSeries = lineFrame == null
        ? <List<({double progress, double lateralM})>>[]
        : [
            for (final points in lapPointLists)
              [
                for (final s in lineFrame.projectPoints(points))
                  (
                    progress: s.frame.progress,
                    lateralM: s.frame.lateralM,
                  ),
              ],
          ];
    final lateralBands = lineFrame == null
        ? const <LateralBucket>[]
        : lateralBuckets(lineFrame, lapPointLists, bins: 40);
    final consistency = lineFrame == null
        ? null
        : lineConsistencyScore(lineFrame, lapPointLists, bins: 40);
    var lateralSpan = 3.0;
    for (final band in lateralBands) {
      lateralSpan = math.max(lateralSpan, (band.meanM + band.stdM).abs());
    }
    for (final line in lateralSeries) {
      for (final s in line) {
        lateralSpan = math.max(lateralSpan, s.lateralM.abs());
      }
    }
    final brakeEvents = lineFrame == null
        ? const <BrakeEvent>[]
        : detectBrakeEvents(lineFrame, slices[base.key]!.points);
    final cursorLabels = <String>[];
    for (var i = 0; i < lateralSeries.length && i < selectedRefs.length; i++) {
      var bestDelta = double.infinity;
      var bestLateral = 0.0;
      for (final s in lateralSeries[i]) {
        final d = (s.progress - _lineCursor).abs();
        if (d < bestDelta) {
          bestDelta = d;
          bestLateral = s.lateralM;
        }
      }
      if (bestDelta.isFinite) {
        cursorLabels.add(
          '${selectedRefs[i].label} ${bestLateral >= 0 ? '+' : ''}'
          '${bestLateral.toStringAsFixed(1)}m',
        );
      }
    }

    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: DtAppBar(title: const Text('进阶赛道分析')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  _error!,
                  style: const TextStyle(color: Colors.amber, fontSize: 12),
                ),
              ),
            _card(
              title: '对比圈（最多 6 圈）',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final ref in all)
                        FilterChip(
                          key: ValueKey('proLap-${ref.key}'),
                          selected: _selected.contains(ref.key),
                          label: Text(
                            '${ref.label} ${LapTimer.formatLapTime(ref.lap.durationMs)}',
                            style: const TextStyle(fontSize: 11),
                          ),
                          selectedColor: ref.color.withValues(alpha: 0.25),
                          onSelected: (v) => setState(() {
                            if (v && _selected.length >= 6) return;
                            if (v) {
                              _selected.add(ref.key);
                            } else {
                              _selected.remove(ref.key);
                            }
                          }),
                        ),
                    ],
                  ),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: LinearProgressIndicator(minHeight: 2),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    '参照圈：${base.label} · 颜色与走线一致；点选后按当前对齐轴比较。',
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _card(
              title: '对齐轴',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SegmentedButton<ProAlignAxis>(
                    segments: [
                      for (final axis in ProAlignAxis.values)
                        ButtonSegment(
                          value: axis,
                          label: Text(axis.label),
                        ),
                    ],
                    selected: {_axis},
                    onSelectionChanged: (v) {
                      if (v.isEmpty) return;
                      setState(() => _axis = v.first);
                    },
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _axis.detail,
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  if (_positionFallback)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text(
                        '部分点无法投影到中心线，已临时回退距离轴；建议切到距离/时间轴复核。',
                        style: TextStyle(color: Colors.amber, fontSize: 11),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _card(
              title: '走线热力图 · 理想圈',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 全屏走线分析入口：醒目的整行卡片按钮。灰底赛道带 +
                  // 1~2px 细线，进入后可自选叠加任意圈、切换图层。
                  SizedBox(
                    width: double.infinity,
                    child: InkWell(
                      key: const ValueKey('pro-fullscreen-line'),
                      onTap: () {
                        // 全部圈都传进去，用户在全屏内自行勾选叠加；
                        // 初始可见 = 本页已勾选的对比圈 + 理想圈。
                        final selectedKeys = {
                          for (final ref in selectedRefs) ref.key,
                        };
                        showFullscreenLineView(
                          context: context,
                          centerline: _centerline,
                          halfWidthM: 12,
                          mainPoints: slices[base.key]!.points,
                          overlayLines: [
                            if (ideal != null)
                              FullscreenLapLine(
                                label: '理想圈',
                                points: ideal.points,
                                color: const Color(0xFFFFD54F),
                                ideal: true,
                                visible: true,
                              ),
                            for (final ref in all)
                              if (ref.key != base.key)
                                FullscreenLapLine(
                                  label: ref.label,
                                  points: _slice(ref).points,
                                  color: ref.color,
                                  visible: selectedKeys.contains(ref.key),
                                ),
                          ],
                          marks: _packageMarks,
                          sectorGates: _sectorGates,
                          colorBySpeed: true,
                          title: '全屏走线 · ${base.label}',
                        );
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFD54F).withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: const Color(0xFFFFD54F).withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.fullscreen,
                                size: 20, color: Color(0xFFFFD54F)),
                            const SizedBox(width: 10),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '全屏走线分析',
                                    style: TextStyle(
                                      color: Color(0xFFFFD54F),
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  SizedBox(height: 2),
                                  Text(
                                    '灰底赛道带 · 细线对比 · 可自选叠加圈 / 缩放',
                                    style: TextStyle(
                                      color: Colors.white54,
                                      fontSize: 10,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(Icons.chevron_right,
                                size: 18, color: Colors.white54),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (var i = 0; i < 6; i++)
                        ChoiceChip(
                          key: ValueKey('proChannel-$i'),
                          label: Text(
                            const [
                              '速度',
                              '横向G',
                              '纵向G',
                              '海拔',
                              'Delta',
                              '横向偏差',
                            ][i],
                            style: const TextStyle(fontSize: 11),
                          ),
                          selected: _channel == i,
                          onSelected: (_) => setState(() => _channel = i),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 240,
                    child: LayoutBuilder(
                      builder: (ctx, constraints) => RepaintBoundary(
                        child: CustomPaint(
                          painter: _TracePainter(
                            paths: [
                              for (final ref in selectedRefs)
                                _TracePath(
                                  points: _project(
                                    slices[ref.key]!.points,
                                    selectedRefs,
                                    slices,
                                    size: constraints.biggest,
                                  ),
                                  color: ref.color,
                                  values: _channelValues(
                                    slices[ref.key]!,
                                    deltas[ref.key]!,
                                  ),
                                ),
                            ],
                            idealPoints: ideal == null
                                ? null
                                : _project(
                                    ideal.points,
                                    selectedRefs,
                                    slices,
                                    size: constraints.biggest,
                                  ),
                            heatColor: (v) {
                              final span = range.max - range.min;
                              final color = span <= 0
                                  ? _heat(0.5)
                                  : _heat((v - range.min) / span);
                              return color.toARGB32().toDouble();
                            },
                            heatmap: true,
                          ),
                          size: constraints.biggest,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '$_channelLabel · ${range.min.toStringAsFixed(1)} → ${range.max.toStringAsFixed(1)}'
                    '${ideal == null ? '' : ' · 紫色虚线 = 理想圈'}',
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  if (ideal != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      '理想圈 ${LapTimer.formatLapTime(ideal.durationMs)} · '
                      '分段来自第 ${ideal.sourceLaps.join(' / ')} 圈；'
                      '为真实片段拼接，非连续跑圈。',
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            _card(
              title: '走线分析 · 赛道坐标',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    lineFrame == null
                        ? '当前记录没有可用赛道中心线，走线分析不可用。'
                        : consistency == null
                            ? '走线一致性：样本不足（至少 2 圈）。'
                            : '走线一致性 ${consistency.toStringAsFixed(0)}/100 · '
                                '横向带宽 ±1σ · 至少 2 圈才评分。',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  if (lineFrame != null && lateralBands.isNotEmpty)
                    SizedBox(
                      height: 160,
                      child: LayoutBuilder(
                        builder: (ctx, constraints) => RepaintBoundary(
                          child: CustomPaint(
                            painter: _LateralBandPainter(
                              buckets: lateralBands,
                              lapLines: lateralSeries,
                              colors: _palette,
                              maxAbsM: lateralSpan,
                              cursor: _lineCursor,
                            ),
                            size: constraints.biggest,
                          ),
                        ),
                      ),
                    )
                  else
                    const SizedBox(
                      height: 64,
                      child: Center(
                        child: Text(
                          '中心线不足或全部点离场，未生成走线带',
                          style: TextStyle(color: Colors.white38, fontSize: 12),
                        ),
                      ),
                    ),
                  Slider(
                    key: const ValueKey('proLineCursor'),
                    value: _lineCursor,
                    min: 0,
                    max: 1,
                    divisions: 100,
                    label: '${(_lineCursor * 100).toStringAsFixed(0)}%',
                    onChanged: (v) => setState(() => _lineCursor = v),
                  ),
                  if (cursorLabels.isNotEmpty)
                    Text(
                      '${(_lineCursor * 100).toStringAsFixed(0)}% · '
                      '${cursorLabels.join(' / ')}',
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  const SizedBox(height: 6),
                  Text(
                    '横轴 = 赛道进度，纵轴 = 相对中心线横向偏移（米）；'
                    '正值在行进方向左侧。此图为赛道相对分析，不是经纬度绝对精度。',
                    style: const TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                  if (brakeEvents.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      '重刹车事件（参照圈 ${base.label}）：',
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final e in brakeEvents.take(12))
                          Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              '${(e.progress * 100).toStringAsFixed(0)}% · '
                              '${e.peakDecel.toStringAsFixed(1)} m/s²',
                              style: const TextStyle(fontSize: 10),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            _card(
              title: '区间测量',
              child: Column(
                children: [
                  _measureSlider('起点', _measureFrom, (v) => setState(() {
                    _measureFrom = v;
                    if (_measureFrom >= _measureTo) {
                      _measureTo = (_measureFrom + 0.05).clamp(0.0, 1.0);
                    }
                  })),
                  _measureSlider('终点', _measureTo, (v) => setState(() {
                    _measureTo = v;
                    if (_measureTo <= _measureFrom) {
                      _measureFrom = (_measureTo - 0.05).clamp(0.0, 1.0);
                    }
                  })),
                  const SizedBox(height: 8),
                  for (final ref in selectedRefs)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: _measureRow(
                        ref,
                        slices[ref.key]!,
                        deltas[ref.key]!,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _card(
              title: '分段方式',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 0, label: Text('现有')),
                      ButtonSegment(value: 1, label: Text('等距')),
                      ButtonSegment(value: 2, label: Text('加减速')),
                      ButtonSegment(value: 3, label: Text('自定义')),
                    ],
                    selected: {_sectorMode},
                    onSelectionChanged: (v) async {
                      if (v.isEmpty) return;
                      final mode = v.first;
                      if (mode == 3) {
                        await _openCustomSectorDialog();
                        return;
                      }
                      setState(() {
                        _sectorMode = mode;
                        _error = null;
                      });
                    },
                  ),
                  if (_sectorMode == 1)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          const Text('段数', style: TextStyle(fontSize: 12)),
                          const SizedBox(width: 8),
                          DropdownButton<int>(
                            value: _sectorCount,
                            items: [
                              for (var i = 3; i <= 6; i++)
                                DropdownMenuItem(value: i, child: Text('$i 段')),
                            ],
                            onChanged: (v) => setState(
                              () => _sectorCount = v ?? _sectorCount,
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 8),
                  _sectorPreview(),
                  const SizedBox(height: 10),
                  Text(
                    _corners.isEmpty
                        ? '弯道参考：中心线不足或过稀，未识别到曲率弯道。'
                        : '弯道参考（曲率识别，仅显示，不改变计时分段）：'
                            ' ${_corners.length} 处',
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  if (_corners.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (var i = 0; i < _corners.length && i < 16; i++)
                            Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                'T${i + 1} ${(_corners[i].startProgress * 100).toStringAsFixed(0)}%'
                                ' · R${_corners[i].radiusM.toStringAsFixed(0)}m'
                                ' · ${_corners[i].right ? '右' : '左'}',
                                style: const TextStyle(fontSize: 10),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            _card(
              title: '报告与视频',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('proShareReport'),
                    onPressed: _shareReport,
                    icon: const Icon(Icons.ios_share),
                    label: const Text('导出赛道日报告图片'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const ValueKey('proVideoCompare'),
                    onPressed: _openVideoCompare,
                    icon: const Icon(Icons.video_collection_outlined),
                    label: const Text('双视频并排逐帧对比'),
                  ),
                  const SizedBox(height: 10),
                  RepaintBoundary(
                    key: _reportKey,
                    child: _reportCard(selectedRefs, ideal),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Offset> _project(
    List<TrackPoint> points,
    List<_ProLapRef> refs,
    Map<String, _ProSlice> slices, {
    required Size size,
  }) {
    if (points.isEmpty) return const [];
    double loLat = double.infinity, hiLat = -double.infinity;
    double loLon = double.infinity, hiLon = -double.infinity;
    void add(List<TrackPoint> pts) {
      for (final p in pts) {
        loLat = math.min(loLat, p.lat);
        hiLat = math.max(hiLat, p.lat);
        loLon = math.min(loLon, p.lon);
        hiLon = math.max(hiLon, p.lon);
      }
    }
    for (final ref in refs) {
      add(slices[ref.key]!.points);
    }
    add(points);
    final latSpan = math.max(hiLat - loLat, 1e-6);
    final w = size.width;
    final h = size.height;
    const pad = 16.0;
    final lonSpan = math.max(hiLon - loLon, 1e-6);
    final scale = math.min((w - pad * 2) / lonSpan, (h - pad * 2) / latSpan);
    final ox = (w - lonSpan * scale) / 2;
    final oy = (h - latSpan * scale) / 2;
    return points
        .map(
          (p) => Offset(
            ox + (p.lon - loLon) * scale,
            h - oy - (p.lat - loLat) * scale,
          ),
        )
        .toList();
  }

  Widget _measureSlider(
    String label,
    double value,
    ValueChanged<double> onChanged,
  ) => Row(
    children: [
      SizedBox(width: 34, child: Text(label, style: const TextStyle(fontSize: 11))),
      Expanded(
        child: Slider(
          value: value,
          onChanged: onChanged,
        ),
      ),
      SizedBox(
        width: 42,
        child: Text(
          '${(value * 100).round()}%',
          textAlign: TextAlign.right,
          style: const TextStyle(fontSize: 11),
        ),
      ),
    ],
  );

  Widget _measureRow(
    _ProLapRef ref,
    _ProSlice slice,
    List<double> delta,
  ) {
    final stats = measureChannelRange(
      fractions: slice.total <= 0
          ? List<double>.filled(slice.points.length, 0)
          : slice.distances.map((d) => d / slice.total).toList(),
      values: _channelValues(slice, delta),
      deltaMs: delta,
      from: _measureFrom,
      to: _measureTo,
    );
    return Row(
      children: [
        Container(width: 8, height: 8, color: ref.color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            ref.label,
            style: const TextStyle(fontSize: 11, color: Colors.white70),
          ),
        ),
        Text(
          stats == null
              ? '无样本'
              : '均 ${stats.avg.toStringAsFixed(2)} · '
                  '${stats.min.toStringAsFixed(2)}~${stats.max.toStringAsFixed(2)}'
                  '${stats.deltaMs == null ? '' : ' · Δ ${(stats.deltaMs! / 1000).toStringAsFixed(2)}s'}',
          style: const TextStyle(fontSize: 11, color: Colors.white54),
        ),
      ],
    );
  }

  Widget _sectorPreview() {
    TrackSectorData? data;
    String source;
    switch (_sectorMode) {
      case 1:
        final result = equalDistanceSectorsFromCenterline(
          _centerline,
          sectors: _sectorCount,
        );
        data = result?.toTrackSectorData(
          widget.trip.trackId ?? 'track',
          source: TrackSectorSource.estimated,
          evidenceRef: '中心线等距分段',
        );
        source = '等距 $_sectorCount 段（中心线示意）';
        break;
      case 2:
        final result = accelDecelSectors(
          widget.trip.points,
          laps: widget.laps,
        );
        data = result?.toTrackSectorData(
          widget.trip.trackId ?? 'track',
          source: TrackSectorSource.autoMaxSpeed,
          evidenceRef: '多圈加减速峰聚类',
        );
        source = 'Max 加减速峰（多圈实测）';
        break;
      case 3:
        data = _customSector;
        source = '用户自定义门文件';
        break;
      default:
        data = widget.sectorData;
        source = '赛道库 / 已采纳证据';
    }
    if (data == null || data.gates.isEmpty) {
      return Text(
        '$source：当前没有可用分段门，等距模式需要赛道中心线。',
        style: const TextStyle(color: Colors.white54, fontSize: 11),
      );
    }
    final adjusted = _adjustedSector(data) ?? data;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(source, style: const TextStyle(color: Colors.white70, fontSize: 11)),
        const SizedBox(height: 4),
        for (final g in adjusted.gates.where((g) => g.kind == 'split')) ...[
          Text(
            '${g.label} · ${(g.fraction * 100).toStringAsFixed(1)}% · '
            '${g.point.lat.toStringAsFixed(5)}, ${g.point.lon.toStringAsFixed(5)}',
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
          if (_centerline.length >= 3)
            Slider(
              key: ValueKey('proGate-${g.label}'),
              value: g.fraction,
              min: 0.05,
              max: 0.95,
              divisions: 90,
              onChanged: (v) {
                if (g.label.isEmpty) return;
                setState(() => _gateOverrides[g.label] = v);
              },
            ),
        ],
        if (_centerline.length < 3)
          const Text(
            '没有赛道中心线，不能拖动门位置；可用自定义 JSON 精确修改。',
            style: TextStyle(color: Colors.amber, fontSize: 11),
          ),
        const SizedBox(height: 8),
        OutlinedButton(
          key: const ValueKey('proAdoptSector'),
          onPressed: _loading ? null : () => _adoptSector(adjusted),
          child: const Text('采纳为本机分段证据'),
        ),
      ],
    );
  }

  Future<void> _openVideoCompare() async {
    final paths = <String>[];
    final starts = <String, int>{};
    void collect(String path, Trip trip) {
      if (paths.contains(path)) return;
      paths.add(path);
      starts[path] =
          videoOpenMsForTrip(path, trip.startMs) ?? trip.startMs;
    }

    for (final p in widget.trip.videoPaths) {
      collect(p, widget.trip);
    }
    for (final lap in _extraLaps) {
      for (final p in lap.trip.videoPaths) {
        collect(p, lap.trip);
      }
    }
    if (paths.length < 2) {
      showAppNotice(
        context,
        '至少两段记录各带一段视频，才能并排对比',
        AppNoticeKind.info,
      );
      return;
    }
    final picked = await showModalBottomSheet<List<String>>(
      context: context,
      backgroundColor: const Color(0xFF17171A),
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final chosen = <String>[paths.first, paths[1]];
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('选择两路视频', style: TextStyle(color: Colors.white)),
                  for (final p in paths)
                    CheckboxListTile(
                      value: chosen.contains(p),
                      title: Text(
                        p.split(Platform.pathSeparator).last,
                        style: const TextStyle(fontSize: 11),
                      ),
                      onChanged: (v) => setSheet(() {
                        if (v == true && chosen.length < 2 && !chosen.contains(p)) {
                          chosen.add(p);
                        } else if (v == false) {
                          chosen.remove(p);
                        }
                      }),
                    ),
                  FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(
                      chosen.length == 2 ? List<String>.from(chosen) : null,
                    ),
                    child: const Text('开始对比'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (picked == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VideoComparePage(
          paths: picked,
          startsMs: [for (final p in picked) starts[p] ?? 0],
        ),
      ),
    );
  }

  Widget _reportCard(List<_ProLapRef> refs, IdealLapTrace? ideal) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFF1C1C1E),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'DriveTrack 赛道日报告',
          style: TextStyle(color: Colors.white, fontSize: 15),
        ),
        const SizedBox(height: 6),
        Text(
          '${widget.trip.trackName} · ${LapTimer.formatLapTime(
            widget.laps.isEmpty
                ? 0
                : widget.laps
                    .map((l) => l.durationMs)
                    .reduce(math.min),
          )} 最佳圈${ideal == null ? '' : ' · ${LapTimer.formatLapTime(ideal.durationMs)} 理想圈'}',
          style: const TextStyle(color: Colors.white70, fontSize: 12),
        ),
        for (final ref in refs.take(6))
          Text(
            '${ref.label} ${LapTimer.formatLapTime(ref.lap.durationMs)}',
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
        const SizedBox(height: 6),
        const Text(
          '理想圈为分段拼接，不代表真实连续跑圈；分段来源以本机证据为准。',
          style: TextStyle(color: Colors.white38, fontSize: 10),
        ),
      ],
    ),
  );

  Widget _card({required String title, required Widget child}) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFF1C1C1E),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        child,
      ],
    ),
  );
}

/// 双视频并排逐帧对比页。两路视频按开录 UTC 时间落到同一时间轴，
/// 共用游标、播放状态和逐帧步进。
class VideoComparePage extends StatefulWidget {
  final List<String> paths;

  /// 与 [paths] 一一对应的开录 UTC 毫秒时间。
  final List<int> startsMs;

  const VideoComparePage({
    super.key,
    required this.paths,
    required this.startsMs,
  });

  @override
  State<VideoComparePage> createState() => _VideoComparePageState();
}

class _VideoComparePageState extends State<VideoComparePage> {
  final List<VideoPlayerController> _controllers = [];
  Timer? _syncTimer;
  bool _ready = false;
  bool _syncing = false;
  String? _error;
  double _scrub = 0;

  int get _count => math.min(widget.paths.length, 2);

  List<int> get _starts => widget.startsMs.length == widget.paths.length
      ? widget.startsMs
      : List<int>.filled(widget.paths.length, 0);

  int get _baseMs => _starts.isEmpty
      ? 0
      : _starts.reduce((a, b) => math.min(a, b));

  int get _commonDurationMs {
    var end = 0;
    for (var i = 0; i < _controllers.length; i++) {
      final duration = _controllers[i].value.duration.inMilliseconds;
      if (duration <= 0) continue;
      end = math.max(end, _starts[i] - _baseMs + duration);
    }
    return end;
  }

  int get _masterCommonMs {
    if (_controllers.isEmpty) return 0;
    final master = _starts.isEmpty ? 0 : _starts[0];
    return master - _baseMs +
        _controllers.first.value.position.inMilliseconds;
  }

  Duration _targetFor(int index, int commonMs) {
    final c = _controllers[index];
    final startOffset = _starts[index] - _baseMs;
    final max = math.max(0, c.value.duration.inMilliseconds);
    final ms = (commonMs - startOffset).clamp(0, max).round();
    return Duration(milliseconds: ms);
  }

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      for (var i = 0; i < _count; i++) {
        final c = VideoPlayerController.file(File(widget.paths[i]));
        await c.initialize();
        if (!mounted) {
          c.dispose();
          return;
        }
        _controllers.add(c);
        c.addListener(_onTick);
      }
      final total = _commonDurationMs;
      if (total > 0) {
        await _seekToCommon(_masterCommonMs, notify: false);
      }
      _syncTimer = Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _syncFromMaster(),
      );
      if (!mounted) return;
      setState(() => _ready = true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '视频打开失败：$e');
    }
  }

  void _onTick() {
    if (_syncing) return;
    final total = _commonDurationMs;
    if (total <= 0) return;
    final fraction = (_masterCommonMs / total).clamp(0.0, 1.0);
    if ((fraction - _scrub).abs() < 0.002) return;
    if (mounted) setState(() => _scrub = fraction);
  }

  /// 主视频是播放基准，其余视频每 250ms 纠偏一次，避免长时间播放漂移。
  void _syncFromMaster() {
    if (_syncing || _controllers.length < 2) return;
    final masterMs = _masterCommonMs;
    for (var i = 1; i < _controllers.length; i++) {
      final localMs = _starts[i] - _baseMs +
          _controllers[i].value.position.inMilliseconds;
      if ((localMs - masterMs).abs() <= 150) continue;
      _syncing = true;
      unawaited(_controllers[i].seekTo(_targetFor(i, masterMs)));
      _syncing = false;
    }
  }

  Future<void> _seekToCommon(int commonMs, {bool notify = true}) async {
    final total = _commonDurationMs;
    final clamped = commonMs.clamp(0, math.max(0, total)).round();
    _syncing = true;
    for (var i = 0; i < _controllers.length; i++) {
      await _controllers[i].seekTo(_targetFor(i, clamped));
    }
    _syncing = false;
    if (notify && mounted) {
      setState(() => _scrub = total <= 0 ? 0 : clamped / total);
    }
  }

  Future<void> _step(int frames) async {
    await _seekToCommon(_masterCommonMs + frames * 33);
  }

  Future<void> _togglePlay() async {
    final playing =
        _controllers.isNotEmpty && _controllers.first.value.isPlaying;
    for (final c in _controllers) {
      if (playing) {
        await c.pause();
      } else {
        await c.play();
      }
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    for (final c in _controllers) {
      c.removeListener(_onTick);
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = _commonDurationMs;
    final shown = Duration(milliseconds: (_scrub * total).round());
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: DtAppBar(title: const Text('双视频逐帧对比')),
      body: _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.amber, fontSize: 13),
                ),
              ),
            )
          : !_ready || _controllers.length < 2
              ? const Center(child: CircularProgressIndicator())
              : Column(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        for (final c in _controllers)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.all(6),
                              child: AspectRatio(
                                aspectRatio: c.value.aspectRatio <= 0
                                    ? 16 / 9
                                    : c.value.aspectRatio,
                                child: VideoPlayer(c),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    child: Column(
                      children: [
                        Slider(
                          value: _scrub,
                          onChanged: (v) =>
                              _seekToCommon((v * total).round()),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            IconButton(
                              onPressed: () => _step(-1),
                              icon: const Icon(Icons.keyboard_arrow_left),
                            ),
                            IconButton(
                              onPressed: _togglePlay,
                              icon: Icon(
                                _controllers.first.value.isPlaying
                                    ? Icons.pause
                                    : Icons.play_arrow,
                              ),
                            ),
                            IconButton(
                              onPressed: () => _step(1),
                              icon: const Icon(Icons.keyboard_arrow_right),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              '${shown.toString().split('.').first} · '
                              '开录时间轴对齐 · 逐帧 33ms',
                              style: const TextStyle(
                                color: Colors.white54,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
    );
  }
}
