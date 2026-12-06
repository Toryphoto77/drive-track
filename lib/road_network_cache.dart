/// 路网请求的区域缓存与节流。
///
/// 贴路与隧道补段都会请求周边路网；25Hz 定位时如果每个点都发请求，
/// 网络与主线程都会被拖垮。这里做三件事：
/// 1. 同一区域（[radiusM] 内、[ttlMs] 内）直接命中缓存；
/// 2. 两次真实请求之间至少间隔 [minIntervalMs]（节流）；
/// 3. 失败退避 [failureBackoffMs]，失败期间不反复打网络。
///
/// 只包 fetcher，不关心数据来源；返回 null 表示本次没有可用数据。
library;

import 'dart:async';

import 'models.dart';

typedef RoadWayFetcher = Future<List<List<(double, double)>>?> Function(
  double lat,
  double lon,
);

class RoadNetworkCache<T> {
  final double radiusM;
  final int ttlMs;
  final int minIntervalMs;
  final int failureBackoffMs;
  int Function() nowProvider;

  List<T>? _ways;
  double? _cacheLat;
  double? _cacheLon;
  int _fetchedAtMs = 0;
  int _lastAttemptMs = 0;
  int _failedAtMs = 0;
  bool _inFlight = false;

  RoadNetworkCache({
    this.radiusM = 400,
    this.ttlMs = 180000,
    this.minIntervalMs = 1500,
    this.failureBackoffMs = 20000,
    this.nowProvider = _defaultNow,
  });

  static int _defaultNow() => DateTime.now().millisecondsSinceEpoch;

  bool get hasData => _ways != null && _ways!.isNotEmpty;

  /// 当前缓存是否仍覆盖该点且未过期。
  bool covers(double lat, double lon, int nowMs) {
    final cLat = _cacheLat;
    final cLon = _cacheLon;
    if (cLat == null || cLon == null) return false;
    if (nowMs - _fetchedAtMs > ttlMs) return false;
    return haversineM(lat, lon, cLat, cLon) <= radiusM;
  }

  /// 读取周边路网：命中缓存直接返回；否则按节流/退避规则拉一次。
  /// 在途请求合并（直接返回上一次缓存，避免并发打网络）。
  Future<List<T>?> fetch(
    double lat,
    double lon,
    Future<List<T>?> Function(double lat, double lon) fetcher,
  ) async {
    final now = nowProvider();
    if (covers(lat, lon, now) && hasData) return _ways;
    if (_inFlight) return _ways;
    if (_lastAttemptMs > 0 && now - _lastAttemptMs < minIntervalMs) {
      return _ways;
    }
    if (_failedAtMs > 0 && now - _failedAtMs < failureBackoffMs) {
      return _ways;
    }
    _inFlight = true;
    _lastAttemptMs = now;
    try {
      final ways = await fetcher(lat, lon);
      if (ways != null && ways.isNotEmpty) {
        _ways = ways;
        _cacheLat = lat;
        _cacheLon = lon;
        _fetchedAtMs = nowProvider();
        _failedAtMs = 0;
      } else {
        _failedAtMs = nowProvider();
      }
      return _ways;
    } catch (_) {
      _failedAtMs = nowProvider();
      return _ways;
    } finally {
      _inFlight = false;
    }
  }

  /// 同步读取当前缓存（贴路用，绝不触发网络）。
  List<T>? get current => _ways;

  void reset() {
    _ways = null;
    _cacheLat = null;
    _cacheLon = null;
    _fetchedAtMs = 0;
    _lastAttemptMs = 0;
    _failedAtMs = 0;
  }
}
