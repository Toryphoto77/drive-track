/// 通用内存列表缓存（v1.9.0-test11），用于行程索引等"高频读、低频写"场景。
///
/// 只做一件事：把最近一次读到的列表留在内存，后续读直接命中，
/// 避免反复读磁盘 + 全量反序列化。项目里 loadIndex 被调用 15+ 处，
/// 这是列表刷新卡顿的主要来源之一。
///
/// 关键点：
/// - [read] 返回**副本**。调用方有 removeWhere/insert 等原地修改，
///   若直接暴露内部列表会污染缓存，进而在下一次写盘前读到脏数据。
/// - [write] 更新缓存时同样存副本。
/// - 目录/key 变化（换用户/换数据目录）时视为未命中，自动重新加载。
/// - [fingerprint] 是源文件的内容指纹（如 size|mtime）。文件被外部改动
///   时指纹变化，缓存自动失效——保证 self-heal 逻辑不被缓存遮蔽。
library;

class IndexCache<T> {
  List<T>? _entries;
  String _key = '';
  String _fingerprint = '';

  /// 命中缓存返回副本；key 或指纹不符、未命中时返回 null 让调用方重读。
  List<T>? read(String key, [String fingerprint = '']) {
    if (_entries == null || key != _key || fingerprint != _fingerprint) {
      return null;
    }
    return List<T>.of(_entries!);
  }

  /// 写盘成功后调用：把最新列表存进缓存（存副本）并记录文件指纹。
  void write(String key, List<T> entries, [String fingerprint = '']) {
    _key = key;
    _fingerprint = fingerprint;
    _entries = List<T>.of(entries);
  }

  /// 需要强制重读时清空。
  void invalidate() {
    _entries = null;
    _key = '';
    _fingerprint = '';
  }

  /// 测试用：当前缓存条目数（null = 未缓存）。
  int? get debugCount => _entries?.length;
}
