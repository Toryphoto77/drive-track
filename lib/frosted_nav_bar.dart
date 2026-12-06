/// 深色炭灰玻璃底部导航栏。
///
/// - 外层悬浮条：高度 68、全圆角；宽度跟随屏幕（左右各 16 留白，
///   最小 288、最大 560），与首页内容卡两侧对齐；五项等分。
/// - 玻璃质感：轻高斯模糊 + 低透明度 surface 染色 + 左上液面反光 +
///   上亮下暗 1px 渐变描边 + 悬浮投影。选中态是白色液态玻璃胶囊，
///   内部再做一层强模糊 + 半透明白玻璃 + 镜面高光 + 亮白渐变描边。
/// - 交互对象只有「选中块」（TEST72）：
///   ① 点击某槽 → 选中块平滑滑过去，不瞬移、不跳；
///   ② 长按选中块 → 它本身放大；左右拖动时只有选中块跟手挪动，
///      外层导航栏静止不动（不抬起、不变形、图标不磁吸）；
///   ③ 松手 → 选中块吸附到最近槽并切页；
///   ④ 选中态按钮常态就比空槽大一圈，切页时有放大脉冲反馈。
/// - 尊重系统「减少动态效果」：关掉放大脉冲与长按放大，保留平滑
///   滑动与拖动跟手（那是功能，不是装饰）。
/// - 位置由调用方 Positioned 直接定，本组件内不用 SafeArea；
///   记录中由调用方隐藏。
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app_haptics.dart';
import 'app_locale.dart';
import 'home_layout.dart';

/// 选中态胶囊圆角：与外层药丸同为“半高全圆”，曲率完全一致。
/// 选中块高 = 药丸高 68 - 上下 padding 8×2 = 52，半高即 26。
const double kNavSelectedRadius = (kPillNavHeight - 16) / 2;

/// 选中圆左边缘，使圆心落在第 [index] 个等分槽的中心。
double navSelectionLeft({
  required double barWidth,
  required int index,
  required int count,
  double indicatorSize = 48,
}) {
  if (count <= 0 || barWidth <= 0) return 0;
  final slot = barWidth / count;
  final i = index.clamp(0, count - 1);
  return i * slot + (slot - indicatorSize) / 2;
}

class FrostedGlassNavBar extends StatefulWidget {
  const FrostedGlassNavBar({
    super.key,
    required this.selectedIndex,
    required this.onTap,
    this.dragProgress,
    this.onDragProgress,
    this.onDragEnd,
  });

  final int selectedIndex;
  final ValueChanged<int> onTap;

  /// 选中块拖动的连续页码与松手吸附回调。
  /// 调用方可借此让外层 PageView 与选中块同步；不传则只移动选中块。
  final ValueChanged<double>? onDragProgress;
  final ValueChanged<int>? onDragEnd;

  /// 左右拖拽切页时的连续页码（0.0～4.0）。非 null 时选中块直接跟随。
  final ValueListenable<double?>? dragProgress;

  static const _tabs = [
    (Icons.home, '首页'),
    (Icons.sensors, '设备'),
    (Icons.list_alt, '记录'),
    (Icons.video_collection_outlined, '动态'),
    (Icons.person, '我的'),
  ];

  @override
  State<FrostedGlassNavBar> createState() => _FrostedGlassNavBarState();
}

class _FrostedGlassNavBarState extends State<FrostedGlassNavBar>
    with TickerProviderStateMixin {
  /// 选中块滑行：点击与松手吸附都走它，平滑不瞬移。
  late final AnimationController _slide = AnimationController(
    duration: const Duration(milliseconds: 320),
    vsync: this,
  );
  double _slideFrom = 0;
  double _slideTo = 0;

  /// 长按放大：选中块常态 1.04，按住放大到 1.16。
  late final AnimationController _press = AnimationController(
    duration: const Duration(milliseconds: 180),
    vsync: this,
  );
  late final Animation<double> _pressScale = Tween<double>(
    begin: 1.04,
    end: 1.16,
  ).animate(CurvedAnimation(parent: _press, curve: Curves.easeOutCubic));

  /// 切页时的放大脉冲（0 → 1 → 0），叠加 0.08。
  late final AnimationController _pop = AnimationController(
    duration: const Duration(milliseconds: 260),
    vsync: this,
  );

  /// 拖动中的连续页码；非 null 时选中块跟手，外层栏不动。
  double? _directDragPos;
  double _directDragOrigin = 0;
  double _directDragStartDx = 0;

  /// 系统「减少动态效果」：关掉放大与脉冲，保留平滑滑动与跟手。
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _slideFrom = widget.selectedIndex.toDouble();
    _slideTo = _slideFrom;
    _slide.value = 1;
  }

  @override
  void didUpdateWidget(FrostedGlassNavBar old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex) {
      final next = widget.selectedIndex.clamp(
        0,
        FrostedGlassNavBar._tabs.length - 1,
      ).toDouble();
      // 从当前视觉位置平滑滑到新槽，避免瞬移那种“跳一下”。
      final t = Curves.easeOutCubic.transform(
        _slide.value.clamp(0.0, 1.0),
      );
      _slideFrom = _slideFrom + (_slideTo - _slideFrom) * t;
      _slideTo = next;
      _slide.forward(from: 0);
      if (!_reduceMotion) _pop.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _slide.dispose();
    _press.dispose();
    _pop.dispose();
    super.dispose();
  }

  /// 当前连续页码：选中块拖动 > 外部 PageView 驱动 > 内部平滑滑行。
  double _visualPos() {
    final direct = _directDragPos;
    if (direct != null) return direct;
    final drag = widget.dragProgress?.value;
    if (drag != null) return drag;
    final t = Curves.easeOutCubic.transform(_slide.value.clamp(0.0, 1.0));
    return _slideFrom + (_slideTo - _slideFrom) * t;
  }

  void _beginDirectDrag(double dx, bool haptic) {
    final n = FrostedGlassNavBar._tabs.length;
    final origin = widget.selectedIndex.clamp(0, n - 1).toDouble();
    _directDragOrigin = origin;
    _directDragStartDx = dx;
    setState(() => _directDragPos = origin);
    if (haptic) AppHaptics.tap();
    if (!_reduceMotion) _press.forward();
    widget.onDragProgress?.call(origin);
  }

  void _updateDirectDrag(double dx, double slotWidth) {
    final current = _directDragPos;
    if (current == null || slotWidth <= 0) return;
    final n = FrostedGlassNavBar._tabs.length;
    final next = (_directDragOrigin + (dx - _directDragStartDx) / slotWidth)
        .clamp(0.0, n - 1.0)
        .toDouble();
    if ((next - current).abs() < 0.0001) return;
    setState(() => _directDragPos = next);
    widget.onDragProgress?.call(next);
  }

  void _endDirectDrag() {
    final current = _directDragPos;
    if (current == null) return;
    final n = FrostedGlassNavBar._tabs.length;
    final target = current.round().clamp(0, n - 1);
    // 从松手位置开始吸附；父级若 rebuild，didUpdateWidget 会接着滑行。
    _slideFrom = current;
    _slideTo = current;
    setState(() => _directDragPos = null);
    if (!_reduceMotion) _press.reverse();
    if (target != widget.selectedIndex) AppHaptics.tap();
    final onDragEnd = widget.onDragEnd;
    if (onDragEnd != null) {
      onDragEnd(target);
    } else {
      widget.onTap(target);
    }
    // 父级没 rebuild 时也要把选中块吸附回目标槽。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.selectedIndex != target) return;
      _slideFrom = current;
      _slideTo = target.toDouble();
      _slide.forward(from: 0);
      if (!_reduceMotion) _pop.forward(from: 0);
    });
  }

  ui.ImageFilter _backdropFilter() => ui.ImageFilter.blur(sigmaX: 3, sigmaY: 3);

  @override
  Widget build(BuildContext context) {
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    final s = S.of(context);
    final labels = [
      s.t('首页', 'Home'),
      s.t('设备', 'Devices'),
      s.t('记录', 'Trips'),
      s.t('动态', 'Feed'),
      s.t('我的', 'Me'),
    ];
    final n = FrostedGlassNavBar._tabs.length;
    final index = widget.selectedIndex.clamp(0, n - 1);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final barWidth = (screenWidth - 32).clamp(kPillNavWidth, 560.0);

    return Center(
      child: SizedBox(
        width: barWidth,
        height: kPillNavHeight,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(kPillNavHeight / 2),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.38),
                blurRadius: 26,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(kPillNavHeight / 2),
            child: Stack(
              children: [
                // 1) 底色：轻高斯模糊 + 低透明度 surface 染色。
                BackdropFilter(
                  filter: _backdropFilter(),
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          Theme.of(context).colorScheme.surface
                              .withValues(alpha: 0.20),
                          Theme.of(context).colorScheme.surface
                              .withValues(alpha: 0.14),
                        ],
                      ),
                    ),
                  ),
                ),
                // 2) 液面反光。
                const Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          stops: [0.0, 0.38, 0.72, 1.0],
                          colors: [
                            Color(0x2EFFFFFF),
                            Color(0x0AFFFFFF),
                            Color(0x00FFFFFF),
                            Color(0x14FFFFFF),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                // 3) 渐变描边。
                const Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(painter: _GlassRimPainter()),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: SizedBox.expand(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final slotWidth = constraints.maxWidth / n;
                        final pillWidth = (slotWidth - 12).clamp(40.0, 132.0);
                        return GestureDetector(
                          key: const Key('nav-drag-gesture'),
                          behavior: HitTestBehavior.opaque,
                          onHorizontalDragStart: (d) =>
                              _beginDirectDrag(d.localPosition.dx, false),
                          onHorizontalDragUpdate: (d) =>
                              _updateDirectDrag(d.localPosition.dx, slotWidth),
                          onHorizontalDragEnd: (_) => _endDirectDrag(),
                          onHorizontalDragCancel: _endDirectDrag,
                          onLongPressStart: (d) =>
                              _beginDirectDrag(d.localPosition.dx, true),
                          onLongPressMoveUpdate: (d) =>
                              _updateDirectDrag(d.localPosition.dx, slotWidth),
                          onLongPressEnd: (_) => _endDirectDrag(),
                          onLongPressCancel: _endDirectDrag,
                          child: Stack(
                            children: [
                              AnimatedBuilder(
                                animation: Listenable.merge([
                                  _slide,
                                  _press,
                                  _pop,
                                  if (widget.dragProgress != null)
                                    widget.dragProgress!,
                                ]),
                                builder: (context, _) {
                                  final clamped = _visualPos().clamp(
                                    0.0,
                                    n - 1.0,
                                  ).toDouble();
                                  final pop =
                                      (4 * _pop.value * (1 - _pop.value))
                                          .clamp(0.0, 1.0)
                                          .toDouble();
                                  final scale = _reduceMotion
                                      ? 1.0
                                      : _pressScale.value + 0.08 * pop;
                                  return Positioned(
                                    key: const Key('nav-selection-indicator'),
                                    left: clamped * slotWidth +
                                        (slotWidth - pillWidth) / 2,
                                    top: 0,
                                    bottom: 0,
                                    width: pillWidth,
                                    child: IgnorePointer(
                                      child: Transform.scale(
                                        scale: scale,
                                        alignment: Alignment.center,
                                        child: Container(
                                          clipBehavior: Clip.antiAlias,
                                          decoration: ShapeDecoration(
                                            shape: const StadiumBorder(),
                                            shadows: [
                                              BoxShadow(
                                                color: Colors.white
                                                    .withValues(alpha: 0.16),
                                                blurRadius: 14,
                                                spreadRadius: -2,
                                              ),
                                              BoxShadow(
                                                color: Colors.black
                                                    .withValues(alpha: 0.32),
                                                blurRadius: 12,
                                                offset: const Offset(0, 4),
                                              ),
                                            ],
                                          ),
                                          child: Stack(
                                            children: [
                                              Positioned.fill(
                                                child: BackdropFilter(
                                                  filter: ui.ImageFilter.blur(
                                                    sigmaX: 12,
                                                    sigmaY: 12,
                                                  ),
                                                  child: Container(
                                                    decoration: BoxDecoration(
                                                      gradient: LinearGradient(
                                                        begin: Alignment.topCenter,
                                                        end: Alignment.bottomCenter,
                                                        colors: [
                                                          Colors.white.withValues(
                                                            alpha: 0.34,
                                                          ),
                                                          Colors.white.withValues(
                                                            alpha: 0.20,
                                                          ),
                                                          Colors.white.withValues(
                                                            alpha: 0.10,
                                                          ),
                                                          Colors.white.withValues(
                                                            alpha: 0.16,
                                                          ),
                                                        ],
                                                        stops: const [
                                                          0.0,
                                                          0.28,
                                                          0.72,
                                                          1.0,
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              const Positioned.fill(
                                                child: IgnorePointer(
                                                  child: DecoratedBox(
                                                    decoration: BoxDecoration(
                                                      gradient: LinearGradient(
                                                        begin: Alignment.topCenter,
                                                        end: Alignment.bottomCenter,
                                                        stops: [
                                                          0.0,
                                                          0.22,
                                                          0.55,
                                                          1.0,
                                                        ],
                                                        colors: [
                                                          Color(0x66FFFFFF),
                                                          Color(0x1AFFFFFF),
                                                          Color(0x00FFFFFF),
                                                          Color(0x14FFFFFF),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              Positioned.fill(
                                                child: IgnorePointer(
                                                  child: CustomPaint(
                                                    painter: _GlassRimPainter(
                                                      radius: kNavSelectedRadius,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                              // 图标行固定：长按时不磁吸、不放大，导航栏容器静止。
                              Row(
                                children: [
                                  for (var i = 0; i < n; i++)
                                    Expanded(
                                      child: Semantics(
                                        label: labels[i],
                                        button: true,
                                        child: Material(
                                          color: Colors.transparent,
                                          child: InkWell(
                                            onTap: () {
                                              AppHaptics.tap();
                                              widget.onTap(i);
                                            },
                                            splashColor: Colors.transparent,
                                            highlightColor: Colors.transparent,
                                            hoverColor: Colors.transparent,
                                            focusColor: Colors.transparent,
                                            child: Center(
                                              child: Column(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    FrostedGlassNavBar._tabs[i].$1,
                                                    size: 21,
                                                    color: index == i
                                                        ? Colors.white
                                                        : Colors.white.withValues(
                                                            alpha: 0.72,
                                                          ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    labels[i],
                                                    style: TextStyle(
                                                      fontSize: 10,
                                                      height: 1.15,
                                                      fontWeight: index == i
                                                          ? FontWeight.w700
                                                          : FontWeight.w500,
                                                      color: index == i
                                                          ? Colors.white
                                                          : Colors.white.withValues(
                                                              alpha: 0.72,
                                                            ),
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
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 玻璃边缘描边：上沿亮白、右侧过渡、下沿偏暗的渐变圆角框。
class _GlassRimPainter extends CustomPainter {
  final double radius;

  const _GlassRimPainter({this.radius = kPillNavHeight / 2});

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(0.5),
      Radius.circular(radius),
    );
    final shader = ui.Gradient.linear(
      Offset.zero,
      Offset(size.width, size.height),
      const [Color(0x73FFFFFF), Color(0x1AFFFFFF), Color(0x4DFFFFFF)],
      const [0.0, 0.55, 1.0],
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..shader = shader,
    );
  }

  @override
  bool shouldRepaint(covariant _GlassRimPainter oldDelegate) =>
      oldDelegate.radius != radius;
}
