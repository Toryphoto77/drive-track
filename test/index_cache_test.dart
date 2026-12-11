import 'package:drive_track/index_cache.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('IndexCache', () {
    test('未缓存时 read 返回 null', () {
      final cache = IndexCache<String>();
      expect(cache.read('/data'), isNull);
      expect(cache.debugCount, isNull);
    });

    test('write 后同 key 命中，返回与写入等长的列表', () {
      final cache = IndexCache<String>();
      cache.write('/data', ['a', 'b', 'c']);

      final got = cache.read('/data');
      expect(got, ['a', 'b', 'c']);
      expect(cache.debugCount, 3);
    });

    test('read 返回副本：调用方原地修改不污染缓存', () {
      final cache = IndexCache<String>();
      cache.write('/data', ['a', 'b', 'c']);

      final got = cache.read('/data')!;
      got.removeWhere((e) => e == 'b'); // 模拟调用方 removeWhere
      got.add('z');

      // 再次读取仍是原始三条，未被上面污染
      expect(cache.read('/data'), ['a', 'b', 'c']);
    });

    test('write 也存副本：写入后改动入参列表不影响缓存', () {
      final cache = IndexCache<String>();
      final source = ['a', 'b'];
      cache.write('/data', source);

      source.clear();

      expect(cache.read('/data'), ['a', 'b']);
    });

    test('key 变化时视为未命中（换目录/换用户）', () {
      final cache = IndexCache<String>();
      cache.write('/data/user1', ['a']);

      expect(cache.read('/data/user1'), ['a']);
      expect(cache.read('/data/user2'), isNull);
    });

    test('invalidate 后需重新加载', () {
      final cache = IndexCache<String>();
      cache.write('/data', ['a']);
      expect(cache.read('/data'), ['a']);

      cache.invalidate();
      expect(cache.read('/data'), isNull);
      expect(cache.debugCount, isNull);
    });
  });
}
