import 'package:flutter/material.dart';

/// 比赛方格旗图标：侧拉菜单「赛道库」入口专用。
///
/// Material Icons 没有 checkered_flag，故用 CustomPaint 画 24×24 矢量图：
/// 左侧旗杆 + 4×3 交错黑白格，深色格取主题色，与入口红字呼应。
class CheckeredFlagIcon extends StatelessWidget {
  final double size;
  final Color? darkCellColor;

  const CheckeredFlagIcon({super.key, this.size = 24, this.darkCellColor});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _CheckeredFlagPainter(
          darkCell: darkCellColor ?? Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

class _CheckeredFlagPainter extends CustomPainter {
  final Color darkCell;

  _CheckeredFlagPainter({required this.darkCell});

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;

    // 旗杆
    canvas.drawLine(
      Offset(s * 0.16, s * 0.10),
      Offset(s * 0.16, s * 0.92),
      Paint()
        ..color = Colors.white
        ..strokeWidth = s * 0.075
        ..strokeCap = StrokeCap.round,
    );

    // 旗面：4 列 × 3 行交错方格
    const rows = 3;
    const cols = 4;
    final cell = s * 0.17;
    final left = s * 0.23;
    final top = s * 0.15;
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        canvas.drawRect(
          Rect.fromLTWH(left + c * cell, top + r * cell, cell, cell),
          Paint()..color = (r + c).isEven ? Colors.white : darkCell,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CheckeredFlagPainter oldDelegate) =>
      oldDelegate.darkCell != darkCell;
}
