/// 用户赛道投稿 / 审核通道。
/// 红线：几何不完整不许提交；通过后的包必须 community + pending +
/// 非用户赛道；APP 不自动把投稿塞进官方库。
import 'package:drive_track/track_creation.dart' show GeoPoint;
import 'package:drive_track/track_library.dart';
import 'package:drive_track/track_submission.dart';
import 'package:flutter_test/flutter_test.dart';

TrackPackage _userPkg({bool complete = true}) => TrackPackage(
  id: 'user-track-1',
  nameCn: '本地卡丁赛道',
  nameEn: 'Local Kart Track',
  region: '中国',
  version: 3,
  source: TrackPackageSource.user,
  verification: TrackPackageVerification.pending,
  centerline: complete
      ? const [
          GeoPoint(31.1, 121.1),
          GeoPoint(31.1, 121.1005),
          GeoPoint(31.1005, 121.1005),
          GeoPoint(31.1005, 121.1),
          GeoPoint(31.1, 121.1),
        ]
      : const [],
  start: complete ? const GeoPoint(31.1, 121.1) : null,
  finish: complete ? const GeoPoint(31.1005, 121.1005) : null,
  isUserTrack: true,
);

void main() {
  group('submissionProblem / buildSubmission', () {
    test('几何完整可提交，状态为 pending', () {
      expect(submissionProblem(_userPkg()), isNull);
      final sub = buildSubmission(
        source: _userPkg(),
        id: 's1',
        nowMs: 1000,
        submitterNote: ' 上海本地赛道 ',
        contact: ' 13800000000 ',
      );
      expect(sub, isNotNull);
      expect(sub!.status, SubmissionStatus.pending);
      expect(sub.submitterNote, '上海本地赛道');
      expect(sub.contact, '13800000000');
      expect(sub.package.isUserTrack, isTrue, reason: '投稿副本保留原始几何');
    });

    test('缺中心线 / 起终点 / 名称都不许提交', () {
      expect(submissionProblem(_userPkg(complete: false)), isNotNull);
      expect(
        buildSubmission(source: _userPkg(complete: false), id: 's', nowMs: 0),
        isNull,
      );
      final noName = TrackPackage(
        id: 'x',
        nameCn: '  ',
        nameEn: '',
        region: '',
        version: 1,
        source: TrackPackageSource.user,
        verification: TrackPackageVerification.pending,
        centerline: _userPkg().centerline,
        start: const GeoPoint(31.1, 121.1),
        finish: const GeoPoint(31.1, 121.1),
      );
      expect(submissionProblem(noName), isNotNull);
    });

    test('格式要求：名称可用英文名回退；GPS 坐标无效/缺失一律拒绝', () {
      final base = _userPkg();
      TrackPackage withGeo(List<GeoPoint> line, {GeoPoint? s, GeoPoint? f}) =>
          base.copyWith(centerline: line, start: s, finish: f);
      const goodStart = GeoPoint(31.1, 121.1);
      const goodFinish = GeoPoint(31.1005, 121.1005);
      const goodLine = [
        GeoPoint(31.1, 121.1),
        GeoPoint(31.1, 121.1005),
        GeoPoint(31.1005, 121.1005),
        GeoPoint(31.1, 121.1),
      ];

      // 中文名为空但英文名存在 → 允许（卡丁车场名落在 nameCn，英文名为补充）。
      expect(
        submissionProblem(base.copyWith(nameCn: '', nameEn: 'Local Circuit')),
        isNull,
      );
      // GPS 附带的坐标必须有效：0,0 / 越界纬度 / NaN 都拒绝。
      expect(
        submissionProblem(withGeo(
          const [GeoPoint(0, 0), GeoPoint(0, 0.001), GeoPoint(0.001, 0.001), GeoPoint(0, 0)],
          s: const GeoPoint(0, 0),
          f: const GeoPoint(0.001, 0.001),
        )),
        isNotNull,
      );
      expect(
        submissionProblem(withGeo(
          const [GeoPoint(91, 121), GeoPoint(31, 121), GeoPoint(31, 122), GeoPoint(91, 121)],
          s: goodStart,
          f: goodFinish,
        )),
        isNotNull,
      );
      // 起终点必须是有价值的 GPS 坐标。
      expect(
        submissionProblem(withGeo(goodLine, s: const GeoPoint(0, 0), f: goodFinish)),
        isNotNull,
      );
      expect(
        submissionProblem(withGeo(goodLine, s: goodStart, f: goodFinish)),
        isNull,
      );
    });
  });

  group('reviewSubmission', () {
    test('通过：community + pending + 非用户赛道 + 版本号正确', () {
      final sub = buildSubmission(
        source: _userPkg(),
        id: 's1',
        nowMs: 1000,
      )!;
      final approved = reviewSubmission(
        sub,
        decision: SubmissionStatus.approved,
        reviewNote: ' 几何已核对 ',
        newVersion: 5,
      );
      expect(approved.status, SubmissionStatus.approved);
      expect(approved.reviewNote, '几何已核对');
      expect(approved.package.source, TrackPackageSource.community);
      expect(approved.package.verification, TrackPackageVerification.pending);
      expect(approved.package.isUserTrack, isFalse);
      expect(approved.package.version, 5);
    });

    test('驳回：包原样保留，不改来源与用户赛道标记', () {
      final sub = buildSubmission(
        source: _userPkg(),
        id: 's1',
        nowMs: 1000,
      )!;
      final rejected = reviewSubmission(
        sub,
        decision: SubmissionStatus.rejected,
        reviewNote: '中心线不足',
      );
      expect(rejected.status, SubmissionStatus.rejected);
      expect(rejected.package.source, TrackPackageSource.user);
      expect(rejected.package.isUserTrack, isTrue);
    });
  });

  group('序列化与队列', () {
    test('投稿 JSON 往返，状态正确', () {
      final sub = buildSubmission(
        source: _userPkg(),
        id: 's1',
        nowMs: 1234,
        contact: 'a@b.com',
      )!;
      final approved = reviewSubmission(
        sub,
        decision: SubmissionStatus.approved,
        newVersion: 2,
      );
      final restored = decodeSubmissions(encodeSubmissions([sub, approved]));
      expect(restored.length, 2);
      expect(restored[0].status, SubmissionStatus.pending);
      expect(restored[1].status, SubmissionStatus.approved);
      expect(restored[1].package.version, 2);
    });

    test('坏 JSON 返回空，不抛错', () {
      expect(decodeSubmissions('not json'), isEmpty);
      expect(decodeSubmissions('[]'), isEmpty);
    });

    test('内存队列读写', () async {
      final store = InMemorySubmissionStore();
      expect(store.load(), isEmpty);
      final sub = buildSubmission(source: _userPkg(), id: 's1', nowMs: 1)!;
      await store.save([sub]);
      expect(store.load().length, 1);
      expect(store.load().first.id, 's1');
    });
  });
}
