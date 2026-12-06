/// 驰迹全新天气条。
///
/// 旧条重叠根因（见回执结论，这里只写本文件的对策）：
/// 旧条用 Stack + 两份 Positioned 文本做无缝循环，循环周期取的是视口宽度，
/// 而不是实测文本宽度，且每份文本内部又重复了两遍原文。两份起点间距 ≠ 文本
/// 实测宽度时，两份文字必然在同一 y 轴上错位重叠，出现鬼影。
///
/// 本文件对策：
/// 1. 只用 TextPainter 实测每段文本宽度，算出整条内容的实测总宽 [contentWidth]；
/// 2. 循环周期 = contentWidth + 固定份间间距，两份起点间距严格等于该周期；
/// 3. 内容短于视口时不滚动、不复制，只居中显示一份；
/// 4. 位置用 Ticker 累计“已走距离”驱动，而不是 AnimationController 的
///    0→1 比例：文本变化导致周期变化时只做取模，不会重置进度、不会重新
///    计时，因此不会出现速度突变或“一抽一抽”的跳动；
/// 5. 每帧只做 paint 级 Transform.translate，不重建文本、不重新排版；
/// 6. 图标是每段 Row 的一部分，随文字一起滚动；点按只调 widget.onTap。
library;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// 天气条的一段：图标 + 一段文字。图标与文字同为白色，随文字一起滚动。
class WeatherStripSegment {
  final IconData icon;
  final String text;

  const WeatherStripSegment(this.icon, this.text);
}

/// 固定高度 30px 的单行细长天气条，超出宽度时循环滚动。
class WeatherStrip extends StatefulWidget {
  final List<WeatherStripSegment> segments;

  /// 点按回调（由总协调传入，如跳转独立天气页）。点按不暂停、不重置滚动。
  final VoidCallback? onTap;

  /// 每秒滚动像素数，固定速度而非固定时长，文本长短不影响速度感。
  final double speedPxPerSecond;

  const WeatherStrip({
    super.key,
    required this.segments,
    this.onTap,
    this.speedPxPerSecond = 45,
  });

  /// 便捷构造：只有一段文字时用（图标默认云）。
  factory WeatherStrip.simple({
    required String text,
    IconData icon = Icons.cloud,
  }) {
    return WeatherStrip(segments: [WeatherStripSegment(icon, text)]);
  }

  @override
  State<WeatherStrip> createState() => _WeatherStripState();
}

class _WeatherStripState extends State<WeatherStrip>
    with SingleTickerProviderStateMixin {
  static const double _height = 30;
  static const double _iconSize = 14;
  static const double _iconTextGap = 6;
  static const double _copyGap = 48;
  static const String _separator = '   •   ';

  TextStyle _textStyle = const TextStyle(fontSize: 13, color: Colors.white);

  late final Ticker _ticker = createTicker(_onTick);
  final ValueNotifier<double> _offset = ValueNotifier<double>(0);

  /// 上一帧的 Ticker 时间，用于按真实帧间隔累加位移。
  Duration? _lastElapsed;
  double _contentWidth = 0;
  String _segmentsKey = '';

  /// 当前是否需要滚动（build 时由视口宽度决定）。不需要滚动时
  /// 每帧不再推进位移，省掉空闲首页上的无效通知与重绘。
  bool _scrolling = false;

  @override
  void initState() {
    super.initState();
    _remeasure();
    _ticker.start();
  }

  @override
  void didUpdateWidget(covariant WeatherStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _remeasure();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final style = DefaultTextStyle.of(context).style
        .copyWith(fontSize: 13, color: Colors.white);
    if (style != _textStyle) {
      _textStyle = style;
      _segmentsKey = '';
    }
    _remeasure();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _offset.dispose();
    super.dispose();
  }

  /// 每帧按“速度 × 帧间隔”累加位移，再对周期取模。
  /// 周期变化（天气文案更新）时只影响取模结果，不会重置已走距离。
  void _onTick(Duration elapsed) {
    final last = _lastElapsed;
    _lastElapsed = elapsed;
    if (last == null) return;
    final dtMs = (elapsed - last).inMicroseconds / 1000.0;
    if (dtMs <= 0 || dtMs > 250) return; // 掉帧/后台返回不补跳
    if (!_scrolling) return;
    final period = _contentWidth + _copyGap;
    if (period <= 0) return;
    _offset.value =
        (_offset.value + widget.speedPxPerSecond * dtMs / 1000.0) % period;
  }

  String _keyOf(List<WeatherStripSegment> segments) =>
      segments.map((s) => '${s.icon.codePoint}:${s.text}').join('|');

  double _measureText(String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: _textStyle),
      textDirection: TextDirection.ltr,
    )..layout();
    return painter.width;
  }

  /// 用 TextPainter 实测整条内容宽度；文本未变时不重复测量。
  void _remeasure() {
    final key = _keyOf(widget.segments);
    if (key == _segmentsKey && _contentWidth > 0) return;
    _segmentsKey = key;
    var width = 0.0;
    final separatorWidth = _measureText(_separator);
    for (var i = 0; i < widget.segments.length; i++) {
      if (i > 0) width += separatorWidth;
      width += _iconSize + _iconTextGap;
      width += _measureText(widget.segments[i].text);
    }
    _contentWidth = width;
  }

  Widget _contentRow() {
    final children = <Widget>[];
    for (var i = 0; i < widget.segments.length; i++) {
      if (i > 0) {
        children.add(
          Text(_separator, style: _textStyle, maxLines: 1, softWrap: false),
        );
      }
      final segment = widget.segments[i];
      children.add(Icon(segment.icon, size: _iconSize, color: Colors.white));
      children.add(const SizedBox(width: _iconTextGap));
      children.add(
        Text(segment.text, style: _textStyle, maxLines: 1, softWrap: false),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: children,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 内容为空时不滚动、不复制，只显示一份占位文字。
    final effectiveRow = widget.segments.isEmpty
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, size: _iconSize, color: Colors.white),
              const SizedBox(width: _iconTextGap),
              Text('暂无天气', style: _textStyle, maxLines: 1, softWrap: false),
            ],
          )
        : _contentRow();

    return SizedBox(
      height: _height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Material(
          color: Colors.black.withValues(alpha: 0.55),
          shape: RoundedRectangleBorder(
            side: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
            borderRadius: BorderRadius.circular(8),
          ),
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(8),
            child: ClipRect(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final viewport = constraints.maxWidth;
                  final scrolling =
                      widget.segments.isNotEmpty && _contentWidth > viewport;
                  _scrolling = scrolling;
                  if (!scrolling) {
                    return Center(child: effectiveRow);
                  }
                  return ValueListenableBuilder<double>(
                    valueListenable: _offset,
                    child: OverflowBox(
                      alignment: Alignment.centerLeft,
                      minWidth: 0,
                      maxWidth: double.infinity,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          effectiveRow,
                          const SizedBox(width: _copyGap),
                          effectiveRow,
                        ],
                      ),
                    ),
                    builder: (context, offset, child) => Transform.translate(
                      offset: Offset(-offset, 0),
                      child: child,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
