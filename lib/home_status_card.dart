import 'package:flutter/material.dart';

import 'app_locale.dart';

/// 首页上次赛道记录「轻提示条」。
///
/// 不再做成独立卡片：只在赛道/卡丁模式下、紧贴模式行下方出现，
/// 用一行文字把赛道名与最快圈速带过，避免在大片留白里突兀地
/// 挂一张卡片。日期 / 距离 / 时长不占首页高度；空态不编造圈速。
class HomeLastTrackReview extends StatelessWidget {
  final String? trackName;
  final String bestLapText;
  final VoidCallback? onTap;

  const HomeLastTrackReview({
    super.key,
    this.trackName,
    this.bestLapText = '',
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final name = trackName;
    final accent = Theme.of(context).colorScheme.primary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: name == null ? null : onTap,
        borderRadius: BorderRadius.circular(8),
        // 收短：卡片只占内容宽度、居中，不再通栏占满整行。
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.flag,
                size: 15,
                color: name == null ? Colors.white30 : accent,
              ),
              const SizedBox(width: 6),
              Text(
                s.t('上次赛道', 'Last track'),
                style: const TextStyle(color: Colors.white54, fontSize: 13),
              ),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 130),
                child: Text(
                  name ?? s.t('暂无赛道记录', 'No track sessions'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: name == null ? Colors.white38 : Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (name != null) ...[
                const SizedBox(width: 8),
                Text(
                  s.t('最快', 'Best'),
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                const SizedBox(width: 4),
                Text(
                  bestLapText,
                  style: TextStyle(
                    color: accent,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (onTap != null)
                  const Padding(
                    padding: EdgeInsets.only(left: 2),
                    child: Icon(
                      Icons.chevron_right,
                      size: 14,
                      color: Colors.white30,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 首页三个轻量设备状态药丸：GPS 模块 / OBD / 运动相机。
/// 不包大卡、不显示行程摘要，也不再重复提供“开始记录”入口。
enum HomeStatusTone { ok, warn, off }

class HomeStatusItem {
  final IconData icon;
  final String label;
  final HomeStatusTone tone;

  const HomeStatusItem({
    required this.icon,
    required this.label,
    required this.tone,
  });
}

class HomeStatusPills extends StatelessWidget {
  final List<HomeStatusItem> items;

  const HomeStatusPills({super.key, required this.items});

  Color _toneColor(HomeStatusTone tone) => switch (tone) {
    HomeStatusTone.ok => Colors.green,
    HomeStatusTone.warn => Colors.amber,
    HomeStatusTone.off => Colors.white38,
  };

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(child: _pill(items[i])),
          ],
        ],
      ),
    );
  }

  Widget _pill(HomeStatusItem item) {
    final color = _toneColor(item.tone);
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(item.icon, size: 16, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                item.label,
                maxLines: 1,
                // 14 → 12：首页三颗状态药丸只做快速状态提示，
                // 字号小一号后长设备名也不容易把药丸撑爆。
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
