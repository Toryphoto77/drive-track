/// 赛道结束页永远不为空——无圈速时也完整展示本节传感器
/// 实测总览（里程/时长/平均/极速、速度曲线、G 值分布与 G-G 图、
/// 横/纵向 G 极值、海拔变化、轨迹走线图；摩托加压弯数据，骑行加
/// 配速分段），图表全部复用街道详情页的 trip_detail_modules.dart
/// 组件，不另造一套；有圈速时再叠加原有圈速总览/分段对比/得失曲线。
/// OBD 通道有实测采样时画真实 OBD 车速曲线 + 极值（只画实测采样，
/// 无采样不画曲线、不补点）；无采样时保留“未连接 OBD，暂无此通道”占位，
/// 绝不反推油门/刹车/转速曲线。赛道行程继续不评分。
///
/// 赛后独立赛道分析页。
///
/// 注意：这是独立的赛道分析页，不是街道版结束页的改版——收口接线时
/// 赛道行程结束跳转到本页，街道行程仍走原结束页。
///
/// 内容（用户定版）：
/// - 圈速总览：最佳圈、理论最佳圈（= 各分段最佳相加，见
///   track_sector_data.dart 的 analysisTheoreticalBestLapMs，与
///   直播页同口径并加真实分段门控）、圈速列表 +
///   无效圈标注（停留不计圈 / 分段缺失的圈不进最佳圈与理论圈统计）。
/// - 分段对比表：与赛中同色规则（delta < 0 绿、> 0 红、== 0 灰，
///   格里写带正负号的 delta 数字，不写中文“快/慢”）；注意与
///   track_viz.dart 的紫/绿/黄规则不同，本页不复用那套。
/// - 速度曲线 + 距离轴上的累计得失曲线、横向/纵向 G 曲线、按速度或
///   delta 着色的走线图；图表 X 轴捏合缩放 + 双击复位，单指 scrub
///   联动所有图表与走线，点分段可缩放到该分段。
/// - 圈次与参照圈选择器：参照圈默认本节最佳圈。
/// - OBD：已接 ELM327：行程 obdSamples（每秒一条实测采样）有数据时
///   画真实 OBD 车速曲线 + 极值；无采样时按 obdConnected 显示
///   “OBD 已连接，暂无数据”或“未连接 OBD，暂无此通道”，绝不反推
///   假油门/刹车/转速曲线。TrackPoint 本来就没有油门/刹车字段，
///   本页不造任何此类曲线。
/// - 赛道模式不评分：本页不显示、不计算任何评分。
/// - v1.8.7：新增视频同步入口，走统一的导入/编辑链，发布到动态后再由
///   动态页读公开行程展示；统计口径不受影响。
/// - AI 分析已从本页移除（原入口与卡片均不再渲染）。
///
/// 参考圈叠加——全程走线图卡（卫星 / 回落示意）叠加参照圈
/// 青色轨迹（开关默认开，只影响本页会话；无参照圈时开关不出现）；
/// 速度曲线在参照圈 ≠ 分析圈时加第二条青色虚线（按距离插值速度，
/// 见 _refSpeedAt）。只动这两处显示，不动任何计时与统计口径。
///
/// 数据口径：
/// - [laps] 由调用方传入（LapTimer.laps，或 Trip.lapsJson 解码
///   `trip.lapsJson.map((j) => Lap.fromJson(j)).toList()`）。
/// - 轨迹按 Lap.startMs/endMs 从 [trip].points 里按时间切片；
///   距离轴为切片内逐点 haversine 累计（实测轨迹距离，非目录长度）。
/// - 累计得失曲线 = 分析圈在某距离处的累计用时 − 参照圈在同一距离
///   处的累计用时（线性插值）；负 = 在该距离处比参照圈快。
/// - 扇区待核的赛道：分段表用“第 1 段/第 2 段…”通用标签，分段点
///   缩放不可用（无分界点可缩），界面写明原因，不硬标 S1/S2/S3。

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import 'amap_service.dart';
import 'app_bar_style.dart';
import 'app_locale.dart';
import 'app_notice.dart';
import 'corner_analysis.dart';
import 'corner_loss.dart';
import 'driver_evaluation.dart';
import 'elevation_profile.dart';
import 'track_elevation.dart';
import 'track_3d_view.dart';
import 'lap_coach.dart';
// 走线叠加配色已抽到独立文件；此处导出以兼容既有调用/测试。
export 'line_compare_colors.dart';
import 'lap_speed_delta.dart';
import 'lean_chart.dart';
import 'logic.dart';
import 'map_tile_source.dart';
import 'models.dart';
import 'native.dart';
import 'replay_3d.dart';
import 'satellite_tiles.dart';
import 'lap_timeline.dart';
import 'ai_analysis_service.dart';
import 'ai_insight_card.dart';
import 'store.dart';
import 'terrain_analysis.dart';
import 'track_analysis_geo.dart';
import 'track_analysis_pro_page.dart';
import 'track_day_log.dart';
import 'track_day_summary_page.dart';
import 'track_library.dart';
import 'trip_detail_modules.dart';
import 'track_catalog.dart';
import 'track_sector_data.dart';
import 'track_sector_evidence.dart';
import 'track_session_display.dart';
import 'track_timing.dart';
import 'track_widgets.dart';
import 'trip_export_actions.dart';
import 'verified_lap.dart';
import 'video_import_match.dart';
import 'video_lap_link.dart';
import 'video_review_page.dart';

const Color _kBg = Color(0xFF121212);
const Color _kCard = Color(0xFF141414);
const Color _kBorder = Color(0xFF2A2A2A);
const Color _kRed = Color(0xFFE10600);
const Color _kGreen = Color(0xFF22C55E);

/// 参考圈 / 幽灵车青色（与速度彩虹线、分析圈红色区分）。
const Color _kGhostCyan = Color(0xFF22D3EE);

/// 走线着色模式。
enum TrackLineColorMode { speed, delta }

/// 分析页视图焦点（v1.9.0）：全部 / 只看数据 / 只看回放 / 只看视频。
/// 只影响显示，不改任何统计口径；默认 all 保留既有测试契约。
enum AnalysisFocus { all, data, replay, video }

/// 分析页标题（纯函数，便于单测）。
///
/// 用户 2026-12-12 定版格式：`赛道名 · 第 N 节 · yyyy-MM-dd`。
/// - 赛道名缺失（老行程/手动记录）时用「赛道分析」，不编赛道名；
/// - 节次号缺失（旧行程没有 sessionNo）时不补号、不按顺序猜，
///   直接省掉这一段——节次号只在保存赛道行程时按同赛道同日递增写入；
/// - 日期取行程起点本地日期，不写时长。
String analysisPageTitle({
  required String trackName,
  required int? sessionNo,
  required int startMs,
  String fallbackName = '赛道分析',
}) {
  final d = DateTime.fromMillisecondsSinceEpoch(startMs);
  final date =
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
  final name = trackName.trim().isEmpty ? fallbackName : trackName.trim();
  if (sessionNo == null || sessionNo <= 0) return '$name · $date';
  return '$name · 第 $sessionNo 节 · $date';
}

/// 顶栏标题：装得下就原样显示，装不下时可横向拖动看全。
///
/// 刻意不做自动跑马灯：标题在顶栏里一直来回跑会抢注意力，而且无限
/// 循环动画会让依赖 pumpAndSettle 的页面测试永远不收敛。这里用横向
/// 滚动 + 右侧小箭头提示「还有内容」，用户想看就拖。
class _ScrollableTitle extends StatelessWidget {
  final String text;
  const _ScrollableTitle({required this.text});

  static const _style = TextStyle(
    color: Colors.white,
    fontSize: 16,
    fontWeight: FontWeight.w600,
    height: 1.15,
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth.isFinite ? constraints.maxWidth : 200.0;
        final tp = TextPainter(
          text: TextSpan(text: text, style: _style),
          maxLines: 1,
          textDirection: TextDirection.ltr,
        )..layout();
        final overflow = tp.width > maxW - 1;
        return Tooltip(
          message: text,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const ClampingScrollPhysics(),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(text, style: _style, maxLines: 1, softWrap: false),
                if (overflow) ...[
                  const SizedBox(width: 2),
                  const Icon(
                    Icons.chevron_right,
                    size: 14,
                    color: Colors.white38,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 赛后独立赛道分析页。
class TrackAnalysisPage extends StatefulWidget {
  /// 赛道行程（含轨迹点；圈速见 [laps]）。
  final Trip trip;

  /// 本节全部圈（含无效圈；无效圈由 lapInvalidReason 标注并排除统计）。
  final List<Lap> laps;

  /// 参照圈；为 null 时默认本节最佳圈（sessionBestLap）。
  final Lap? referenceLap;

  /// OBD 是否已连接（行程结束时状态）；有实测采样时以采样为准，
  /// 无采样时按它显示“已连接暂无数据”或“未连接暂无此通道”，
  /// 不影响任何曲线（只画实测采样）。
  final bool obdConnected;

  /// 初始分析圈号；为 null 时默认最佳圈（无计入圈时取第一圈）。
  final int? initialLapNumber;

  /// 初始参照圈号；为 null 时默认最佳圈。
  final int? initialReferenceLapNumber;

  /// 同赛道其他记录：可加入对比并把其中一圈选作参照圈。
  final List<TripMeta> sameTrackTrips;

  /// 按 id 读取同赛道行程；为 null 时不显示对比入口。
  final Future<Trip?> Function(String id)? loadTrip;

  /// v1.8.7：本页「同步 / 添加视频」入口要用它写回 videoPaths。
  /// 老调用点不传时只隐藏入口，不影响分析功能。
  final Store? store;

  const TrackAnalysisPage({
    super.key,
    required this.trip,
    required this.laps,
    this.referenceLap,
    this.obdConnected = false,
    this.initialLapNumber,
    this.initialReferenceLapNumber,
    this.sameTrackTrips = const [],
    this.loadTrip,
    this.store,
  });

  @override
  State<TrackAnalysisPage> createState() => _TrackAnalysisPageState();
}

/// 一圈切片：轨迹点 + 累计距离 + 相对用时。
class _LapSlice {
  final List<TrackPoint> points;
  final List<double> distances; // m，首点为 0
  final List<int> elapsedMs; // 相对圈起点的 ms
  double get totalDistance => distances.isEmpty ? 0 : distances.last;
  _LapSlice(this.points, this.distances, this.elapsedMs);
}

_LapSlice _sliceLap(Trip trip, Lap lap) {
  final pts = trip.points
      .where((p) => p.timeMs >= lap.startMs && p.timeMs <= lap.endMs)
      .toList();
  // 距离口径与 VBOX 对齐：按实测速度积分，不用位置抖动累加。
  final dists = speedIntegratedDistances(pts);
  final elapsed = pts.map((p) => p.timeMs - lap.startMs).toList();
  return _LapSlice(pts, dists, elapsed);
}

/// 参照圈在距离 [d] 处的累计用时（线性插值，超界钳制到端点）。
double _refElapsedAt(_LapSlice ref, double d) {
  if (ref.points.isEmpty) return 0;
  if (d <= 0) return ref.elapsedMs.first.toDouble();
  if (d >= ref.totalDistance) return ref.elapsedMs.last.toDouble();
  for (var i = 1; i < ref.distances.length; i++) {
    if (ref.distances[i] >= d) {
      final d0 = ref.distances[i - 1];
      final d1 = ref.distances[i];
      final t0 = ref.elapsedMs[i - 1].toDouble();
      final t1 = ref.elapsedMs[i].toDouble();
      if (d1 <= d0) return t1;
      return t0 + (t1 - t0) * (d - d0) / (d1 - d0);
    }
  }
  return ref.elapsedMs.last.toDouble();
}

/// 参照圈在距离 [d] 处的速度（km/h，线性插值，超界钳制
/// 到端点）。口径与 [_refElapsedAt] 一致，只把插值量换成速度，
/// 供速度曲线画参照圈第二条线用。
double _refSpeedAt(_LapSlice ref, double d) {
  if (ref.points.isEmpty) return 0;
  double kmhAt(int i) => ref.points[i].speed * 3.6;
  if (d <= 0) return kmhAt(0);
  if (d >= ref.totalDistance) return kmhAt(ref.points.length - 1);
  for (var i = 1; i < ref.distances.length; i++) {
    if (ref.distances[i] >= d) {
      final d0 = ref.distances[i - 1];
      final d1 = ref.distances[i];
      final v0 = kmhAt(i - 1);
      final v1 = kmhAt(i);
      if (d1 <= d0) return v1;
      return v0 + (v1 - v0) * (d - d0) / (d1 - d0);
    }
  }
  return kmhAt(ref.points.length - 1);
}

class _TrackAnalysisPageState extends State<TrackAnalysisPage> {
  late Lap? _selected;
  late Lap? _reference;
  double _viewStart = 0;
  double _viewEnd = 1;
  double _scrub = 0;

  /// 统一时间轴播放头（相对分析圈首点 ms）：3D 回放、六曲线、视频共用。
  /// 任一方 seek 都写回这里，其余监听方随之跳转，保证一圈数据/回放/视频
  /// 三条时间线一致。
  final ValueNotifier<int> _timelinePos = ValueNotifier<int>(0);
  bool _timelineExpanded = true;

  /// 导出中（顶栏分享菜单）：防重复点击，按钮显示进度。
  bool _exporting = false;

  /// 替换视频后本页立即生效的路径覆盖（[widget.trip] 不可变，改不了原件）。
  List<String>? _videoPathsOverride;
  List<String> get _videoPaths => _videoPathsOverride ?? widget.trip.videoPaths;

  /// 视图焦点筛选：只看数据 / 只看 3D 回放 / 只看视频（默认全部）。
  AnalysisFocus _focus = AnalysisFocus.all;

  // 信息架构（用户定版）：按重要度分层，关键数据与传感器指标常驻，
  // 细节再展开。常驻区（不走折叠开关）——顶部走线/3D、圈速板、
  // 关键数据、速度/累计得失曲线、G 分析、海拔剖面、OBD 实测采样；
  // 可折叠区——弯角分析、速度差与得失（默认展开），全场统计
  // （默认收起）。上一版把总览/速度/海拔也默认收起，导致
  // 传感器数据一进页面全是折叠条，已纠正。
  bool _hideSummary = true;
  bool _hideCorners = false;
  bool _hideSpeedDelta = false;
  // 摩托压弯图表门控：必须由用户确认“本次手机固定在车上”，
  // 否则手机晃动会被当成倾角，宁可不画也不编数据。
  bool _leanMountedConfirmed = false;

  // 3D 回放是否叠加参照圈（默认开；页面已无切换按钮，只保留这个口径，
  // 供回放把参照圈轨迹一起画出来）。
  bool _showReferenceOverlay = true;

  /// 加入对比的同赛道行程（null = 参照圈仍来自当前行程）。
  Trip? _refTrip;
  List<Lap> _refLaps = const [];

  bool _isRefLap(Lap lap) => _refLaps.any(
    (x) =>
        identical(x, lap) ||
        (x.number == lap.number && x.startMs == lap.startMs),
  );

  Trip _tripForLap(Lap lap) =>
      _isRefLap(lap) ? (_refTrip ?? widget.trip) : widget.trip;

  /// 圈切片缓存：_sliceLap 每次都全量遍历 trip.points 做 haversine，
  /// 而 build 在滑动 / scrub 拖动时频繁重建。按 trip 身份 + 圈号缓存，
  /// 同一圈只切片一次，避免滑动时的重复 O(n) 计算（卡顿主因之一）。
  /// 对比行程切换会让 _refTrip 变化，key 里的 trip identity 随之失效。
  final Map<String, _LapSlice> _sliceCache = {};

  _LapSlice _sliceFor(Lap lap) {
    final trip = _tripForLap(lap);
    final key = '${identityHashCode(trip)}:${lap.number}:${lap.startMs}:${lap.endMs}';
    return _sliceCache.putIfAbsent(key, () => _sliceLap(trip, lap));
  }

  List<CornerAnalysis> _cornersFor(Lap lap) => _cornerCache.putIfAbsent(
        // 圈号会在「对比行程」里重号，key 必须带上行程身份与起止。
        '${identityHashCode(_tripForLap(lap))}:${lap.number}:${lap.startMs}:${lap.endMs}',
        () => analyzeCorners(_sliceFor(lap).points),
      );

  /// 与 scrub / 视窗无关的重计算缓存。
  ///
  /// analyzeCorners / compareLapSpeeds / buildCornerLossReport /
  /// deltaCurve 都是 O(n) 甚至 O(n²)（_refElapsedAt 逐点线性搜索），
  /// 而横向拖动 scrub 每次 setState 都触发 build 全部重算——这是滑动
  /// 卡顿、数据量大时 ANR 闪退的主因。这些结果只依赖分析圈 / 参照圈 /
  /// 对比行程，与 _scrub / _viewStart / _viewEnd 无关，按 key 缓存一次。
  String? _heavyCacheKey;
  _LapSlice? _cachedSelSlice;
  List<double> _cachedDeltaCurve = const [];
  bool _cachedShowRefSpeedLine = false;
  List<double>? _cachedRefSpeedValues;
  List<CornerAnalysis> _cachedCorners = const [];
  LapSpeedDeltaSummary? _cachedSpeedDelta;
  CornerLossReport? _cachedLossReport;
  late CoachReport _cachedCoach;
  DriverEvaluation? _cachedDriverEval;

  /// 每圈弯角识别结果（跨圈「同弯最好成绩」用）。按圈号缓存，
  /// 拖动游标时不再重复跑曲率计算。
  final Map<String, List<CornerAnalysis>> _cornerCache = {};
  int _cachedVerifiedCount = 0;

  /// 参照圈来源标签：对比行程时带上日期，避免两段记录圈号混淆。
  String _refLabel(Lap lap) => _isRefLap(lap) && _refTrip != null
      ? '${_shortDate(_refTrip!.startMs)} · 第 ${lap.number} 圈'
      : '第 ${lap.number} 圈';

  bool _sameLap(Lap? a, Lap? b) =>
      a != null &&
      b != null &&
      a.number == b.number &&
      !_isRefLap(a) &&
      !_isRefLap(b);

  String _shortDate(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')} '
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  String _fullDate(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')} '
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  /// 选择同赛道另一段记录：载入后用其最佳圈作参照圈。
  Future<void> _pickComparisonTrip() async {
    final loader = widget.loadTrip;
    final candidates = widget.sameTrackTrips
        .where((m) => m.id != widget.trip.id)
        .toList();
    if (loader == null || candidates.isEmpty) return;
    final s = S.of(context);
    final picked = await showModalBottomSheet<TripMeta>(
      context: context,
      backgroundColor: const Color(0xFF141414),
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(12),
          children: [
            Text(
              s.t('选择同赛道记录', 'Select a session on the same track'),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            for (final m in candidates)
              ListTile(
                title: Text(
                  _fullDate(m.startMs),
                  style: const TextStyle(color: Colors.white),
                ),
                subtitle: Text(
                  '${(m.distanceM / 1000).toStringAsFixed(2)} km · ${m.trackName}',
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                trailing: const Icon(
                  Icons.chevron_right,
                  color: Colors.white54,
                ),
                onTap: () => Navigator.of(ctx).pop(m),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final trip = await loader(picked.id);
    if (!mounted) return;
    if (trip == null) {
      showAppNotice(context, '行程文件读取失败，请重试', AppNoticeKind.error);
      return;
    }
    final refLaps = trip.lapsJson.map((j) => Lap.fromJson(j)).toList();
    final valid = refLaps.where((l) => lapInvalidReason(l) == null).toList();
    setState(() {
      _refTrip = trip;
      _refLaps = refLaps;
      _reference =
          sessionBestLap(valid) ?? (refLaps.isEmpty ? null : refLaps.first);
      _scrub = 0;
    });
  }

  TrackSectorData? get _sectorData =>
      _resolvedSector ?? sectorDataFor(widget.trip.trackId);

  /// 分段证据（本机）：默认空，initState 异步读入后覆盖内置分段。
  List<SectorEvidence> _evidence = const [];
  TrackSectorData? _resolvedSector;

  /// 赛道包：弯角号 / 分段点的唯一权威来源，异步读入。
  /// 没有包或包里没有弯角表时，走线图不自动编号，避免假弯号。
  TrackPackage? _package;

  /// 本节 setup 快照（胎压 / 油量 / 天气），异步读入。
  SessionSetup? _setup;

  /// 每圈“已验证圈速”结果缓存（按圈号），避免列表重建时重复统计。
  final Map<int, LapVerification> _verifications = {};

  /// 赛道日汇总依赖的同赛道行程（调用方已给 sameTrackTrips）。
  List<TripMeta> get _dayMetas => widget.sameTrackTrips;

  /// 赛道库目录里的同名赛道（用于轮廓对齐；查不到返回 null，不编造）。
  TrackInfo? get _catalogTrack => trackById(widget.trip.trackId);

  @override
  void initState() {
    super.initState();
    final best = sessionBestLap(widget.laps);
    Lap? byNumber(int? n) {
      if (n == null) return null;
      for (final l in widget.laps) {
        if (l.number == n) return l;
      }
      return null;
    }

    _selected =
        byNumber(widget.initialLapNumber) ??
        best ??
        (widget.laps.isEmpty ? null : widget.laps.first);
    _reference =
        widget.referenceLap ??
        byNumber(widget.initialReferenceLapNumber) ??
        best;
    // 监听地图源切换：卫星 / 示意 / 走线图都要随之重建（坐标系与瓦片
    // 源都变）。
    mapTileSourceStore.addListener(_onMapSourceChanged);
    mapTileSourceStore.load();
    _loadSessionExtras();
  }

  /// 读本机分段证据与本节 setup 快照（都不阻塞首帧；失败保持空）。
  Future<void> _loadSessionExtras() async {
    final trackId = widget.trip.trackId;
    // 赛道包单独读：包损坏不能连累分段证据。
    if (trackId != null) {
      try {
        final pkg = (await TrackLibraryService.instance.loadAll())
            .packageById(trackId);
        if (mounted) setState(() => _package = pkg);
      } catch (_) {
        // 没有包/包损坏时只影响地图标注，不影响圈速统计。
      }
    }
    try {
      final setup = await TrackDayLogService.instance.loadFor(widget.trip.id);
      if (mounted && setup != null) setState(() => _setup = setup);
      if (trackId == null) return;
      final all = await SectorEvidenceService.instance.loadAll();
      if (!mounted) return;
      setState(() {
        _evidence = all.where((e) => e.trackId == trackId).toList();
        _resolvedSector = resolveSectorData(trackId, all);
      });
    } catch (_) {
      // 本机日志损坏时不影响分析页其它内容。
    }
  }

  void _onMapSourceChanged() {
    if (mounted) setState(() {});
  }

  void _resetView() {
    setState(() {
      _viewStart = 0;
      _viewEnd = 1;
    });
  }

  /// 区块标题行 + 折叠开关；[summary] 折叠时显示的一行结论
  /// （让次级卡片默认收起也能看到关键数字）。
  Widget _sectionHeader(
    String title,
    String keyName,
    bool hidden,
    ValueChanged<bool> onChanged, {
    String? summary,
  }) {
    final s = S.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            IconButton(
              key: ValueKey(keyName),
              icon: Icon(
                hidden
                    ? Icons.keyboard_arrow_down
                    : Icons.keyboard_arrow_up,
                color: Colors.white70,
                size: 22,
              ),
              tooltip: hidden
                  ? s.t('展开$title', 'Expand $title')
                  : s.t('收起$title', 'Collapse $title'),
              visualDensity: VisualDensity.compact,
              onPressed: () => onChanged(!hidden),
            ),
          ],
        ),
        if (hidden && summary != null && summary.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 6),
            child: Text(
              summary,
              style: const TextStyle(color: Colors.white38, fontSize: 11),
            ),
          ),
      ],
    );
  }

  // ---------------- 视频联动 / 已验证圈速 / 圈速教练 / 分段证据 / 赛道日 setup ----------------

  /// 单圈验证结果（缓存：按圈号只统计一次）。
  LapVerification _verificationFor(Lap lap) => _verifications.putIfAbsent(
    lap.number,
    () => verifyLapGps(widget.trip, lap),
  );

  String _mmss(int ms) {
    final sec = (ms / 1000).round();
    return '${(sec ~/ 60).toString().padLeft(2, '0')}:'
        '${(sec % 60).toString().padLeft(2, '0')}';
  }

  /// 赛道分析页直接同步 / 添加视频：复用记录详情的统一导入链，
  /// 导入后进入编辑页，编辑完可选择发布到动态。
  Future<void> _openVideoSync() async {
    final store = widget.store;
    if (store == null) return;
    final updated = await openVideoSyncFlow(
      context,
      store: store,
      preselectedTrip: widget.trip,
    );
    if (!mounted || updated == null) return;
    showAppNotice(
      context,
      S.of(context).t('视频已同步，可在动态页发布分享。', 'Video synced. Publish it from Feed.'),
      AppNoticeKind.success,
    );
  }

  void _watchLapVideo(Lap lap) {
    final target = locateLapVideo(widget.trip, lap);
    if (target == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => VideoReviewPage(
          trip: widget.trip,
          initialSegment: target.segmentIndex,
          initialSeekMs: target.seekMs,
        ),
      ),
    );
  }

  /// 导出该圈：没有转码 / 裁剪能力，只分享覆盖该圈的原视频段，
  /// 文案里写明“原片未裁剪，按圈起止时间定位”，不假装已剪辑。
  Future<void> _exportLapVideo(Lap lap) async {
    final s = S.of(context);
    final segments = videoSegmentsForLap(widget.trip, lap);
    final paths = <String>[
      for (final i in segments)
        if (i >= 0 && i < widget.trip.videoPaths.length)
          widget.trip.videoPaths[i],
    ];
    if (paths.isEmpty) return;
    try {
      await Native.shareFiles(
        paths,
        'video/mp4',
        s.t(
          '第 ${lap.number} 圈 ${LapTimer.formatLapTime(lap.durationMs)}：原片未裁剪，按圈起止时间定位',
          'Lap ${lap.number} ${LapTimer.formatLapTime(lap.durationMs)}: original clip (not trimmed), locate by lap start/end',
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        s.t('导出失败：$e', 'Export failed: $e'),
        AppNoticeKind.error,
      );
    }
  }

  /// 圈行“看这一圈”入口：视频段定位 + 导出 + 验证失败原因一并说明。
  Future<void> _showLapVideoSheet(Lap lap) async {
    final s = S.of(context);
    final target = locateLapVideo(widget.trip, lap);
    final hasVideo = widget.trip.videoPaths.isNotEmpty;
    final verification = _verificationFor(lap);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141414),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                s.t(
                  '第 ${lap.number} 圈 · ${LapTimer.formatLapTime(lap.durationMs)}',
                  'Lap ${lap.number} · ${LapTimer.formatLapTime(lap.durationMs)}',
                ),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
              subtitle: Text(
                !hasVideo
                    ? s.t('本行程没有关联视频，无法跳转', 'No video linked to this trip')
                    : target == null
                    ? s.t('该圈不在已存视频范围内', 'This lap is outside the stored video')
                    : s.t(
                        '视频段 ${target.segmentIndex + 1} · 段内 ${_mmss(target.seekMs)}'
                        '${target.estimated ? ' · 段起点为估算' : ''}'
                        '${target.segmentCount > 1 ? ' · 跨 ${target.segmentCount} 段' : ''}',
                        'Segment ${target.segmentIndex + 1} · ${_mmss(target.seekMs)} in'
                        '${target.estimated ? ' · segment start estimated' : ''}'
                        '${target.segmentCount > 1 ? ' · spans ${target.segmentCount} segments' : ''}',
                      ),
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ),
            if (target != null)
              ListTile(
                leading: const Icon(
                  Icons.play_circle_outline,
                  color: Colors.white70,
                ),
                title: Text(s.t('看这一圈', 'Watch this lap')),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _watchLapVideo(lap);
                },
              ),
            ListTile(
              leading: const Icon(Icons.ios_share, color: Colors.white70),
              title: Text(s.t('导出这一圈视频', 'Export this lap video')),
              enabled: hasVideo,
              onTap: hasVideo
                  ? () {
                      Navigator.of(ctx).pop();
                      _exportLapVideo(lap);
                    }
                  : null,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  verification.verified
                      ? s.t(
                          '已验证圈速：外接 GPS ≥10Hz、精度达标、有效计入圈',
                          'Verified lap: external GPS ≥10Hz, accuracy OK, counted lap',
                        )
                      : s.t(
                          '未通过已验证圈速：${verification.failures.join('；')}',
                          'Not verified: ${verification.failures.join('; ')}',
                        ),
                  style: TextStyle(
                    color: verification.verified
                        ? const Color(0xFF4ADE80)
                        : Colors.white38,
                    fontSize: 11,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// AI 洞察卡：端侧规则分析（默认、离线）+ 云端可选开关。
  Widget _aiInsightCard({
    required Lap? selected,
    required Lap? reference,
    required int bestMs,
    required int counted,
  }) {
    final pts = widget.trip.points;
    final cur = selected != null ? _sliceFor(selected).points : pts;
    final ref = reference != null ? _sliceFor(reference).points : null;
    final facts = buildAiFacts(
      mode: widget.trip.mode.key.toUpperCase(),
      track: widget.trip.trackName,
      lapCount: counted,
      bestLapMs: bestMs,
      analyzedPoints: cur,
      analyzedLapNumber: selected?.number,
      analyzedDurationMs: selected?.durationMs ??
          (cur.isEmpty ? 0 : cur.last.timeMs - cur.first.timeMs),
      referencePoints: ref,
      referenceLapNumber: reference?.number,
      referenceDurationMs: reference?.durationMs,
    );
    return AiInsightCard(factsJson: facts, zh: true);
  }

  /// 圈速教练卡：3~5 条可执行建议 + 数据不足说明。
  Widget _coachCard(CoachReport coach, int verifiedCount) {
    final s = S.of(context);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.tips_and_updates_outlined,
                size: 16,
                color: _kGhostCyan,
              ),
              const SizedBox(width: 6),
              Text(
                s.t('圈速教练', 'Lap coach'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              Text(
                s.t('规则 · 本机', 'Rules · local'),
                style: const TextStyle(color: Colors.white38, fontSize: 10),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            s.t(
              '逐弯对比参照圈：刹车点 / 最小弯心速度 / 出弯速度 / 走线；接 OBD 时加全油门占比。',
              'Per-corner vs reference: braking point / min apex speed / exit speed / line; throttle share when OBD is connected.',
            ),
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
          const SizedBox(height: 8),
          if (coach.advices.isEmpty)
            Text(
              s.t('暂无可执行建议', 'No actionable advice'),
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            )
          else
            for (var i = 0; i < coach.advices.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 18,
                      height: 18,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _kGhostCyan.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '${i + 1}',
                        style: const TextStyle(
                          color: _kGhostCyan,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _adviceText(coach.advices[i], s),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          for (final l in coach.limitations)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '· $l',
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ),
          if (verifiedCount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  const Icon(
                    Icons.verified,
                    size: 13,
                    color: Color(0xFF4ADE80),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    s.t(
                      '本节 $verifiedCount 圈已验证圈速（外接 GPS ≥10Hz 且精度达标）',
                      '$verifiedCount lap(s) verified (external GPS ≥10Hz, accuracy OK)',
                    ),
                    style: const TextStyle(
                      color: Color(0xFF4ADE80),
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 驾驶评估卡（VDE 风格的「冠军教练」层）。
  ///
  /// 只说两件事，且都有实测依据：
  /// 1. 你自己的理论圈——本场每圈同弯最好的一次拼起来是多少，本圈差多少；
  /// 2. 逐弯技术画像——抓地利用度 / 弯心速度 / 出弯加速 / 转向平滑，
  ///    按「可省毫秒」排序，点一行直接把回放与视频跳到该弯入口。
  /// 分数是「本场相对」，不冒充冠军标准；数据不足写在卡片底部。
  Widget _driverEvalCard(DriverEvaluation ev) {
    final s = S.of(context);
    final focus = ev.topFocus(3);
    final restCount = ev.corners.where((c) => c.potentialMs > 0).length - focus.length;
    final restMs = ev.corners
            .where((c) => c.potentialMs > 0)
            .fold<double>(0, (a, c) => a + c.potentialMs) -
        focus.fold<double>(0, (a, c) => a + c.potentialMs);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.workspace_premium_outlined,
                  size: 16, color: _kGhostCyan),
              const SizedBox(width: 6),
              Text(
                s.t('驾驶评估', 'Driver evaluation'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: _kGhostCyan.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '${ev.grade} · ${ev.gradeScore.toStringAsFixed(0)}',
                  style: const TextStyle(
                    color: _kGhostCyan,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const Spacer(),
              Text(
                s.t('本机实测 · 本场相对', 'On-device · relative to your session'),
                style: const TextStyle(color: Colors.white38, fontSize: 10),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            s.t(
              '用你自己每圈同弯最好的一次拼成理论圈，再逐弯告诉你差在哪、能省多少。',
              'Stitches your best corners in this session into a theoretical lap, then shows where and how much you can save.',
            ),
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
          const SizedBox(height: 8),
          // 潜力摘要：本圈 → 你自己的理论圈。
          Container(
            key: const ValueKey('driver-eval-potential'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.t('本圈', 'This lap'),
                        style: const TextStyle(color: Colors.white38, fontSize: 10),
                      ),
                      Text(
                        replayTimeLabel(ev.lapMs.round()),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.arrow_forward, size: 14, color: Colors.white24),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.t('你的理论圈', 'Your theoretical lap'),
                          style: const TextStyle(color: Colors.white38, fontSize: 10),
                        ),
                        Text(
                          replayTimeLabel(ev.theoreticalMs.round()),
                          style: const TextStyle(
                            color: _kGhostCyan,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      s.t('还能省', 'Left on table'),
                      style: const TextStyle(color: Colors.white38, fontSize: 10),
                    ),
                    Text(
                      ev.potentialMs > 0
                          ? '${(ev.potentialMs / 1000).toStringAsFixed(2)}s'
                          : s.t('已最佳', 'Best'),
                      style: TextStyle(
                        color: ev.potentialMs > 0
                            ? const Color(0xFF4ADE80)
                            : Colors.white38,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          // 四个达成率（全部相对本场上限）。
          _evalBar(s.t('抓地利用', 'Grip usage'), ev.gripUsePct, _kGhostCyan),
          _evalBar(s.t('弯心达成', 'Apex speed'), ev.apexPct, const Color(0xFF4ADE80)),
          _evalBar(s.t('出弯效率', 'Exit drive'), ev.exitPct, const Color(0xFFF59E0B)),
          _evalBar(s.t('转向平滑', 'Steering smoothness'), ev.smoothPct,
              const Color(0xFFA78BFA)),
          if (ev.gpsEstimated)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                s.t('G 值为 GPS 估算（未标定 IMU），仅供参考。',
                    'G values are GPS-estimated (IMU not calibrated); indicative only.'),
                style: const TextStyle(color: Colors.white38, fontSize: 10),
              ),
            ),
          const SizedBox(height: 10),
          Text(
            s.t('先改这几个弯 · 点一行跳到该弯回放', 'Fix these first · tap to jump'),
            style: const TextStyle(color: Colors.white70, fontSize: 11.5),
          ),
          const SizedBox(height: 6),
          if (focus.isEmpty)
            Text(
              s.t('每个弯都已是本场最好的一次。', 'Every corner is already your best this session.'),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            )
          else
            for (final c in focus) _evalCornerRow(c, s),
          if (restCount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                s.t(
                  '其余 $restCount 个弯合计还能省 ${(restMs / 1000).toStringAsFixed(2)}s',
                  '$restCount more corner(s): ${(restMs / 1000).toStringAsFixed(2)}s total',
                ),
                style: const TextStyle(color: Colors.white38, fontSize: 10.5),
              ),
            ),
          for (final l in ev.limitations)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                '· $l',
                style: const TextStyle(color: Colors.white38, fontSize: 10.5),
              ),
            ),
        ],
      ),
    );
  }

  Widget _evalBar(String label, double pct, Color color) {
    final v = pct.clamp(0.0, 100.0);
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          SizedBox(
            width: 62,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white54, fontSize: 10.5),
            ),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: v / 100,
                minHeight: 6,
                backgroundColor: Colors.white.withValues(alpha: 0.08),
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 34,
            child: Text(
              '${v.toStringAsFixed(0)}%',
              textAlign: TextAlign.right,
              style: TextStyle(color: color, fontSize: 10.5),
            ),
          ),
        ],
      ),
    );
  }

  /// 逐弯「往哪儿改」的定性提示：按最明显的短板给方向（不编数值）。
  String _evalHint(CornerTechnique c, S s) {
    if (c.gripUsePct < 70) {
      return s.t('抓地没用满：先修走线，别只堆入弯速度', 'Not using full grip: fix the line before adding speed');
    }
    if (c.apexGapKmh != null && c.apexGapKmh! < -3) {
      return s.t('弯心偏慢：晚点刹、更早贴内线', 'Apex too slow: brake later, tuck in earlier');
    }
    if (c.smoothnessPct < 40) {
      return s.t('方向偏碎：慢入快出更容易顺', 'Choppy steering: slow in, fast out');
    }
    return s.t('出弯开油还能再早一点', 'Get on the throttle a touch earlier');
  }

  Widget _evalCornerRow(CornerTechnique c, S s) {
    final gradeColor = switch (c.grade) {
      'A' => const Color(0xFF4ADE80),
      'B' => _kGhostCyan,
      'C' => const Color(0xFFF59E0B),
      _ => const Color(0xFFF87171),
    };
    // 差在哪：只说有数据的项，不堆形容词。
    final bits = <String>[];
    if (c.apexGapKmh != null && c.apexGapKmh! < -0.5) {
      bits.add(s.t(
        '弯心 ${c.apexKmh.toStringAsFixed(0)} km/h（最好慢 ${c.apexGapKmh!.abs().toStringAsFixed(1)}）',
        'apex ${c.apexKmh.toStringAsFixed(0)} km/h (${c.apexGapKmh!.abs().toStringAsFixed(1)} down)',
      ));
    } else {
      bits.add(s.t(
        '弯心 ${c.apexKmh.toStringAsFixed(0)} km/h',
        'apex ${c.apexKmh.toStringAsFixed(0)} km/h',
      ));
    }
    bits.add(s.t(
      '抓地 ${c.gripUsePct.toStringAsFixed(0)}%',
      'grip ${c.gripUsePct.toStringAsFixed(0)}%',
    ));
    if (c.bestMs != null) {
      bits.add(s.t(
        '该弯 ${(c.timeMs / 1000).toStringAsFixed(2)}s / 最好 ${(c.bestMs! / 1000).toStringAsFixed(2)}s',
        'corner ${(c.timeMs / 1000).toStringAsFixed(2)}s / best ${(c.bestMs! / 1000).toStringAsFixed(2)}s',
      ));
    } else {
      bits.add(s.t(
        '该弯 ${(c.timeMs / 1000).toStringAsFixed(2)}s',
        'corner ${(c.timeMs / 1000).toStringAsFixed(2)}s',
      ));
    }
    return InkWell(
      key: ValueKey('driver-eval-corner-${c.cornerNo}'),
      borderRadius: BorderRadius.circular(8),
      onTap: () {
        // 跳到这个弯的入弯点：时间轴、3D 回放、已对时视频同时跟过去。
        _timelinePos.value = c.entryMs.round();
        showAppNotice(
          context,
          s.t('已跳到 T${c.cornerNo} 回放位置', 'Jumped to T${c.cornerNo}'),
          AppNoticeKind.info,
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 26,
              height: 18,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: gradeColor.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                'T${c.cornerNo}',
                style: TextStyle(
                  color: gradeColor,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Container(
              width: 16,
              height: 18,
              alignment: Alignment.center,
              child: Text(
                c.grade,
                style: TextStyle(
                  color: gradeColor,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    bits.join(' · '),
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      height: 1.3,
                    ),
                  ),
                  Text(
                    _evalHint(c, s),
                    style: const TextStyle(
                      color: Colors.white38,
                      fontSize: 10,
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Text(
              c.potentialMs > 0
                  ? '-${(c.potentialMs / 1000).toStringAsFixed(2)}s'
                  : s.t('最佳', 'best'),
              style: TextStyle(
                color: c.potentialMs > 0
                    ? const Color(0xFF4ADE80)
                    : Colors.white38,
                fontSize: 11.5,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Icon(Icons.chevron_right, size: 16, color: Colors.white24),
          ],
        ),
      ),
    );
  }

  String _adviceText(CoachAdvice a, S s) {
    final c = a.cornerNo == null ? '' : 'T${a.cornerNo}';
    final loss = a.lossMs == null ? '' : coachSeconds(a.lossMs!);
    final v = a.value ?? 0;
    switch (a.kind) {
      case CoachKind.brakeEarly:
        return s.t(
          '$c 刹车点比参照圈早 ${v.round()} m，该弯损失 ${loss}s：把刹车点整体后移，先盯住参照圈的入弯参照物。',
          '$c: braking ${v.round()} m earlier, lost ${loss}s. Move the braking point later and pick a reference marker.',
        );
      case CoachKind.brakeLate:
        return s.t(
          '$c 刹车点更晚但该弯仍损失 ${loss}s：多为入弯过冲、错过弯心，先求稳再求晚。',
          '$c: braking later but still lost ${loss}s — likely overshooting the apex; stability first.',
        );
      case CoachKind.entrySlow:
        return s.t(
          '$c 入弯速度低 ${v.round()} km/h（损失 ${loss}s）：可尝试更晚刹车或带刹入弯。',
          '$c: entry speed ${v.round()} km/h lower (lost ${loss}s). Try braking later or trail braking.',
        );
      case CoachKind.apexSlow:
        return s.t(
          '$c 最小弯心速度低 ${v.round()} km/h（损失 ${loss}s）：弯心前松刹车，别把弯心速度压太低。',
          '$c: min apex speed ${v.round()} km/h lower (lost ${loss}s). Release the brake before the apex.',
        );
      case CoachKind.exitSlow:
        return s.t(
          '$c 出弯速度低 ${v.round()} km/h（损失 ${loss}s）：方向回正后再开油，把全油点提前。',
          '$c: exit speed ${v.round()} km/h lower (lost ${loss}s). Open the throttle earlier once the bike/car is upright.',
        );
      case CoachKind.lineOff:
        return s.t(
          '$c 弯心走线偏离参照圈 ${v.toStringAsFixed(1)} m（损失 ${loss}s）：先把走线贴回参照圈再谈速度。',
          '$c: apex line ${v.toStringAsFixed(1)} m off the reference (lost ${loss}s). Fix the line before chasing speed.',
        );
      case CoachKind.sectorLoss:
        return s.t(
          'S${a.sectorIndex} 比参照圈慢 ${coachSeconds(a.lossMs ?? 0)}s：本节最大失分段，先分析这一段里的弯。',
          'S${a.sectorIndex} is ${coachSeconds(a.lossMs ?? 0)}s slower: the biggest loss segment on this lap.',
        );
      case CoachKind.throttleHabit:
        return v < 0
            ? s.t(
                'OBD 实测全油门时间占比低 ${v.abs().toStringAsFixed(0)} 个百分点：出弯开油更晚 / 更保守。',
                'OBD full-throttle share is ${v.abs().toStringAsFixed(0)} points lower: throttle opens later or more conservatively.',
              )
            : s.t(
                'OBD 实测全油门时间占比高 ${v.toStringAsFixed(0)} 个百分点但仍慢：问题在弯中，不在开油。',
                'OBD full-throttle share is ${v.toStringAsFixed(0)} points higher yet still slower: the loss is mid-corner.',
              );
      case CoachKind.lapPace:
        final d = a.deltaMs ?? 0;
        return s.t(
          '与参照圈差 ${coachSeconds(d)}s（${d > 0 ? '慢' : '快'}），没有明显单点失分。',
          '${coachSeconds(d)}s vs the reference (${d > 0 ? 'slower' : 'faster'}); no clear single-point loss.',
        );
    }
  }

  /// 按本圈分段用时占比预填分界点（实测建议值，可改）。
  List<double>? _suggestedBoundaries() {
    final lap = _selected;
    if (lap == null || lap.sectorsMs.length != 3) return null;
    final total = lap.sectorsMs.fold<int>(0, (a, b) => a + b);
    if (total <= 0) return null;
    final b1 = lap.sectorsMs[0] / total;
    final b2 = (lap.sectorsMs[0] + lap.sectorsMs[1]) / total;
    return isValidBoundaries([b1, b2]) ? [b1, b2] : null;
  }

  Future<void> _showSubmitSectorDialog() async {
    final s = S.of(context);
    final trackId = widget.trip.trackId;
    if (trackId == null) return;
    final suggested = _suggestedBoundaries();
    final b1 = TextEditingController(
      text: suggested == null ? '' : (suggested[0] * 100).toStringAsFixed(1),
    );
    final b2 = TextEditingController(
      text: suggested == null ? '' : (suggested[1] * 100).toStringAsFixed(1),
    );
    final source = TextEditingController();
    final note = TextEditingController();
    var official = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setFlag) => AlertDialog(
          backgroundColor: _kCard,
          title: Text(s.t('提交分段证据', 'Submit sector evidence')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.t(
                    '分界点按圈内距离百分比填写（0~100）。来源必填，否则不受理。',
                    'Enter boundaries as % of lap distance (0-100). A source is required.',
                  ),
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: _numField(b1, 'S1 结束 %')),
                    const SizedBox(width: 8),
                    Expanded(child: _numField(b2, 'S2 结束 %')),
                  ],
                ),
                const SizedBox(height: 8),
                _textField(source, s.t('来源（官网 / 文件 / 链接）', 'Source (official site / doc / link)')),
                const SizedBox(height: 8),
                _textField(note, s.t('备注（可选）', 'Note (optional)')),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Checkbox(
                      value: official,
                      onChanged: (v) => setFlag(() => official = v ?? false),
                    ),
                    Expanded(
                      child: Text(
                        s.t('这是官方来源（非个人实测）', 'This is an official source (not personal measurement)'),
                        style: const TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.t('取消', 'Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(s.t('提交', 'Submit')),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final bounds = <double>[
      (double.tryParse(b1.text.trim()) ?? double.nan) / 100,
      (double.tryParse(b2.text.trim()) ?? double.nan) / 100,
    ];
    final reject = sectorSubmitRejection(
      boundaries: bounds,
      sourceRef: source.text,
    );
    if (reject != null) {
      showAppNotice(context, reject, AppNoticeKind.warning);
      return;
    }
    try {
      await SectorEvidenceService.instance.submit(
        trackId: trackId,
        kind: official
            ? SectorEvidenceKind.officialSource
            : SectorEvidenceKind.measured,
        boundaries: bounds,
        sourceRef: source.text,
        submitterNote: note.text,
        lapNumber: _selected?.number ?? 0,
      );
      await _loadSessionExtras();
      if (!mounted) return;
      showAppNotice(
        context,
        s.t('已提交，状态：待审核', 'Submitted; status: pending review'),
        AppNoticeKind.success,
      );
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        s.t('提交失败：$e', 'Submit failed: $e'),
        AppNoticeKind.error,
      );
    }
  }

  Widget _numField(TextEditingController c, String hint) => TextField(
    controller: c,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    style: const TextStyle(color: Colors.white, fontSize: 13),
    decoration: InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(color: Colors.white30, fontSize: 12),
      isDense: true,
      border: const OutlineInputBorder(),
    ),
  );

  Widget _textField(TextEditingController c, String hint) => TextField(
    controller: c,
    style: const TextStyle(color: Colors.white, fontSize: 12),
    decoration: InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(color: Colors.white30, fontSize: 12),
      isDense: true,
      border: const OutlineInputBorder(),
    ),
  );

  Future<void> _showEvidenceList() async {
    final s = S.of(context);
    final items = List<SectorEvidence>.from(_evidence);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        title: Text(s.t('分段证据', 'Sector evidence')),
        content: SizedBox(
          width: double.maxFinite,
          child: items.isEmpty
              ? Text(
                  s.t('还没有提交记录。', 'No submissions yet.'),
                  style: const TextStyle(color: Colors.white54),
                )
              : ListView(
                  shrinkWrap: true,
                  children: [
                    for (final e in items)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${e.kind.label} · ${e.status.label}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                          ),
                        ),
                        subtitle: Text(
                          '${(e.boundaries[0] * 100).toStringAsFixed(1)}% / '
                          '${(e.boundaries[1] * 100).toStringAsFixed(1)}% · '
                          '${s.t('来源', 'Source')}：${e.sourceRef}'
                          '${e.reviewNote.isEmpty ? '' : ' · ${s.t('审核', 'Review')}：${e.reviewNote}'}',
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 11,
                          ),
                        ),
                        trailing: e.status == SectorEvidenceStatus.pending
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: s.t('采纳', 'Approve'),
                                    icon: const Icon(
                                      Icons.check_circle_outline,
                                      color: Color(0xFF4ADE80),
                                      size: 20,
                                    ),
                                    onPressed: () {
                                      Navigator.of(ctx).pop();
                                      _reviewEvidence(
                                        e,
                                        SectorEvidenceStatus.approved,
                                      );
                                    },
                                  ),
                                  IconButton(
                                    tooltip: s.t('驳回', 'Reject'),
                                    icon: const Icon(
                                      Icons.cancel_outlined,
                                      color: Colors.redAccent,
                                      size: 20,
                                    ),
                                    onPressed: () {
                                      Navigator.of(ctx).pop();
                                      _reviewEvidence(
                                        e,
                                        SectorEvidenceStatus.rejected,
                                      );
                                    },
                                  ),
                                ],
                              )
                            : null,
                      ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.t('关闭', 'Close')),
          ),
        ],
      ),
    );
  }

  Future<void> _reviewEvidence(
    SectorEvidence e,
    SectorEvidenceStatus status,
  ) async {
    final s = S.of(context);
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        title: Text(
          status == SectorEvidenceStatus.approved
              ? s.t('采纳这条证据？', 'Approve this evidence?')
              : s.t('驳回这条证据？', 'Reject this evidence?'),
        ),
        content: TextField(
          controller: note,
          style: const TextStyle(color: Colors.white, fontSize: 13),
          decoration: InputDecoration(
            hintText: s.t('审核备注（必填）', 'Review note (required)'),
            hintStyle: const TextStyle(color: Colors.white30),
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.t('确认', 'Confirm')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await SectorEvidenceService.instance.review(
        e.id,
        status: status,
        reviewNote: note.text,
      );
      await _loadSessionExtras();
      if (!mounted) return;
      showAppNotice(
        context,
        status == SectorEvidenceStatus.approved
            ? s.t('已采纳，分段来源已更新', 'Approved; sector source updated')
            : s.t('已驳回', 'Rejected'),
        AppNoticeKind.success,
      );
    } catch (err) {
      if (!mounted) return;
      showAppNotice(
        context,
        s.t('审核失败：$err', 'Review failed: $err'),
        AppNoticeKind.error,
      );
    }
  }

  /// 本节 setup 卡（胎压 / 油量 / 天气快照）+ 赛道日汇总入口。
  Widget _sessionSetupCard() {
    final s = S.of(context);
    final no = widget.trip.sessionNo;
    final setup = _setup;
    Widget item(String label, String value) => Padding(
      padding: const EdgeInsets.only(right: 14, bottom: 4),
      child: Text(
        '$label：$value',
        style: const TextStyle(color: Colors.white70, fontSize: 12),
      ),
    );
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                no == null
                    ? s.t('本节 setup', 'Session setup')
                    : s.t('第 $no 节 setup', 'Session $no setup'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: _editSessionSetup,
                icon: const Icon(Icons.edit_outlined, size: 15),
                label: Text(
                  s.t('编辑', 'Edit'),
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            ],
          ),
          if (setup == null || !setup.hasAnyValue)
            Text(
              s.t(
                '未记录 setup：可填每节出车前的胎压 / 油量 / 天气快照。',
                'No setup recorded: add tire pressures, fuel and weather before each session.',
              ),
              style: const TextStyle(color: Colors.white38, fontSize: 11),
            )
          else
            Wrap(
              children: [
                item(
                  s.t('前胎压', 'Front'),
                  setup.tireFrontKpa == null
                      ? s.t('未填', 'n/a')
                      : '${setup.tireFrontKpa!.toStringAsFixed(0)} kPa',
                ),
                item(
                  s.t('后胎压', 'Rear'),
                  setup.tireRearKpa == null
                      ? s.t('未填', 'n/a')
                      : '${setup.tireRearKpa!.toStringAsFixed(0)} kPa',
                ),
                item(
                  s.t('油量', 'Fuel'),
                  setup.fuelPercent == null
                      ? s.t('未填', 'n/a')
                      : '${setup.fuelPercent!.toStringAsFixed(0)}%',
                ),
                if (setup.weather.trim().isNotEmpty)
                  item(s.t('天气', 'Weather'), setup.weather.trim()),
              ],
            ),
          const SizedBox(height: 4),
          TextButton.icon(
            onPressed: widget.loadTrip == null && _dayMetas.isEmpty
                ? null
                : _openTrackDaySummary,
            icon: const Icon(Icons.event_note_outlined, size: 16),
            label: Text(s.t('赛道日汇总', 'Track day summary')),
          ),
        ],
      ),
    );
  }

  /// 顶栏分享 / 导出菜单：VBO（首选）+ GPX + CSV。
  /// 三个格式的生成与命名统一走 trip_export_actions.dart，本页不加新格式。
  Widget _exportButton() {
    final s = S.of(context);
    return PopupMenuButton<String>(
      key: const ValueKey('analysis-export-menu'),
      tooltip: s.t('分享 / 导出', 'Share / export'),
      enabled: !_exporting,
      icon: _exporting
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white70,
              ),
            )
          : const Icon(Icons.ios_share, size: 20, color: Colors.white70),
      onSelected: _shareTrip,
      itemBuilder: (_) => [
        _exportItem(
          'vbo',
          Icons.speed,
          s.t('VBO（推荐）', 'VBO (recommended)'),
          s.t(
            'Circuit Tools / RaceChrono / dragy 通用 · 完整数据',
            'Works in Circuit Tools / RaceChrono / dragy · full data',
          ),
        ),
        _exportItem(
          'gpx',
          Icons.route,
          'GPX 1.1',
          s.t(
            '轨迹 + 分段航点 · 按隐私开关截首尾',
            'Track + sector waypoints · privacy trim applies',
          ),
        ),
        _exportItem(
          'csv',
          Icons.table_chart,
          'CSV',
          s.t(
            '逐点表 + 圈速表 · 完整数据',
            'Per-point table + laps table · full data',
          ),
        ),
      ],
    );
  }

  PopupMenuItem<String> _exportItem(
    String value,
    IconData icon,
    String title,
    String subtitle,
  ) {
    return PopupMenuItem<String>(
      value: value,
      height: 54,
      child: Row(
        children: [
          Icon(icon, size: 18, color: Colors.white54),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(title, style: const TextStyle(fontSize: 13)),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white38, fontSize: 10),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _shareTrip(String kind) async {
    final store = widget.store;
    if (store == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      await shareTripExport(trip: widget.trip, store: store, kind: kind);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(S.of(context).t('导出失败，请重试。', 'Export failed, please retry.')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _editSessionSetup() async {
    final s = S.of(context);
    final trip = widget.trip;
    final trackId = trip.trackId;
    if (trackId == null) return;
    final f = TextEditingController(
      text: _setup?.tireFrontKpa?.toStringAsFixed(0) ?? '',
    );
    final r = TextEditingController(
      text: _setup?.tireRearKpa?.toStringAsFixed(0) ?? '',
    );
    final fuel = TextEditingController(
      text: _setup?.fuelPercent?.toStringAsFixed(0) ?? '',
    );
    final weather = TextEditingController(text: _setup?.weather ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCard,
        title: Text(s.t('本节 setup', 'Session setup')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _numField(
                      f,
                      s.t('前胎压 kPa', 'Front kPa'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _numField(
                      r,
                      s.t('后胎压 kPa', 'Rear kPa'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _numField(fuel, s.t('油量 %（0~100）', 'Fuel % (0-100)')),
              const SizedBox(height: 8),
              _textField(weather, s.t('天气快照（温度 / 天气 / 路面）', 'Weather snapshot')),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.t('保存', 'Save')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    double? parse(TextEditingController c) {
      final t = c.text.trim();
      if (t.isEmpty) return null;
      return double.tryParse(t);
    }

    final setup = SessionSetup(
      tripId: trip.id,
      trackId: trackId,
      sessionNo: trip.sessionNo ?? 0,
      startMs: trip.startMs,
      tireFrontKpa: parse(f),
      tireRearKpa: parse(r),
      fuelPercent: parse(fuel),
      weather: weather.text.trim(),
    );
    await TrackDayLogService.instance.save(setup);
    if (!mounted) return;
    setState(() => _setup = setup);
    showAppNotice(
      context,
      s.t('已保存本节 setup', 'Session setup saved'),
      AppNoticeKind.success,
    );
  }

  void _openTrackDaySummary() {
    final trip = widget.trip;
    final trackId = trip.trackId;
    if (trackId == null) return;
    final metas = _dayMetas.isEmpty
        ? [
            TripMeta(
              trip.id,
              trip.mode,
              trip.startMs,
              trip.endMs,
              trip.distanceM,
              trip.score,
              false,
              isTrackMode: true,
              trackId: trackId,
              trackName: trip.trackName,
              sessionNo: trip.sessionNo,
            ),
          ]
        : _dayMetas;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TrackDaySummaryPage(
          trackId: trackId,
          trackName: trip.trackName,
          dayMs: trip.startMs,
          metas: metas,
          loadTrip: widget.loadTrip ?? (_) async => trip,
        ),
      ),
    );
  }

  /// 圈速板：理论圈置顶 + 每圈一行（圈速 / Δ vs 参照 / S1S2S3 色块）。
  ///
  /// 参考竞品的紧凑列表（见用户提供的截图）：一屏给出“理论、最佳、
  /// 每圈差在哪”，不再把圈速总览、圈次选择器、分段对比拆成三张卡。
  /// 分段配色与赛中 F1 口径一致：紫 = 该段即本节最快，绿 = 快于
  /// 参照圈同段，黄 = 慢于参照圈同段，灰 = 无数据/未计入。
  Widget _lapBoardCard({
    required List<Lap> laps,
    required Lap selected,
    required Lap? reference,
    required TrackSectorData? sectorData,
    required int? theoretical,
    required Lap? best,
    required int counted,
  }) {
    final s = S.of(context);
    const purple = Color(0xFFB026FF);
    const yellow = Color(0xFFEAB308);
    const cellEmpty = Color(0xFF262626);
    final sectorBest = bestSectorMs(laps);
    final n = math.max(3, sectorBest.length);
    final refSectors = reference?.sectorsMs ?? const <int>[];
    final refMs = reference?.durationMs;
    final counting = laps.where((l) => lapInvalidReason(l) == null).toList();
    final labels = n == 3
        ? const ['S1', 'S2', 'S3']
        : [for (var i = 0; i < n; i++) 'S${i + 1}'];

    Color cellColor(int? ms, int i, {bool countedLap = true}) {
      if (ms == null || !countedLap) return cellEmpty;
      final b = i < sectorBest.length ? sectorBest[i] : null;
      if (b != null && ms <= b) return purple;
      final r = i < refSectors.length ? refSectors[i] : null;
      if (r == null) return cellEmpty;
      return ms < r ? _kGreen : yellow;
    }

    Widget sectorCells(List<int?> sectors, {bool countedLap = true, bool theory = false}) {
      Widget cell(int? v, Color color) => Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          v == null ? '--' : (v / 1000).toStringAsFixed(3),
          maxLines: 1,
          overflow: TextOverflow.clip,
          style: TextStyle(
            color: color,
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      return Expanded(
        child: Row(
          children: [
            for (var i = 0; i < n; i++)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1.5),
                  child: cell(
                    i < sectors.length ? sectors[i] : null,
                    theory
                        ? purple
                        : cellColor(
                            i < sectors.length ? sectors[i] : null,
                            i,
                            countedLap: countedLap,
                          ),
                  ),
                ),
              ),
          ],
        ),
      );
    }
    Widget row({
      Key? key,
      required String no,
      required int? lapMs,
      required int? delta,
      required List<int?> sectors,
      required bool countedLap,
      required bool isTheory,
      required bool isCurrent,
      double? distanceM,
      Lap? lap,
      VoidCallback? onTap,
    }) {
      final color = !countedLap
          ? Colors.white38
          : (isTheory ? purple : Colors.white);
      final verified = lap != null && _verificationFor(lap).verified;
      return InkWell(
        key: key,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
          decoration: BoxDecoration(
            color: isCurrent ? Colors.white.withValues(alpha: 0.07) : null,
            border: Border(
              left: BorderSide(
                color: isCurrent ? _kRed : Colors.transparent,
                width: 2.5,
              ),
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 30,
                child: Text(
                  no,
                  style: TextStyle(
                    color: isTheory ? purple : color,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              SizedBox(
                width: 74,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            lapMs == null
                                ? '--:--.---'
                                : LapTimer.formatLapTime(lapMs),
                            maxLines: 1,
                            overflow: TextOverflow.clip,
                            style: TextStyle(
                              color: color,
                              fontSize: 12,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        if (verified) ...[
                          const SizedBox(width: 2),
                          const Tooltip(
                            message: '已验证圈速：外接 GPS ≥10Hz、定位精度达标、有效计入圈',
                            child: Icon(
                              Icons.verified,
                              size: 11,
                              color: Color(0xFF4ADE80),
                            ),
                          ),
                        ],
                      ],
                    ),
                    // v1.8.7：每圈行驶距离——判断圈速数据是否准确的重要指标。
                    // 取该圈轨迹按时间切片后的实测 haversine 累计距离，不编数。
                    if (distanceM != null && distanceM > 0)
                      Text(
                        key: ValueKey('lap-distance-$no'),
                        distanceM >= 1000
                            ? '${(distanceM / 1000).toStringAsFixed(2)} km'
                            : '${distanceM.round()} m',
                        maxLines: 1,
                        style: const TextStyle(
                          color: Colors.white38,
                          fontSize: 9,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
              ),
              SizedBox(
                width: 54,
                child: !countedLap
                    ? Text(
                        s.t('无效圈', 'Invalid'),
                        textAlign: TextAlign.right,
                        style: const TextStyle(color: _kRed, fontSize: 10),
                      )
                    : Text(
                        delta == null ? '' : LapTimer.formatDelta(delta),
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          color: delta == null
                              ? Colors.white24
                              : (delta < 0 ? _kGreen : _kRed),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
              const SizedBox(width: 6),
              sectorCells(
                sectors,
                countedLap: countedLap,
                theory: isTheory,
              ),
              if (lap != null && widget.trip.videoPaths.isNotEmpty)
                SizedBox(
                  width: 22,
                  height: 22,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    iconSize: 15,
                    tooltip: s.t('看这一圈', 'Watch this lap'),
                    onPressed: () => _showLapVideoSheet(lap),
                    icon: const Icon(
                      Icons.movie_outlined,
                      color: Colors.white38,
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                s.t('圈速', 'Laps'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              PopupMenuButton<int>(
                tooltip: s.t('选择参照圈', 'Choose reference lap'),
                padding: EdgeInsets.zero,
                onSelected: (num) {
                  final lap = counting.firstWhere(
                    (l) => l.number == num,
                    orElse: () => selected,
                  );
                  setState(() {
                    _reference = lap;
                    _scrub = 0;
                  });
                },
                itemBuilder: (_) => [
                  for (final l in counting)
                    PopupMenuItem(
                      value: l.number,
                      child: Text(
                        '${s.t('第 ${l.number} 圈', 'Lap ${l.number}')} · '
                        '${LapTimer.formatLapTime(l.durationMs)}',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                ],
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      reference == null
                          ? s.t('参照：最佳圈', 'Ref: best lap')
                          : s.t(
                              '参照：第 ${reference.number} 圈',
                              'Ref: lap ${reference.number}',
                            ),
                      style: const TextStyle(
                        color: _kGhostCyan,
                        fontSize: 11,
                      ),
                    ),
                    const Icon(
                      Icons.expand_more,
                      size: 15,
                      color: _kGhostCyan,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Expanded(
                child: _stat(
                  s.t('理论最佳圈', 'Theoretical best'),
                  theoretical == null
                      ? '--:--.---'
                      : LapTimer.formatLapTime(theoretical),
                ),
              ),
              Expanded(
                child: _stat(
                  s.t('最佳圈', 'Best'),
                  best == null
                      ? '--:--.---'
                      : LapTimer.formatLapTime(best.durationMs),
                ),
              ),
              Expanded(
                child: _stat(
                  s.t('计入', 'Counted'),
                  '$counted / ${laps.length}',
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // 表头。
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
            child: Row(
              children: [
                SizedBox(
                  width: 30,
                  child: Text(
                    s.t('圈', '#'),
                    style: const TextStyle(color: Colors.white38, fontSize: 10),
                  ),
                ),
                SizedBox(
                  width: 74,
                  child: Text(
                    s.t('圈速', 'Lap'),
                    style: const TextStyle(color: Colors.white38, fontSize: 10),
                  ),
                ),
                SizedBox(
                  width: 54,
                  child: Text(
                    s.t('Δ 参照', 'Δ ref'),
                    textAlign: TextAlign.right,
                    style: const TextStyle(color: Colors.white38, fontSize: 10),
                  ),
                ),
                const SizedBox(width: 6),
                for (final l in labels)
                  Expanded(
                    child: Text(
                      l,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 10,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const Divider(height: 6, color: Color(0xFF2A2A2A)),
          if (theoretical != null && sectorBest.isNotEmpty)
            row(
              no: s.t('理论', 'T'),
              lapMs: theoretical,
              delta: best == null ? null : theoretical - best.durationMs,
              sectors: sectorBest,
              countedLap: true,
              isTheory: true,
              isCurrent: false,
            ),
          for (final l in laps)
            row(
              key: ValueKey('lap-row-${l.number}'),
              no: '${l.number}',
              // 每圈实测行驶距离（同一圈切片口径），供核对圈速数据准确性。
              distanceM: _sliceFor(l).totalDistance,
              lapMs: l.durationMs,
              delta: (reference == null || identical(l, reference))
                  ? (best == null || identical(l, best)
                        ? null
                        : l.durationMs - best.durationMs)
                  : l.durationMs - (refMs ?? l.durationMs),
              sectors: l.sectorsMs,
              countedLap: lapInvalidReason(l) == null,
              isTheory: false,
              isCurrent: selected.number == l.number && !_isRefLap(l),
              lap: l,
              onTap: () => setState(() {
                _selected = l;
                _scrub = 0;
              }),
            ),
          const SizedBox(height: 4),
          Text(
            s.t(
              '紫 = 本节最快分段 · 绿/黄 = 相对参照圈 · 点击行切换分析圈 · 电影图标看这一圈 · ✓ = 已验证圈速',
              'Purple = session-best sector · green/yellow = vs reference · tap a row to analyze · movie icon = watch this lap · ✓ = verified lap',
            ),
            style: const TextStyle(color: Colors.white38, fontSize: 10),
          ),
          if (sectorData == null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                selected.sectorsMs.length == 3
                    ? s.t(
                        '自建赛道：按计时器的 3 个分段点显示 S1/S2/S3',
                        'Custom track: S1/S2/S3 from the timer\'s three sector points',
                      )
                    : s.t(
                        '未查到该赛道扇区数据，分段按计时分段显示',
                        'No sector data for this track; timing sectors are shown',
                      ),
                style: const TextStyle(color: Colors.white30, fontSize: 10),
              ),
            ),
          if (_refTrip != null && reference != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                s.t(
                  '当前参照：${_refLabel(reference)}',
                  'Reference: ${_refLabel(reference)}',
                ),
                style: const TextStyle(color: _kGhostCyan, fontSize: 11),
              ),
            ),
          if (widget.loadTrip != null &&
              widget.sameTrackTrips.any((m) => m.id != widget.trip.id))
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _pickComparisonTrip,
                icon: const Icon(Icons.compare_arrows, size: 16),
                label: Text(
                  _refTrip == null
                      ? s.t('加入同赛道记录做对比', 'Compare with another session')
                      : s.t('更换对比记录', 'Change comparison session'),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 轨迹走线图（含 3D 回放）——区块置顶并放大（地图 220 → 340），
  /// 3D 回放按钮排到第一个。原来这段挂在“本节行程总览”中段，用户
  /// 反馈想一进页面就看到走线，故抽成独立区块放在页面最上方。
  /// 3D 回放（本页唯一视图）+ 统一时间轴，合并成同一张卡。
  ///
  /// 口径变化（用户反馈）：不再提供「卫星地图 / 示意地图 / 赛道库轮廓 /
  /// 参考圈叠加」这一排切换按钮——这一页只做 3D 回放；视图筛选、横屏、
  /// 分段入口统一收进右上角菜单，时间轴紧贴回放下方、同一张卡同一播放头。
  List<Widget> _trackLineSection() {
    final s = S.of(context);
    final pts = widget.trip.points;

    // 3D 回放：有计入圈时以「分析圈」为当前圈，并与对比圈同屏 VS。
    _LapSlice? replaySlice;
    _LapSlice? replayRefSlice;
    int? replayLapNumber;
    int? replayRefLapNumber;
    int? replayLapMs;
    int? replayRefLapMs;
    final selectedLap = _selected;
    if (selectedLap != null && selectedLap.durationMs > 0) {
      final cur = _sliceFor(selectedLap);
      if (cur.points.length >= 2) {
        replaySlice = cur;
        replayLapNumber = selectedLap.number;
        replayLapMs = selectedLap.durationMs;
        Lap? cmp;
        if (_reference != null && !_sameLap(_reference, selectedLap)) {
          cmp = _reference;
        } else {
          final others = widget.laps
              .where((l) => l.number != selectedLap.number && l.counted)
              .toList();
          if (others.isNotEmpty) {
            cmp = others.reduce((a, b) => a.durationMs <= b.durationMs ? a : b);
          }
        }
        if (cmp != null) {
          final rs = _sliceFor(cmp);
          if (rs.points.length >= 2) {
            replayRefSlice = rs;
            replayRefLapNumber = cmp.number;
            replayRefLapMs = cmp.durationMs;
          }
        }
      }
    }
    final replayRefPoints = _showReferenceOverlay ? replayRefSlice : null;
    final slice = replaySlice;
    final slicePoints = slice?.points ?? pts;

    final header = Row(
      children: [
        Text(
          s.t('3D 回放', '3D replay'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (replayLapNumber != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    s.t('第 $replayLapNumber 圈', 'Lap $replayLapNumber'),
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
                const Spacer(),
                _replayMenu(
                  slice: slice,
                  refSlice: replayRefSlice,
                  lapNumber: replayLapNumber,
                  refLapNumber: replayRefLapNumber,
                  lapMs: replayLapMs,
                  refLapMs: replayRefLapMs,
                  pts: pts,
        ),
      ],
    );
    // 只看数据时仍保留这张卡的头（标题 + 菜单）：否则菜单跟着回放一起隐藏，
    // 用户就没有入口切回其它视图。
    if (_focus == AnalysisFocus.data) {
      return [_card(child: header)];
    }
    return [
      _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            header,
            const SizedBox(height: 8),
            Replay3dView(
              key: const ValueKey('analysis-3d-replay'),
              points: slicePoints,
              referencePoints: replayRefPoints?.points,
              currentLapNumber: replayLapNumber,
              referenceLapNumber: replayRefLapNumber,
              currentLapMs: replayLapMs,
              referenceLapMs: replayRefLapMs,
              height: 380,
              // 统一时间轴：回放与六曲线/视频共用同一播放头。
              position: _timelinePos,
              onPositionChanged: (ms) {
                if (_timelinePos.value != ms) _timelinePos.value = ms;
              },
            ),
            const SizedBox(height: 10),
            Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
            const SizedBox(height: 8),
            // 时间轴与回放同一张卡、同一播放头：拖播放头，上面 3D 回放同步跳。
            LapTimelineView(
              key: const ValueKey('analysis-unified-timeline'),
              points: slicePoints,
              referencePoints: replayRefSlice?.points,
              position: _timelinePos,
              onSeekMs: (ms) {
                if (_timelinePos.value != ms) _timelinePos.value = ms;
              },
              videoPaths: _videoPaths,
              videoOffsetsMs: [
                for (final sp in videoSegmentSpans(widget.trip)) sp.offsetMs,
              ],
              sectorFractions: _timelineSectorFractions(slice),
              expanded: _timelineExpanded,
              height: 300,
            ),
            // 分段与实际分段耗时：与上方时间轴同一套里程分界（同一数据源）。
            if (_timelineSectorFractions(slice).isNotEmpty) ...[
              const SizedBox(height: 6),
              _sectorSplitRow(slicePoints, _timelineSectorFractions(slice)),
            ],
          ],
        ),
      ),
    ];
  }

  /// 分段耗时行：按赛道包分界点切段，逐段给出本圈实测用时。
  /// 只在有核实分界时显示——没有分界就不编 S1/S2/S3。
  Widget _sectorSplitRow(List<TrackPoint> points, List<double> fractions) {
    final marks = timelineSectorMarksMs(points, fractions);
    if (marks.isEmpty) return const SizedBox.shrink();
    final bounds = <int>[0, ...marks, points.last.timeMs - points.first.timeMs];
    return Wrap(
      key: const ValueKey('analysis-sector-splits'),
      spacing: 10,
      runSpacing: 4,
      children: [
        for (var i = 0; i < bounds.length - 1; i++)
          Text(
            'S${i + 1} ${((bounds[i + 1] - bounds[i]) / 1000).toStringAsFixed(2)}s',
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
      ],
    );
  }

  /// 时间轴分段参照：赛道包里的分界点（圈距离分数 0~1）。
  /// 没有核实分段就返回空——不猜、不硬标 S1/S2/S3。
  List<double> _timelineSectorFractions(_LapSlice? slice) {
    if (slice == null || slice.totalDistance <= 0) return const [];
    final data = _sectorData;
    if (data == null || !data.hasBoundaries) return const [];
    final fr = data.fractionsFromGates.isNotEmpty
        ? data.fractionsFromGates
        : data.boundaries;
    return [for (final f in fr) f.clamp(0.0, 1.0)];
  }

  /// 3D 回放卡右上角菜单：视图筛选 / 横屏沉浸 / 视频管理 / 分段入口，
  /// 全部收进一个入口，页面上不再铺一排按钮。
  Widget _replayMenu({
    required _LapSlice? slice,
    required _LapSlice? refSlice,
    required int? lapNumber,
    required int? refLapNumber,
    required int? lapMs,
    required int? refLapMs,
    required List<TrackPoint> pts,
  }) {
    final s = S.of(context);
    String focusLabel(AnalysisFocus f) => switch (f) {
          AnalysisFocus.all => s.t('全部内容', 'Everything'),
          AnalysisFocus.data => s.t('只看数据', 'Data only'),
          AnalysisFocus.replay => s.t('只看回放', 'Replay only'),
          AnalysisFocus.video => s.t('只看视频', 'Video only'),
        };
    return PopupMenuButton<String>(
      key: const ValueKey('analysis-replay-menu'),
      icon: const Icon(Icons.more_vert, size: 20, color: Colors.white70),
      tooltip: s.t('显示与操作', 'Display & actions'),
      onSelected: (v) {
        if (v == 'landscape') {
          _openLandscape(
            replaySlice: slice,
            replayRefSlice: refSlice,
            replayLapNumber: lapNumber,
            replayRefLapNumber: refLapNumber,
            replayLapMs: lapMs,
            replayRefLapMs: refLapMs,
            pts: pts,
          );
          return;
        }
        if (v == 'videos') {
          setState(() => _focus = AnalysisFocus.video);
          return;
        }
        if (v == 'submit') {
          _showSubmitSectorDialog();
          return;
        }
        if (v == 'evidence') {
          _showEvidenceList();
          return;
        }
        final hit = AnalysisFocus.values.firstWhere(
          (f) => 'focus:${f.name}' == v,
          orElse: () => _focus,
        );
        setState(() => _focus = hit);
      },
      itemBuilder: (_) => [
        for (final f in AnalysisFocus.values)
          PopupMenuItem(
            value: 'focus:${f.name}',
            child: Row(
              children: [
                Icon(
                  _focus == f ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  size: 16,
                  color: _focus == f ? _kGhostCyan : Colors.white38,
                ),
                const SizedBox(width: 8),
                Text(focusLabel(f), style: const TextStyle(fontSize: 13)),
              ],
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'landscape',
          child: Row(
            children: [
              const Icon(Icons.screen_rotation, size: 16, color: Colors.white70),
              const SizedBox(width: 8),
              Text(s.t('横屏数据工作台', 'Landscape workbench'),
                  style: const TextStyle(fontSize: 13)),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'videos',
          child: Row(
            children: [
              const Icon(Icons.video_library_outlined,
                  size: 16, color: Colors.white70),
              const SizedBox(width: 8),
              Text(s.t('管理 / 替换已关联视频', 'Manage / replace videos'),
                  style: const TextStyle(fontSize: 13)),
            ],
          ),
        ),
        if (widget.trip.trackId != null) ...[
          const PopupMenuDivider(),
          PopupMenuItem(
            value: 'submit',
            child: Text(s.t('提交实测分段', 'Submit sectors'),
                style: const TextStyle(fontSize: 13)),
          ),
          PopupMenuItem(
            value: 'evidence',
            child: Text(s.t('审核证据', 'Review evidence'),
                style: const TextStyle(fontSize: 13)),
          ),
        ],
      ],
    );
  }

  /// 横屏沉浸模式：左侧 3D 卫星回放 + 视频，右侧统一时间轴成绩对比。
  void _openLandscape({
    required _LapSlice? replaySlice,
    required _LapSlice? replayRefSlice,
    required int? replayLapNumber,
    required int? replayRefLapNumber,
    required int? replayLapMs,
    required int? replayRefLapMs,
    required List<TrackPoint> pts,
  }) {
    final cur = replaySlice?.points ?? pts;
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _LandscapeAnalysis(
          points: cur,
          referencePoints: replayRefSlice?.points,
          currentLapNumber: replayLapNumber,
          referenceLapNumber: replayRefLapNumber,
          currentLapMs: replayLapMs,
          referenceLapMs: replayRefLapMs,
          videoPaths: _videoPaths,
          videoSpans: videoSegmentSpans(widget.trip),
          sectorFractions: _timelineSectorFractions(replaySlice),
          vehicleMode: widget.trip.mode,
        ),
      ),
    );
  }

  /// 关键数据（常驻，不折叠）+ 模式专属模块。
  ///
  /// 信息架构按重要度分层：顶部走线/3D、圈速板之后紧跟关键数据；
  /// 速度/累计得失、G 分析、海拔剖面作为传感器核心常驻（见 build）。
  /// 原先的 TripOverviewCard / TripSpeedChartCard / TripAltitudeCard
  /// 与这里的「关键极值」、海拔剖面卡重复，已移除，避免同页两套
  /// 里程/极速/海拔卡片。
  List<Widget> _tripOverviewSection() {
    final s = S.of(context);
    final trip = widget.trip;
    final pts = trip.points;
    final durMs = trip.endMs - trip.startMs;
    final avgKmh = durMs > 0
        ? (trip.distanceM / 1000) / (durMs / 3600000.0)
        : 0.0;
    final maxLong = pts.isEmpty
        ? 0.0
        : pts.map((p) => p.longG).reduce(math.max);
    final maxBrake = pts.isEmpty
        ? 0.0
        : -pts.map((p) => p.longG).reduce(math.min);
    final maxLat = pts.isEmpty
        ? 0.0
        : pts.map((p) => p.latG.abs()).reduce(math.max);
    final splits = trip.mode == TripMode.bike
        ? paceSplitsKm(pts)
        : const <double>[];
    final leanOver30 = trip.mode == TripMode.moto
        ? pts.where((p) => p.roll.abs() > 30).length
        : 0;
    return [
      Text(
        s.t('关键数据', 'Key data'),
        style: const TextStyle(
          color: Colors.white,
          fontSize: 16,
          fontWeight: FontWeight.bold,
        ),
      ),
      const SizedBox(height: 8),
      _card(
        child: Wrap(
          spacing: 18,
          runSpacing: 10,
          children: [
            _stat(
              s.t('总里程', 'Distance'),
              '${(trip.distanceM / 1000).toStringAsFixed(2)} km',
            ),
            _stat(s.t('总时长', 'Duration'), _fmtDur(durMs)),
            _stat(
              s.t('平均时速', 'Avg speed'),
              '${avgKmh.toStringAsFixed(0)} km/h',
            ),
            _stat(
              s.t('极速', 'Top speed'),
              '${(trip.maxSpeed * 3.6).toStringAsFixed(0)} km/h',
            ),
            _stat(
              s.t('纵向 G 极值', 'Long. G extremes'),
              s.t(
                '加速 ${maxLong.toStringAsFixed(2)}g / 刹车 ${maxBrake.toStringAsFixed(2)}g',
                'Accel ${maxLong.toStringAsFixed(2)}g / brake ${maxBrake.toStringAsFixed(2)}g',
              ),
            ),
            _stat(
              s.t('横向 G 极值', 'Lat. G extremes'),
              '${maxLat.toStringAsFixed(2)}g',
            ),
            _stat(
              s.t('最大合成 G', 'Max combined G'),
              pts.isEmpty
                  ? s.t('暂无', 'None')
                  : '${trip.maxG.toStringAsFixed(2)}g',
            ),
          ],
        ),
      ),
      // OBD 无实测采样时只留一行状态，不再占一整张卡。
      if (trip.obdSamples.isEmpty) ...[
        const SizedBox(height: 6),
        Text(
          widget.obdConnected
              ? s.t('OBD 已连接，暂无数据', 'OBD connected, no data yet')
              : s.t(
                  '未连接 OBD，暂无此通道',
                  'OBD not connected; channel unavailable',
                ),
          style: const TextStyle(color: Colors.white54, fontSize: 11),
        ),
      ],
      if (trip.mode == TripMode.moto) ...[
        const SizedBox(height: 12),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                s.t('压弯数据', 'Lean data'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                s.t(
                  '最大压弯角 ${trip.maxLean.toStringAsFixed(0)}° · 超 30° 约 $leanOver30 秒（1Hz 采样点数）',
                  'Max lean ${trip.maxLean.toStringAsFixed(0)}° · over 30° for about $leanOver30 s (1 Hz samples)',
                ),
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
              Text(
                s.t(
                  '仅手机固定在车上且标定后可信；未确认固定时仅作参考。',
                  'Reliable only with the phone mounted and calibrated; otherwise a guide.',
                ),
                style: const TextStyle(color: Colors.white54, fontSize: 11),
              ),
            ],
          ),
        ),
      ],
      if (trip.mode == TripMode.bike) ...[
        const SizedBox(height: 12),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                s.t('配速分段', 'Pace splits'),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              if (splits.isEmpty)
                Text(
                  s.t(
                    '不足 1 公里，暂无整公里配速分段',
                    'Under 1 km; no whole-kilometer splits',
                  ),
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                )
              else
                for (var i = 0; i < splits.length; i++)
                  Text(
                    s.t(
                      '第 ${i + 1} 公里：${splits[i].toStringAsFixed(2)} min/km',
                      'Km ${i + 1}: ${splits[i].toStringAsFixed(2)} min/km',
                    ),
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
            ],
          ),
        ),
      ],
      // 汽车 / 卡丁车：有圈速时弯道与横向 G 由「弯角分析」统一呈现，
      // 这里只在无圈速（没有弯角分析卡）时补一张，避免同页重复。
      if ((trip.mode == TripMode.car || trip.mode == TripMode.kart) &&
          _selected == null) ...[
        const SizedBox(height: 12),
        _carCornerCard(),
      ],
    ];
  }

  /// 传感器核心卡（常驻）：速度与累计得失，距离轴。
  ///
  /// 数据只取传入切片（分析圈；无圈速时由调用方退回整节实测轨迹），
  /// 不补点、不猜值。横向/纵向 G 由下方 TripGChartCard（G-G 散点 +
  /// 纵横 G 曲线 + 分布）单独呈现，这里不再重复画一条 G 曲线。
  /// 交互：捏合缩放、双击复位整圈、横向拖动 scrub、点分段缩放。
  Widget _sensorCurvesCard({
    required _LapSlice? slice,
    required List<double> deltaCurve,
    required List<double>? refSpeedValues,
    required bool showRefSpeedLine,
    required Lap? selected,
    required Lap? reference,
    required TrackSectorData? sectorData,
  }) {
    final s = S.of(context);
    final fractions = (slice == null || slice.totalDistance <= 0)
        ? <double>[]
        : slice.distances.map((d) => d / slice.totalDistance).toList();
    var scrubIndex = 0;
    if (fractions.isNotEmpty) {
      var bestDist = double.infinity;
      for (var i = 0; i < fractions.length; i++) {
        final d = (fractions[i] - _scrub).abs();
        if (d < bestDist) {
          bestDist = d;
          scrubIndex = i;
        }
      }
    }
    final hasSectorChips =
        (sectorData != null && sectorData.hasBoundaries) ||
        (selected?.sectorsMs.length ?? 0) == 3;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.t('曲线（距离轴）', 'Curves (distance)'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              TextButton(
                onPressed: _resetView,
                child: Text(s.t('整圈', 'Whole lap')),
              ),
            ],
          ),
          Text(
            s.t(
              '捏合缩放 · 双击复位整圈 · 横向拖动联动图表与走线 · 点分段缩放到该分段',
              'Pinch to zoom · double-tap to reset · drag to scrub · tap a sector to zoom',
            ),
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
          const SizedBox(height: 6),
          if (hasSectorChips) ...[
            Wrap(
              spacing: 6,
              children: [
                for (var i = 0; i < 3; i++)
                  ActionChip(
                    label: Text('S${i + 1}'),
                    onPressed: () => _zoomToSector(i),
                  ),
              ],
            ),
            const SizedBox(height: 6),
          ],
          GestureDetector(
            onDoubleTap: _resetView,
            onScaleUpdate: (d) {
              setState(() {
                if (d.scale != 1.0) {
                  // 捏合缩放：以当前窗口中心缩放（手势区域宽度
                  // 未经布局确认时，不用 focalPoint 猜比例）。
                  final width = _viewEnd - _viewStart;
                  final newWidth = (width / d.scale).clamp(0.05, 1.0);
                  final center = (_viewStart + _viewEnd) / 2;
                  _viewStart = (center - newWidth / 2).clamp(0.0, 1.0);
                  _viewEnd = (_viewStart + newWidth).clamp(0.0, 1.0);
                  if (_viewEnd - _viewStart < newWidth) {
                    _viewStart = _viewEnd - newWidth;
                  }
                }
                // scale == 1 时的单指拖动由 onHorizontalDragUpdate
                // 处理为 scrub。
              });
            },
            onHorizontalDragUpdate: (d) {
              // 以拖动增量按当前窗口宽度换算 scrub 步进：
              // 整屏宽对应一个窗口宽度，方向与拖动一致。
              setState(() {
                _scrub =
                    (_scrub +
                            d.delta.dx /
                                300 *
                                (_viewEnd - _viewStart))
                        .clamp(0.0, 1.0);
              });
            },
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _chartTitle(s.t('速度', 'Speed')),
                _SeriesChart(
                  xs: fractions,
                  series: [
                    _Series(
                      values: slice == null
                          ? const <double>[]
                          : slice.points.map((p) => p.speed * 3.6).toList(),
                      color: _kRed,
                    ),
                    // 参照圈速度线（青色虚线，按距离插值到分析圈的
                    // 距离轴上；门控见 showRefSpeedLine）。
                    if (showRefSpeedLine)
                      _Series(
                        values: refSpeedValues!,
                        color: _kGhostCyan,
                        dashed: true,
                      ),
                  ],
                  viewStart: _viewStart,
                  viewEnd: _viewEnd,
                  scrub: _scrub,
                  sectorBoundaries: sectorData?.boundaries ?? const [],
                  unit: 'km/h',
                ),
                // 速度曲线图例（只在画了第二条线时出现）。
                if (showRefSpeedLine)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      s.t(
                        '红色 = 第 ${selected?.number ?? '-'} 圈 · 青色 = 参照圈（第 ${reference?.number ?? '-'} 圈）',
                        'Red = lap ${selected?.number ?? '-'} · cyan = reference lap (${reference?.number ?? '-'})',
                      ),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                _chartTitle(
                  s.t(
                    '累计得失（相对参照圈，负 = 更快）',
                    'Cumulative delta (vs reference; negative = faster)',
                  ),
                ),
                _SeriesChart(
                  xs: fractions,
                  series: [_Series(values: deltaCurve, color: _kGreen)],
                  viewStart: _viewStart,
                  viewEnd: _viewEnd,
                  scrub: _scrub,
                  sectorBoundaries: sectorData?.boundaries ?? const [],
                  unit: 's',
                  isDeltaSeconds: true,
                  showZeroLine: true,
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          // scrub 联动读数。
          if (slice != null && slice.points.isNotEmpty)
            Text(
              s.t(
                '进度：${(_scrub * 100).toStringAsFixed(0)}% · '
                    '速度 ${(slice.points[scrubIndex].speed * 3.6).toStringAsFixed(0)} km/h · '
                    '得失 ${deltaCurve.isEmpty ? '--' : '${deltaCurve[scrubIndex] >= 0 ? '+' : ''}${(deltaCurve[scrubIndex] / 1000).toStringAsFixed(3)}s'} · '
                    '横向 G ${slice.points[scrubIndex].latG.toStringAsFixed(2)} · '
                    '纵向 G ${slice.points[scrubIndex].longG.toStringAsFixed(2)}',
                'Progress: ${(_scrub * 100).toStringAsFixed(0)}% · '
                    'speed ${(slice.points[scrubIndex].speed * 3.6).toStringAsFixed(0)} km/h · '
                    'delta ${deltaCurve.isEmpty ? '--' : '${deltaCurve[scrubIndex] >= 0 ? '+' : ''}${(deltaCurve[scrubIndex] / 1000).toStringAsFixed(3)}s'} · '
                    'lat G ${slice.points[scrubIndex].latG.toStringAsFixed(2)} · '
                    'long G ${slice.points[scrubIndex].longG.toStringAsFixed(2)}',
              ),
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            )
          else
            Text(
              s.t(
                '该圈暂无轨迹点，曲线为空',
                'No track points for this lap; curves are empty',
              ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
        ],
      ),
    );
  }

  /// 汽车 / 卡丁车的替代数据卡：压弯只对摩托有意义，这里用同一批
  /// 实测点做弯道与横向 G 汇总，不补造摩托压弯数据。
  Widget _carCornerCard() {
    final s = S.of(context);
    final pts = widget.trip.points;
    final corners = analyzeCorners(pts);
    final left = corners
        .where((c) => c.direction == CornerDirection.left)
        .length;
    final right = corners.length - left;
    final calibrated = pts.any((p) => p.calibrated);
    // 横向 G 极值：有标定用传感器实测；未标定用弯角卡的 GPS 估算
    // （v·ω）兜底，界面文案会标注“GPS 估算”，不当 0、不冒充实测。
    double? maxLat = !calibrated || pts.isEmpty
        ? null
        : pts.map((p) => p.latG.abs()).reduce(math.max);
    var latEstimated = false;
    if (maxLat == null) {
      for (final c in corners) {
        final v = c.maxLateralG;
        if (v != null && (maxLat == null || v > maxLat)) {
          maxLat = v;
          latEstimated = c.lateralGEstimated;
        }
      }
    }
    final avgApex = corners.isEmpty
        ? null
        : corners.map((c) => c.apexKmh).reduce((a, b) => a + b) /
              corners.length;
    final slowest = [...corners]
      ..sort((a, b) => a.apexKmh.compareTo(b.apexKmh));
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t('弯道与横向 G', 'Corners and lateral G'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          if (corners.isEmpty)
            Text(
              s.t(
                '本趟未识别到弯道：轨迹点不足，或全程为直道。',
                'No corners detected: too few points or a straight route.',
              ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            )
          else ...[
            Wrap(
              spacing: 16,
              runSpacing: 8,
              children: [
                _stat(s.t('弯道数', 'Corners'), '${corners.length}'),
                _stat(s.t('左弯 / 右弯', 'Left / right'), '$left / $right'),
                _stat(
                  s.t('最大横向 G', 'Max lateral G'),
                  maxLat == null
                      ? '—'
                      : '${maxLat.toStringAsFixed(2)}g'
                            '${latEstimated ? s.t('（GPS 估算）', ' (GPS est.)') : ''}',
                ),
                if (avgApex != null)
                  _stat(
                    s.t('平均弯心速度', 'Avg apex speed'),
                    '${avgApex.toStringAsFixed(0)} km/h',
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              s.t('最慢弯心（入弯 → 弯心 → 出弯）', 'Slowest apex (entry → apex → exit)'),
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
            const SizedBox(height: 2),
            for (final c in slowest.take(3))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  s.t(
                    '第 ${c.index} 弯 ${c.direction == CornerDirection.right ? '右' : '左'}：'
                        '${c.entryKmh.toStringAsFixed(0)} → '
                        '${c.apexKmh.toStringAsFixed(0)} → '
                        '${c.exitKmh.toStringAsFixed(0)} km/h · '
                        '弯长 ${c.lengthM.toStringAsFixed(0)} m',
                    'Corner ${c.index} ${c.direction == CornerDirection.right ? 'right' : 'left'}: '
                        '${c.entryKmh.toStringAsFixed(0)} → '
                        '${c.apexKmh.toStringAsFixed(0)} → '
                        '${c.exitKmh.toStringAsFixed(0)} km/h · '
                        'length ${c.lengthM.toStringAsFixed(0)} m',
                  ),
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
          ],
          const SizedBox(height: 4),
          Text(
            s.t(
              '弯道由轨迹曲率与航向净变化识别，不依赖传感器标定；'
                  '横向 G 优先用传感器实测，未标定时按 GPS 车速与航向角速度估算并标注“GPS 估算”。',
              'Corners are detected from track curvature and net heading change, no calibration needed. '
                  'Lateral G uses the IMU when calibrated; otherwise it is estimated from GPS speed and yaw rate and labelled as an estimate.',
            ),
            style: const TextStyle(color: Colors.white38, fontSize: 11),
          ),
        ],
      ),
    );
  }

  /// OBD 通道：只读本趟 [Trip.obdSamples]（每秒一条实测采样）。
  /// 有采样：画真实 OBD 车速曲线 + 极值（最高车速 / 转速 / 油门 /
  /// 水温，缺值那项不写数、不编数）；无采样时整卡不渲染（状态行
  /// 已并入上方「关键数据」，避免整张占位卡）。
  Widget _obdSection() {
    final tr = S.of(context);
    final samples = widget.trip.obdSamples;
    if (samples.isEmpty) return const SizedBox.shrink();
    List<double> speeds = const [];
    List<double> xs = const [];
    double? maxRpm;
    double? maxThr;
    double? maxCool;
    {
      speeds = samples
          .map((s) => (s['vKmh'] as num?)?.toDouble() ?? 0)
          .toList();
      final times = samples.map((s) => (s['t'] as num?)?.toInt() ?? 0).toList();
      final span = times.last - times.first;
      xs = span > 0
          ? times.map((t) => (t - times.first) / span).toList()
          : List<double>.filled(times.length, 0);
      for (final s in samples) {
        final rpm = (s['rpm'] as num?)?.toDouble();
        if (rpm != null) maxRpm = maxRpm == null ? rpm : math.max(maxRpm, rpm);
        final thr = (s['thr'] as num?)?.toDouble();
        if (thr != null) maxThr = maxThr == null ? thr : math.max(maxThr, thr);
        final cool = (s['cool'] as num?)?.toDouble();
        if (cool != null) {
          maxCool = maxCool == null ? cool : math.max(maxCool, cool);
        }
      }
    }
    final maxSpeed = speeds.isEmpty ? 0.0 : speeds.reduce(math.max);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr.t('OBD 通道', 'OBD channels'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            tr.t(
              '通道：车速 / 转速 / 油门 / 水温（ELM327 实测采样）',
              'Channels: speed / RPM / throttle / coolant (ELM327 samples)',
            ),
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 8,
              children: [
                _stat(tr.t('实测采样', 'Samples'), '${samples.length}'),
                _stat(
                  tr.t('最高车速', 'Top speed'),
                  '${maxSpeed.toStringAsFixed(0)} km/h',
                ),
                _stat(
                  tr.t('最高转速', 'Max RPM'),
                  maxRpm == null ? '—' : '${maxRpm.toStringAsFixed(0)} rpm',
                ),
                _stat(
                  tr.t('最大油门', 'Max throttle'),
                  maxThr == null ? '—' : '${maxThr.toStringAsFixed(0)} %',
                ),
                _stat(
                  tr.t('最高水温', 'Max coolant'),
                  maxCool == null ? '—' : '${maxCool.toStringAsFixed(0)} ℃',
                ),
              ],
            ),
            const SizedBox(height: 8),
            _chartTitle(
              tr.t(
                'OBD 车速（实测采样，未连接时段无曲线）',
                'OBD speed (measured samples; no curve when disconnected)',
              ),
            ),
            _SeriesChart(
              xs: xs,
              series: [_Series(values: speeds, color: const Color(0xFF38BDF8))],
              viewStart: 0,
              viewEnd: 1,
              scrub: 0,
              unit: 'km/h',
            ),
        ],
      ),
    );
  }

  String _fmtDur(int ms) {
    final tr = S.of(context);
    final sec = ms ~/ 1000;
    if (sec < 60) return tr.t('$sec 秒', '${sec}s');
    final m = sec ~/ 60;
    if (m < 60) {
      return tr.t('$m 分 ${sec % 60} 秒', '${m}m ${sec % 60}s');
    }
    return tr.t('${m ~/ 60} 时 ${m % 60} 分', '${m ~/ 60}h ${m % 60}m');
  }

  void _zoomToSector(int index) {
    // 有赛道扇区分界就按其缩放；自建/无扇区数据但确有三段计时的圈，
    // 按里程三等分缩放（与分段速览的着色口径一致）。
    var range = sectorFractionRange(_sectorData, index);
    final threeSectors = (_selected?.sectorsMs.length ?? 0) == 3;
    if (range == null && threeSectors && index >= 0 && index <= 2) {
      const b = [1 / 3, 2 / 3];
      range = switch (index) {
        0 => (start: 0.0, end: b[0]),
        1 => (start: b[0], end: b[1]),
        _ => (start: b[1], end: 1.0),
      };
    }
    if (range == null) return;
    setState(() {
      // 留一点边距，避免分段恰好贴边。
      _viewStart = (range!.start - 0.02).clamp(0.0, 1.0);
      _viewEnd = (range.end + 0.02).clamp(0.0, 1.0);
    });
  }

  @override
  void dispose() {
    mapTileSourceStore.removeListener(_onMapSourceChanged);
    _timelinePos.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final laps = widget.laps;
    final best = sessionBestLap(laps);
    // 理论最佳圈与直播页同口径（见
    // analysisTheoreticalBestLapMs）：先按最佳圈段数过滤，再加
    // 真实分段门控（最佳圈须 3 段）；无真实分段点时为 null，显示
    // 占位，不拿前后半圈拼一个假理论圈。
    final theoretical = analysisTheoreticalBestLapMs(laps);
    final counted = laps.where((l) => lapInvalidReason(l) == null).length;
    final sectorData = _sectorData;
    final selected = _selected;
    final reference = _reference;

    // 重计算只依赖分析圈 / 参照圈 / 对比行程 / 圈集合，与 scrub / 视窗
    // 无关。拖动 seek 时按 key 命中缓存，跳过全部 O(n²) 计算——滑动卡顿
    // 与大数据量 ANR 闪退的根治点。
    final heavyKey = [
      identityHashCode(widget.trip),
      identityHashCode(_refTrip),
      selected?.number,
      selected?.startMs,
      reference?.number,
      reference?.startMs,
      laps.length,
      // 赛道包异步加载完成后中心线才可用，纳入 key 触发诊断重算。
      identityHashCode(_package),
    ].join(':');
    if (heavyKey != _heavyCacheKey) {
      _heavyCacheKey = heavyKey;
      _LapSlice? sSlice;
      _LapSlice? rSlice;
      List<double> dCurve = const [];
      if (selected != null) {
        sSlice = _sliceFor(selected);
        if (reference != null && reference != selected) {
          rSlice = _sliceFor(reference);
          dCurve = [
            for (var i = 0; i < sSlice.points.length; i++)
              sSlice.elapsedMs[i].toDouble() -
                  _refElapsedAt(rSlice, sSlice.distances[i]),
          ];
        } else {
          dCurve = List<double>.filled(sSlice.points.length, 0);
        }
      }
      final showRefSpeedLine =
          selected != null &&
          reference != null &&
          !_sameLap(reference, selected) &&
          rSlice != null &&
          rSlice.points.length >= 2 &&
          sSlice != null;
      _cachedSelSlice = sSlice;
      _cachedDeltaCurve = dCurve;
      _cachedShowRefSpeedLine = showRefSpeedLine;
      _cachedRefSpeedValues = showRefSpeedLine
          ? [for (final d in sSlice.distances) _refSpeedAt(rSlice, d)]
          : null;
      _cachedCorners = sSlice == null || selected == null
          ? (sSlice == null
              ? const <CornerAnalysis>[]
              : analyzeCorners(sSlice.points))
          : _cornersFor(selected);
      _cachedSpeedDelta =
          (sSlice != null &&
              rSlice != null &&
              selected != null &&
              reference != null &&
              selected.number != reference.number)
          ? compareLapSpeeds(
              selDistances: sSlice.distances,
              selSpeedsKmh: sSlice.points.map((p) => p.speed * 3.6).toList(),
              refDistances: rSlice.distances,
              refSpeedsKmh: rSlice.points.map((p) => p.speed * 3.6).toList(),
            )
          : null;
      _cachedLossReport =
          (sSlice != null &&
              rSlice != null &&
              selected != null &&
              reference != null &&
              !_sameLap(selected, reference) &&
              dCurve.isNotEmpty)
          ? buildCornerLossReport(
              selPoints: sSlice.points,
              selDistances: sSlice.distances,
              selCorners: _cachedCorners,
              refPoints: rSlice.points,
              refDistances: rSlice.distances,
              refCorners: analyzeCorners(rSlice.points),
              deltaMs: dCurve,
            )
          : null;
      _cachedCoach = buildLapCoach(
        report: _cachedLossReport,
        selected: selected,
        reference: reference,
        laps: laps,
        obdSamples: widget.trip.obdSamples,
      );
      // 驾驶评估：拿本场每圈同弯的最好一次，拼出「你自己的理论圈」。
      // 只取有实测点的圈，最多 24 圈——普通赛道一圈 10~20 个弯，
      // 再多对结论帮助有限，也能挡住上百圈的极端数据拖慢首帧。
      if (sSlice == null || sSlice.points.length < 5) {
        _cachedDriverEval = null;
      } else {
        final pool = <Lap>[];
        for (final l in laps) {
          if (pool.length >= 24) break;
          if (_sliceFor(l).points.length >= 5) pool.add(l);
        }
        _cachedDriverEval = buildDriverEvaluation(
          analyzed: LapCorners(
            lapNumber: selected?.number ?? 0,
            points: sSlice.points,
            corners: _cachedCorners,
            durationMs: (selected?.durationMs ??
                    (sSlice.points.last.timeMs - sSlice.points.first.timeMs))
                .toDouble(),
          ),
          session: [
            for (final l in pool)
              LapCorners(
                lapNumber: l.number,
                points: _sliceFor(l).points,
                corners: _cornersFor(l),
                durationMs: l.durationMs.toDouble(),
              ),
          ],
        );
      }
      var vCount = 0;
      for (final l in laps) {
        if (_verificationFor(l).verified) vCount++;
      }
      _cachedVerifiedCount = vCount;
    }
    final selSlice = _cachedSelSlice;
    final deltaCurve = _cachedDeltaCurve;
    final showRefSpeedLine = _cachedShowRefSpeedLine;
    final refSpeedValues = _cachedRefSpeedValues;
    final corners = _cachedCorners;
    final speedDelta = _cachedSpeedDelta;
    final lossReport = _cachedLossReport;
    final coach = _cachedCoach;
    final driverEval = _cachedDriverEval;
    final verifiedCount = _cachedVerifiedCount;

    // 传感器曲线的数据切片：有分析圈用分析圈；无圈速时退回整节实测
    // 轨迹，保证「速度 / 累计得失」常驻区不空着。这条无圈速分支同样
    // 缓存，避免无圈行程拖动时反复算 haversine。
    _LapSlice? sensorSlice = selSlice;
    if (sensorSlice == null && widget.trip.points.length >= 2) {
      final sp = widget.trip.points;
      final key = 'sensor:${identityHashCode(widget.trip)}';
      sensorSlice = _sliceCache.putIfAbsent(key, () {
        final sd = speedIntegratedDistances(sp);
        return _LapSlice(
          sp,
          sd,
          [for (final p in sp) p.timeMs - sp.first.timeMs],
        );
      });
    }

    return Scaffold(
      backgroundColor: _kBg,
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        // 标题格式（用户 2026-12-12 定）：赛道名 · 第 N 节 · 日期；
        // 太长可横向拖动看全（缩略号只用于手机竖屏，不截断数据）。
        // setup 编辑仍是双击标题（v1.9.0 起 setup 卡已从页面下方移除）。
        title: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTap: _editSessionSetup,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ScrollableTitle(
                text: analysisPageTitle(
                  trackName: widget.trip.trackName,
                  sessionNo: widget.trip.sessionNo,
                  startMs: widget.trip.startMs,
                  fallbackName: s.t('赛道分析', 'Track analysis'),
                ),
              ),
              Text(
                s.t('双击标题编辑 setup', 'Double-tap title to edit setup'),
                style: const TextStyle(color: Colors.white38, fontSize: 10),
              ),
            ],
          ),
        ),
        // 分享 / 导出放标题右侧：VBO 为第一格式，GPX / CSV 一并给。
        // 没有 Store（部分测试/嵌入场景）时入口隐藏，不显示一个点了就废的按钮。
        actions: [
          if (widget.store != null) _exportButton(),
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
            // 性能：SingleChildScrollView 只有一个绘制层时，滚动会整页重绘，
            // 每帧都要重画所有 CustomPaint 与卫星瓦片，明显掉帧。这里给每个
            // 区块包一层 RepaintBoundary（各自独立图层），滚动只做图层合成，
            // 不再重复栅格化；单块内数据变化也只重绘该块。
            // v1.9.0 视图筛选已收进 3D 回放卡右上角菜单（页面上不再铺按钮）。
            if (_focus == AnalysisFocus.video) ...[
              _rb(_videoFocusCard()),
              const SizedBox(height: 8),
            ],
            // 顶部主视觉：3D 回放 + 统一时间轴（同一张卡）。只看数据时
            // 这张卡只留标题与菜单，保证任何视图下都能切回来。
            for (final w in _trackLineSection()) _rb(w),
            const SizedBox(height: 12),
            // v1.8.7：赛道结束 / 分析页直接接视频同步入口，和记录详情同一条链。
            if (widget.store != null &&
                (_focus == AnalysisFocus.all ||
                    _focus == AnalysisFocus.video)) ...[
              _rb(
                Material(
                  color: _kCard,
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    onTap: _openVideoSync,
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: _kGhostCyan.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(11),
                            ),
                            child: Icon(
                              Icons.video_call_outlined,
                              size: 20,
                              color: _kGhostCyan,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s.t('同步 / 添加视频', 'Sync / add video'),
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  s.t(
                                    '导入运动相机视频（可选相册或指定文件路径），编辑后可发布到动态',
                                    'Import a action-cam clip (gallery or a chosen file path), edit it, then share to Feed',
                                  ),
                                  style: const TextStyle(
                                    color: Colors.white38,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(
                            Icons.chevron_right,
                            color: Colors.white38,
                            size: 18,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            // 只看回放 / 只看视频时，下面整段数据卡片收起。
            if (_showDataCards) ...[
            _rb(
              Material(
                color: _kCard,
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  key: const ValueKey('openProAnalysis'),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => TrackAnalysisProPage(
                          trip: widget.trip,
                          laps: widget.laps,
                          sectorData: sectorData,
                          sameTrackTrips: widget.sameTrackTrips,
                          loadTrip: widget.loadTrip,
                          referenceLap: reference,
                        ),
                      ),
                    ),
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: _kGhostCyan.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(11),
                            ),
                            child: const Icon(
                              Icons.analytics_outlined,
                              size: 20,
                              color: _kGhostCyan,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s.t('进阶赛道分析', 'Advanced analysis'),
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  s.t(
                                    '多圈 / 理想圈 / 热力图 / 测量 / 报告',
                                    'Multi-lap / ideal lap / heat map / measure / report',
                                  ),
                                  style: const TextStyle(
                                    color: Colors.white38,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Icon(
                            Icons.chevron_right,
                            color: Colors.white38,
                            size: 18,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 12),
            if (selected != null) ...[
              _rb(
                _lapBoardCard(
                  laps: laps,
                  selected: selected,
                  reference: reference,
                  sectorData: sectorData,
                  theoretical: theoretical,
                  best: best,
                  counted: counted,
                ),
              ),
              const SizedBox(height: 12),
              // 驾驶评估：你自己的理论圈 + 逐弯技术与可省毫秒（点弯可跳回放）。
              if (driverEval != null && !driverEval.isEmpty) ...[
                _rb(_driverEvalCard(driverEval)),
                const SizedBox(height: 12),
              ],
              // 归因主卡：圈速板下方直接回答“慢在哪几个弯、慢多少、为什么”。
              _rb(_cornerLossCard(lossReport, selected, reference)),
              const SizedBox(height: 12),
              // 圈速教练：逐弯给出 3~5 条可执行建议（数据不足直说）。
              _rb(_coachCard(coach, verifiedCount)),
              const SizedBox(height: 12),
              // v1.9.0：AI 驾驶洞察卡已从分析页移除（改由独立 AI 设置页
              // 承载联网能力）；setup 卡从下方移除，改到标题双击编辑。
            ],
            // 1) 关键数据：常驻（里程/时长/极速/G 极值，不折叠）。
            for (final w in _tripOverviewSection()) _rb(w),
            const SizedBox(height: 12),
            // 2) 传感器核心：速度 + 累计得失曲线，常驻。
            _rb(
              _sensorCurvesCard(
                slice: sensorSlice,
                deltaCurve: deltaCurve,
                refSpeedValues: refSpeedValues,
                showRefSpeedLine: showRefSpeedLine,
                selected: selected,
                reference: reference,
                sectorData: sectorData,
              ),
            ),
            const SizedBox(height: 12),
            // 3) G 分析：G-G 散点 + 纵横 G 曲线 + 分布，常驻。
            _rb(
              TripGChartCard(points: selSlice?.points ?? widget.trip.points),
            ),
            const SizedBox(height: 12),
            // 摩托专属：压弯倾角（时间曲线 / 倾角-速度 / 左右分布 /
            // 每弯最大倾角），与街道详情同一套图表与门控。
            if (widget.trip.mode == TripMode.moto) ...[
              _rb(_leanConfirmCard()),
              const SizedBox(height: 12),
              _rb(
                LeanChartSection(
                  trip: widget.trip,
                  isCalibratedAndMounted: _leanMountedConfirmed &&
                      widget.trip.points.any((p) => p.calibrated),
                ),
              ),
              const SizedBox(height: 12),
            ],
            // 4) 海拔剖面：常驻（含弯段坡度）。
            _rb(_elevationProfileCard(widget.trip.points)),
            const SizedBox(height: 12),
            // 5) OBD 实测采样：有采样才出卡（无采样只在关键数据下留一行）。
            _rb(_obdSection()),
            const SizedBox(height: 12),
            if (selected == null) ...[
              Text(
                s.t(
                  '暂无圈速数据：本节无计入圈。',
                  'No lap times: this session has no counted laps.',
                ),
                style: const TextStyle(color: Colors.white54, fontSize: 13),
              ),
            ] else ...[
              // 次级模块：默认折叠，标题下只留一行摘要；点箭头展开。
              _rb(
                _sectionHeader(
                  s.t('全场表现', 'Session summary'),
                  'hide-summary',
                  _hideSummary,
                  (v) => setState(() => _hideSummary = v),
                  summary: best == null
                      ? s.t(
                          '计入 $counted / ${laps.length} 圈',
                          '$counted / ${laps.length} laps',
                        )
                      : s.t(
                          '最佳 ${LapTimer.formatLapTime(best.durationMs)} · 计入 $counted / ${laps.length}',
                          'Best ${LapTimer.formatLapTime(best.durationMs)} · $counted / ${laps.length}',
                        ),
                ),
              ),
              if (!_hideSummary) _rb(_sessionSummaryCard(laps)),
              const SizedBox(height: 12),
              _rb(
                _sectionHeader(
                  s.t('弯角分析', 'Corner analysis'),
                  'hide-corners',
                  _hideCorners,
                  (v) => setState(() => _hideCorners = v),
                  summary: s.t(
                    '${corners.length} 个弯 · 横向 G 优先传感器实测',
                    '${corners.length} corners · lateral G from IMU when calibrated',
                  ),
                ),
              ),
              if (!_hideCorners)
                _rb(
                  _cornerAnalysisCard(
                    corners,
                    pointCount: selSlice?.points.length ?? 0,
                    distanceM: selSlice?.totalDistance ?? 0,
                  ),
                ),
              const SizedBox(height: 12),
              _rb(
                _sectionHeader(
                  s.t('速度差与得失', 'Speed delta'),
                  'hide-speed-delta',
                  _hideSpeedDelta,
                  (v) => setState(() => _hideSpeedDelta = v),
                  summary: deltaCurve.isEmpty
                      ? s.t('相对参照圈', 'Versus the reference lap')
                      : s.t(
                          '累计 ${deltaCurve.last >= 0 ? '+' : ''}'
                              '${(deltaCurve.last / 1000).toStringAsFixed(3)} s',
                          'Cumulative ${deltaCurve.last >= 0 ? '+' : ''}'
                              '${(deltaCurve.last / 1000).toStringAsFixed(3)} s',
                        ),
                ),
              ),
              if (!_hideSpeedDelta)
                _rb(
                  _speedDeltaCard(speedDelta, deltaCurve, selected, reference),
                ),
            ],
            ],
          ],
        ),
      ),
    );
  }

  /// 弯角分析卡：只用分析圈实测点；无弯或点数不足时明说并给出
  /// 点数/里程诊断（便于判断是数据不足还是识别漏检），不补造弯角。
  /// 横向 G 未标定时走 GPS 估算并逐条标注，不再写“仅标定后显示”。
  /// 摩托压弯图表门控：用户确认手机固定后才展示倾角图表。
  Widget _leanConfirmCard() {
    final s = S.of(context);
    return _card(
      child: Row(
        children: [
          Checkbox(
            value: _leanMountedConfirmed,
            onChanged: (v) => setState(
              () => _leanMountedConfirmed = v ?? false,
            ),
          ),
          Expanded(
            child: Text(
              s.t(
                '本次手机已固定在车上（勾选后显示压弯倾角）',
                'The phone was fixed to the bike (check to show lean data)',
              ),
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  /// 弯道损失归因主卡（方案 A），底部带分段账本摘要（方案 B）。
  ///
  /// 只对比不同圈；同一圈时不产出结论，避免“自己比自己全是 0”。
  Widget _cornerLossCard(
    CornerLossReport? report,
    Lap? selected,
    Lap? reference,
  ) {
    final s = S.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final sameLap = selected == null ||
        reference == null ||
        _sameLap(selected, reference);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.t('弯道损失归因', 'Corner loss attribution'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 7,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  s.t('本地规则', 'Local rules'),
                  style: TextStyle(
                    color: accent,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            sameLap
                ? s.t(
                    '参照圈与分析圈相同：在圈速板右上角「参照」菜单选另一圈。',
                    'Reference and analyzed lap are the same; choose another lap from the lap board reference menu.',
                  )
                : s.t(
                    '分析圈 − ${_refLabel(reference)} · 按距离对齐，正 = 慢',
                    'Analyzed − ${_refLabel(reference)} · distance-aligned, positive = slower',
                  ),
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
          const SizedBox(height: 10),
          if (!sameLap && report != null) ...[
            _lossSummary(report),
            const SizedBox(height: 10),
            ..._lossRows(report, s),
            Divider(color: Colors.white12, height: 18),
            _segmentLedger(report, s),
            const SizedBox(height: 8),
            Text(
              s.t(
                '刹车点由 GPS 速度峰值估算（未接 OBD 刹车信号）；走线偏移为弯心横向差。归因仅作复盘参考。',
                'Brake point is estimated from the GPS speed peak (no OBD brake signal); line offset is the lateral apex difference. For review only.',
              ),
              style: const TextStyle(
                color: Colors.white38,
                fontSize: 10.5,
                height: 1.4,
              ),
            ),
          ] else if (!sameLap)
            Text(
              s.t(
                '本圈未识别到弯角，无法做弯道归因。',
                'No corners detected on this lap, so attribution is unavailable.',
              ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
        ],
      ),
    );
  }

  Widget _lossSummary(CornerLossReport report) {
    final s = S.of(context);
    final loss = report.totalLossMs;
    final color = loss > 20
        ? _kRed
        : (loss < -20 ? _kGreen : Colors.white70);
    final top = report.corners.where((c) => c.lossMs > 20).take(3).toList();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Text(
            _fmtSignedSec(loss),
            style: TextStyle(
              color: color,
              fontSize: 22,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  top.isEmpty
                      ? s.t(
                          '没有明显丢时间的弯角',
                          'No corner is losing noticeable time',
                        )
                      : s.t(
                          '主要损失：${top.map((c) => 'T${c.corner.index}').join('、')}',
                          'Main losses: ${top.map((c) => 'T${c.corner.index}').join(', ')}',
                        ),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  s.t(
                    '弯道合计 ${_fmtSignedSec(report.cornerLossMs)} · '
                        '匹配 ${report.matchedCount}/${report.corners.length} 个弯',
                    'Corners ${_fmtSignedSec(report.cornerLossMs)} · '
                        'matched ${report.matchedCount}/${report.corners.length}',
                  ),
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 10.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _lossRows(CornerLossReport report, S s) {
    if (report.corners.isEmpty) return const [];
    final rows = report.corners.take(4).toList();
    final rest = report.corners.skip(4).toList();
    final restLoss = rest.fold<double>(0, (a, c) => a + c.lossMs);
    return [
      for (final l in rows) _lossRow(l, s),
      if (rest.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            s.t(
              '其余 ${rest.length} 个弯合计 ${_fmtSignedSec(restLoss)}',
              'Other ${rest.length} corners ${_fmtSignedSec(restLoss)}',
            ),
            style: const TextStyle(color: Colors.white38, fontSize: 10.5),
          ),
        ),
    ];
  }

  Widget _lossRow(CornerLoss l, S s) {
    final c = l.corner;
    final color = l.lossMs > 20
        ? _kRed
        : (l.lossMs < -20 ? _kGreen : Colors.white70);
    final dir = c.direction == CornerDirection.right
        ? s.t('右弯', 'Right')
        : s.t('左弯', 'Left');
    final details = _lossDetailText(l, s);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 34,
                child: Text(
                  'T${c.index}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Text(
                '$dir · ${c.lengthM.toStringAsFixed(0)} m',
                style: const TextStyle(color: Colors.white54, fontSize: 11),
              ),
              const Spacer(),
              Text(
                _fmtSignedSec(l.lossMs),
                style: TextStyle(
                  color: color,
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Row(
            children: [
              _causeChip(l, s),
              if (details.isNotEmpty) ...[
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    details,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 10.5,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _causeChip(CornerLoss l, S s) {
    final accent = Theme.of(context).colorScheme.primary;
    final label = switch (l.cause) {
      CornerLossCause.brakeEarly => s.t(
        '刹车早 ${l.brakeZoneDeltaM.round()} m',
        'Brake ${l.brakeZoneDeltaM.round()}m early',
      ),
      CornerLossCause.brakeLate => s.t(
        '刹车晚 ${(-l.brakeZoneDeltaM).round()} m',
        'Brake ${(-l.brakeZoneDeltaM).round()}m late',
      ),
      CornerLossCause.entrySlow => s.t(
        '入弯慢 ${(-l.entryDiffKmh).toStringAsFixed(0)} km/h',
        'Entry ${(-l.entryDiffKmh).toStringAsFixed(0)} km/h slow',
      ),
      CornerLossCause.apexSlow => s.t(
        '弯心慢 ${(-l.minDiffKmh).toStringAsFixed(0)} km/h',
        'Apex ${(-l.minDiffKmh).toStringAsFixed(0)} km/h slow',
      ),
      CornerLossCause.exitSlow => s.t(
        '出弯慢 ${(-l.exitDiffKmh).toStringAsFixed(0)} km/h',
        'Exit ${(-l.exitDiffKmh).toStringAsFixed(0)} km/h slow',
      ),
      CornerLossCause.lineOff => s.t(
        '走线${l.lineInside ? '偏内' : '外抛'} ${l.lineOffsetM.toStringAsFixed(1)} m',
        'Line ${l.lineInside ? 'inside' : 'wide'} ${l.lineOffsetM.toStringAsFixed(1)}m',
      ),
      CornerLossCause.none => l.lossMs > 20
          ? s.t('差距分散', 'Mixed cause')
          : s.t('快于参照', 'Faster than reference'),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: accent,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  /// 归因主因之外的次要差异，最多三条，避免一行塞满。
  String _lossDetailText(CornerLoss l, S s) {
    final items = <String>[];
    if (l.cause != CornerLossCause.brakeEarly &&
        l.cause != CornerLossCause.brakeLate &&
        l.brakeZoneDeltaM.abs() >= 5) {
      items.add(
        l.brakeZoneDeltaM > 0
            ? s.t(
                '刹车早 ${l.brakeZoneDeltaM.round()} m',
                'Brake ${l.brakeZoneDeltaM.round()}m early',
              )
            : s.t(
                '刹车晚 ${(-l.brakeZoneDeltaM).round()} m',
                'Brake ${(-l.brakeZoneDeltaM).round()}m late',
              ),
      );
    }
    if (l.cause != CornerLossCause.entrySlow && l.entryDiffKmh.abs() >= 2) {
      items.add(
        l.entryDiffKmh > 0
            ? s.t(
                '入弯快 ${l.entryDiffKmh.toStringAsFixed(0)} km/h',
                'Entry ${l.entryDiffKmh.toStringAsFixed(0)} km/h faster',
              )
            : s.t(
                '入弯慢 ${(-l.entryDiffKmh).toStringAsFixed(0)} km/h',
                'Entry ${(-l.entryDiffKmh).toStringAsFixed(0)} km/h slow',
              ),
      );
    }
    if (l.cause != CornerLossCause.apexSlow && l.minDiffKmh.abs() >= 2) {
      items.add(
        l.minDiffKmh > 0
            ? s.t(
                '弯心快 ${l.minDiffKmh.toStringAsFixed(0)} km/h',
                'Apex ${l.minDiffKmh.toStringAsFixed(0)} km/h faster',
              )
            : s.t(
                '弯心慢 ${(-l.minDiffKmh).toStringAsFixed(0)} km/h',
                'Apex ${(-l.minDiffKmh).toStringAsFixed(0)} km/h slow',
              ),
      );
    }
    if (l.cause != CornerLossCause.exitSlow && l.exitDiffKmh.abs() >= 2) {
      items.add(
        l.exitDiffKmh > 0
            ? s.t(
                '出弯快 ${l.exitDiffKmh.toStringAsFixed(0)} km/h',
                'Exit ${l.exitDiffKmh.toStringAsFixed(0)} km/h faster',
              )
            : s.t(
                '出弯慢 ${(-l.exitDiffKmh).toStringAsFixed(0)} km/h',
                'Exit ${(-l.exitDiffKmh).toStringAsFixed(0)} km/h slow',
              ),
      );
    }
    if (l.cause != CornerLossCause.lineOff && l.lineOffsetM >= 1.5) {
      items.add(
        s.t(
          '走线${l.lineInside ? '偏内' : '外抛'} ${l.lineOffsetM.toStringAsFixed(1)} m',
          'Line ${l.lineInside ? 'inside' : 'wide'} ${l.lineOffsetM.toStringAsFixed(1)}m',
        ),
      );
    }
    return items.take(3).join(' · ');
  }

  Widget _segmentLedger(CornerLossReport report, S s) {
    final rows = report.segments.take(4).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              s.t('分段账本', 'Segment ledger'),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Spacer(),
            Text(
              s.t('正 = 慢 · 弯段/直道', 'positive = slower'),
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (rows.isEmpty)
          Text(
            s.t('暂无分段数据。', 'No segment data.'),
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          )
        else
          for (final seg in rows) _segmentRow(seg, s),
      ],
    );
  }

  Widget _segmentRow(SegmentLoss seg, S s) {
    final color = seg.lossMs > 20
        ? _kRed
        : (seg.lossMs < -20 ? _kGreen : Colors.white70);
    final tag = switch (seg.kind) {
      SegmentKind.corner => s.t('弯段', 'Corner'),
      SegmentKind.straight => s.t('直道', 'Straight'),
      SegmentKind.leadIn => s.t('起步', 'Lead-in'),
      SegmentKind.runOut => s.t('收尾', 'Run-out'),
    };
    final name = switch (seg.kind) {
      SegmentKind.corner => 'T${seg.fromCornerNo}',
      SegmentKind.straight => 'T${seg.fromCornerNo}→T${seg.toCornerNo}',
      SegmentKind.leadIn => s.t(
        '起点→T${seg.toCornerNo}',
        'Start→T${seg.toCornerNo}',
      ),
      SegmentKind.runOut => seg.fromCornerNo == null
          ? s.t('起点→终点', 'Start→Finish')
          : s.t(
              'T${seg.fromCornerNo}→终点',
              'T${seg.fromCornerNo}→Finish',
            ),
    };
    final speedNote = seg.worstSpeedDiffKmh.abs() >= 3
        ? s.t(
            ' · ${seg.worstSpeedDiffKmh > 0 ? '快' : '慢'} '
                '${seg.worstSpeedDiffKmh.abs().toStringAsFixed(0)} km/h',
            ' · ${seg.worstSpeedDiffKmh > 0 ? 'faster' : 'slower'} '
                '${seg.worstSpeedDiffKmh.abs().toStringAsFixed(0)} km/h',
          )
        : '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, fontSize: 11.5),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              tag,
              style: const TextStyle(color: Colors.white54, fontSize: 9.5),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${seg.lengthM.toStringAsFixed(0)} m · '
              '${s.t('最伤点', 'worst')} '
              '${(seg.worstAtM / 1000).toStringAsFixed(2)} km$speedNote',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ),
          const SizedBox(width: 4),
          Text(
            _fmtSignedSec(seg.lossMs),
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// 正负号固定三位小数；接近 0 时不显示 +0.000 / -0.000。
  String _fmtSignedSec(double ms) {
    if (!ms.isFinite || ms.abs() < 0.5) return '0.000 s';
    final sec = ms / 1000;
    return '${sec > 0 ? '+' : ''}${sec.toStringAsFixed(3)} s';
  }

  Widget _cornerAnalysisCard(
    List<CornerAnalysis> corners, {
    int pointCount = 0,
    double distanceM = 0,
  }) {
    final s = S.of(context);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.t('弯角分析', 'Corner analysis'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Text(
                corners.isEmpty
                    ? '—'
                    : s.t('${corners.length} 个弯', '${corners.length} corners'),
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            s.t(
              '按轨迹曲率与航向净变化识别，不依赖传感器标定；速度为 GPS 实测，'
                  '横向 G 优先用传感器实测，未标定时按 GPS 估算并标注。',
              'Detected from track curvature and net heading change, no calibration needed. '
                  'Speed is GPS-measured; lateral G uses the IMU when calibrated, otherwise a labelled GPS estimate.',
            ),
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
          const SizedBox(height: 8),
          if (corners.isEmpty)
            Text(
              s.t(
                '本圈未识别到弯角（分析圈 ${pointCount.toStringAsFixed(0)} 个轨迹点 · '
                    '${distanceM.toStringAsFixed(0)} m）：轨迹点太少、全为直道，或单圈距离过短。'
                    '可换一条完整圈或增大采样率后重试。',
                'No corners on this lap (${pointCount.toStringAsFixed(0)} points · '
                    '${distanceM.toStringAsFixed(0)} m): too few points, a straight route, or a very short lap. '
                    'Try a complete lap or a higher sample rate.',
              ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            )
          else ...[
            for (final c in corners.take(12)) _cornerRow(c),
            if (corners.length > 12)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  s.t(
                    '仅显示前 12 个弯，共 ${corners.length} 个。',
                    'Showing the first 12 of ${corners.length} corners.',
                  ),
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ),
          ],
          const SizedBox(height: 8),
          Text(
            s.t(
              '弯中转向角 / 油门 / 刹车 / 转速 / 水温：当前数据源未提供，OBD 接入后在此显示，本卡不做推算。',
              'Steering / throttle / brake / RPM / coolant in corners are not provided by the current data source; they will appear after OBD integration. No estimates here.',
            ),
            style: const TextStyle(
              color: Colors.white38,
              fontSize: 10.5,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _cornerRow(CornerAnalysis c) {
    final s = S.of(context);
    final dir = c.direction == CornerDirection.right
        ? s.t('右弯', 'Right')
        : s.t('左弯', 'Left');
    final lat = c.maxLateralG == null
        ? s.t('横向 G —', 'Lat G —')
        : s.t(
            '横向 G ${c.maxLateralG!.toStringAsFixed(2)}'
                '${c.lateralGEstimated ? '（GPS 估算）' : ''}',
            'Lat G ${c.maxLateralG!.toStringAsFixed(2)}'
                '${c.lateralGEstimated ? ' (GPS est.)' : ''}',
          );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '${c.index}',
                style: const TextStyle(
                  color: Colors.white54,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                dir,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                '${c.entryKmh.toStringAsFixed(0)} → '
                '${c.apexKmh.toStringAsFixed(0)} → '
                '${c.exitKmh.toStringAsFixed(0)} km/h',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            s.t(
              '最短 ${c.minKmh.toStringAsFixed(0)} km/h · '
                  '弯长 ${c.lengthM.toStringAsFixed(0)} m · '
                  '走线跨度 ${c.lineSpanM.toStringAsFixed(1)} m · '
                  '$lat · ${(c.durationMs / 1000).toStringAsFixed(1)} s',
              'Min ${c.minKmh.toStringAsFixed(0)} km/h · '
                  'length ${c.lengthM.toStringAsFixed(0)} m · '
                  'line span ${c.lineSpanM.toStringAsFixed(1)} m · '
                  '$lat · ${(c.durationMs / 1000).toStringAsFixed(1)} s',
            ),
            style: const TextStyle(
              color: Colors.white54,
              fontSize: 10.5,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  /// 速度差分析卡：分析圈相对参照圈，按距离对齐后的速度差，
  /// 作为评估项展示。只统计两圈都有数据的区间。
  Widget _speedDeltaCard(
    LapSpeedDeltaSummary? summary,
    List<double> deltaCurve,
    Lap? selected,
    Lap? reference,
  ) {
    final timeDeltaMs = deltaCurve.isEmpty
        ? null
        : deltaCurve.last; // 分析圈 − 参照圈
    final s = S.of(context);
    final hasBoth = selected != null && reference != null;
    final sameLap = _sameLap(selected, reference);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t('速度差分析', 'Speed delta'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            (selected != null && reference != null)
                ? s.t(
                    '第 ${selected.number} 圈 − ${_refLabel(reference)}（按距离对齐，正值 = 分析圈更快）',
                    'Lap ${selected.number} − ${_refLabel(reference)} (distance-aligned; positive = analyzed lap faster)',
                  )
                : s.t(
                    '需要同时选中分析圈与参照圈才能比较。',
                    'Select both an analyzed and a reference lap to compare.',
                  ),
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
          const SizedBox(height: 10),
          if (!hasBoth)
            Text(
              s.t(
                '数据不足：没有可用的分析圈或参照圈。',
                'Not enough data: no analyzed or reference lap.',
              ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            )
          else if (sameLap)
            Text(
              s.t(
                '分析圈与参照圈相同：在上方选择另一圈作为参照后显示速度差。',
                'Analyzed and reference laps are the same. Pick another reference lap above.',
              ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            )
          else if (summary == null)
            Text(
              s.t(
                '数据不足：两圈可对齐的距离区间太短，无法比较。',
                'Not enough data: the laps overlap over too short a distance.',
              ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            )
          else ...[
            Wrap(
              spacing: 20,
              runSpacing: 10,
              children: [
                _stat(
                  s.t('平均速度差', 'Avg delta'),
                  '${summary.avgDeltaKmh >= 0 ? '+' : ''}'
                  '${summary.avgDeltaKmh.toStringAsFixed(1)} km/h',
                ),
                _stat(
                  s.t('中位速度差', 'Median delta'),
                  '${summary.medianDeltaKmh >= 0 ? '+' : ''}'
                  '${summary.medianDeltaKmh.toStringAsFixed(1)} km/h',
                ),
                _stat(
                  s.t('最大领先', 'Max gain'),
                  '+${summary.maxGainKmh.toStringAsFixed(0)} km/h'
                  ' @ ${formatPercent(summary.maxGainFraction)}',
                ),
                _stat(
                  s.t('最大落后', 'Max loss'),
                  '-${summary.maxLossKmh.toStringAsFixed(0)} km/h'
                  ' @ ${formatPercent(summary.maxLossFraction)}',
                ),
                if (timeDeltaMs != null)
                  _stat(
                    s.t('时间差', 'Time delta'),
                    formatDeltaSeconds(timeDeltaMs / 1000),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              s.t(
                '评估：${_verdictText(s, summary.avgDeltaKmh)}'
                    '${timeDeltaMs == null
                        ? ''
                        : timeDeltaMs <= 0
                        ? '，本圈用时更短'
                        : '，本圈用时更长'}。',
                'Assessment: ${_verdictText(s, summary.avgDeltaKmh)}'
                    '${timeDeltaMs == null
                        ? ''
                        : timeDeltaMs <= 0
                        ? ', this lap is faster'
                        : ', this lap is slower'}.',
              ),
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 12,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              s.t(
                '有效对比点 ${summary.pointCount} 个；超出参照圈距离范围的点不参与比较。',
                '${summary.pointCount} comparison points; points outside the reference distance are ignored.',
              ),
              style: const TextStyle(color: Colors.white38, fontSize: 10.5),
            ),
          ],
        ],
      ),
    );
  }

  /// 用本行程实测海拔点打开 3D 起伏视图。
  /// 每个轨迹点既是中心线点、也是它自己的设备回流海拔源，
  /// 无需 DEM；平滑后按归一化高度画斜投影。
  Future<void> _open3DView(List<TrackPoint> valid) async {
    if (valid.length < 3) return;
    final centerline = [
      for (final p in valid) GeoPoint(p.lat, p.lon),
    ];
    final refs = [
      for (final p in valid)
        ElevationRef(lat: p.lat, lon: p.lon, alt: p.alt),
    ];
    final elevation = buildTrackElevation(
      centerline: [
        for (final p in valid) (lat: p.lat, lon: p.lon),
      ],
      deviceRefs: refs,
      maxMatchM: 60,
    );
    if (!mounted) return;
    await showTrack3DView(
      context: context,
      centerline: centerline,
      elevation: elevation,
    );
  }

  Widget _elevationProfileCard(List<TrackPoint> pts) {
    final valid = pts.where((p) => p.altValid).toList();
    final profile = ElevationProfile.build([
      for (final p in valid) (lat: p.lat, lon: p.lon, alt: p.alt),
    ]);
    final s = S.of(context);
    final gradeColor = (double v) =>
        v >= 0 ? const Color(0xFF22C55E) : const Color(0xFFFF7043);
    // 弯段坡度与剖面同一口径：只用入弯/出弯的有效海拔。
    final corners = analyzeCorners(pts);
    final grades = buildCornerGrades(pts, corners);
    final gradeByCorner = {for (final g in grades) g.cornerIndex: g};
    final allDists = List<double>.filled(pts.length, 0);
    for (var i = 1; i < pts.length; i++) {
      allDists[i] =
          allDists[i - 1] +
          haversineM(pts[i - 1].lat, pts[i - 1].lon, pts[i].lat, pts[i].lon);
    }
    final bands = <_CornerBand>[
      for (final c in corners)
        if (c.entryIndex >= 0 && c.exitIndex < pts.length)
          _CornerBand(
            startM: allDists[c.entryIndex],
            endM: allDists[c.exitIndex],
            label: gradeByCorner.containsKey(c.index)
                ? '${s.t('弯', 'C')}${c.index} '
                      '${_signedPct(gradeByCorner[c.index]!.gradePct)}'
                : '${s.t('弯', 'C')}${c.index}',
          ),
    ];
    final speedsKmh = [for (final p in valid) p.speed * 3.6];
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.t('赛道高差剖面', 'Elevation profile'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (valid.length >= 3)
                TextButton.icon(
                  onPressed: () => _open3DView(valid),
                  icon: const Icon(Icons.view_in_ar, size: 16),
                  label: Text(s.t('3D 起伏', '3D terrain')),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFFFF7043),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            s.t(
              '按累计距离平滑后的气压/GPS 高度，橙色为实测速度；坡度取 5 米以上间隔计算',
              'Smoothed altitude vs. distance; orange is measured speed; grade uses intervals over 5 m',
            ),
            style: const TextStyle(color: Colors.white38, fontSize: 11),
          ),
          const SizedBox(height: 12),
          if (profile.samples.length < 2)
            Text(
              s.t('暂无有效海拔，无法生成高差剖面', 'No valid altitude data'),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            )
          else ...[
            SizedBox(
              height: 132,
              child: CustomPaint(
                painter: _ElevationPainter(
                  profile,
                  speedsKmh: speedsKmh,
                  cornerBands: bands,
                  pathTotalM: allDists.isEmpty ? 0 : allDists.last,
                ),
                size: Size.infinite,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                _LegendDot(const Color(0xFF22C55E), s.t('海拔', 'Altitude')),
                const SizedBox(width: 12),
                _LegendDot(
                  const Color(0xFFFFB020),
                  s.t('实测速度', 'Measured speed'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 16,
              runSpacing: 8,
              children: [
                _stat(
                  s.t('高差', 'Relief'),
                  '${profile.rangeM.toStringAsFixed(0)} m',
                ),
                _stat(
                  s.t('累计爬升', 'Climb'),
                  '${profile.totalClimbM.toStringAsFixed(0)} m',
                ),
                _stat(
                  s.t('累计下降', 'Descent'),
                  '${profile.totalDescentM.toStringAsFixed(0)} m',
                ),
                _stat(
                  s.t('最大上坡', 'Max uphill'),
                  '${profile.maxGradePct.toStringAsFixed(1)}%',
                  color: gradeColor(profile.maxGradePct),
                ),
                _stat(
                  s.t('最大下坡', 'Max downhill'),
                  '${profile.minGradePct.toStringAsFixed(1)}%',
                  color: gradeColor(profile.minGradePct),
                ),
                _stat(
                  s.t('平均坡度', 'Avg grade'),
                  '${profile.avgGradePct.toStringAsFixed(1)}%',
                ),
              ],
            ),
            if (grades.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                s.t('弯段坡度', 'Corner grades'),
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  for (final g in grades.take(8))
                    Text(
                      '${s.t('弯', 'C')}${g.cornerIndex} '
                      '${_signedPct(g.gradePct)}'
                      ' · ${g.distanceM.toStringAsFixed(0)} m',
                      style: TextStyle(
                        color: gradeColor(g.gradePct),
                        fontSize: 11.5,
                      ),
                    ),
                  if (grades.length > 8)
                    Text(
                      s.t(
                        '其余 ${grades.length - 8} 个弯略',
                        '${grades.length - 8} more corners omitted',
                      ),
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 11.5,
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _shareTerrain(profile, grades),
                icon: const Icon(Icons.ios_share, size: 16),
                label: Text(s.t('分享地形摘要', 'Share terrain summary')),
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _signedPct(double value) =>
      '${value >= 0 ? '+' : ''}${value.toStringAsFixed(1)}%';

  /// 复制地形摘要到剪贴板，走系统粘贴分享；不上传、不带坐标。
  Future<void> _shareTerrain(
    ElevationProfile profile,
    List<CornerGrade> grades,
  ) async {
    final s = S.of(context);
    final title = widget.trip.trackName.isNotEmpty
        ? widget.trip.trackName
        : s.t('本次行程', 'This session');
    final text = terrainShareText(
      title: title,
      profile: profile,
      corners: grades,
    );
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    showAppNotice(
      context,
      s.t('地形摘要已复制，可粘贴分享', 'Terrain summary copied'),
      AppNoticeKind.success,
    );
  }

  /// 独立绘制层：滚动时复用已栅格化的区块，避免整页每帧重绘。
  Widget _rb(Widget child) => RepaintBoundary(child: child);

  /// 数据类卡片是否显示：只看回放 / 只看视频时把下面整段数据收起。
  bool get _showDataCards =>
      _focus == AnalysisFocus.all || _focus == AnalysisFocus.data;

  /// 只看视频：列出本行程已关联视频，可点开回放、也可**替换**（上传错了时用）；
  /// 无视频时给出导入入口。
  Widget _videoFocusCard() {
    final s = S.of(context);
    final paths = _videoPaths;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t('同步视频', 'Synced videos'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          if (paths.isEmpty)
            Text(
              s.t('本节还没有关联视频，点上方「同步 / 添加视频」或这里添加。',
                  'No video linked yet. Import via “Sync / add video” above, or add one here.'),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            )
          else
            for (var i = 0; i < paths.length; i++)
              ListTile(
                key: ValueKey('focus-video-$i'),
                dense: true,
                leading: const Icon(Icons.movie_outlined, color: _kGhostCyan),
                title: Text(
                  paths[i].split('/').last,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  s.t('第 ${i + 1} 段', 'Segment ${i + 1}'),
                  style: const TextStyle(color: Colors.white38, fontSize: 10),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      key: ValueKey('focus-video-replace-$i'),
                      tooltip: s.t('替换这段视频', 'Replace this clip'),
                      icon: const Icon(Icons.swap_horiz,
                          color: Colors.white54, size: 18),
                      onPressed: () async {
                        final store = widget.store;
                        if (store == null) return;
                        final updated = await replaceSyncedVideo(
                          context,
                          store: store,
                          trip: widget.trip,
                          index: i,
                        );
                        if (!mounted || updated == null) return;
                        setState(() => _videoPathsOverride = updated.videoPaths);
                        showAppNotice(
                          context,
                          s.t('第 ${i + 1} 段视频已替换。',
                              'Segment ${i + 1} replaced.'),
                          AppNoticeKind.success,
                        );
                      },
                    ),
                    const Icon(Icons.play_arrow, color: _kGhostCyan, size: 18),
                  ],
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => VideoReviewPage(
                      trip: widget.trip,
                      initialSegment: i,
                    ),
                  ),
                ),
              ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('focus-video-add'),
              onPressed: _openVideoSync,
              icon: const Icon(Icons.add, size: 16),
              label: Text(s.t('再添加一段视频', 'Add another clip')),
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
        border: Border.all(color: _kBorder),
      ),
      child: child,
    );
  }

  Widget _stat(String label, String value, {Color? color}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: Colors.white54, fontSize: 11),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            color: color ?? Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  /// 速度差结论来自数据层（中文），英文界面在此转写，不改数据源。
  String _verdictText(S s, double avgDeltaKmh) {
    final verdict = speedDeltaVerdict(avgDeltaKmh);
    if (s.zh) return verdict;
    return switch (verdict) {
      '整体明显更快' => 'Clearly faster overall',
      '整体略快' => 'Slightly faster overall',
      '整体明显更慢' => 'Clearly slower overall',
      '整体略慢' => 'Slightly slower overall',
      _ => 'About the same overall',
    };
  }

  /// 完赛汇总：圈速折线图（越高越慢，个人最佳红点）+ 逐圈时间数据 +
  /// 圈数 / 中位圈 / 平均圈 / 圈速标准差 σ。只用计入圈：无效圈不参与
  /// 一致性统计，避免维修区、出界把 σ 拉大。
  Widget _sessionSummaryCard(List<Lap> laps) {
    final s = S.of(context);
    final counted = laps.where((l) => lapInvalidReason(l) == null).toList();
    if (counted.isEmpty) return const SizedBox.shrink();
    final durations = counted.map((l) => l.durationMs).toList();
    final fastest = durations.reduce(math.min);
    final mean = durations.reduce((a, b) => a + b) / durations.length;
    final sigma = math.sqrt(
      durations.map((d) => (d - mean) * (d - mean)).reduce((a, b) => a + b) /
          durations.length,
    );
    final spreadPct = mean > 0 ? sigma / mean * 100 : 0.0;
    final sorted = [...durations]..sort();
    final mid = sorted.length ~/ 2;
    final median = sorted.length.isOdd
        ? sorted[mid].toDouble()
        : (sorted[mid - 1] + sorted[mid]) / 2;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t('本会话', 'This session'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          _LapTrendChart(laps: counted, fastestMs: fastest),
          const SizedBox(height: 10),
          Wrap(
            spacing: 20,
            runSpacing: 8,
            children: [
              _stat(s.t('计入圈数', 'Counted laps'), '${counted.length}'),
              _stat(
                s.t('中位圈', 'Median lap'),
                LapTimer.formatLapTime(median.round()),
              ),
              _stat(
                s.t('平均圈', 'Mean lap'),
                LapTimer.formatLapTime(mean.round()),
              ),
              _stat(
                s.t('标准差 σ', 'Std dev σ'),
                LapTimer.formatLapTime(sigma.round()),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            spreadPct <= 1.0
                ? s.t(
                    '一致性 ${spreadPct.toStringAsFixed(1)}% · 圈速很稳',
                    'Consistency ${spreadPct.toStringAsFixed(1)}% · very steady',
                  )
                : s.t(
                    '一致性 ${spreadPct.toStringAsFixed(1)}%（σ 越小越稳）',
                    'Consistency ${spreadPct.toStringAsFixed(1)}% (lower σ is steadier)',
                  ),
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
          const SizedBox(height: 8),
          // 折线图下方给出逐圈数据，读数不用看图估。
          for (final l in counted.take(20))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      s.t('圈 ${l.number}', 'Lap ${l.number}'),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  Text(
                    LapTimer.formatLapTime(l.durationMs),
                    style: TextStyle(
                      color: l.durationMs == fastest ? _kGreen : Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 84,
                    child: Text(
                      l.durationMs == fastest
                          ? s.t('最佳', 'Best')
                          : LapTimer.formatDelta(l.durationMs - fastest),
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (counted.length > 20)
            Text(
              s.t(
                '仅列前 20 圈，共 ${counted.length} 圈。',
                'Showing the first 20 of ${counted.length} laps.',
              ),
              style: const TextStyle(color: Colors.white38, fontSize: 11),
            ),
        ],
      ),
    );
  }

  Widget _chartTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Text(
        title,
        style: const TextStyle(color: Colors.white70, fontSize: 12),
      ),
    );
  }
}

/// 圈速折线图：X 为圈序，Y 为圈速（越高越慢）；最佳圈红点 + 红色虚线，
/// 其余白点连线。下方逐圈数据由调用方列出，本图只负责趋势。
class _LapTrendChart extends StatelessWidget {
  final List<Lap> laps;
  final int fastestMs;

  const _LapTrendChart({required this.laps, required this.fastestMs});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final durations = laps.map((l) => l.durationMs).toList();
    var minMs = durations.reduce(math.min).toDouble();
    var maxMs = durations.reduce(math.max).toDouble();
    if (maxMs <= minMs) maxMs = minMs + 1000;
    final pad = (maxMs - minMs) * 0.15;
    final lo = minMs - pad;
    final hi = maxMs + pad;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              s.t(
                '慢 ${LapTimer.formatLapTime(maxMs.round())}',
                'Slow ${LapTimer.formatLapTime(maxMs.round())}',
              ),
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
            Text(
              s.t(
                '快 ${LapTimer.formatLapTime(minMs.round())}',
                'Fast ${LapTimer.formatLapTime(minMs.round())}',
              ),
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ],
        ),
        Container(
          height: 118,
          decoration: BoxDecoration(
            color: const Color(0xFF0A0A0A),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _kBorder),
          ),
          child: CustomPaint(
            painter: _LapTrendPainter(
              laps: laps,
              fastestMs: fastestMs,
              minMs: lo,
              maxMs: hi,
            ),
          ),
        ),
      ],
    );
  }
}

class _LapTrendPainter extends CustomPainter {
  final List<Lap> laps;
  final int fastestMs;
  final double minMs;
  final double maxMs;

  _LapTrendPainter({
    required this.laps,
    required this.fastestMs,
    required this.minMs,
    required this.maxMs,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (laps.isEmpty) return;
    const padL = 16.0;
    const padR = 16.0;
    const padT = 12.0;
    const padB = 18.0;
    final w = size.width - padL - padR;
    final h = size.height - padT - padB;
    double yOf(double ms) {
      final frac = maxMs <= minMs ? 0.0 : (ms - minMs) / (maxMs - minMs);
      return padT + (1 - frac.clamp(0.0, 1.0)) * h;
    }

    double xOf(int i) =>
        laps.length == 1 ? padL + w / 2 : padL + w * i / (laps.length - 1);

    // 网格 + 最佳圈基准虚线。
    final grid = Paint()
      ..color = Colors.white12
      ..strokeWidth = 1;
    for (var i = 0; i <= 2; i++) {
      final y = padT + h * i / 2;
      canvas.drawLine(Offset(padL, y), Offset(padL + w, y), grid);
    }
    final bestY = yOf(fastestMs.toDouble());
    final dash = Paint()
      ..color = _kRed.withValues(alpha: 0.65)
      ..strokeWidth = 1;
    for (var x = padL; x < padL + w; x += 8) {
      canvas.drawLine(Offset(x, bestY), Offset(x + 4, bestY), dash);
    }

    // 折线。
    if (laps.length >= 2) {
      final path = Path()..moveTo(xOf(0), yOf(laps[0].durationMs.toDouble()));
      for (var i = 1; i < laps.length; i++) {
        path.lineTo(xOf(i), yOf(laps[i].durationMs.toDouble()));
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.white70
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // 点 + 圈号。
    for (var i = 0; i < laps.length; i++) {
      final c = Offset(xOf(i), yOf(laps[i].durationMs.toDouble()));
      final isBest = laps[i].durationMs == fastestMs;
      canvas.drawCircle(
        c,
        isBest ? 4.5 : 3,
        Paint()..color = isBest ? _kRed : Colors.white,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: '${laps[i].number}',
          style: const TextStyle(color: Colors.white54, fontSize: 9),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(c.dx - tp.width / 2, size.height - 13));
    }
  }

  @override
  bool shouldRepaint(_LapTrendPainter old) =>
      old.laps != laps || old.fastestMs != fastestMs;
}

/// 一条曲线序列。
class _Series {
  final List<double> values;
  final Color color;

  /// 虚线（参照圈速度线用，与分析圈实线区分）。
  final bool dashed;
  const _Series({
    required this.values,
    required this.color,
    this.dashed = false,
  });
}

/// 距离轴曲线：X 为圈距离分数（受 viewStart/viewEnd 窗口缩放），
/// scrub 处画竖线；分段分界处画虚线；delta 曲线单位为 ms，显示时
/// 换算为秒（[isDeltaSeconds] 为 true 时 y 值除以 1000 取整显示）。
class _SeriesChart extends StatelessWidget {
  final List<double> xs;
  final List<_Series> series;
  final double viewStart;
  final double viewEnd;
  final double scrub;
  final List<double> sectorBoundaries;
  final String unit;
  final bool isDeltaSeconds;
  final bool showZeroLine;

  const _SeriesChart({
    required this.xs,
    required this.series,
    required this.viewStart,
    required this.viewEnd,
    required this.scrub,
    this.sectorBoundaries = const [],
    this.unit = '',
    this.isDeltaSeconds = false,
    this.showZeroLine = false,
  });

  @override
  Widget build(BuildContext context) {
    var minY = double.infinity;
    var maxY = double.negativeInfinity;
    for (final s in series) {
      for (final v in s.values) {
        if (v < minY) minY = v;
        if (v > maxY) maxY = v;
      }
    }
    if (minY == double.infinity) {
      minY = 0;
      maxY = 1;
    }
    if (minY == maxY) maxY = minY + 1;
    final pad = (maxY - minY) * 0.1;
    minY -= pad;
    maxY += pad;
    String fmt(double v) =>
        isDeltaSeconds ? (v / 1000).toStringAsFixed(2) : v.toStringAsFixed(0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '${fmt(maxY)} $unit',
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
            Text(
              '${fmt(minY)} $unit',
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ],
        ),
        Container(
          height: 110,
          decoration: BoxDecoration(
            color: const Color(0xFF0A0A0A),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _kBorder),
          ),
          child: CustomPaint(
            painter: _SeriesPainter(
              xs: xs,
              series: series,
              viewStart: viewStart,
              viewEnd: viewEnd,
              scrub: scrub,
              sectorBoundaries: sectorBoundaries,
              minY: minY,
              maxY: maxY,
              showZeroLine: showZeroLine,
            ),
          ),
        ),
      ],
    );
  }
}

class _SeriesPainter extends CustomPainter {
  final List<double> xs;
  final List<_Series> series;
  final double viewStart;
  final double viewEnd;
  final double scrub;
  final List<double> sectorBoundaries;
  final double minY;
  final double maxY;
  final bool showZeroLine;

  _SeriesPainter({
    required this.xs,
    required this.series,
    required this.viewStart,
    required this.viewEnd,
    required this.scrub,
    required this.sectorBoundaries,
    required this.minY,
    required this.maxY,
    required this.showZeroLine,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const pad = 8.0;
    final w = size.width - pad * 2;
    final h = size.height - pad * 2;
    double xToDx(double x) {
      final t = ((x - viewStart) / (viewEnd - viewStart)).clamp(0.0, 1.0);
      return pad + t * w;
    }

    double yToDy(double y) {
      final t = ((y - minY) / (maxY - minY)).clamp(0.0, 1.0);
      return pad + (1 - t) * h;
    }

    // 分段分界虚线。
    final dashPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.25)
      ..strokeWidth = 1;
    for (final b in sectorBoundaries) {
      if (b < viewStart || b > viewEnd) continue;
      final dx = xToDx(b);
      for (var y = pad; y < pad + h; y += 8) {
        canvas.drawLine(Offset(dx, y), Offset(dx, y + 4), dashPaint);
      }
    }
    // 零线（得失 / G 曲线）。
    if (showZeroLine && minY <= 0 && maxY >= 0) {
      canvas.drawLine(
        Offset(pad, yToDy(0)),
        Offset(pad + w, yToDy(0)),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.35)
          ..strokeWidth = 1,
      );
    }
    for (final s in series) {
      if (s.values.length < 2 || xs.length != s.values.length) continue;
      final pts = <Offset>[];
      for (var i = 0; i < xs.length; i++) {
        if (xs[i] < viewStart || xs[i] > viewEnd) continue;
        pts.add(Offset(xToDx(xs[i]), yToDy(s.values[i])));
      }
      if (pts.length < 2) continue;
      final paint = Paint()
        ..color = s.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round;
      if (s.dashed) {
        // 虚线（6px 线 / 4px 空，跨段连续不断档）。
        var drawOn = true;
        var remaining = 6.0;
        for (var i = 1; i < pts.length; i++) {
          final a = pts[i - 1];
          final b = pts[i];
          final segLen = (b - a).distance;
          if (segLen <= 0) continue;
          final dir = (b - a) / segLen;
          var travelled = 0.0;
          while (travelled < segLen) {
            final step = math.min(remaining, segLen - travelled);
            final p0 = a + dir * travelled;
            final p1 = a + dir * (travelled + step);
            if (drawOn) canvas.drawLine(p0, p1, paint);
            travelled += step;
            remaining -= step;
            if (remaining <= 0) {
              drawOn = !drawOn;
              remaining = drawOn ? 6.0 : 4.0;
            }
          }
        }
      } else {
        final path = Path()..moveTo(pts.first.dx, pts.first.dy);
        for (var i = 1; i < pts.length; i++) {
          path.lineTo(pts[i].dx, pts[i].dy);
        }
        canvas.drawPath(path, paint);
      }
    }
    // scrub 竖线。
    if (scrub >= viewStart && scrub <= viewEnd) {
      final dx = xToDx(scrub);
      canvas.drawLine(
        Offset(dx, pad),
        Offset(dx, pad + h),
        Paint()
          ..color = Colors.white
          ..strokeWidth = 1.5,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SeriesPainter old) => true;
}

/// 走线图标注点（弯角号 / 分段起点）：地理坐标由调用方按分析圈算好，
/// 卫星底图与示意走线共用同一批点，避免两种画法各算一遍、位置对不上。
class AnalysisTrackMark {
  final double lat;
  final double lon;
  final String label;

  /// true = 弯角号（橙底白字圆点）；false = 分段起点（黄色菱形）。
  final bool corner;

  const AnalysisTrackMark(this.lat, this.lon, this.label, {required this.corner});
}

/// 赛道包标记：弯号取包里的 corners.number，分段起点取 sectorPoints
/// （编辑器里是 S1 / S2）。包里没有就留空，不用轨迹识别结果冒充。
List<AnalysisTrackMark> analysisMarksForPackage(TrackPackage? pkg) {
  if (pkg == null) return const [];
  final out = <AnalysisTrackMark>[];
  for (final c in pkg.corners) {
    if (c.number <= 0) continue;
    out.add(AnalysisTrackMark(c.point.lat, c.point.lon, '${c.number}', corner: true));
  }
  for (var i = 0; i < pkg.sectorPoints.length && i < 2; i++) {
    final p = pkg.sectorPoints[i];
    out.add(AnalysisTrackMark(p.lat, p.lon, 'S${i + 1}', corner: false));
  }
  return out;
}

/// 无赛道包分段点时的兜底：按圈距离分数在实测走线上取最近点，
/// 标签与编辑器一致用 S1/S2（表示第 1 / 第 2 个分界点）。
/// 无分界点时返回空表，不硬标分段。
List<AnalysisTrackMark> _sectorMarksFor(_LapSlice slice, TrackSectorData? data) {
  if (data == null || !data.hasBoundaries || slice.totalDistance <= 0) {
    return const [];
  }
  final out = <AnalysisTrackMark>[];
  for (var i = 0; i < data.boundaries.length; i++) {
    final target = data.boundaries[i] * slice.totalDistance;
    var idx = 0;
    var best = double.infinity;
    for (var k = 0; k < slice.distances.length; k++) {
      final d = (slice.distances[k] - target).abs();
      if (d < best) {
        best = d;
        idx = k;
      }
    }
    final p = slice.points[idx];
    out.add(AnalysisTrackMark(p.lat, p.lon, 'S${i + 1}', corner: false));
  }
  return out;
}

/// 弯角号徽标：黑边 + 橙底 + 深色数字（区别于起终点 S/F）。
void _paintCornerBadge(Canvas canvas, Offset center, String text) {
  canvas.drawCircle(
    center,
    8,
    Paint()..color = Colors.black.withValues(alpha: 0.55),
  );
  canvas.drawCircle(center, 6.5, Paint()..color = const Color(0xFFF59E0B));
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: const TextStyle(
        color: Colors.black,
        fontSize: 8,
        fontWeight: FontWeight.bold,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
}

/// 分段起点：黄色菱形 + 右侧标签（与赛道库示意图同色）。
void _paintSectorMark(Canvas canvas, Offset center, String text) {
  final diamond = Path()
    ..moveTo(center.dx, center.dy - 6)
    ..lineTo(center.dx + 6, center.dy)
    ..lineTo(center.dx, center.dy + 6)
    ..lineTo(center.dx - 6, center.dy)
    ..close();
  canvas.drawPath(diamond, Paint()..color = const Color(0xFFEAB308));
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 9,
        fontWeight: FontWeight.bold,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final pos = Offset(center.dx + 8, center.dy - tp.height / 2);
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(pos.dx - 2, pos.dy - 1, tp.width + 4, tp.height + 2),
      const Radius.circular(3),
    ),
    Paint()..color = Colors.black.withValues(alpha: 0.55),
  );
  tp.paint(canvas, pos);
}

/// 起终点徽标：深色描边 + 实色圆 + 白字（S = 起点，F = 终点）。
void _paintTrackEndpointBadge(
  Canvas canvas,
  Offset center,
  Color color,
  String text,
) {
  canvas.drawCircle(
    center,
    8.5,
    Paint()..color = Colors.black.withValues(alpha: 0.6),
  );
  canvas.drawCircle(center, 6.5, Paint()..color = color);
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 8,
        fontWeight: FontWeight.bold,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
}

/// 走线图：归一化实测轨迹，按速度（白→红）或 delta（绿/红/灰）着色，
/// scrub 点画白芯红边圆点。
/// [referenceSlice] 非 null 时把参照圈轨迹以青色单色线叠在
/// 其上（3px，与主线区分；全程走线卡的卫星回落 / 示意模式共用）。
class _TrackLineDiagram extends StatefulWidget {
  final _LapSlice slice;
  final List<double> deltaCurve;
  final TrackLineColorMode mode;
  final int scrubIndex;
  final _LapSlice? referenceSlice;

  /// 赛道库轮廓（TrackInfo.outline，归一化 0..1）；非空时以灰色细线
  /// 叠在实测走线下方，让结算页与赛道库看到同一形状。
  final List<OutlinePoint>? catalogOutline;

  /// 弯角号 / 分段起点标注；空列表时不画。
  final List<AnalysisTrackMark> marks;

  /// 是否开启缩放 / 拖动交互（分析页主示意开启；每圈小卡片关闭）。
  final bool interactive;

  /// 画布高度（置顶主图放大到 340；小卡片保持 220）。
  final double height;

  _TrackLineDiagram({
    required this.slice,
    required this.deltaCurve,
    required this.mode,
    required this.scrubIndex,
    this.referenceSlice,
    this.catalogOutline,
    this.marks = const [],
    this.interactive = false,
    this.height = 220,
  });

  @override
  State<_TrackLineDiagram> createState() => _TrackLineDiagramState();
}

class _TrackLineDiagramState extends State<_TrackLineDiagram> {
  /// 手势状态机（缩放 / 平移基准与钳制），逻辑抽到 track_analysis_geo
  /// 以便单测；这里只负责把手势事件喂进去并触发重绘。
  final AnalysisViewTransform _view = AnalysisViewTransform();
  Size _viewport = const Size(320, 220);

  bool get _useGcj => mapTileSourceStore.source.usesGcj;

  @override
  void initState() {
    super.initState();
    // 地图源切换（高德 ↔ 谷歌）时坐标口径随之变化，重绘走线。
    mapTileSourceStore.addListener(_onStoreChanged);
    mapTileSourceStore.load();
  }

  @override
  void dispose() {
    mapTileSourceStore.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  void _resetView() {
    setState(_view.reset);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _viewport = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 320,
          widget.height,
        );
        final painter = _TrackLinePainter(
          slice: widget.slice,
          deltaCurve: widget.deltaCurve,
          mode: widget.mode,
          scrubIndex: widget.scrubIndex,
          referenceSlice: widget.referenceSlice,
          catalogOutline: widget.catalogOutline,
          marks: widget.marks,
          useGcj: _useGcj,
          scale: _view.scale,
          translate: _view.translate,
          showLegend: widget.interactive,
        );
        final box = Container(
          height: widget.height,
          decoration: BoxDecoration(
            color: const Color(0xFF0A0A0A),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _kBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: CustomPaint(painter: painter, size: Size.infinite),
        );
        if (!widget.interactive) return box;
        return Stack(
          children: [
            // 缩放 / 拖动统一走 scale 手势：单指拖动 = 焦点位移，
            // 双指捏合 = 累计倍率；不同时开 onPan，避免手势竞争。
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onScaleStart: (details) => _view.start(details.localFocalPoint),
              onScaleUpdate: (details) => setState(
                () => _view.update(
                  details.scale,
                  details.localFocalPoint,
                  viewport: _viewport,
                ),
              ),
              onScaleEnd: (_) => _view.end(),
              onDoubleTap: _resetView,
              child: box,
            ),
            // 左上：缩放倍率 + 点按复位。
            Positioned(
              left: 8,
              top: 6,
              child: GestureDetector(
                onTap: _resetView,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text('${_view.scale.toStringAsFixed(1)}× · 双击复位',
                    style: const TextStyle(color: Colors.white70, fontSize: 10),
                  ),
                ),
              ),
            ),
            // 左下：手势 / 颜色图例说明（不遮挡右下速度色标）。
            Positioned(
              left: 8,
              bottom: 8,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: const Text(
                    // 只留手势说明：颜色含义由右下速度色标（白→红 + 刻度）
                    // 表达，避免窄屏下提示文字压到色标。
                    '双指缩放 · 单指拖动 · 双击复位',
                    style: TextStyle(color: Colors.white60, fontSize: 9),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _TrackLinePainter extends CustomPainter {
  final _LapSlice slice;
  final List<double> deltaCurve;
  final TrackLineColorMode mode;
  final int scrubIndex;
  final _LapSlice? referenceSlice;
  final List<OutlinePoint>? catalogOutline;
  final List<AnalysisTrackMark> marks;
  final bool useGcj;
  final double scale;
  final Offset translate;
  final bool showLegend;

  _TrackLinePainter({
    required this.slice,
    required this.deltaCurve,
    required this.mode,
    required this.scrubIndex,
    this.referenceSlice,
    this.catalogOutline,
    this.marks = const [],
    this.useGcj = false,
    this.scale = 1.0,
    this.translate = Offset.zero,
    this.showLegend = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final pts = slice.points;
    if (pts.length < 2) return;
    // 坐标口径与卫星视图对齐：地图源为高德（GCJ-02）时，示意走线也先
    // 转 GCJ-02 再归一化，避免「卫星 ↔ 示意」切换时因两套坐标系形状
    // 不同而显得错位（国内偏差可达数百米）。
    final conv = useGcj;
    final List<(double lat, double lon)> geo = conv
        ? [for (final p in pts) wgsToGcjLocal(p.lat, p.lon)]
        : [for (final p in pts) (p.lat, p.lon)];
    var minLat = geo.first.$1;
    var maxLat = geo.first.$1;
    var minLon = geo.first.$2;
    var maxLon = geo.first.$2;
    for (final g in geo) {
      if (g.$1 < minLat) minLat = g.$1;
      if (g.$1 > maxLat) maxLat = g.$1;
      if (g.$2 < minLon) minLon = g.$2;
      if (g.$2 > maxLon) maxLon = g.$2;
    }
    final spanLat = (maxLat - minLat).abs() < 1e-9 ? 1 : maxLat - minLat;
    final spanLon = (maxLon - minLon).abs() < 1e-9 ? 1 : maxLon - minLon;
    const pad = 14.0;
    final w = size.width - pad * 2;
    final h = size.height - pad * 2;
    // 等比缩放，居中（fit 为归一化到画布的比例，与交互缩放 scale 区分）。
    final fit = math.min(w / spanLon, h / spanLat);
    final offX = pad + (w - spanLon * fit) / 2;
    final offY = pad + (h - spanLat * fit) / 2;
    Offset toOffset((double lat, double lon) g) =>
        Offset(offX + (g.$2 - minLon) * fit, offY + (maxLat - g.$1) * fit);
    final offsets = geo.map(toOffset).toList();

    // 缩放 / 拖动交互：以画布中心为缩放原点，再叠加平移；1×/零平移时
    // 与原渲染完全一致，向后兼容。
    canvas.save();
    canvas.translate(
      size.width / 2 + translate.dx,
      size.height / 2 + translate.dy,
    );
    canvas.scale(scale, scale);
    canvas.translate(-size.width / 2, -size.height / 2);

    // 最佳 / 最差分段高亮已随重复的「走线」卡移除；置顶主图不再
    // 叠加分段色带，避免同一批点在两处各画一套。

    // 赛道库轮廓：按实测轨迹的包围盒等比铺开，灰色细线画在最底层。
    // 轮廓与轨迹都是归一化/实测独立数据，此处只做形状对照示意。
    final outline = catalogOutline;
    if (outline != null && outline.length >= 3) {
      final path = Path();
      for (var i = 0; i < outline.length; i++) {
        final p = Offset(
          offX + outline[i].x * spanLon * fit,
          offY + outline[i].y * spanLat * fit,
        );
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      path.close();
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.white38
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..strokeJoin = StrokeJoin.round,
      );
    }

    var minSpeed = double.infinity;
    var maxSpeed = double.negativeInfinity;
    for (final p in pts) {
      if (p.speed < minSpeed) minSpeed = p.speed;
      if (p.speed > maxSpeed) maxSpeed = p.speed;
    }
    if (minSpeed == double.infinity) {
      minSpeed = 0;
      maxSpeed = 1;
    }
    if (maxSpeed <= minSpeed) maxSpeed = minSpeed + 1;

    for (var i = 1; i < offsets.length; i++) {
      final color = mode == TrackLineColorMode.speed
          ? Color.lerp(
                  Colors.white54,
                  _kRed,
                  (pts[i].speed - minSpeed) / (maxSpeed - minSpeed),
                ) ??
                Colors.white54
          : (i < deltaCurve.length
                ? sectorDeltaColor(
                    deltaCurve[i].abs() < 0.5 ? 0 : deltaCurve[i].round(),
                  )
                : Colors.white54);
      canvas.drawLine(
        offsets[i - 1],
        offsets[i],
        Paint()
          ..color = color
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
    }
    // 参照圈叠加（青色单色 3px，画在主线之上；点数 < 2 不画）。
    // 参照圈与主线同一坐标系（useGcj 同步转换），保证对齐。
    final refPts = referenceSlice?.points;
    final refGeo = refPts == null
        ? null
        : conv
        ? [for (final p in refPts) wgsToGcjLocal(p.lat, p.lon)]
        : [for (final p in refPts) (p.lat, p.lon)];
    if (refGeo != null && refGeo.length >= 2) {
      final refOffsets = refGeo.map(toOffset).toList();
      for (var i = 1; i < refOffsets.length; i++) {
        canvas.drawLine(
          refOffsets[i - 1],
          refOffsets[i],
          Paint()
            ..color = _kGhostCyan
            ..strokeWidth = 3
            ..strokeCap = StrokeCap.round,
        );
      }
    }
    // 弯角号 / 分段起点：与走线同一坐标口径（useGcj 同步转换）。
    // 多圈整节轨迹上同一弯会重复命中，像素距离过近只标第一个。
    if (marks.isNotEmpty) {
      final drawn = <Offset>[];
      for (final m in marks) {
        final g = conv ? wgsToGcjLocal(m.lat, m.lon) : (m.lat, m.lon);
        final p = toOffset(g);
        if (p.dx < -8 ||
            p.dy < -8 ||
            p.dx > size.width + 8 ||
            p.dy > size.height + 8) {
          continue;
        }
        if (drawn.any((q) => (q - p).distance < 13)) continue;
        drawn.add(p);
        if (m.corner) {
          _paintCornerBadge(canvas, p, m.label);
        } else {
          _paintSectorMark(canvas, p, m.label);
        }
      }
    }
    if (scrubIndex >= 0 && scrubIndex < offsets.length) {
      canvas.drawCircle(offsets[scrubIndex], 7, Paint()..color = _kRed);
      canvas.drawCircle(
        offsets[scrubIndex],
        3.5,
        Paint()..color = Colors.white,
      );
    }
    // 起终点标记：S 绿 / F 红，方便一眼确认发车与收车位置。
    _paintTrackEndpointBadge(canvas, offsets.first, _kGreen, 'S');
    _paintTrackEndpointBadge(canvas, offsets.last, _kRed, 'F');

    canvas.restore();

    // 速度图例（不随缩放变形，画在右下）。
    if (showLegend && mode == TrackLineColorMode.speed) {
      _paintSpeedLegend(canvas, size, minSpeed, maxSpeed);
    }
  }

  /// 右下速度图例：白→红渐变条 + 最低/最高时速（km/h）。
  void _paintSpeedLegend(
    Canvas canvas,
    Size size,
    double minSpeed,
    double maxSpeed,
  ) {
    const barW = 120.0;
    const barH = 6.0;
    final left = size.width - barW - 12;
    final top = size.height - 20;
    final rect = Rect.fromLTWH(left, top, barW, barH);
    final shader = const LinearGradient(
      colors: [Colors.white54, Color(0xFFE10600)],
    ).createShader(rect);
    canvas.drawRect(rect, Paint()..shader = shader);
    canvas.drawRect(
      rect,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Colors.white24
        ..strokeWidth = 0.5,
    );
    final ts = const TextStyle(color: Colors.white70, fontSize: 9);
    final minTp = TextPainter(
      text: TextSpan(text: '${(minSpeed * 3.6).toStringAsFixed(0)}', style: ts),
      textDirection: TextDirection.ltr,
    )..layout();
    final maxTp = TextPainter(
      text: TextSpan(
        text: '${(maxSpeed * 3.6).toStringAsFixed(0)} km/h',
        style: ts,
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    minTp.paint(canvas, Offset(left, top - 12));
    maxTp.paint(canvas, Offset(left + barW - maxTp.width, top - 12));
  }

  @override
  bool shouldRepaint(covariant _TrackLinePainter old) => true;
}

/// 全程走线卫星底图（地理版）。
///
/// 瓦片走 lib/satellite_tiles.dart 的高德卫星瓦片（GCJ-02，z ≤ 17），
/// 因此先把 WGS-84 轨迹转成 GCJ-02 再投影，保证轨迹压在真实道路上。
/// 落点换算走 lib/track_analysis_geo.dart 的
/// [AnalysisGeoProjector]（分析页自有 Mercator 投影，不复用编辑页
/// 的 EditorViewTransform）。轨迹只用 GPS 实测点，按速度彩虹着色
/// （蓝→绿→黄→红），图例区间取自本节实测最低–最高速度。
///
/// 回落：瓦片累计失败达到 [satelliteFallbackFailureThreshold]
/// （3 张）即自动回落归一化示意图，不弹错、不白屏，状态行写明
/// “卫星图未加载，已显示示意图”；卫星显示时写明署名
/// [satelliteTileAttribution]。不做离线瓦片下载，不做 3D 回放。
///
/// 参考圈叠加——[referenceSlice] 非 null 且
/// [showReferenceOverlay] 为真时，参照圈轨迹以青色单色线（3px）
/// 叠在速度彩虹轨迹之上；回落示意图时同样经 _TrackLineDiagram
/// 叠加，不丢参考圈。图例在调用方卡片内统一写（不冒充最佳圈）。
class _SatelliteTrackMap extends StatefulWidget {
  final _LapSlice slice;
  final _LapSlice? referenceSlice;
  final int? referenceLapNumber;
  final bool showReferenceOverlay;

  /// 赛道库赛道（TrackInfo）：卫星瓦片失败时优先回落到赛道库真实轮廓，
  /// 而不是纯示意图形；为空时仍回落归一化示意图。
  final TrackInfo? catalog;

  /// 回落时改用单圈切片（有分析圈时），让走线与单圈轮廓对得上；
  /// 为空则用 [slice]（整节轨迹）。
  final _LapSlice? fallbackSlice;

  /// 地图高度（置顶主图放大到 340）。
  final double height;

  /// 弯角号 / 分段起点标注（与示意走线共用同一批地理点）。
  final List<AnalysisTrackMark> marks;

  const _SatelliteTrackMap({
    required this.slice,
    this.referenceSlice,
    this.referenceLapNumber,
    this.showReferenceOverlay = true,
    this.catalog,
    this.fallbackSlice,
    this.height = 220,
    this.marks = const [],
  });

  @override
  State<_SatelliteTrackMap> createState() => _SatelliteTrackMapState();
}

class _SatelliteTrackMapState extends State<_SatelliteTrackMap> {
  /// 已失败过的瓦片 URL（去重计数；单张失败只计一次）。
  final Set<String> _failedTileUrls = {};

  /// 卫星图手势（缩放 / 平移）：瓦片与轨迹一起变换，双击复位。
  final AnalysisViewTransform _view = AnalysisViewTransform();

  bool get _fallback => shouldFallbackToSchematic(_failedTileUrls.length);

  /// 当前底图是否为 GCJ-02（仅高德国内卫星）。
  bool get _useGcj => mapTileSourceStore.source.usesGcj;

  /// 按地图源设置选瓦片：高德卫星（GCJ-02）/ 谷歌卫星（WGS-84）。
  String _tileUrl(int z, int x, int y) => _useGcj
      ? amapSatelliteTileUrl(z, x, y)
      : satelliteTileUrlFor(MapTileSource.google, z, x, y);

  @override
  void initState() {
    super.initState();
    mapTileSourceStore.addListener(_onStoreChanged);
    mapTileSourceStore.load();
  }

  @override
  void dispose() {
    mapTileSourceStore.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    if (!mounted) return;
    // 切源后清空旧源的失败计数，避免误判回落。
    setState(() => _failedTileUrls.clear());
  }

  void _onTileError(String url) {
    if (_failedTileUrls.contains(url)) return;
    _failedTileUrls.add(url);
    // 图片加载失败发生在帧外，此处经 post-frame 再刷新，避免
    // 在 build 期间 setState。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final tr = S.of(context);
    final pts = widget.slice.points;
    if (pts.length < 2) {
      return Text(
        tr.t('暂无轨迹点，走线为空', 'No track points; line is empty'),
        style: const TextStyle(color: Colors.white54, fontSize: 12),
      );
    }
    if (_fallback) {
      // 回落顺序：有赛道库轮廓时优先用「赛道库真实轮廓 + 实测走线」
      // （灰线为赛道库同一 TrackInfo.outline 数据源），否则退回归一化
      // 示意图。两种情况都不画假线、不丢参考圈。
      final refSlice = widget.referenceSlice;
      final showRef =
          widget.showReferenceOverlay &&
          refSlice != null &&
          refSlice.points.length >= 2;
      final outline = widget.catalog?.outline;
      final hasOutline = outline != null && outline.length >= 3;
      final fallbackSlice = hasOutline
          ? (widget.fallbackSlice ?? widget.slice)
          : widget.slice;
      final fbPts = fallbackSlice.points;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _TrackLineDiagram(
            slice: fallbackSlice,
            deltaCurve: List<double>.filled(fbPts.length, 0),
            mode: TrackLineColorMode.speed,
            scrubIndex: 0,
            referenceSlice: showRef ? refSlice : null,
            catalogOutline: hasOutline ? outline : null,
            marks: widget.marks,
            interactive: true,
            height: 340,
          ),
          const SizedBox(height: 6),
          Text(
            hasOutline
                ? tr.t(
                    '卫星图未加载，已回落赛道库真实轮廓（灰线）+ 实测走线',
                    'Satellite tiles failed; showing track-library outline (gray) + measured line',
                  )
                : tr.t(
                    '卫星图未加载，已显示示意图',
                    'Satellite tiles failed; showing schematic',
                  ),
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
      );
    }
    final speedsKmh = pts.map((p) => p.speed * 3.6).toList();
    final minKmh = speedsKmh.reduce(math.min);
    final maxKmh = speedsKmh.reduce(math.max);
    final segments = speedLegendSegments(minKmh, maxKmh);
    // 坐标口径随地图源：高德国内卫星是 GCJ-02，需先把 WGS-84 轨迹转成
    // GCJ-02 再算范围与投影，否则轨迹相对影像偏数百米；谷歌卫星是
    // WGS-84，直接用原始坐标。
    final useGcj = _useGcj;
    final geo = useGcj
        ? [for (final p in pts) wgsToGcjLocal(p.lat, p.lon)]
        : [for (final p in pts) (p.lat, p.lon)];
    final refPoints =
        (widget.showReferenceOverlay &&
            widget.referenceSlice != null &&
            widget.referenceSlice!.points.length >= 2)
        ? widget.referenceSlice!.points
        : null;
    final refGeo = refPoints == null
        ? null
        : useGcj
        ? [for (final p in refPoints) wgsToGcjLocal(p.lat, p.lon)]
        : [for (final p in refPoints) (p.lat, p.lon)];
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 320.0;
        final height = widget.height;
        final bounds = analysisGeoBounds(
          geo.map((g) => (lat: g.$1, lon: g.$2)).toList(),
        );
        if (bounds == null) {
          return Text(
            tr.t('暂无轨迹点，走线为空', 'No track points; line is empty'),
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          );
        }
        final zoom = analysisGeoZoom(
          bounds: bounds,
          widthPx: width,
          heightPx: height,
          // 高德卫星 z>17 多为旧图/空图，压到 17 以内；谷歌卫星可到 19。
          maxZoom: useGcj ? amapSatelliteMaxZoom : googleTileMaxZoom,
          // 清晰度：与 3D 回放同一策略——按设备物理像素与当前手势放大
          // 倍率抬级，避免整幅影像被拉伸发虚（受预算与源上限约束）。
          extraZoom: satReplayZoomBoost(
            devicePixelRatio: MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1,
            magnification: _view.scale,
          ),
        );
        final projector = AnalysisGeoProjector(
          bounds: bounds,
          zoom: zoom,
          size: Size(width, height),
        );
        // 标注点与轨迹同一坐标口径：高德卫星先转 GCJ-02 再投影。
        final markViews = <({Offset at, String label, bool corner})>[
          for (final m in widget.marks)
            (
              at: projector.project(
                useGcj ? wgsToGcjLocal(m.lat, m.lon).$1 : m.lat,
                useGcj ? wgsToGcjLocal(m.lat, m.lon).$2 : m.lon,
              ),
              label: m.label,
              corner: m.corner,
            ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: height,
              decoration: BoxDecoration(
                color: const Color(0xFF0A0A0A),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _kBorder),
              ),
              clipBehavior: Clip.antiAlias,
              // 手势层：瓦片 + 走线一起缩放 / 平移，双击复位。
              // ScaleGestureRecognizer 统一处理单指拖动与双指捏合，
              // 不与子 widget 的点击竞争（走线图无其他点击目标）。
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onScaleStart: (d) => _view.start(d.localFocalPoint),
                onScaleUpdate: (d) => setState(
                  () => _view.update(
                    d.scale,
                    d.localFocalPoint,
                    viewport: Size(width, height),
                  ),
                ),
                onScaleEnd: (_) => _view.end(),
                onDoubleTap: () => setState(_view.reset),
                child: Stack(
                  children: [
                    Transform(
                      transform: Matrix4.identity()
                        ..translateByDouble(
                          _view.translate.dx,
                          _view.translate.dy,
                          0,
                          1,
                        )
                        ..scaleByDouble(_view.scale, _view.scale, 1, 1),
                      alignment: Alignment.center,
                      child: Stack(
                        children: [
                  for (
                    var y = projector.tileRange.y0;
                    y <= projector.tileRange.y1;
                    y++
                  )
                    for (
                      var x = projector.tileRange.x0;
                      x <= projector.tileRange.x1;
                      x++
                    )
                      Positioned.fromRect(
                        rect: projector.tileScreenRect(x, y),
                        child: Image.network(
                          _tileUrl(zoom, x, y),
                          key: ValueKey(
                            'analysis-sat-${mapTileSourceStore.source.name}-$zoom-$x-$y',
                          ),
                          headers: const {'User-Agent': 'DriveTrack/1.8.4'},
                          fit: BoxFit.fill,
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) {
                            _onTileError(_tileUrl(zoom, x, y));
                            return Container(color: const Color(0xFF0A0A0A));
                          },
                        ),
                      ),
                  CustomPaint(
                    size: Size(width, height),
                    painter: _GeoTrackPainter(
                      offsets: [
                        for (final g in geo) projector.project(g.$1, g.$2),
                      ],
                      speedsKmh: speedsKmh,
                      minKmh: minKmh,
                      maxKmh: maxKmh,
                      // 参考圈叠加（青色单色线，画在彩虹轨迹之上）。
                      referenceOffsets: refGeo == null
                          ? null
                          : [
                              for (final g in refGeo)
                                projector.project(g.$1, g.$2),
                            ],
                      marks: markViews,
                    ),
                  ),
                        ],
                      ),
                    ),
                  // 手势提示 + 复位（不随缩放变换，悬浮在上层）。
                  Positioned(
                    left: 8,
                    top: 6,
                    child: GestureDetector(
                      onTap: () => setState(_view.reset),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '双指缩放 · 单指拖动 · ${_view.scale.toStringAsFixed(1)}× 复位',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 10,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
            const SizedBox(height: 6),
            // 速度图例：区间取自本节实测最低–最高速度。
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: [
                for (final s in segments)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: s.color,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${s.fromKmh.toStringAsFixed(0)}–${s.toKmh.toStringAsFixed(0)} km/h',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 4),
            // 署名随地图源：高德卫星 / 谷歌卫星，不冒充另一家。
            Text(
              useGcj ? amapSatelliteAttribution : '影像 © Google',
              style: const TextStyle(color: Colors.white54, fontSize: 11),
            ),
          ],
        );
      },
    );
  }
}

/// 地理版速度着色轨迹：按实测点投影落点，逐段彩虹着色。
/// [referenceOffsets] 非 null 时再叠一条青色单色参考圈轨迹。
class _GeoTrackPainter extends CustomPainter {
  final List<Offset> offsets;
  final List<double> speedsKmh;
  final double minKmh;
  final double maxKmh;
  final List<Offset>? referenceOffsets;

  /// 弯角号 / 分段起点（已按底图坐标系投影）。
  final List<({Offset at, String label, bool corner})> marks;

  _GeoTrackPainter({
    required this.offsets,
    required this.speedsKmh,
    required this.minKmh,
    required this.maxKmh,
    this.referenceOffsets,
    this.marks = const [],
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (offsets.length < 2) return;
    for (var i = 1; i < offsets.length; i++) {
      canvas.drawLine(
        offsets[i - 1],
        offsets[i],
        Paint()
          ..color = speedToRainbowColor(speedsKmh[i], minKmh, maxKmh)
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
    }
    final ref = referenceOffsets;
    if (ref != null && ref.length >= 2) {
      for (var i = 1; i < ref.length; i++) {
        canvas.drawLine(
          ref[i - 1],
          ref[i],
          Paint()
            ..color = _kGhostCyan
            ..strokeWidth = 3
            ..strokeCap = StrokeCap.round,
        );
      }
    }
    // 弯角号 / 分段起点：与轨迹同层，像素过近只标第一个（多圈防重叠）。
    final drawn = <Offset>[];
    for (final m in marks) {
      final p = m.at;
      if (p.dx < -8 ||
          p.dy < -8 ||
          p.dx > size.width + 8 ||
          p.dy > size.height + 8) {
        continue;
      }
      if (drawn.any((q) => (q - p).distance < 13)) continue;
      drawn.add(p);
      if (m.corner) {
        _paintCornerBadge(canvas, p, m.label);
      } else {
        _paintSectorMark(canvas, p, m.label);
      }
    }
    // 起终点标记：S 绿 / F 红；卫星底图上同样需要，便于对照真实位置。
    _paintTrackEndpointBadge(canvas, offsets.first, _kGreen, 'S');
    _paintTrackEndpointBadge(canvas, offsets.last, _kRed, 'F');
  }

  @override
  bool shouldRepaint(covariant _GeoTrackPainter old) => true;
}

/// 剖面图上的弯段标注：入弯—出弯的累计距离与文字（如“弯1 +3.2%”）。
class _CornerBand {
  const _CornerBand({
    required this.startM,
    required this.endM,
    required this.label,
  });

  final double startM;
  final double endM;
  final String label;
}

class _LegendDot extends StatelessWidget {
  const _LegendDot(this.color, this.label);

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(color: Colors.white54, fontSize: 11),
        ),
      ],
    );
  }
}

/// 高差剖面折线：横轴累计距离、纵轴平滑海拔。只画数据，不补零。
/// 橙色折线为实测速度（独立纵轴，底部为 0）；竖直淡橙带为弯段范围。
class _ElevationPainter extends CustomPainter {
  _ElevationPainter(
    this.profile, {
    this.speedsKmh = const [],
    this.cornerBands = const [],
    this.pathTotalM = 0,
  });

  final ElevationProfile profile;
  final List<double> speedsKmh;
  final List<_CornerBand> cornerBands;
  final double pathTotalM;

  @override
  void paint(Canvas canvas, Size size) {
    final samples = profile.samples;
    if (samples.length < 2 || size.width <= 0 || size.height <= 0) return;
    final total = samples.last.distanceM;
    if (total <= 0) return;
    final minV = profile.minM;
    final span = math.max(1.0, profile.maxM - minV);
    const top = 8.0;
    final bottom = size.height - 8;

    Offset at(ElevationSample s) => Offset(
      s.distanceM / total * size.width,
      bottom - (s.altitudeM - minV) / span * (bottom - top),
    );

    // 弯段底色与标注：横向按全程累计距离映射，与剖面同一条距离轴。
    final bandTotal = pathTotalM > 0 ? pathTotalM : total;
    for (final band in cornerBands) {
      final x1 = (band.startM / bandTotal).clamp(0.0, 1.0) * size.width;
      final x2 = (band.endM / bandTotal).clamp(0.0, 1.0) * size.width;
      final left = math.min(x1, x2);
      final right = math.max(x1, x2);
      if (right - left < 1) continue;
      canvas.drawRect(
        Rect.fromLTRB(left, top, right, bottom),
        Paint()..color = const Color(0x1AFFB020),
      );
      if (right - left >= 30) {
        final tp = TextPainter(
          text: TextSpan(
            text: band.label,
            style: const TextStyle(color: Color(0xFFFFB020), fontSize: 9),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(left + (right - left - tp.width) / 2, top - 1));
      }
    }

    final line = Path()..moveTo(at(samples.first).dx, at(samples.first).dy);
    for (var i = 1; i < samples.length; i++) {
      final p = at(samples[i]);
      line.lineTo(p.dx, p.dy);
    }
    final fill = Path.from(line)
      ..lineTo(size.width, bottom)
      ..lineTo(0, bottom)
      ..close();

    canvas.drawPath(
      fill,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x5522C55E), Color(0x0022C55E)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = const Color(0xFF22C55E)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeJoin = StrokeJoin.round,
    );

    // 速度折线：同一横轴、独立纵轴（0 到底部），只画实测点。
    if (speedsKmh.length == samples.length) {
      var maxSpeed = 0.0;
      for (final v in speedsKmh) {
        if (v > maxSpeed) maxSpeed = v;
      }
      if (maxSpeed > 0) {
        final speedPath = Path();
        for (var i = 0; i < samples.length; i++) {
          final p = Offset(
            at(samples[i]).dx,
            bottom - (speedsKmh[i] / maxSpeed).clamp(0.0, 1.0) * (bottom - top),
          );
          if (i == 0) {
            speedPath.moveTo(p.dx, p.dy);
          } else {
            speedPath.lineTo(p.dx, p.dy);
          }
        }
        canvas.drawPath(
          speedPath,
          Paint()
            ..color = const Color(0xE6FFB020)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );
      }
    }

    final tp = TextPainter(
      text: TextSpan(
        text:
            '${profile.minM.toStringAsFixed(0)}–${profile.maxM.toStringAsFixed(0)} m',
        style: const TextStyle(color: Colors.white38, fontSize: 10),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(0, size.height - tp.height));
  }

  @override
  bool shouldRepaint(covariant _ElevationPainter old) =>
      old.profile != profile ||
      old.speedsKmh != speedsKmh ||
      old.cornerBands != cornerBands ||
      old.pathTotalM != pathTotalM;
}

/// 横屏工作台左侧主视区：3D 回放 / 视频 / 上下双屏。
enum _LandscapeStage { replay, video, both }

/// 横屏数据分析工作台（v1.9.0 test17 重做）。
///
/// 设计口径：
/// - **去掉顶栏**：横屏每一像素都贵，整条 AppBar 删掉，退出用左上角一个小
///   「关闭」键 / 系统返回，剩下的高度全给画面和曲线；
/// - **左侧主视区三档**：3D 回放 / 视频 / 上下双屏（上面地图、下面视频），
///   按场景切换，不把两套控件挤在一屏；
/// - **右侧与竖屏同一套操作**：复用同一个 [LapTimelineView]，曲线筛选、
///   加入传感器通道、对比参考圈、双击只看一条、双指缩放、时间窗复位
///   全部一致，只是撑满可用高度（`fillHeight`）并压成单行标题；
/// - **一个播放头贯穿三处**：`_pos` 同时驱动左侧 3D 回放、左侧视频、右侧
///   曲线；拖曲线左视频跟着跳，播视频地图跟着走，绝不各走各的。
class _LandscapeAnalysis extends StatefulWidget {
  final List<TrackPoint> points;
  final List<TrackPoint>? referencePoints;
  final int? currentLapNumber, referenceLapNumber, currentLapMs, referenceLapMs;
  final List<String> videoPaths;
  final List<VideoSegmentSpan> videoSpans;

  /// 赛道分段边界（圈距离分数 0~1）：右侧时间轴画分段带 + 分界线。
  final List<double> sectorFractions;
  final TripMode vehicleMode;

  const _LandscapeAnalysis({
    required this.points,
    this.referencePoints,
    this.currentLapNumber,
    this.referenceLapNumber,
    this.currentLapMs,
    this.referenceLapMs,
    this.videoPaths = const [],
    this.videoSpans = const [],
    this.sectorFractions = const [],
    this.vehicleMode = TripMode.car,
  });

  @override
  State<_LandscapeAnalysis> createState() => _LandscapeAnalysisState();
}

class _LandscapeAnalysisState extends State<_LandscapeAnalysis> {
  final ValueNotifier<int> _pos = ValueNotifier<int>(0);
  _LandscapeStage _stage = _LandscapeStage.replay;

  /// 上下双屏的分割比例（上面地图占可用高度）：可拖拽分隔条调整，
  /// 双击复位到默认 0.58。只在本页会话内记住，不写盘。
  static const double _kSplitDefault = 0.58;
  double _splitRatio = _kSplitDefault;

  @override
  void initState() {
    super.initState();
    // 真横屏：强制锁定横屏方向（旧实现只把页面做成左右两栏，系统并未旋转）。
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  void dispose() {
    // 退出横屏恢复竖屏，避免记录页之后一直横着。
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    _pos.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      backgroundColor: _kBg,
      // 没有 AppBar：SafeArea 直接就是内容，顶栏那 56dp 全还给画面。
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 6, child: _stagePane(s)),
              const SizedBox(width: 6),
              Expanded(flex: 5, child: _dataPane(s)),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------- 左侧主视区 ----------------

  Widget _stagePane(S s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 30,
          child: Row(
            children: [
              IconButton(
                key: const ValueKey('landscape-close'),
                icon: const Icon(Icons.close, size: 18, color: Colors.white70),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                tooltip: s.t('退出横屏', 'Exit landscape'),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              Flexible(
                child: Text(
                  s.t('横屏工作台', 'Workbench'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white38, fontSize: 10.5),
                ),
              ),
              const Spacer(),
              for (final st in _LandscapeStage.values) _stageChip(s, st),
            ],
          ),
        ),
        Expanded(child: _stageBody()),
      ],
    );
  }

  Widget _stageChip(S s, _LandscapeStage st) {
    final on = _stage == st;
    final icon = switch (st) {
      _LandscapeStage.replay => Icons.threed_rotation,
      _LandscapeStage.video => Icons.videocam_outlined,
      _LandscapeStage.both => Icons.vertical_split,
    };
    final label = switch (st) {
      _LandscapeStage.replay => s.t('3D', '3D'),
      _LandscapeStage.video => s.t('视频', 'Video'),
      _LandscapeStage.both => s.t('双屏', 'Split'),
    };
    return Padding(
      padding: const EdgeInsets.only(left: 3),
      child: GestureDetector(
        key: ValueKey('landscape-stage-${st.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _stage = st),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          decoration: BoxDecoration(
            color: on ? _kGhostCyan.withValues(alpha: 0.18) : Colors.white10,
            borderRadius: BorderRadius.circular(5),
            border: Border.all(
              color: on ? _kGhostCyan : Colors.white12,
              width: on ? 1 : 0.6,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: on ? _kGhostCyan : Colors.white54),
              const SizedBox(width: 3),
              Text(
                label,
                style: TextStyle(
                  color: on ? _kGhostCyan : Colors.white54,
                  fontSize: 10,
                  fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stageBody() {
    switch (_stage) {
      case _LandscapeStage.replay:
        return _replayPane(showTransport: true);
      case _LandscapeStage.video:
        return _videoPane();
      case _LandscapeStage.both:
        // 上下分屏：上面地图、下面视频，播放头共用一个；
        // 中间分隔条可上下拖拽，按自己想要的比例分配（视频面板可放大/缩小）。
        return LayoutBuilder(builder: (context, c) {
          final h = c.maxHeight.isFinite ? c.maxHeight : 300.0;
          const handleH = 12.0;
          final room = math.max(60.0, h - handleH);
          // 地图最少 90px、视频最少 70px，其余按比例分。
          final top = (room * _splitRatio)
              .clamp(90.0, math.max(90.0, room - 70.0))
              .toDouble();
          return Column(
            children: [
              SizedBox(height: top, child: _replayPane(showTransport: false)),
              _splitHandle(
                height: handleH,
                onDrag: (dy) => setState(() {
                  _splitRatio =
                      ((top + dy) / room).clamp(0.15, 0.85).toDouble();
                }),
              ),
              Expanded(child: _videoPane()),
            ],
          );
        });
    }
  }

  /// 上下分屏的分隔条：拖动改比例、双击复位；两侧留一点视觉留白。
  Widget _splitHandle({required double height, required ValueChanged<double> onDrag}) {
    return GestureDetector(
      key: const ValueKey('landscape-split-handle'),
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: (d) => onDrag(d.delta.dy),
      onDoubleTap: () => setState(() => _splitRatio = _kSplitDefault),
      child: SizedBox(
        height: height,
        child: Center(
          child: Container(
            width: 46,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
      ),
    );
  }

  Widget _replayPane({required bool showTransport}) {
    return LayoutBuilder(builder: (context, c) {
      final avail = c.maxHeight.isFinite ? c.maxHeight : 260.0;
      // 传输条（播放键 + 进度条）约 58px；有 VS 圈速差那一行再加 22px。
      // 上下分屏不显示传输条，画面直接吃满这一格。
      final hasDelta = (widget.referencePoints?.length ?? 0) >= 2 &&
          widget.currentLapMs != null &&
          widget.referenceLapMs != null;
      final chrome = 58.0 + (hasDelta ? 22.0 : 0.0);
      final mapH = showTransport ? (avail - chrome).clamp(100.0, avail) : avail;
      return Replay3dView(
        key: const ValueKey('landscape-3d-replay'),
        points: widget.points,
        referencePoints: widget.referencePoints,
        currentLapNumber: widget.currentLapNumber,
        referenceLapNumber: widget.referenceLapNumber,
        currentLapMs: widget.currentLapMs,
        referenceLapMs: widget.referenceLapMs,
        height: mapH,
        showTransport: showTransport,
        vehicleMode: widget.vehicleMode,
        position: _pos,
        onPositionChanged: (ms) {
          if (_pos.value != ms) _pos.value = ms;
        },
      );
    });
  }

  Widget _videoPane() {
    if (widget.videoPaths.isEmpty) {
      return _stageHint(
        Icons.videocam_off_outlined,
        S.of(context).t('本节还没有关联视频',
            'No video linked to this session'),
        S.of(context).t(
          '回竖屏页右上角菜单「管理 / 替换已关联视频」关联后再进来',
          'Link one from the portrait page menu “Manage / replace videos”',
        ),
      );
    }
    return _LandscapeVideoPane(
      key: const ValueKey('landscape-video-pane'),
      paths: widget.videoPaths,
      spans: widget.videoSpans,
      sliceStartMs:
          widget.points.isNotEmpty ? widget.points.first.timeMs : 0,
      position: _pos,
    );
  }

  Widget _stageHint(IconData icon, String title, String hint) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 26, color: Colors.white24),
            const SizedBox(height: 6),
            Text(title,
                style: const TextStyle(color: Colors.white54, fontSize: 12)),
            const SizedBox(height: 2),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Text(
                hint,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white30, fontSize: 10),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------- 右侧数据区 ----------------

  Widget _dataPane(S s) {
    final pts = widget.points;
    final marks = timelineSectorMarksMs(pts, widget.sectorFractions);
    final bounds = marks.isEmpty
        ? const <int>[]
        : <int>[0, ...marks, pts.last.timeMs - pts.first.timeMs];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LapTimelineView(
            key: const ValueKey('landscape-unified-timeline'),
            points: pts,
            referencePoints: widget.referencePoints,
            position: _pos,
            onSeekMs: (ms) {
              if (_pos.value != ms) _pos.value = ms;
            },
            videoPaths: widget.videoPaths,
            videoOffsetsMs: [for (final sp in widget.videoSpans) sp.offsetMs],
            sectorFractions: widget.sectorFractions,
            // 撑满右侧可用高度；标题压成一行，窄栏里也不换行挤掉曲线。
            fillHeight: true,
            compactHeader: true,
          ),
        ),
        if (bounds.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2, left: 2, right: 2),
            child: Wrap(
              key: const ValueKey('landscape-sector-splits'),
              spacing: 8,
              children: [
                for (var i = 0; i < bounds.length - 1; i++)
                  Text(
                    'S${i + 1} '
                    '${((bounds[i + 1] - bounds[i]) / 1000).toStringAsFixed(2)}s',
                    style: const TextStyle(
                        color: Colors.white60, fontSize: 10),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 横屏工作台左侧的视频面板（v1.9.0 test17）。
///
/// 与右侧时间轴共用一个 [ValueListenable] 播放头：
/// - 播放头动（用户拖曲线 / 拖动回放进度条）→ 视频 seek 到同一毫秒；
/// - 视频在播 → 反过来推进播放头，地图与曲线跟着走。
/// 两侧只在漂移超过 ±350ms 时才纠正，避免互相拉扯成抖动。
class _LandscapeVideoPane extends StatefulWidget {
  final List<String> paths;
  final List<VideoSegmentSpan> spans;

  /// 本圈切片首点的行程绝对毫秒：把「圈内相对毫秒」换算成视频段内毫秒。
  final int sliceStartMs;
  final ValueNotifier<int> position;

  const _LandscapeVideoPane({
    super.key,
    required this.paths,
    required this.spans,
    required this.sliceStartMs,
    required this.position,
  });

  @override
  State<_LandscapeVideoPane> createState() => _LandscapeVideoPaneState();
}

class _LandscapeVideoPaneState extends State<_LandscapeVideoPane> {
  VideoPlayerController? _c;
  int _active = -1;
  bool _playing = false;
  bool _preparing = false;
  String? _error;
  int _lastSeekWallMs = 0;
  int _lastPushedMs = -1;

  /// 播放时 100ms 插值定时器：video_player 的 position 约 500ms 才跳一次，
  /// 直接用它驱动地图会一顿一顿。这里按「上次真实 tick + 墙上时间」外推，
  /// 每次真实 tick 再把基准校回来，地图/曲线就顺了。
  Timer? _smoother;
  int _tickPosMs = 0;
  int _tickWallMs = 0;

  /// 被外部拖动后的「静默期」：这段时间内视频不往播放头回写，
  /// 否则用户刚拖到 20s，下一帧又被视频的旧位置抢回去。
  int _suppressPushUntilMs = 0;

  /// 正在切下一段（防重入）。
  bool _advancing = false;

  @override
  void initState() {
    super.initState();
    widget.position.addListener(_onPosition);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _bootstrap();
    });
  }

  @override
  void dispose() {
    _smoother?.cancel();
    widget.position.removeListener(_onPosition);
    final c = _c;
    _c = null;
    c?.removeListener(_onTick);
    c?.dispose();
    super.dispose();
  }

  /// 播放头（圈内相对 ms）→ 命中的视频段 + 段内 ms。
  /// 落在视频覆盖范围之外时贴最近的一端（首段贴 0、末段贴片尾），不编时间。
  ({int index, int localMs}) _target(int posMs) {
    final hit = videoSeekAt(widget.spans, widget.sliceStartMs + posMs);
    return hit ?? (index: -1, localMs: 0);
  }

  VideoSegmentSpan? _spanAt(int index) {
    for (final sp in widget.spans) {
      if (sp.index == index) return sp;
    }
    return null;
  }

  Future<void> _bootstrap() async {
    final t = _target(widget.position.value);
    if (t.index < 0 || t.index >= widget.paths.length) return;
    await _open(t.index, t.localMs);
  }

  Future<void> _open(int index, int localMs, {bool autoplay = false}) async {
    if (index < 0 || index >= widget.paths.length) return;
    final path = widget.paths[index];
    if (!File(path).existsSync()) {
      setState(() {
        _active = index;
        _preparing = false;
        _error = '视频文件不在这台机器上（可能只在原机）';
      });
      return;
    }
    final old = _c;
    _c = null;
    old?.removeListener(_onTick);
    await old?.dispose();
    if (!mounted) return;
    final c = VideoPlayerController.file(File(path));
    _c = c;
    _active = index;
    _preparing = true;
    _error = null;
    c.addListener(_onTick);
    setState(() {});
    try {
      await c.initialize();
      if (!mounted || _c != c) return;
      final dur = c.value.duration.inMilliseconds;
      final hi = dur > 0 ? math.max(0, dur - 30) : localMs;
      final target = localMs.clamp(0, hi).toInt();
      if (target > 0) await c.seekTo(Duration(milliseconds: target));
      if (autoplay) await c.play();
      if (!mounted || _c != c) return;
      setState(() {
        _preparing = false;
        _playing = autoplay;
      });
    } catch (_) {
      if (!mounted || _c != c) return;
      setState(() {
        _preparing = false;
        _playing = false;
        _error = S.of(context).t(
          '应用内播放失败（可能编码不支持），可在竖屏页用系统播放器打开',
          'In-app playback failed (unsupported codec?); open it from the portrait page',
        );
      });
    }
  }

  void _onTick() {
    final c = _c;
    if (!mounted || c == null) return;
    final v = c.value;
    if (v.hasError) {
      if (_error == null) {
        setState(() {
          _playing = false;
          _error = S.of(context).t('应用内播放失败', 'In-app playback failed');
        });
      }
      return;
    }
    final wasPlaying = _playing;
    if (v.isPlaying != _playing) setState(() => _playing = v.isPlaying);
    final dur = v.duration.inMilliseconds;
    if (!v.isPlaying) {
      _smoother?.cancel();
      _smoother = null;
      // 段播到片尾（不是用户暂停）→ 自动续到下一段，多段录制不用手动点。
      final ended = dur > 0 && v.position.inMilliseconds >= dur - 60;
      if (wasPlaying && ended && !_advancing) _advanceToNextSpan();
      return;
    }
    _tickPosMs = v.position.inMilliseconds;
    _tickWallMs = DateTime.now().millisecondsSinceEpoch;
    _startSmoother();
    if (DateTime.now().millisecondsSinceEpoch < _suppressPushUntilMs) return;
    final sp = _spanAt(_active);
    if (sp == null) return;
    // 视频 → 播放头：让地图与曲线跟着视频跑。
    final pos = sp.offsetMs + _tickPosMs - widget.sliceStartMs;
    final clamped = math.max(0, pos);
    if ((clamped - _lastPushedMs).abs() < 40) return;
    _lastPushedMs = clamped;
    if (widget.position.value != clamped) widget.position.value = clamped;
  }

  /// 这一段播完了：切到下一段并从 0 继续播（播放头随之前移）。
  Future<void> _advanceToNextSpan() async {
    if (_advancing || !mounted) return;
    _advancing = true;
    try {
      var next = -1;
      for (final sp in widget.spans) {
        if (sp.index > _active) {
          next = sp.index;
          break;
        }
      }
      if (next < 0 || next >= widget.paths.length) return;
      await _open(next, 0, autoplay: true);
    } finally {
      _advancing = false;
    }
  }

  /// 播放期间每 100ms 外推一次播放头（见 [_smoother] 注释）。
  void _startSmoother() {
    if (_smoother != null) return;
    _smoother = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final c = _c;
      final sp = _spanAt(_active);
      if (!mounted || c == null || sp == null || !c.value.isPlaying) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (nowMs < _suppressPushUntilMs) return;
      final dur = c.value.duration.inMilliseconds;
      var est = _tickPosMs + (nowMs - _tickWallMs);
      if (dur > 0) est = est.clamp(0, dur);
      final pos = math.max(0, sp.offsetMs + est - widget.sliceStartMs);
      if ((pos - _lastPushedMs).abs() < 30) return;
      _lastPushedMs = pos;
      if (widget.position.value != pos) widget.position.value = pos;
    });
  }

  void _onPosition() {
    if (!mounted) return;
    final t = _target(widget.position.value);
    if (t.index < 0) return;
    final c = _c;
    if (c == null || _preparing) return;
    if (!c.value.isInitialized) return;
    if (t.index != _active) {
      _open(t.index, t.localMs, autoplay: _playing);
      return;
    }
    final cur = c.value.position.inMilliseconds;
    final drift = (cur - t.localMs).abs();
    // 播放中的正常推进不纠正；只有真的被拖走了才 seek。
    if (drift < 350) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    // 被明显拖动：立刻对齐，并在之后 300ms 内禁止视频回写播放头，
    // 免得用户刚拖到新位置又被旧播放位置抢回去。
    if (drift >= 1200) {
      _suppressPushUntilMs = now + 300;
      _lastSeekWallMs = now;
      _lastPushedMs = widget.position.value;
      c.seekTo(Duration(milliseconds: t.localMs));
      return;
    }
    if (now - _lastSeekWallMs < 220) return;
    _lastSeekWallMs = now;
    _lastPushedMs = widget.position.value;
    c.seekTo(Duration(milliseconds: t.localMs));
  }

  Future<void> _togglePlay() async {
    final c = _c;
    if (c == null || !c.value.isInitialized) {
      final t = _target(widget.position.value);
      if (t.index >= 0) await _open(t.index, t.localMs, autoplay: true);
      return;
    }
    if (c.value.isPlaying) {
      await c.pause();
      if (mounted) setState(() => _playing = false);
      return;
    }
    final t = _target(widget.position.value);
    final cur = c.value.position.inMilliseconds;
    if ((cur - t.localMs).abs() > 500) {
      await c.seekTo(Duration(milliseconds: t.localMs));
    }
    await c.play();
    if (mounted) setState(() => _playing = true);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = _c;
    final ready = c != null && c.value.isInitialized;
    final sp = _spanAt(_active);
    return Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (ready)
            FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: c.value.size.width,
                height: c.value.size.height,
                child: VideoPlayer(c),
              ),
            )
          else if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white54, fontSize: 10.5),
                ),
              ),
            )
          else
            const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          // 点画面 = 播放 / 暂停（不铺按钮，保持画面干净）。
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey('landscape-video-toggle'),
              behavior: HitTestBehavior.opaque,
              onTap: _togglePlay,
              child: const SizedBox.expand(),
            ),
          ),
          if (ready && !_playing)
            IgnorePointer(
              child: Center(
                child: Icon(Icons.play_circle_outline,
                    size: 38, color: Colors.white.withValues(alpha: 0.72)),
              ),
            ),
          // 左下角：第几段 + 文件名（纯标识，不做挡画面的按钮栏）。
          Positioned(
            left: 6,
            bottom: 5,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                sp == null
                    ? s.t('视频', 'Video')
                    : '${s.t('第 ${sp.index + 1} 段', 'Clip ${sp.index + 1}')}'
                        ' · ${widget.paths[sp.index].split('/').last}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 9.5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
