import 'crash_log.dart';

/// 视频处理 / HUD 合成（v1.6.0，第 3 项 + 第 7 项）。
///
/// 场景：连接运动相机录完整场 → 完成赛道记录 → 回到行程详情，进本页。
///
/// 本页解决三件事：
/// 1. 对齐：把视频段与遥测时间轴对上（默认按文件名里的开录时间戳自动算，
///    可手动 ±0.1s 微调）；对齐结果实时反映到下方预览与导出文件里。
/// 2. 预览：按当前播放头取遥测值（速度 / 圈号 / 圈时 / G / 倾角），用最终
///    会出现在视频里的同一套排版画一遍，所见即所得。
/// 3. 出片：两条路——
///    - 手机内直接烧录（v1.6.0）：FFmpegKit 把 ASS 字幕烧进视频，硬件
///      H.264 编码，出成片后直接分享；可选 1080p 降分辨率控制体积与耗时；
///    - 三件套导出：`hud_<id>.ass` + `hud_<id>.json` + 合成说明，交给电脑
///      用 ffmpeg 处理（4K 素材想保留原画质时走这条）。
///
/// 时间轴缩略帧条：按段抽帧铺在帧条上，可直接点按 / 拖动 scrub 与调裁切
/// 入出点；分圈区间叠画在帧条上，最佳计入圈用主色标出并显示圈速。
/// 一键出最佳圈：自动切到最佳圈所在视频段、把导出窗口裁到该圈起止，
/// 确认后直接开始手机内烧录（进度与取消复用导出面板）。
///
/// 边界：手机烧录会重新编码，原视频不改、成片另存；4K 原画在手机上很慢，
/// 默认建议 1080p。App 内不覆盖原文件，也不做联网上传。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:ffmpeg_kit_flutter_new_full/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_full/ffmpeg_kit_config.dart';
import 'package:ffmpeg_kit_flutter_new_full/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_full/return_code.dart';
import 'package:ffmpeg_kit_flutter_new_full/session.dart';
import 'package:ffmpeg_kit_flutter_new_full/statistics.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import 'app_locale.dart';
import 'app_notice.dart';
import 'dt_page_route.dart';
import 'models.dart';
import 'native.dart';
import 'cloud_service.dart';
import 'pedal_trace.dart';
import 'store.dart';
import 'track_timing.dart';
import 'highlight_detect.dart';
import 'video_multisource_align.dart';
import 'djmd.dart';
import 'phone_imu_align.dart';
import 'video_camera_metadata.dart';
import 'multicam_timebase.dart';
import 'visual_cue_hints.dart';
import 'frame_cue_detector.dart';
import 'video_metadata_probe.dart';
import 'video_gallery_page.dart';
import 'video_import_match.dart';
import 'video_lap_link.dart' show videoSegmentSpans;
import 'video_pip_export.dart';
import 'widgets.dart';

/// HUD 版式。三种都只改“显示什么”，坐标系与安全区一致。
enum HudStyle { minimal, race, moto }

extension HudStyleLabel on HudStyle {
  String get label => switch (this) {
    HudStyle.minimal => '极简',
    HudStyle.race => '赛道',
    HudStyle.moto => '摩托',
  };
}

class VideoHudPage extends StatefulWidget {
  const VideoHudPage({
    super.key,
    required this.trip,
    required this.store,
    this.initialVideoPath,
  });

  /// fontconfig / 系统字体目录是否已注册（全局只需要一次）。
  static bool _ffmpegFontsRegistered = false;

  final Trip trip;
  final Store store;

  /// 从某一段视频直接进入（记录详情 / 新导入流程都会带上）。
  /// 为空时默认第一段。
  final String? initialVideoPath;

  @override
  State<VideoHudPage> createState() => _VideoHudPageState();
}

class _VideoHudPageState extends State<VideoHudPage> {
  /// 本地可变副本：导入运动相机视频后刷新关联列表（widget.trip 是 final）。
  late Trip _trip;
  late PedalTrace _pedalTrace;
  late final List<Lap> _lapCache;
  List<Offset> _trackShape = const [];
  double _trackMinLat = 0;
  double _trackMaxLat = 0;
  double _trackMinLon = 0;
  double _trackMaxLon = 0;
  String _curveKey = '';
  List<Offset> _curveSamples = const [];
  /// 自动高光检测结果（initState 里同步算出，不触发 rebuild）。
  List<HighlightEvent> _highlights = const [];

  @override
  void initState() {
    super.initState();
    // Android 没有默认 fontconfig，必须在首次使用 libass 之前注册系统字体目录，
    // 否则 ass= 滤镜找不到字体，字幕要么静默不渲染要么直接报错。
    if (!VideoHudPage._ffmpegFontsRegistered) {
      VideoHudPage._ffmpegFontsRegistered = true;
      try {
        FFmpegKitConfig.setFontDirectoryList([
          '/system/fonts',
          '/system/product/fonts',
          '/System/Library/Fonts',
        ]);
      } catch (_) {}
    }
    _trip = widget.trip;
    _pedalTrace = computePedalTrace(_trip.points);
    _lapCache = _readLaps();
    _prepareTrackShape();
    _highlights = HighlightDetector.detect(
      tripPoints: _trip.points,
      laps: _lapCache,
      topN: 6,
    );
    final p = widget.initialVideoPath;
    if (p != null) {
      final i = _trip.videoPaths.indexOf(p);
      if (i >= 0) {
        _segment = i;
      } else if (_trip.videoPaths.isNotEmpty) {
        // 导入流程会把素材重命名（imported_*.mp4 → trip_<ms>.mp4），
        // 传进来的旧路径已不在列表里。新追加的一段在末尾，直接选中它，
        // 否则会停在第 0 段，看起来像“选完视频什么都没发生”。
        _segment = _trip.videoPaths.length - 1;
      }
    }
    _poll = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _pollOnce(),
    );
    _loadFrames();
    _prepareCurrent();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _videoController?.dispose();
    final sessionId = _burnSessionId;
    if (sessionId != null) {
      try {
        FFmpegKit.cancel(sessionId);
      } catch (_) {
        // dispose 阶段的取消不应该再抛。
      }
    }
    super.dispose();
  }

  int _segment = 0;
  int _manualOffsetMs = 0;
  int _scrubMs = 0;

  /// 最近一次多源自动对齐的可见说明（来源 / 锚点数 / 漂移）。
  String? _lastAlignSummary;

  /// B：画面线索提示（实验原型）最近一次分析结果。
  /// 只存展示用提示，绝不影响 _manualOffsetMs / 时间同步。
  List<VisualHint> _visualHints = const [];
  bool _cueScanning = false;

  /// 撤销 / 重做只记录手动对齐偏移（±步进）。
  final List<int> _offsetHistory = [];
  final List<int> _redoStack = [];

  // ---- 视频预览：video_player（Android 端 ExoPlayer 后端）----
  // v1.8.6 从原生 VideoView 平台视图迁至 video_player：ExoPlayer 对
  // 运动相机编码/封装兼容性更好，seek 更稳；导出仍走 ffmpeg，二者解耦。
  VideoPlayerController? _videoController;
  Timer? _poll;
  bool _prepared = false;
  bool _playing = false;
  bool _dragging = false;
  bool _seekInFlight = false;
  int? _pendingSeekMs;
  int _lastScrubSeekMs = 0;
  int? _dragTrimEdge;
  int _playerMs = 0;
  int _playerDurationMs = 0;
  String? _playerError;
  List<String> _frames = const [];

  /// 底部弹层（对齐 / HUD / 导出）在父级 setState 后需要刷新自身。
  VoidCallback? _sheetRefresh;

  HudStyle _style = HudStyle.race;
  bool _showSpeed = true;
  bool _showLap = true;
  bool _showG = true;

  /// 导出视频里是否叠加 G 值圆环（与数字 G 值独立）。
  bool _showGCircle = false;
  bool _showLean = false;
  bool _showBrand = true;
  bool _exporting = false;

  // ---- v1.6.0：手机内直接烧录（FFmpegKit）----
  bool _burning = false;
  double _burnProgress = 0;
  String _burnEncoder = '';
  String? _burnOutput;
  String? _burnError;
  int? _burnSessionId;

  /// 烧录输出高度档：null = 原画不缩放；1080 = 长边压到 1080p。
  int? _burnHeight = 1080;

  // ---- 多机位画中画 ----
  /// 画中画副视角段序号（null = 未启用画中画）。主视角是当前 [_segment]。
  int? _pipSegment;

  /// 画中画停靠角与大小。
  PipCorner _pipCorner = PipCorner.bottomRight;
  double _pipSizeRatio = 0.32;

  /// 兼容旧的按圈导出入口；自由裁切使用下面的视频时间（ms）。
  int? _trimLap;
  int? _trimStartVideoMs;
  int? _trimEndVideoMs;

  /// 当前时间轴选中的圈（null = 未选，时间轴显示全片）。
  int? _activeLap;

  /// 倾角只对摩托有意义：非摩托行程即便勾了也不输出。
  bool get _leanEnabled => _showLean && trip.mode == TripMode.moto;

  Trip get trip => _trip;

  List<String> get _videos => trip.videoPaths;

  /// v1.7.x：空态下从相册选一段视频关联到本行程，成功后刷新列表，
  /// 直接留在编辑页继续对齐 / HUD / 烧录。
  Future<void> _importVideo() async {
    final picked = await Navigator.of(context).push<VideoPickResult>(
      DtPageRoute(builder: (_) => const VideoGalleryPage()),
    );
    if (picked == null || !mounted) return;
    try {
      final linked = await linkVideoToTrip(
        widget.store,
        trip: _trip,
        videoPath: picked.path,
        createdMs: picked.createdMs,
      );
      if (linked != null && mounted) {
        setState(() {
          _trip = linked.trip;
          final i = linked.trip.videoPaths.indexOf(linked.path);
          _segment = i >= 0 ? i : linked.trip.videoPaths.length - 1;
          _manualOffsetMs = 0;
          _scrubMs = 0;
          _playerMs = 0;
          _frames = const [];
          _trimStartVideoMs = null;
          _trimEndVideoMs = null;
          _trimLap = null;
          _activeLap = null;
        });
        _loadFrames();
        _prepareCurrent();
      }
    } catch (e) {
      if (mounted) showAppNotice(context, '$e', AppNoticeKind.error);
    }
  }

  int get _durationMs {
    final d = trip.endMs - trip.startMs;
    return d <= 0 ? 0 : d;
  }

  /// 自动对齐：优先用文件名里的开录时间戳（trip_<epoch>.mp4），
  /// 与行程开始时间之差即偏移；没有可解析时间戳就是 0（首帧对齐）。
  int _autoOffset(String path) {
    final base = path.split('/').last;
    final m = RegExp(r'trip_(\d+)\.mp4$').firstMatch(base);
    final fileMs = m == null ? null : int.tryParse(m.group(1)!);
    if (fileMs == null) return 0;
    final off = fileMs - trip.startMs;
    // 超过 10 分钟的偏移多半是文件名不是开录时间，按 0 处理并在页面提示。
    return off.abs() <= 10 * 60 * 1000 ? off : 0;
  }

  String get _currentPath {
    if (_videos.isEmpty) return '';
    final i = _segment < 0
        ? 0
        : (_segment >= _videos.length ? _videos.length - 1 : _segment);
    final path = _videos[i];
    if (File(path).existsSync()) return path;
    // 历史关联里的文件被移动 / 重命名后，回落到列表里第一个真实存在的
    // 文件，避免预览区只剩一个空框；全都缺失时仍返回原路径，
    // 由预览区给出“文件不存在，请重新导入”的明确提示。
    for (final p in _videos) {
      if (File(p).existsSync()) return p;
    }
    return path;
  }

  int get _offsetMs => _autoOffset(_currentPath) + _manualOffsetMs;

  /// 播放头对应的行程时间。
  int get _tripMs => trip.startMs + _offsetMs + _scrubMs;

  List<Lap> get _laps => _lapCache;

  List<Lap> _readLaps() {
    final list = <Lap>[];
    for (final j in trip.lapsJson) {
      try {
        list.add(Lap.fromJson(j));
      } catch (_) {
        // 旧数据字段缺失时跳过，不让 HUD 页面打不开。
      }
    }
    list.sort((a, b) => a.startMs.compareTo(b.startMs));
    return List.unmodifiable(list);
  }

  TrackPoint? _pointAt(int tripMs) {
    final pts = trip.points;
    if (pts.isEmpty) return null;
    var lo = 0, hi = pts.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      if (pts[mid].timeMs < tripMs) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    final i = lo < 0 ? 0 : (lo >= pts.length ? pts.length - 1 : lo);
    return pts[i];
  }

  void _prepareTrackShape() {
    final pts = trip.points;
    if (pts.length < 2) {
      _trackShape = const [];
      return;
    }
    _trackMinLat = pts.first.lat;
    _trackMaxLat = pts.first.lat;
    _trackMinLon = pts.first.lon;
    _trackMaxLon = pts.first.lon;
    for (final p in pts) {
      _trackMinLat = math.min(_trackMinLat, p.lat);
      _trackMaxLat = math.max(_trackMaxLat, p.lat);
      _trackMinLon = math.min(_trackMinLon, p.lon);
      _trackMaxLon = math.max(_trackMaxLon, p.lon);
    }
    final shape = <Offset>[];
    final step = math.max(1, (pts.length / 140).ceil());
    for (var i = 0; i < pts.length; i += step) {
      shape.add(_normalizedTrackPoint(pts[i]));
    }
    final last = _normalizedTrackPoint(pts.last);
    if (shape.isEmpty || shape.last != last) shape.add(last);
    _trackShape = List.unmodifiable(shape);
  }

  Offset _normalizedTrackPoint(TrackPoint? p) {
    if (p == null) return const Offset(0.5, 0.5);
    final lonSpan = math.max(1e-8, _trackMaxLon - _trackMinLon);
    final latSpan = math.max(1e-8, _trackMaxLat - _trackMinLat);
    return Offset(
      ((p.lon - _trackMinLon) / lonSpan).clamp(0.0, 1.0),
      (1 - (p.lat - _trackMinLat) / latSpan).clamp(0.0, 1.0),
    );
  }

  int get _exportStartTripMs {
    final custom = _trimStartVideoMs;
    if (custom != null) return trip.startMs + _offsetMs + custom;
    final laps = _laps;
    final n = _trimLap;
    if (n != null) {
      // 按圈号找（不按列表下标），兼容圈号与下标不一致的旧数据。
      for (final l in laps) {
        if (l.number == n) return l.startMs;
      }
    }
    return trip.startMs;
  }

  int get _exportEndTripMs {
    final custom = _trimEndVideoMs;
    if (custom != null) return trip.startMs + _offsetMs + custom;
    return trip.endMs;
  }

  /// 逐帧编辑步长。源帧率未由当前播放器接口暴露时按常见 30fps 吸附。
  int get _frameDurationMs => 33;

  int _snapFrame(int ms) {
    final dur = _videoDurationMs;
    final snapped = (ms / _frameDurationMs).round() * _frameDurationMs;
    return dur > 0 ? snapped.clamp(0, dur) : math.max(0, snapped);
  }

  String _fmtLap(int ms) {
    final total = ms.abs();
    final m = total ~/ 60000;
    final s = (total % 60000) / 1000;
    return m > 0
        ? '$m:${s.toStringAsFixed(2).padLeft(5, '0')}'
        : s.toStringAsFixed(2);
  }

  String _assTime(int ms) {
    final t = ms < 0 ? 0 : ms;
    final h = t ~/ 3600000;
    final m = (t % 3600000) ~/ 60000;
    final s = (t % 60000) ~/ 1000;
    final cs = (t % 1000) ~/ 10;
    return '$h:${m.toString().padLeft(2, '0')}:'
        '${s.toString().padLeft(2, '0')}.${cs.toString().padLeft(2, '0')}';
  }

  /// 当前时刻该显示的 HUD 文本（预览与 ASS 共用同一套取数逻辑）。
  _HudFrame _frameAt(int tripMs) {
    final p = _pointAt(tripMs);
    final speedKmh = (p == null ? 0.0 : p.speed * 3.6);
    final g = p == null ? 0.0 : p.combinedG;
    final lean = p == null ? 0.0 : p.roll;
    double? rpm;
    double? throttle;
    final obd = trip.obdSamples;
    if (obd.isNotEmpty) {
      var lo = 0, hi = obd.length - 1;
      while (lo <= hi) {
        final mid = (lo + hi) ~/ 2;
        final ms = (obd[mid]['t'] as num?)?.toInt() ?? 0;
        if (ms < tripMs) {
          lo = mid + 1;
        } else {
          hi = mid - 1;
        }
      }
      final i = lo.clamp(0, obd.length - 1);
      rpm = (obd[i]['rpm'] as num?)?.toDouble();
      throttle = (obd[i]['thr'] as num?)?.toDouble();
      if (throttle != null) throttle = throttle / 100;
    }
    double? brake;
    var pedalsEstimated = false;
    final pedals = _pedalTrace.samples;
    if (pedals.isNotEmpty) {
      var lo = 0, hi = pedals.length - 1;
      while (lo <= hi) {
        final mid = (lo + hi) ~/ 2;
        if (pedals[mid].timeMs < tripMs) {
          lo = mid + 1;
        } else {
          hi = mid - 1;
        }
      }
      final sample = pedals[lo.clamp(0, pedals.length - 1)];
      brake = sample.brake;
      throttle ??= sample.throttle;
      pedalsEstimated = true;
    }
    final laps = _laps;
    var lapNo = 0;
    var lapElapsed = 0;
    for (final l in laps) {
      if (tripMs >= l.startMs) {
        lapNo = l.number;
        lapElapsed = tripMs - l.startMs;
      }
    }
    return _HudFrame(
      speedKmh: speedKmh,
      g: g,
      longG: p?.longG ?? 0,
      latG: p?.latG ?? 0,
      lean: lean,
      lapNo: lapNo,
      lapElapsedMs: lapElapsed,
      tripElapsedMs: tripMs - trip.startMs,
      rpm: rpm,
      brake: brake,
      throttle: throttle,
      pedalsEstimated: pedalsEstimated,
      trackPosition: _normalizedTrackPoint(p),
    );
  }

  /// 生成 ASS：PlayRes 384×216（16:9），libass 会按输出分辨率等比放大。
  /// 10Hz 采样，每帧一条 Dialogue（中间用 \pos 定位两块文本）。
  String _buildAss() {
    final start = _exportStartTripMs;
    final end = _exportEndTripMs;
    final b = StringBuffer();
    b.writeln('[Script Info]');
    b.writeln('ScriptType: v4.00+');
    b.writeln('PlayResX: 384');
    b.writeln('PlayResY: 216');
    b.writeln('WrapStyle: 2');
    b.writeln('ScaledBorderAndShadow: yes');
    b.writeln();
    b.writeln('[V4+ Styles]');
    b.writeln(
      'Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, '
      'OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, '
      'ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, '
      'Alignment, MarginL, MarginR, MarginV, Encoding',
    );
    b.writeln(
      'Style: Big,Arial,52,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,'
      '-1,0,0,0,100,100,0,0,3,2,1,7,0,0,0,1',
    );
    b.writeln(
      'Style: Small,Arial,19,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,'
      '0,0,0,0,100,100,0,0,3,1,0,7,0,0,0,1',
    );
    b.writeln(
      'Style: Brand,Arial,13,&H00B4B4B4,&H000000FF,&H00000000,&H80000000,'
      '-1,0,0,0,100,100,1,0,3,1,0,9,0,0,0,1',
    );
    // 圆环只用矢量绘制（\p1），字号/描边不参与显示。
    b.writeln(
      'Style: Circle,Arial,10,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,'
      '0,0,0,0,100,100,0,0,1,0,0,5,0,0,0,1',
    );
    b.writeln();
    b.writeln('[Events]');
    b.writeln(
      'Format: Layer, Start, End, Style, Name, MarginL, MarginR, '
      'MarginV, Effect, Text',
    );

    const stepMs = 100;
    final drawGCircle = _showGCircle && _style != HudStyle.minimal;
    if (drawGCircle) {
      // 圆环本体整段只画一次；点每帧单独画，避免整段重绘。
      b.writeln(
        'Dialogue: 0,${_assTime(0)},${_assTime(end - start)},Circle,,0,0,0,,'
        r'{\an5\pos(60,110)\p1\bord0\1c&HFFFFFF&\alpha&H72&}'
        '$_assCircleRing',
      );
    }
    var t = start;
    while (t < end) {
      final f = _frameAt(t);
      final text = _assLine(f);
      final s = _assTime(t - start);
      final e = _assTime(math.min(t + stepMs, end) - start);
      if (text.isNotEmpty) {
        b.writeln('Dialogue: 0,$s,$e,Small,,0,0,0,,$text');
      }
      if (drawGCircle) {
        final x = 60 + _assClampG(f.latG) * 20;
        final y = 110 - _assClampG(f.longG) * 20;
        b.writeln(
          'Dialogue: 1,$s,$e,Circle,,0,0,0,,'
          '{\\an5\\pos(${x.toStringAsFixed(1)},${y.toStringAsFixed(1)})'
          '\\p1\\bord0\\1c&HFFFFFF&}$_assCircleDot',
        );
      }
      t += stepMs;
    }
    return b.toString();
  }

  static const String _assCircleDot =
      r'm 0 -3.5 b 1.93 -3.5 3.5 -1.93 3.5 0 b 3.5 1.93 1.93 3.5 0 3.5 '
      r'b -1.93 3.5 -3.5 1.93 -3.5 0 b -3.5 -1.93 -1.93 -3.5 0 -3.5';

  /// 外圈顺时针 + 内圈逆时针：nonzero 填充得到空心圆环，再带一组淡十字线。
  static const String _assCircleRing =
      r'm 0 -24 b 13.25 -24 24 -13.25 24 0 b 24 13.25 13.25 24 0 24 '
      r'b -13.25 24 -24 13.25 -24 0 b -24 -13.25 -13.25 -24 0 -24 '
      r'm 0 -22.5 b -12.4 -22.5 -22.5 -12.4 -22.5 0 b -22.5 12.4 -12.4 22.5 0 22.5 '
      r'b 12.4 22.5 22.5 12.4 22.5 0 b 22.5 -12.4 12.4 -22.5 0 -22.5 '
      r'm -24 -0.4 l 24 -0.4 24 0.4 -24 0.4 '
      r'm -0.4 -24 l 0.4 -24 0.4 24 -0.4 24';

  static double _assClampG(double v) => v.clamp(-1.0, 1.0);

  String _assLine(_HudFrame f) {
    final parts = <String>[];
    final minimal = _style == HudStyle.minimal;
    final estimated = f.pedalsEstimated ? '*' : '';
    if (_showBrand) {
      parts.add(r'{\an9\pos(376,8)\fs12}驰迹 DriveTrack');
    }
    if (!minimal && _trackShape.length > 1) {
      parts.add(_assTrack(f));
    }
    if (_showLap) {
      final lap = f.lapNo > 0
          ? 'L${f.lapNo.toString().padLeft(2, '0')}  ${_fmtLap(f.lapElapsedMs)}'
          : '发车圈';
      parts.add(r'{\an1\pos(14,162)\fs12}' + lap);
    }
    if (_showSpeed) {
      parts.add(
        r'{\an1\pos(12,207)\fs38\b1}'
        '${f.speedKmh.toStringAsFixed(0)}'
        r'{\fs11\b0} km/h',
      );
    }
    if (!minimal) {
      parts.add(
        r'{\an1\pos(91,207)\fs9}档位 '
        r'{\fs20\b1}—',
      );
      parts.add(
        r'{\an1\pos(130,207)\fs9}转速 '
        '{\fs18\b1}${f.rpm == null ? '—' : f.rpm!.toStringAsFixed(0)}',
      );
      final brake = f.brake == null ? '—' : '${(f.brake! * 100).round()}%';
      final throttle = f.throttle == null
          ? '—'
          : '${(f.throttle! * 100).round()}%';
      parts.add(
        r'{\an1\pos(221,207)\fs10}刹车'
        '$estimated '
        r'{\fs16\b1}'
        '$brake',
      );
      parts.add(
        r'{\an1\pos(288,207)\fs10}油门'
        '$estimated '
        r'{\fs16\b1}'
        '$throttle',
      );
      if (_showG) {
        parts.add(
          r'{\an3\pos(370,158)\fs12}G '
                  r'{\fs24\b1}' +
              f.g.toStringAsFixed(2),
        );
      }
    }
    if (_leanEnabled) {
      parts.add(
        r'{\an3\pos(370,181)\fs12}倾角 '
        '{\fs18\b1}${f.lean.toStringAsFixed(0)}°',
      );
    }
    return parts.join();
  }

  String _assTrack(_HudFrame f) {
    const width = 62.0, height = 82.0;
    final commands = <String>[];
    for (var i = 0; i < _trackShape.length; i++) {
      final p = _trackShape[i];
      final x = (p.dx * width).toStringAsFixed(1);
      final y = (p.dy * height).toStringAsFixed(1);
      commands.add('${i == 0 ? 'm' : 'l'} $x $y');
    }
    var nearest = 0;
    var nearestDistance = double.infinity;
    for (var i = 0; i < _trackShape.length; i++) {
      final d = (_trackShape[i] - f.trackPosition).distanceSquared;
      if (d < nearestDistance) {
        nearestDistance = d;
        nearest = i;
      }
    }
    final driven = <String>[];
    for (var i = 0; i <= nearest; i++) {
      final p = _trackShape[i];
      final x = (p.dx * width).toStringAsFixed(1);
      final y = (p.dy * height).toStringAsFixed(1);
      driven.add('${i == 0 ? 'm' : 'l'} $x $y');
    }
    final cx = f.trackPosition.dx * width;
    final cy = f.trackPosition.dy * height;
    driven.add('l ${cx.toStringAsFixed(1)} ${cy.toStringAsFixed(1)}');
    final dot =
        'm ${(cx - 3).toStringAsFixed(1)} ${cy.toStringAsFixed(1)} '
        'l ${cx.toStringAsFixed(1)} ${(cy - 3).toStringAsFixed(1)} '
        '${(cx + 3).toStringAsFixed(1)} ${cy.toStringAsFixed(1)} '
        '${cx.toStringAsFixed(1)} ${(cy + 3).toStringAsFixed(1)} '
        '${(cx - 3).toStringAsFixed(1)} ${cy.toStringAsFixed(1)}';
    final accent = _assColor(Theme.of(context).colorScheme.primary);
    return r'{\an7\pos(308,40)\p1\1a&HFF\3c&H00A0A0A0\bord1\shad0}'
        '${commands.join(' ')}'
        r'{\p0}'
        r'{\an7\pos(308,40)\p1\1a&HFF\3c'
        '$accent'
        r'\bord1.2\shad0}'
        '${driven.join(' ')}'
        r'{\p0}'
        r'{\an7\pos(308,40)\p1\1c'
        '$accent'
        r'\3a&HFF\bord0\shad0}'
        '$dot'
        r'{\p0}';
  }

  String _assColor(Color color) {
    final v = color.toARGB32();
    String hex(int n) => n.toRadixString(16).padLeft(2, '0').toUpperCase();
    return '&H00${hex(v & 0xFF)}${hex((v >> 8) & 0xFF)}${hex((v >> 16) & 0xFF)}';
  }

  String _buildJson() {
    final start = _exportStartTripMs;
    final end = _exportEndTripMs;
    final rows = <Map<String, dynamic>>[];
    const stepMs = 100;
    var t = start;
    while (t < end) {
      final f = _frameAt(t);
      rows.add({
        'tMs': t - start,
        'tripMs': t,
        'speedKmh': double.parse(f.speedKmh.toStringAsFixed(2)),
        'g': double.parse(f.g.toStringAsFixed(3)),
        'longG': double.parse(f.longG.toStringAsFixed(3)),
        'latG': double.parse(f.latG.toStringAsFixed(3)),
        'leanDeg': double.parse(f.lean.toStringAsFixed(2)),
        'lap': f.lapNo,
        'lapMs': f.lapElapsedMs,
        'gear': null,
        'rpm': f.rpm == null ? null : double.parse(f.rpm!.toStringAsFixed(0)),
        'brake': f.brake == null
            ? null
            : double.parse(f.brake!.toStringAsFixed(3)),
        'throttle': f.throttle == null
            ? null
            : double.parse(f.throttle!.toStringAsFixed(3)),
        'pedalsEstimated': f.pedalsEstimated,
      });
      t += stepMs;
    }
    return const JsonEncoder.withIndent(' ').convert({
      'schema': 'drivetrack.hud.track/1',
      'tripId': trip.id,
      'mode': trip.mode.name,
      'video': _currentPath,
      'offsetMs': _offsetMs,
      'exportStartTripMs': start,
      'samples': rows,
    });
  }

  String _buildReadme(String videoName) {
    final base = 'hud_${trip.id}';
    return '驰迹 DriveTrack · 视频 HUD 合成说明\n'
        '================================\n\n'
        '1) 本包内容\n'
        '   - $base.ass    HUD 字幕轨（ASS，10Hz，PlayRes 384x216）\n'
        '   - $base.json   HUD 数据轨（给后期 / 电脑端复用）\n'
        '   - $videoName   原视频（未改动）\n\n'
        '2) 一条命令烧录 HUD（需电脑装好 ffmpeg）\n'
        '   ffmpeg -i "$videoName" -vf "ass=$base.ass" '
        '-c:v libx264 -crf 20 -preset medium -c:a copy "$base-HUD.mp4"\n\n'
        '3) 对齐参数（本页导出时采用的值）\n'
        '   视频相对行程开始偏移：$_offsetMs ms\n'
        '   导出起点：${_trimLap == null ? '行程开始' : '第 $_trimLap 圈起点'}\n\n'
        '4) 说明\n'
        '   - App 内不做重编码，HUD 以字幕轨形式给出，4K 素材不会被压缩。\n'
        '   - 字幕时间已从导出起点归零，烧录后与视频开头对齐。\n'
        '   - 若视频比数据长，尾部没有 HUD 属正常（数据已结束）。\n';
  }

  // -------------------------------------------------------------------
  // v1.6.0：手机内直接烧录（FFmpegKit）
  // -------------------------------------------------------------------

  /// 烧录起点在视频里的位置（ms）：导出起点相对视频开头的偏移。
  int get _burnStartVideoMs => _exportStartTripMs - (trip.startMs + _offsetMs);

  /// 选视频编码器：_video 是 LGPL 构建（没有 x264），优先用硬件 MediaCodec，
  /// 再回落内置 mpeg4。探测失败时先按硬件编码试，失败后自动回落 mpeg4。
  Future<String> _pickEncoder() async {
    final set = await _availableEncoders();
    if (set.isEmpty) return 'h264_mediacodec';
    if (set.contains('h264_mediacodec')) return 'h264_mediacodec';
    if (set.contains('libx264')) return 'libx264';
    if (set.contains('libopenh264')) return 'libopenh264';
    return 'mpeg4';
  }

  /// 跑一次 `ffmpeg -encoders` 取可用编码器名（这个 fork 没有
  /// getSupportedEncoders，只能读日志）。
  Future<Set<String>> _availableEncoders() async {
    try {
      final session = await FFmpegKit.execute('-hide_banner -encoders');
      final out = await session.getOutput() ?? '';
      final set = <String>{};
      final re = RegExp(r'^\s*[VAS][A-Z.]{5}\s+(\S+)');
      for (final line in out.split('\n')) {
        final m = re.firstMatch(line);
        if (m != null) set.add(m.group(1)!);
      }
      return set;
    } catch (_) {
      return const <String>{};
    }
  }

  /// ffmpeg 滤镜串里的路径转义：反斜杠 / 冒号 / 单引号不转义会把滤镜串截断。
  String _filterPath(String p) =>
      p.replaceAll(r'\', r'\\').replaceAll(':', r'\:').replaceAll("'", r"\'");

  /// 视频滤镜：可选缩放（横屏压高、竖屏压宽，另一侧 -2 取偶数）+ 烧 ASS。
  String _burnVideoFilter(String assPath) {
    final parts = <String>[];
    final h = _burnHeight;
    if (h != null) {
      parts.add("scale='if(gte(iw,ih),-2,$h)':'if(gte(iw,ih),$h,-2)'");
    }
    parts.add('ass=${_filterPath(assPath)}');
    return parts.join(',');
  }

  /// 编码参数按编码器分派：mediacodec 不吃 crf/pix_fmt，只能给码率。
  List<String> _encoderArgs(String enc) {
    final h = _burnHeight ?? 2160;
    final bitrate = h >= 2000
        ? '24M'
        : h >= 1080
        ? '12M'
        : '6M';
    return switch (enc) {
      'h264_mediacodec' => ['-c:v', 'h264_mediacodec', '-b:v', bitrate],
      'libx264' => [
        '-c:v',
        'libx264',
        '-preset',
        'veryfast',
        '-crf',
        '21',
        '-pix_fmt',
        'yuv420p',
      ],
      'libopenh264' => [
        '-c:v',
        'libopenh264',
        '-b:v',
        bitrate,
        '-pix_fmt',
        'yuv420p',
      ],
      _ => ['-c:v', 'mpeg4', '-q:v', '3', '-pix_fmt', 'yuv420p'],
    };
  }

  String _quoteArg(String s) =>
      s.contains(RegExp(r'[\s"]')) ? '"${s.replaceAll('"', r'\"')}"' : s;

  /// 视频时长（ms）：只用作进度分母；探测失败用行程时长兜底。
  Future<int> _probeDurationMs(String src) async {
    try {
      final session = await FFprobeKit.getMediaInformation(src);
      final info = session.getMediaInformation();
      final d = info?.getDuration();
      final sec = d == null ? null : double.tryParse(d);
      if (sec != null && sec > 0) return (sec * 1000).round();
    } catch (_) {
      // 探测失败不影响烧录，进度按行程时长估算。
    }
    return _durationMs;
  }

  /// 取日志末尾几行做错误提示，避免把几千行 ffmpeg 输出甩给用户。
  String _tail(String? out) {
    if (out == null || out.trim().isEmpty) return '未知错误（编码器没有返回日志）';
    final lines = out
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final last = lines.length <= 4 ? lines : lines.sublist(lines.length - 4);
    final text = last.join(' / ');
    return text.length > 220 ? '${text.substring(0, 220)}…' : text;
  }

  Future<void> _burnInApp() async {
    if (_burning) return;
    final src = _currentPath;
    if (src.isEmpty) {
      showAppNotice(context, '这条行程没有关联视频，先连接运动相机再记录。', AppNoticeKind.warning);
      return;
    }
    setState(() {
      _burning = true;
      _burnProgress = 0;
      _burnOutput = null;
      _burnError = null;
      _burnEncoder = '';
    });
    _sheetRefresh?.call();
    try {
      final dir = await Native.getCacheDir();
      final base = 'hud_${trip.id}';
      final assPath = '$dir/$base.ass';
      // 与预览、三件套共用同一份 ASS，保证所见即所得。
      await File(assPath).writeAsString(_buildAss());
      final outPath = '$dir/$base-HUD.mp4';
      final totalMs = await _probeDurationMs(src);
      final primary = await _pickEncoder();
      // 个别机型的硬件编码器不可用：主编码器失败时自动再试一次 mpeg4。
      final attempts = primary == 'mpeg4'
          ? <String>['mpeg4']
          : <String>[primary, 'mpeg4'];
      for (final enc in attempts) {
        final r = await _runBurnSession(
          enc: enc,
          src: src,
          assPath: assPath,
          outPath: outPath,
          totalMs: totalMs,
        );
        if (r != false || !mounted) return;
        // 失败：清掉错误与进度，进入下一次尝试（UI 仍停在“烧录中”）。
        setState(() {
          _burnError = null;
          _burnProgress = 0;
        });
        _sheetRefresh?.call();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _burning = false;
          _burnError = '$e';
        });
        _sheetRefresh?.call();
        showAppNotice(context, '烧录异常：$e', AppNoticeKind.error);
      }
    }
  }

  /// 跑一次烧录会话：成功 true / 失败 false / 取消 null。
  Future<bool?> _runBurnSession({
    required String enc,
    required String src,
    required String assPath,
    required String outPath,
    required int totalMs,
  }) async {
    final startMs = _burnStartVideoMs;
    final endMs = _exportEndTripMs - (trip.startMs + _offsetMs);
    final args = <String>[
      '-y',
      // 自由裁切与按圈导出共用同一视频时间轴。
      if (startMs > 0) ...['-ss', (startMs / 1000).toStringAsFixed(3)],
      '-i',
      src,
      if (endMs > startMs) ...[
        '-t',
        ((endMs - startMs) / 1000).toStringAsFixed(3),
      ],
      '-vf',
      _burnVideoFilter(assPath),
      ..._encoderArgs(enc),
      '-c:a',
      'aac',
      '-b:a',
      '192k',
      '-movflags',
      '+faststart',
      outPath,
    ];
    final cmd = args.map(_quoteArg).join(' ');
    final done = Completer<bool?>();
    if (mounted) {
      setState(() {
        _burning = true;
        _burnEncoder = enc;
      });
      _sheetRefresh?.call();
    }
    final session = await FFmpegKit.executeAsync(
      cmd,
      (Session s) async {
        final code = await s.getReturnCode();
        if (ReturnCode.isSuccess(code)) {
          if (mounted) {
            setState(() {
              _burning = false;
              _burnProgress = 1;
              _burnOutput = outPath;
            });
            _sheetRefresh?.call();
          }
          if (!done.isCompleted) done.complete(true);
        } else if (ReturnCode.isCancel(code)) {
          if (mounted) {
            setState(() {
              _burning = false;
              _burnProgress = 0;
            });
            _sheetRefresh?.call();
            showAppNotice(context, '已取消烧录。', AppNoticeKind.info);
          }
          if (!done.isCompleted) done.complete(null);
        } else {
          final out = await s.getOutput();
          // 把完整 ffmpeg 输出写入缓存文件，方便下次定位根因。
          try {
            final dir = await Native.getCacheDir();
            await File('$dir/hud_burn_error.txt').writeAsString(
              '=== FFmpeg command ===\n$cmd\n\n'
              '=== Full output ===\n$out',
            );
          } catch (_) {}
          if (mounted) {
            setState(() {
              _burning = false;
              _burnError = _tail(out);
            });
            _sheetRefresh?.call();
            showAppNotice(context, '烧录失败：${_tail(out)}', AppNoticeKind.error);
          }
          if (!done.isCompleted) done.complete(false);
        }
      },
      null,
      (Statistics st) {
        if (!mounted || totalMs <= 0) return;
        final outputEndMs = endMs > startMs ? endMs : totalMs;
        final span = outputEndMs - math.max(0, startMs);
        if (span <= 0) return;
        final p = (st.getTime() / span).clamp(0.0, 0.99);
        setState(() => _burnProgress = p.toDouble());
        _sheetRefresh?.call();
      },
    );
    if (mounted) {
      setState(() => _burnSessionId = session.getSessionId());
    }
    return done.future;
  }

  void _cancelBurn() {
    final id = _burnSessionId;
    if (id != null) FFmpegKit.cancel(id);
  }

  /// 多机位画中画成片：主视角 = 当前段，副视角 = [_pipSegment]。
  ///
  /// 两路按 trip_<ms> 文件名算出的行程时间轴 offset 对齐，导出窗口用
  /// 现有自由裁切/按圈裁切的结果。副视角开录晚于导出起点时拒绝并提示，
  /// 绝不编造对齐。命令构造见 video_pip_export.dart（纯函数、已单测）。
  Future<void> _burnPipInApp() async {
    if (_burning) return;
    if (_videos.length < 2) {
      // 段数不足时忽略残留的画中画选择，回落普通单路烧录。
      return _burnInApp();
    }
    final pipIndex = _pipSegment;
    if (pipIndex == null) {
      if (mounted) {
        showAppNotice(context, '请先选择副视角', AppNoticeKind.info);
      }
      return;
    }
    final spans = videoSegmentSpans(trip);
    if (_segment >= spans.length || pipIndex >= spans.length) {
      if (mounted) {
        showAppNotice(context, '画中画时段不可用', AppNoticeKind.warning);
      }
      return;
    }
    final mainSpan = spans[_segment];
    final pipSpan = spans[pipIndex];
    // 导出起止已是行程绝对时间（含当前段手动 offset），直接用。
    final startTrip = _exportStartTripMs;
    final endTrip = _exportEndTripMs;
    final layout = PipLayout(corner: _pipCorner, sizeRatio: _pipSizeRatio);
    final longEdge = _burnHeight ?? 1080;

    // A：把主/副两段各自的相机绝对 UTC 统一到行程时间轴。
    // 探测失败一律返回 null，模块自动回退文件名基准，绝不编造同步。
    // 主段开录文件名时间 = trip.startMs + 段偏移；副段同理。
    Directory? probeTmp;
    int? mainUtc, pipUtc;
    try {
      probeTmp = await Directory.systemTemp.createTemp('dt_pip_tb');
      final mainFileMs = trip.startMs + mainSpan.offsetMs;
      final pipFileMs = trip.startMs + pipSpan.offsetMs;
      mainUtc = await _probeSegmentCameraUtc(
        videoPath: _videos[_segment],
        fileCreatedMs: mainFileMs,
        durationMs: mainSpan.lengthMs,
        tmp: probeTmp,
      );
      pipUtc = await _probeSegmentCameraUtc(
        videoPath: _videos[pipIndex],
        fileCreatedMs: pipFileMs,
        durationMs: pipSpan.lengthMs,
        tmp: probeTmp,
      );
    } catch (_) {
      // 探测异常不影响导出，按文件名基准继续。
    } finally {
      try {
        await probeTmp?.delete(recursive: true);
      } catch (_) {}
    }
    final tb = resolveMulticamTimebase(
      segments: [
        CameraTimebaseSegment(
          path: _videos[_segment],
          fileCreatedMs: trip.startMs + mainSpan.offsetMs,
          cameraStartUtcMs: mainUtc,
          index: mainSpan.index,
          utcSource: 'GoPro GPMD',
        ),
        CameraTimebaseSegment(
          path: _videos[pipIndex],
          fileCreatedMs: trip.startMs + pipSpan.offsetMs,
          cameraStartUtcMs: pipUtc,
          index: pipSpan.index,
          utcSource: 'GoPro GPMD',
        ),
      ],
      tripStartMs: trip.startMs,
      tripEndMs: trip.endMs,
    );
    if (tb.hasConflict && mounted) {
      showAppNotice(context, tb.note, AppNoticeKind.warning);
    }
    PipTrack _trackFor(ResolvedTimebase t) => PipTrack(
          path: t.path,
          offsetMs: t.offsetMs,
          estimated: t.isEstimated,
        );
    final plan = planPipExport(
      main: _trackFor(tb.tracks[0]),
      pip: _trackFor(tb.tracks[1]),
      startTripMs: startTrip,
      endTripMs: endTrip,
      layout: layout,
      outputLongEdge: longEdge,
    );
    if (plan == null) {
      if (mounted) {
        showAppNotice(
          context,
          '副视角未覆盖该时间段，无法对齐画中画。请重选副视角或调整导出范围。',
          AppNoticeKind.warning,
        );
      }
      return;
    }

    if (mounted) {
      setState(() {
        _burning = true;
        _burnProgress = 0;
        _burnOutput = null;
        _burnError = null;
        _burnEncoder = '';
      });
      _sheetRefresh?.call();
    }
    try {
      // 与单路烧录共用 ASS，保证 HUD 内容一致。
      final dir = await Native.getCacheDir();
      final base = 'pip_${trip.id}';
      final assPath = '$dir/$base.ass';
      // _buildAss 的 ASS 时间轴已按导出起点归零，画中画直接复用同一份。
      await File(assPath).writeAsString(_buildAss());
      final outPath = '$dir/$base-HUD.mp4';

      // overlay 输出 [out] 后再接 ass 滤镜，得到 [hud] 作为最终视频流。
      final filterWithAss = '${plan.overlayFilter};[out]ass=${_filterPath(assPath)}[hud]';
      final primary = await _pickEncoder();
      final attempts = primary == 'mpeg4'
          ? <String>['mpeg4']
          : <String>[primary, 'mpeg4'];

      for (final enc in attempts) {
        if (!mounted) return;
        setState(() {
          _burning = true;
          _burnEncoder = enc;
          _burnProgress = 0;
          _burnError = null;
        });
        _sheetRefresh?.call();
        // 两路输入各自 -ss seek，filter_complex 做缩放+叠加+HUD，
        // -map 显式取 [hud]（有多路 filter 输出时必须指定）。
        final args = <String>[
          '-y',
          '-ss',
          (plan.mainSeekMs / 1000).toStringAsFixed(3),
          '-i',
          plan.mainPath,
          '-ss',
          (plan.pipSeekMs / 1000).toStringAsFixed(3),
          '-i',
          plan.pipPath,
          '-t',
          (plan.durationMs / 1000).toStringAsFixed(3),
          '-filter_complex',
          filterWithAss,
          '-map',
          '[hud]',
          ..._encoderArgs(enc),
          '-c:a',
          'aac',
          '-b:a',
          '192k',
          '-movflags',
          '+faststart',
          outPath,
        ];
        final cmd = args.map(_quoteArg).join(' ');
        final ok = await _runPipCommand(cmd, outPath, plan.durationMs, enc);
        if (ok == true) return;
        if (ok == null) return; // 用户取消
        // ok == false：试下一个编码器
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _burning = false;
          _burnError = '$e';
        });
        _sheetRefresh?.call();
        showAppNotice(context, '画中画烧录异常：$e', AppNoticeKind.error);
      }
    }
  }

  /// 跑一次画中画烧录会话：成功 true / 失败 false / 取消 null。
  Future<bool?> _runPipCommand(String cmd, String outPath, int durationMs, String enc) async {
    final done = Completer<bool?>();
    final session = await FFmpegKit.executeAsync(
      cmd,
      (Session s) async {
        final code = await s.getReturnCode();
        if (ReturnCode.isSuccess(code)) {
          if (mounted) {
            setState(() {
              _burning = false;
              _burnProgress = 1;
              _burnOutput = outPath;
            });
            _sheetRefresh?.call();
          }
          if (!done.isCompleted) done.complete(true);
        } else if (ReturnCode.isCancel(code)) {
          if (mounted) {
            setState(() {
              _burning = false;
              _burnProgress = 0;
            });
            _sheetRefresh?.call();
            showAppNotice(context, '已取消烧录。', AppNoticeKind.info);
          }
          if (!done.isCompleted) done.complete(null);
        } else {
          final out = await s.getOutput();
          try {
            final dir = await Native.getCacheDir();
            await File('$dir/pip_burn_error.txt').writeAsString(
              '=== FFmpeg command ===\n$cmd\n\n=== Full output ===\n$out',
            );
          } catch (_) {}
          if (mounted) {
            setState(() {
              _burning = false;
              _burnError = _tail(out);
            });
            _sheetRefresh?.call();
          }
          if (!done.isCompleted) done.complete(false);
        }
      },
      null,
      (Statistics st) {
        if (!mounted || durationMs <= 0) return;
        final p = (st.getTime() / durationMs).clamp(0.0, 0.99);
        setState(() => _burnProgress = p.toDouble());
        _sheetRefresh?.call();
      },
    );
    if (mounted) {
      setState(() => _burnSessionId = session.getSessionId());
    }
    return done.future;
  }

  Future<void> _shareBurn() async {
    final p = _burnOutput;
    if (p == null) return;
    try {
      await Native.shareFiles([p], 'video/mp4', '驰迹 HUD 成片');
    } catch (e) {
      if (mounted) showAppNotice(context, '分享失败：$e', AppNoticeKind.error);
    }
  }

  /// v1.8.7：发布到动态。三步：
  /// 1) 本机标记公开（动态页立即显示）；
  /// 2) 排队上传云端公开桶（其他测试用户可见；未登录/未配置不影响本机发布）；
  /// 3) 弹出系统分享面板分享 HUD 成片（有烧录成片时），可发微信等。
  Future<void> _publishToFeed() async {
    final s = S.of(context);
    final updated = await widget.store.updateTripSocial(
      _trip.id,
      isPublic: true,
    );
    if (!mounted) return;
    if (updated == null) {
      showAppNotice(context, '发布失败：找不到这条行程。', AppNoticeKind.error);
      return;
    }
    setState(() => _trip = updated);

    // 2) 上传云端公开流。失败只提示，不回滚本机公开状态。
    String cloudMsg = '';
    final svc = CloudService.instance;
    if (svc.isConfigured && svc.currentUserId != null) {
      final r = await svc.enqueueUpload(updated);
      cloudMsg = r.ok
          ? ''
          : ' · ${s.t('云端同步待重试', 'Cloud sync pending')}';
    } else {
      cloudMsg = ' · ${s.t('未登录云端', 'Not signed in to cloud')}';
    }
    if (!mounted) return;
    showAppNotice(
      context,
      '${s.t('已发布到动态', 'Published to Feed')}$cloudMsg',
      cloudMsg.isEmpty ? AppNoticeKind.success : AppNoticeKind.warning,
    );

    // 3) 系统分享：优先分享烧录成片，其次原视频文件；都没有就跳过。
    final sharePath = _burnOutput ??
        (_videos.isEmpty ? null : _videos.first);
    if (sharePath != null && File(sharePath).existsSync()) {
      try {
        await Native.shareFiles([sharePath], 'video/mp4', '驰迹 HUD 成片');
      } catch (_) {
        // 用户取消分享或系统无接收方都属正常，不再弹错盖掉发布成功提示。
      }
    }
  }

  Future<void> _export() async {
    if (_exporting) return;
    if (_videos.isEmpty) {
      showAppNotice(context, '这条行程没有关联视频，先连接运动相机再记录。', AppNoticeKind.warning);
      return;
    }
    setState(() => _exporting = true);
    try {
      final dir = await Native.getCacheDir();
      final base = 'hud_${trip.id}';
      final assPath = '$dir/$base.ass';
      final jsonPath = '$dir/$base.json';
      final readmePath = '$dir/${base}_说明.txt';
      await File(assPath).writeAsString(_buildAss());
      await File(jsonPath).writeAsString(_buildJson());
      await File(readmePath)
          .writeAsString(_buildReadme(_currentPath.split('/').last));
      await Native.shareFiles(
        [
          assPath,
          jsonPath,
          readmePath,
          if (_currentPath.isNotEmpty) _currentPath,
        ],
        'application/octet-stream',
        '驰迹 HUD 三件套：用说明里的 ffmpeg 命令烧进视频',
      );
      if (mounted) {
        showAppNotice(
          context,
          '已生成 HUD 字幕轨与数据轨，可分享到电脑合成。',
          AppNoticeKind.success,
        );
      }
    } catch (e) {
      if (mounted) {
        showAppNotice(context, '导出失败：$e', AppNoticeKind.error);
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// 导出自动高光合集：取 Top N 高光段，逐段裁剪后 ffmpeg concat 拼接。
  /// 每段自动加前 0.5s / 后 1.0s padding。
  Future<void> _exportHighlights() async {
    if (_highlights.isEmpty) {
      if (mounted) showAppNotice(context, '暂无高光可导出', AppNoticeKind.info);
      return;
    }
    if (_videos.isEmpty || !File(_currentPath).existsSync()) {
      if (mounted) showAppNotice(context, '未选择视频，无法导出', AppNoticeKind.error);
      return;
    }
    setState(() => _exporting = true);
    try {
      final dir = await Native.getCacheDir();
      final src = _currentPath;
      final now = DateTime.now().millisecondsSinceEpoch;
      final paddedRanges = HighlightDetector.paddedRanges(_highlights);

      // 每段先独立裁剪（stream copy 速度快）
      final clipPaths = <String>[];
      for (var i = 0; i < paddedRanges.length; i++) {
        final r = paddedRanges[i];
        // 转换到视频时间轴
        final startVideoMs = r.$1 - _trip.startMs - _offsetMs;
        final endVideoMs = r.$2 - _trip.startMs - _offsetMs;
        if (endVideoMs <= 0 || startVideoMs >= _videoDurationMs) continue;
        final s = startVideoMs.clamp(0, _videoDurationMs);
        final e = endVideoMs.clamp(0, _videoDurationMs);
        final outPath = '$dir/highlight_${now}_$i.mp4';
        final args = <String>[
          '-y',
          '-ss', (s / 1000).toStringAsFixed(3),
          '-i', src,
          '-t', ((e - s) / 1000).toStringAsFixed(3),
          '-c', 'copy',
          outPath,
        ];
        await _runFfmpeg(args);
        clipPaths.add(outPath);
      }

      if (clipPaths.isEmpty) {
        if (mounted) showAppNotice(context, '高光段不在视频范围内', AppNoticeKind.info);
        return;
      }

      // 用 concat demuxer 拼接
      final listPath = '$dir/highlight_${now}_list.txt';
      final listBuf = StringBuffer();
      for (final p in clipPaths) {
        listBuf.writeln("file '${p.replaceAll("'", "'\\''")}'");
      }
      await File(listPath).writeAsString(listBuf.toString());

      final outDir = await Native.getFilesDir();
      final finalPath = '$outDir/highlights_$now.mp4';
      final concatArgs = <String>[
        '-y',
        '-f', 'concat',
        '-safe', '0',
        '-i', listPath,
        '-c', 'copy',
        finalPath,
      ];
      await _runFfmpeg(concatArgs);

      if (mounted) {
        showAppNotice(
          context,
          '高光合集已生成：${clipPaths.length} 段高光',
          AppNoticeKind.success,
        );
        unawaited(Native.shareFiles([finalPath], 'video/mp4', 'DriveTrack 高光合集'));
      }
    } catch (e, st) {
      CrashLog.ignore(e, st);
      if (mounted) showAppNotice(context, '导出高光失败：$e', AppNoticeKind.error);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// 跑一次 ffmpeg 命令（封装，返回 stdout/stderr 文本）。
  Future<String> _runFfmpeg(List<String> args) async {
    final cmd = args.map(_quoteArg).join(' ');
    final session = await FFmpegKit.execute(cmd);
    final rc = await session.getReturnCode();
    if (ReturnCode.isSuccess(rc)) {
      return (await session.getOutput()) ?? '';
    }
    final fail = await session.getOutput();
    throw Exception('ffmpeg exit=$rc\n${fail ?? ''}');
  }

  // ---------------------------------------------------------------
  // v1.7.x 全新编辑页（参考 "Video Sync"）：
  // 顶栏（返回 / 视频同步 / 删除）→ 视频预览 + HUD 叠加 →
  // 调整画面对齐 / HUD 信息 → 时间轴（刻度 + 选区 + 游标 + 速度曲线
  // + 胶片条）→ 底部圈选择。导出/烧录收进"导出成片"弹层，
  // 原有 FFmpegKit 与三件套逻辑全部保留。
  // ---------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final laps = _laps;
    final best = _bestLap();
    final f = _frameAt(_tripMs);
    final hasVideo = _videos.isNotEmpty && File(_currentPath).existsSync();
    return Scaffold(
      backgroundColor: const Color(0xFF0B0B0C),
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _topBar(),
            Expanded(
              child: _videos.isEmpty
                  ? _emptyVideoState(accent)
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                      children: [
                        _preview(f, hasVideo, accent),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: _actionPill(
                                icon: Icons.center_focus_strong,
                                label: S
                                    .of(context)
                                    .t('调整画面对齐', 'Adjust video sync'),
                                onTap: _showSyncSheet,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: _actionPill(
                                icon: Icons.tune,
                                label: 'HUD 信息',
                                onTap: _showHudSheet,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (trip.points.isNotEmpty)
                          SizedBox(
                            height: 38,
                            child: OutlinedButton.icon(
                              onPressed: _autoAligning
                                  ? null
                                  : _autoAlignBySpeed,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white70,
                                side: BorderSide(
                                  color: accent.withValues(alpha: 0.45),
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              icon: _autoAligning
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.auto_fix_high, size: 16),
                              label: Text(
                                S
                                    .of(context)
                                    .t(
                                      '自动对齐（多源事件指纹）',
                                      'Auto sync (multi-source)',
                                    ),
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ),
                        const SizedBox(height: 6),
                        SizedBox(
                          height: 34,
                          child: OutlinedButton.icon(
                            onPressed: _cueScanning ? null : _scanVisualCues,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white70,
                              side: BorderSide(
                                color: accent.withValues(alpha: 0.35),
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            icon: _cueScanning
                                ? const SizedBox(
                                    width: 13,
                                    height: 13,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.visibility_outlined, size: 15),
                            label: Text(
                              S.of(context).t(
                                '画面线索提示（实验）',
                                'Visual cues (beta)',
                              ),
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                        _timeRow(accent),
                        _editorControls(accent),
                        const SizedBox(height: 2),
                        _timeline(accent),
                        const SizedBox(height: 14),
                        _curveBand(accent),
                        const SizedBox(height: 1),
                        _filmstrip(accent),
                        const SizedBox(height: 14),
                        SizedBox(
                          height: 46,
                          child: FilledButton.icon(
                            onPressed: _showExportSheet,
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF1B1B1E),
                              foregroundColor: Colors.white,
                              side: BorderSide(
                                color: accent.withValues(alpha: 0.75),
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(
                              Icons.movie_filter_outlined,
                              size: 18,
                            ),
                            label: Text(
                              '导出 HUD 成片',
                            ),
                          ),
                        ),
                        if (best != null) ...[
                          const SizedBox(height: 10),
                          SizedBox(
                            height: 46,
                            child: OutlinedButton.icon(
                              onPressed: _burning ? null : _exportBestLap,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: accent,
                                side: BorderSide(
                                  color: accent.withValues(alpha: 0.55),
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              icon: const Icon(
                                Icons.emoji_events_outlined,
                                size: 18,
                              ),
                              label: Text(
                                S
                                    .of(context)
                                    .t(
                                      '一键出最佳圈 · Lap${best.number} ${_fmtLap(best.durationMs)}',
                                      'Export best lap · Lap${best.number} ${_fmtLap(best.durationMs)}',
                                    ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Center(
                          child: Text(
                            _offsetMs == 0
                                ? S
                                      .of(context)
                                      .t(
                                        '已按开录时间自动对齐',
                                        'Auto-aligned by clip start time',
                                      )
                                : S
                                      .of(context)
                                      .t(
                                        '对齐偏移 ${_fmtOffset(_offsetMs)}',
                                        'Sync offset ${_fmtOffset(_offsetMs)}',
                                      ),
                            style: const TextStyle(
                              color: Colors.white38,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
            if (_videos.isNotEmpty) _lapBar(laps, accent),
          ],
        ),
      ),
    );
  }

  Widget _topBar() {
    final s = S.of(context);
    return SizedBox(
      height: 56,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned(
            left: 12,
            child: _circleButton(
              icon: Icons.arrow_back_ios_new,
              onTap: () => Navigator.of(context).maybePop(),
            ),
          ),
          Text(
            s.t('视频同步', 'Video Sync'),
            style: const TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
          Positioned(
            right: 12,
            child: _circleButton(
              icon: Icons.delete_outline,
              onTap: _deleteCurrentVideo,
            ),
          ),
        ],
      ),
    );
  }

  Widget _circleButton({required IconData icon, required VoidCallback onTap}) {
    return Material(
      color: const Color(0xFF1C1C1E),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 40,
          height: 40,
          child: Icon(icon, size: 19, color: Colors.white),
        ),
      ),
    );
  }

  Widget _emptyVideoState(Color accent) {
    final s = S.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: const Color(0xFF1A1A1C),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.videocam_off_outlined,
                size: 30,
                color: Colors.white54,
              ),
              const SizedBox(height: 10),
              Text(
                s.t('这条行程还没有关联视频', 'No video linked to this trip'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                s.t(
                  '从手机相册选择一段素材，关联后即可对齐画面、添加 HUD。',
                  'Pick a clip from your gallery, then sync it and add HUD.',
                ),
                style: const TextStyle(
                  color: Colors.white54,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: FilledButton.icon(
                  onPressed: _importVideo,
                  style: FilledButton.styleFrom(backgroundColor: accent),
                  icon: const Icon(Icons.video_library_outlined, size: 18),
                  label: Text(s.t('选择视频', 'Choose video')),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _preview(_HudFrame f, bool hasVideo, Color accent) {
    final s = S.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // v1.8.6：video_player（ExoPlayer 后端）替代原生 VideoView
            // 平台视图。控制器初始化前先显示下面的首帧缩略图兜底。
            if (hasVideo &&
                _videoController != null &&
                _videoController!.value.isInitialized &&
                _videoController!.value.size.width > 0)
              FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: _videoController!.value.size.width,
                  height: _videoController!.value.size.height,
                  child: VideoPlayer(_videoController!),
                ),
              )
            else if (!hasVideo)
              // 文件被移动 / 删除，或路径对不上：给明确文案与重新导入入口，
              // 不再只显示一个黑框让用户以为页面坏了。
              _MissingVideoPlaceholder(onRetry: () => _importVideo())
            else
              const _PreviewPlaceholder(),
            // 首帧缩略图兜底：原生首帧解码出来前（或非 Android 没有平台
            // 视图时）先盖一张抽帧缩略图，保证预览区立刻有内容，而不是
            // 一块纯灰 / 纯黑空框；无分圈行程也能直接看到画面。
            if (hasVideo && !_prepared && _frames.isNotEmpty)
              Builder(
                builder: (ctx) {
                  final f = _frames.first;
                  if (!File(f).existsSync()) return const SizedBox.shrink();
                  return Image.file(
                    File(f),
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  );
                },
              ),
            IgnorePointer(
              child: Stack(
                children: [
                  if (_showLap && _laps.isNotEmpty) _lapStack(),
                  _hudOverlay(f),
                ],
              ),
            ),
            if (_playerError != null)
              Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _playerError!,
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                  ),
                ),
              ),
            Positioned(
              top: 8,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    s.t('已导入视频', 'Imported Video'),
                    style: const TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 预览左上角的圈列表（参考图）：当前圈高亮，最多显示 5 行。
  Widget _lapStack() {
    final laps = _laps;
    final shown = laps.take(5).toList();
    return Positioned(
      left: 8,
      top: 8,
      child: Container(
        width: 92,
        padding: const EdgeInsets.symmetric(vertical: 3),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.42),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < shown.length; i++)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: _activeLap == shown[i].number
                      ? Theme.of(context).colorScheme.primary
                            .withValues(alpha: 0.30)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(3),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '${shown[i].number}',
                      style: const TextStyle(
                        fontSize: 8.5,
                        color: Colors.white70,
                      ),
                    ),
                    Text(
                      _fmtLap(shown[i].endMs - shown[i].startMs),
                      style: const TextStyle(
                        fontSize: 8.5,
                        color: Colors.white,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _actionPill({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Material(
      color: const Color(0xFF2C2C2E),
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: SizedBox(
          height: 38,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: Colors.white70),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _timeRow(Color accent) {
    final dur = _videoDurationMs;
    final pos = _posMs;
    return Row(
      children: [
        Text(
          '${_fmtClock(pos)}/${_fmtClock(dur)}',
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
        const Spacer(),
        IconButton(
          visualDensity: VisualDensity.compact,
          onPressed: _togglePlay,
          icon: Icon(
            _playing ? Icons.pause : Icons.play_arrow_rounded,
            size: 32,
            color: Colors.white,
          ),
        ),
        const Spacer(),
        IconButton(
          visualDensity: VisualDensity.compact,
          onPressed: _offsetHistory.isEmpty ? null : _undoOffset,
          icon: Icon(
            Icons.undo,
            size: 21,
            color: _offsetHistory.isEmpty ? Colors.white24 : Colors.white70,
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          onPressed: _redoStack.isEmpty ? null : _redoOffset,
          icon: Icon(
            Icons.redo,
            size: 21,
            color: _redoStack.isEmpty ? Colors.white24 : Colors.white70,
          ),
        ),
      ],
    );
  }

  Widget _editorControls(Color accent) {
    final hasTrim = _trimStartVideoMs != null || _trimEndVideoMs != null;
    return Column(
      children: [
        SizedBox(
          height: 34,
          child: Row(
            children: [
              _editTool(
                icon: Icons.skip_previous_rounded,
                label: '起点',
                onTap: () => _seekVideo(0),
              ),
              _editTool(
                icon: Icons.chevron_left,
                label: '1帧',
                onTap: () => _stepFrame(-1),
              ),
              _editTool(
                icon: Icons.chevron_right,
                label: '1帧',
                onTap: () => _stepFrame(1),
              ),
              _editTool(
                icon: Icons.vertical_align_bottom,
                label: '入点',
                onTap: _setTrimStart,
              ),
              _editTool(
                icon: Icons.vertical_align_top,
                label: '出点',
                onTap: _setTrimEnd,
              ),
              Expanded(
                child: PopupMenuButton<int>(
                  color: const Color(0xFF202022),
                  onSelected: _goToTimingLine,
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 0,
                      child: Text(S.current.t('行程起点', 'Trip start')),
                    ),
                    PopupMenuItem(
                      value: -1,
                      child: Text(S.current.t('视频末尾', 'Video end')),
                    ),
                    for (var i = 0; i < _laps.length; i++) ...[
                      PopupMenuItem(
                        value: 1 + i * 2,
                        child: Text(
                          'Lap ${_laps[i].number} · ${'起点计时线'}',
                        ),
                      ),
                      PopupMenuItem(
                        value: 2 + i * 2,
                        child: Text(
                          'Lap ${_laps[i].number} · ${'冲线'}',
                        ),
                      ),
                    ],
                  ],
                  child: _editToolContent(
                    icon: Icons.flag_outlined,
                    label: '计时线',
                    color: accent,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (hasTrim)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(
              children: [
                Icon(Icons.content_cut, size: 12, color: accent),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    '${_fmtClock(_trimStartVideoMs ?? 0)} → ${_fmtClock(_trimEndVideoMs ?? _videoDurationMs)}',
                    style: TextStyle(color: accent, fontSize: 10.5),
                  ),
                ),
                GestureDetector(
                  onTap: () => setState(() {
                    _trimStartVideoMs = null;
                    _trimEndVideoMs = null;
                    _trimLap = null;
                  }),
                  child: Text(
                    '清除裁切',
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 10.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _editTool({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: _editToolContent(
          icon: icon,
          label: label,
          color: Colors.white70,
        ),
      ),
    );
  }

  Widget _editToolContent({
    required IconData icon,
    required String label,
    required Color color,
  }) {
    return SizedBox(
      height: 32,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 2),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: color, fontSize: 10),
            ),
          ),
        ],
      ),
    );
  }

  Widget _timeline(Color accent) {
    final dur = _videoDurationMs;
    // 把 Trip 时间的高光事件转换成视频时间（offset 对齐后的）。
    final videoHighlights = _highlights
        .map((h) {
          final s = h.startMs - _trip.startMs - _offsetMs;
          final e = h.endMs - _trip.startMs - _offsetMs;
          if (e < 0 || s > dur) return null;
          return HighlightEvent(
            startMs: s.clamp(0, dur),
            endMs: e.clamp(0, dur),
            kind: h.kind,
            intensity: h.intensity,
          );
        })
        .whereType<HighlightEvent>()
        .toList();
    return _scrubTrack(
      height: 62,
      trimHandles: true,
      child: CustomPaint(
        painter: _TimelinePainter(
          durationMs: dur,
          positionMs: _posMs,
          accent: accent,
          trimStartMs: _trimStartVideoMs,
          trimEndMs: _trimEndVideoMs,
          labelStyle: DefaultTextStyle.of(context).style,
          lapLabel: _activeLap == null
              ? null
              : '第 $_activeLap 圈',
          highlights: videoHighlights,
        ),
        size: const Size(double.infinity, 62),
      ),
    );
  }

  Widget _scrubTrack({
    required double height,
    required Widget child,
    bool trimHandles = false,
  }) {
    return SizedBox(
      height: height,
      child: LayoutBuilder(
        builder: (ctx, c) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) {
              if (_videoDurationMs <= 0 || c.maxWidth <= 0) return;
              final ms = (d.localPosition.dx / c.maxWidth * _videoDurationMs)
                  .round();
              _seekVideo(_snapFrame(ms));
            },
            onHorizontalDragStart: (d) =>
                _beginTrackDrag(d.localPosition.dx, c.maxWidth, trimHandles),
            onHorizontalDragUpdate: (d) =>
                _updateTrackDrag(d.localPosition.dx, c.maxWidth),
            onHorizontalDragEnd: (_) => _endTrackDrag(),
            onHorizontalDragCancel: _endTrackDrag,
            child: child,
          );
        },
      ),
    );
  }

  void _beginTrackDrag(double x, double width, bool trimHandles) {
    final dur = _videoDurationMs;
    if (dur <= 0 || width <= 0) return;
    final c = _videoController;
    if (c != null && c.value.isInitialized) unawaited(c.pause());
    int? edge;
    if (trimHandles) {
      final start = _trimStartVideoMs;
      final end = _trimEndVideoMs;
      final startX = start == null ? null : start / dur * width;
      final endX = end == null ? null : end / dur * width;
      const hitWidth = 18.0;
      final startHit = startX != null && (x - startX).abs() <= hitWidth;
      final endHit = endX != null && (x - endX).abs() <= hitWidth;
      if (startHit && endHit) {
        edge = (x - startX).abs() <= (x - endX).abs() ? -1 : 1;
      } else if (startHit) {
        edge = -1;
      } else if (endHit) {
        edge = 1;
      }
    }
    setState(() {
      _dragging = true;
      _playing = false;
      _dragTrimEdge = edge;
      _pendingSeekMs = null;
    });
    _updateTrackDrag(x, width);
  }

  void _updateTrackDrag(double x, double width) {
    final dur = _videoDurationMs;
    if (!_dragging || dur <= 0 || width <= 0) return;
    var target = _snapFrame((x / width * dur).round());
    final edge = _dragTrimEdge;
    if (edge != null) {
      if (edge < 0) {
        target = math.min(
          target,
          math.max(0, (_trimEndVideoMs ?? dur) - _frameDurationMs),
        );
      } else {
        target = math.max(
          target,
          math.min(dur, (_trimStartVideoMs ?? 0) + _frameDurationMs),
        );
      }
    }
    if (target == _scrubMs && edge == null) return;
    setState(() {
      if (edge == -1) {
        _trimStartVideoMs = target;
        _trimLap = null;
      } else if (edge == 1) {
        _trimEndVideoMs = target;
        _trimLap = null;
      }
      _scrubMs = target;
      _playerMs = target;
    });
    if (_lastScrubSeekMs != target) {
      _lastScrubSeekMs = target;
      unawaited(_queueVideoSeek(target));
    }
  }

  void _endTrackDrag() {
    if (!_dragging) return;
    final target = _scrubMs;
    setState(() {
      _dragging = false;
      _dragTrimEdge = null;
    });
    // 松手后始终精确 seek 到最后一帧，拖动中只保留最新待处理位置。
    unawaited(_seekVideo(target));
  }

  void _stepFrame(int direction) {
    final c = _videoController;
    if (c != null && c.value.isInitialized) unawaited(c.pause());
    _playing = false;
    unawaited(_seekVideo(_snapFrame(_posMs + direction * _frameDurationMs)));
  }

  void _setTrimStart() {
    final dur = _videoDurationMs;
    if (dur <= 0) return;
    final end = _trimEndVideoMs ?? dur;
    final start = math.min(
      _snapFrame(_posMs),
      math.max(0, end - _frameDurationMs),
    );
    setState(() {
      _trimStartVideoMs = start;
      _trimLap = null;
    });
  }

  void _setTrimEnd() {
    final dur = _videoDurationMs;
    if (dur <= 0) return;
    final start = _trimStartVideoMs ?? 0;
    final end = math.max(
      _snapFrame(_posMs),
      math.min(dur, start + _frameDurationMs),
    );
    setState(() {
      _trimEndVideoMs = end.clamp(0, dur);
      _trimLap = null;
    });
  }

  void _goToTimingLine(int code) {
    final dur = _videoDurationMs;
    if (dur <= 0) return;
    var target = code == -1 ? dur : -_offsetMs;
    if (code >= 1) {
      final index = (code - 1) ~/ 2;
      if (index >= _laps.length) return;
      final lap = _laps[index];
      final tripMs = (code - 1).isEven ? lap.startMs : lap.endMs;
      target = tripMs - trip.startMs - _offsetMs;
      setState(() => _activeLap = lap.number);
    }
    unawaited(_seekVideo(target.clamp(0, dur)));
  }

  double? _trimRatio(int? ms) {
    final dur = _videoDurationMs;
    if (ms == null || dur <= 0) return null;
    return (ms / dur).clamp(0.0, 1.0);
  }

  Widget _curveBand(Color accent) {
    final dur = _videoDurationMs;
    final win = _activeLapWindow();
    final startMs = win?.$1 ?? 0;
    final endMs = win?.$2 ?? dur;
    final key = '$_segment:$_activeLap:$_offsetMs:$dur:$startMs:$endMs';
    if (_curveKey != key) {
      _curveKey = key;
      final samples = <Offset>[];
      if (dur > 0 && endMs > startMs) {
        const n = 72;
        for (var i = 0; i <= n; i++) {
          final videoMs = startMs + (endMs - startMs) * i ~/ n;
          final p = _pointAt(trip.startMs + _offsetMs + videoMs);
          samples.add(Offset(videoMs / dur, p == null ? 0 : p.speed * 3.6));
        }
      }
      _curveSamples = List.unmodifiable(samples);
    }
    return _scrubTrack(
      height: 52,
      child: CustomPaint(
        painter: _CurvePainter(
          samples: _curveSamples,
          positionRatio: dur <= 0 ? 0 : (_posMs / dur).clamp(0.0, 1.0),
          trimStartRatio: _trimRatio(_trimStartVideoMs),
          trimEndRatio: _trimRatio(_trimEndVideoMs),
          accent: accent,
        ),
        size: const Size(double.infinity, 52),
      ),
    );
  }

  Widget _filmstrip(Color accent) {
    final s = S.of(context);
    final frames = _frames;
    final dur = _videoDurationMs;
    final best = _bestLap();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(
              Icons.view_timeline_outlined,
              size: 13,
              color: Colors.white54,
            ),
            const SizedBox(width: 5),
            Text(
              s.t('时间轴 · 缩略帧', 'Timeline · frames'),
              style: const TextStyle(color: Colors.white54, fontSize: 11),
            ),
            const Spacer(),
            Text(
              '${_fmtClock(_posMs)} / ${_fmtClock(dur)}',
              style: const TextStyle(
                color: Colors.white38,
                fontSize: 10.5,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        _scrubTrack(
          height: 54,
          trimHandles: true,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: Stack(
              fit: StackFit.expand,
              children: [
                RepaintBoundary(
                  child: frames.isEmpty
                      ? Row(
                          children: [
                            for (var i = 0; i < 7; i++)
                              Expanded(
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: Color.lerp(
                                      const Color(0xFF1B1B1B),
                                      const Color(0xFF2A2A2A),
                                      i / 6,
                                    ),
                                    border: Border.all(
                                      color: Colors.black.withValues(
                                        alpha: 0.6,
                                      ),
                                      width: 0.5,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        )
                      : Row(
                          children: [
                            for (final p in frames)
                              Expanded(
                                child: Image.file(
                                  File(p),
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                  filterQuality: FilterQuality.low,
                                  errorBuilder: (_, __, ___) =>
                                      const ColoredBox(
                                        color: Color(0xFF1B1B1B),
                                      ),
                                ),
                              ),
                          ],
                        ),
                ),
                // 分圈区间直接叠在帧条上：普通圈淡灰底条、最佳圈主色底条
                // 与浅色高亮，圈边界画竖线；纯绘制层不拦截拖动。
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _LapBandPainter(
                        durationMs: dur,
                        laps: _laps,
                        tripStartMs: trip.startMs,
                        offsetMs: _offsetMs,
                        bestLapNumber: best?.number,
                        accent: accent,
                      ),
                    ),
                  ),
                ),
                if (best != null)
                  Positioned(
                    left: 4,
                    top: 2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Text(
                        'BEST · Lap${best.number} ${_fmtLap(best.durationMs)}',
                        style: TextStyle(
                          color: accent,
                          fontSize: 8.5,
                          fontWeight: FontWeight.w700,
                          shadows: const [
                            Shadow(color: Colors.black87, blurRadius: 3),
                          ],
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ignorePointerLine(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget ignorePointerLine() {
    return IgnorePointer(
      child: CustomPaint(
        painter: _CursorLinePainter(
          ratio: _videoDurationMs <= 0
              ? 0
              : (_posMs / _videoDurationMs).clamp(0.0, 1.0),
          trimStartRatio: _trimRatio(_trimStartVideoMs),
          trimEndRatio: _trimRatio(_trimEndVideoMs),
          accent: Theme.of(context).colorScheme.primary,
        ),
        size: const Size(double.infinity, 54),
      ),
    );
  }

  Widget _lapBar(List<Lap> laps, Color accent) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        12,
        10,
        12,
        10 + MediaQuery.of(context).padding.bottom,
      ),
      decoration: const BoxDecoration(color: Color(0xFF0B0B0C)),
      child: SizedBox(
        height: 46,
        child: laps.isEmpty
            ? Center(
                child: Text(
                  '本次行程没有分圈',
                  style: const TextStyle(color: Colors.white38, fontSize: 12),
                ),
              )
            : laps.length <= 5
            // ≤5 圈：等分铺满，和参考图一样五个圈号一眼可见。
            ? Row(
                children: [
                  for (var i = 0; i < laps.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(
                      child: _LapChip(
                        label: 'Lap${laps[i].number}',
                        selected: _activeLap == laps[i].number,
                        accent: accent,
                        onTap: () => _selectLap(laps[i]),
                      ),
                    ),
                  ],
                ],
              )
            : ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: laps.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (ctx, i) {
                  final l = laps[i];
                  final selected = _activeLap == l.number;
                  return _LapChip(
                    label: 'Lap${l.number}',
                    selected: selected,
                    accent: accent,
                    onTap: () => _selectLap(l),
                  );
                },
              ),
      ),
    );
  }

  // ---- 播放器 ----
  /// 为当前段创建 / 重建 VideoPlayerController 并初始化（ExoPlayer 后端）。
  Future<void> _prepareCurrent() async {
    final path = _currentPath;
    if (!mounted || path.isEmpty || !File(path).existsSync()) return;
    // 先释放旧控制器，避免切段时泄露或上一段还在后台播放。
    final old = _videoController;
    _videoController = null;
    old?.removeListener(_onVideoTick);
    await old?.dispose();
    if (!mounted) return;
    setState(() {
      _prepared = false;
      _playing = false;
      _playerMs = 0;
      _scrubMs = 0;
      _playerDurationMs = 0;
      _playerError = null;
    });
    final controller = VideoPlayerController.file(File(path));
    _videoController = controller;
    controller.addListener(_onVideoTick);
    try {
      await controller.initialize();
      if (!mounted || _videoController != controller) return;
      setState(() {
        _prepared = true;
        _playerError = null;
        _playerDurationMs = controller.value.duration.inMilliseconds;
      });
      // 首帧出来后停在 0：seek 到 0 逼出首帧再暂停，复刻旧 VideoView
      // “静止在首帧”的初始观感。
      await controller.seekTo(Duration.zero);
      if (!mounted || _videoController != controller) return;
      await controller.pause();
    } catch (e) {
      if (!mounted || _videoController != controller) return;
      setState(() {
        _playerError = S
            .of(context)
            .t(
              '应用内播放失败（可能编码不支持），可改用系统播放器或重新导入。',
              'In-app playback failed (possibly unsupported codec); '
                  'use the system player or re-import.',
            );
        _playing = false;
      });
    }
  }

  /// 控制器状态变化 → 同步本页 UI（位置 / 时长 / 播放态 / 报错）。
  /// 位置变化有 ≥100ms 门槛才 setState，避免 30~60fps 回调拖垮主线程。
  void _onVideoTick() {
    final c = _videoController;
    if (!mounted || c == null) return;
    final v = c.value;
    if (v.hasError) {
      if (_playerError == null) {
        setState(() {
          _playerError = S
              .of(context)
              .t('应用内播放失败，可改用系统播放器', 'In-app playback failed');
          _playing = false;
        });
      }
      return;
    }
    final pos = v.position.inMilliseconds;
    final dur = v.duration.inMilliseconds;
    final playing = v.isPlaying;
    final completed = dur > 0 && pos >= dur - 40 && !playing;
    if (!mounted) return;
    if ((pos - _playerMs).abs() >= 100 ||
        dur != _playerDurationMs ||
        playing != _playing ||
        completed) {
      setState(() {
        if (completed) {
          _playing = false;
          _playerMs = dur;
          _scrubMs = dur;
        } else if (!_dragging) {
          _playerMs = pos;
          _scrubMs = pos;
        }
        _playerDurationMs = dur;
        _playing = playing;
      });
    }
  }

  Future<void> _pollOnce() async {
    // 位置主要由控制器 listener 驱动（_onVideoTick）；250ms tick 兜底，
    // 防止部分机型 listener 更新不勤导致进度条卡住。
    final c = _videoController;
    if (!mounted || c == null || !c.value.isInitialized || _dragging) return;
    final v = c.value;
    final pos = v.position.inMilliseconds;
    final dur = v.duration.inMilliseconds;
    final playing = v.isPlaying;
    if (!mounted || _dragging) return;
    if ((pos - _playerMs).abs() >= 100 ||
        dur != _playerDurationMs ||
        playing != _playing) {
      setState(() {
        _playerMs = pos;
        _scrubMs = pos;
        _playerDurationMs = dur;
        _playing = playing;
      });
    }
  }

  Future<void> _togglePlay() async {
    final c = _videoController;
    if (c == null || !c.value.isInitialized) return;
    try {
      if (c.value.isPlaying) {
        await c.pause();
        if (mounted) setState(() => _playing = false);
      } else {
        // 已到末尾先回到开头再播。
        if (_playerDurationMs > 0 &&
            c.value.position.inMilliseconds >= _playerDurationMs - 50) {
          await c.seekTo(Duration.zero);
        }
        await c.play();
        if (mounted) setState(() => _playing = true);
      }
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  Future<void> _seekVideo(int ms) async {
    var target = ms;
    final dur = _videoDurationMs;
    if (dur > 0) target = target.clamp(0, dur);
    if (mounted) {
      setState(() {
        _scrubMs = target;
        _playerMs = target;
      });
    }
    _lastScrubSeekMs = target;
    await _queueVideoSeek(target);
  }

  /// 串行 seek 并合并拖动期间积压的位置，避免 ExoPlayer 被高频请求拖住。
  Future<void> _queueVideoSeek(int target) async {
    _pendingSeekMs = target;
    if (_seekInFlight) return;
    _seekInFlight = true;
    try {
      while (_pendingSeekMs != null) {
        final next = _pendingSeekMs!;
        _pendingSeekMs = null;
        final c = _videoController;
        if (c == null || !c.value.isInitialized) continue;
        try {
          await c.seekTo(Duration(milliseconds: next));
        } catch (e, st) {
          CrashLog.ignore(e, st);
        }
      }
    } finally {
      _seekInFlight = false;
    }
  }

  Future<void> _loadFrames() async {
    final path = _currentPath;
    if (path.isEmpty) return;
    final frames = await Native.videoThumbnails(path, count: 12);
    if (!mounted || _currentPath != path) return;
    setState(() => _frames = frames);
  }

  int get _videoDurationMs =>
      _playerDurationMs > 0 ? _playerDurationMs : _durationMs;

  int get _posMs => _dragging ? _scrubMs : _playerMs;

  /// 选中圈的视频时间窗（已钳制到视频长度）；未选圈返回 null。
  (int, int)? _activeLapWindow() {
    final n = _activeLap;
    if (n == null) return null;
    final laps = _laps;
    final idx = laps.indexWhere((l) => l.number == n);
    if (idx < 0) return null;
    final dur = _videoDurationMs;
    final start = (laps[idx].startMs - trip.startMs - _offsetMs).clamp(0, dur);
    final end = (laps[idx].endMs - trip.startMs - _offsetMs).clamp(0, dur);
    if (end <= start) return null;
    return (start, end);
  }

  void _selectLap(Lap l) {
    setState(() {
      _activeLap = l.number;
      _trimLap = l.number;
      _trimStartVideoMs = null;
      _trimEndVideoMs = null;
    });
    final start = l.startMs - trip.startMs - _offsetMs;
    _seekVideo(start < 0 ? 0 : start);
  }

  /// 本次行程的最佳计入圈（停留不计圈的不参与）；没有返回 null。
  Lap? _bestLap() {
    Lap? best;
    for (final l in _laps) {
      if (!l.counted) continue;
      if (best == null || l.durationMs < best.durationMs) best = l;
    }
    return best;
  }

  /// 某行程时刻落在哪一段视频：按各段文件名里的开录时间戳推算。
  /// 所有段都解析不到时间戳（起点相同）时无法判断，保持当前段。
  int _segmentForTripMs(int tripMs) {
    if (_videos.length <= 1) return 0;
    final starts = [for (final v in _videos) trip.startMs + _autoOffset(v)];
    final allSame = starts.every((st) => st == starts.first);
    if (allSame) return _segment;
    var idx = 0;
    for (var i = 0; i < starts.length; i++) {
      if (tripMs >= starts[i]) idx = i;
    }
    return idx;
  }

  /// 一键出最佳圈：切到最佳圈所在视频段、选中该圈，确认后直接烧录。
  Future<void> _exportBestLap() async {
    final s = S.of(context);
    if (_videos.isEmpty) {
      showAppNotice(
        context,
        s.t('这条行程没有关联视频', 'No video is linked to this trip'),
        AppNoticeKind.warning,
      );
      return;
    }
    final best = _bestLap();
    if (best == null) {
      showAppNotice(
        context,
        s.t('本次行程没有计入成绩的圈', 'No valid lap in this trip'),
        AppNoticeKind.warning,
      );
      return;
    }
    if (_burning) return;
    // 最佳圈可能不在当前段：先切段（切段会重置手动偏移与裁切）。
    final targetSegment = _segmentForTripMs(best.startMs);
    if (targetSegment != _segment) _switchSegment(targetSegment);
    // 只导出这一圈：把视频时间窗裁到该圈起止（不是“从该圈开始到行程末尾”）。
    var startVideoMs = math.max(0, best.startMs - trip.startMs - _offsetMs);
    var endVideoMs = math.max(
      startVideoMs,
      best.endMs - trip.startMs - _offsetMs,
    );
    final dur = _videoDurationMs;
    if (dur > 0) {
      startVideoMs = startVideoMs.clamp(0, dur);
      endVideoMs = endVideoMs.clamp(startVideoMs, dur);
    }
    setState(() {
      _activeLap = best.number;
      _trimLap = best.number;
      _trimStartVideoMs = startVideoMs;
      _trimEndVideoMs = endVideoMs;
      _scrubMs = startVideoMs;
      _playerMs = startVideoMs;
    });
    _seekVideo(startVideoMs);
    final resolution = _burnHeight == null
        ? s.t('原画质', 'original')
        : '${_burnHeight}p';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('一键出最佳圈', 'Export best lap')),
        content: Text(
          s.t(
            '只烧录 Lap${best.number}（${_fmtLap(best.durationMs)}），'
                '输出 $resolution，并叠加 HUD。\n'
                '手机内烧录需要重新编码，耗时与圈速长度相关。',
            'Burn Lap${best.number} (${_fmtLap(best.durationMs)}) only, '
                'output $resolution with HUD.\n'
                'In-app burning re-encodes the clip and takes about as long as the lap.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.t('开始烧录', 'Burn now')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    // 打开导出面板并立即开始，进度与取消都在面板里（与手动导出同一套）。
    _showExportSheet();
    unawaited(_burnInApp());
  }

  bool _autoAligning = false;

  /// 已提示过元数据轨缺失的视频路径，避免每次对齐都弹同一条提示。
  final Set<String> _probeHintedPaths = <String>{};

  /// 尝试从运动相机元数据（GoPro GPMD 的 GPS 时间戳）拿绝对开录时间锚点。
  /// 失败/无元数据一律返回 null，由调用方静默回退到画面互相关方案。
  /// [fileCreatedMs] 是 trip_<ms> 文件名里的时间。
  Future<CameraMetadataAnchor?> _tryCameraMetadataAnchor({
    required String videoPath,
    required int fileCreatedMs,
    required int durationMs,
    required Directory tmp,
    required VideoProbeResult probe,
  }) async {
    try {
      // 先确认容器里确实有 GPMD 轨：微信/剪辑软件转码件没有这条轨，
      // 直接跳过 ffmpeg，避免无意义的全文件扫描。
      if (!probe.hasGpmd) return null;
      final gpmdTrack = probe.tracks.indexWhere((t) => t.isGpmd);
      final mapArg = gpmdTrack >= 0
          ? '-map 0:$gpmdTrack'
          : '-map 0:m:handler_name:"GoPro MET"';
      final out = File('${tmp.path}/camera_meta.bin');
      final session = await FFmpegKit.execute(
        '-y -i "$videoPath" $mapArg '
        '-codec copy -f rawvideo "${out.path}"',
      );
      var code = await session.getReturnCode();
      if (!ReturnCode.isSuccess(code) && gpmdTrack >= 0) {
        // 轨道号在某些封装下不对应流索引，回退到 handler_name。
        final fallback = await FFmpegKit.execute(
          '-y -i "$videoPath" -map 0:m:handler_name:"GoPro MET" '
          '-codec copy -f rawvideo "${out.path}"',
        );
        code = await fallback.getReturnCode();
      }
      if (!ReturnCode.isSuccess(code) || !await out.exists()) return null;
      final bytes = await out.readAsBytes();
      if (bytes.length < 8) return null;
      final anchor = analyzeGpmdForAnchor(
        bytes,
        fileCreatedMs: fileCreatedMs,
        tripStartMs: trip.startMs,
        videoDurationMs: durationMs,
      );
      if (anchor == null) return null;
      // 只接受有位置证据的锚点：GPSU 时间 + GPS5 定位同时存在才算可信，
      // 避免孤立的字符串时间戳误配。
      if (anchor.position == null) return null;
      return anchor;
    } catch (e) {
      debugPrint('camera metadata probe failed: $e');
      return null;
    }
  }

  /// 探测任意一段视频的相机绝对 UTC 开录时刻（多机位画中画统一基准用）。
  ///
  /// 只认 GoPro GPMD 且带位置证据的锚点；其它来源返回 null，由
  /// [resolveMulticamTimebase] 回退到文件名时间。失败一律静默，不打断导出。
  Future<int?> _probeSegmentCameraUtc({
    required String videoPath,
    required int fileCreatedMs,
    required int durationMs,
    required Directory tmp,
  }) async {
    try {
      final probe = await probeVideoFile(videoPath);
      if (!probe.hasGpmd) return null;
      final anchor = await _tryCameraMetadataAnchor(
        videoPath: videoPath,
        fileCreatedMs: fileCreatedMs,
        durationMs: durationMs,
        tmp: tmp,
        probe: probe,
      );
      return anchor?.cameraStartUtcMs;
    } catch (_) {
      return null;
    }
  }

  /// B（实验原型）：抽灰度帧 → 画面线索 → 提示。
  ///
  /// 严格边界：只产出展示用提示，**不修改** _manualOffsetMs / 任何同步量。
  /// 提示里的时间用已经确定的偏移换算，仅用于把用户导航到那一帧。
  Future<void> _scanVisualCues() async {
    if (_cueScanning || _videos.isEmpty) return;
    final path = _currentPath;
    if (!File(path).existsSync()) {
      _notice('视频文件不存在，无法分析画面');
      return;
    }
    setState(() => _cueScanning = true);
    Directory? tmp;
    try {
      tmp = await Directory.systemTemp.createTemp('dt_cues');
      final out = File('${tmp.path}/gray.raw');
      final session = await FFmpegKit.execute(
        '-y -i "$path" -vf "${FrameExtractSpec.filter}" '
        '-pix_fmt gray -f rawvideo "${out.path}"',
      );
      final code = await session.getReturnCode();
      if (!ReturnCode.isSuccess(code) || !await out.exists()) {
        if (mounted) _notice('画面分析失败，该视频可能已损坏或编码不受支持');
        return;
      }
      final raw = await out.readAsBytes();
      final detector = FrameDiffCueDetector(extractor: (_) async => raw);
      final cues = await detector.detect(videoPath: path);
      if (cues.isEmpty) {
        if (mounted) {
          setState(() => _visualHints = const []);
          _notice('未检测到明显画面变化线索');
        }
        return;
      }
      final events = <CueEventRef>[
        for (final e in trip.events)
          CueEventRef(label: e.label, startMs: e.startMs, endMs: e.endMs),
      ];
      // offset 用当前已经确定的对齐偏移，仅作展示定位，不被本方法改写。
      final hints = buildVisualHints(
        cues: cues,
        offsetMs: _offsetMs,
        events: events,
        tripDurationMs: trip.endMs - trip.startMs,
      );
      if (mounted) {
        setState(() => _visualHints = hints);
        _showVisualHintsSheet();
      }
    } catch (e) {
      debugPrint('visual cue scan failed: $e');
      if (mounted) _notice('画面分析失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _cueScanning = false);
      try {
        await tmp?.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// 展示画面线索提示（明确标注：仅提示、未用于对齐）。
  void _showVisualHintsSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141417),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.visibility_outlined,
                      color: Colors.white70, size: 18),
                  const SizedBox(width: 8),
                  Text(
                    S.of(context).t('画面线索提示（实验）', 'Visual cues (beta)'),
                    style: const TextStyle(
                        color: Colors.white, fontSize: 15, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                S.of(context).t(
                  '由画面变化检测得出，仅供回头核对遥测；不参与时间同步，也不会改动对齐。',
                  'From frame-change detection only. For review, not sync — alignment is untouched.',
                ),
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _visualHints.length,
                  itemBuilder: (_, i) {
                    final h = _visualHints[i];
                    final corroborated =
                        h.level == VisualHintLevel.corroborated;
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        corroborated ? Icons.link : Icons.info_outline,
                        color: corroborated
                            ? const Color(0xFFE53935)
                            : Colors.white54,
                        size: 18,
                      ),
                      title: Text(
                        h.kind.label,
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                      ),
                      subtitle: Text(
                        h.text,
                        style: const TextStyle(color: Colors.white60, fontSize: 11),
                      ),
                      trailing: Text(
                        _fmtOffset(h.tripMs - trip.startMs),
                        style: const TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// DJI 文件名 `DJI_YYYYMMDDHHMMSS_xxxx_D.MP4` 的开录时间，
  /// 转成相对行程起点的毫秒偏移。只在 10 分钟内采信，避免误用。
  int? _djiFileStartOffset(String path) {
    final base = path.split(RegExp(r'[\\/]')).last;
    final m = RegExp(r'^DJI_(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})_')
        .firstMatch(base);
    if (m == null) return null;
    try {
      final t = DateTime(
        int.parse(m.group(1)!),
        int.parse(m.group(2)!),
        int.parse(m.group(3)!),
        int.parse(m.group(4)!),
        int.parse(m.group(5)!),
        int.parse(m.group(6)!),
      );
      final off = t.millisecondsSinceEpoch - trip.startMs;
      return off.abs() <= 10 * 60 * 1000 ? off : null;
    } catch (_) {
      return null;
    }
  }

  /// 用 DJI djmd 里的相机加速度计和设备 BMI088 做互相关精修。
  ///
  /// 只依赖两侧加速度矢量差的模长（|Δa|/dt），对相机安装朝向和重力不敏感。
  /// 相机侧 50Hz、设备侧 25Hz，20ms 网格配合抛物线插值，典型精度 20–50ms。
  /// 设备 IMU 未标定或信号不足时返回 null，由调用方回退画面互相关。
  Future<PhoneImuAlignmentResult?> _tryDjmdImuAnchor({
    required String videoPath,
    required int coarseOffsetMs,
    required int durationMs,
  }) async {
    try {
      final bytes = await extractTrackBytes(videoPath, format: 'djmd');
      if (bytes == null || bytes.length < 64) return null;
      final data = parseDjmd(bytes);
      if (data.frames.length < 50) return null;
      final fps = data.frameRate ?? 50.0;
      if (fps <= 0 || fps > 240) return null;
      const g = 9.80665;
      final samples = <PhoneImuSample>[];
      for (var i = 0; i < data.frames.length; i++) {
        final f = data.frames[i];
        final idx = f.frameId >= 0 ? f.frameId : i;
        samples.add(PhoneImuSample(
          timeMs: coarseOffsetMs + (idx * 1000 / fps).round(),
          ax: f.accelX * g,
          ay: f.accelY * g,
          az: f.accelZ * g,
        ));
      }
      return alignPhoneImuToDevice(
        phoneSamples: samples,
        devicePoints: trip.points,
        sampleIntervalMs: 20,
        referenceMs: coarseOffsetMs,
        windowMs: durationMs,
        maxRefineMs: 10000,
      );
    } catch (e) {
      debugPrint('djmd imu align failed: $e');
      return null;
    }
  }

  /// 用「速度互相关 + 遥测事件指纹 + 时钟漂移」多源自动对齐。
  /// 只在用户点击时运行；帧差采样 4fps，10 分钟视频约 2400 帧，开销可控。
  /// 若视频带相机 GPS 元数据锚点，优先用绝对时间对齐，再回退本方案。
  Future<void> _autoAlignBySpeed() async {
    if (_videos.isEmpty || _autoAligning) return;
    final durMs = _playerDurationMs;
    if (durMs <= 0) {
      _notice('视频还没加载完，稍后再试');
      return;
    }
    setState(() => _autoAligning = true);
    Directory? tmp;
    try {
      tmp = await Directory.systemTemp.createTemp('dt_align');
      // 第一优先：运动相机元数据里的 GPS 时间戳（绝对时间锚点）。
      // 先探测容器：微信转码件已被剥掉相机遥测轨，要明确告知用户，
      // 否则他会以为自动对齐失效是算法问题。
      final probe = await probeVideoFile(_currentPath);
      final hint = probe.diagnosisHint;
      if (hint != null && !_probeHintedPaths.contains(_currentPath)) {
        _probeHintedPaths.add(_currentPath);
        _notice(hint);
      }
      final fileMs = _autoOffset(_currentPath) + trip.startMs;
      final metadata = await _tryCameraMetadataAnchor(
        videoPath: _currentPath,
        fileCreatedMs: fileMs,
        durationMs: durMs,
        tmp: tmp,
        probe: probe,
      );
      if (metadata != null) {
        final clipOffset = _autoOffset(_currentPath);
        final idealOffset = metadata.cameraStartUtcMs - trip.startMs;
        final targetManual = idealOffset - clipOffset;
        setState(() {
          _offsetHistory.add(_manualOffsetMs);
          _redoStack.clear();
          _manualOffsetMs = targetManual;
          _lastAlignSummary = '${metadata.source} · 绝对时间对齐';
        });
        _sheetRefresh?.call();
        _notice(
          S.of(context).t(
            '${metadata.source} · 偏移 ${_fmtOffset(_offsetMs)}',
            '${metadata.source} · offset ${_fmtOffset(_offsetMs)}',
          ),
        );
        return;
      }
      // 第二优先：DJI 原片的 djmd 相机 IMU ↔ 设备 IMU 互相关。
      // 这条路径不依赖 GPS 遥控器配对，只要有标定过的设备 IMU 就能用。
      if (probe.hasDjmd) {
        final coarse = _djiFileStartOffset(_currentPath) ?? 0;
        final imu = await _tryDjmdImuAnchor(
          videoPath: _currentPath,
          coarseOffsetMs: coarse,
          durationMs: durMs,
        );
        if (imu != null && imu.reliable) {
          final targetManual = coarse + imu.refineMs - _autoOffset(_currentPath);
          setState(() {
            _offsetHistory.add(_manualOffsetMs);
            _redoStack.clear();
            _manualOffsetMs = targetManual;
            _lastAlignSummary =
                'DJI 相机 IMU 互相关 · r=${imu.correlation.toStringAsFixed(2)}';
          });
          _sheetRefresh?.call();
          _notice('DJI 相机 IMU 互相关 · 偏移 ${_fmtOffset(_offsetMs)}');
          return;
        }
      }
      final out = File('${tmp.path}/motion.raw');
      final session = await FFmpegKit.execute(
        '-y -i "${_currentPath}" -vf fps=4,scale=32:18,format=gray '
        '-f rawvideo "${out.path}"',
      );
      final code = await session.getReturnCode();
      if (!ReturnCode.isSuccess(code) || !await out.exists()) {
        _notice('无法读取视频画面');
        return;
      }
      final bytes = await out.readAsBytes();
      const frameBytes = 32 * 18;
      final frames = bytes.length ~/ frameBytes;
      if (frames < 8) {
        _notice('视频太短，无法互相关');
        return;
      }
      final motion = <double>[];
      for (var i = 1; i < frames; i++) {
        var diff = 0;
        final a = i * frameBytes;
        final b = (i - 1) * frameBytes;
        for (var k = 0; k < frameBytes; k++) {
          diff += (bytes[a + k] - bytes[b + k]).abs();
        }
        motion.add(diff / frameBytes);
      }
      final clipOffset = _autoOffset(_currentPath);
      // 4fps / 250ms：10 分钟素材约 2400 个 32×18 灰度帧（约 1.4 MB），
      // 多源对齐 = 速度互相关 + 遥测事件指纹 + 时钟漂移估计。
      // 不使用二维码/视觉地标/神经网络，也不复制任何专有协议。
      const sampleMs = 250;
      final result = alignVideoMultiSource(
        points: trip.points,
        videoMotion: motion,
        sampleIntervalMs: sampleMs,
        tripStartMs: trip.startMs,
        initialOffsetMs: clipOffset,
        videoDurationMs: durMs,
      );
      if (result == null) {
        _notice('样本不足，无法判断对齐');
        return;
      }
      // 低置信度时不悄悄套一个错误偏移：宁可让用户手动微调，
      // 也不把假精确当成自动对齐成功。
      if (!result.reliable) {
        _notice('${result.confidenceLabel}，未自动应用，请手动微调');
        return;
      }
      final targetManual = result.offsetMs - clipOffset;
      setState(() {
        _offsetHistory.add(_manualOffsetMs);
        _redoStack.clear();
        _manualOffsetMs = targetManual;
        _lastAlignSummary = result.summary;
      });
      _sheetRefresh?.call();
      _notice(
        S
            .of(context)
            .t(
              '${result.confidenceLabel} · ${result.summary} · 偏移 ${_fmtOffset(_offsetMs)}',
              '${result.confidenceLabel} · ${result.summary} · offset ${_fmtOffset(_offsetMs)}',
            ),
      );
    } catch (e) {
      debugPrint('auto align failed: $e');
      _notice('自动对齐失败');
    } finally {
      try {
        await tmp?.delete(recursive: true);
      } catch (_) {}
      if (mounted) setState(() => _autoAligning = false);
    }
  }

  void _notice(String msg) {
    if (mounted) showAppNotice(context, msg, AppNoticeKind.info);
  }

  void _bumpOffset(int delta) {
    if (_videos.isEmpty) return;
    setState(() {
      _offsetHistory.add(_manualOffsetMs);
      _redoStack.clear();
      _manualOffsetMs += delta;
    });
    _sheetRefresh?.call();
  }

  void _undoOffset() {
    if (_offsetHistory.isEmpty) return;
    setState(() {
      _redoStack.add(_manualOffsetMs);
      _manualOffsetMs = _offsetHistory.removeLast();
    });
    _sheetRefresh?.call();
  }

  void _redoOffset() {
    if (_redoStack.isEmpty) return;
    setState(() {
      _offsetHistory.add(_manualOffsetMs);
      _manualOffsetMs = _redoStack.removeLast();
    });
    _sheetRefresh?.call();
  }

  void _switchSegment(int i) {
    if (i == _segment || i < 0 || i >= _videos.length) return;
    setState(() {
      _segment = i;
      _prepared = false;
      _playing = false;
      _playerMs = 0;
      _scrubMs = 0;
      _playerDurationMs = 0;
      _playerError = null;
      _frames = const [];
      _manualOffsetMs = 0;
      _offsetHistory.clear();
      _redoStack.clear();
      _activeLap = null;
      _trimLap = null;
      _trimStartVideoMs = null;
      _trimEndVideoMs = null;
      _pendingSeekMs = null;
    });
    _loadFrames();
    _prepareCurrent();
  }

  Future<void> _deleteCurrentVideo() async {
    final path = _currentPath;
    if (path.isEmpty) return;
    final s = S.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('解除视频关联？', 'Unlink this video?')),
        content: Text(
          s.t(
            '只会把这段视频从当前行程移除，不会删除手机里的原文件。',
            'The clip is removed from this trip; the original file is kept.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(s.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(s.t('解除关联', 'Unlink')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final paths = <String>[..._videos]..remove(path);
    final updated = await widget.store.updateTripVideoPaths(trip.id, paths);
    if (!mounted) return;
    if (updated == null) {
      showAppNotice(
        context,
        s.t('解除关联失败', 'Unlink failed'),
        AppNoticeKind.error,
      );
      return;
    }
    if (updated.videoPaths.isEmpty) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() {
      _trip = updated;
      _segment = 0;
      _manualOffsetMs = 0;
      _scrubMs = 0;
      _playerMs = 0;
      _activeLap = null;
      _trimLap = null;
      _trimStartVideoMs = null;
      _trimEndVideoMs = null;
      _pendingSeekMs = null;
      _offsetHistory.clear();
      _redoStack.clear();
      _frames = const [];
    });
    _loadFrames();
    _prepareCurrent();
  }

  // ---- 底部弹层 ----
  void _showSyncSheet() {
    final s = S.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141416),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          _sheetRefresh = () => refresh(() {});
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              16,
              14,
              16,
              20 + MediaQuery.of(ctx).padding.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.t('调整画面对齐', 'Adjust video sync'),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                Text(
                  s.t(
                    '拖动按钮逐帧微调；正偏移 = 视频画面前移。',
                    'Fine-tune the offset; positive = video ahead.',
                  ),
                  style: const TextStyle(color: Colors.white54, fontSize: 11.5),
                ),
                const SizedBox(height: 10),
                if (_videos.length > 1) ...[
                  Text(
                    s.t('视频段', 'Segment'),
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(height: 6),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < _videos.length; i++)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text('${i + 1}'),
                              selected: _segment == i,
                              onSelected: (_) {
                                _switchSegment(i);
                                refresh(() {});
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E1E20),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _fmtOffset(_offsetMs),
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (final d in <int>[-10000, -1000, -100])
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () => _bumpOffset(d),
                            child: Text(
                              _fmtOffset(d),
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (final d in <int>[100, 1000, 10000])
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () => _bumpOffset(d),
                            child: Text(
                              _fmtOffset(d),
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          _bumpOffset(-_manualOffsetMs);
                          refresh(() {});
                        },
                        icon: const Icon(Icons.restart_alt, size: 16),
                        label: Text(s.t('恢复自动对齐', 'Reset to auto')),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  s.t(
                    '自动对齐：${_fmtOffset(_autoOffset(_currentPath))}（文件名开录时间）',
                    'Auto offset: ${_fmtOffset(_autoOffset(_currentPath))}',
                  ),
                  style: const TextStyle(color: Colors.white38, fontSize: 10.5),
                ),
                if (_lastAlignSummary != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      '多源对齐：$_lastAlignSummary',
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 10.5,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    ).whenComplete(() => _sheetRefresh = null);
  }

  void _showHudSheet() {
    final s = S.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141416),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          _sheetRefresh = () => refresh(() {});
          void toggle(VoidCallback fn) {
            setState(fn);
            refresh(() {});
          }

          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              16,
              14,
              16,
              20 + MediaQuery.of(ctx).padding.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.t('画面上显示什么', 'What to show on screen'),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
                Text(
                  s.t('版式', 'Style'),
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final st in HudStyle.values)
                      ChoiceChip(
                        label: Text(st.label),
                        selected: _style == st,
                        onSelected: (_) => toggle(() => _style = st),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                _toggle('速度', _showSpeed, (v) => toggle(() => _showSpeed = v)),
                _toggle('圈号 / 圈时', _showLap, (v) => toggle(() => _showLap = v)),
                _toggle('G 值', _showG, (v) => toggle(() => _showG = v)),
                _toggle(
                  'G 圆环',
                  _showGCircle,
                  (v) => toggle(() => _showGCircle = v),
                ),
                if (trip.mode == TripMode.moto)
                  _toggle('倾角', _showLean, (v) => toggle(() => _showLean = v)),
                _toggle(
                  '品牌角标',
                  _showBrand,
                  (v) => toggle(() => _showBrand = v),
                ),
                if (_style != HudStyle.minimal)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      s.t(
                        '带 * 的踏板值由 GPS 加减速估算；没有 OBD 转速或档位数据时显示 —。',
                        '* pedals are GPS estimates; unavailable RPM or gear is shown as —.',
                      ),
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 10.5,
                      ),
                    ),
                  ),
                if (_style == HudStyle.minimal &&
                    (_showLap || _showG || _showGCircle || _showLean))
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      s.t(
                        '极简版式通常只留速度与品牌角标，勾选项仍会生效。',
                        'Minimal style usually keeps speed and brand only.',
                      ),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary
                            .withValues(alpha: 0.85),
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    ).whenComplete(() => _sheetRefresh = null);
  }

  void _showExportSheet() {
    final s = S.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141416),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) {
          _sheetRefresh = () => refresh(() {});
          final laps = _laps;
          return Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              14,
              16,
              20 + MediaQuery.of(ctx).viewInsets.bottom,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.t('导出 HUD 成片', 'Export HUD video'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                  Text(
                    s.t('从第几圈开始', 'Start from lap'),
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: Text(s.t('行程开始', 'Trip start')),
                        selected:
                            _trimLap == null &&
                            _trimStartVideoMs == null &&
                            _trimEndVideoMs == null,
                        onSelected: (_) {
                          setState(() {
                            _trimLap = null;
                            _trimStartVideoMs = null;
                            _trimEndVideoMs = null;
                          });
                          refresh(() {});
                        },
                      ),
                      for (final l in laps)
                        ChoiceChip(
                          label: Text('Lap${l.number}'),
                          selected: _trimLap == l.number,
                          onSelected: (_) {
                            setState(() {
                              _trimLap = l.number;
                              _activeLap = l.number;
                              _trimStartVideoMs = null;
                              _trimEndVideoMs = null;
                            });
                            refresh(() {});
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    s.t('输出清晰度', 'Resolution'),
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: Text(s.t('原画质', 'Original')),
                        selected: _burnHeight == null,
                        onSelected: (_) {
                          setState(() => _burnHeight = null);
                          refresh(() {});
                        },
                      ),
                      ChoiceChip(
                        label: const Text('1080p'),
                        selected: _burnHeight == 1080,
                        onSelected: (_) {
                          setState(() => _burnHeight = 1080);
                          refresh(() {});
                        },
                      ),
                    ],
                  ),
                  if (_videos.length >= 2) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            s.t('多机位画中画', 'Multi-cam picture-in-picture'),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        Switch(
                          value: _pipSegment != null,
                          onChanged: _burning
                              ? null
                              : (on) {
                                  setState(() {
                                    _pipSegment = on
                                        ? (_segment == 0 ? 1 : 0)
                                        : null;
                                  });
                                  refresh(() {});
                                },
                        ),
                      ],
                    ),
                    if (_pipSegment != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        s.t('副视角', 'Secondary angle'),
                        style: const TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (var i = 0; i < _videos.length; i++)
                            if (i != _segment)
                              ChoiceChip(
                                label: Text(s.t('第 ${i + 1} 段', 'Segment ${i + 1}')),
                                selected: _pipSegment == i,
                                onSelected: (_) {
                                  setState(() => _pipSegment = i);
                                  refresh(() {});
                                },
                              ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        s.t('小窗位置', 'PIP position'),
                        style: const TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final c in PipCorner.values)
                            ChoiceChip(
                              label: Text(
                                switch (c) {
                                  PipCorner.topLeft => s.t('左上', 'Top left'),
                                  PipCorner.topRight => s.t('右上', 'Top right'),
                                  PipCorner.bottomLeft => s.t('左下', 'Bottom left'),
                                  PipCorner.bottomRight => s.t('右下', 'Bottom right'),
                                },
                              ),
                              selected: _pipCorner == c,
                              onSelected: (_) {
                                setState(() => _pipCorner = c);
                                refresh(() {});
                              },
                            ),
                        ],
                      ),
                    ],
                  ],
                  const SizedBox(height: 12),
                  if (_burning) ...[
                    LinearProgressIndicator(value: _burnProgress),
                    const SizedBox(height: 6),
                    Text('烧录中 ${(_burnProgress * 100).toStringAsFixed(0)}%'
                      '${_burnEncoder.isEmpty ? '' : ' · $_burnEncoder'}',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      height: 40,
                      child: OutlinedButton(
                        onPressed: _cancelBurn,
                        child: Text(s.t('取消烧录', 'Cancel')),
                      ),
                    ),
                  ] else ...[
                    SizedBox(
                      width: double.infinity,
                      height: 46,
                      child: FilledButton.icon(
                        onPressed:
                            _videos.length >= 2 && _pipSegment != null
                                ? _burnPipInApp
                                : _burnInApp,
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF1B1B1E),
                          foregroundColor: Colors.white,
                          side: BorderSide(
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                        icon: const Icon(
                          Icons.movie_creation_outlined,
                          size: 18,
                        ),
                        label: Text(
                          _videos.length >= 2 && _pipSegment != null
                              ? s.t('开始合成画中画（手机内出片）', 'Burn PIP in-app')
                              : s.t('开始烧录（手机内出片）', 'Burn in-app'),
                        ),
                      ),
                    ),
                    if (_burnOutput != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E1E20),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${s.t('成片已生成', 'Output ready')}\n$_burnOutput',
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: Colors.white60,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 42,
                              child: OutlinedButton.icon(
                                onPressed: _shareBurn,
                                icon: const Icon(Icons.ios_share, size: 16),
                                label: Text(s.t('分享成片', 'Share')),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SizedBox(
                              height: 42,
                              child: FilledButton.icon(
                                onPressed: _publishToFeed,
                                icon: const Icon(Icons.publish, size: 16),
                                label: Text(s.t('发布到动态', 'Publish to Feed')),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (_burnError != null) ...[
                      const SizedBox(height: 8),
                      _warn(
                        '${s.t('烧录失败', 'Burn failed')}：$_burnError\n'
                        '${s.t('个别机型的硬件编码器不兼容，可改用三件套到电脑合成。', 'Some hardware encoders are incompatible; use the 3-file export.')}',
                      ),
                    ],
                  ],
                  const SizedBox(height: 8),
                  Text('手机烧录会重新编码：1080p 更快、体积更小；原画质更慢也更热，'
                    '4K 长片建议用电脑合成。',
                    style: TextStyle(
                      color: Colors.white38,
                      fontSize: 11,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    height: 46,
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _exporting
                          ? null
                          : () async {
                              await _export();
                              if (mounted) refresh(() {});
                            },
                      icon: _exporting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.computer, size: 18),
                      label: Text(_exporting ? '正在生成…' : '导出三件套（电脑合成）'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 46,
                    width: double.infinity,
                    child: FilledButton.tonalIcon(
                      onPressed: _exporting || _highlights.isEmpty
                          ? null
                          : _exportHighlights,
                      icon: const Icon(Icons.auto_awesome, size: 18),
                      label: Text(_exporting ? '正在导出高光…' : '导出高光合集 · Top ${_highlights.length}'),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text('三件套：HUD 字幕轨（.ass）+ 数据轨（.json）+ 合成说明（.txt），'
                    '连同原视频一起分享。电脑上一条 ffmpeg 命令即可烧录，4K 素材原样保留。',
                    style: TextStyle(
                      color: Colors.white38,
                      fontSize: 11,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(() => _sheetRefresh = null);
  }

  String _fmtOffset(int ms) {
    final sign = ms < 0 ? '-' : '+';
    final abs = ms.abs();
    if (abs >= 10000) return '$sign${(abs / 1000).round()}s';
    return '$sign${(abs / 1000).toStringAsFixed(1)}s';
  }

  String _fmtClock(int ms) {
    final total = ms < 0 ? 0 : ms;
    final m = total ~/ 60000;
    final sec = (total % 60000) / 1000;
    return '$m:${sec.toStringAsFixed(1).padLeft(4, '0')}';
  }

  Widget _warn(String text) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Colors.orange.withValues(alpha: 0.15),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: Colors.orange.withValues(alpha: 0.5)),
    ),
    child: Text(
      text,
      style: const TextStyle(color: Colors.white, fontSize: 12, height: 1.5),
    ),
  );

  Widget _toggle(String label, bool value, ValueChanged<bool> onChanged) {
    return FilterChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: value,
      onSelected: onChanged,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  /// 预览与 ASS 共用 _HudFrame：底部速度/档位/转速/刹车/油门，
  /// 右侧为真实轨迹与车辆位置，右下显示合成 G。
  Widget _hudOverlay(_HudFrame f) {
    final minimal = _style == HudStyle.minimal;
    final accent = Theme.of(context).colorScheme.primary;
    final estimated = f.pedalsEstimated ? '*' : '';
    return Stack(
      children: [
        if (!minimal && _trackShape.length > 1)
          Positioned(
            right: 8,
            top: 30,
            width: 74,
            height: 88,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _HudTrackPainter(
                  shape: _trackShape,
                  position: f.trackPosition,
                  accent: accent,
                ),
              ),
            ),
          ),
        if (!minimal && _showG)
          Positioned(
            right: 10,
            bottom: 58,
            child: _hudMetric('G', f.g.toStringAsFixed(2), valueSize: 20),
          ),
        if (!minimal && _showGCircle)
          Positioned(
            left: 10,
            bottom: 74,
            width: 60,
            height: 60,
            child: IgnorePointer(
              child: CustomPaint(
                painter: GCirlcePainter(
                  f.longG,
                  f.latG,
                  const [],
                  0.3,
                  true,
                  Colors.white,
                ),
              ),
            ),
          ),
        if (!minimal && _leanEnabled)
          Positioned(
            right: 10,
            bottom: 86,
            child: _hudMetric(
              '倾角',
              '${f.lean.toStringAsFixed(0)}°',
              valueSize: 15,
            ),
          ),
        if (_showLap)
          Positioned(
            left: 10,
            bottom: minimal ? 48 : 56,
            child: Text(
              f.lapNo > 0
                  ? 'L${f.lapNo.toString().padLeft(2, '0')}  ${_fmtLap(f.lapElapsedMs)}'
                  : '发车圈',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.w600,
                shadows: [Shadow(color: Colors.black87, blurRadius: 4)],
              ),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            height: minimal ? 46 : 52,
            padding: const EdgeInsets.fromLTRB(9, 5, 9, 4),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00101010), Color(0xD9101010)],
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (_showSpeed)
                  SizedBox(
                    width: 76,
                    height: 38,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.bottomLeft,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            f.speedKmh.toStringAsFixed(0),
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: minimal ? 28 : 32,
                              height: 0.95,
                              fontWeight: FontWeight.w800,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              shadows: const [
                                Shadow(color: Colors.black54, blurRadius: 5),
                              ],
                            ),
                          ),
                          const Padding(
                            padding: EdgeInsets.only(left: 3, bottom: 3),
                            child: Text(
                              'km/h',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 8,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (!minimal) ...[
                  SizedBox(
                    width: 34,
                    child: _hudMetric('档位', '—', valueSize: 18),
                  ),
                  SizedBox(
                    width: 64,
                    child: _hudMetric(
                      '转速',
                      f.rpm == null ? '—' : f.rpm!.toStringAsFixed(0),
                      valueSize: 15,
                    ),
                  ),
                  Expanded(child: _hudPedal('刹车$estimated', f.brake, accent)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _hudPedal('油门$estimated', f.throttle, accent),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_showBrand)
          const Positioned(
            right: 9,
            top: 8,
            child: Text(
              'DriveTrack',
              style: TextStyle(
                color: Colors.white60,
                fontSize: 8,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );
  }

  Widget _hudMetric(String label, String value, {double valueSize = 16}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(color: Colors.white60, fontSize: 8)),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 1,
          style: TextStyle(
            color: Colors.white,
            fontSize: valueSize,
            height: 1,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
            shadows: const [Shadow(color: Colors.black87, blurRadius: 4)],
          ),
        ),
      ],
    );
  }

  Widget _hudPedal(String label, double? value, Color accent) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(color: Colors.white60, fontSize: 8),
              ),
            ),
            Text(
              value == null ? '—' : '${(value * 100).round()}%',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 9,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: value?.clamp(0.0, 1.0),
            minHeight: 3,
            backgroundColor: Colors.white24,
            valueColor: AlwaysStoppedAnimation<Color>(accent),
          ),
        ),
      ],
    );
  }
}

class _HudTrackPainter extends CustomPainter {
  const _HudTrackPainter({
    required this.shape,
    required this.position,
    required this.accent,
  });

  final List<Offset> shape;
  final Offset position;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    if (shape.length < 2 || size.width <= 0 || size.height <= 0) return;
    const inset = 8.0;
    Offset map(Offset p) => Offset(
      inset + p.dx * (size.width - inset * 2),
      inset + p.dy * (size.height - inset * 2),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0, size.width, size.height),
        const Radius.circular(8),
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.42),
    );
    final outline = Path()..moveTo(map(shape.first).dx, map(shape.first).dy);
    for (final p in shape.skip(1)) {
      final q = map(p);
      outline.lineTo(q.dx, q.dy);
    }
    canvas.drawPath(
      outline,
      Paint()
        ..color = Colors.black54
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      outline,
      Paint()
        ..color = Colors.white70
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeJoin = StrokeJoin.round,
    );
    var nearest = 0;
    var nearestDistance = double.infinity;
    for (var i = 0; i < shape.length; i++) {
      final d = (shape[i] - position).distanceSquared;
      if (d < nearestDistance) {
        nearestDistance = d;
        nearest = i;
      }
    }
    final driven = Path()..moveTo(map(shape.first).dx, map(shape.first).dy);
    for (final p in shape.take(nearest + 1).skip(1)) {
      final q = map(p);
      driven.lineTo(q.dx, q.dy);
    }
    final current = map(position);
    driven.lineTo(current.dx, current.dy);
    canvas.drawPath(
      driven,
      Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(current, 4, Paint()..color = accent);
    canvas.drawCircle(current, 2, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant _HudTrackPainter old) =>
      old.shape != shape || old.position != position || old.accent != accent;
}

class _HudFrame {
  const _HudFrame({
    required this.speedKmh,
    required this.g,
    required this.longG,
    required this.latG,
    required this.lean,
    required this.lapNo,
    required this.lapElapsedMs,
    required this.tripElapsedMs,
    required this.rpm,
    required this.brake,
    required this.throttle,
    required this.pedalsEstimated,
    required this.trackPosition,
  });

  final double speedKmh;
  final double g;
  final double longG;
  final double latG;
  final double lean;
  final int lapNo;
  final int lapElapsedMs;
  final int tripElapsedMs;
  final double? rpm;
  final double? brake;
  final double? throttle;
  final bool pedalsEstimated;
  final Offset trackPosition;
}

/// 时间轴：刻度 + 当前刻度蓝色高亮 + 白色游标 + "Lap N" 标签。
class _TimelinePainter extends CustomPainter {
  _TimelinePainter({
    required this.durationMs,
    required this.positionMs,
    required this.accent,
    required this.labelStyle,
    this.lapLabel,
    this.trimStartMs,
    this.trimEndMs,
    this.highlights = const [],
  });

  final int durationMs;
  final int positionMs;
  final int? trimStartMs;
  final int? trimEndMs;
  final Color accent;

  /// 页面默认文字样式（字体族从这里继承）。
  final TextStyle labelStyle;
  final String? lapLabel;

  /// 自动高光段（时间相对 Trip 起点，paint 时已换算成视频时间）。
  final List<HighlightEvent> highlights;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0) return;
    final w = size.width;
    final dur = durationMs <= 0 ? 1 : durationMs;
    double x(int ms) => (ms.clamp(0, dur) / dur) * w;

    // 刻度：自适应步长，保证不超过 6 个标签。
    var stepMs = 300000;
    for (final s in <int>[1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800]) {
      if (dur / (s * 1000) <= 6) {
        stepMs = s * 1000;
        break;
      }
    }
    final labelStyle = this.labelStyle.copyWith(
      color: const Color(0xFFDADADA),
      fontSize: 12,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final centerStyle = labelStyle.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w700,
    );

    // 参考图：只有离播放头最近的那个刻度被蓝色圆角块托起，
    // 不是整段选区，避免盖住相邻标签。
    final ticks = <int>[];
    for (var ms = 0; ms <= dur; ms += stepMs) {
      ticks.add(ms);
    }
    var nearest = 0;
    var nearestDist = double.infinity;
    for (var i = 0; i < ticks.length; i++) {
      final d = (x(ticks[i]) - x(positionMs)).abs();
      if (d < nearestDist) {
        nearestDist = d;
        nearest = i;
      }
    }
    for (final ms in ticks) {
      final px = x(ms);
      final inSel = ms == ticks[nearest];
      final tp = TextPainter(
        text: TextSpan(text: _tl(ms), style: inSel ? centerStyle : labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      var tx = px - tp.width / 2;
      if (tx < 0) tx = 0;
      if (tx + tp.width > w) tx = w - tp.width;
      if (inSel) {
        canvas.drawRRect(
          RRect.fromLTRBR(
            tx - 6,
            1,
            tx + tp.width + 6,
            27,
            const Radius.circular(5),
          ),
          Paint()..color = accent,
        );
      }
      tp.paint(canvas, Offset(tx, 6));
      // 小圆点刻度，参考图两个标签之间各点一个。
      if (ms + stepMs <= dur) {
        final mid = x(ms + stepMs ~/ 2);
        canvas.drawCircle(
          Offset(mid, 22),
          1,
          Paint()..color = const Color(0xFF8A8A8A),
        );
      }
    }

    // 裁切区外压暗，两侧手柄可直接拖动。
    final trimStart = trimStartMs;
    final trimEnd = trimEndMs;
    final mask = Paint()..color = Colors.black.withValues(alpha: 0.58);
    if (trimStart != null) {
      canvas.drawRect(
        Rect.fromLTWH(0, 28, x(trimStart), size.height - 28),
        mask,
      );
    }
    if (trimEnd != null) {
      final right = x(trimEnd);
      canvas.drawRect(
        Rect.fromLTWH(right, 28, w - right, size.height - 28),
        mask,
      );
    }
    final handlePaint = Paint()
      ..color = accent
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    if (trimStart != null) {
      final hx = x(trimStart);
      canvas.drawLine(Offset(hx, 31), Offset(hx, size.height - 3), handlePaint);
    }
    if (trimEnd != null) {
      final hx = x(trimEnd);
      canvas.drawLine(Offset(hx, 31), Offset(hx, size.height - 3), handlePaint);
    }

    // 自动高光：绿色竖线标记高光起点 + 半透明绿段覆盖时长。
    if (highlights.isNotEmpty) {
      final hlPaint = Paint()
        ..color = const Color(0xFF00E676).withValues(alpha: 0.22);
      final hlLine = Paint()
        ..color = const Color(0xFF00E676)
        ..strokeWidth = 1.5;
      for (final hl in highlights) {
        final hx1 = x(hl.startMs);
        final hx2 = x(hl.endMs);
        // 段背景
        canvas.drawRect(
          Rect.fromLTWH(hx1, 28, (hx2 - hx1).clamp(2.0, w - hx1), size.height - 28),
          hlPaint,
        );
        // 起点竖线
        canvas.drawLine(
          Offset(hx1, 28),
          Offset(hx1, size.height - 3),
          hlLine,
        );
      }
    }

    // 游标：贯穿时间轴的白色竖线。
    final cx = x(positionMs);
    canvas.drawLine(
      Offset(cx, 0),
      Offset(cx, size.height),
      Paint()
        ..color = Colors.white
        ..strokeWidth = 1.6,
    );

    // 圈标签：参考图在游标下沿贴一个浅灰圆角块。
    final lbl = lapLabel;
    if (lbl != null) {
      final tp = TextPainter(
        text: TextSpan(
          text: lbl,
          style: this.labelStyle.copyWith(
            color: const Color(0xFF111111),
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final boxW = tp.width + 12;
      final left = (cx - boxW / 2).clamp(0.0, w - boxW);
      final rect = RRect.fromLTRBR(
        left,
        30,
        left + boxW,
        48,
        const Radius.circular(3),
      );
      canvas.drawRRect(rect, Paint()..color = const Color(0xFFE9E9E9));
      tp.paint(canvas, Offset(left + 6, 32));
    }
  }

  String _tl(int ms) {
    final total = ms ~/ 1000;
    return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
  }

  @override
  bool shouldRepaint(covariant _TimelinePainter old) =>
      old.durationMs != durationMs ||
      old.positionMs != positionMs ||
      old.trimStartMs != trimStartMs ||
      old.trimEndMs != trimEndMs ||
      old.accent != accent ||
      old.labelStyle != labelStyle ||
      old.lapLabel != lapLabel;
}

/// 速度曲线：参考图是蓝色实心带，底部一条亮边。
class _CurvePainter extends CustomPainter {
  _CurvePainter({
    required this.samples,
    required this.positionRatio,
    required this.accent,
    this.trimStartRatio,
    this.trimEndRatio,
  });

  /// 归一化时间（0-1）× 速度（km/h）。
  final List<Offset> samples;
  final double positionRatio;
  final double? trimStartRatio;
  final double? trimEndRatio;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height;
    final w = size.width;
    if (samples.isEmpty || w <= 0) return;
    var maxV = 1.0;
    for (final p in samples) {
      if (p.dy > maxV) maxV = p.dy;
    }
    final path = Path();
    final top = h - 6;
    path.moveTo(0, top);
    for (final p in samples) {
      final px = p.dx * w;
      final py = top - (p.dy / maxV).clamp(0.0, 1.0) * (h - 12);
      path.lineTo(px, py);
    }
    path.lineTo(w, top);
    path.close();
    final rect = Rect.fromLTWH(0, 0, w, h);
    canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            accent.withValues(alpha: 0.42),
            accent.withValues(alpha: 0.14),
          ],
        ).createShader(rect),
    );
    // 底部亮边（参考图的蓝色横条）。
    canvas.drawRect(Rect.fromLTWH(0, h - 3, w, 3), Paint()..color = accent);
    final trimStart = trimStartRatio;
    final trimEnd = trimEndRatio;
    final mask = Paint()..color = Colors.black.withValues(alpha: 0.62);
    if (trimStart != null) {
      canvas.drawRect(Rect.fromLTWH(0, 0, trimStart * w, h), mask);
    }
    if (trimEnd != null) {
      final right = trimEnd * w;
      canvas.drawRect(Rect.fromLTWH(right, 0, w - right, h), mask);
    }
    final handlePaint = Paint()
      ..color = accent
      ..strokeWidth = 3;
    if (trimStart != null) {
      final hx = trimStart * w;
      canvas.drawLine(Offset(hx, 0), Offset(hx, h), handlePaint);
    }
    if (trimEnd != null) {
      final hx = trimEnd * w;
      canvas.drawLine(Offset(hx, 0), Offset(hx, h), handlePaint);
    }
    final cx = positionRatio * w;
    canvas.drawLine(
      Offset(cx, 0),
      Offset(cx, h),
      Paint()
        ..color = Colors.white
        ..strokeWidth = 1.4,
    );
  }

  @override
  bool shouldRepaint(covariant _CurvePainter old) =>
      old.samples != samples ||
      old.positionRatio != positionRatio ||
      old.trimStartRatio != trimStartRatio ||
      old.trimEndRatio != trimEndRatio ||
      old.accent != accent;
}

class _CursorLinePainter extends CustomPainter {
  _CursorLinePainter({
    required this.ratio,
    this.trimStartRatio,
    this.trimEndRatio,
    this.accent = Colors.white,
  });

  final double ratio;
  final double? trimStartRatio;
  final double? trimEndRatio;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final mask = Paint()..color = Colors.black.withValues(alpha: 0.62);
    final start = trimStartRatio;
    final end = trimEndRatio;
    if (start != null) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, start * size.width, size.height),
        mask,
      );
    }
    if (end != null) {
      final right = end * size.width;
      canvas.drawRect(
        Rect.fromLTWH(right, 0, size.width - right, size.height),
        mask,
      );
    }
    final handlePaint = Paint()
      ..color = accent
      ..strokeWidth = 3;
    if (start != null) {
      final hx = start * size.width;
      canvas.drawLine(Offset(hx, 0), Offset(hx, size.height), handlePaint);
    }
    if (end != null) {
      final hx = end * size.width;
      canvas.drawLine(Offset(hx, 0), Offset(hx, size.height), handlePaint);
    }
    final x = ratio.clamp(0.0, 1.0) * size.width;
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.9)
        ..strokeWidth = 1.4,
    );
  }

  @override
  bool shouldRepaint(covariant _CursorLinePainter old) =>
      old.ratio != ratio ||
      old.trimStartRatio != trimStartRatio ||
      old.trimEndRatio != trimEndRatio ||
      old.accent != accent;
}

/// 缩略帧条上的分圈区间：普通圈画淡灰底条与边界竖线，
/// 最佳圈画主色底条 + 浅色高亮，方便直接在帧条上定位分圈。
class _LapBandPainter extends CustomPainter {
  const _LapBandPainter({
    required this.durationMs,
    required this.laps,
    required this.tripStartMs,
    required this.offsetMs,
    required this.bestLapNumber,
    required this.accent,
  });

  final int durationMs;
  final List<Lap> laps;
  final int tripStartMs;
  final int offsetMs;
  final int? bestLapNumber;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    if (durationMs <= 0 || laps.isEmpty || size.width <= 0) return;
    final w = size.width;
    final h = size.height;
    for (final lap in laps) {
      final start = (lap.startMs - tripStartMs - offsetMs).clamp(0, durationMs);
      final end = (lap.endMs - tripStartMs - offsetMs).clamp(0, durationMs);
      // 段太窄（不足满宽 0.4%）不画，避免糊成一条。
      if (end - start < durationMs * 0.004) continue;
      final x0 = start / durationMs * w;
      final x1 = end / durationMs * w;
      final isBest = lap.number == bestLapNumber;
      if (isBest) {
        canvas.drawRect(
          Rect.fromLTRB(x0, 0, x1, h),
          Paint()..color = accent.withValues(alpha: 0.10),
        );
      }
      final barH = isBest ? 4.0 : 2.0;
      canvas.drawRect(
        Rect.fromLTRB(x0, h - barH, x1, h),
        Paint()..color = isBest ? accent : Colors.white.withValues(alpha: 0.28),
      );
      // 圈起点竖线（不画最左端，避免和裁切遮罩边框重叠）。
      if (x0 > 1) {
        canvas.drawLine(
          Offset(x0, 0),
          Offset(x0, h),
          Paint()
            ..color = Colors.white.withValues(alpha: 0.35)
            ..strokeWidth = 1,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_LapBandPainter old) =>
      old.durationMs != durationMs ||
      old.laps != laps ||
      old.tripStartMs != tripStartMs ||
      old.offsetMs != offsetMs ||
      old.bestLapNumber != bestLapNumber ||
      old.accent != accent;
}

/// 平台视图不可用 / 文件缺失时的视频位（不伪造画面）。
class _PreviewPlaceholder extends StatelessWidget {
  const _PreviewPlaceholder();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Color(0xFF151515),
      child: Center(
        child: Icon(Icons.play_circle_outline, size: 40, color: Colors.white24),
      ),
    );
  }
}

/// 关联路径在磁盘上不存在时的占位：说明原因并给出重新导入入口。
class _MissingVideoPlaceholder extends StatelessWidget {
  const _MissingVideoPlaceholder({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return ColoredBox(
      color: const Color(0xFF151515),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_outlined,
                size: 34,
                color: Colors.white38,
              ),
              const SizedBox(height: 8),
              Text(
                s.t('视频文件不存在或已被移动', 'Video file missing or moved'),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Colors.white70,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                s.t(
                  '请重新导入这段素材后再继续对齐与导出。',
                  'Import the clip again to sync and export.',
                ),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 11,
                  color: Colors.white38,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: onRetry,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.video_library_outlined, size: 16),
                label: Text(s.t('重新导入视频', 'Import again')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 底部圈选择按钮：选中实心主题色，未选中深灰。
class _LapChip extends StatelessWidget {
  const _LapChip({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? accent.withValues(alpha: 0.18)
          : const Color(0xFF1B1B1E),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected ? accent : Colors.white.withValues(alpha: 0.08),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          alignment: Alignment.center,
          constraints: const BoxConstraints(minWidth: 64),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          height: 46,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: selected ? accent : const Color(0xFFD4D4D4),
            ),
          ),
        ),
      ),
    );
  }
}
