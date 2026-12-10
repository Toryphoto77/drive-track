/// 用户赛道投稿页 + 运营审核页。
///
/// 用户端：本机投稿队列，列出已提交赛道及状态，可新增说明并提交。
/// 运营端：列出待审投稿，逐条通过 / 驳回；通过后产出可发布的包副本
/// （community + pending），由运营方按赛道资源更新流程发布，APP 不自动入库。
/// 传输 / 持久化全部注入，未接线时用内存实现 + 导出 JSON 交给运营。

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'app_notice.dart';
import 'track_library.dart';
import 'track_submission.dart';

/// 用户投稿页。
class TrackSubmissionPage extends StatefulWidget {
  final SubmissionStore store;
  final SubmissionTransport transport;

  /// 可选：从某条用户赛道直接发起投稿时传入。
  final TrackPackage? initialPackage;

  /// 可选：从云端拉最新投稿状态。传入后进入页面即从 CloudBase 同步，
  /// 云端状态优先于本机队列（本机只保留尚未发出去的条目）。
  final Future<List<TrackSubmission>> Function()? loadRemote;

  const TrackSubmissionPage({
    super.key,
    required this.store,
    required this.transport,
    this.initialPackage,
    this.loadRemote,
  });

  @override
  State<TrackSubmissionPage> createState() => _TrackSubmissionPageState();
}

class _TrackSubmissionPageState extends State<TrackSubmissionPage> {
  late List<TrackSubmission> _items = widget.store.load();
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    if (widget.loadRemote != null) _refreshRemote();
  }

  /// 云端为准合并本机队列：已发出的条目用云端状态覆盖，
  /// 本机未发出的条目保留，避免离线投稿被吞掉。
  Future<void> _refreshRemote() async {
    final loader = widget.loadRemote;
    if (loader == null || _syncing) return;
    setState(() => _syncing = true);
    final remote = await loader();
    if (!mounted) return;
    final merged = <String, TrackSubmission>{};
    for (final s in remote) {
      merged[s.id] = s;
    }
    for (final s in _items) {
      merged.putIfAbsent(s.id, () => s);
    }
    final next = merged.values.toList()
      ..sort((a, b) => b.submittedAtMs.compareTo(a.submittedAtMs));
    await widget.store.save(next);
    if (mounted) setState(() => _items = next);
    if (mounted) setState(() => _syncing = false);
  }

  Future<void> _submit() async {
    final pkg = widget.initialPackage;
    if (pkg == null) return;
    final problem = submissionProblem(pkg);
    if (problem != null) {
      showAppNotice(context, problem, AppNoticeKind.warning);
      return;
    }
    final noteCtrl = TextEditingController();
    final contactCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(S.current.t('投稿到官方赛道库', 'Submit to official library')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                S.current.t(
                  '投稿格式：赛道名称（或卡丁车赛车场名称）必填；'
                  '经纬度由 GPS 轨迹自动附带，无需手填。'
                  '几何不完整的赛道无法投稿。',
                  'Format: track name (or karting circuit name) is required; '
                  'GPS coordinates are attached automatically from your recorded '
                  'trajectory — no manual entry. Tracks with incomplete geometry cannot be submitted.',
                ),
                style: const TextStyle(fontSize: 12, color: Colors.white60),
              ),
              const SizedBox(height: 6),
              Text(
                S.current.t(
                  '提交后由运营方核对几何与来源，通过后才会补进官方赛道包。',
                  'Operations reviews geometry and source; only approved tracks join the official library.',
                ),
                style: const TextStyle(fontSize: 12, color: Colors.white60),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: noteCtrl,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: S.current.t('赛道说明（可选）', 'Note (optional)'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: contactCtrl,
                decoration: InputDecoration(
                  labelText: S.current.t('联系方式（可选）', 'Contact (optional)'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(S.current.t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(S.current.t('提交', 'Submit')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final sub = buildSubmission(
      source: pkg,
      id: 'sub-${DateTime.now().microsecondsSinceEpoch}',
      nowMs: DateTime.now().millisecondsSinceEpoch,
      submitterNote: noteCtrl.text,
      contact: contactCtrl.text,
    );
    if (sub == null) return;
    final next = [..._items, sub];
    await widget.store.save(next);
    final sent = await widget.transport.send(sub);
    if (mounted) {
      setState(() => _items = next);
      showAppNotice(
        context,
        sent
            ? S.current.t('已提交到云端，等待运营审核', 'Submitted, awaiting review')
            : S.current.t('云端提交失败，已存本机待重试', 'Cloud submit failed; queued locally'),
        sent ? AppNoticeKind.success : AppNoticeKind.warning,
      );
    }
    if (sent && widget.loadRemote != null) await _refreshRemote();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        title: Text(S.current.t('我的赛道投稿', 'My submissions')),
        actions: widget.loadRemote == null
            ? null
            : [
                IconButton(
                  icon: _syncing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.cloud_sync),
                  tooltip: S.current.t('同步云端状态', 'Sync cloud status'),
                  onPressed: _syncing ? null : _refreshRemote,
                ),
              ],
      ),
      floatingActionButton: widget.initialPackage == null
          ? null
          : FloatingActionButton(
              onPressed: _submit,
              child: const Icon(Icons.add),
            ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 100, 16, 24),
        children: [
          Text(
            S.current.t(
              '把你录入的当地赛道投稿给官方，审核通过后补进官方赛道库。',
              'Submit your locally recorded tracks; approved ones join the official library.',
            ),
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 12),
          if (_items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                S.current.t('暂无投稿', 'No submissions yet'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white54),
              ),
            ),
          ..._items.map((s) => Card(
                child: ListTile(
                  title: Text(s.package.nameCn),
                  subtitle: Text(
                    '${s.status.label} · ${s.package.lengthLabel}\n'
                    '${s.submitterNote.isEmpty ? '' : s.submitterNote}',
                  ),
                  isThreeLine: s.submitterNote.isNotEmpty,
                  trailing: Icon(
                    s.status == SubmissionStatus.pending
                        ? Icons.hourglass_empty
                        : s.status == SubmissionStatus.approved
                            ? Icons.check_circle
                            : Icons.cancel,
                    color: s.status == SubmissionStatus.approved
                        ? Colors.green
                        : s.status == SubmissionStatus.rejected
                            ? Colors.red
                            : Colors.orange,
                  ),
                ),
              )),
        ],
      ),
    );
  }
}

/// 运营审核页：逐条通过 / 驳回。通过后产出 community+pending 包副本，
/// 由运营方导出并按赛道资源流程发布，APP 不自动入库。
class TrackSubmissionReviewPage extends StatefulWidget {
  final SubmissionStore store;

  /// 可选：从云端拉全部投稿（需 reviewer 权限，RLS 决定可见范围）。
  final Future<List<TrackSubmission>> Function()? loadRemote;

  /// 可选：把审核裁决写回云端。未传时只改本机队列。
  final Future<bool> Function(
    TrackSubmission submission,
    SubmissionStatus decision,
    String note,
  )? submitReview;

  const TrackSubmissionReviewPage({
    super.key,
    required this.store,
    this.loadRemote,
    this.submitReview,
  });

  @override
  State<TrackSubmissionReviewPage> createState() =>
      _TrackSubmissionReviewPageState();
}

class _TrackSubmissionReviewPageState extends State<TrackSubmissionReviewPage> {
  late List<TrackSubmission> _items = widget.store.load();
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    if (widget.loadRemote != null) _refreshRemote();
  }

  Future<void> _refreshRemote() async {
    final loader = widget.loadRemote;
    if (loader == null || _syncing) return;
    setState(() => _syncing = true);
    final remote = await loader();
    if (!mounted) return;
    await widget.store.save(remote);
    if (mounted) setState(() => _items = remote);
    if (mounted) setState(() => _syncing = false);
  }

  Future<void> _review(TrackSubmission sub, SubmissionStatus decision) async {
    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(decision == SubmissionStatus.approved ? '通过投稿' : '驳回投稿'),
        content: TextField(
          controller: noteCtrl,
          maxLines: 2,
          decoration: const InputDecoration(
            labelText: '审核说明（可选）',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认')),
        ],
      ),
    );
    if (ok != true) return;

    // 接了云端时，裁决必须写回服务端；失败就保持原状态，绝不本地假通过。
    final reviewer = widget.submitReview;
    if (reviewer != null) {
      final written = await reviewer(sub, decision, noteCtrl.text);
      if (!written) {
        if (mounted) {
          showAppNotice(context, '云端审核失败，状态未改动', AppNoticeKind.warning);
        }
        return;
      }
      await _refreshRemote();
      if (mounted) {
        showAppNotice(
          context,
          decision == SubmissionStatus.approved
              ? '已通过并同步云端，请按赛道资源流程发布'
              : '已驳回并同步云端',
          AppNoticeKind.success,
        );
      }
      return;
    }

    final reviewed = reviewSubmission(
      sub,
      decision: decision,
      reviewNote: noteCtrl.text,
      newVersion: 1,
    );
    final next = _items
        .map((s) => s.id == sub.id ? reviewed : s)
        .toList();
    await widget.store.save(next);
    setState(() => _items = next);
    if (mounted) {
      showAppNotice(
        context,
        decision == SubmissionStatus.approved
            ? '已通过：包副本已标记可发布，请按赛道资源流程发布'
            : '已驳回',
        AppNoticeKind.success,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending =
        _items.where((s) => s.status == SubmissionStatus.pending).toList();
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        title: const Text('赛道投稿审核'),
        actions: widget.loadRemote == null
            ? null
            : [
                IconButton(
                  icon: _syncing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.cloud_sync),
                  tooltip: '刷新云端投稿',
                  onPressed: _syncing ? null : _refreshRemote,
                ),
              ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 100, 16, 24),
        children: [
          Text('待审核 ${pending.length} 条 · 通过后可发布进赛道资源',
              style: const TextStyle(color: Colors.white70, fontSize: 13)),
          const SizedBox(height: 12),
          if (_items.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text('暂无投稿',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white54)),
            ),
          ..._items.map((s) => Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s.package.nameCn,
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      Text(
                        '${s.status.label} · ${s.package.lengthLabel} · ${s.package.region}'
                        '${s.contact.isEmpty ? '' : ' · ${s.contact}'}',
                        style: const TextStyle(
                            color: Colors.white54, fontSize: 12),
                      ),
                      if (s.submitterNote.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(s.submitterNote,
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 12)),
                      ],
                      if (s.status == SubmissionStatus.pending)
                        Row(
                          children: [
                            TextButton(
                              onPressed: () =>
                                  _review(s, SubmissionStatus.approved),
                              child: const Text('通过'),
                            ),
                            TextButton(
                              onPressed: () =>
                                  _review(s, SubmissionStatus.rejected),
                              child: const Text(
                                '驳回',
                                style: TextStyle(color: Colors.redAccent),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              )),
        ],
      ),
    );
  }
}
