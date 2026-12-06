import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'native.dart';
import 'power_usage.dart';

/// 手机定位采样档位与实测频率。
///
/// 原生 `requestLocationUpdates` 的 minTime 只是“请求间隔”，手机 GNSS
/// 硬件实际输出多少不受 App 控制（有的只出 1Hz，有的可到 10/20/25Hz）。
/// 因此这里同时保存“请求档位”和“近 2 秒实测频率”，HUD 只显示实测值，
/// 绝不把请求档位冒充实际输出。
class LocationRateController extends ChangeNotifier {
  LocationRateController._();

  static final LocationRateController instance = LocationRateController._();

  /// 可选请求档位。1Hz 保留为省电档；10/20/25Hz 供赛道场景请求。
  static const List<int> options = <int>[1, 10, 20, 25];

  static const int defaultHz = 10;

  int _requestedHz = defaultHz;
  double _measuredHz = 0;
  bool _loaded = false;
  bool _notifyScheduled = false;
  final List<int> _fixAtMs = <int>[];
  File? _file;

  /// 停车自动降频状态：只在录制中由位置流驱动，手动档位有保护期。
  bool _parked = false;
  int _effectiveHz = defaultHz;

  int get requestedHz => _requestedHz;

  /// 当前实际请求给原生的频率（停车时可能低于 requestedHz）。
  int get effectiveHz => _effectiveHz;
  bool get parked => _parked;
  double get measuredHz => _measuredHz;
  bool get loaded => _loaded;

  Future<void> load() async {
    if (_loaded) return;
    try {
      final dir = await Native.getFilesDir();
      final f = File('$dir/location_rate.json');
      _file = f;
      if (await f.exists()) {
        final obj = jsonDecode(await f.readAsString());
        if (obj is Map) {
          final hz = (obj['requestedHz'] as num?)?.toInt();
          if (hz != null && options.contains(hz)) _requestedHz = hz;
        }
      }
    } catch (e) {
      debugPrint('LocationRateController.load failed: $e');
    }
    _loaded = true;
    _effectiveHz = _requestedHz;
    await _applyNativeRate();
    notifyListeners();
  }

  Future<void> setRequestedHz(int hz) async {
    if (!options.contains(hz) || hz == _requestedHz) return;
    _requestedHz = hz;
    // 手动选择 10/20/25Hz：保护 5 分钟不被停车降频覆盖。
    noteManualLocationRate(DateTime.now().millisecondsSinceEpoch);
    _effectiveHz = effectiveLocationHz(
      requestedHz: _requestedHz,
      parked: _parked,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    notifyListeners();
    await _applyNativeRate();
    try {
      await _file?.writeAsString(
        jsonEncode(<String, Object?>{'requestedHz': _requestedHz}),
      );
    } catch (e) {
      debugPrint('LocationRateController.save failed: $e');
    }
  }

  /// 停车降频：停车时实际请求 1Hz；恢复行驶后回到用户请求档位。
  /// 手动刚切过档位时由 [effectiveLocationHz] 保护，不覆盖用户选择。
  Future<void> setParked(bool parked) async {
    if (_parked == parked) return;
    _parked = parked;
    final now = DateTime.now().millisecondsSinceEpoch;
    final next = effectiveLocationHz(
      requestedHz: _requestedHz,
      parked: parked,
      nowMs: now,
    );
    if (next == _effectiveHz) {
      notifyListeners();
      return;
    }
    _effectiveHz = next;
    notifyListeners();
    await _applyNativeRate();
  }

  Future<void> _applyNativeRate() async {
    try {
      await Native.setLocationRateHz(_effectiveHz);
    } catch (e) {
      debugPrint('LocationRateController.apply failed: $e');
    }
  }

  /// 每次手机定位回调记一笔，用近 2 秒窗口算实测频率。
  void noteFix() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _fixAtMs.add(now);
    _fixAtMs.removeWhere((t) => now - t > 2000);
    if (_fixAtMs.length < 2) return;
    final span = _fixAtMs.last - _fixAtMs.first;
    if (span <= 0) return;
    final hz = (_fixAtMs.length - 1) * 1000.0 / span;
    if ((hz - _measuredHz).abs() < 0.05) return;
    _measuredHz = hz;
    // 频率变化不需要每个点都重建，合并到下一帧再通知。
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    Future<void>.microtask(() {
      _notifyScheduled = false;
      notifyListeners();
    });
  }
}
