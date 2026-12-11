/// 画面线索 → 提示（纯 Dart，无 Flutter / FFmpeg 依赖，可单测）。
///
/// 定位：这是「画面识别的智能提示」原型，作用边界非常明确——
/// * 画面只产出**提示文案**，例如「第 2 圈附近画面剧烈抖动，疑似路面冲击」；
/// * 提示里的时间位置用**已经确定的同步偏移**换算，仅用于把用户导航到那一帧；
/// * 结果 [VisualHint] 里**没有任何 offset / 同步字段**（结构性保证），
///   引擎绝不回写、绝不修正时间基准，因此不可能变成「用画面做对齐」。
///
/// 这一点把本模块与「用神经网络识别画面里的赛车/地标、再用它把视频与遥测
/// 做时间同步」那类赛事转播方案彻底分开：我们不做目标识别、不做地标定位、
/// 不拿画面当同步锚点，只把画面当作「提醒用户回头看某段遥测」的线索。
///
/// 检测器通过 [FrameCueDetector] 接口注入：当前原型可返回空或种子线索，
/// 将来若要接端侧轻量模型，只需实现该接口，本引擎与调用方都无需改动。
library;

/// 画面线索类型（描述画面里发生了什么，不描述「这是谁 / 这是哪里」）。
enum VisualCueKind {
  /// 画面剧烈抖动（疑似路面冲击 / 托底）。
  frameShake,

  /// 光线突变（疑似进出隧道 / 树荫）。
  lightChange,

  /// 画面运动量突增（疑似急打方向 / 失控）。
  motionSpike,
}

extension VisualCueKindLabel on VisualCueKind {
  String get label => switch (this) {
    VisualCueKind.frameShake => '画面剧烈抖动',
    VisualCueKind.lightChange => '光线突变',
    VisualCueKind.motionSpike => '画面运动突增',
  };
}

/// 检测器给出的一条画面线索。
class VisualCue {
  final VisualCueKind kind;

  /// 线索在**视频内**的时间（ms）。
  final int videoTimeMs;

  /// 检测置信度 0..1。
  final double confidence;

  const VisualCue({
    required this.kind,
    required this.videoTimeMs,
    required this.confidence,
  });
}

/// 画面线索检测器接口。
///
/// 实现方负责从视频帧里找出 [VisualCue]；本引擎不关心它用什么方法
/// （经典的帧差 / 直方图，或将来的端侧小模型）。
abstract class FrameCueDetector {
  Future<List<VisualCue>> detect({required String videoPath});

  /// 该检测器的说明，供界面标注「实验原型」。
  String get description;
}

/// 空检测器：原型默认实现，不产生任何线索、不弹任何提示。
class NoopFrameCueDetector implements FrameCueDetector {
  const NoopFrameCueDetector();

  @override
  Future<List<VisualCue>> detect({required String videoPath}) async =>
      const [];

  @override
  String get description => '画面线索检测（未启用）';
}

/// 提示等级。
enum VisualHintLevel {
  /// 画面线索与遥测事件时间吻合，有一定佐证价值。
  corroborated,

  /// 只有画面线索或置信度偏低，仅供参考。
  low,
}

/// 一条画面提示。
///
/// 注意：这里**没有**任何同步偏移字段——这是有意为之的结构性约束，
/// 保证提示结果不可能被拿去修正视频与遥测的时间对齐。
class VisualHint {
  final VisualCueKind kind;

  /// 线索映射到行程时间轴上的位置（ms），仅用于定位展示。
  final int tripMs;

  final VisualHintLevel level;

  /// 提示文案。
  final String text;

  /// 与它吻合的遥测事件标签（若有）。
  final String? eventLabel;

  const VisualHint({
    required this.kind,
    required this.tripMs,
    required this.level,
    required this.text,
    this.eventLabel,
  });
}

/// 参与佐证的遥测事件（只需最小的三个字段，避免耦合 TripEvent）。
class CueEventRef {
  final String label;
  final int startMs;
  final int endMs;

  const CueEventRef({
    required this.label,
    required this.startMs,
    required this.endMs,
  });
}

/// 把画面线索转成提示。
///
/// [offsetMs] 是**已经确定**的视频→行程偏移（来自相机元数据或文件名），
/// 本函数只读它来算提示的展示位置，绝不返回或修正它。
/// [events] 是本机已经检测好的遥测事件，用来判断画面线索是否有佐证。
///
/// - 置信度低于 [minConfidence] 的线索直接丢弃；
/// - 落在某事件时间窗 [windowMs] 内 → [VisualHintLevel.corroborated]，
///   文案提示「与某事件时间接近，请核对」，明确只作旁证；
/// - 否则 → [VisualHintLevel.low]，文案明确「未找到遥测佐证」。
List<VisualHint> buildVisualHints({
  required List<VisualCue> cues,
  required int offsetMs,
  required List<CueEventRef> events,
  required int tripDurationMs,
  double minConfidence = 0.5,
  int windowMs = 1200,
}) {
  final hints = <VisualHint>[];
  for (final cue in cues) {
    if (cue.confidence < minConfidence) continue;
    final tripMs = cue.videoTimeMs + offsetMs;
    if (tripMs < 0 || tripMs > tripDurationMs) continue;

    CueEventRef? matched;
    for (final e in events) {
      if (tripMs >= e.startMs - windowMs && tripMs <= e.endMs + windowMs) {
        matched = e;
        break;
      }
    }

    if (matched != null) {
      hints.add(
        VisualHint(
          kind: cue.kind,
          tripMs: tripMs,
          level: VisualHintLevel.corroborated,
          text: '${cue.kind.label} · 与「${matched.label}」时间接近，请核对遥测曲线（仅供参考，未用于对齐）',
          eventLabel: matched.label,
        ),
      );
    } else {
      hints.add(
        VisualHint(
          kind: cue.kind,
          tripMs: tripMs,
          level: VisualHintLevel.low,
          text: '${cue.kind.label} · 附近未找到遥测事件佐证，仅供参考（未用于对齐）',
        ),
      );
    }
  }
  hints.sort((a, b) => a.tripMs.compareTo(b.tripMs));
  return hints;
}
