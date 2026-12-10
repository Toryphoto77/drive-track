/// 用户自录赛道 → 官方赛道库的投稿 / 审核通道。
///
/// 职责边界（对应需求：用户录入当地赛道后提交，官方审核通过再补进赛道包）：
/// - 用户端：把一条“我的赛道”打包成投稿（[buildSubmission]），带提交说明、
///   联系方式、提交时间，状态一律 pending；几何不完整的赛道不允许提交，
///   绝不把草稿当成可入库数据。
/// - 运营端：[reviewSubmission] 只做 approve / reject 两种裁决；approve 时
///   产出的包 source=community、verification=pending、isUserTrack=false，
///   版本号由运营方在发布前设置——APP 绝不自动把投稿塞进官方库，
///   真正的入库动作是运营方审核后按赛道资源更新流程发布 data/packages。
/// - 传输 / 持久化全部走注入的 [SubmissionTransport] 与 [SubmissionStore]
///   接口，本文件不发真实网络请求、不写文件；测试可用 fake。
///
/// 绝不编数：投稿只携带用户实测的几何与名称，官方公布参数一律留空，
/// 由运营方审核时补齐。

import 'dart:convert';

import 'track_library.dart';
import 'track_timing.dart' show GeoPoint;

/// 投稿状态。提交即 pending，只有运营裁决才改。
enum SubmissionStatus { pending, approved, rejected }

extension SubmissionStatusLabel on SubmissionStatus {
  String get key => switch (this) {
    SubmissionStatus.pending => 'pending',
    SubmissionStatus.approved => 'approved',
    SubmissionStatus.rejected => 'rejected',
  };

  String get label => switch (this) {
    SubmissionStatus.pending => '待审核',
    SubmissionStatus.approved => '已通过',
    SubmissionStatus.rejected => '未通过',
  };

  static SubmissionStatus fromKey(String? key) => switch (key) {
    'approved' => SubmissionStatus.approved,
    'rejected' => SubmissionStatus.rejected,
    _ => SubmissionStatus.pending,
  };
}

/// 一条赛道投稿。
class TrackSubmission {
  final String id;
  final TrackPackage package;
  final String submitterNote;
  final String contact;
  final int submittedAtMs;
  final SubmissionStatus status;
  final String reviewNote;

  const TrackSubmission({
    required this.id,
    required this.package,
    this.submitterNote = '',
    this.contact = '',
    required this.submittedAtMs,
    this.status = SubmissionStatus.pending,
    this.reviewNote = '',
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'package': package.toJson(),
    'submitterNote': submitterNote,
    'contact': contact,
    'submittedAtMs': submittedAtMs,
    'status': status.key,
    'reviewNote': reviewNote,
  };

  static TrackSubmission? fromJson(dynamic v) {
    if (v is! Map<String, dynamic>) return null;
    final id = v['id'] as String?;
    final rawPkg = v['package'];
    if (id == null || id.isEmpty || rawPkg is! Map<String, dynamic>) return null;
    final pkg = TrackPackage.fromJson(rawPkg);
    final ts = v['submittedAtMs'];
    return TrackSubmission(
      id: id,
      package: pkg,
      submitterNote: (v['submitterNote'] as String?) ?? '',
      contact: (v['contact'] as String?) ?? '',
      submittedAtMs: ts is int ? ts : 0,
      status: SubmissionStatusLabel.fromKey(v['status'] as String?),
      reviewNote: (v['reviewNote'] as String?) ?? '',
    );
  }
}

/// 投稿格式要求（给用户看的一行说明）：
/// 1) 名称：赛道名称或卡丁车赛车场名称至少填一个；
/// 2) 地理坐标：由 GPS 实测轨迹自动附带，不能手填、不能为空或无效值。
/// 经纬度范围校验与 [submissionProblem] 共用，避免"看起来有轨迹其实坐标无效"。
const String submissionFormatHint = '赛道名称（或卡丁车赛车场名称）必填；'
    '经纬度由 GPS 轨迹自动附带，无需手填。';

bool _validGeoPoint(dynamic p) =>
    p is GeoPoint &&
    p.lat.isFinite &&
    p.lon.isFinite &&
    p.lat.abs() <= 90 &&
    p.lon.abs() <= 180 &&
    !(p.lat == 0 && p.lon == 0);

/// 提交前校验：返回 null 表示可提交，否则返回不可提交的原因。
/// 标准与 matchTrackAt / kartTrackProblem 一致：至少 3 点中心线 + 起终点，
/// 并遵守投稿格式要求：名称非空、GPS 附带的经纬度合法。
String? submissionProblem(TrackPackage pkg) {
  // 名称：赛道名 / 卡丁车场名都放在 nameCn（用户赛道录入时即如此），
  // nameEn 仅作可选补充，不作为唯一名称来源。
  if (pkg.nameCn.trim().isEmpty && pkg.nameEn.trim().isEmpty) {
    return '缺少赛道名称（可填卡丁车赛车场名称）';
  }
  if (!pkg.hasCenterline) return '缺少 GPS 轨迹（至少 3 个经纬度点）';
  if (pkg.centerline.any((p) => !_validGeoPoint(p))) {
    return 'GPS 轨迹含无效坐标，请重新采集';
  }
  if (!_validGeoPoint(pkg.start) || !_validGeoPoint(pkg.finish)) {
    return '缺少有效的起点 / 终点 GPS 坐标';
  }
  return null;
}

/// 由用户赛道构造投稿。几何不完整时返回 null（界面据此禁用提交按钮）。
TrackSubmission? buildSubmission({
  required TrackPackage source,
  required String id,
  required int nowMs,
  String submitterNote = '',
  String contact = '',
}) {
  if (submissionProblem(source) != null) return null;
  return TrackSubmission(
    id: id,
    // 投稿副本保持用户实测几何；状态相关字段由审核流程另算。
    package: source,
    submitterNote: submitterNote.trim(),
    contact: contact.trim(),
    submittedAtMs: nowMs,
  );
}

/// 运营审核：通过 / 驳回。通过时产出可入官方库的包副本——
/// 来源 community、核对状态 pending、非用户赛道；运营方发布前
/// 自行核对几何、递增版本，再写入 data/packages。
TrackSubmission reviewSubmission(
  TrackSubmission submission, {
  required SubmissionStatus decision,
  String reviewNote = '',
  int newVersion = 1,
}) {
  TrackPackage pkg = submission.package;
  if (decision == SubmissionStatus.approved) {
    pkg = pkg.copyWith(
      source: TrackPackageSource.community,
      verification: TrackPackageVerification.pending,
      isUserTrack: false,
      userModified: false,
      version: newVersion < 1 ? 1 : newVersion,
      sourceDetail: '用户投稿，运营审核通过待发布',
    );
  }
  return TrackSubmission(
    id: submission.id,
    package: pkg,
    submitterNote: submission.submitterNote,
    contact: submission.contact,
    submittedAtMs: submission.submittedAtMs,
    status: decision,
    reviewNote: reviewNote.trim(),
  );
}

/// 传输接口：把投稿送到运营侧。返回 true 表示成功。
/// 未接线时可用 [NoopSubmissionTransport]（只入本地队列，界面提示待发送）。
abstract class SubmissionTransport {
  const SubmissionTransport();
  Future<bool> send(TrackSubmission submission);
}

class NoopSubmissionTransport extends SubmissionTransport {
  const NoopSubmissionTransport();
  @override
  Future<bool> send(TrackSubmission submission) async => false;
}

/// 投稿队列持久化接口（AppPrefs / 文件由调用方实现）。
abstract class SubmissionStore {
  const SubmissionStore();
  List<TrackSubmission> load();
  Future<void> save(List<TrackSubmission> submissions);
}

/// 回调式存储：由调用方把投稿 JSON 落到任意持久化（AppPrefs / 文件）。
/// 本类只负责编解码，不碰 IO，便于测试。
class CallbackSubmissionStore extends SubmissionStore {
  final String Function() read;
  final Future<void> Function(String json) write;

  const CallbackSubmissionStore({
    required this.read,
    required this.write,
  });

  @override
  List<TrackSubmission> load() => decodeSubmissions(read());

  @override
  Future<void> save(List<TrackSubmission> submissions) =>
      write(encodeSubmissions(submissions));
}

/// 纯内存实现，测试与未接线时使用。
class InMemorySubmissionStore extends SubmissionStore {
  List<TrackSubmission> _items;
  InMemorySubmissionStore([List<TrackSubmission>? initial])
      : _items = List.of(initial ?? const []);

  @override
  List<TrackSubmission> load() => List.unmodifiable(_items);

  @override
  Future<void> save(List<TrackSubmission> submissions) async {
    _items = List.of(submissions);
  }
}

/// 投稿队列 JSON 序列化（存本机 / 导出给运营审核用）。
String encodeSubmissions(List<TrackSubmission> submissions) =>
    jsonEncode(submissions.map((s) => s.toJson()).toList());

List<TrackSubmission> decodeSubmissions(String text) {
  final dynamic j;
  try {
    j = jsonDecode(text);
  } catch (_) {
    return const [];
  }
  if (j is! List) return const [];
  return j
      .map(TrackSubmission.fromJson)
      .whereType<TrackSubmission>()
      .toList(growable: false);
}
