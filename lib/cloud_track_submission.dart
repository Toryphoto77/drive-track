/// 赛道投稿的 CloudBase 传输实现。
///
/// 单独成文件是为了避免 cloud_service.dart 与 track_submission.dart
/// 互相 import：cloud_service 只依赖投稿数据模型，本文件把它们接起来。
/// 传输失败一律返回 false，由调用方保留本地队列待重试，绝不谎报成功。

import 'cloud_service.dart';
import 'track_submission.dart';

/// 把一条投稿写进 CloudBase 的 track_submissions 表。
class CloudBaseSubmissionTransport extends SubmissionTransport {
  final CloudService service;

  CloudBaseSubmissionTransport({CloudService? service})
      : service = service ?? CloudService.instance;

  @override
  Future<bool> send(TrackSubmission submission) =>
      service.submitTrackSubmission(submission);
}
