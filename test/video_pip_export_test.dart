import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/video_lap_link.dart' show VideoSegmentSpan;
import 'package:drive_track/video_pip_export.dart';

void main() {
  group('画中画时间轴对齐', () {
    test('两段都覆盖导出窗口时给出各自段内 seek', () {
      final main = PipTrack(path: '/trip_1000.mp4', offsetMs: 0);
      final pip = PipTrack(path: '/trip_4000.mp4', offsetMs: 3000);
      final plan = planPipExport(
        main: main,
        pip: pip,
        startTripMs: 5000,
        endTripMs: 9000,
        layout: const PipLayout(),
        outputLongEdge: 1080,
      );
      expect(plan, isNotNull);
      expect(plan!.mainSeekMs, 5000);
      expect(plan.pipSeekMs, 2000);
      expect(plan.durationMs, 4000);
      expect(plan.estimated, isFalse);
    });

    test('副视角开录晚于导出起点时拒绝（不编造对齐）', () {
      final main = PipTrack(path: '/trip_1000.mp4', offsetMs: 0);
      // 副视角 7000ms 才开录，导出从 5000ms 开始 → 段内 seek = -2000。
      final pip = PipTrack(path: '/trip_7000.mp4', offsetMs: 6000);
      final plan = planPipExport(
        main: main,
        pip: pip,
        startTripMs: 5000,
        endTripMs: 9000,
        layout: const PipLayout(),
        outputLongEdge: 1080,
      );
      expect(plan, isNull);
    });

    test('主视角开录晚于导出起点同样拒绝', () {
      final pip = PipTrack(path: '/trip_1000.mp4', offsetMs: 0);
      final main = PipTrack(path: '/trip_8000.mp4', offsetMs: 7000);
      final plan = planPipExport(
        main: main,
        pip: pip,
        startTripMs: 5000,
        endTripMs: 9000,
        layout: const PipLayout(),
        outputLongEdge: 1080,
      );
      expect(plan, isNull);
    });

    test('同一段视频不能既做主视角又做画中画', () {
      final t = PipTrack(path: '/trip_1000.mp4', offsetMs: 0);
      final plan = planPipExport(
        main: t,
        pip: t,
        startTripMs: 2000,
        endTripMs: 5000,
        layout: const PipLayout(),
        outputLongEdge: 1080,
      );
      expect(plan, isNull);
    });

    test('任一段是估算值时结果标记为估算', () {
      final main = PipTrack(path: '/a.mp4', offsetMs: 0, estimated: true);
      final pip = PipTrack(path: '/b.mp4', offsetMs: 1000);
      final plan = planPipExport(
        main: main,
        pip: pip,
        startTripMs: 3000,
        endTripMs: 6000,
        layout: const PipLayout(),
        outputLongEdge: 1080,
      );
      expect(plan, isNotNull);
      expect(plan!.estimated, isTrue);
    });

    test('空窗口或无效时长返回 null', () {
      final main = PipTrack(path: '/a.mp4', offsetMs: 0);
      final pip = PipTrack(path: '/b.mp4', offsetMs: 0);
      expect(
        planPipExport(
          main: main,
          pip: pip,
          startTripMs: 5000,
          endTripMs: 5000,
          layout: const PipLayout(),
          outputLongEdge: 1080,
        ),
        isNull,
      );
    });

    test('可从 VideoSegmentSpan 构造轨道', () {
      const span = VideoSegmentSpan(
        index: 1,
        offsetMs: 3000,
        lengthMs: 10000,
        estimated: false,
      );
      final track = PipTrack.fromSpan('/trip_4000.mp4', span);
      expect(track.offsetMs, 3000);
      expect(track.estimated, isFalse);
    });
  });

  group('画中画布局与滤镜', () {
    test('四角停靠位置表达式正确', () {
      expect(
        pipOverlayPosition(PipCorner.topLeft, 16),
        'W*0.012:W*0.012',
      );
      expect(
        pipOverlayPosition(PipCorner.topRight, 16),
        'W-w-W*0.012:W*0.012',
      );
      expect(
        pipOverlayPosition(PipCorner.bottomLeft, 16),
        'W*0.012:H-h-W*0.012',
      );
      expect(
        pipOverlayPosition(PipCorner.bottomRight, 16),
        'W-w-W*0.012:H-h-W*0.012',
      );
      expect(pipOverlayPosition(PipCorner.bottomRight, 0), 'W-w:H-h');
    });

    test('sizeRatio 被钳制在 0.15~0.5', () {
      expect(const PipLayout(sizeRatio: 0.01).sizeRatio, 0.15);
      expect(const PipLayout(sizeRatio: 0.9).sizeRatio, 0.5);
      expect(const PipLayout(sizeRatio: 0.3).sizeRatio, 0.3);
    });

    test('filter_complex 含两路缩放、overlay 与最短流截断', () {
      final f = buildPipFilterComplex(
        const PipLayout(corner: PipCorner.topLeft, sizeRatio: 0.3),
        1080,
      );
      expect(f, contains('[0:v]'));
      expect(f, contains('[1:v]'));
      expect(f, contains('[main][pip]overlay='));
      expect(f, contains('shortest=1'));
      expect(f, contains('1080*0.300'));
      expect(f, contains('[out]'));
    });

    test('FFmpeg 参数按两路各自 seek 且带时长', () {
      final plan = PipExportPlan(
        mainPath: '/a.mp4',
        pipPath: '/b.mp4',
        mainSeekMs: 5000,
        pipSeekMs: 2000,
        durationMs: 4000,
        estimated: false,
        overlayFilter: '[main][pip]overlay=W-w:H-h[out]',
      );
      final args = pipBaseArgs(plan);
      expect(args, contains('-ss'));
      expect(args, contains('5.000'));
      expect(args, contains('2.000'));
      expect(args, contains('4.000'));
      expect(args.where((e) => e == '-i').length, 2);
      expect(args, contains(plan.overlayFilter));
      expect(args.first, '-y');
    });
  });
}
