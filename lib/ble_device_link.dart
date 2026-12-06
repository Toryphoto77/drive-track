import 'dart:async';
import 'dart:convert';

import 'blediy_gps.dart';
import 'native.dart';

/// 一帧 BLE 写操作：返回 false 表示手机侧没有成功排出。
typedef BleWriteWriter = Future<bool> Function(
  String address,
  String serviceUuid,
  String characteristicUuid,
  List<int> bytes,
  bool withResponse,
);

/// App ↔ 自研硬件的 BLE 私有协议通道。
///
/// 设备在 NUS 上逐行推送 JSON；带 `id` 的行是命令响应，按 id 找回
/// 等待中的请求。所有设备管理命令（状态 / 圈速 / GNSS 频率 / 关机 /
/// SD 回传 / OTA）都走这里，手机全程留在 4G/5G，不连任何热点。
abstract class DeviceBleChannel {
  /// 发一条命令并等待同 id 的响应；超时或未连接返回 null。
  Future<Map<String, dynamic>?> request(
    Map<String, dynamic> command, {
    Duration timeout = const Duration(seconds: 5),
  });

  /// 写原始字节（OTA 固件块），失败抛异常。
  Future<void> writeRaw(List<int> bytes);
}

class BleDeviceLink implements DeviceBleChannel {
  BleDeviceLink({
    this.address,
    this.serviceUuid = nordicUartServiceUuid,
    this.rxUuid = nordicUartRxUuid,
    BleWriteWriter? writer,
  }) : _writer = writer;

  /// 全局单例：主界面收到 BLE 通知后统一喂给 [handleLine]，
  /// 各页面只发请求、不各自抢订阅。
  static final BleDeviceLink instance = BleDeviceLink();

  /// 当前已连接设备的 BLE 地址；未连接为 null。
  String? address;

  final String serviceUuid;
  final String rxUuid;
  final BleWriteWriter? _writer;

  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};

  int _nextId = 1;
  Future<void> _writeQueue = Future<void>.value();

  /// 最近一次请求失败的原因（设备页直接展示，便于现场定位）。
  String? lastError;

  /// 设备主动推送的事件（OTA 进度 / 错误等）。
  Stream<Map<String, dynamic>> get events => _events.stream;

  /// 主界面把每一行私有协议 JSON 交给这里。
  ///
  /// 只为带 `id` 的行做解析：25 Hz 的 gps 帧没有 id，直接跳过，
  /// 避免每帧都跑一次 jsonDecode。
  void handleLine(String line) {
    if (!line.contains('"id"')) return;
    Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (decoded is! Map) return;
    final message = Map<String, dynamic>.from(decoded);
    // sess/sum 是设备主动推送的会话事件。0.7.16 及更早固件把会话序号写在
    // `id` 里，数值会和命令请求 id 撞号，误把 start/stop 的 Future 用错包
    // 完成；固件已改为 `sid`，这里再兜一层，两种版本都只当事件丢弃。
    final type = message['t']?.toString();
    if (type == 'sess' || type == 'sum') {
      if (!_events.isClosed) _events.add(message);
      return;
    }
    final id = message['id'];
    if (id is num) {
      final completer = _pending.remove(id.toInt());
      if (completer != null && !completer.isCompleted) {
        completer.complete(message);
      }
    }
    if (!_events.isClosed) _events.add(message);
  }

  @override
  Future<Map<String, dynamic>?> request(
    Map<String, dynamic> command, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final addr = (address ?? '').trim();
    if (addr.isEmpty) {
      lastError = 'no_address';
      return null;
    }
    final id = _nextId++;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    try {
      final payload = utf8.encode(jsonEncode({...command, 'id': id}));
      final sent = await _write(addr, payload, withResponse: true);
      if (!sent) return null;
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      lastError = 'timeout';
      return null;
    } finally {
      _pending.remove(id);
    }
  }

  @override
  Future<void> writeRaw(List<int> bytes) async {
    final addr = (address ?? '').trim();
    if (addr.isEmpty) {
      throw StateError('设备蓝牙未连接');
    }
    final ok = await _write(addr, bytes, withResponse: true);
    if (!ok) {
      final reason = lastError?.trim();
      throw StateError(
        '固件数据写入失败${reason != null && reason.isNotEmpty ? '（$reason）' : ''}',
      );
    }
  }

  /// 串行化所有写入：Android 的 GATT 队列容量有限，并发写入会被丢弃。
  Future<bool> _write(
    String addr,
    List<int> bytes, {
    required bool withResponse,
  }) {
    final completer = Completer<bool>();
    _writeQueue = _writeQueue.then((_) async {
      try {
        final writer = _writer ?? _nativeWriter;
        final ok = await writer(addr, serviceUuid, rxUuid, bytes, withResponse);
        if (!completer.isCompleted) completer.complete(ok);
      } catch (e) {
        final msg = e.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
        lastError =
            'write_exception: ${msg.length > 90 ? msg.substring(0, 90) : msg}';
        if (!completer.isCompleted) completer.complete(false);
      }
    });
    return completer.future;
  }

  Future<bool> _nativeWriter(
    String address,
    String serviceUuid,
    String characteristicUuid,
    List<int> bytes,
    bool withResponse,
  ) async {
    final result = await Native.writeBleCharacteristic(
      address,
      serviceUuid,
      characteristicUuid,
      bytes,
      withResponse: withResponse,
    );
    final ok = result['ok'] == true;
    lastError = ok ? null : (result['error']?.toString() ?? 'write_failed');
    return ok;
  }

  void close() {
    _pending.clear();
    _events.close();
  }
}
