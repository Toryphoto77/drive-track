import 'package:flutter/material.dart';

import 'vehicle_profile.dart';

/// 车库里的车辆静态剪影：按车型画侧视轮廓。
/// - 汽车：保时捷 911 风格的低矮溜背跑车剪影；
/// - 摩托：雅马哈 R1 / 杜卡迪 V4 风格的仿赛摩托剪影。
/// 纯 CustomPaint 矢量绘制，无图片资源，轮廓为示意剪影而非品牌授权素材。
class VehicleShowcaseArt extends StatelessWidget {
  final VehicleMode mode;
  final Color accent;
  final double width;
  final double height;

  const VehicleShowcaseArt({
    super.key,
    required this.mode,
    required this.accent,
    this.width = 132,
    this.height = 72,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _VehicleSilhouettePainter(mode: mode, accent: accent),
      ),
    );
  }
}

class _VehicleSilhouettePainter extends CustomPainter {
  final VehicleMode mode;
  final Color accent;

  const _VehicleSilhouettePainter({required this.mode, required this.accent});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // 底板 + 地面投影。
    final bg = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(12),
    );
    canvas.drawRRect(
      bg,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [accent.withValues(alpha: 0.14), const Color(0xFF111318)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawOval(
      Rect.fromLTWH(w * 0.10, h * 0.80, w * 0.80, h * 0.10),
      Paint()..color = Colors.black.withValues(alpha: 0.45),
    );

    // 剪影统一用近黑的实色填充 + 主题色描边，轮廓在深色底上依然清晰。
    final bodyPaint = Paint()
      ..color = const Color(0xFF08090B)
      ..style = PaintingStyle.fill;
    final edgePaint = Paint()
      ..color = accent.withValues(alpha: 0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeJoin = StrokeJoin.round;

    if (mode == VehicleMode.moto) {
      _drawMoto(canvas, w, h, bodyPaint, edgePaint);
    } else {
      _drawCar(canvas, w, h, bodyPaint, edgePaint);
    }
  }

  void _wheel(Canvas canvas, Offset c, double r, Color accent) {
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = const Color(0xFF050506)
        ..style = PaintingStyle.fill,
    );
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = accent.withValues(alpha: 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
    canvas.drawCircle(c, r * 0.38, Paint()..color = const Color(0xFF3A3E45));
  }

  /// 保时捷 911 风格：圆润车头 + 溜背车顶 + 短尾，低矮跑车比例。
  void _drawCar(Canvas canvas, double w, double h, Paint body, Paint edge) {
    final path = Path()
      ..moveTo(0.05 * w, 0.60 * h) // 车头下沿
      ..quadraticBezierTo(0.04 * w, 0.50 * h, 0.12 * w, 0.47 * h) // 圆车头
      ..lineTo(0.24 * w, 0.45 * h) // 前盖
      ..quadraticBezierTo(0.33 * w, 0.44 * h, 0.40 * w, 0.32 * h) // 前风挡
      ..quadraticBezierTo(0.45 * w, 0.26 * h, 0.55 * w, 0.26 * h) // 车顶
      ..quadraticBezierTo(0.64 * w, 0.26 * h, 0.70 * w, 0.34 * h) // 溜背
      ..quadraticBezierTo(0.78 * w, 0.42 * h, 0.90 * w, 0.44 * h) // 后盖
      ..quadraticBezierTo(0.97 * w, 0.45 * h, 0.97 * w, 0.54 * h) // 车尾
      ..lineTo(0.95 * w, 0.63 * h)
      ..lineTo(0.05 * w, 0.63 * h)
      ..close();
    canvas.drawPath(path, body);
    canvas.drawPath(path, edge);

    // 侧窗（主题色低透明玻璃）。
    final glass = Paint()..color = accent.withValues(alpha: 0.28);
    final win = Path()
      ..moveTo(0.41 * w, 0.44 * h)
      ..quadraticBezierTo(0.46 * w, 0.30 * h, 0.55 * w, 0.30 * h)
      ..quadraticBezierTo(0.62 * w, 0.30 * h, 0.67 * w, 0.39 * h)
      ..lineTo(0.41 * w, 0.44 * h)
      ..close();
    canvas.drawPath(win, glass);

    // 轮拱：让剪影有 911 的后宽体味道。
    _wheel(canvas, Offset(0.26 * w, 0.63 * h), h * 0.115, accent);
    _wheel(canvas, Offset(0.78 * w, 0.63 * h), h * 0.125, accent);
  }

  /// 雅马哈 R1 / 杜卡迪 V4 风格：全包整流罩 + 上扬尾部 + 分离式车座。
  void _drawMoto(Canvas canvas, double w, double h, Paint body, Paint edge) {
    final path = Path()
      ..moveTo(0.06 * w, 0.56 * h) // 前轮上方
      ..lineTo(0.16 * w, 0.50 * h) // 前唇
      ..quadraticBezierTo(0.20 * w, 0.36 * h, 0.32 * w, 0.34 * h) // 整流罩
      ..lineTo(0.52 * w, 0.33 * h) // 油箱
      ..quadraticBezierTo(0.58 * w, 0.30 * h, 0.66 * w, 0.30 * h) // 车座
      ..lineTo(0.78 * w, 0.26 * h) // 上扬尾部
      ..lineTo(0.90 * w, 0.28 * h) // 尾尖
      ..lineTo(0.86 * w, 0.40 * h) // 尾下
      ..lineTo(0.72 * w, 0.46 * h)
      ..lineTo(0.60 * w, 0.54 * h)
      ..lineTo(0.30 * w, 0.58 * h)
      ..lineTo(0.06 * w, 0.62 * h)
      ..close();
    canvas.drawPath(path, body);
    canvas.drawPath(path, edge);

    // 风挡 + 单座尾：主题色点缀。
    final glass = Paint()..color = accent.withValues(alpha: 0.35);
    final screen = Path()
      ..moveTo(0.31 * w, 0.34 * h)
      ..lineTo(0.37 * w, 0.24 * h)
      ..lineTo(0.42 * w, 0.24 * h)
      ..lineTo(0.40 * w, 0.33 * h)
      ..close();
    canvas.drawPath(screen, glass);
    canvas.drawLine(
      Offset(0.66 * w, 0.30 * h),
      Offset(0.84 * w, 0.29 * h),
      Paint()
        ..color = accent.withValues(alpha: 0.6)
        ..strokeWidth = 2,
    );

    _wheel(canvas, Offset(0.20 * w, 0.63 * h), h * 0.135, accent);
    _wheel(canvas, Offset(0.80 * w, 0.63 * h), h * 0.135, accent);
  }

  @override
  bool shouldRepaint(covariant _VehicleSilhouettePainter oldDelegate) =>
      oldDelegate.mode != mode || oldDelegate.accent != accent;
}
