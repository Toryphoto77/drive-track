import 'app_locale.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'native.dart';
import 'recorder.dart';
import 'sensor_fusion.dart';

/// 性能测试挑战（v1.0.2，第 7 项）。
///
/// 安全立场（页面顶部第一块就是安全提示，开始按钮须先勾选确认）：
/// 仅在封闭场地 / 合法合规场所测试、遵守限速与法律法规、不要在
/// 公开道路上测试。本页不做任何鼓励超速的文案与排行，不把成绩
/// 包装成“挑战极限”；刹停项表述为制动时间记录，同样只限封闭场地。
///
/// 定位源复用，不另造一套：本页不调用 Native.startLocation，
/// 不开新的定位通道。速度只来自调用方传入的二选一：
/// - [PerformanceChallengePage.recorder]：监听已有 Recorder，
///   读 Recorder.curSpeed（米/秒，手机 GPS 或已切换的外接 GPS
///   都会经 onLocation / onExternalFix 更新它）；
/// - [PerformanceChallengePage.speedSampleStream]：调用方把已有
///   定位流映射成的 SpeedSample 流传进来（可带 hAcc / speedAcc）。
/// 两者都为空时页面显示“未接入定位源”，开始按钮禁用，绝不计时。
/// 主协调接线：首页性能入口与记录页顶部小入口 push 本页时传
/// 入当前 Recorder 即可（见回执的接线钩子）。

/// 页面顶部安全提示文案（必须出现在挑战页顶部第一块）。
const String performanceChallengeSafetyNotice =
    '仅在封闭场地/合法合规场所测试、遵守限速与法律法规、不要在公开道路上测试。';
const String performanceChallengeSafetyDetail =
    '测试前请确认场地空旷、无行人，系好安全带，遵守场地规则与法律法规；'
    '成绩仅供参考，不构成驾驶建议。本页不鼓励、不组织公开道路竞速。';

enum ChallengeType { accel0100, accel0400, brake1000 }

extension ChallengeTypeLabel on ChallengeType {
  String get label => switch (this) {
    ChallengeType.accel0100 => '0-100 加速',
    ChallengeType.accel0400 => '0-400 加速',
    ChallengeType.brake1000 => '100-0 刹停',
  };
  String get shortLabel => switch (this) {
    ChallengeType.accel0100 => '0-100',
    ChallengeType.accel0400 => '0-400',
    ChallengeType.brake1000 => '100-0',
  };

  /// 目标速度（km/h）：0-100 与 100-0 用 100，0-400 用 400。
  double get targetKmh => this == ChallengeType.accel0400 ? 400 : 100;

  /// v1.6.0 硬性限制：0-400 必须使用驰迹自研硬件（BLE 外接 GNSS）。
  /// 手机 GPS 在 300 km/h 以上误差过大，且没有可信的速度精度字段，
  /// 用它计时等于给用户一个假成绩，所以直接不允许开测。
  bool get requiresOwnHardware => this == ChallengeType.accel0400;
}

/// 加速成绩的标准大气估算（15°C、101325 Pa）。
///
/// 使用 ET²/ρ 守恒的一阶近似，只用于比较不同天气下的同一车辆；
/// 它不是赛道认证成绩，也不会覆盖实测 [ChallengeRunRecord.durationMs]。
int? normalizeAccelerationDurationMs({
  required int durationMs,
  required double airDensityKgM3,
}) {
  if (durationMs <= 0 || airDensityKgM3 <= 0) return null;
  return (durationMs * math.sqrt(standardAirDensityKgM3 / airDensityKgM3))
      .round();
}

/// 一次 GPS 速度样本。时间用调用方给定的毫秒时间戳（Recorder 路径
/// 用收到样本时的本地时间）；精度字段缺失时为 null，缺失不等于
/// 精度好，见 [PerformanceChallengeEngine] 的未验证判定。
class SpeedSample {
  const SpeedSample({
    required this.timeMs,
    required this.speedKmh,
    this.hAccM,
    this.speedAccMps,
    this.pressurePa,
    this.temperatureC,
  });

  final int timeMs;
  final double speedKmh;

  /// 水平精度（米），null = 本次样本无精度信息。
  final double? hAccM;

  /// 速度精度（米/秒），null = 本次样本无精度信息。
  final double? speedAccMps;

  /// 与本次速度同时读到的气压/温度；缺任一值都不做天气归一化。
  final double? pressurePa;
  final double? temperatureC;

  bool get hasAnyAccuracy => hAccM != null || speedAccMps != null;
}

enum ChallengePhase { idle, armed, running, finished, invalid }

/// 一个真实速度阈值分段的耗时；不使用插值或估算距离。
class PerformanceSplit {
  const PerformanceSplit({
    required this.label,
    required this.targetKmh,
    required this.durationMs,
  });

  final String label;
  final double targetKmh;
  final int durationMs;

  Map<String, dynamic> toJson() => {
    'label': label,
    'targetKmh': targetKmh,
    'durationMs': durationMs,
  };

  static PerformanceSplit? fromJson(Map<String, dynamic> json) {
    final label = json['label']?.toString();
    final targetKmh = (json['targetKmh'] as num?)?.toDouble();
    final durationMs = (json['durationMs'] as num?)?.toInt();
    if (label == null ||
        label.isEmpty ||
        targetKmh == null ||
        durationMs == null) {
      return null;
    }
    return PerformanceSplit(
      label: label,
      targetKmh: targetKmh,
      durationMs: durationMs,
    );
  }
}

/// 曲线上的一点，时间从本次起表样本起算。
class PerformanceCurvePoint {
  const PerformanceCurvePoint({
    required this.elapsedMs,
    required this.speedKmh,
  });

  final int elapsedMs;
  final double speedKmh;

  Map<String, dynamic> toJson() => {
    'elapsedMs': elapsedMs,
    'speedKmh': speedKmh,
  };

  static PerformanceCurvePoint? fromJson(Map<String, dynamic> json) {
    final elapsedMs = (json['elapsedMs'] as num?)?.toInt();
    final speedKmh = (json['speedKmh'] as num?)?.toDouble();
    if (elapsedMs == null || speedKmh == null) return null;
    return PerformanceCurvePoint(elapsedMs: elapsedMs, speedKmh: speedKmh);
  }
}

/// 一次已完结的计时结果。valid=false 时 durationMs 为 null，
/// 且调用方（页面）必须不把它写入历史与最好成绩。
class ChallengeOutcome {
  const ChallengeOutcome({
    required this.type,
    required this.phase,
    this.durationMs,
    this.invalidReason,
    this.maxSpeedKmh,
    this.badSampleCount = 0,
    this.airDensityKgM3,
    this.densityAltitudeM,
    this.normalizedDurationMs,
    this.splits = const [],
    this.curve = const [],
  });

  final ChallengeType type;
  final ChallengePhase phase;
  final int? durationMs;
  final String? invalidReason;
  final double? maxSpeedKmh;
  final int badSampleCount;
  final double? airDensityKgM3;
  final double? densityAltitudeM;
  final int? normalizedDurationMs;
  final List<PerformanceSplit> splits;
  final List<PerformanceCurvePoint> curve;

  bool get valid => phase == ChallengePhase.finished && durationMs != null;

  double? get durationSeconds => durationMs == null ? null : durationMs! / 1000;
}

/// 性能挑战计时引擎：纯 Dart，可单元测试，不依赖 Flutter widget
/// 与定位通道，只消费 [SpeedSample]。
///
/// 计时规则（写在代码里，页面脚注同样写明，绝不含糊）：
/// - 0-100：待命后，速度首次 ≥ 3 km/h 视为起步（过滤静止 GPS 漂移，
///   0–3 km/h 段不计入成绩，计时起点为该样本时间）；随后速度首次
///   ≥ 100 km/h 的样本为终点。成绩 = 终点时间 − 起点时间。
/// - 100-0：待命后须先出现 ≥ 100 km/h 的样本（表示已达速），随后
///   速度首次跌破 100 km/h 的样本为起点，首次 ≤ 2 km/h 的样本为
///   终点。成绩 = 终点时间 − 起点时间。未达 100 就减速不算一次。
/// - 计时分辨率受 GPS 采样间隔限制：成绩只能精确到样本间隔，
///   本页不做插值、不补点、不四舍五入成“更漂亮”的数字。
///
/// 无效判定（任一成立即判无效，不记成绩、不进最好成绩与历史）：
/// 1. 计时进行中出现精度超门槛样本：hAcc > 20 m，或 speedAcc > 2.0 m/s。
///    待命期超门槛样本不触发起/停表，只计数并提示（它没参与计时）。
/// 2. 全程没有任何样本带精度信息：完赛时判“精度未验证”，不记成绩。
///    注意：经 Recorder 的外接 GPS 路径目前无精度字段（onExternalFix
///    不更新 curHAcc，Recorder 也未保留 sAcc），该路径的成绩会因此
///    判未验证；要让外接成绩可验证，须后续把 HDOP / 卫星数透传，
///    本次不另造定位源、不编造精度。
/// 3. 计时进行中 GPS 采样中断超过 2 秒（连续样本间隔 > 2000 ms）。
/// 4. 单步速度跳变过大：间隔 < 1000 ms 内速度变化 > 50 km/h，
///    疑似 GPS 跳点；计时进行中出现即判无效，待命期出现只丢弃该样本。
class PerformanceChallengeEngine {
  PerformanceChallengeEngine(this.type);

  static const double startThresholdKmh = 3;
  static const double stopThresholdKmh = 2;
  static const double maxHAccM = 20;
  static const double maxSpeedAccMps = 2.0;
  static const int maxGapMs = 2000;
  static const double maxStepKmh = 50;

  final ChallengeType type;

  /// 本项目的目标速度（100 或 400 km/h），由项目类型决定。
  double get targetKmh => type.targetKmh;
  ChallengePhase phase = ChallengePhase.idle;
  int? startMs;
  int? finishMs;
  String? invalidReason;
  int badSampleCount = 0;
  double? maxSpeedKmh;
  bool _hasReachedTarget = false;
  bool _accuracySeenInRun = false;
  SpeedSample? _last;
  double _airDensitySum = 0;
  double _densityAltitudeSum = 0;
  int _environmentCount = 0;
  final List<PerformanceSplit> _splits = [];
  final List<PerformanceCurvePoint> _curve = [];
  int _nextSplitIndex = 0;
  int? _lastSplitMs;

  void arm() {
    phase = ChallengePhase.armed;
    startMs = null;
    finishMs = null;
    invalidReason = null;
    badSampleCount = 0;
    maxSpeedKmh = null;
    _hasReachedTarget = false;
    _accuracySeenInRun = false;
    _last = null;
    _airDensitySum = 0;
    _densityAltitudeSum = 0;
    _environmentCount = 0;
    _splits.clear();
    _curve.clear();
    _nextSplitIndex = 0;
    _lastSplitMs = null;
  }

  void cancel() {
    phase = ChallengePhase.idle;
    startMs = null;
    finishMs = null;
    invalidReason = null;
    _last = null;
  }

  void _invalidate(String reason) {
    phase = ChallengePhase.invalid;
    invalidReason = reason;
    finishMs = null;
  }

  /// 喂入一个样本。已完结（finished / invalid）或未待命时忽略。
  ChallengePhase feed(SpeedSample s) {
    if (phase != ChallengePhase.armed && phase != ChallengePhase.running) {
      return phase;
    }
    final prev = _last;
    if (prev != null) {
      final gap = s.timeMs - prev.timeMs;
      if (gap < 0) {
        // 时间倒流的样本直接丢弃，不参与状态机。
        badSampleCount++;
        return phase;
      }
      if (phase == ChallengePhase.running && gap > maxGapMs) {
        _invalidate('GPS 采样中断超过 2 秒，成绩无效，未记入历史。');
        return phase;
      }
      if (gap > 0 &&
          gap < 1000 &&
          (s.speedKmh - prev.speedKmh).abs() > maxStepKmh) {
        if (phase == ChallengePhase.running) {
          _invalidate('速度单步跳变过大（疑似 GPS 跳点），成绩无效，未记入历史。');
          return phase;
        }
        badSampleCount++;
        _last = s;
        return phase;
      }
    }
    final accuracyBad =
        (s.hAccM != null && s.hAccM! > maxHAccM) ||
        (s.speedAccMps != null && s.speedAccMps! > maxSpeedAccMps);
    if (accuracyBad) {
      badSampleCount++;
      if (phase == ChallengePhase.running) {
        _invalidate(
          'GPS 精度不足（水平精度 > 20 m 或速度精度 > 2.0 m/s），'
          '成绩无效，未记入历史。',
        );
        return phase;
      }
      // 待命期超门槛样本：不触发起表，只计数；本次样本不更新 _last
      // 以外的状态，避免一个坏点误起表。
      _last = s;
      return phase;
    }
    if (s.hasAnyAccuracy) _accuracySeenInRun = true;
    if (maxSpeedKmh == null || s.speedKmh > maxSpeedKmh!) {
      maxSpeedKmh = s.speedKmh;
    }
    _last = s;

    switch (type) {
      // v1.6.0：0-100 与 0-400 计时逻辑一致，只有目标速度不同；
      // 0-400 的硬件门槛在页面层拦截，引擎只看速度。
      case ChallengeType.accel0100:
      case ChallengeType.accel0400:
        if (phase == ChallengePhase.armed && s.speedKmh >= startThresholdKmh) {
          phase = ChallengePhase.running;
          startMs = s.timeMs;
        } else if (phase == ChallengePhase.running && s.speedKmh >= targetKmh) {
          _finish(s.timeMs);
        }
      case ChallengeType.brake1000:
        if (phase == ChallengePhase.armed && !_hasReachedTarget) {
          if (s.speedKmh >= targetKmh) _hasReachedTarget = true;
        } else if (phase == ChallengePhase.armed && _hasReachedTarget) {
          if (s.speedKmh < targetKmh) {
            phase = ChallengePhase.running;
            startMs = s.timeMs;
          }
        } else if (phase == ChallengePhase.running &&
            s.speedKmh <= stopThresholdKmh) {
          _finish(s.timeMs);
        }
    }
    if (startMs != null &&
        (phase == ChallengePhase.running || phase == ChallengePhase.finished)) {
      _curve.add(
        PerformanceCurvePoint(
          elapsedMs: s.timeMs - startMs!,
          speedKmh: s.speedKmh,
        ),
      );
      final splitPlan = switch (type) {
        ChallengeType.accel0100 => const [('0–50', 50.0), ('50–100', 100.0)],
        ChallengeType.accel0400 => const [
          ('0–100', 100.0),
          ('100–200', 200.0),
          ('200–300', 300.0),
          ('300–400', 400.0),
        ],
        ChallengeType.brake1000 => const [('100–50', 50.0), ('50–0', 2.0)],
      };
      while (_nextSplitIndex < splitPlan.length) {
        final (label, target) = splitPlan[_nextSplitIndex];
        final reached = type == ChallengeType.brake1000
            ? s.speedKmh <= target
            : s.speedKmh >= target;
        if (!reached) break;
        _splits.add(
          PerformanceSplit(
            label: label,
            targetKmh: target,
            durationMs: s.timeMs - (_lastSplitMs ?? startMs!),
          ),
        );
        _lastSplitMs = s.timeMs;
        _nextSplitIndex++;
      }
      final pressure = s.pressurePa;
      final temperature = s.temperatureC;
      if (pressure != null && temperature != null) {
        final density = airDensityKgM3(
          pressurePa: pressure,
          temperatureC: temperature,
        );
        if (density > 0) {
          _airDensitySum += density;
          _densityAltitudeSum += densityAltitudeM(
            pressurePa: pressure,
            temperatureC: temperature,
          );
          _environmentCount++;
        }
      }
    }
    return phase;
  }

  void _finish(int atMs) {
    if (!_accuracySeenInRun) {
      _invalidate('全程无 GPS 精度信息，成绩未验证，不记入历史与最好成绩。');
      return;
    }
    phase = ChallengePhase.finished;
    finishMs = atMs;
  }

  ChallengeOutcome get outcome {
    final duration =
        phase == ChallengePhase.finished && startMs != null && finishMs != null
        ? finishMs! - startMs!
        : null;
    final density = _environmentCount == 0
        ? null
        : _airDensitySum / _environmentCount;
    final altitude = _environmentCount == 0
        ? null
        : _densityAltitudeSum / _environmentCount;
    return ChallengeOutcome(
      type: type,
      phase: phase,
      durationMs: duration,
      invalidReason: invalidReason,
      maxSpeedKmh: maxSpeedKmh,
      badSampleCount: badSampleCount,
      airDensityKgM3: density,
      densityAltitudeM: altitude,
      normalizedDurationMs:
          duration != null && density != null && type != ChallengeType.brake1000
          ? normalizeAccelerationDurationMs(
              durationMs: duration,
              airDensityKgM3: density,
            )
          : null,
      splits: List.unmodifiable(_splits),
      curve: List.unmodifiable(_curve),
    );
  }

  /// 刹停待命期的 UI 提示：是否已见 ≥ 100 km/h。
  bool get hasReachedTarget => _hasReachedTarget;
}

/// 一条已保存的有效成绩。
class ChallengeRunRecord {
  const ChallengeRunRecord({
    required this.type,
    required this.durationMs,
    required this.createdMs,
    this.maxSpeedKmh,
    this.source = 'unknown',
    this.airDensityKgM3,
    this.densityAltitudeM,
    this.normalizedDurationMs,
    this.splits = const [],
    this.curve = const [],
  });

  final ChallengeType type;
  final int durationMs;
  final int createdMs;
  final double? maxSpeedKmh;
  final double? airDensityKgM3;
  final double? densityAltitudeM;
  final int? normalizedDurationMs;
  final List<PerformanceSplit> splits;
  final List<PerformanceCurvePoint> curve;

  /// 'phone' / 'external' / 'unknown'：调用方传入的来源标注，
  /// 本页不推断（Recorder 路径无法区分时写 unknown，不冒充）。
  final String source;

  double get durationSeconds => durationMs / 1000;

  /// 与另一条同项目成绩比较：负数表示本次更快，正数表示本次更慢。
  int deltaMsAgainst(ChallengeRunRecord other) => durationMs - other.durationMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': type.name,
    'durationMs': durationMs,
    'createdMs': createdMs,
    if (maxSpeedKmh != null) 'maxSpeedKmh': maxSpeedKmh,
    if (airDensityKgM3 != null) 'airDensityKgM3': airDensityKgM3,
    if (densityAltitudeM != null) 'densityAltitudeM': densityAltitudeM,
    if (normalizedDurationMs != null)
      'normalizedDurationMs': normalizedDurationMs,
    if (splits.isNotEmpty)
      'splits': splits.map((split) => split.toJson()).toList(),
    if (curve.isNotEmpty)
      'curve': curve.map((point) => point.toJson()).toList(),
    'source': source,
  };

  static ChallengeRunRecord? fromJson(Map<String, dynamic> json) {
    final typeName = (json['type'] ?? '').toString();
    final type = ChallengeType.values
        .where((t) => t.name == typeName)
        .firstOrNull;
    final durationMs = (json['durationMs'] as num?)?.toInt();
    final createdMs = (json['createdMs'] as num?)?.toInt();
    final rawSplits = json['splits'];
    final rawCurve = json['curve'];
    if (type == null || durationMs == null || createdMs == null) {
      return null;
    }
    return ChallengeRunRecord(
      type: type,
      durationMs: durationMs,
      createdMs: createdMs,
      maxSpeedKmh: (json['maxSpeedKmh'] as num?)?.toDouble(),
      airDensityKgM3: (json['airDensityKgM3'] as num?)?.toDouble(),
      densityAltitudeM: (json['densityAltitudeM'] as num?)?.toDouble(),
      normalizedDurationMs: (json['normalizedDurationMs'] as num?)?.toInt(),
      splits: rawSplits is List
          ? rawSplits
                .whereType<Map>()
                .map(
                  (e) =>
                      PerformanceSplit.fromJson(Map<String, dynamic>.from(e)),
                )
                .whereType<PerformanceSplit>()
                .toList()
          : const <PerformanceSplit>[],
      curve: rawCurve is List
          ? rawCurve
                .whereType<Map>()
                .map(
                  (e) => PerformanceCurvePoint.fromJson(
                    Map<String, dynamic>.from(e),
                  ),
                )
                .whereType<PerformanceCurvePoint>()
                .toList()
          : const <PerformanceCurvePoint>[],
      source: (json['source'] ?? 'unknown').toString(),
    );
  }
}

/// 历史成绩本机存储：Native.getFilesDir() 下的 JSON 文件，
/// 与 DeviceCenterStore 同款写法，不走服务器。无效成绩永不写入。
class PerformanceChallengeStore {
  static const String fileName = 'performance_challenge_history.json';

  static Future<List<ChallengeRunRecord>> load() async {
    try {
      final dir = await Native.getFilesDir();
      final file = File('$dir/$fileName');
      if (!await file.exists()) return const [];
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map((e) => ChallengeRunRecord.fromJson(Map<String, dynamic>.from(e)))
          .whereType<ChallengeRunRecord>()
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> save(List<ChallengeRunRecord> records) async {
    try {
      final dir = await Native.getFilesDir();
      final file = File('$dir/$fileName');
      await file.writeAsString(
        jsonEncode(records.map((r) => r.toJson()).toList()),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  static ChallengeRunRecord? bestFor(
    List<ChallengeRunRecord> records,
    ChallengeType type,
  ) {
    final mine = records.where((r) => r.type == type).toList();
    if (mine.isEmpty) return null;
    mine.sort((a, b) => a.durationMs.compareTo(b.durationMs));
    return mine.first;
  }
}

/// 性能测试挑战页（v1.0.2，第 7 项）。
///
/// 构造函数（主协调接线钩子，见回执）：
/// ```dart
/// PerformanceChallengePage(
///   onBack: () => Navigator.of(context).pop(),
///   recorder: rec, // 首页 / 记录页已有的 Recorder，不传则须传 speedSampleStream
/// )
/// ```
/// 不传 recorder 也不传 speedSampleStream 时，页面只展示、不计时。
class PerformanceChallengePage extends StatefulWidget {
  const PerformanceChallengePage({
    super.key,
    this.onBack,
    this.recorder,
    this.speedSampleStream,
    this.hardwareCheck,
    this.environmentReader,
  });

  /// 返回上一页的回调；不传则用 Navigator.maybePop。
  final VoidCallback? onBack;

  /// 已有 Recorder（推荐）：监听它读 curSpeed / curHAcc。
  /// 注意 Recorder 未保留速度精度 sAcc，且外接 GPS 路径不更新
  /// curHAcc（999 占位会被本页视为无精度信息），该路径成绩将判
  /// 未验证——这是现有 Recorder 的真实限制，不是本页的 bug 掩盖。
  final Recorder? recorder;

  /// 调用方把已有定位流映射成的速度样本流（可带 hAcc / speedAcc）。
  /// 与 recorder 二选一；两者都传时以 speedSampleStream 为准。
  final Stream<SpeedSample>? speedSampleStream;

  /// v1.6.0：0-400 的硬件门槛探针。返回 true 表示当前用的是驰迹自研硬件
  /// （BLE 外接 GNSS 正在供数）。不传视为“没有硬件”，0-400 一律不可测。
  /// 用回调而不是 bool：页面停留期间用户可能才把硬件连上。
  final bool Function()? hardwareCheck;

  /// 自研硬件最近一次气压/温度；没有气压计时返回 null，不归一化。
  final BaroSample? Function()? environmentReader;

  @override
  State<PerformanceChallengePage> createState() =>
      _PerformanceChallengePageState();
}

class _PerformanceChallengePageState extends State<PerformanceChallengePage> {
  ChallengeType _type = ChallengeType.accel0100;
  PerformanceChallengeEngine _engine = PerformanceChallengeEngine(
    ChallengeType.accel0100,
  );
  bool _safetyConfirmed = false;
  List<ChallengeRunRecord> _history = [];
  ChallengeOutcome? _lastOutcome;
  ChallengeRunRecord? _lastRecord;
  ChallengeRunRecord? _comparisonRecord;
  double? _curSpeedKmh;
  double? _curHAccM;
  double? _curSpeedAccMps;
  double? _curAirDensityKgM3;
  double? _curDensityAltitudeM;
  int _badSamples = 0;
  String? _notice;
  StreamSubscription<SpeedSample>? _streamSub;
  late final Future<void> _historyLoading;

  bool get _hasSource =>
      widget.recorder != null || widget.speedSampleStream != null;

  /// v1.6.0：0-400 必须判定为“自研硬件在供数”。每次调用都重新问一遍，
  /// 页面停留期间插上硬件立刻生效。
  bool get _hardwareReady => widget.hardwareCheck?.call() ?? false;

  @override
  void initState() {
    super.initState();
    _historyLoading = _loadHistory();
    if (widget.speedSampleStream != null) {
      _streamSub = widget.speedSampleStream!.listen(_onSample, onError: (_) {});
    } else {
      widget.recorder?.addListener(_onRecorderTick);
    }
  }

  @override
  void dispose() {
    _streamSub?.cancel();
    widget.recorder?.removeListener(_onRecorderTick);
    super.dispose();
  }

  Future<void> _loadHistory() async {
    final list = await PerformanceChallengeStore.load();
    if (!mounted) return;
    setState(() => _history = list);
  }

  void _onRecorderTick() {
    final rec = widget.recorder;
    if (rec == null || !mounted) return;
    // curHAcc == 999 是 Recorder 的“未知”占位（手机 GPS 无精度或
    // 外接 GPS 未更新时），必须映射为 null，绝不能把 999 当成 999 米
    // 精度或当成有效精度用。
    final hAcc = rec.curHAcc == 999 ? null : rec.curHAcc;
    final environment = widget.environmentReader?.call();
    _onSample(
      SpeedSample(
        timeMs: DateTime.now().millisecondsSinceEpoch,
        speedKmh: rec.curSpeed * 3.6,
        hAccM: hAcc,
        // Recorder 未保留 sAcc：此处恒为 null，精度门槛只看 hAcc；
        // 若 hAcc 亦为 null，本次成绩将判未验证（见引擎注释）。
        speedAccMps: null,
        pressurePa: environment?.pressurePa,
        temperatureC: environment?.temperatureC,
      ),
    );
  }

  void _onSample(SpeedSample s) {
    if (!mounted) return;
    final before = _engine.phase;
    final after = _engine.feed(s);
    final pressure = s.pressurePa;
    final temperature = s.temperatureC;
    final density = pressure == null || temperature == null
        ? null
        : airDensityKgM3(pressurePa: pressure, temperatureC: temperature);
    setState(() {
      _curSpeedKmh = s.speedKmh;
      _curHAccM = s.hAccM;
      _curSpeedAccMps = s.speedAccMps;
      _curAirDensityKgM3 = density != null && density > 0 ? density : null;
      _curDensityAltitudeM = density != null && density > 0
          ? densityAltitudeM(pressurePa: pressure!, temperatureC: temperature!)
          : null;
      _badSamples = _engine.badSampleCount;
    });
    if (before != after &&
        (after == ChallengePhase.finished || after == ChallengePhase.invalid)) {
      _onFinished();
    }
  }

  Future<void> _onFinished() async {
    final outcome = _engine.outcome;
    if (!mounted) return;
    if (!outcome.valid || outcome.durationMs == null) {
      setState(() {
        _lastOutcome = outcome;
        _lastRecord = null;
        _comparisonRecord = null;
        _notice = outcome.invalidReason ?? '本次成绩无效，未记入历史。';
      });
      return;
    }
    await _historyLoading;
    if (!mounted) return;
    final record = ChallengeRunRecord(
      type: outcome.type,
      durationMs: outcome.durationMs!,
      createdMs: DateTime.now().millisecondsSinceEpoch,
      maxSpeedKmh: outcome.maxSpeedKmh,
      airDensityKgM3: outcome.airDensityKgM3,
      densityAltitudeM: outcome.densityAltitudeM,
      normalizedDurationMs: outcome.normalizedDurationMs,
      splits: outcome.splits,
      curve: outcome.curve,
      // Recorder 路径无法可靠区分手机 / 外接来源时写 unknown，
      // 不冒充来源；调用方若能确定来源，可在后续版本经参数传入。
      source: 'unknown',
    );
    // 必须在把本次写入历史前取最佳，否则新纪录会错误地与自己比较。
    final previousBest = PerformanceChallengeStore.bestFor(
      _history,
      record.type,
    );
    setState(() {
      _lastOutcome = outcome;
      _lastRecord = record;
      _comparisonRecord = previousBest;
    });
    final next = [record, ..._history];
    final ok = await PerformanceChallengeStore.save(next);
    if (!mounted) return;
    setState(() {
      _history = next;
      _notice = ok ? '有效成绩已保存。' : '成绩有效，但本机保存失败，历史未写入。';
    });
  }

  void _selectType(ChallengeType t) {
    if (_engine.phase == ChallengePhase.running ||
        _engine.phase == ChallengePhase.armed) {
      setState(() => _notice = '计时进行中：请先取消当前计时再切换项目。');
      return;
    }
    // v1.6.0 硬性限制：0-400 只允许用驰迹自研硬件测。
    if (t.requiresOwnHardware && !_hardwareReady) {
      setState(
        () => _notice =
            '0-400 加速必须接入驰迹自研硬件（BLE 外接 GNSS）后测试：'
            '手机 GPS 在 300 km/h 以上的速度误差会让成绩不可信。',
      );
      return;
    }
    setState(() {
      _type = t;
      _engine = PerformanceChallengeEngine(t);
      _lastOutcome = null;
      _lastRecord = null;
      _comparisonRecord = null;
      _badSamples = 0;
      _notice = null;
    });
  }

  void _arm() {
    if (!_safetyConfirmed) {
      setState(() => _notice = '请先勾选顶部安全确认，再开始计时。');
      return;
    }
    if (!_hasSource) {
      setState(() => _notice = '未接入定位源，无法计时。');
      return;
    }
    if (_type.requiresOwnHardware && !_hardwareReady) {
      setState(() => _notice = '0-400 加速必须接入驰迹自研硬件（BLE 外接 GNSS）后测试。');
      return;
    }
    setState(() {
      _engine.arm();
      _lastOutcome = null;
      _lastRecord = null;
      _comparisonRecord = null;
      _badSamples = 0;
      _notice = switch (_type) {
        ChallengeType.accel0100 => '已待命：起步 ≥ 3 km/h 起表，到 100 km/h 停表。',
        ChallengeType.accel0400 =>
          '已待命：起步 ≥ 3 km/h 起表，到 400 km/h 停表（需自研硬件持续供数）。',
        ChallengeType.brake1000 =>
          '已待命：先加速到 100 km/h 以上，跌破 100 km/h 起表，到 ≤ 2 km/h 停表。',
      };
    });
  }

  void _cancel() {
    setState(() {
      _engine.cancel();
      _notice = '已取消当前计时，未记成绩。';
    });
  }

  Future<void> _deleteRecord(ChallengeRunRecord record) async {
    final next = _history.where((r) => r != record).toList();
    setState(() {
      _history = next;
      if (_lastRecord != null) {
        // 回退到仍存在的历史最佳，绝不能把本次成绩拿来与自己比较。
        _comparisonRecord = PerformanceChallengeStore.bestFor(
          next.where((item) => !identical(item, _lastRecord)).toList(),
          _lastRecord!.type,
        );
      }
    });
    final ok = await PerformanceChallengeStore.save(next);
    if (!mounted) return;
    setState(() {
      _notice = ok ? '已删除该条成绩。' : '删除失败：本机文件写入失败。';
    });
  }

  Future<void> _clearHistory() async {
    setState(() {
      _history = const [];
      _comparisonRecord = null;
    });
    final ok = await PerformanceChallengeStore.save(const []);
    if (!mounted) return;
    setState(() {
      _notice = ok ? '历史已清空。' : '清空失败：本机文件写入失败。';
    });
  }

  String get _phaseLabel => switch (_engine.phase) {
    ChallengePhase.idle => '未开始',
    ChallengePhase.armed =>
      _type == ChallengeType.brake1000 && _engine.hasReachedTarget
          ? '待命：已达 100 km/h，刹车跌破 100 即起表'
          : '待命：等待触发',
    ChallengePhase.running => '计时中…',
    ChallengePhase.finished => '已完成',
    ChallengePhase.invalid => '无效',
  };

  String _formatDate(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final two = (int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final bestAccel = PerformanceChallengeStore.bestFor(
      _history,
      ChallengeType.accel0100,
    );
    final bestBrake = PerformanceChallengeStore.bestFor(
      _history,
      ChallengeType.brake1000,
    );
    final bestAccel400 = PerformanceChallengeStore.bestFor(
      _history,
      ChallengeType.accel0400,
    );
    final busy =
        _engine.phase == ChallengePhase.armed ||
        _engine.phase == ChallengePhase.running;
    return Scaffold(
      backgroundColor: Colors.black,
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: widget.onBack ?? () => Navigator.of(context).maybePop(),
        ),
        title: Text('性能测试', style: TextStyle(color: Colors.white)),
      ),
      body: ListView(
        padding: withAppBarTopInset(context, const EdgeInsets.all(16)),
        children: [
          // 顶部第一块：安全提示（第 7 项硬性要求）。
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.orange.withValues(alpha: 0.5)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.warning_amber, color: Colors.orangeAccent),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text('安全提示',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  performanceChallengeSafetyNotice,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  performanceChallengeSafetyDetail,
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
                Material(
                  type: MaterialType.transparency,
                  child: CheckboxListTile(
                    value: _safetyConfirmed,
                    onChanged: (v) =>
                        setState(() => _safetyConfirmed = v ?? false),
                    title: Text('我已阅读并确认仅在封闭场地测试',
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                    activeColor: accent,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (!_hasSource)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text('未接入定位源，无法计时。',
                style: TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          if (_notice != null)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _notice!,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          // 项目选择：统一的深色分段控件，当前项目用主题红明确反馈。
          Container(
            key: const Key('performance-project-selector'),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF0D0F14),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.tune_rounded, color: accent, size: 18),
                    const SizedBox(width: 8),
                    Text('选择测试项目',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    Text('GPS 实测 · 无插值',
                      style: TextStyle(color: Colors.white38, fontSize: 11),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.045),
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: Row(
                    children: [
                      for (final t in ChallengeType.values)
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.only(
                              right: t == ChallengeType.values.last ? 0 : 4,
                            ),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              curve: Curves.easeOut,
                              height: 60,
                              decoration: BoxDecoration(
                                color: _type == t ? accent : Colors.transparent,
                                borderRadius: BorderRadius.circular(11),
                                boxShadow: _type == t
                                    ? [
                                        BoxShadow(
                                          color: accent.withValues(alpha: 0.22),
                                          blurRadius: 16,
                                          offset: const Offset(0, 6),
                                        ),
                                      ]
                                    : null,
                              ),
                              child: Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  onTap: () => _selectType(t),
                                  borderRadius: BorderRadius.circular(11),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          if (t.requiresOwnHardware &&
                                              !_hardwareReady) ...[
                                            Icon(
                                              Icons.lock_outline,
                                              size: 12,
                                              color: _type == t
                                                  ? Colors.white70
                                                  : Colors.white38,
                                            ),
                                            const SizedBox(width: 3),
                                          ],
                                          Flexible(
                                            child: Text(
                                              t.shortLabel,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: _type == t
                                                    ? Colors.white
                                                    : Colors.white70,
                                                fontFamily: 'Orbitron',
                                                fontSize: 14,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        t == ChallengeType.brake1000
                                            ? '制动'
                                            : '加速',
                                        style: TextStyle(
                                          color: _type == t
                                              ? Colors.white70
                                              : Colors.white38,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (_type.requiresOwnHardware) ...[
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        _hardwareReady
                            ? Icons.check_circle_outline
                            : Icons.info_outline,
                        size: 16,
                        color: _hardwareReady
                            ? Colors.greenAccent
                            : Colors.orangeAccent,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          _hardwareReady
                              ? '0-400：自研硬件已就绪，可以测试。'
                              : '0-400：必须接入驰迹自研硬件（BLE 外接 GNSS）。手机 GPS 在 300 km/h 以上'
                                    '误差过大，不提供手机 GPS 计时。',
                          style: TextStyle(
                            color: _hardwareReady
                                ? Colors.greenAccent
                                : Colors.orangeAccent,
                            fontSize: 11,
                            height: 1.45,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          // 实时速度与状态：速度为视觉中心，精度和环境作为次级信息。
          Container(
            key: const Key('performance-live-panel'),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF171920), Color(0xFF090B0F)],
              ),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: accent.withValues(alpha: 0.55),
                            blurRadius: 8,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('实时速度',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color:
                              (_engine.phase == ChallengePhase.invalid
                                      ? Colors.orangeAccent
                                      : accent)
                                  .withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _phaseLabel,
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            color: _engine.phase == ChallengePhase.invalid
                                ? Colors.orangeAccent
                                : Colors.white70,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      _curSpeedKmh?.toStringAsFixed(1) ?? '—',
                      style: const TextStyle(
                        color: Colors.white,
                        fontFamily: 'Orbitron',
                        fontSize: 64,
                        height: 1,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Text(
                      'km/h',
                      style: TextStyle(color: Colors.white38, fontSize: 14),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  _type.label,
                  style: const TextStyle(color: Colors.white38, fontSize: 12),
                ),
                const SizedBox(height: 22),
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.035),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      _liveMetric(
                        '水平精度',
                        _curHAccM == null
                            ? '无数据'
                            : '${_curHAccM!.toStringAsFixed(1)} m',
                      ),
                      _metricDivider(),
                      _liveMetric(
                        '速度精度',
                        _curSpeedAccMps == null
                            ? '无数据'
                            : '${_curSpeedAccMps!.toStringAsFixed(2)} m/s',
                      ),
                      _metricDivider(),
                      _liveMetric(
                        '异常样本',
                        '$_badSamples 条',
                        valueColor: _badSamples > 0
                            ? Colors.orangeAccent
                            : Colors.white,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.air_rounded,
                      color: Colors.white38,
                      size: 16,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        _curAirDensityKgM3 == null
                            ? '空气密度 / 密度高度：等待气压与温度'
                            : '空气密度 ${_curAirDensityKgM3!.toStringAsFixed(3)} kg/m³ · '
                                  '密度高度 ${_curDensityAltitudeM!.round()} m',
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 11,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: SizedBox(
                        height: 50,
                        child: FilledButton(
                          onPressed: busy || !_safetyConfirmed || !_hasSource
                              ? null
                              : _arm,
                          style: FilledButton.styleFrom(
                            backgroundColor: accent,
                            foregroundColor: Colors.white,
                            disabledBackgroundColor: Colors.white.withValues(
                              alpha: 0.07,
                            ),
                            disabledForegroundColor: Colors.white38,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            textStyle: const TextStyle(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          child: Text(S.current.t('开始待命：${_type.shortLabel}', 'Standby: ${_type.shortLabel}')),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: SizedBox(
                        height: 50,
                        child: OutlinedButton(
                          onPressed: busy ? _cancel : null,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white70,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.12),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          child: Text(S.current.t('取消计时', 'Cancel timer')),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (_lastOutcome != null) ...[
            _buildResultCard(accent),
            const SizedBox(height: 16),
          ],
          Container(
            key: const Key('performance-best-panel'),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: const Color(0xFF0D0F14),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.emoji_events_outlined, color: accent, size: 19),
                    const SizedBox(width: 8),
                    Text('最好成绩（仅有效成绩）',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _bestRow('0-100 加速', bestAccel),
                _bestRow('0-400 加速（自研硬件）', bestAccel400),
                _bestRow('100-0 刹停', bestBrake),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Container(
            key: const Key('performance-history-panel'),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: const Color(0xFF0D0F14),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.history_rounded, color: accent, size: 19),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text('历史列表（仅有效成绩）',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (_history.isNotEmpty)
                      TextButton(
                        onPressed: _clearHistory,
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white54,
                          minimumSize: const Size(52, 36),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(S.current.t('清空', 'Clear')),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_history.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: Column(
                        children: [
                          Icon(
                            Icons.timer_outlined,
                            color: Colors.white24,
                            size: 34,
                          ),
                          SizedBox(height: 10),
                          Text('暂无有效成绩',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 13,
                            ),
                          ),
                          SizedBox(height: 4),
                          Text('完成一次有效测试后会显示在这里',
                            style: TextStyle(
                              color: Colors.white30,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                for (final r in _history)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.03),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.055),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            r.type.shortLabel,
                            style: TextStyle(
                              color: accent,
                              fontFamily: 'Orbitron',
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('${r.type.label} · ${r.durationSeconds.toStringAsFixed(2)} 秒',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text('${_formatDate(r.createdMs)} · 来源 ${r.source}',
                                style: const TextStyle(
                                  color: Colors.white38,
                                  fontSize: 11,
                                ),
                              ),
                              if (r.normalizedDurationMs != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text('标准天气估算 ${(r.normalizedDurationMs! / 1000).toStringAsFixed(2)} 秒 · '
                                    '空气密度 ${r.airDensityKgM3!.toStringAsFixed(3)} kg/m³ · '
                                    '密度高度 ${r.densityAltitudeM!.round()} m',
                                    style: const TextStyle(
                                      color: Colors.white54,
                                      fontSize: 11,
                                      height: 1.4,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: () => _deleteRecord(r),
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white38,
                            minimumSize: const Size(48, 36),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: Text(S.current.t('删除', 'Delete')),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Material(
            color: Colors.white.withValues(alpha: 0.025),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.055)),
            ),
            clipBehavior: Clip.antiAlias,
            child: Theme(
              data: Theme.of(context)
                  .copyWith(dividerColor: Colors.transparent),
              child: const ExpansionTile(
                initiallyExpanded: false,
                iconColor: Colors.white54,
                collapsedIconColor: Colors.white38,
                leading: Icon(
                  Icons.rule_rounded,
                  color: Colors.white54,
                  size: 20,
                ),
                title: Text('计时与无效判定规则',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  Text('计时规则：0-100 / 0-400 自 ≥ 3 km/h 起表，分别到 100 / 400 km/h 停表；'
                    '100-0 先达 100 km/h，跌破 100 km/h 起表，到 ≤ 2 km/h 停表。'
                    '0-400 必须使用驰迹自研硬件（BLE 外接 GNSS）计时，手机 GPS 不出成绩。'
                    '无效判定：计时中精度超门槛（hAcc > 20 m 或速度精度 > 2.0 m/s）、'
                    '采样中断超 2 秒、单步跳变 > 50 km/h、全程无精度信息。',
                    style: TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                      height: 1.6,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResultCard(Color accent) {
    final outcome = _lastOutcome!;
    if (!outcome.valid) {
      return Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: const Color(0xFF17120B),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.error_outline, color: Colors.orangeAccent),
            const SizedBox(width: 12),
            Expanded(
              child: Text('本次成绩无效\n${outcome.invalidReason ?? '未知原因'}',
                style: const TextStyle(color: Colors.white70, height: 1.5),
              ),
            ),
          ],
        ),
      );
    }

    final record = _lastRecord!;
    final comparison = _comparisonRecord;
    final delta = comparison == null ? null : record.deltaMsAgainst(comparison);
    final deltaLabel = delta == null
        ? ''
        : delta == 0
        ? '持平'
        : '${delta < 0 ? '快' : '慢'} ${(delta.abs() / 1000).toStringAsFixed(2)} 秒';
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF191B22), Color(0xFF0B0C10)],
        ),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: accent.withValues(alpha: 0.32)),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.08),
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.flag_rounded, color: accent, size: 20),
              const SizedBox(width: 8),
              Text('本次结果 · ${record.type.label}',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                record.durationSeconds.toStringAsFixed(2),
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: 'Orbitron',
                  fontSize: 54,
                  height: 1,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 4),
                child: Text('秒', style: TextStyle(color: Colors.white54)),
              ),
              const Spacer(),
              Text('最高 ${record.maxSpeedKmh?.toStringAsFixed(1) ?? '—'} km/h',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
          ),
          if (record.normalizedDurationMs != null) ...[
            const SizedBox(height: 12),
            Text('标准天气估算：${(record.normalizedDurationMs! / 1000).toStringAsFixed(2)} 秒 · '
              '平均空气密度 ${record.airDensityKgM3!.toStringAsFixed(3)} kg/m³ · '
              '密度高度 ${record.densityAltitudeM!.round()} m（实测成绩不变）',
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ],
          const SizedBox(height: 20),
          Text('本次 vs 历史最佳',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          if (comparison == null)
            Text('暂无历史最佳对比。',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            )
          else
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.045),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('本次 / 历史最佳',
                          style: TextStyle(color: Colors.white38, fontSize: 11),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          '${record.durationSeconds.toStringAsFixed(2)} / '
                          '${comparison.durationSeconds.toStringAsFixed(2)} 秒',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color:
                          (delta! <= 0
                                  ? Colors.greenAccent
                                  : Colors.orangeAccent)
                              .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      deltaLabel,
                      style: TextStyle(
                        color: delta <= 0
                            ? Colors.greenAccent
                            : Colors.orangeAccent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 22),
          Text('分段成绩',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          for (final split in record.splits)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  Container(
                    width: 4,
                    height: 20,
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Row(
                      children: [
                        Text(
                          split.label,
                          style: const TextStyle(color: Colors.white70),
                        ),
                        const SizedBox(width: 5),
                        const Text(
                          'km/h',
                          style: TextStyle(color: Colors.white38, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  Text('${(split.durationMs / 1000).toStringAsFixed(2)} 秒',
                    style: const TextStyle(
                      color: Colors.white,
                      fontFamily: 'Orbitron',
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 14),
          Text('速度曲线',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            children: [
              _chartLegend('本次', accent),
              if (comparison != null && comparison.curve.isNotEmpty)
                _chartLegend('历史最佳', Colors.white54),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 220,
            width: double.infinity,
            child: PerformanceSpeedChart(
              key: const Key('performance-speed-chart'),
              current: record.curve,
              comparison: comparison?.curve ?? const [],
            ),
          ),
          if (comparison != null && comparison.curve.isEmpty)
            Text('历史成绩没有速度曲线，仅显示成绩差值。',
              style: TextStyle(color: Colors.white38, fontSize: 11),
            ),
          const SizedBox(height: 6),
          Text('分段与曲线均来自真实 GPS 样本，不做插值或补点。',
            style: TextStyle(color: Colors.white38, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _chartLegend(String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 14,
          height: 3,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: const TextStyle(color: Colors.white54, fontSize: 11),
        ),
      ],
    );
  }

  Widget _liveMetric(
    String label,
    String value, {
    Color valueColor = Colors.white,
  }) {
    return Expanded(
      child: Column(
        children: [
          Text(
            label,
            style: const TextStyle(color: Colors.white38, fontSize: 10),
          ),
          const SizedBox(height: 5),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: valueColor,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricDivider() {
    return Container(
      width: 1,
      height: 30,
      color: Colors.white.withValues(alpha: 0.07),
    );
  }

  Widget _bestRow(String label, ChallengeRunRecord? best) {
    final accent = Theme.of(context).colorScheme.primary;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.09),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.speed_rounded, color: accent, size: 17),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                best == null
                    ? '—'
                    : '${best.durationSeconds.toStringAsFixed(2)} 秒',
                style: TextStyle(
                  color: best == null ? Colors.white30 : Colors.white,
                  fontFamily: 'Orbitron',
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (best?.normalizedDurationMs != null)
                Text('标准天气估算 ${(best!.normalizedDurationMs! / 1000).toStringAsFixed(2)} 秒',
                  style: const TextStyle(color: Colors.white38, fontSize: 10),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class PerformanceSpeedChart extends StatelessWidget {
  const PerformanceSpeedChart({
    super.key,
    required this.current,
    this.comparison = const [],
  });

  final List<PerformanceCurvePoint> current;
  final List<PerformanceCurvePoint> comparison;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _PerformanceSpeedChartPainter(
        current: current,
        comparison: comparison,
        accent: Theme.of(context).colorScheme.primary,
      ),
      child: const SizedBox.expand(),
    );
  }
}

class _PerformanceSpeedChartPainter extends CustomPainter {
  const _PerformanceSpeedChartPainter({
    required this.current,
    required this.comparison,
    required this.accent,
  });

  final List<PerformanceCurvePoint> current;
  final List<PerformanceCurvePoint> comparison;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final points = [...current, ...comparison];
    if (points.isEmpty || size.width < 80 || size.height < 60) return;
    final maxTimeMs = points.fold<int>(
      1000,
      (value, point) => math.max(value, point.elapsedMs),
    );
    final maxSpeed = points.fold<double>(
      0,
      (value, point) => math.max(value, point.speedKmh),
    );
    final yMax = math.max(50, ((maxSpeed * 1.1) / 50).ceil() * 50).toDouble();
    final rect = Rect.fromLTRB(42, 12, size.width - 12, size.height - 28);
    if (rect.width <= 0 || rect.height <= 0) return;

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08)
      ..strokeWidth = 1;
    void drawLabel(String text, Offset offset) {
      final painter = TextPainter(
        text: TextSpan(
          text: text,
          style: const TextStyle(color: Colors.white38, fontSize: 10),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, offset);
    }

    for (var i = 0; i <= 4; i++) {
      final y = rect.top + rect.height * i / 4;
      canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), gridPaint);
      drawLabel((yMax * (4 - i) / 4).round().toString(), Offset(0, y - 6));
    }
    for (var i = 0; i <= 4; i++) {
      final x = rect.left + rect.width * i / 4;
      canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), gridPaint);
      final label = '${(maxTimeMs * i / 4000).toStringAsFixed(1)}s';
      final width = label.length * 6.0;
      drawLabel(label, Offset(x - width / 2, rect.bottom + 8));
    }

    Offset pointOffset(PerformanceCurvePoint point) => Offset(
      rect.left + rect.width * point.elapsedMs / maxTimeMs,
      rect.bottom - rect.height * point.speedKmh / yMax,
    );
    void drawSeries(
      List<PerformanceCurvePoint> series,
      Color color,
      double strokeWidth,
      bool showEndPoint,
    ) {
      if (series.isEmpty) return;
      final path = Path();
      for (var i = 0; i < series.length; i++) {
        final offset = pointOffset(series[i]);
        if (i == 0) {
          path.moveTo(offset.dx, offset.dy);
        } else {
          path.lineTo(offset.dx, offset.dy);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
      if (showEndPoint) {
        canvas.drawCircle(pointOffset(series.last), 4, Paint()..color = color);
        canvas.drawCircle(
          pointOffset(series.last),
          4,
          Paint()
            ..color = Colors.white70
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
      }
    }

    drawSeries(comparison, Colors.white54, 2, false);
    drawSeries(current, accent, 3, true);
  }

  @override
  bool shouldRepaint(covariant _PerformanceSpeedChartPainter oldDelegate) =>
      oldDelegate.current != current ||
      oldDelegate.comparison != comparison ||
      oldDelegate.accent != accent;
}
