import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 破纪录 / 新最快圈庆祝 Confetti 覆盖层。
///
/// 设计要点（自包含、无外部 package、轻量）：
/// - 自绘 StatelessWidget，每次 [trigger] 变化即重建全部粒子
///   （通过 [ValueKey] 强制重建），无额外 controller。
/// - 30~50 颗粒子，形状为方 / 圆 / 三角，配色红 / 黄 / 绿 / 白 / 黑
///   （Racing 主题：法拉利红、奔驰银绿、迈凯伦黑、迈凯伦金、纯白）。
/// - 动画时长 2.4 秒：下落 + 旋转 + 淡出由 [CustomPainter] 按
///   经过时间 t（0~1）插值；点击任意位置 [onDismiss]。
/// - fullscreen Stack 覆盖层，内部 GestureDetector 吃点击事件。
class ConfettiCelebration extends StatelessWidget {
  const ConfettiCelebration({
    super.key,
    required this.trigger,
    this.label = '',
    this.onDismiss,
    this.particleCount = 40,
    this.duration = const Duration(milliseconds: 2400),
  });

  /// 每次不同就重新播放（典型：lap number / segment index / record id）。
  final Object trigger;

  /// 动画下方显示的文案（空字符串正常渲染，只隐藏文字区）。
  final String label;

  /// 点击任意位置或动画自然结束时调用。
  final VoidCallback? onDismiss;

  /// 粒子数量，默认 40（范围 20~80，超界自动 clamp）。
  final int particleCount;

  /// 动画总时长，默认 2.4 秒。
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final count = particleCount.clamp(20, 80);
    // 用 ValueKey(trigger) 强制每次 trigger 变化时重绑，粒子全部重掷。
    return Material(
      color: Colors.transparent,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onDismiss,
        child: LayoutBuilder(
          builder: (ctx, constraints) {
            final w = constraints.maxWidth;
            final h = constraints.maxHeight;
            if (!w.isFinite || !h.isFinite || w <= 0 || h <= 0) {
              return const SizedBox.shrink();
            }
            return _ConfettiAnimated(
              key: ValueKey<Object>(trigger),
              width: w,
              height: h,
              count: count,
              duration: duration,
              label: label,
              onDismiss: onDismiss,
            );
          },
        ),
      ),
    );
  }
}

class _ConfettiAnimated extends StatefulWidget {
  const _ConfettiAnimated({
    super.key,
    required this.width,
    required this.height,
    required this.count,
    required this.duration,
    required this.label,
    required this.onDismiss,
  });

  final double width;
  final double height;
  final int count;
  final Duration duration;
  final String label;
  final VoidCallback? onDismiss;

  @override
  State<_ConfettiAnimated> createState() => _ConfettiAnimatedState();
}

class _ConfettiAnimatedState extends State<_ConfettiAnimated>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final List<_ConfettiParticle> _particles;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration);
    _particles = _generateParticles(widget.width, widget.height, widget.count);
    _ctrl.forward().whenComplete(() {
      if (widget.onDismiss != null && mounted) widget.onDismiss!();
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (ctx, _) {
        final t = _ctrl.value.clamp(0.0, 1.0);
        // 整体透明度：前 15% 淡入，后 20% 淡出。
        final double globalOpacity;
        if (t < 0.15) {
          globalOpacity = t / 0.15;
        } else if (t > 0.80) {
          globalOpacity = (1.0 - t) / 0.20;
        } else {
          globalOpacity = 1.0;
        }
        return Opacity(
          opacity: globalOpacity.clamp(0.0, 1.0),
          child: Stack(
            children: [
              CustomPaint(
                size: Size(widget.width, widget.height),
                painter: _ConfettiPainter(
                  particles: _particles,
                  t: t,
                  width: widget.width,
                  height: widget.height,
                ),
              ),
              if (widget.label.isNotEmpty)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: widget.height * 0.20,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        widget.label,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          shadows: [
                            Shadow(
                              color: Color(0x99000000),
                              blurRadius: 4,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

// ---------- 粒子与 Painter ----------

enum _Shape { square, circle, triangle }

class _ConfettiParticle {
  _ConfettiParticle({
    required this.x0,
    required this.y0,
    required this.vx,
    required this.vy,
    required this.size,
    required this.color,
    required this.shape,
    required this.rotationSpeed,
    required this.rot0,
  });

  final double x0;
  final double y0;
  final double vx;
  final double vy;
  final double size;
  final Color color;
  final _Shape shape;
  final double rotationSpeed;
  final double rot0;
}

List<_ConfettiParticle> _generateParticles(
  double width,
  double height,
  int count,
) {
  final rng = math.Random();
  const colors = <Color>[
    Color(0xFFE10600), // 法拉利红
    Color(0xFFFFD500), // 迈凯伦金
    Color(0xFF00C568), // 迈凯伦绿
    Color(0xFFFFFFFF), // 纯白
    Color(0xFF111111), // 纯黑
  ];
  final shapes = _Shape.values;
  final result = <_ConfettiParticle>[];
  for (var i = 0; i < count; i++) {
    result.add(_ConfettiParticle(
      x0: rng.nextDouble() * width,
      y0: -rng.nextDouble() * height * 0.3 - 20,
      vx: (rng.nextDouble() - 0.5) * 120,
      vy: 120 + rng.nextDouble() * 200,
      size: 6 + rng.nextDouble() * 8,
      color: colors[rng.nextInt(colors.length)],
      shape: shapes[rng.nextInt(shapes.length)],
      rotationSpeed: (rng.nextDouble() - 0.5) * 6,
      rot0: rng.nextDouble() * 2 * math.pi,
    ));
  }
  return result;
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter({
    required this.particles,
    required this.t,
    required this.width,
    required this.height,
  });

  final List<_ConfettiParticle> particles;
  final double t;
  final double width;
  final double height;

  @override
  void paint(Canvas canvas, Size size) {
    for (final p in particles) {
      // 重力下坠 + 水平漂移；结束时飞出屏幕外自然消失。
      final x = p.x0 + p.vx * t * 2.4;
      final y = p.y0 + p.vy * t * 2.4 + 0.5 * 400 * t * t;
      final rot = p.rot0 + p.rotationSpeed * t * 2.4;
      final paint = Paint()
        ..color = p.color
        ..isAntiAlias = true;
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(rot);
      final s = p.size;
      switch (p.shape) {
        case _Shape.square:
          canvas.drawRect(
            Rect.fromCenter(center: Offset.zero, width: s, height: s),
            paint,
          );
        case _Shape.circle:
          canvas.drawCircle(Offset.zero, s / 2, paint);
        case _Shape.triangle:
          final path = Path()
            ..moveTo(0, -s / 2)
            ..lineTo(s / 2, s / 2)
            ..lineTo(-s / 2, s / 2)
            ..close();
          canvas.drawPath(path, paint);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _ConfettiPainter oldDelegate) =>
      oldDelegate.t != t;
}
