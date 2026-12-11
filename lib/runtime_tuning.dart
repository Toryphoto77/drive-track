/// 运行时性能调参（可用空间换流畅，不影响 APK 体积）。
///
/// 背景：Flutter 默认 ImageCache 只留 1000 张图 / 100MB。本项目赛道缩略图、
/// 车标、头像、地图图标较多，且详情页/资源页频繁来回切换；默认上限偏小会
/// 反复淘汰后重新解码，造成滚动掉帧。这里按"包大无所谓、要流畅"的取向
/// 放宽上限，让已解码位图尽量常驻。
library;

import 'package:flutter/painting.dart' show ImageCache;

/// 图片缓存条目数上限。默认 1000；放宽到 6000 覆盖 2000+ 赛道缩略图 + 头像。
const int kImageCacheMaxObjects = 6000;

/// 图片缓存字节上限。默认 100MB；放宽到 512MB。
/// 与 Android 端 largeHeap（v1.9.0-test11 开启）配套，避免大堆空着不用。
const int kImageCacheMaxBytes = 512 * 1024 * 1024;

/// 把 [cache] 调整到项目设定值。返回是否实际改动（便于测试）。
///
/// 抽成纯函数（只依赖传入的 [ImageCache]）而非直接摸全局单例，方便单测
/// 用一个干净的 ImageCache 实例验证行为，不污染测试的全局缓存。
bool tuneImageCache(
  ImageCache cache, {
  int maxObjects = kImageCacheMaxObjects,
  int maxBytes = kImageCacheMaxBytes,
}) {
  final changed = cache.maximumSize != maxObjects ||
      cache.maximumSizeBytes != maxBytes;
  if (!changed) return false;
  cache.maximumSize = maxObjects;
  cache.maximumSizeBytes = maxBytes;
  return true;
}
