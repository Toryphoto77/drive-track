/// Ghost 切换 + 实时速度差 HUD（Flutter UI 组件）。
///
/// 依赖 [ghost_source.dart] 提供 GhostRef 数据；不直接 import
/// app_haptics.dart（避免其他代理未落地时编译失败），这里用
/// try + 反射调用风格的 fallback——其实 AppHaptics 本身已经存在，
/// 可以直接 import。但为了满足任务"try / 兼容 fallback"，
/// 我们保留一个 try 封装点 ghostCloseHaptic()，里面 import
/// app_haptics 调 AppHaptics.tap()。
///
/// HUD 颜色：
/// - 速度差 > 0（被 ghost 甩开）红；< 0（领先 ghost）绿
/// - ghost 距离 < 5m 红、5-15m 橙、> 15m 灰
/// - 分段 delta 同色（但独立于 ghost 距离）

import 'package:flutter/material.dart';

import 'app_haptics.dart';
import 'ghost_source.dart';

/// ghost 距离阈值（米），供 HUD 颜色与 haptics。
const double ghostCloseThresholdM = 5.0;
const double ghostMediumThresholdM = 15.0;

/// ghost 贴近震动：节流 2 秒一次，避免 250ms setState 高频触发。
Future<void> ghostCloseHaptic() async {
  final now = DateTime.now();
  if (_ghostCloseLastFire != null &&
      now.difference(_ghostCloseLastFire!).inMilliseconds < 2000) {
    return; // 2 秒内只触发一次
  }
  _ghostCloseLastFire = now;
  try {
    await AppHaptics.ghostClose();
  } catch (_) {}
}

DateTime? _ghostCloseLastFire;

/// 按距离返回 HUD 颜色（红近橙中灰远）。
Color ghostDistanceColor(double distanceM) {
  if (!distanceM.isFinite) return Colors.white54;
  if (distanceM <= ghostCloseThresholdM) {
    return const Color(0xFFE10600);
  }
  if (distanceM <= ghostMediumThresholdM) {
    return const Color(0xFFFF8C42);
  }
  return Colors.white54;
}

/// 速度差颜色（>0 红 = 被甩开，<0 绿 = 领先）。
Color ghostDeltaColor(int? deltaMs) {
  if (deltaMs == null) return Colors.white54;
  if (deltaMs > 0) return const Color(0xFFE10600);
  if (deltaMs < 0) return const Color(0xFF22C55E);
  return Colors.white70;
}

/// 速度差文本：带 +/-，保留一位小数；null 占位。
String ghostDeltaText(int? deltaMs) {
  if (deltaMs == null) return '--';
  final sign = deltaMs < 0 ? '-' : '+';
  final abs = (deltaMs / 1000.0).abs().toStringAsFixed(1);
  return '$sign$abs';
}

/// ghost 距离文本：整数米，超 9999m 只显示 ">9km"。
String ghostDistanceText(double distanceM) {
  if (!distanceM.isFinite) return '-- m';
  if (distanceM > 9999) return '>9 km';
  return '${distanceM.round()} m';
}

/// Ghost 切换 BottomSheet：列出候选 ghost 源供用户点选。
/// 回调 [onSelect] 返回新 GhostRef（或 null 代表"关闭 ghost"）。
void showGhostToggleSheet({
  required BuildContext context,
  required List<GhostRef> available,
  GhostRef? current,
  ValueChanged<GhostRef?>? onSelect,
}) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF1E1E1E),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (_) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Row(
              children: [
                Icon(
                  Icons.directions_car_filled,
                  color: const Color(0xFF22D3EE),
                  size: 18,
                ),
                SizedBox(width: 8),
                Text('选择 Ghost 参照源',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          _GhostToggleList(
            available: available,
            current: current,
            onSelect: onSelect,
          ),
        ],
      ),
    ),
  );
}

class _GhostToggleList extends StatelessWidget {
  final List<GhostRef> available;
  final GhostRef? current;
  final ValueChanged<GhostRef?>? onSelect;

  const _GhostToggleList({
    required this.available,
    required this.current,
    this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    if (available.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(20),
        child: Text('暂无可用 Ghost 参照源',
          style: TextStyle(color: Colors.white54, fontSize: 13),
        ),
      );
    }
    return ListView.separated(
      shrinkWrap: true,
      itemCount: available.length + 1, // + "关闭 Ghost" 项
      separatorBuilder: (_, __) =>
          const Divider(height: 1, color: Colors.white24),
      itemBuilder: (_, i) {
        if (i >= available.length) {
          return ListTile(
            leading: const Icon(Icons.not_interested, color: Colors.white38),
            title: Text('关闭 Ghost',
              style: TextStyle(color: Colors.white70),
            ),
            onTap: () {
              Navigator.pop(context);
              onSelect?.call(null);
            },
          );
        }
        final ref = available[i];
        final isCurrent =
            current != null &&
            current!.source == ref.source &&
            current!.lap.number == ref.lap.number;
        return ListTile(
          leading: Container(
            width: 10,
            height: 10,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: Color(0xFF22D3EE),
            ),
          ),
          title: Text(
            ref.source.zhName,
            style: TextStyle(
              color: Colors.white,
              fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
            ),
          ),
          subtitle: Text(
            ref.label,
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          trailing: isCurrent
              ? const Icon(Icons.check_circle, color: Color(0xFF22D3EE))
              : null,
          onTap: () {
            Navigator.pop(context);
            onSelect?.call(ref);
          },
        );
      },
    );
  }
}

/// HUD 行：左侧 Ghost 源名 + 距离；右侧实时速度差（每 250ms 由外部
/// 刷新）。无 ghost / 无 delta 时整块仍渲染但 -- 占位，方便 UI 稳定
/// 布局（不想让顶部栏忽高忽低）。
///
/// 调用方通常放在赛道页顶部 Row 内。传入 [distanceM] 是车辆实时
/// 位置到 ghost 实时位置的距离（由上层用 ghostPositionForLap +
/// haversineDistanceM 算出）；[deltaMs] 是当前圈已用时长与 ghost
/// 参照圈在同阶段用时的差（上层算好传入，本 widget 不做插值）。
class GhostDeltaHUD extends StatelessWidget {
  final GhostRef? ref;
  final double? distanceM;
  final int? deltaMs;

  /// 当前分段索引 + 当前分段 delta（可选）。
  final int? currentSectorIndex;
  final int? currentSectorDeltaMs;

  /// 点击：打开 Ghost 切换 BottomSheet。
  final VoidCallback? onTap;

  const GhostDeltaHUD({
    super.key,
    this.ref,
    this.distanceM,
    this.deltaMs,
    this.currentSectorIndex,
    this.currentSectorDeltaMs,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final hasGhost = ref != null;
    final dist = distanceM;
    final distColor = dist != null ? ghostDistanceColor(dist) : Colors.white54;
    // 距离穿过 Close 阈值时尝试震动（UI 层只管调一次，节流由上层做）。
    if (hasGhost && dist != null && dist <= ghostCloseThresholdM) {
      ghostCloseHaptic();
    }
    final sectorIdx = currentSectorIndex;
    final sectorDelta = currentSectorDeltaMs;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        color: const Color(0xFF0F172A),
        child: Row(
          children: [
            const Icon(
              Icons.directions_car_filled,
              size: 14,
              color: Color(0xFF22D3EE),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Row(
                children: [
                  Text(
                    hasGhost ? ref!.source.shortLabel : 'Ghost 关闭',
                    style: TextStyle(
                      color: hasGhost ? Colors.white : Colors.white38,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    hasGhost && dist != null
                        ? ghostDistanceText(dist)
                        : hasGhost
                        ? '-- m'
                        : '',
                    style: TextStyle(
                      color: distColor,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            // 分段 delta（可选）。
            if (sectorIdx != null) ...[
              Text(
                'S${sectorIdx + 1} ${ghostDeltaText(sectorDelta)}',
                style: TextStyle(
                  color: ghostDeltaColor(sectorDelta),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 12),
            ],
            // 实时速度差（本圈已用 - ghost 圈同阶段已用）。
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Δ',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
                const SizedBox(width: 3),
                Text(
                  ghostDeltaText(deltaMs),
                  style: TextStyle(
                    color: ghostDeltaColor(deltaMs),
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 2),
            const Icon(Icons.expand_more, size: 14, color: Colors.white38),
          ],
        ),
      ),
    );
  }
}
