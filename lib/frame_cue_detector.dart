/// 画面线索检测器（轻量传统 CV，非神经网络，可单测）。
///
/// 用 FFmpeg 把视频抽成低分辨率灰度帧，纯 Dart 分析三类**画面变化**：
/// - 光线突变（进出隧道/树荫）：相邻帧平均亮度相对变化超阈值；
/// - 画面抖动（路面冲击/托底）：帧内相邻像素差均值突增；
/// - 运动突增（急打方向/失控）：帧间像素差总和突增。
///
/// 这是经典帧差/直方图思路，**不做目标识别、不识别车手身份、不定位地标**，
/// 因此与「神经网络识别画面 + 视觉地标做时间同步」那类方案是不同路线。
/// 检出的线索只喂给 [visual_cue_hints] 生成提示，绝不回写时间同步。
library;

import 'dart:typed_data';

import 'visual_cue_hints.dart';

/// FFmpeg 抽帧参数：2fps、64×36 灰度、rawvideo。
class FrameExtractSpec {
  static const double fps = 2.0;
  static const int width = 64;
  static const int height = 36;
  static const int bytesPerFrame = width * height;

  /// FFmpeg 的 -vf 滤镜串（抽帧 + 缩放）。
  static String get filter =>
      'fps=${fps.toStringAsFixed(1)},scale=$width:$height';

  /// 生成 FFmpeg 抽帧参数（输出到 stdout 时用 '-'）。
  /// UI 抽到文件时改用 [filter] 自行拼接，避免末尾 '-' 与文件路径冲突。
  static List<String> args() => [
    '-vf',
    filter,
    '-pix_fmt',
    'gray',
    '-f',
    'rawvideo',
    '-',
  ];
}

/// 纯函数：分析灰度帧序列，返回画面线索。
///
/// [frames] 每帧 [FrameExtractSpec.bytesPerFrame] 字节灰度；
/// [frameIntervalMs] 帧间隔（来自抽帧 fps）。
/// 阈值可按灵敏度调节；返回线索的 videoTimeMs = 帧序号 × 间隔。
List<VisualCue> analyzeGrayFrames(
  List<Uint8List> frames, {
  required int frameIntervalMs,
  double lightChangeThreshold = 0.20,
  double shakeThreshold = 0.32,
  double motionSpikeThreshold = 0.45,
}) {
  if (frames.length < 2) return const [];
  final w = FrameExtractSpec.width;
  final h = FrameExtractSpec.height;
  final n = w * h;

  final brightness = <double>[];
  final intraDiff = <double>[]; // 帧内相邻像素差均值（抖动指标）
  for (final f in frames) {
    if (f.length < n) continue;
    double sum = 0;
    double dsum = 0;
    for (var i = 0; i < n; i++) {
      sum += f[i];
      if (i % w != w - 1) {
        dsum += (f[i] - f[i + 1]).abs();
      }
    }
    brightness.add(sum / n / 255.0);
    intraDiff.add(dsum / (n * 255.0));
  }
  if (brightness.length < 2) return const [];

  // 抖动基线：帧内差的中位数量级，取前若干帧均值作为参考。
  final baseSlice = intraDiff.take(5).toList();
  final shakeBase = baseSlice.reduce((a, b) => a + b) / baseSlice.length;

  final out = <VisualCue>[];
  for (var i = 1; i < brightness.length; i++) {
    final tMs = i * frameIntervalMs;
    // 光线突变：相邻帧平均亮度相对变化。
    final relLight =
        (brightness[i] - brightness[i - 1]).abs() /
        (brightness[i - 1] < 0.05 ? 0.05 : brightness[i - 1]);
    if (relLight >= lightChangeThreshold) {
      out.add(
        VisualCue(
          kind: VisualCueKind.lightChange,
          videoTimeMs: tMs,
          confidence: (0.6 + (relLight - lightChangeThreshold) * 0.5).clamp(0.6, 0.9),
        ),
      );
    }
    // 画面抖动：帧内相邻像素差远超基线。
    if (shakeBase > 0 && intraDiff[i] > shakeBase * (1 + shakeThreshold)) {
      out.add(
        VisualCue(
          kind: VisualCueKind.frameShake,
          videoTimeMs: tMs,
          confidence: 0.7,
        ),
      );
    }
    // 运动突增：帧间像素差总和（复用相邻帧亮度差近似，开销低）。
    final interDiff = (brightness[i] - brightness[i - 1]).abs();
    if (interDiff >= motionSpikeThreshold * 0.2 &&
        relLight >= lightChangeThreshold * 0.5) {
      out.add(
        VisualCue(
          kind: VisualCueKind.motionSpike,
          videoTimeMs: tMs,
          confidence: 0.65,
        ),
      );
    }
  }
  return out;
}

/// 基于 FFmpeg 抽帧的画面线索检测器包装。
///
/// 实际抽帧由调用方（持有 FFmpegKit）完成并把原始字节传进来，
/// 本类只持有分析函数与说明，便于 UI 注入与测试。
class FrameDiffCueDetector implements FrameCueDetector {
  /// 抽帧回调：给定视频路径，返回灰度原始字节流。
  final Future<Uint8List?> Function(String videoPath) extractor;

  const FrameDiffCueDetector({required this.extractor});

  @override
  String get description => '画面变化检测（实验原型 · 仅提示，不用于对齐）';

  @override
  Future<List<VisualCue>> detect({required String videoPath}) async {
    final raw = await extractor(videoPath);
    if (raw == null) return const [];
    final n = FrameExtractSpec.bytesPerFrame;
    if (raw.length < n * 2) return const [];
    final frames = <Uint8List>[];
    for (var off = 0; off + n <= raw.length; off += n) {
      frames.add(Uint8List.sublistView(raw, off, off + n));
    }
    return analyzeGrayFrames(
      frames,
      frameIntervalMs: (1000 / FrameExtractSpec.fps).round(),
    );
  }
}
