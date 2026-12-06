import 'package:flutter/material.dart';

/// 需要水波纹之外的“果冻回弹”时，把可点元素包一层 [SpringPress]。
/// 用于其它页面里走 Material 原生按钮、但也想跟底栏/动态页一样有回弹
/// 的按钮；纯静态展示或非按钮元素不要包。
class SpringPress extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final BorderRadius? borderRadius;

  const SpringPress({
    super.key,
    required this.child,
    this.onTap,
    this.borderRadius,
  });

  @override
  State<SpringPress> createState() => _SpringPressState();
}

class _SpringPressState extends State<SpringPress>
    with SingleTickerProviderStateMixin {
  late final AnimationController _press = AnimationController(
    duration: const Duration(milliseconds: 300),
    reverseDuration: const Duration(milliseconds: 180),
    vsync: this,
  );

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  void _handleTap() {
    _press.forward(from: 0).then((_) => _press.reverse());
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    // 系统「减少动态效果」开启时只保留功能，不做果冻回弹。
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return GestureDetector(
      onTap: widget.onTap == null ? null : _handleTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedBuilder(
        animation: _press,
        builder: (context, child) {
          if (reduceMotion) return child!;
          final t = Curves.easeOutBack.transform(_press.value);
          final scale = 1.0 - 0.04 * t;
          return Transform.scale(scale: scale, alignment: Alignment.center, child: child);
        },
        child: widget.child,
      ),
    );
  }
}


/// 按钮动画统一封装：全 App 按压反馈 = 水波纹（InkWell）+ 轻微果冻回弹。
///
/// 与底栏液态玻璃选中态同步：按下时整体缩到 0.96、松手用 easeOutBack
/// 弹回 1.0，给一次明确的“液态回弹”手感；保留水波纹以兼容 Material 按钮
/// 的既有反馈，两者叠加不冲突。RippleTap 把原来裸 GestureDetector 的可点
/// 元素（开始大钮、模式图标、天气条、G 圆、长按结束）全部走同一套动效，
/// 其它页面用本封装的按钮也自动获得同样的回弹，保持一致。
/// 另带 350ms 同实例防抖：快速连点只触发一次，防动画叠加与页面叠跳。
/// 注意：模式图标的选中放大（AnimatedScale 1.25）是选中态，不是按压反馈，
/// 与本封装的回弹不冲突。
class RippleTap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool circular;
  final BorderRadius? borderRadius;
  const RippleTap({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.circular = false,
    this.borderRadius,
  });

  @override
  State<RippleTap> createState() => _RippleTapState();
}

class _RippleTapState extends State<RippleTap>
    with SingleTickerProviderStateMixin {
  DateTime? _lastTap;
  late final AnimationController _press = AnimationController(
    duration: const Duration(milliseconds: 300),
    reverseDuration: const Duration(milliseconds: 180),
    vsync: this,
  );

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  void _bounce() {
    _press.forward(from: 0).then((_) => _press.reverse());
  }

  bool get _debounced {
    final now = DateTime.now();
    if (_lastTap != null && now.difference(_lastTap!).inMilliseconds < 350) {
      return true;
    }
    _lastTap = now;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    // 系统「减少动态效果」开启时只保留水波纹与功能，不做回弹缩放。
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: _press,
      builder: (context, child) {
        if (reduceMotion) return child!;
        final t = Curves.easeOutBack.transform(_press.value);
        final scale = 1.0 - 0.04 * t;
        return Transform.scale(
          scale: scale,
          alignment: Alignment.center,
          child: child,
        );
      },
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          customBorder: widget.circular ? const CircleBorder() : null,
          borderRadius: widget.circular
              ? null
              : (widget.borderRadius ?? BorderRadius.circular(12)),
          splashColor: accent.withValues(alpha: 0.25),
          highlightColor: accent.withValues(alpha: 0.08),
          onTap: widget.onTap == null
              ? null
              : () {
                  if (_debounced) return;
                  _bounce();
                  widget.onTap!();
                },
          onLongPress: widget.onLongPress == null
              ? null
              : () {
                  if (_debounced) return;
                  _bounce();
                  widget.onLongPress!();
                },
          child: widget.child,
        ),
      ),
    );
  }
}
