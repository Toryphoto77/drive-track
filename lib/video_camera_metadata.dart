/// 运动相机视频元数据对齐服务。
///
/// 用相机自己记录的 GPS 时间（GoPro GPMD 的 GPSU）作为绝对时间锚点，
/// 纠正 `trip_<文件创建ms>.mp4` 文件名时间与真实开录时间的偏差。
/// 这比从画面猜更准，且不需要二维码/视觉地标。
///
/// 设计原则：
/// - 探测不到元数据轨、解析失败、时间不合理时一律返回 null，
///   调用方静默回退到现有多源对齐方案，绝不制造假精确。
/// - ffmpeg 提取与解析分离，解析层是纯函数可单测。
library;

import 'dart:typed_data';

import 'gpmd.dart';

/// 从相机元数据得到的对齐锚点。
class CameraMetadataAnchor {
  /// 相机记录的视频开录 UTC 时间（毫秒 epoch）。
  final int cameraStartUtcMs;

  /// 相对文件名时间的修正量（毫秒）：真实偏移 = 文件名偏移 + correctionMs。
  final int correctionMs;

  /// 锚点来源说明，供 UI 显示。
  final String source;

  /// 可选 GPS 位置（首帧附近）。
  final ({double lat, double lon})? position;

  const CameraMetadataAnchor({
    required this.cameraStartUtcMs,
    required this.correctionMs,
    required this.source,
    required this.position,
  });
}

/// 判断一段 GPMD 二进制能否给出可信的开录时间锚点。
///
/// [fileCreatedMs] 是 `trip_<ms>` 文件名里的时间（文件创建时间，可能偏差很大）。
/// [tripStartMs] 是行程记录起点（本机时钟）。
/// [videoDurationMs] 是视频时长。
///
/// 逻辑：GPSU 给出相机侧的绝对 UTC 时刻。相机与本机时钟通常同步到同一
/// UTC，因此相机开录 UTC 可直接当成 trip 时间轴上的真实开录时刻。
/// 返回 null 表示不可用（时间差超出合理范围 / 无 GPSU）。
CameraMetadataAnchor? analyzeGpmdForAnchor(
  Uint8List gpmdBytes, {
  required int fileCreatedMs,
  required int tripStartMs,
  required int videoDurationMs,
}) {
  final anchor = gpmdAlignAnchor(gpmdBytes);
  if (anchor == null) return null;
  final cameraStart = anchor.utcMs;

  // 相机开录时间必须落在行程窗口附近才可信：允许前后各 5 分钟容差。
  // 超出说明这是别的视频/时钟严重不同步，不采用。
  const tolerance = 5 * 60 * 1000;
  if (cameraStart < tripStartMs - tolerance ||
      cameraStart > tripStartMs + videoDurationMs + tolerance) {
    return null;
  }

  // correctionMs = 真实开录 - 文件名时间。文件名时间通常就是开录时刻的
  // 近似，修正量应在小时级以内；过大说明元数据对不上，放弃。
  final correction = cameraStart - fileCreatedMs;
  if (correction.abs() > 24 * 60 * 60 * 1000) return null;

  return CameraMetadataAnchor(
    cameraStartUtcMs: cameraStart,
    correctionMs: correction,
    source: 'GoPro GPMD · GPS 时间戳',
    position: anchor.position,
  );
}
