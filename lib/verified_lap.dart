/// 本机“已验证圈速”徽章（纯本地判定，不联网、不上榜）。
///
/// 判定口径（三条全中才算已验证）：
/// 1. 有效计入圈：不是停留圈 / 未被计时圈规则排除 / 有分段数据
///    （与 track_sector_data.dart 的 lapInvalidReason 同口径）；
/// 2. 外接 GPS 更新率 ≥ 10Hz：只统计该圈内 provider == 'external'
///    的实测点，用相邻采样间隔的中位数换算 Hz；低于 10Hz 不算
///    （外接模块标称值不等于实测值，必须按轨迹实测间隔判）；
/// 3. 定位精度达标：同一批外接实测点的水平精度 hAcc 中位数 ≤ 5m。
///
/// 手机 GPS / 混合来源 / 样本不足 / 精度超限一律不通过，界面显示
/// 未通过原因。云端榜单暂不做（用户已定：本机徽章先行），本文件
/// 不产生任何上传行为。
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_locale.dart';
import 'gps_source.dart';
import 'models.dart';
import 'track_sector_data.dart';
import 'track_timing.dart';

/// 已验证圈速的最低外接 GPS 更新率（Hz）。
const double kVerifiedMinHz = 10;

/// 已验证圈速的最大允许水平精度中位数（米）。
const double kVerifiedMaxAccM = 5.0;

/// 最少外接实测样本数：低于该值不给结论（样本不足）。
const int kVerifiedMinSamples = 100;

/// 单圈验证结果。
class LapVerification {
  const LapVerification({
    required this.verified,
    required this.hz,
    required this.medianAccM,
    required this.sampleCount,
    required this.failures,
    required this.gpsSource,
    required this.lapCounted,
  });

  final bool verified;

  /// 实测更新率（Hz）；无外接点时 0。
  final double hz;

  /// 水平精度中位数（米）；无有效精度时取 double.infinity。
  final double medianAccM;

  /// 参与判定的外接实测点数。
  final int sampleCount;

  /// 未通过原因（中文短句，可直接展示）。
  final List<String> failures;

  final GpsSource gpsSource;
  final bool lapCounted;
}

/// 计算单圈验证结果。[lap] 为 null 时只做整节来源判断（不通过）。
LapVerification verifyLapGps(
  Trip trip,
  Lap? lap, {
  double minHz = kVerifiedMinHz,
  double maxAccM = kVerifiedMaxAccM,
  int minSamples = kVerifiedMinSamples,
}) {
  final failures = <String>[];
  if (lap == null) {
    return LapVerification(
      verified: false,
      hz: 0,
      medianAccM: double.infinity,
      sampleCount: 0,
      failures: const ['没有可验证的圈'],
      gpsSource: classifyGpsSource(trip.points.map((p) => p.provider)),
      lapCounted: false,
    );
  }
  final counted = lapInvalidReason(lap) == null;
  if (!counted) failures.add('该圈未计入成绩');

  final external = trip.points
      .where(
        (p) =>
            !p.estimated &&
            p.timeMs >= lap.startMs &&
            p.timeMs <= lap.endMs &&
            p.provider.trim().toLowerCase() == 'external',
      )
      .toList();
  final source = classifyGpsSource(trip.points.map((p) => p.provider));
  if (source != GpsSource.external) {
    failures.add('非纯外接 GPS（当前：${source.label.isEmpty ? '未知来源' : source.label}）');
  }
  if (external.length < minSamples) {
    failures.add('外接 GPS 样本不足（${external.length} 点，需 ≥ $minSamples）');
    return LapVerification(
      verified: false,
      hz: 0,
      medianAccM: double.infinity,
      sampleCount: external.length,
      failures: failures,
      gpsSource: source,
      lapCounted: counted,
    );
  }

  final dt = <double>[];
  for (var i = 1; i < external.length; i++) {
    final d = (external[i].timeMs - external[i - 1].timeMs).toDouble();
    if (d > 0) dt.add(d);
  }
  final medianDt = _percentile(dt, 0.5);
  final hz = medianDt > 0 ? 1000 / medianDt : 0.0;
  if (hz < minHz) {
    failures.add(
      '定位更新率 ${hz.toStringAsFixed(1)}Hz，需 ≥ ${minHz.toStringAsFixed(0)}Hz',
    );
  }

  final acc = external
      .map((p) => p.hAcc)
      .where((a) => a.isFinite && a >= 0 && a < 900)
      .toList();
  final medianAcc = acc.isEmpty ? double.infinity : _percentile(acc, 0.5);
  if (acc.isNotEmpty && medianAcc > maxAccM) {
    failures.add(
      '定位精度中位数 ${medianAcc.toStringAsFixed(1)}m，需 ≤ ${maxAccM.toStringAsFixed(0)}m',
    );
  } else if (acc.isEmpty) {
    failures.add('定位精度缺失（设备未上报 hAcc）');
  }

  return LapVerification(
    verified: failures.isEmpty,
    hz: hz,
    medianAccM: medianAcc,
    sampleCount: external.length,
    failures: failures,
    gpsSource: source,
    lapCounted: counted,
  );
}

/// 中位数 / 分位数（0~1，线性插值）。空列表返回 0。
double _percentile(List<double> values, double p) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort((a, b) => a.compareTo(b));
  if (sorted.length == 1) return sorted.first;
  final pos = (sorted.length - 1) * p.clamp(0.0, 1.0);
  final lo = pos.floor();
  final hi = math.min(sorted.length - 1, lo + 1);
  final t = pos - lo;
  return sorted[lo] * (1 - t) + sorted[hi] * t;
}

/// “已验证圈速”小徽章：绿底 + 对勾。未验证时不渲染（由调用方决定
/// 是否显示原因，不在圈速行里塞一行失败说明，避免列表变噪）。
class VerifiedLapBadge extends StatelessWidget {
  const VerifiedLapBadge({super.key, this.compact = true});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Tooltip(
      message: s.t(
        '已验证：外接 GPS ≥10Hz、定位精度达标、有效计入圈',
        'Verified: external GPS ≥10Hz, accuracy in spec, counted lap',
      ),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 5 : 7,
          vertical: compact ? 1 : 2,
        ),
        decoration: BoxDecoration(
          color: const Color(0xFF16A34A).withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: const Color(0xFF16A34A).withValues(alpha: 0.55),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.verified_outlined,
              size: 10,
              color: Color(0xFF4ADE80),
            ),
            const SizedBox(width: 3),
            Text(
              s.t('已验证', 'Verified'),
              style: const TextStyle(
                color: Color(0xFF4ADE80),
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
