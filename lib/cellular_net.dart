import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

/// 蜂窝网络兜底拉取。
///
/// 手机连上设备热点（DriveTrack-*，无外网）后，系统默认网络会切到热点，
/// 地图瓦片 / 路网在国内就拉不到。这里通过原生通道
/// `drivetrack/net` 把单次请求绑到蜂窝网络（Network.openConnection），
/// 不影响设备 API（.x）继续走热点。
///
/// 任何失败（无蜂窝网络、飞行模式、原生异常）都返回 null，调用方按
/// 原来的离线/超时逻辑处理，不改变既有行为。
class CellularNet {
  CellularNet._();

  static const MethodChannel _ch = MethodChannel('drivetrack/net');
  static const String _ua = 'DriveTrack/1.8.5';

  /// 原生通道不存在（旧包 / 非 Android / 单元测试）时不再尝试。
  /// 测试环境没有原生实现，调用会挂起并留下 pending Timer，故直接禁用。
  static bool _unsupported = Platform.environment['FLUTTER_TEST'] == 'true';

  /// 失败后的冷却时间：避免每块瓦片都去原生试一遍。
  static DateTime? _coolDownUntil;

  static bool get _blocked =>
      _unsupported || (_coolDownUntil?.isAfter(DateTime.now()) ?? false);

  static void _coolDown([Duration d = const Duration(seconds: 20)]) {
    _coolDownUntil = DateTime.now().add(d);
  }

  /// 单次请求。返回 null 表示没有可用蜂窝网络或请求失败。
  static Future<CellularResponse?> request(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
    String? contentType,
    int timeoutMs = 8000,
  }) async {
    if (_blocked) return null;
    try {
      // 原生侧连接/读取各 timeoutMs，且可能先等蜂窝网络就绪（最多 5 秒），
      // Dart 侧因此多留 14 秒兜底，避免原生仍在连通时 Dart 先放弃。
      final r = await _ch
          .invokeMethod<Map<Object?, Object?>>('fetch', {
            'url': url,
            'method': method,
            'body': body,
            'contentType': contentType,
            'userAgent': headers['User-Agent'] ?? _ua,
            'timeoutMs': timeoutMs,
          })
          .timeout(Duration(milliseconds: timeoutMs + 14000));
      if (r == null) {
        // 当前没有可用的蜂窝网络（移动数据关了/被系统休眠）。
        // 冷却短一些：用户打开移动数据后要能尽快重试成功。
        _coolDown(const Duration(seconds: 8));
        return null;
      }
      final status = (r['status'] as num?)?.toInt() ?? 0;
      final bytes = r['body'];
      final data = bytes is Uint8List
          ? bytes
          : bytes is List<int>
          ? Uint8List.fromList(bytes)
          : Uint8List(0);
      return CellularResponse(status, data);
    } on MissingPluginException {
      _unsupported = true;
      return null;
    } catch (_) {
      _coolDown();
      return null;
    }
  }

  /// 网络诊断（连热点时判断流量为何不可用）。失败返回 null。
  static Future<CellularStatus?> diagnose() async {
    if (_unsupported) return null;
    try {
      final r = await _ch
          .invokeMethod<Map<Object?, Object?>>('status')
          .timeout(const Duration(seconds: 3));
      if (r == null) return null;
      return CellularStatus(
        wifi: r['wifi'] == true,
        wifiInternet: r['wifiInternet'] == true,
        cellular: r['cellular'] == true,
        mobileData: r['mobileData'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// 拉取图片/瓦片字节；非 200 或失败返回 null。
  ///
  /// 加内存 LRU 缓存。同一瓦片（url 相同）30 秒内再次请求
  /// 直接返回缓存字节，不走网络。上限约 50MB / 1000 张瓦片，超了按 LRU
  /// 淘汰最早的。记录页实时刷时固定区域的瓦片反复被请求，缓存能直接省掉
  /// 大量网络 RTT 和蜂窝通道开销。
  static Future<Uint8List?> fetchBytes(
    String url, {
    Map<String, String> headers = const {},
    int timeoutMs = 8000,
  }) async {
    final cached = _TileCache.get(url);
    if (cached != null) return cached;
    final r = await request(url, headers: headers, timeoutMs: timeoutMs);
    if (r == null || r.status < 200 || r.status >= 300 || r.data.isEmpty) {
      return null;
    }
    _TileCache.put(url, r.data);
    return r.data;
  }
}

/// 全局瓦片内存缓存。LRU 策略，上限 50MB。
/// 30 秒 TTL 防止短时切换地图源时旧缓存短暂滞留。
class _TileCache {
  _TileCache._();
  static final _instance = _TileCache._();
  static _TileCache get _i => _instance;

  static const int _maxBytes = 50 * 1024 * 1024;
  static const Duration _ttl = Duration(seconds: 30);

  final _entries = <_TileEntry>[];
  final _byUrl = <String, _TileEntry>{};
  int _bytes = 0;

  static Uint8List? get(String url) {
    final e = _i._byUrl[url];
    if (e == null) return null;
    if (DateTime.now().difference(e.addedAt) > _ttl) {
      _i._remove(e);
      return null;
    }
    _i._entries.remove(e);
    _i._entries.add(e); // 移到末尾（最近使用）
    return e.bytes;
  }

  static void put(String url, Uint8List bytes) {
    if (_i._byUrl.containsKey(url)) return;
    final e = _TileEntry(url, bytes, DateTime.now());
    _i._byUrl[url] = e;
    _i._entries.add(e);
    _i._bytes += bytes.length;
    while (_i._bytes > _maxBytes && _i._entries.isNotEmpty) {
      _i._remove(_i._entries.first);
    }
  }

  void _remove(_TileEntry e) {
    _entries.remove(e);
    _byUrl.remove(e.url);
    _bytes -= e.bytes.length;
  }
}

class _TileEntry {
  final String url;
  final Uint8List bytes;
  final DateTime addedAt;
  _TileEntry(this.url, this.bytes, this.addedAt);
}

class CellularResponse {
  final int status;
  final Uint8List data;
  const CellularResponse(this.status, this.data);

  String get text => utf8.decode(data, allowMalformed: true);
}

/// 网络诊断快照（连设备热点时用于给出可操作提示）。
class CellularStatus {
  final bool wifi;
  final bool wifiInternet;
  final bool cellular;
  final bool mobileData;

  const CellularStatus({
    required this.wifi,
    required this.wifiInternet,
    required this.cellular,
    required this.mobileData,
  });
}
