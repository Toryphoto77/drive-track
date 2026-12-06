/// 压弯倾角可视化（只给摩托用）。
///
/// v1.6.0：
/// - 倾角只服务摩托，街道记录页与赛道横屏仪表都只在摩托模式显示；
///   其他车型不再出现倾角读数。
/// - 可视化加强：大号度数 + 左/右倾文字 + ±60° 刻度条（15° 一格、
///   30° 高亮刻度、中心正直线、从中线到当前倾角的彩色填充、带光圈圆点），
///   比原来一根细条 + 小圆点更容易在骑行中一眼读出压弯深度。
/// - 颜色沿用既有压弯图表：左倾青（0xFF38BDF8）、右倾红（0xFFE10600）。
/// - 未标定显示“未标定”；degraded 标“信号弱”；unreliable 只显示“—”，
///   绝不编数字。
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'card_style.dart';
import 'lean_estimator.dart';

const Color _kLeft = Color(0xFF38BDF8); // 左倾
const Color _kRight = Color(0xFFE10600); // 右倾

/// 倾角条：横向 ±maxDeg 刻度，圆点钳制在两端，数值本身不钳制。
class LeanBar extends StatelessWidget {
  const LeanBar({
    super.key,
    required this.leanDeg,
    this.height = 34,
    this.maxDeg = 60,
    this.compact = false,
  });

  final double leanDeg;
  final double height;
  final double maxDeg;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: _LeanBarPainter(
          lean: leanDeg,
          maxDeg: maxDeg,
          compact: compact,
        ),
      ),
    );
  }
}

class _LeanBarPainter extends CustomPainter {
  _LeanBarPainter({
    required this.lean,
    required this.maxDeg,
    required this.compact,
  });

  final double lean;
  final double maxDeg;
  final bool compact;

  double _xFor(double deg, double width) =>
      (deg / maxDeg).clamp(-1.0, 1.0).toDouble() * (width / 2) + width / 2;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final trackH = compact ? 6.0 : 8.0;

    // 底槽
    final track = Rect.fromLTWH(0, cy - trackH / 2, size.width, trackH);
    canvas.drawRRect(
      RRect.fromRectAndRadius(track, Radius.circular(trackH / 2)),
      Paint()..color = Colors.white.withValues(alpha: 0.10),
    );

    // 刻度：15° 一格，30° / 60° 长刻度
    final tickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.26)
      ..strokeWidth = 1;
    for (var d = -maxDeg; d <= maxDeg; d += 15) {
      if (d == 0) continue;
      final x = _xFor(d.toDouble(), size.width);
      final h = d.abs() % 30 == 0 ? 10.0 : 6.0;
      canvas.drawLine(
        Offset(x, cy - h / 2 - 2),
        Offset(x, cy + h / 2 + 2),
        tickPaint,
      );
    }

    // 中心（正直）线
    canvas.drawLine(
      Offset(size.width / 2, cy - trackH / 2 - 4),
      Offset(size.width / 2, cy + trackH / 2 + 4),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.55)
        ..strokeWidth = 1.5,
    );

    final l = lean.clamp(-maxDeg, maxDeg).toDouble();
    final x0 = _xFor(0, size.width);
    final x = _xFor(l, size.width);

    // 从中线到当前倾角的填充
    if (l.abs() > 0.5) {
      final rect = Rect.fromLTRB(
        x0 < x ? x0 : x,
        cy - trackH / 2,
        x0 < x ? x : x0,
        cy + trackH / 2,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(trackH / 2)),
        Paint()..color = (l > 0 ? _kRight : _kLeft).withValues(alpha: 0.85),
      );
    }

    // 圆点 + 光圈
    final color = l > 1
        ? _kRight
        : l < -1
        ? _kLeft
        : Colors.white;
    final dotR = compact ? 4.5 : 6.0;
    canvas.drawCircle(
      Offset(x, cy),
      dotR + (compact ? 1.5 : 2.5),
      Paint()..color = Colors.white.withValues(alpha: 0.25),
    );
    canvas.drawCircle(Offset(x, cy), dotR, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_LeanBarPainter old) =>
      old.lean != lean || old.maxDeg != maxDeg || old.compact != compact;
}

/// 街道摩托模式 · 实时倾角长条。
///
/// 放在记录页底部原本「标记事件」大按钮的位置：左侧摩托图标 +
/// 带刻度的 ±60° 横向倾角条 + 圆内同款带符号读数。高度与标记按钮
/// 保持一致（52），替换时不改变底部面板版面。未标定不编数字。
class LeanStreetBar extends StatelessWidget {
  const LeanStreetBar({
    super.key,
    required this.leanDeg,
    required this.available,
    required this.quality,
    this.maxDeg = 60,
  });

  final double leanDeg;
  final bool available;
  final LeanQuality quality;
  final double maxDeg;

  @override
  Widget build(BuildContext context) {
    final active = available && quality != LeanQuality.unreliable;
    final shown = leanDeg.clamp(-maxDeg, maxDeg).toDouble();
    final weak = active && quality == LeanQuality.degraded;
    final reading = active
        ? '${shown >= 0 ? '+' : ''}${shown.toStringAsFixed(1)}°'
        : '未标定';
    final readingColor = !active
        ? Colors.white54
        : shown > 1
        ? _kRight
        : shown < -1
        ? _kLeft
        : Colors.white;
    return Semantics(
      // 整条只读一个读数：排除子级 Text 的语义，避免拼接成重复长句。
      excludeSemantics: true,
      label: active
          ? '实时倾角 ${shown >= 0 ? '+' : ''}${shown.toStringAsFixed(1)} 度'
          : '实时倾角未标定',
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: CardStyle.innerCardColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white12),
        ),
        child: Row(
          children: [
            const Icon(Icons.two_wheeler, size: 18, color: Colors.white54),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        weak ? '实时倾角 · 信号弱' : '实时倾角',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        reading,
                        style: TextStyle(
                          color: readingColor,
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  LeanBar(
                    leanDeg: active ? leanDeg : 0,
                    maxDeg: maxDeg,
                    height: 14,
                    compact: true,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 街道记录页的倾角卡（摩托模式专享）。
class LeanAngleReadout extends StatelessWidget {
  const LeanAngleReadout({
    super.key,
    required this.leanDeg,
    required this.quality,
    required this.calibrated,
  });

  final double leanDeg;
  final LeanQuality quality;
  final bool calibrated;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: CardStyle.innerCardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: CardStyle.borderColor),
      ),
      child: _body(),
    );
  }

  Widget _body() {
    // 未标定：说明怎么标定，不画假刻度。
    if (!calibrated) {
      return Row(
        children: const [
          Icon(Icons.screen_rotation_alt, size: 16, color: Colors.white38),
          SizedBox(width: 8),
          Expanded(
            child: Text('倾角：未标定。固定手机后做一次水平标定即可读数',
              style: TextStyle(color: Colors.white54, fontSize: 13),
            ),
          ),
        ],
      );
    }
    if (quality == LeanQuality.unreliable) {
      return Row(
        children: [
          const Icon(Icons.two_wheeler, size: 16, color: Colors.white38),
          const SizedBox(width: 8),
          Text('倾角：—', style: const TextStyle(color: Colors.white54, fontSize: 13)),
        ],
      );
    }
    final lean = leanDeg;
    final side = lean > 1
        ? '右倾'
        : lean < -1
        ? '左倾'
        : '正直';
    final color = lean > 1
        ? _kRight
        : lean < -1
        ? _kLeft
        : Colors.white;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(Icons.two_wheeler, size: 16, color: Colors.white54),
            const SizedBox(width: 6),
            Text('压弯倾角',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
            const Spacer(),
            if (quality == LeanQuality.degraded)
              Text('信号弱',
                style: TextStyle(color: Colors.orange, fontSize: 11),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              lean.abs().toStringAsFixed(0),
              style: TextStyle(
                color: color,
                fontSize: 42,
                height: 1.0,
                fontWeight: FontWeight.w800,
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Text('°', style: TextStyle(color: color, fontSize: 18)),
            ),
            const SizedBox(width: 10),
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Text(
                side,
                style: const TextStyle(color: Colors.white, fontSize: 15),
              ),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Text(
                '${lean > 0 ? '+' : ''}${lean.toStringAsFixed(1)}',
                style: const TextStyle(color: Colors.white38, fontSize: 12),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        LeanBar(leanDeg: lean),
        const SizedBox(height: 4),
        const Row(
          children: [
            Text('左 60°',
              style: TextStyle(color: Colors.white38, fontSize: 10),
            ),
            Spacer(),
            Text('0°', style: TextStyle(color: Colors.white38, fontSize: 10)),
            Spacer(),
            Text('右 60°',
              style: TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ],
        ),
      ],
    );
  }
}

/// 摩托后视图倾角可视化：车身绕接地点随倾角旋转，垂直 = 直立，
/// 左倾 / 右倾同时显示方向与大号度数。
///
/// 只用于摩托；[available] 为假（未标定）或质量 unreliable 时
/// 不画倾斜姿态、不编角度，显示“— / 未标定”。
class MotoLeanRearView extends StatelessWidget {
  const MotoLeanRearView({
    super.key,
    required this.leanDeg,
    this.available = true,
    this.quality = LeanQuality.good,
    this.height = 176,
  });

  /// >0 右倾，<0 左倾，单位度。
  final double leanDeg;
  final bool available;
  final LeanQuality quality;
  final double height;

  @override
  Widget build(BuildContext context) {
    final trusted =
        available && quality != LeanQuality.unreliable;
    final deg = trusted ? leanDeg.clamp(-70.0, 70.0) : 0.0;
    final upright = deg.abs() < 1.5;
    final color = !trusted
        ? Colors.white38
        : upright
        ? Colors.white70
        : (deg > 0 ? _kRight : _kLeft);
    final shownDeg = upright ? 0.0 : deg.abs();
    final direction = !trusted
        ? (available ? '信号不可用' : '未标定')
        : upright
        ? '直立'
        : (deg > 0 ? '右倾' : '左倾');
    final accent = Theme.of(context).colorScheme.primary;
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _MotoLeanRearPainter(
                lean: deg,
                active: trusted,
                accent: accent,
              ),
            ),
          ),
          Positioned(
            left: 12,
            top: 6,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  trusted ? '${shownDeg.toStringAsFixed(0)}°' : '—',
                  style: TextStyle(
                    color: color,
                    fontSize: 30,
                    fontWeight: FontWeight.bold,
                    height: 1.0,
                    fontFeatures: const [ui.FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  direction,
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (trusted && quality == LeanQuality.degraded)
                  Text('信号弱',
                    style: TextStyle(color: Colors.orangeAccent, fontSize: 10),
                  ),
              ],
            ),
          ),
          const Positioned(
            right: 10,
            top: 8,
            child: Text('后视图',
              style: TextStyle(color: Colors.white38, fontSize: 10),
            ),
          ),
        ],
      ),
    );
  }
}

class _MotoLeanRearPainter extends CustomPainter {
  _MotoLeanRearPainter({
    required this.lean,
    required this.active,
    required this.accent,
  });

  final double lean;
  final bool active;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final groundY = size.height - 22;
    final tilt = active ? lean : 0.0;
    final leanColor = tilt > 0.5
        ? _kRight
        : (tilt < -0.5 ? _kLeft : Colors.white70);

    // 地面与接地阴影（不随车身旋转）。
    canvas.drawLine(
      Offset(8, groundY),
      Offset(size.width - 8, groundY),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.10)
        ..strokeWidth = 1,
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx, groundY + 2), width: 74, height: 9),
      Paint()..color = Colors.black.withValues(alpha: 0.35),
    );

    // ±60° 刻度弧 + 15° 刻度。
    final arcCenter = Offset(cx, groundY);
    // 当前倾角的扇形高亮（从垂直方向扫到车身）。
    if (active && tilt.abs() > 0.5) {
      final rect = Rect.fromCircle(center: arcCenter, radius: 56);
      final wedge = Path()
        ..moveTo(cx, groundY)
        ..arcTo(rect, -math.pi / 2, tilt * math.pi / 180, false)
        ..close();
      canvas.drawPath(
        wedge,
        Paint()
          ..shader = ui.Gradient.radial(arcCenter, 62, [
            leanColor.withValues(alpha: 0.26),
            leanColor.withValues(alpha: 0.01),
          ]),
      );
    }
    canvas.drawArc(
      Rect.fromCircle(center: arcCenter, radius: 56),
      -math.pi / 2 - 1.05,
      2.1,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.10)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    for (final d in const [-60, -45, -30, -15, 0, 15, 30, 45, 60]) {
      final a = -math.pi / 2 + d * math.pi / 180;
      final isMajor = d % 30 == 0;
      canvas.drawLine(
        Offset(cx + math.cos(a) * 50, groundY + math.sin(a) * 50),
        Offset(cx + math.cos(a) * 58, groundY + math.sin(a) * 58),
        Paint()
          ..color = Colors.white.withValues(alpha: d == 0 ? 0.35 : 0.18)
          ..strokeWidth = isMajor ? 1.4 : 1,
      );
    }

    // 垂直参考线（始终在正中间）。
    final dash = Paint()
      ..color = Colors.white.withValues(alpha: 0.16)
      ..strokeWidth = 1;
    for (double y = groundY - 132; y < groundY; y += 9) {
      canvas.drawLine(
        Offset(cx, y),
        Offset(cx, math.min(y + 5, groundY)),
        dash,
      );
    }

    // 车身按倾角绕接地点旋转。
    canvas.save();
    canvas.translate(cx, groundY);
    canvas.rotate(tilt * math.pi / 180);
    _paintBike(canvas);
    canvas.restore();

    // 当前倾角指针：只画刻度弧外侧的一小段，避免压在车身上。
    if (active && tilt.abs() > 0.5) {
      final a = -math.pi / 2 + tilt * math.pi / 180;
      final inner = Offset(
        cx + math.cos(a) * 48,
        groundY + math.sin(a) * 48,
      );
      final outer = Offset(
        cx + math.cos(a) * 58,
        groundY + math.sin(a) * 58,
      );
      canvas.drawLine(
        inner,
        outer,
        Paint()
          ..color = leanColor
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawCircle(outer, 3.4, Paint()..color = leanColor);
    }
  }

  /// Aprilia Tuono V4 风格后视图：全黑车身 + 尖锐 V 形红色 LED 尾灯、
  /// 右侧天蝎蜂窝排气、单侧摇臂 + 左侧链条、中央金色后减震、Pirelli
  /// Rosso Corsa 锯齿宽后胎。原点为后轮接地点，y 向上为负。
  void _paintBike(Canvas canvas) {
    _paintSwingarmAndChain(canvas);
    _paintTire(canvas);
    _paintUndertail(canvas);
    _paintTail(canvas);
    _paintTailLight(canvas);
    _paintHandlesAndScreen(canvas);
    _paintDetails(canvas);
  }

  void _paintSwingarmAndChain(Canvas canvas) {
    // Tuono V4 单侧摇臂（只在右侧正方向，铝本色）。
    final metalRect = const Rect.fromLTRB(7, -60, 30, -28);
    final metal = Paint()
      ..shader = const LinearGradient(
        colors: [Color(0xFF6B7480), Color(0xFFD9E0E8), Color(0xFF6B7480)],
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
      ).createShader(metalRect);
    final arm = Path()
      ..moveTo(7, -36)
      ..lineTo(21, -58)
      ..lineTo(26, -55)
      ..lineTo(10, -31)
      ..close();
    canvas.drawPath(arm, metal);
    // 摇臂车架连接点。
    canvas.drawCircle(
      const Offset(24, -56),
      2.4,
      Paint()..color = const Color(0xFF30353C),
    );
    canvas.drawCircle(
      const Offset(24, -56),
      1.3,
      Paint()..color = const Color(0xFF8A929C),
    );
    // 左侧车轴端盖（Tuono 单侧摇臂所以左边没有摇臂，露出黑色轮轴）。
    canvas.drawCircle(
      const Offset(-7, -36),
      2.8,
      Paint()..color = const Color(0xFF1A1D22),
    );

    // 左侧链条（Tuono V4 后视图链条在左侧）。
    final chainLink = Paint()
      ..color = const Color(0xFF3A3F47)
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    // 链条方向从轮轴 (-7,-36) 伸向车架上部 (-28,-58)。
    canvas.drawLine(const Offset(-14, -28), const Offset(-27, -47), chainLink);
    for (var i = 0; i < 7; i++) {
      final t = i / 6;
      final cx = -14 - 13 * t;
      final cy = -28 - 19 * t;
      canvas.drawCircle(
        Offset(cx, cy),
        1.2,
        Paint()..color = const Color(0xFF8A929C),
      );
      canvas.drawCircle(
        Offset(cx, cy),
        0.5,
        Paint()..color = const Color(0xFF20242A),
      );
    }

    // 右侧刹车油管（从车架伸向轮轴）。
    canvas.drawLine(
      const Offset(14, -28),
      const Offset(27, -45),
      Paint()
        ..color = const Color(0xFFE10600)
        ..strokeWidth = 1.2,
    );

    // 中央金色 Öhlins 后减震弹簧（Tuono V4 Factory 标志性元件）。
    // 减震器主体（黑色圆柱体 + 金色弹簧）。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-5, -80, 5, -50),
        const Radius.circular(2.5),
      ),
      Paint()..color = const Color(0xFF2A2E34),
    );
    // 金色弹簧圈（约 5 圈）。
    final sw = Paint()..color = const Color(0xFFE2C05F)..strokeWidth = 2.2;
    for (var i = 0; i < 6; i++) {
      final yCenter = -78.0 + i * 4.8;
      canvas.drawLine(
        Offset(-5, yCenter),
        Offset(5, yCenter - 1.4),
        sw,
      );
    }
    // 减震器顶端活塞杆（黑色小圆柱体）。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-2, -83, 2, -80),
        const Radius.circular(1.2),
      ),
      Paint()..color = const Color(0xFF1A1D22),
    );
    // 减震器底部连接销。
    canvas.drawCircle(
      const Offset(0, -49),
      1.8,
      Paint()..color = const Color(0xFF8A929C),
    );
  }

  void _paintTire(Canvas canvas) {
    final tireRect = const Rect.fromLTRB(-17, -68, 17, 0);
    canvas.drawRRect(
      RRect.fromRectAndRadius(tireRect, const Radius.circular(9)),
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0, -0.4),
          radius: 0.9,
          colors: [Color(0xFF30343B), Color(0xFF101215), Color(0xFF050607)],
        ).createShader(tireRect),
    );

    // Pirelli Rosso Corsa 锯齿斜向花纹：两侧交错斜纹 + 中央轻微弧面。
    final treadPaint = Paint()
      ..color = const Color(0xFF2A2E34)
      ..strokeWidth = 1.2;
    final highlightPaint = Paint()
      ..color = const Color(0xFF454B55)
      ..strokeWidth = 0.6;

    // 左侧斜纹（正 45° 方向，从左下向右上）。
    for (var i = -12.0; i <= 12; i += 2.5) {
      final y = -20 + i * 2;
      if (y >= -62 && y <= -8) {
        final x1 = -15 + (y + 62) * 0.3;
        final x2 = -10 + (y + 62) * 0.3;
        canvas.drawLine(
          Offset(x1.clamp(-15.0, -3.0), y),
          Offset(x2.clamp(-12.0, 0.0), y + 2.5),
          treadPaint,
        );
      }
    }
    // 右侧斜纹（负 45° 方向，从右下向左上）。
    for (var i = -12.0; i <= 12; i += 2.5) {
      final y = -20 + i * 2;
      if (y >= -62 && y <= -8) {
        final x1 = 15 - (y + 62) * 0.3;
        final x2 = 10 - (y + 62) * 0.3;
        canvas.drawLine(
          Offset(x1.clamp(3.0, 15.0), y),
          Offset(x2.clamp(0.0, 12.0), y + 2.5),
          treadPaint,
        );
      }
    }

    // 胎面中心线（Rosso Corsa 中央平滑带）。
    canvas.drawLine(
      const Offset(-4, -58),
      const Offset(4, -10),
      Paint()
        ..color = const Color(0xFF0D0F12)
        ..strokeWidth = 2.4,
    );

    // 胎侧高光 + 锯齿胎肩。
    for (final s in const [-1.0, 1.0]) {
      canvas.drawArc(
        Rect.fromLTRB(-17, -66, 17, 0),
        s > 0 ? -1.2 : 1.9,
        0.9,
        false,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.10)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }

    // 胎面最外侧锯齿（Rosso Corsa 特有的外侧 Z 字形花纹）。
    for (var y = -56.0; y >= -6; y -= 7) {
      for (final s in const [-1.0, 1.0]) {
        canvas.drawPath(
          Path()
            ..moveTo(13 * s, y)
            ..lineTo(16 * s, y + 2)
            ..lineTo(13 * s, y + 4)
            ..lineTo(10 * s, y + 2)
            ..close(),
          treadPaint,
        );
        canvas.drawPath(
          Path()
            ..moveTo(13 * s, y)
            ..lineTo(14.5 * s, y + 1)
            ..lineTo(13 * s, y + 2.2)
            ..close(),
          highlightPaint,
        );
      }
    }

    // Rosso Corsa 品牌刻字（胎侧小字，位置靠上）。
    canvas.drawLine(
      const Offset(12, -60),
      const Offset(14.5, -62),
      Paint()
        ..color = const Color(0xFF3A3F47)
        ..strokeWidth = 0.8,
    );
    canvas.drawLine(
      const Offset(-14, -61),
      const Offset(-11.5, -63),
      Paint()
        ..color = const Color(0xFF3A3F47)
        ..strokeWidth = 0.8,
    );

    // 接地面。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-15, -5, 15, 0),
        const Radius.circular(2),
      ),
      Paint()..color = const Color(0xFF0A0B0D),
    );
  }

  void _paintUndertail(Canvas canvas) {
    // Tuono V4 碳纤维后挡泥板（中间镂空露出轮胎）。
    final hugger = Path()
      ..moveTo(-20, -42)
      ..quadraticBezierTo(-18, -62, -12, -68)
      ..lineTo(12, -68)
      ..quadraticBezierTo(18, -62, 20, -42)
      ..lineTo(16, -42)
      ..quadraticBezierTo(14, -58, 10, -64)
      ..lineTo(-10, -64)
      ..quadraticBezierTo(-14, -58, -16, -42)
      ..close()
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(hugger, Paint()..color = const Color(0xFF15181C));

    // Tuono 中央牌照架 + 牌照。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-10, -58, 10, -44),
        const Radius.circular(2),
      ),
      Paint()..color = const Color(0xFF1B1E23),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-8, -56, 8, -46),
        const Radius.circular(1.5),
      ),
      Paint()..color = const Color(0xFFE8EAED),
    );
    canvas.drawRect(
      const Rect.fromLTRB(-5, -54, 5, -53),
      Paint()..color = const Color(0xFF6E747C),
    );
    canvas.drawRect(
      const Rect.fromLTRB(-4, -51.5, 4, -50.5),
      Paint()..color = const Color(0xFF6E747C),
    );

    // 右侧天蝎 (Akrapovič) 单出圆形蜂窝排气。
    final exhaustCenter = const Offset(18, -54);
    // 排气外圈（金色金属光泽）。
    final outerExhaust = Rect.fromCenter(
      center: exhaustCenter,
      width: 20,
      height: 20,
    );
    canvas.drawOval(
      outerExhaust,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFF8A7A3C), Color(0xFFD4C37A), Color(0xFF8A7A3C)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(outerExhaust),
    );
    // 外圈边缘高光。
    canvas.drawArc(
      outerExhaust,
      math.pi * 1.2,
      math.pi * 0.6,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );

    // 内圈（黑色）。
    final innerBore = Rect.fromCenter(
      center: exhaustCenter,
      width: 15,
      height: 15,
    );
    canvas.drawOval(innerBore, Paint()..color = const Color(0xFF0B0D10));

    // Tuono 标志性的天蝎蜂窝格栅（六角形网格，密集小六边形）。
    final cellSize = 1.7;
    final hexPaint = Paint()
      ..color = const Color(0xFF1E2126)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.5;
    for (var row = -4; row <= 4; row++) {
      final yOffset = row * cellSize * math.sqrt(3) / 2;
      for (var col = -4; col <= 4; col++) {
        final xOffset = (col + (row % 2 == 0 ? 0 : 0.5)) * cellSize * 1.5;
        final cx = exhaustCenter.dx + xOffset;
        final cy = exhaustCenter.dy + yOffset;
        // 只画在排气内圈内的蜂窝。
        if ((xOffset * xOffset + yOffset * yOffset) < 70) {
          canvas.drawPath(_hexPath(cx, cy, cellSize), hexPaint);
          // 小亮点。
          canvas.drawCircle(
            Offset(cx, cy),
            0.4,
            Paint()..color = const Color(0xFF2A2E34),
          );
        }
      }
    }

    // 左侧刹车油管（从车架向下伸到摇臂）。
    canvas.drawLine(
      const Offset(-12, -52),
      const Offset(-22, -40),
      Paint()
        ..color = const Color(0xFF20242A)
        ..strokeWidth = 1.6,
    );
  }

  // 生成一个正六边形路径（用于天蝎排气蜂窝格栅）。
  Path _hexPath(double cx, double cy, double size) {
    final p = Path();
    for (var i = 0; i < 6; i++) {
      final a = math.pi / 3 * i - math.pi / 6;
      final x = cx + math.cos(a) * size;
      final y = cy + math.sin(a) * size;
      if (i == 0) {
        p.moveTo(x, y);
      } else {
        p.lineTo(x, y);
      }
    }
    p.close();
    return p;
  }

  void _paintTail(Canvas canvas) {
    // Tuono V4 全黑车身 + 黑色座垫 + 两侧扰流板。
    const bodyRect = Rect.fromLTRB(-30, -138, 30, -74);
    final body = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF1E2126), Color(0xFF0D0F12), Color(0xFF171A1E)],
      ).createShader(bodyRect);

    // 两侧扰流板：Tuono 车尾侧面有两个向下延伸的整流罩。
    for (final s in const [-1.0, 1.0]) {
      final side = Path()
        ..moveTo(18 * s, -130)
        ..quadraticBezierTo(30 * s, -118, 28 * s, -96)
        ..lineTo(25 * s, -78)
        ..quadraticBezierTo(22 * s, -72, 18 * s, -76)
        ..lineTo(15 * s, -92)
        ..quadraticBezierTo(14 * s, -118, 18 * s, -130)
        ..close();
      canvas.drawPath(side, body);
      // 侧面高光条（Tuono 金属漆反射）。
      canvas.drawPath(
        Path()
          ..moveTo(23 * s, -126)
          ..quadraticBezierTo(27 * s, -118, 26 * s, -100)
          ..lineTo(24 * s, -100)
          ..quadraticBezierTo(25 * s, -118, 21 * s, -126)
          ..close(),
        Paint()..color = Colors.white.withValues(alpha: 0.08),
      );
    }

    // 中央车身主块。
    final centerBody = Path()
      ..moveTo(-22, -132)
      ..quadraticBezierTo(-26, -120, -24, -98)
      ..lineTo(-20, -76)
      ..lineTo(-10, -74)
      ..lineTo(0, -80)
      ..lineTo(10, -74)
      ..lineTo(20, -76)
      ..quadraticBezierTo(26, -120, 22, -132)
      ..quadraticBezierTo(0, -140, -22, -132)
      ..close();
    canvas.drawPath(centerBody, body);

    // 座垫：黑色 + 缝线高光。
    final seat = Path()
      ..moveTo(-19, -132)
      ..quadraticBezierTo(0, -140, 19, -132)
      ..lineTo(17, -124)
      ..quadraticBezierTo(0, -130, -17, -124)
      ..close();
    canvas.drawPath(seat, Paint()..color = const Color(0xFF1A1D22));
    canvas.drawPath(
      Path()
        ..moveTo(-14, -130)
        ..quadraticBezierTo(0, -136, 14, -130)
        ..lineTo(13, -127)
        ..quadraticBezierTo(0, -132, -13, -127)
        ..close(),
      Paint()..color = Colors.white.withValues(alpha: 0.06),
    );
    // 座垫红色缝线（Tuono V4 Factory 红座缝线）。
    for (final s in const [-1.0, 1.0]) {
      canvas.drawLine(
        Offset(8 * s, -129),
        Offset(15 * s, -126),
        Paint()
          ..color = const Color(0xFFE10600)
          ..strokeWidth = 0.8
          ..strokeCap = StrokeCap.round,
      );
    }

    // 中央纵向接缝。
    canvas.drawLine(
      const Offset(0, -126),
      const Offset(0, -84),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.4)
        ..strokeWidth = 0.8,
    );

    // Tuono 标志性的尾部小 logo 牌位（Aprilia 字样占位）。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-7, -118, 7, -112),
        const Radius.circular(1.2),
      ),
      Paint()..color = const Color(0xFF2A2E34),
    );
  }

  void _paintTailLight(Canvas canvas) {
    // Tuono V4 尖锐 V 形整体 LED 尾灯：倒 V 结构，从中央顶端分叉向下
    // 两侧延伸，形成一整条连续的红色灯带。
    // 外发光（Blur 让 LED 有光晕）。
    final glowPaint = Paint()
      ..color = const Color(0xFFFF2D2D).withValues(alpha: 0.40)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);

    // Tuono V 形（倒 V 结构），下面用 thickV 整体填充。
    final thickV = Path()
      // 外轮廓
      ..moveTo(-30, -89)
      ..lineTo(-9, -116)
      ..lineTo(9, -116)
      ..lineTo(30, -89)
      ..lineTo(27, -85)
      ..lineTo(9, -113)
      ..lineTo(-9, -113)
      ..lineTo(-27, -85)
      ..close();

    canvas.drawPath(thickV, glowPaint);
    canvas.drawPath(thickV, Paint()..color = const Color(0xFFFF3B30));

    // 内部高光（更亮的内芯）。
    final innerV = Path()
      ..moveTo(-26, -87)
      ..lineTo(-9, -113)
      ..lineTo(9, -113)
      ..lineTo(26, -87)
      ..lineTo(24, -85)
      ..lineTo(9, -110.5)
      ..lineTo(-9, -110.5)
      ..lineTo(-24, -85)
      ..close();
    canvas.drawPath(
      innerV,
      Paint()..color = const Color(0xFFFF8A80),
    );

    // 底部横线连接两条 V 的底端（Tuono 尾灯是一整条连通的灯带）。
    canvas.drawLine(
      const Offset(-26, -87),
      const Offset(26, -87),
      Paint()
        ..color = const Color(0xFFFF3B30)
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );
    // 底部横线高光。
    canvas.drawLine(
      const Offset(-24, -86),
      const Offset(24, -86),
      Paint()
        ..color = const Color(0xFFFF8A80)
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round,
    );

    // 中央连接点（顶端汇合处的小方块）。
    canvas.drawCircle(
      const Offset(0, -114.5),
      2.2,
      Paint()..color = const Color(0xFFFF5252),
    );
    canvas.drawCircle(
      const Offset(0, -114.5),
      3.8,
      Paint()
        ..color = const Color(0xFFFF2D2D).withValues(alpha: 0.3)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
  }

  void _paintDetails(Canvas canvas) {
    // Tuono V4 脚踏：左右各一个金属灰色小方块 + 防滑纹。
    for (final s in const [-1.0, 1.0]) {
      final foot = Rect.fromCenter(
        center: Offset(24 * s, -48),
        width: 6,
        height: 2.6,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(foot, const Radius.circular(0.8)),
        Paint()
          ..shader = const LinearGradient(
            colors: [Color(0xFF7D8590), Color(0xFFC8CED5), Color(0xFF5A616B)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ).createShader(foot),
      );
      // 脚踏连接臂。
      canvas.drawLine(
        Offset(22 * s, -50),
        Offset(25 * s, -48),
        Paint()
          ..color = const Color(0xFF3A3F47)
          ..strokeWidth = 1.4
          ..strokeCap = StrokeCap.round,
      );
      // 脚踏防滑钉（三个小点）。
      for (var i = -1; i <= 1; i++) {
        canvas.drawCircle(
          Offset(24 * s + i * 1.4, -48),
          0.35,
          Paint()..color = const Color(0xFF1A1D22),
        );
      }
    }

    // 车架侧管（Tuono 露出的黑色副车架管）。
    for (final s in const [-1.0, 1.0]) {
      canvas.drawLine(
        Offset(22 * s, -80),
        Offset(28 * s, -92),
        Paint()
          ..color = const Color(0xFF2A2E34)
          ..strokeWidth = 3.2
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawLine(
        Offset(22 * s, -80),
        Offset(28 * s, -92),
        Paint()
          ..color = const Color(0xFF454B55)
          ..strokeWidth = 0.8
          ..strokeCap = StrokeCap.round,
      );
    }

    // Tuono 车身侧下方黑色碳纤维装饰条（从车尾延伸到油箱方向）。
    for (final s in const [-1.0, 1.0]) {
      canvas.drawLine(
        Offset(20 * s, -110),
        Offset(28 * s, -95),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.06)
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round,
      );
    }

    // 车尾反光条（Tuono 牌照下方的红色反光片）。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(-5, -44, 5, -41),
        const Radius.circular(1.2),
      ),
      Paint()..color = const Color(0xFFB31217),
    );
  }

  // Tuono V4 手把 + 挡风玻璃（从后视图顶部略微可见的部分）。
  void _paintHandlesAndScreen(Canvas canvas) {
    // 挡风玻璃（烟灰色、弧形，在最高处露出一点）。
    final screenRect = const Rect.fromLTRB(-15, -155, 15, -140);
    canvas.drawOval(
      screenRect,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFF3A3F47), Color(0xFF1A1D22)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(screenRect),
    );
    canvas.drawOval(
      screenRect,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.15)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    // 手把（从上方略可见，黑色带红色缝线手把胶）。
    for (final s in const [-1.0, 1.0]) {
      // 手把金属杆。
      canvas.drawLine(
        Offset(12 * s, -142),
        Offset(22 * s, -140),
        Paint()
          ..color = const Color(0xFF2A2E34)
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round,
      );
      // 手把胶套末端（暗红色）。
      canvas.drawCircle(
        Offset(23 * s, -139.5),
        1.8,
        Paint()..color = const Color(0xFF1A1D22),
      );
      // 手把胶上的红色缝线小点（Tuono V4 Factory）。
      for (var i = 0; i < 3; i++) {
        canvas.drawCircle(
          Offset((14 + i * 3) * s, -141),
          0.35,
          Paint()..color = const Color(0xFFE10600),
        );
      }
      // 手把末端平衡块（小金属球）。
      canvas.drawCircle(
        Offset(24 * s, -139.5),
        1.2,
        Paint()
          ..color = const Color(0xFFC8CED5),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MotoLeanRearPainter old) =>
      old.lean != lean || old.active != active || old.accent != accent;
}

/// ---------------------------------------------------------------------------
/// TEST79 · 专业赛事风格半圆倾角仪
///
/// 传统 ±60° 水平刻度条信息密度低、骑行中不易一眼读出压弯深度。这里改为
/// 半圆弧仪表：左倾青、右倾红，从中心竖直方向扫到当前倾角的弧段高亮，
/// 指针指向实时角度。赛事版额外画 15° 刻度、本次峰值标记针与左右文字。
///
/// 绝不编数字：[available] 为假或 [quality] 为 unreliable 时不画角度、不画
/// 指针，只显示占位说明；这与现有 LeanAngleReadout 的口径一致。
/// ---------------------------------------------------------------------------

/// 紧凑半圆倾角仪：叠加在街道记录地图页角标用，尺寸约 116×72。
class LeanArcMini extends StatelessWidget {
  const LeanArcMini({
    super.key,
    required this.leanDeg,
    required this.available,
    required this.quality,
    this.maxDeg = 60,
  });

  final double leanDeg;
  final bool available;
  final LeanQuality quality;
  final double maxDeg;

  @override
  Widget build(BuildContext context) {
    final active = available && quality != LeanQuality.unreliable;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: SizedBox(
        width: 100,
        height: 60,
        child: CustomPaint(
          painter: _LeanArcPainter(
            lean: active ? leanDeg : 0,
            active: active,
            maxDeg: maxDeg,
            pro: false,
            peakDeg: null,
            degraded: quality == LeanQuality.degraded,
          ),
        ),
      ),
    );
  }
}

/// 赛道模式 · MotoGP 转播风格圆形倾角表。
///
/// 对照 MotoGP 官方图形说明、Vizrt 案例与社区 MotoGP Template：圆形 ±90°
/// 带符号读数、30/40/50/60/90 分档色阶、峰值保持标记。没有油门/刹车通道，
/// 因此只把倾角与峰值放在圆内，不伪造另外两个通道。
///
/// [peakDeg] 为本次最大压弯角（带符号），画成一根短标记针；为 null 时不画。
class LeanArcPro extends StatelessWidget {
  const LeanArcPro({
    super.key,
    required this.leanDeg,
    required this.available,
    required this.quality,
    this.peakDeg,
    this.maxDeg = 90,
    this.height = 190,
  });

  final double leanDeg;
  final bool available;
  final LeanQuality quality;
  final double? peakDeg;
  final double maxDeg;
  final double height;

  @override
  Widget build(BuildContext context) {
    final active = available && quality != LeanQuality.unreliable;
    final shown = leanDeg.clamp(-maxDeg, maxDeg).toDouble();
    final peakNum = peakDeg?.clamp(-maxDeg, maxDeg);
    final peak = peakNum?.toDouble();
    final label = active
        ? '赛道倾角 ${shown >= 0 ? '+' : ''}${shown.toStringAsFixed(0)} 度'
            '${peak != null && peak.abs() > 1 ? '，峰值 ${peak >= 0 ? '+' : ''}${peak.toStringAsFixed(0)} 度' : ''}'
        : '赛道倾角未标定';
    return Semantics(
      label: label,
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: CustomPaint(
          painter: _MotoLeanProPainter(
            lean: active ? leanDeg : 0,
            active: active,
            maxDeg: maxDeg,
            peakDeg: active ? peakDeg : null,
            degraded: quality == LeanQuality.degraded,
          ),
        ),
      ),
    );
  }
}

class _MotoLeanProPainter extends CustomPainter {
  _MotoLeanProPainter({
    required this.lean,
    required this.active,
    required this.maxDeg,
    required this.peakDeg,
    required this.degraded,
  });

  final double lean;
  final bool active;
  final double maxDeg;
  final double? peakDeg;
  final bool degraded;

  static const _left = Color(0xFF38BDF8);
  static const _right = Color(0xFFFF4D3D);

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final r = math.min(size.width / 2 - 18, size.height / 2 - 22);
    final ringR = r - 8;
    final center = Offset(cx, cy);
    final box = Rect.fromCircle(center: center, radius: ringR);
    final clamped = lean.clamp(-maxDeg, maxDeg).toDouble();
    final leanColor = clamped > 1 ? _right : (clamped < -1 ? _left : Colors.white70);
    final alpha = degraded ? 0.55 : 1.0;

    // 底环。
    canvas.drawCircle(
      center,
      ringR,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.10 * alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 16,
    );

    // 30/40/50/60/90 分档：左蓝右红，越深越亮。
    final bounds = <double>[0, 30, 40, 50, 60, maxDeg];
    final tierAlpha = <double>[0.28, 0.42, 0.58, 0.76, 1.0];
    for (var i = 1; i < bounds.length; i++) {
      final prev = bounds[i - 1];
      final end = bounds[i];
      if (end <= prev) continue;
      final a = tierAlpha[i - 1] * alpha;
      final sweep = (end - prev) * math.pi / 180;
      canvas.drawArc(
        box,
        -math.pi / 2 + prev * math.pi / 180,
        sweep,
        false,
        Paint()
          ..color = _right.withValues(alpha: a)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 16
          ..strokeCap = StrokeCap.butt,
      );
      canvas.drawArc(
        box,
        -math.pi / 2 - end * math.pi / 180,
        sweep,
        false,
        Paint()
          ..color = _left.withValues(alpha: a)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 16
          ..strokeCap = StrokeCap.butt,
      );
    }

    // 峰值保持标记（细针）。
    if (peakDeg != null && peakDeg!.abs() > 1) {
      final pd = peakDeg!.clamp(-maxDeg, maxDeg).toDouble();
      final a = -math.pi / 2 + pd * math.pi / 180;
      canvas.drawLine(
        Offset(cx + math.cos(a) * (ringR - 20), cy + math.sin(a) * (ringR - 20)),
        Offset(cx + math.cos(a) * (ringR + 10), cy + math.sin(a) * (ringR + 10)),
        Paint()
          ..color = (pd > 0 ? _right : _left).withValues(alpha: 0.72 * alpha)
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round,
      );
    }

    // 当前倾角：内圈亮弧 + 外缘粗针。
    if (active && clamped.abs() > 0.5) {
      final sweep = clamped * math.pi / 180;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: ringR - 13),
        sweep >= 0 ? -math.pi / 2 : -math.pi / 2 + sweep,
        sweep.abs(),
        false,
        Paint()
          ..color = leanColor.withValues(alpha: 0.95 * alpha)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round,
      );
      final a = -math.pi / 2 + sweep;
      canvas.drawLine(
        Offset(cx + math.cos(a) * (ringR - 18), cy + math.sin(a) * (ringR - 18)),
        Offset(cx + math.cos(a) * (ringR + 12), cy + math.sin(a) * (ringR + 12)),
        Paint()
          ..color = leanColor
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
    }

    // 30/60/90 主刻度。
    for (final d in const [-90, -60, -30, 30, 60, 90]) {
      final a = -math.pi / 2 + d * math.pi / 180;
      canvas.drawLine(
        Offset(cx + math.cos(a) * (ringR + 1), cy + math.sin(a) * (ringR + 1)),
        Offset(cx + math.cos(a) * (ringR + 6), cy + math.sin(a) * (ringR + 6)),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.55 * alpha)
          ..strokeWidth = 1.4,
      );
    }

    if (!active) {
      _drawText(canvas, cx, cy, '未标定', 16, Colors.white54);
      return;
    }

    // 圆内大号带符号读数（车身 roll，不冒充车手视觉倾角）。
    final shown = clamped.abs().toStringAsFixed(0);
    final sign = clamped >= 0 ? '+' : '-';
    _drawText(canvas, cx, cy - r * 0.08, '$sign$shown°', r * 0.52, leanColor);
    _drawText(canvas, cx, cy + r * 0.34, 'ROLL · 车身', 10, Colors.white38);
    if (peakDeg != null && peakDeg!.abs() > 1) {
      final pd = peakDeg!.clamp(-maxDeg, maxDeg).toDouble();
      _drawText(
        canvas,
        cx,
        cy + r * 0.60,
        '峰值 ${pd >= 0 ? '+' : '-'}${pd.abs().toStringAsFixed(0)}°',
        12,
        Colors.white70,
      );
    }
    _drawText(
      canvas,
      cx,
      size.height - 9,
      degraded ? '信号弱' : '±90° · 30/40/50/60/90 分档',
      10,
      degraded ? Colors.orange : Colors.white38,
    );
  }

  void _drawText(Canvas canvas, double cx, double y, String t, double fs, Color c) {
    final tp = TextPainter(
      text: TextSpan(
        text: t,
        style: TextStyle(
          color: c,
          fontSize: fs,
          fontWeight: FontWeight.w700,
          height: 1.0,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(cx - tp.width / 2, y - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _MotoLeanProPainter old) =>
      old.lean != lean ||
      old.active != active ||
      old.maxDeg != maxDeg ||
      old.peakDeg != peakDeg ||
      old.degraded != degraded;
}

class _LeanArcPainter extends CustomPainter {
  _LeanArcPainter({
    required this.lean,
    required this.active,
    required this.maxDeg,
    required this.pro,
    required this.peakDeg,
    required this.degraded,
  });

  final double lean;
  final bool active;
  final double maxDeg;
  final bool pro;
  final double? peakDeg;
  final bool degraded;

  static const _left = Color(0xFF38BDF8);
  static const _right = Color(0xFFE10600);

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    // 半圆直径略小于可用宽，圆心靠下给数字留空间。
    final radius = math.min(size.width / 2 - (pro ? 18 : 10), size.height - (pro ? 34 : 20));
    final cy = size.height - (pro ? 16 : 10);
    final center = Offset(cx, cy);
    final arcRect = Rect.fromCircle(center: center, radius: radius);

    // 半圆范围：-60° ~ +60°（以竖直向上为 0°）。
    // 画布角度：竖直向上 = -90°，左倾 = -90° - lean，右倾 = -90° + lean。
    final halfSpan = maxDeg * math.pi / 180;
    final startAngle = -math.pi / 2 - halfSpan;
    final sweep = 2 * halfSpan;

    // 底弧。
    canvas.drawArc(
      arcRect,
      startAngle,
      sweep,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: pro ? 0.12 : 0.16)
        ..style = PaintingStyle.stroke
        ..strokeWidth = pro ? 12 : 8
        ..strokeCap = StrokeCap.round,
    );

    final clampedLean = lean.clamp(-maxDeg, maxDeg);
    final leanColor = lean > 1 ? _right : (lean < -1 ? _left : Colors.white70);

    if (active && clampedLean.abs() > 0.5) {
      // 从中心竖直方向扫到当前倾角的彩色弧段。
      final curAngle = -math.pi / 2 + clampedLean * math.pi / 180;
      final from = math.min(-math.pi / 2, curAngle);
      final to = math.max(-math.pi / 2, curAngle);
      canvas.drawArc(
        arcRect,
        from,
        to - from,
        false,
        Paint()
          ..color = leanColor.withValues(alpha: degraded ? 0.45 : 0.92)
          ..style = PaintingStyle.stroke
          ..strokeWidth = pro ? 12 : 8
          ..strokeCap = StrokeCap.round,
      );
    }

    // 刻度：赛事版画 15° 一格、30° 加长；迷你版只画 30°。
    final tickStep = pro ? 15.0 : 30.0;
    for (double d = -maxDeg; d <= maxDeg + 0.1; d += tickStep) {
      final a = -math.pi / 2 + d * math.pi / 180;
      final major = (d % 30).abs() < 0.1;
      final inner = radius - (major ? (pro ? 10 : 7) : (pro ? 6 : 0));
      final outer = radius - 1;
      canvas.drawLine(
        Offset(cx + math.cos(a) * inner, cy + math.sin(a) * inner),
        Offset(cx + math.cos(a) * outer, cy + math.sin(a) * outer),
        Paint()
          ..color = Colors.white.withValues(
            alpha: (d == 0 ? 0.5 : (major ? 0.38 : 0.2)) * (pro ? 1 : 0.7),
          )
          ..strokeWidth = major ? 1.5 : 1,
      );
    }

    // 峰值标记针（赛事版）：画在当前弧外圈的一根短线。
    if (pro && peakDeg != null && peakDeg!.abs() > 1) {
      final pd = peakDeg!.clamp(-maxDeg, maxDeg);
      final a = -math.pi / 2 + pd * math.pi / 180;
      final peakColor = pd > 0 ? _right : _left;
      canvas.drawLine(
        Offset(cx + math.cos(a) * (radius - 15), cy + math.sin(a) * (radius - 15)),
        Offset(cx + math.cos(a) * (radius + 3), cy + math.sin(a) * (radius + 3)),
        Paint()
          ..color = peakColor.withValues(alpha: 0.9)
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round,
      );
    }

    if (!active) {
      // 未标定/unreliable：不画指针与数字，只留中性占位。
      final ph = Paint()..color = Colors.white.withValues(alpha: 0.35);
      canvas.drawCircle(center, pro ? 4 : 3, ph);
      if (pro) {
        _drawText(canvas, cx, cy - radius * 0.52, '未标定', 13, Colors.white54);
      }
      return;
    }

    // 指针：从圆心指向当前倾角。
    final pa = -math.pi / 2 + clampedLean * math.pi / 180;
    canvas.drawLine(
      center,
      Offset(cx + math.cos(pa) * (radius - (pro ? 14 : 9)), cy + math.sin(pa) * (radius - (pro ? 14 : 9))),
      Paint()
        ..color = leanColor
        ..strokeWidth = pro ? 3 : 2.2
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(center, pro ? 5 : 4, Paint()..color = leanColor);

    // 中心大号角度。
    final side = lean > 1 ? '右' : (lean < -1 ? '左' : '');
    _drawText(
      canvas,
      cx,
      cy - radius * (pro ? 0.46 : 0.4),
      '${lean.abs().toStringAsFixed(0)}°',
      pro ? 34 : 22,
      leanColor,
    );
    if (pro) {
      // 方向 + 峰值说明；信号弱时在下方补提示。
      final peak = peakDeg != null && peakDeg!.abs() > 1
          ? ' · 峰值 ${peakDeg!.abs().toStringAsFixed(0)}°'
          : '';
      _drawText(
        canvas,
        cx,
        cy + (size.height - cy) * 0.55,
        '$side${side.isEmpty ? '正直' : '倾'}$peak',
        12,
        Colors.white70,
      );
      if (degraded) {
        _drawText(canvas, cx, size.height - 4, '信号弱', 10, Colors.orange);
      }
    }
  }

  void _drawText(
    Canvas canvas,
    double cx,
    double y,
    String text,
    double size,
    Color color,
  ) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: size,
          fontWeight: FontWeight.w700,
          height: 1.0,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(cx - tp.width / 2, y - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _LeanArcPainter old) =>
      old.lean != lean ||
      old.active != active ||
      old.maxDeg != maxDeg ||
      old.pro != pro ||
      old.peakDeg != peakDeg ||
      old.degraded != degraded;
}

/// ---------------------------------------------------------------------------
/// 摩托赛道模式 · 飞机人工地平仪风格实时倾角盘（带俯仰）
///
/// 标准姿态仪的四件套全部做进圆内：
/// 1) 亮蓝天空 / 棕色地面，随车身倾角反向旋转，并随俯仰上下平移；
/// 2) 俯仰梯（±5/10/15/20°，带数字），出弯翘头 / 重刹翘尾一眼可见；
/// 3) 固定机翼基准符号 + 顶部坡度刻度（10/20/30/45/60°）；
/// 4) 倾角数字做圆内胶囊，俯仰读数在下方小胶囊。
///
/// [pitchDeg] > 0 为车头抬起（wheelie），< 0 为车尾抬起（stoppie）。
/// 固件 / 手机 IMU 都提供这一路数据；量程按 ±[maxPitchDeg] 钳制，
/// unreliable / 未标定时不编数字，只显示“未标定”。
/// ---------------------------------------------------------------------------
class LeanAttitudeGauge extends StatelessWidget {
  const LeanAttitudeGauge({
    super.key,
    required this.leanDeg,
    required this.available,
    required this.quality,
    this.pitchDeg = 0,
    this.maxDeg = 60,
    this.maxPitchDeg = 35,
    this.size = 118,
  });

  final double leanDeg;
  final bool available;
  final LeanQuality quality;

  /// 车头抬起为正、车尾抬起为负，单位度。
  final double pitchDeg;
  final double maxDeg;
  final double maxPitchDeg;
  final double size;

  @override
  Widget build(BuildContext context) {
    final active = available && quality != LeanQuality.unreliable;
    final shown = leanDeg.clamp(-maxDeg, maxDeg).toDouble();
    final pitch = pitchDeg.clamp(-maxPitchDeg, maxPitchDeg).toDouble();
    final leanLabel = active
        ? '倾角 ${shown >= 0 ? '+' : ''}${shown.toStringAsFixed(1)} 度'
        : '倾角未标定';
    final pitchLabel = !active || pitch.abs() < 0.5
        ? ''
        : pitch > 0
        ? ' · 抬头 ${pitch.abs().toStringAsFixed(0)} 度'
        : ' · 低头 ${pitch.abs().toStringAsFixed(0)} 度';
    return Semantics(
      label: '$leanLabel$pitchLabel',
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withValues(alpha: 0.62),
          border: Border.all(color: Colors.white.withValues(alpha: 0.22), width: 1.5),
        ),
        child: ClipOval(
          child: CustomPaint(
            painter: _LeanAttitudePainter(
              lean: active ? leanDeg : 0,
              pitch: active ? pitch : 0,
              active: active,
              maxDeg: maxDeg,
              maxPitchDeg: maxPitchDeg,
              degraded: quality == LeanQuality.degraded,
            ),
          ),
        ),
      ),
    );
  }
}

class _LeanAttitudePainter extends CustomPainter {
  _LeanAttitudePainter({
    required this.lean,
    required this.pitch,
    required this.active,
    required this.maxDeg,
    required this.maxPitchDeg,
    required this.degraded,
  });

  final double lean;
  final double pitch;
  final bool active;
  final double maxDeg;
  final double maxPitchDeg;
  final bool degraded;

  static const _sky = Color(0xFF1E6FD9);
  static const _ground = Color(0xFF9A6638);
  static const _left = Color(0xFF38BDF8);
  static const _right = Color(0xFFFF4D3D);

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final r = math.min(cx, cy);
    final clamped = lean.clamp(-maxDeg, maxDeg).toDouble();
    final clampedPitch = pitch.clamp(-maxPitchDeg, maxPitchDeg).toDouble();
    final leanColor = clamped > 1 ? _right : (clamped < -1 ? _left : Colors.white70);

    // 1. 天空 / 地面：相对机身反向旋转（右倾 → 地平线左倾），
    // 并按俯仰上下平移：抬头（pitch>0）时地平线下降、露出更多天空，
    // 低头（pitch<0）时地平线上升——翘头 / 翘尾的视觉与真机姿态仪一致。
    final span = r * 2.2;
    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: Offset(cx, cy), radius: r)));
    canvas.translate(cx, cy);
    canvas.rotate(-clamped * math.pi / 180);
    final pitchOffset = math.tan(clampedPitch * math.pi / 180) * r * 0.78;
    canvas.translate(0, pitchOffset);

    canvas.drawRect(
      Rect.fromLTWH(-span, -span, span * 2, span),
      Paint()..color = degraded ? _sky.withValues(alpha: 0.55) : _sky,
    );
    canvas.drawRect(
      Rect.fromLTWH(-span, 0, span * 2, span),
      Paint()..color = degraded ? _ground.withValues(alpha: 0.55) : _ground,
    );

    // 地平线阴影 + 白线：亮色天地上都能看清。
    canvas.drawLine(
      Offset(-span, 1.6),
      Offset(span, 1.6),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.28)
        ..strokeWidth = 3.2,
    );
    canvas.drawLine(
      Offset(-span, 0),
      Offset(span, 0),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.96)
        ..strokeWidth = 2,
    );

    // 俯仰梯：正角在地平线上方、负角在下方，随天地一起旋转 + 平移；
    // 当前固定机翼基准（圆心）对齐哪条刻度，就是车头相对地平线的俯仰。
    final ladder = Paint()
      ..color = Colors.white.withValues(alpha: 0.72)
      ..strokeWidth = 1.2;
    for (final deg in const [-20, -15, -10, -5, 5, 10, 15, 20]) {
      final y = -math.tan(deg * math.pi / 180) * r * 0.72;
      final major = deg.abs() % 10 == 0;
      final half = major ? r * 0.28 : r * 0.18;
      canvas.drawLine(Offset(-half, y), Offset(-half * 0.32, y), ladder);
      canvas.drawLine(Offset(half * 0.32, y), Offset(half, y), ladder);
      if (major) {
        final mark = '${deg.abs()}';
        final markColor = Colors.white.withValues(alpha: 0.78);
        _text(canvas, -half - r * 0.06, y, mark, r * 0.12, markColor);
        _text(canvas, half + r * 0.06, y, mark, r * 0.12, markColor);
      }
    }
    canvas.restore();

    // 2. 表圈与固定坡度刻度（10/20/30/45/60°）。
    canvas.drawCircle(
      Offset(cx, cy),
      r - 1,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.22)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    canvas.drawCircle(
      Offset(cx, cy),
      r - 5,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.22)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    final scaleR = r - 5;
    Offset scalePoint(double deg, double radius) {
      final a = -math.pi / 2 + deg * math.pi / 180;
      return Offset(cx + math.cos(a) * radius, cy + math.sin(a) * radius);
    }

    for (final deg in const [-60, -45, -30, -20, -10, 0, 10, 20, 30, 45, 60]) {
      final major = deg == 0 || deg.abs() == 30 || deg.abs() == 60;
      canvas.drawLine(
        scalePoint(deg.toDouble(), scaleR - (major ? 10 : 5.5)),
        scalePoint(deg.toDouble(), scaleR - 1),
        Paint()
          ..color = Colors.white.withValues(alpha: major ? 0.78 : 0.48)
          ..strokeWidth = major ? 1.6 : 1,
      );
    }

    // 顶部固定倒三角 = 0° 基准。
    final zeroY = cy - r + 7;
    canvas.drawPath(
      Path()
        ..moveTo(cx - 4, zeroY)
        ..lineTo(cx + 4, zeroY)
        ..lineTo(cx, zeroY + 7)
        ..close(),
      Paint()..color = Colors.white.withValues(alpha: 0.92),
    );

    if (active && clamped.abs() > 0.5) {
      final sweep = clamped * math.pi / 180;
      canvas.drawArc(
        Rect.fromCircle(center: Offset(cx, cy), radius: r - 14),
        sweep >= 0 ? -math.pi / 2 : -math.pi / 2 + sweep,
        sweep.abs(),
        false,
        Paint()
          ..color = leanColor.withValues(alpha: degraded ? 0.55 : 0.95)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
      // 随坡度移动的彩色指针。
      canvas.save();
      canvas.translate(cx, cy);
      canvas.rotate(clamped * math.pi / 180);
      canvas.drawPath(
        Path()
          ..moveTo(-4, -(r - 3))
          ..lineTo(4, -(r - 3))
          ..lineTo(0, -(r - 11))
          ..close(),
        Paint()..color = leanColor,
      );
      canvas.restore();
    }

    // 3. 固定机翼符号：不随天地旋转，是骑手判断倾角的基准。
    final wingPath = Path()
      ..moveTo(cx - r * 0.36, cy)
      ..lineTo(cx - r * 0.10, cy)
      ..moveTo(cx + r * 0.10, cy)
      ..lineTo(cx + r * 0.36, cy)
      ..moveTo(cx - r * 0.36, cy - r * 0.055)
      ..lineTo(cx - r * 0.36, cy + r * 0.055)
      ..moveTo(cx + r * 0.36, cy - r * 0.055)
      ..lineTo(cx + r * 0.36, cy + r * 0.055);
    final wingAlpha = active ? 0.98 : 0.48;
    canvas.drawPath(
      wingPath,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      wingPath,
      Paint()
        ..color = Colors.white.withValues(alpha: wingAlpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(
      Offset(cx, cy),
      r * 0.085,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4,
    );
    canvas.drawCircle(
      Offset(cx, cy),
      r * 0.085,
      Paint()
        ..color = Colors.white.withValues(alpha: wingAlpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    canvas.drawCircle(
      Offset(cx, cy),
      2.2,
      Paint()..color = Colors.white.withValues(alpha: wingAlpha),
    );

    // 4. 数字做进圆内：顶部胶囊读数，不再放在圆外。
    final pillY = cy - r * 0.58;
    final pillRect = Rect.fromCenter(
      center: Offset(cx, pillY),
      width: r * 1.18,
      height: r * 0.40,
    );
    final pillRRect = RRect.fromRectAndRadius(pillRect, Radius.circular(r * 0.20));
    canvas.drawRRect(pillRRect, Paint()..color = Colors.black.withValues(alpha: 0.74));
    canvas.drawRRect(
      pillRRect,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.30)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final reading = active
        ? '${clamped >= 0 ? '+' : '-'}${clamped.abs().toStringAsFixed(1)}°'
        : '未标定';
    _text(
      canvas,
      cx,
      pillY,
      reading,
      active ? r * 0.27 : r * 0.24,
      active ? leanColor : Colors.white70,
    );
    // 俯仰读数小胶囊：抬头 / 低头同时给方向和数值；未发生俯仰时让位给状态字。
    if (active && clampedPitch.abs() >= 0.5) {
      final pitchY = cy + r * 0.60;
      final pitchRect = Rect.fromCenter(
        center: Offset(cx, pitchY),
        width: r * 0.98,
        height: r * 0.30,
      );
      final pitchRRect = RRect.fromRectAndRadius(
        pitchRect,
        Radius.circular(r * 0.15),
      );
      canvas.drawRRect(
        pitchRRect,
        Paint()..color = Colors.black.withValues(alpha: 0.72),
      );
      canvas.drawRRect(
        pitchRRect,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.24)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
      final pitchText = clampedPitch > 0
          ? '抬头 ${clampedPitch.abs().toStringAsFixed(0)}°'
          : '低头 ${clampedPitch.abs().toStringAsFixed(0)}°';
      _text(
        canvas,
        cx,
        pitchY,
        pitchText,
        r * 0.17,
        degraded ? Colors.orange : Colors.white,
      );
    } else if (active && degraded) {
      _text(canvas, cx, cy + r * 0.64, '信号弱', r * 0.16, Colors.orange);
    }
  }

  void _text(Canvas canvas, double cx, double y, String t, double fs, Color c) {
    final tp = TextPainter(
      text: TextSpan(
        text: t,
        style: TextStyle(
          color: c,
          fontSize: fs,
          fontWeight: FontWeight.w700,
          height: 1.0,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(cx - tp.width / 2, y - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _LeanAttitudePainter old) =>
      old.lean != lean ||
      old.pitch != pitch ||
      old.active != active ||
      old.maxDeg != maxDeg ||
      old.maxPitchDeg != maxPitchDeg ||
      old.degraded != degraded;
}
