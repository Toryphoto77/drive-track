/// 多机位绝对 UTC 时间基准统一（纯 Dart，无 Flutter / FFmpeg 依赖，可单测）。
///
/// 解决的问题：画中画把主视角 + 副视角按行程时间轴对齐时，原来只用
/// `trip_<文件创建ms>.mp4` 文件名时间戳。文件名时间是本机时钟写下的，
/// 与相机真实开录时刻可能有秒级偏差；两台运动相机各自为政时，这个偏差
/// 还会不一样，导致画中画叠加错位。
///
/// 本模块把每段视频的「相机自己记录的绝对 UTC 开录时刻」（GoPro GPMD 的
/// GPSU / DJI djmd 的 utcText，由调用方解析后传入）与文件名时间放在一起，
/// 统一换算成相对行程起点的偏移，并做两层把关：
/// 1. 单段合理性：UTC 必须落在行程窗口附近（前后各 [windowToleranceMs]），
///    且与文件名时间差不超过 24h；否则该段视为无有效 UTC。
/// 2. 跨段时钟一致性：各段「UTC − 文件名时间」的修正量若相差超过
///    [clockConflictMs]，说明至少有台相机/本机时钟不同步。此时**整组降级**
///    到文件名基准，绝不混用两种时钟制造伪精确，并置 [hasConflict]=true
///    让界面如实提示。
///
/// 法律边界：同步锚点全部来自相机写入文件的元数据 / 本机文件名时间，
/// 不做任何画面识别、不识别车手身份、不把视觉地标当锚点。
/// 这与「神经网络 + 视觉地标 + 绝对时间」那类赛事转播方案是不同技术路线。
library;

/// 一段视频在行程时间轴上的时间来源。
enum TimebaseKind {
  /// 采信相机元数据里的绝对 UTC。
  cameraUtc,

  /// 文件名 `trip_<ms>` 时间（本机时钟）。
  filename,

  /// 文件名也解析不出来，按段序号估算（最低可信）。
  estimated,
}

/// 一段视频的时间基准输入。
class CameraTimebaseSegment {
  /// 视频路径（仅用于标识，模块不读文件）。
  final String path;

  /// 文件名 `trip_<ms>` 里的本机毫秒时间戳；解析失败传 null。
  final int? fileCreatedMs;

  /// 相机元数据给出的绝对 UTC 开录时刻（epoch ms）；无则传 null。
  final int? cameraStartUtcMs;

  /// UTC 来源说明（如 'GoPro GPMD' / 'DJI djmd'），仅供 UI 显示。
  final String? utcSource;

  /// 段序号，用于文件名不可解析时的估算。
  final int index;

  const CameraTimebaseSegment({
    required this.path,
    required this.fileCreatedMs,
    required this.cameraStartUtcMs,
    required this.index,
    this.utcSource,
  });
}

/// 一段视频解析后的时间基准结果。
class ResolvedTimebase {
  final String path;

  /// 相对行程起点的偏移（ms，>=0）。
  final int offsetMs;

  /// 时间来源。
  final TimebaseKind kind;

  /// 来源说明（UTC 来源或估算说明）。
  final String source;

  const ResolvedTimebase({
    required this.path,
    required this.offsetMs,
    required this.kind,
    required this.source,
  });

  bool get isEstimated => kind == TimebaseKind.estimated;
  bool get isCameraUtc => kind == TimebaseKind.cameraUtc;
}

/// 整组多机位时间基准的解析结果。
class MulticamTimebaseResult {
  /// 与输入段一一对应、顺序一致。
  final List<ResolvedTimebase> tracks;

  /// 跨段时钟是否冲突（冲突时已整体降级到文件名基准）。
  final bool hasConflict;

  /// 供 UI 显示的一句话说明。
  final String note;

  const MulticamTimebaseResult({
    required this.tracks,
    required this.hasConflict,
    required this.note,
  });

  bool get allCameraUtc =>
      tracks.isNotEmpty && tracks.every((t) => t.isCameraUtc);
}

const int _kDefaultWindowToleranceMs = 5 * 60 * 1000;
const int _kDefaultClockConflictMs = 2000;
const int _kDefaultSegmentMaxMs = 10 * 60 * 1000;

/// 把多段视频的时间基准统一到行程时间轴。
///
/// [tripStartMs]/[tripEndMs] 是行程在本机时钟上的起止绝对毫秒。
/// 任一段的 UTC 若超出行程窗口或修正量异常，该段单独降级；
/// 若有效 UTC 之间互相矛盾（时钟不同步），整组降级并标注冲突。
MulticamTimebaseResult resolveMulticamTimebase({
  required List<CameraTimebaseSegment> segments,
  required int tripStartMs,
  required int tripEndMs,
  int windowToleranceMs = _kDefaultWindowToleranceMs,
  int clockConflictMs = _kDefaultClockConflictMs,
  int segmentMaxMs = _kDefaultSegmentMaxMs,
}) {
  if (segments.isEmpty) {
    return const MulticamTimebaseResult(
      tracks: [],
      hasConflict: false,
      note: '没有可对齐的视频段',
    );
  }
  final tripDuration = tripEndMs - tripStartMs;

  // 1) 逐段算出文件名偏移（相对行程起点），并判断 UTC 是否可信。
  final fileOffsets = <int>[];
  final estimatedFlags = <bool>[];
  final corrections = <int?>[];
  for (final s in segments) {
    final fileMs = s.fileCreatedMs;
    final inRange = fileMs != null &&
        tripDuration > 0 &&
        fileMs - tripStartMs >= -10000 &&
        fileMs - tripStartMs <= tripDuration;
    final fileOffset = inRange
        ? (fileMs - tripStartMs).clamp(0, tripDuration)
        : s.index * segmentMaxMs;
    fileOffsets.add(fileOffset);
    estimatedFlags.add(!inRange);

    final utc = s.cameraStartUtcMs;
    int? correction;
    if (utc != null &&
        utc >= tripStartMs - windowToleranceMs &&
        utc <= tripEndMs + windowToleranceMs &&
        fileMs != null) {
      final c = utc - fileMs;
      if (c.abs() <= 24 * 60 * 60 * 1000) correction = c;
    }
    corrections.add(correction);
  }

  // 2) 跨段时钟一致性：所有有效修正量两两之差不得超过阈值。
  final validCorrections = corrections.whereType<int>().toList();
  var hasConflict = false;
  if (validCorrections.length > 1) {
    final min = validCorrections.reduce((a, b) => a < b ? a : b);
    final max = validCorrections.reduce((a, b) => a > b ? a : b);
    if (max - min > clockConflictMs) hasConflict = true;
  }

  // 3) 生成结果。冲突时整组用文件名；否则逐段优先 UTC。
  final tracks = <ResolvedTimebase>[];
  for (var i = 0; i < segments.length; i++) {
    final s = segments[i];
    final correction = hasConflict ? null : corrections[i];
    if (correction != null && s.cameraStartUtcMs != null) {
      final offset = s.cameraStartUtcMs! - tripStartMs;
      tracks.add(
        ResolvedTimebase(
          path: s.path,
          offsetMs: offset < 0 ? 0 : offset,
          kind: TimebaseKind.cameraUtc,
          source: s.utcSource ?? '相机 UTC',
        ),
      );
    } else if (!estimatedFlags[i]) {
      tracks.add(
        ResolvedTimebase(
          path: s.path,
          offsetMs: fileOffsets[i],
          kind: TimebaseKind.filename,
          source: '文件名时间',
        ),
      );
    } else {
      tracks.add(
        ResolvedTimebase(
          path: s.path,
          offsetMs: fileOffsets[i],
          kind: TimebaseKind.estimated,
          source: '按段序号估算',
        ),
      );
    }
  }

  final note = hasConflict
      ? '检测到机位时钟不一致，已统一回退到文件名时间基准，请勿据此判断毫秒级同步'
      : tracks.every((t) => t.isCameraUtc)
          ? '全部机位按相机 UTC 绝对时间对齐'
          : tracks.any((t) => t.isCameraUtc)
              ? '部分机位无相机 UTC，已混用文件名时间（各段已标注来源）'
              : '无机位 UTC，按文件名时间对齐';
  return MulticamTimebaseResult(
    tracks: tracks,
    hasConflict: hasConflict,
    note: note,
  );
}
