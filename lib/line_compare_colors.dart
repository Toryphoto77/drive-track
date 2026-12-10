/// 走线叠加配色：对比圈按圈号取模分配，理想线单独用金色。
///
/// 独立成文件供赛道分析页 / 进阶分析页 / 全屏走线视图共用，避免两页
/// 互相 import 造成循环依赖。青 / 粉 / 紫 / 橙 / 黄绿 / 蓝色相分散，
/// 叠加时彼此可分辨，且都不与理想圈金色撞色。
library;

import 'package:flutter/material.dart';

const List<Color> kCompareLineColors = <Color>[
  Color(0xFF22D3EE),
  Color(0xFFF472B6),
  Color(0xFFA78BFA),
  Color(0xFFFB923C),
  Color(0xFFA3E635),
  Color(0xFF60A5FA),
];

/// 理想线（参照圈走线）专用色：常驻显示，不参与对比圈配色轮转。
const Color kIdealLineColor = Color(0xFFFFD54F);

/// 第 [lapNumber] 圈的对比线颜色。圈号从 1 起，取模用正模避免负索引。
Color compareLineColor(int lapNumber) {
  final n = kCompareLineColors.length;
  return kCompareLineColors[((lapNumber - 1) % n + n) % n];
}
