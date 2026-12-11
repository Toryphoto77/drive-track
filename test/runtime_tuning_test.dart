import 'package:flutter/painting.dart' show ImageCache;
import 'package:flutter_test/flutter_test.dart';
import 'package:drive_track/runtime_tuning.dart';

void main() {
  test('tuneImageCache 把上限设到项目设定值', () {
    final cache = ImageCache();
    expect(cache.maximumSize, isNot(kImageCacheMaxObjects));

    final changed = tuneImageCache(cache);

    expect(changed, isTrue);
    expect(cache.maximumSize, kImageCacheMaxObjects);
    expect(cache.maximumSizeBytes, kImageCacheMaxBytes);
  });

  test('tuneImageCache 已是目标值时返回 false 且不再写入', () {
    final cache = ImageCache();
    tuneImageCache(cache);

    final changed = tuneImageCache(cache);

    expect(changed, isFalse);
    expect(cache.maximumSize, kImageCacheMaxObjects);
  });

  test('tuneImageCache 支持自定义上限（便于未来分档）', () {
    final cache = ImageCache();
    tuneImageCache(cache, maxObjects: 123, maxBytes: 456);

    expect(cache.maximumSize, 123);
    expect(cache.maximumSizeBytes, 456);
  });

  test('扩容上限确实大于 Flutter 默认 1000 张/100MB', () {
    expect(kImageCacheMaxObjects, greaterThan(1000));
    expect(kImageCacheMaxBytes, greaterThan(100 * 1024 * 1024));
  });
}
