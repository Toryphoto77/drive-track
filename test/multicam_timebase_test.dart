import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/multicam_timebase.dart';

void main() {
  const tripStart = 1_000_000;
  const tripEnd = 1_600_000;

  group('多机位 UTC 时间基准统一', () {
    test('两段相机 UTC 一致时都采信相机 UTC', () {
      // 主段文件名 1002000、相机 UTC 1002100（修正 +100）；
      // 副段文件名 1004000、相机 UTC 1004100（修正 +100）——修正量相同。
      final r = resolveMulticamTimebase(
        segments: [
          const CameraTimebaseSegment(
            path: 'main.mp4',
            fileCreatedMs: 1_002_000,
            cameraStartUtcMs: 1_002_100,
            index: 0,
            utcSource: 'GoPro GPMD',
          ),
          const CameraTimebaseSegment(
            path: 'pip.mp4',
            fileCreatedMs: 1_004_000,
            cameraStartUtcMs: 1_004_100,
            index: 1,
            utcSource: 'DJI djmd',
          ),
        ],
        tripStartMs: tripStart,
        tripEndMs: tripEnd,
      );
      expect(r.hasConflict, isFalse);
      expect(r.allCameraUtc, isTrue);
      expect(r.tracks[0].offsetMs, 2_100);
      expect(r.tracks[1].offsetMs, 4_100);
      expect(r.tracks[0].kind, TimebaseKind.cameraUtc);
      expect(r.note, contains('相机 UTC'));
    });

    test('跨段修正量差值超阈值时整组降级到文件名并标记冲突', () {
      // 主段修正 +100，副段修正 +9000（差 8900 > 2000）→ 时钟不一致。
      final r = resolveMulticamTimebase(
        segments: [
          const CameraTimebaseSegment(
            path: 'main.mp4',
            fileCreatedMs: 1_002_000,
            cameraStartUtcMs: 1_002_100,
            index: 0,
          ),
          const CameraTimebaseSegment(
            path: 'pip.mp4',
            fileCreatedMs: 1_004_000,
            cameraStartUtcMs: 1_013_000,
            index: 1,
          ),
        ],
        tripStartMs: tripStart,
        tripEndMs: tripEnd,
      );
      expect(r.hasConflict, isTrue);
      expect(r.tracks[0].kind, TimebaseKind.filename);
      expect(r.tracks[1].kind, TimebaseKind.filename);
      expect(r.tracks[0].offsetMs, 2_000);
      expect(r.tracks[1].offsetMs, 4_000);
      expect(r.note, contains('回退到文件名'));
    });

    test('单段 UTC 超出行程窗口时该段单独降级', () {
      final r = resolveMulticamTimebase(
        segments: [
          const CameraTimebaseSegment(
            path: 'main.mp4',
            fileCreatedMs: 1_002_000,
            // UTC 比行程起点早 10 分钟（超 5 分钟容差）→ 不可信。
            cameraStartUtcMs: 400_000,
            index: 0,
          ),
        ],
        tripStartMs: tripStart,
        tripEndMs: tripEnd,
      );
      expect(r.hasConflict, isFalse);
      expect(r.tracks[0].kind, TimebaseKind.filename);
      expect(r.allCameraUtc, isFalse);
    });

    test('只有一段有 UTC 时混用并如实标注', () {
      final r = resolveMulticamTimebase(
        segments: [
          const CameraTimebaseSegment(
            path: 'main.mp4',
            fileCreatedMs: 1_002_000,
            cameraStartUtcMs: 1_002_100,
            index: 0,
          ),
          const CameraTimebaseSegment(
            path: 'pip.mp4',
            fileCreatedMs: 1_004_000,
            cameraStartUtcMs: null,
            index: 1,
          ),
        ],
        tripStartMs: tripStart,
        tripEndMs: tripEnd,
      );
      expect(r.tracks[0].kind, TimebaseKind.cameraUtc);
      expect(r.tracks[1].kind, TimebaseKind.filename);
      expect(r.note, contains('混用'));
    });

    test('文件名解析失败时按段序号估算并标记', () {
      final r = resolveMulticamTimebase(
        segments: const [
          CameraTimebaseSegment(
            path: 'a.mp4',
            fileCreatedMs: null,
            cameraStartUtcMs: null,
            index: 2,
          ),
        ],
        tripStartMs: tripStart,
        tripEndMs: tripEnd,
      );
      expect(r.tracks[0].kind, TimebaseKind.estimated);
      expect(r.tracks[0].offsetMs, 2 * 10 * 60 * 1000);
      expect(r.tracks[0].isEstimated, isTrue);
    });

    test('无 UTC 时整体按文件名对齐', () {
      final r = resolveMulticamTimebase(
        segments: const [
          CameraTimebaseSegment(
            path: 'a.mp4',
            fileCreatedMs: 1_002_000,
            cameraStartUtcMs: null,
            index: 0,
          ),
        ],
        tripStartMs: tripStart,
        tripEndMs: tripEnd,
      );
      expect(r.tracks[0].offsetMs, 2_000);
      expect(r.note, contains('文件名'));
    });

    test('空段列表返回空结果', () {
      final r = resolveMulticamTimebase(
        segments: const [],
        tripStartMs: tripStart,
        tripEndMs: tripEnd,
      );
      expect(r.tracks, isEmpty);
      expect(r.allCameraUtc, isFalse);
    });

    test('偏移为负时钳到 0', () {
      final r = resolveMulticamTimebase(
        segments: [
          const CameraTimebaseSegment(
            path: 'a.mp4',
            fileCreatedMs: 999_000,
            cameraStartUtcMs: 999_500,
            index: 0,
          ),
        ],
        // UTC 仍在窗口内（差 500ms），但相对 tripStart 的偏移为负。
        tripStartMs: tripStart,
        tripEndMs: tripEnd,
      );
      expect(r.tracks[0].offsetMs, 0);
    });
  });
}
