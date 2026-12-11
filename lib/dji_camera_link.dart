/// DJI Osmo Action 4/5/6 的 BLE 连接与遥控服务。
///
/// 只连接用户自己的相机，用于录像启停、电量和 WiFi 凭证读取。
/// 不实现 DJI SDK，不复制厂商实现；所有命令由 [dji_duml.dart] 构造。
///
/// 重要事实（来自实测协议资料）：
/// - BLE 服务 FFF0，写 FFF5（Write-Without-Response），通知 FFF4；
/// - App 级配对替代系统配对，07/45 写入后相机屏幕需点同意；
/// - BLE 只传控制，视频文件必须从相机 WiFi 下载；
/// - 相机不通过 BLE 推实时 IMU，djmd 只写在视频文件里。
library;

import 'dart:async';
import 'dart:typed_data';

import 'dji_duml.dart';
import 'native.dart';

const String djiBleServiceUuid = 'fff0';
const String djiBleWriteUuid = 'fff5';
const String djiBleNotifyUuid = 'fff4';

enum DjiLinkState {
  disconnected,
  connecting,
  pairing,
  awaitingApproval,
  connected,
  failed,
}

class DjiCameraStatus {
  final bool? recording;
  final int? recordSeconds;
  final int? batteryPercent;
  final int? freeMinutes;
  final String? model;
  final String? ssid;
  final String? password;

  const DjiCameraStatus({
    this.recording,
    this.recordSeconds,
    this.batteryPercent,
    this.freeMinutes,
    this.model,
    this.ssid,
    this.password,
  });

  DjiCameraStatus copyWith({
    bool? recording,
    int? recordSeconds,
    int? batteryPercent,
    int? freeMinutes,
    String? model,
    String? ssid,
    String? password,
  }) =>
      DjiCameraStatus(
        recording: recording ?? this.recording,
        recordSeconds: recordSeconds ?? this.recordSeconds,
        batteryPercent: batteryPercent ?? this.batteryPercent,
        freeMinutes: freeMinutes ?? this.freeMinutes,
        model: model ?? this.model,
        ssid: ssid ?? this.ssid,
        password: password ?? this.password,
      );
}

/// 广播名 / 服务 UUID / 厂商数据是否像 DJI 运动相机（纯函数，便于单测）。
///
/// DJI 遥控器模式的广播可能没有可读名字；可靠的识别依据是 FFF0 服务和
/// 厂商数据（0x08AA / 0xAA08 / 0xAAF7，型号字节 0x15/0x17/0x19/0x20）。
bool isDjiCameraAdvertisement(Map<String, dynamic> dev) {
  final uuids = ((dev['serviceUuids'] as List?) ?? [])
      .map((e) => e.toString().toLowerCase())
      .toList();
  if (uuids.any((u) => u.contains('fff0'))) return true;
  final mfg = dev['manufacturerData'];
  if (mfg is List) {
    for (final item in mfg) {
      if (item is! Map) continue;
      final id = item['companyId'];
      if (id is num &&
          (id.toInt() == 0x08AA ||
              id.toInt() == 0xAA08 ||
              id.toInt() == 0xAAF7)) {
        return true;
      }
      final data = item['data'];
      if (data is List &&
          data.isNotEmpty &&
          data.first is num &&
          const {0x15, 0x17, 0x19, 0x20}.contains(data.first.toInt()) &&
          !(id is num && id.toInt() != 0)) {
        return true;
      }
    }
  }
  final name = (dev['name'] ?? '').toString().toLowerCase();
  const names = ['dji', 'osmo', 'action 4', 'action 5', 'action4', 'action5',
    'xtraedgepro', 'nano'];
  return names.any(name.contains);
}

/// DJI 连接结果，带可读失败原因。
class DjiLinkResult {
  final bool ok;
  final String? error;
  const DjiLinkResult.ok() : ok = true, error = null;
  const DjiLinkResult.fail(this.error) : ok = false;
}

class DjiCameraLink {
  DjiCameraLink({this.onState, this.onStatus, this.onLog});

  void Function(DjiLinkState state)? onState;
  void Function(DjiCameraStatus status)? onStatus;
  void Function(String message)? onLog;

  DjiLinkState _state = DjiLinkState.disconnected;
  DjiCameraStatus _status = const DjiCameraStatus();
  StreamSubscription? _sub;
  String? _address;
  int _msgId = 0x1234;
  int _reqSeq = 0x1234;
  DumlFrame? _lastAck;

  DjiLinkState get state => _state;
  DjiCameraStatus get status => _status;
  String? get address => _address;

  void _setState(DjiLinkState s) {
    _state = s;
    onState?.call(s);
  }

  void _emitStatus(DjiCameraStatus s) {
    _status = s;
    onStatus?.call(s);
  }

  void _log(String m) => onLog?.call(m);

  int _nextMsgId() {
    _msgId = (_msgId + 1) & 0xffff;
    return _msgId;
  }

  /// 订阅原生 BLE 通知流。必须在 connect 前调用一次。
  void bindNotificationStream(Stream<dynamic> stream) {
    _sub?.cancel();
    _sub = stream.listen(_onNativeEvent);
  }

  void dispose() {
    _sub?.cancel();
    _sub = null;
  }

  void _onNativeEvent(dynamic e) {
    if (e is! Map) return;
    final type = e['type']?.toString();
    if (type == 'bleNotification') {
      final uuid = e['characteristicUuid']?.toString().toLowerCase() ?? '';
      if (!uuid.contains(djiBleNotifyUuid)) return;
      final raw = e['bytes'];
      if (raw is! List || raw.isEmpty) return;
      final bytes = Uint8List.fromList(raw.map((x) => (x as num).toInt()).toList());
      _onDumlBytes(bytes);
    } else if (type == 'disconnected' && _state != DjiLinkState.disconnected) {
      _setState(DjiLinkState.disconnected);
    }
  }

  /// 解析通知字节；支持一个通知里多帧、以及跨通知的分片。
  Uint8List _pending = Uint8List(0);

  void _onDumlBytes(Uint8List bytes) {
    final all = Uint8List.fromList([..._pending, ...bytes]);
    var pos = 0;
    while (pos < all.length) {
      // R-SDK 帧以 0xAA 开头，不是我们关心的 DUML，按单字节跳过。
      if (all[pos] != 0x55) {
        pos++;
        continue;
      }
      final frame = parseDumlFrame(Uint8List.sublistView(all, pos));
      if (frame == null) {
        // 可能是半帧，留到下一次通知拼接。
        _pending = Uint8List.sublistView(all, pos);
        return;
      }
      pos += frame.payload.length + 13;
      _handleFrame(frame);
    }
    _pending = Uint8List(0);
  }

  void _handleFrame(DumlFrame f) {
    if (f.isResponse &&
        f.sender == dumlCamera &&
        f.msgId == _reqSeq &&
        f.cmdSet == 0x02 &&
        f.cmdId == 0x02) {
      _lastAck = f;
      return;
    }

    // 配对状态：07/45 响应 00 01 = already paired，00 02 = 需屏幕确认。
    if (f.cmdSet == 0x07 && f.cmdId == 0x45 && f.isResponse) {
      if (f.payload.length >= 2 && f.payload[1] == 1) {
        _setState(DjiLinkState.connected);
        _log('相机已配对');
      } else if (f.payload.length >= 2 && f.payload[1] == 2) {
        _setState(DjiLinkState.awaitingApproval);
        _log('请在相机屏幕点击“同意”');
      } else if (f.payload.isNotEmpty) {
        _setState(DjiLinkState.failed);
        _log('配对被拒绝(code=${f.payload.last})');
      }
      return;
    }
    // 配对确认：07/46 以 request 形式到达，payload=01。
    // 必须回 ACK（flags=C0 payload=00），否则相机认为链路失效直接断开。
    if (f.cmdSet == 0x07 && f.cmdId == 0x46 && !f.isResponse) {
      _write(dumlPairApprovalAck(msgId: f.msgId)).catchError((_) {
        return <String, dynamic>{'ok': false};
      });
      _setState(DjiLinkState.connected);
      _log('配对确认完成');
      return;
    }
    // WiFi 凭证响应。
    if (f.cmdSet == 0x07 && f.cmdId == 0x07 && f.isResponse) {
      final s = parseDumlPackedString(f.payload);
      if (s != null) _emitStatus(_status.copyWith(ssid: s));
    } else if (f.cmdSet == 0x07 && f.cmdId == 0x0e && f.isResponse) {
      final s = parseDumlPackedString(f.payload);
      if (s != null) _emitStatus(_status.copyWith(password: s));
    }
    // 电量推送 0D/02 @20。
    if (f.cmdSet == 0x0d && f.cmdId == 0x02 && f.payload.length > 20) {
      final p = f.payload[20];
      if (p > 0 && p <= 100) _emitStatus(_status.copyWith(batteryPercent: p));
    }
    // 相机状态推送 02/80，bit7 = 录制中。
    if (f.cmdSet == 0x02 && f.cmdId == 0x80 && f.payload.isNotEmpty) {
      final recording = (f.payload[0] & 0x80) != 0;
      _emitStatus(_status.copyWith(recording: recording));
    }
    // DDS 推送（00/99 到 0x28）里按 topic 名识别。
    if (f.cmdSet == 0x00 && f.cmdId == 0x99 && f.payload.length > 16) {
      _parseDdsPush(f.payload);
    }
  }

  void _parseDdsPush(Uint8List p) {
    // topic 名一般在 payload 尾部以 ASCII 出现，字段紧随 topic 之后。
    final text = String.fromCharCodes(p.where((b) => b >= 32 && b < 127));
    if (text.contains('cam_status')) {
      // cam_status 的 flags 是 u16，payload 前两字节；bits3-4 录制。
      if (p.length >= 2) {
        final recording = ((p[0] >> 3) & 0x03) != 0;
        _emitStatus(_status.copyWith(recording: recording));
      }
    } else if (text.contains('cam_record_time') && p.length >= 2) {
      _emitStatus(_status.copyWith(recordSeconds: p[0] | (p[1] << 8)));
    } else if (text.contains('cam_storage') && p.length >= 18) {
      final freeMin = p[14] | (p[15] << 8) | (p[16] << 16);
      if (freeMin > 0 && freeMin < 100000) {
        _emitStatus(_status.copyWith(freeMinutes: freeMin));
      }
    }
  }

  Future<Map<String, dynamic>> _write(Uint8List frame) =>
      Native.writeBleCharacteristic(
        _address!,
        djiBleServiceUuid,
        djiBleWriteUuid,
        frame,
        withResponse: false,
      );

  Future<DjiLinkResult> connect(String address) async {
    try {
      _address = address;
      _setState(DjiLinkState.connecting);
      await Native.setBleAutoReconnect(false);
      await Native.connectBle(address, requestBond: false);
      // 等服务发现完成，Dart 侧订阅才能找到特征（原生会发 servicesDiscovered）。
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final sub = await Native.subscribeBleCharacteristic(
        address,
        djiBleServiceUuid,
        djiBleNotifyUuid,
      );
      if (sub['ok'] != true) {
        _setState(DjiLinkState.failed);
        return DjiLinkResult.fail(sub['error']?.toString() ?? 'notify_subscribe_failed');
      }
      // 先写 fff4 [01 00] 打开通知/配对窗口，再发会话唤醒帧。
      final arm = await Native.writeBleCharacteristic(
        address,
        djiBleServiceUuid,
        'fff4',
        [0x01, 0x00],
        withResponse: true,
      );
      if (arm['ok'] != true) {
        _setState(DjiLinkState.failed);
        return DjiLinkResult.fail(arm['error']?.toString() ?? 'pair_arm_failed');
      }
      // Mimo 抓包：配对前先发 00/2B `04 00` 唤醒，睡眠相机才响应 07/45。
      await _write(dumlSessionWake());
      await Future<void>.delayed(const Duration(milliseconds: 150));
      _setState(DjiLinkState.pairing);
      // identifier 必须固定且被相机认可：用 dji-remote/osmosis 通用 blob，
      // 相机按此 key 记住授权；换成自有短字符串会被当成新 App 反复要确认。
      const identifier = '284ae5b8d76b3375a04a6417ad71bea3';
      final r = await _write(dumlSetPairingPin(identifier, msgId: _nextMsgId()));
      if (r['ok'] != true) {
        _setState(DjiLinkState.failed);
        return DjiLinkResult.fail(r['error']?.toString() ?? 'pair_write_failed');
      }
      // 已配对时相机会立刻回 00 01；首次需用户在屏幕同意，给 20s 窗口。
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (DateTime.now().isBefore(deadline)) {
        if (_state == DjiLinkState.connected ||
            _state == DjiLinkState.awaitingApproval) {
          return DjiLinkResult.ok();
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      _setState(DjiLinkState.failed);
      return const DjiLinkResult.fail('pairing_timeout');
    } catch (e) {
      _setState(DjiLinkState.failed);
      return DjiLinkResult.fail(e.toString());
    }
  }

  /// 等待用户在相机屏幕点同意，最多 [timeout]。
  Future<bool> waitApproval({Duration timeout = const Duration(seconds: 60)}) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (_state == DjiLinkState.connected) return true;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return false;
  }

  /// 录像控制：1=开始，0=停止。等待同 seq 的 0xC0 ACK，ACK 只表示收到。
  Future<DjiLinkResult> record(int action) async {
    if (_state != DjiLinkState.connected) {
      return const DjiLinkResult.fail('not_connected');
    }
    _lastAck = null;
    _reqSeq = _nextMsgId();
    final r = await _write(dumlRecordControl(action, msgId: _reqSeq));
    if (r['ok'] != true) {
      return DjiLinkResult.fail(r['error']?.toString() ?? 'write_failed');
    }
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (DateTime.now().isBefore(deadline) && _lastAck == null) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final ack = _lastAck;
    if (ack == null) return const DjiLinkResult.fail('ack_timeout');
    if (ack.payload.isEmpty || ack.payload.first != 0) {
      return DjiLinkResult.fail('camera_rejected_${ack.payload.first}');
    }
    return const DjiLinkResult.ok();
  }

  Future<void> disconnect() async {
    _setState(DjiLinkState.disconnected);
    _pending = Uint8List(0);
    await Native.disconnectBle();
  }

  /// 请求相机 WiFi 凭证（配对成功后）。两条查询间隔 500ms，避免丢包。
  Future<DjiLinkResult> requestWifiCredentials() async {
    if (_state != DjiLinkState.connected) {
      return const DjiLinkResult.fail('not_connected');
    }
    var r = await _write(dumlGetWifiSsid(msgId: _nextMsgId()));
    if (r['ok'] != true) return const DjiLinkResult.fail('ssid_query_failed');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    r = await _write(dumlGetWifiPassword(msgId: _nextMsgId()));
    if (r['ok'] != true) return const DjiLinkResult.fail('password_query_failed');
    return const DjiLinkResult.ok();
  }
}
