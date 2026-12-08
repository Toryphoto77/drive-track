import 'package:flutter/material.dart';

import 'app_locale.dart';

/// 设备中心共用扫描组件（v1.2.12 抽出，v1.7.x 极简化）。
/// 运动相机页与外接 GPS 页共用一套（两页一致，不许各改各的）。
///
/// v1.7.x 按参考图收敛为极简样式：
/// - 扫描条：左侧小图标 / 波纹 + 一行状态文字 + 右侧「扫描 / 停止」文字按钮，
///   不再有 56px 大红圈、大标题说明和整宽大按钮。
/// - 设备行：左侧红色圆角图标 + 名称 + 一行副信息（信号 / 地址）+ 右侧一个
///   动作按钮（实心「连接」/ 描边「配对」/ 灰色「已连接」）。
/// - 扫描 / 连接逻辑一律不动，各页把自己的状态与回调传进来。

/// 扫描波纹由一个 CustomPaint 绘制，动画帧不再重建整棵圆环组件树。
class DeviceScanRipple extends StatefulWidget {
  const DeviceScanRipple({
    super.key,
    required this.icon,
    this.size = 132,
    this.scanning = true,
  });

  final IconData icon;
  final double size;

  /// 扫描中波纹扩散；未扫描时只画静态光圈（中部聚焦台也常驻显示）。
  final bool scanning;

  @override
  State<DeviceScanRipple> createState() => _DeviceScanRippleState();
}

class _DeviceScanRippleState extends State<DeviceScanRipple>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final primary = Theme.of(context).colorScheme.primary;
    return RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _DeviceScanRipplePainter(
            _ctrl,
            primary,
            scanning: widget.scanning,
          ),
          child: Center(
            child: Icon(
              widget.icon,
              color: primary,
              size: size <= 56 ? 28 : size * 0.28,
            ),
          ),
        ),
      ),
    );
  }
}

class _DeviceScanRipplePainter extends CustomPainter {
  _DeviceScanRipplePainter(this.progress, this.color, {this.scanning = true})
    : super(repaint: progress);

  final Animation<double> progress;
  final Color color;
  final bool scanning;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    if (scanning) {
      for (var i = 0; i < 3; i++) {
        final phase = (progress.value + i / 3) % 1.0;
        line.color = color.withValues(alpha: 0.48 * (1 - phase));
        canvas.drawCircle(
          center,
          size.shortestSide * (0.16 + 0.32 * phase),
          line,
        );
      }
    } else {
      // 静态弱光环：中心图标外一圈淡环，表示待扫描状态。
      line.color = color.withValues(alpha: 0.22);
      canvas.drawCircle(center, size.shortestSide * 0.30, line);
    }
  }

  @override
  bool shouldRepaint(covariant _DeviceScanRipplePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.scanning != scanning;
}

/// 扫描条（极简）：标题 + 一行状态 + 扫描/停止，可选脚注与权限提示。
///
/// v1.8.6：[flat] = true 时去掉外层卡片的背景 / 圆角 / 边框，只保留
/// 内容，用于“底部面板内嵌”场景——面板本身已是容器，再套一层卡片
/// 就是用户吐槽的“卡片套卡片”。全屏独立页仍用默认带框样式。
class DeviceScanCard extends StatelessWidget {
  const DeviceScanCard({
    super.key,
    required this.title,
    required this.description,
    required this.icon,
    required this.scanning,
    required this.scanLabel,
    required this.stopLabel,
    required this.onScanToggle,
    required this.statusLine,
    this.scanButtonIcon,
    this.footnote,
    this.permNotice,
    this.onOpenSettings,
    this.flat = false,
    this.heroRipple = false,
  });

  final String title;
  final String description;
  final IconData icon;

  /// 扫描中：左侧换成波纹动画，按钮变停止态。
  final bool scanning;

  final String scanLabel;
  final String stopLabel;
  final VoidCallback onScanToggle;

  /// 一行状态文字：空态 / 扫描中 / 扫描结果摘要，各页自己算好传进来。
  final String statusLine;

  /// 未扫描时扫描按钮的图标（保留参数以兼容既有调用；极简样式下不再显示）。
  final IconData? scanButtonIcon;

  /// 卡片底部小字脚注，可空。
  final String? footnote;

  /// 权限未授予时的提示（与“去系统设置”按钮一起出现），可空。
  final String? permNotice;
  final VoidCallback? onOpenSettings;

  /// 扁平模式：去掉外层卡片背景 / 圆角 / 边框（底部面板内嵌时用）。
  final bool flat;

  /// 扫描波纹放卡片下方居中展示（匹配设备面板：避免和顶部两个类型按钮挤在一起）。
  /// 顶部行始终用静态小图标；扫描中时下方显示 132px 居中的大波纹。
  final bool heroRipple;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      padding: EdgeInsets.fromLTRB(
        flat ? 2 : 14,
        flat ? 4 : 12,
        flat ? 2 : 8,
        flat ? 4 : 12,
      ),
      decoration: flat
          ? null
          : BoxDecoration(
              color: const Color(0xFF0B0E13),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white12),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 48,
                height: 48,
                child: scanning && !heroRipple
                    ? DeviceScanRipple(icon: icon, size: 48)
                    : Container(
                        decoration: BoxDecoration(
                          color: primary.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(icon, color: primary, size: 28),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      statusLine,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              TextButton(
                onPressed: onScanToggle,
                style: TextButton.styleFrom(
                  foregroundColor: scanning ? Colors.white70 : primary,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 44),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(scanning ? stopLabel : scanLabel),
              ),
            ],
          ),
          if (footnote != null) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 58, right: 6),
              child: Text(
                footnote!,
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ),
          ],
          if (permNotice != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    permNotice!,
                    style: const TextStyle(
                      color: Colors.orangeAccent,
                      fontSize: 12,
                    ),
                  ),
                ),
                if (onOpenSettings != null)
                  TextButton(
                    onPressed: onOpenSettings,
                    child: Text(S.current.t('去系统设置', 'System settings')),
                  ),
              ],
            ),
          ],
          if (heroRipple && scanning) ...[
            const SizedBox(height: 18),
            Center(child: DeviceScanRipple(icon: icon, size: 132)),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }
}

/// 搜到的设备行（极简）：左侧红图标 + 名称 + 一行副信息 + 右侧动作按钮。
class DeviceScanRow extends StatelessWidget {
  const DeviceScanRow({
    super.key,
    required this.title,
    required this.badgeLabel,
    required this.detail,
    required this.meta,
    required this.actionLabel,
    required this.onTap,
    this.badgeIsWarning = false,
    this.isConnecting = false,
    this.isConnected = false,
    this.connectingLabel = '连接中…',
    this.actionIsOutline = false,
    this.icon = Icons.bluetooth,
  });

  final String title;
  final String badgeLabel;

  /// 徽标是否用琥珀警告底（向导连接类）；保留以兼容调用方。
  final bool badgeIsWarning;
  final String detail;
  final String meta;
  final String actionLabel;
  final VoidCallback onTap;
  final bool isConnecting;
  final bool isConnected;

  /// 连接中文案：相机页用“连接中…”，GPS 页沿用旧文案“连接中”。
  final String connectingLabel;

  /// 动作按钮是否描边样式（配对类用描边，连接类用实心）。
  final bool actionIsOutline;

  /// 设备类型图标（默认蓝牙）。
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final subtitle = meta.isNotEmpty ? meta : detail;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF0B0E13),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isConnected ? Colors.greenAccent : Colors.white12,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: primary, size: 28),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      badgeLabel.isEmpty ? subtitle : '$badgeLabel · $subtitle',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _action(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _action(BuildContext context) {
    final s = S.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    if (isConnecting) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 6),
          Text(
            connectingLabel,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
      );
    }
    if (isConnected) {
      return Text(
        s.t('已连接', 'Connected'),
        style: const TextStyle(color: Colors.greenAccent, fontSize: 12),
      );
    }
    final style = TextButton.styleFrom(
      minimumSize: const Size(0, 32),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      foregroundColor: actionIsOutline ? primary : Colors.white,
      backgroundColor: actionIsOutline ? null : primary,
      side: actionIsOutline ? BorderSide(color: primary) : null,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
    );
    return TextButton(
      onPressed: onTap,
      style: style,
      child: Text(actionLabel, style: const TextStyle(fontSize: 12)),
    );
  }
}

/// 底部提示：找不到设备时的说明（参考图样式），两页共用。
class DeviceScanHint extends StatelessWidget {
  const DeviceScanHint({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white38, fontSize: 11),
      ),
    );
  }
}

/// 匹配设备面板专用的「中部聚焦扫描台」。
///
/// 布局用户定稿：动画常驻在页面中部居中，状态文字与操作按钮放在动画
/// 正下方（自上而下：大波纹 → 标题 → 状态行 → 扫描/停止按钮）。不扫时
/// 也显示静态大图标，扫描时波纹扩散；相机页与 GPS 页共用同一套样式，
/// 避免两页各改各的。扫描 / 连接逻辑一律由调用方回调，本组件不碰。
class DeviceScanStage extends StatelessWidget {
  const DeviceScanStage({
    super.key,
    required this.title,
    required this.statusLine,
    required this.icon,
    required this.scanning,
    required this.scanLabel,
    required this.stopLabel,
    required this.onScanToggle,
    this.footnote,
    this.permNotice,
    this.onOpenSettings,
  });

  final String title;
  final String statusLine;
  final IconData icon;
  final bool scanning;
  final String scanLabel;
  final String stopLabel;
  final VoidCallback onScanToggle;
  final String? footnote;
  final String? permNotice;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // 页面中部的大动画：扫描时波纹扩散，未扫描时静态图标 + 弱光环。
          DeviceScanRipple(icon: icon, size: 148, scanning: scanning),
          const SizedBox(height: 22),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 20),
            child: Text(
              statusLine,
              textAlign: TextAlign.center,
              maxLines: 2,
              style: const TextStyle(color: Colors.white60, fontSize: 13),
            ),
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: 200,
            height: 44,
            child: FilledButton(
              onPressed: onScanToggle,
              style: FilledButton.styleFrom(
                backgroundColor: scanning
                    ? Colors.white.withValues(alpha: 0.10)
                    : primary,
                foregroundColor: scanning ? Colors.white70 : Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                  side: scanning
                      ? BorderSide(color: Colors.white24)
                      : BorderSide.none,
                ),
              ),
              child: Text(scanning ? stopLabel : scanLabel),
            ),
          ),
          if (footnote != null) ...[
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(
                footnote!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ),
          ],
          if (permNotice != null) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                children: [
                  Text(
                    permNotice!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.orangeAccent,
                      fontSize: 12,
                    ),
                  ),
                  if (onOpenSettings != null)
                    TextButton(
                      onPressed: onOpenSettings,
                      child: Text(
                        S.current.t('去系统设置', 'System settings'),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
