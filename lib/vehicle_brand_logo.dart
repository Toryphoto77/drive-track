import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'vehicle_catalog.dart';

/// 本地真实品牌车标。资源随包内置，离线可用；旧档案匹配不到品牌时
/// 只回退通用车辆图标，不再用品牌首字冒充车标。
class VehicleBrandLogo extends StatelessWidget {
  final String? brand;
  final double size;
  final bool showBackground;

  const VehicleBrandLogo({
    super.key,
    required this.brand,
    this.size = 40,
    this.showBackground = true,
  });

  @override
  Widget build(BuildContext context) {
    final info = vehicleBrandByName(brand);
    final asset = info?.logoAsset;
    // 真机上车标看起来偏下：Container 给了固定 width/height 但没给
    // alignment，子件在紧约束里会按左上/基线落位，SVG 自身留白又放大了
    // 视觉偏差。这里显式 Center + Alignment.center，让图形在圆形底上
    // 真正几何居中，缩放也只由 fit.contain 控制。
    final child = Center(
      child: asset == null
          ? Icon(
              Icons.directions_car_outlined,
              size: size * 0.56,
              color: Colors.white54,
            )
          : Padding(
              padding: EdgeInsets.all(size * 0.13),
              child: SvgPicture.asset(
                asset,
                fit: BoxFit.contain,
                alignment: Alignment.center,
                placeholderBuilder: (_) => const SizedBox.expand(),
                errorBuilder: (_, _, _) => Icon(
                  Icons.directions_car_outlined,
                  size: size * 0.56,
                  color: Colors.white54,
                ),
              ),
            ),
    );
    if (!showBackground)
      return SizedBox(width: size, height: size, child: child);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: asset == null
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.black,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}
