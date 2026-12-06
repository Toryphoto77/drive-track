/// 官方分段 / 弯角数据的核实闭环（本机版）。
///
/// 背景：21 条赛道的官方分段（track_sector_data.dart）当前全部是
/// 估算或待核，没有任何一条标 official。补数据不能靠脑补，这里给一条
/// 可追溯的流程：
///
/// 1) 来源核实：每条证据必须写来源（官网 / FIA / 赛事方文件 / 公开
///    资料链接），来源为空一律拒收；
/// 2) 实测提交：用户可把自己的实测分界点（圈内距离分数）连来源与
///    圈号一起提交，状态为“待审核”；
/// 3) 人工审核：在赛道分析页的“分段数据”入口里逐条采纳 / 驳回，
///    采纳要写审核备注，驳回也要写原因；审核只在本机记录，
///    不伪装成云端审核、不自动上传。
///
/// 只有“已采纳 + 来源非空”的证据才会覆盖内置分段，且覆盖后仍带
/// 来源说明；没有采纳证据时原样返回内置数据（估算 / 待核标注保留）。
import 'dart:convert';
import 'dart:io';

import 'native.dart';
import 'track_sector_data.dart';

/// 证据类型。
enum SectorEvidenceKind {
  /// 官方来源（文件 / 官网公布的分段描述）。
  officialSource,

  /// 用户实测（自己的轨迹量出的分界点）。
  measured,
}

extension SectorEvidenceKindLabel on SectorEvidenceKind {
  String get label => switch (this) {
    SectorEvidenceKind.officialSource => '官方来源',
    SectorEvidenceKind.measured => '用户实测',
  };

  static SectorEvidenceKind fromKey(String? v) =>
      v == 'official' ? SectorEvidenceKind.officialSource : SectorEvidenceKind.measured;
}

/// 审核状态。
enum SectorEvidenceStatus { pending, approved, rejected }

extension SectorEvidenceStatusLabel on SectorEvidenceStatus {
  String get label => switch (this) {
    SectorEvidenceStatus.pending => '待审核',
    SectorEvidenceStatus.approved => '已采纳',
    SectorEvidenceStatus.rejected => '已驳回',
  };

  static SectorEvidenceStatus fromKey(String? v) => switch (v) {
    'approved' => SectorEvidenceStatus.approved,
    'rejected' => SectorEvidenceStatus.rejected,
    _ => SectorEvidenceStatus.pending,
  };
}

/// 一条分段证据。
class SectorEvidence {
  const SectorEvidence({
    required this.id,
    required this.trackId,
    required this.kind,
    required this.boundaries,
    required this.sourceRef,
    this.submitterNote = '',
    required this.submittedAtMs,
    this.lapNumber = 0,
    this.status = SectorEvidenceStatus.pending,
    this.reviewNote = '',
    this.reviewedAtMs,
  });

  final String id;
  final String trackId;
  final SectorEvidenceKind kind;

  /// 两个分界点的圈内距离分数（0~1，严格递增）。
  final List<double> boundaries;

  /// 来源说明（必填；空 = 不受理）。
  final String sourceRef;
  final String submitterNote;
  final int submittedAtMs;

  /// 实测证据来自第几圈；0 = 未填 / 不适用。
  final int lapNumber;

  final SectorEvidenceStatus status;
  final String reviewNote;
  final int? reviewedAtMs;

  bool get isApproved => status == SectorEvidenceStatus.approved;

  SectorEvidence copyWith({
    SectorEvidenceStatus? status,
    String? reviewNote,
    int? reviewedAtMs,
  }) => SectorEvidence(
    id: id,
    trackId: trackId,
    kind: kind,
    boundaries: boundaries,
    sourceRef: sourceRef,
    submitterNote: submitterNote,
    submittedAtMs: submittedAtMs,
    lapNumber: lapNumber,
    status: status ?? this.status,
    reviewNote: reviewNote ?? this.reviewNote,
    reviewedAtMs: reviewedAtMs ?? this.reviewedAtMs,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'trackId': trackId,
    'kind': kind == SectorEvidenceKind.officialSource ? 'official' : 'measured',
    'bounds': boundaries,
    'source': sourceRef,
    'note': submitterNote,
    'at': submittedAtMs,
    'lap': lapNumber,
    'status': status.name,
    'review': reviewNote,
    'reviewedAt': reviewedAtMs,
  };

  static SectorEvidence? fromJson(Map<String, dynamic> j) {
    final id = j['id'] as String?;
    final trackId = j['trackId'] as String?;
    if (id == null || id.isEmpty || trackId == null || trackId.isEmpty) {
      return null;
    }
    final bounds = ((j['bounds'] as List?) ?? [])
        .map((e) => (e as num).toDouble())
        .toList();
    if (!isValidBoundaries(bounds)) return null;
    return SectorEvidence(
      id: id,
      trackId: trackId,
      kind: SectorEvidenceKindLabel.fromKey(j['kind'] as String?),
      boundaries: bounds,
      sourceRef: (j['source'] as String?) ?? '',
      submitterNote: (j['note'] as String?) ?? '',
      submittedAtMs: (j['at'] as num?)?.toInt() ?? 0,
      lapNumber: (j['lap'] as num?)?.toInt() ?? 0,
      status: SectorEvidenceStatusLabel.fromKey(j['status'] as String?),
      reviewNote: (j['review'] as String?) ?? '',
      reviewedAtMs: (j['reviewedAt'] as num?)?.toInt(),
    );
  }
}

/// 两个分界点是否合法：都在 (0,1) 开区间、严格递增、间距 ≥ 1%。
bool isValidBoundaries(List<double> b) {
  if (b.length != 2) return false;
  if (b[0] <= 0 || b[1] >= 1 || b[0] >= b[1]) return false;
  return b[1] - b[0] >= 0.01;
}

/// 提交校验：返回中文原因，null = 可提交。
String? sectorSubmitRejection({
  required List<double> boundaries,
  required String sourceRef,
}) {
  if (!isValidBoundaries(boundaries)) {
    return '分界点需为两个 0~100% 之间、先后有序且间隔 ≥1% 的位置';
  }
  if (sourceRef.trim().isEmpty) {
    return '来源说明必填：没有来源的分段数据不采纳';
  }
  return null;
}

/// 用证据覆盖内置分段数据：
/// - 优先取最近一条“已采纳 + 官方来源”的证据 → official，注明来源；
/// - 其次取最近一条“已采纳”的实测证据 → measured，注明提交与审核备注；
/// - 没有采纳证据时原样返回内置数据（估算 / 待核标注不丢）。
TrackSectorData resolveSectorData(
  String trackId,
  List<SectorEvidence> evidence,
) {
  final builtin =
      sectorDataFor(trackId) ??
      TrackSectorData(trackId: trackId, source: TrackSectorSource.pending, note: '扇区待核：未收录该赛道');
  final approved = evidence
      .where((e) => e.trackId == trackId && e.isApproved)
      .toList()
    ..sort((a, b) => b.submittedAtMs.compareTo(a.submittedAtMs));
  if (approved.isEmpty) return builtin;
  final official = approved
      .where((e) => e.kind == SectorEvidenceKind.officialSource)
      .firstOrNull;
  final picked = official ?? approved.first;
  final note = StringBuffer(
    official != null
        ? '官方扇区（已审核）：来源 ${picked.sourceRef}'
        : '实测分段（本机已审核）：来源 ${picked.sourceRef}',
  );
  if (picked.reviewNote.trim().isNotEmpty) {
    note.write('；审核备注：${picked.reviewNote.trim()}');
  }
  return TrackSectorData(
    trackId: trackId,
    source: official != null
        ? TrackSectorSource.official
        : TrackSectorSource.measured,
    boundaries: picked.boundaries,
    note: note.toString(),
  );
}

/// 本机证据存储（JSON 文件，不上传）。
class SectorEvidenceService {
  static final SectorEvidenceService instance = SectorEvidenceService._();
  SectorEvidenceService._();

  static const String _fileName = 'sector_evidence.json';

  Future<File> _file() async {
    final dir = await Native.getFilesDir();
    return File('$dir/$_fileName');
  }

  Future<List<SectorEvidence>> loadAll() async {
    try {
      final f = await _file();
      if (!await f.exists()) return const [];
      final j = jsonDecode(await f.readAsString());
      final list = j is Map<String, dynamic> ? j['items'] : null;
      if (list is! List) return const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(SectorEvidence.fromJson)
          .whereType<SectorEvidence>()
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _saveAll(List<SectorEvidence> items) async {
    final f = await _file();
    await f.writeAsString(
      jsonEncode({'items': items.map((e) => e.toJson()).toList()}),
    );
  }

  /// 提交一条证据；[rejection] 非空时抛 ArgumentError（调用方先校验）。
  Future<SectorEvidence> submit({
    required String trackId,
    required SectorEvidenceKind kind,
    required List<double> boundaries,
    required String sourceRef,
    String submitterNote = '',
    int lapNumber = 0,
    DateTime? now,
  }) async {
    final reject = sectorSubmitRejection(
      boundaries: boundaries,
      sourceRef: sourceRef,
    );
    if (reject != null) throw ArgumentError(reject);
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final item = SectorEvidence(
      id: '$trackId-$at',
      trackId: trackId,
      kind: kind,
      boundaries: boundaries,
      sourceRef: sourceRef.trim(),
      submitterNote: submitterNote.trim(),
      submittedAtMs: at,
      lapNumber: lapNumber,
    );
    final all = await loadAll();
    all.add(item);
    await _saveAll(all);
    return item;
  }

  /// 审核：采纳 / 驳回，必须写审核备注（空备注不受理）。
  Future<void> review(
    String id, {
    required SectorEvidenceStatus status,
    required String reviewNote,
    DateTime? now,
  }) async {
    if (status == SectorEvidenceStatus.pending) {
      throw ArgumentError('审核结论不能是待审核');
    }
    if (reviewNote.trim().isEmpty) {
      throw ArgumentError('审核备注必填');
    }
    final all = await loadAll();
    final idx = all.indexWhere((e) => e.id == id);
    if (idx < 0) throw ArgumentError('证据不存在');
    all[idx] = all[idx].copyWith(
      status: status,
      reviewNote: reviewNote.trim(),
      reviewedAtMs: (now ?? DateTime.now()).millisecondsSinceEpoch,
    );
    await _saveAll(all);
  }
}
