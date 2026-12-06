/// 刹车 / 开油曲线卡片内容（不包大卡，由调用方套现有卡片样式）。
///
/// 上半轴为开油（绿，0~100%），下半轴为刹车（红，0~100%），横轴为沿
/// 行程的累计距离。曲线上叠标记：红色三角 = 刹车点，绿色三角 = 开油点。
/// 数据来自 [PedalTrace]（GPS 纵向加速度估算），界面明确标注“GPS 估算”，
/// 不冒充真实踏板开度。

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_locale.dart';
import 'pedal_trace.dart';

const Color _kBrake = Color(0xFFFF5252);
const Color _kThrottle = Color(0xFF3DDC84);
const Color _kGrid = Color(0x22FFFFFF);

class PedalTraceChart extends StatefulWidget {
  final PedalTrace trace;

  const PedalTraceChart({super.key, required this.trace});

  @override
  State<PedalTraceChart> createState() => _PedalTraceChartState();
}

class _PedalTraceChartState extends State<PedalTraceChart> {
  int? _sel;

  static const double _padL = 42;
  static const double _padR = 8;

  /// 绘图用抽稀点（25Hz 行程也不铺几万个点）；选中读数也与曲线一致。
  List<PedalSample> get _draw => widget.trace.drawSamples.isNotEmpty
      ? widget.trace.drawSamples
      : widget.trace.samples;

  void _selectAt(double dx, double width) {
    final n = _draw.length;
    if (n < 2) return;
    final w = width - _padL - _padR;
    if (w <= 0) return;
    final f = ((dx - _padL) / w).clamp(0.0, 1.0);
    setState(() => _sel = (f * (n - 1)).round());
  }

  @override
  Widget build(BuildContext context) {
    final trace = widget.trace;
    final draw = _draw;
    final s = S.of(context);
    final sel = _sel != null && _sel! < draw.length ? draw[_sel!] : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              s.t('刹车 / 开油', 'Brake / throttle'),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: Colors.amber.withValues(alpha: 0.5)),
              ),
              child: Text(
                s.t('GPS 估算', 'GPS estimate'),
                style: const TextStyle(color: Colors.amber, fontSize: 10),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (!trace.hasData)
          Text(
            s.t('暂无足够 GPS 数据', 'Not enough GPS data'),
            style: const TextStyle(color: Colors.white54, fontSize: 13),
          )
        else ...[
          Text(
            s.t(
              '刹车点 ${trace.brakePoints.length} 个 · 开油点 ${trace.throttlePoints.length} 个 · 全程 ${pedalAxisDistance(trace.totalDistanceM)}',
              '${trace.brakePoints.length} brake points · '
                  '${trace.throttlePoints.length} throttle points · '
                  '${pedalAxisDistance(trace.totalDistanceM)}',
            ),
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, box) {
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => _selectAt(d.localPosition.dx, box.maxWidth),
                onHorizontalDragUpdate: (d) =>
                    _selectAt(d.localPosition.dx, box.maxWidth),
                child: SizedBox(
                  height: 210,
                  child: CustomPaint(
                    painter: _PedalTracePainter(
                      trace: trace,
                      samples: draw,
                      selected: _sel,
                    ),
                    size: Size.infinite,
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _LegendDot(color: _kThrottle, label: s.t('开油', 'Throttle')),
              const SizedBox(width: 14),
              _LegendDot(color: _kBrake, label: s.t('刹车', 'Brake')),
              const Spacer(),
              // TEST79：sel 从无到有、数值位数变化时文字长度变化，固定
              // 最小高度避免 Row 在 1/2 行间跳动导致卡片高度闪烁。
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 32),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      sel != null
                          ? s.t(
                              '${(sel.speedMps * 3.6).toStringAsFixed(0)} km/h · '
                                  '开油 ${pedalPercent(sel.throttle)} · '
                                  '刹车 ${pedalPercent(sel.brake)} · '
                                  '${pedalAxisDistance(sel.distanceM)}',
                              '${(sel.speedMps * 3.6).toStringAsFixed(0)} km/h · '
                                  'throttle ${pedalPercent(sel.throttle)} · '
                                  'brake ${pedalPercent(sel.brake)} · '
                                  '${pedalAxisDistance(sel.distanceM)}',
                            )
                          : s.t('点按 / 拖动查看该点', 'Tap or drag to inspect'),
                      textAlign: TextAlign.right,
                      style: const TextStyle(color: Colors.white70, fontSize: 11, height: 1.3),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            s.t(
              '由 GPS 纵向加速度估算，非真实踏板开度；OBD 硬件接入后可替换为实测值。',
              'Estimated from GPS longitudinal acceleration, not actual pedal '
                  'position. OBD hardware can replace it later.',
            ),
            style: const TextStyle(color: Colors.white38, fontSize: 10),
          ),
        ],
      ],
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 11),
        ),
      ],
    );
  }
}

class _PedalTracePainter extends CustomPainter {
  final PedalTrace trace;

  /// 已抽稀的绘制点（不超过 kPedalChartMaxPoints）。
  final List<PedalSample> samples;
  final int? selected;

  const _PedalTracePainter({
    required this.trace,
    required this.samples,
    this.selected,
  });

  static const double _padL = 42;
  static const double _padR = 8;
  static const double _padT = 8;
  static const double _padB = 20;

  @override
  void paint(Canvas canvas, Size size) {
    final n = samples.length;
    if (n < 2) return;
    final w = size.width - _padL - _padR;
    final h = size.height - _padT - _padB;
    if (w <= 0 || h <= 0) return;

    final midY = _padT + h / 2;
    final total = trace.totalDistanceM;
    double x(int i) {
      if (total <= 0) return _padL + w * i / (n - 1);
      return _padL + w * (samples[i].distanceM / total).clamp(0.0, 1.0);
    }

    double y(double v) => midY - (v.clamp(-1.0, 1.0) * h / 2);

    // 网格与纵轴刻度（-100% ~ +100%）。
    final grid = Paint()
      ..color = _kGrid
      ..strokeWidth = 1;
    const style = TextStyle(color: Colors.white54, fontSize: 10);
    for (final v in const [-1.0, -0.5, 0.0, 0.5, 1.0]) {
      final yy = y(v);
      canvas.drawLine(
        Offset(_padL, yy),
        Offset(_padL + w, yy),
        v == 0
            ? (Paint()
                ..color = Colors.white.withValues(alpha: 0.28)
                ..strokeWidth = 1)
            : grid,
      );
      final label = '${(v * 100).round()}%';
      final tp = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(2, yy - tp.height / 2));
    }

    Path area(double Function(int) value, {required bool above}) {
      final p = Path()..moveTo(x(0), midY);
      for (var i = 0; i < n; i++) {
        p.lineTo(x(i), y(above ? value(i) : -value(i)));
      }
      p.lineTo(x(n - 1), midY);
      p.close();
      return p;
    }

    Path line(double Function(int) value, {required bool above}) {
      final p = Path()..moveTo(x(0), y(above ? value(0) : -value(0)));
      for (var i = 1; i < n; i++) {
        p.lineTo(x(i), y(above ? value(i) : -value(i)));
      }
      return p;
    }

    final throttle = (int i) => samples[i].throttle;
    final brake = (int i) => samples[i].brake;

    canvas.drawPath(
      area(throttle, above: true),
      Paint()..color = _kThrottle.withValues(alpha: 0.16),
    );
    canvas.drawPath(
      area(brake, above: false),
      Paint()..color = _kBrake.withValues(alpha: 0.16),
    );
    void stroke(Path p, Color c) {
      canvas.drawPath(
        p,
        Paint()
          ..color = c
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..strokeJoin = StrokeJoin.round,
      );
    }

    stroke(line(throttle, above: true), _kThrottle);
    stroke(line(brake, above: false), _kBrake);

    // 刹车点（底部红三角）/ 开油点（顶部绿三角）。
    void triangle(double dx, double dy, Color c, {required bool up}) {
      final p = Path()
        ..moveTo(dx - 4, dy + (up ? 8 : -8))
        ..lineTo(dx + 4, dy + (up ? 8 : -8))
        ..lineTo(dx, dy)
        ..close();
      canvas.drawPath(p, Paint()..color = c);
    }

    double xAtDistance(double d) {
      if (total <= 0) return _padL;
      return _padL + w * (d / total).clamp(0.0, 1.0);
    }

    for (final p in trace.brakePoints) {
      triangle(xAtDistance(p.distanceM), _padT + h, _kBrake, up: false);
    }
    for (final p in trace.throttlePoints) {
      triangle(xAtDistance(p.distanceM), _padT, _kThrottle, up: true);
    }

    // 选中竖线与两条曲线上的圆点。
    if (selected != null && selected! >= 0 && selected! < n) {
      final sx = x(selected!);
      canvas.drawLine(
        Offset(sx, _padT),
        Offset(sx, _padT + h),
        Paint()..color = Colors.white.withValues(alpha: 0.35),
      );
      for (final entry in [
        (throttle(selected!), _kThrottle, true),
        (brake(selected!), _kBrake, false),
      ]) {
        final cy = y(entry.$3 ? entry.$1 : -entry.$1);
        canvas.drawCircle(Offset(sx, cy), 4.5, Paint()..color = Colors.white);
        canvas.drawCircle(Offset(sx, cy), 3, Paint()..color = entry.$2);
      }
    }

    // 横轴距离刻度（起点 / 中点 / 终点）。
    final axisStyle = const TextStyle(color: Colors.white54, fontSize: 10);
    for (final f in const [0.0, 0.5, 1.0]) {
      final d = total * f;
      final tp = TextPainter(
        text: TextSpan(text: pedalAxisDistance(d), style: axisStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      var tx = _padL + w * f - tp.width / 2;
      tx = math.max(0, math.min(size.width - tp.width, tx));
      tp.paint(canvas, Offset(tx, _padT + h + 5));
    }
  }

  @override
  bool shouldRepaint(_PedalTracePainter old) =>
      old.trace != trace || old.samples != samples || old.selected != selected;
}
