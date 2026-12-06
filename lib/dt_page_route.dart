import 'package:flutter/material.dart';

/// 子页统一转场：淡入 + 轻微上滑。
/// 320 → 240ms：转场本身不该成为“点开要等半天”的一部分，
/// 页面数据仍按各自异步加载，缩短的只是过渡时间。
const Duration kDtPageTransition = Duration(milliseconds: 240);

Widget dtFadeSlideTransition(
  Animation<double> animation,
  Widget child, {
  bool reduceMotion = false,
}) {
  // 系统「减少动态效果」：子页直接出现，不做淡入 + 上滑。
  if (reduceMotion) return child;
  final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
  return FadeTransition(
    opacity: curved,
    child: SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(0, 0.04),
        end: Offset.zero,
      ).animate(curved),
      child: child,
    ),
  );
}

class DtFadeSlideTransitionsBuilder extends PageTransitionsBuilder {
  const DtFadeSlideTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return dtFadeSlideTransition(
      animation,
      child,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
    );
  }
}

class DtPageRoute<T> extends PageRoute<T> {
  DtPageRoute({required this.builder, super.settings});

  final WidgetBuilder builder;

  @override
  Duration get transitionDuration => kDtPageTransition;

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 200);

  @override
  bool get opaque => true;

  @override
  bool get barrierDismissible => false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return builder(context);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return dtFadeSlideTransition(
      animation,
      child,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
    );
  }
}
