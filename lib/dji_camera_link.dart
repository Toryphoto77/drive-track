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

/// 把原生/Dart 的失败码翻成可执行的中英文提示（纯函数，便于单测）。
///
/// 真实用户看到的应该是一句「该怎么做」，而不是 `write_call_failed`
/// 这种底层返回码；原始码附带在括号里，便于反馈时定位。
({String zh, String en}) djiLinkErrorHint(String? raw) {
  final code = (raw ?? '').toLowerCase();
  bool has(String k) => code.contains(k);

  if (has('characteristic_not_writable') || has('write_call_failed')) {
    return (
      zh: '相机拒绝写入遥控指令。请把相机切到「遥控器」模式，并先在手机上彻底关闭 DJI Mimo，再重试',
      en: 'The camera rejected the remote command. Switch it to Remote mode, fully close DJI Mimo, then retry',
    );
  }
  if (has('write_too_long')) {
    return (
      zh: '数据包超过蓝牙单包上限，请重连相机后再试',
      en: 'Packet exceeds the BLE MTU; reconnect the camera and retry',
    );
  }
  if (has('characteristic_not_found')) {
    return (
      zh: '没找到相机的遥控服务，可能仍被其他手机或遥控器占用。请断开其他连接后重试',
      en: 'Camera remote service not found; it may still be in use by another phone or remote. Disconnect others and retry',
    );
  }
  if (has('notify_subscribe_failed')) {
    return (
      zh: '订阅相机通知失败，请先关闭 DJI Mimo 抢占的连接后重试',
      en: 'Failed to subscribe to camera notifications; close DJI Mimo first and retry',
    );
  }
  if (has('pairing_timeout')) {
    return (
      zh: '等不到相机配对响应。请确认相机在「遥控器」模式、屏幕亮着，然后重试',
      en: 'No pairing response from the camera. Make sure it is in Remote mode with the screen on, then retry',
    );
  }
  if (has('write_busy')) {
    return (
      zh: '相机正在处理上一条指令，稍等一秒再重试',
      en: 'The camera is still handling the previous command; wait a second and retry',
    );
  }
  if (has('not_connected')) {
    return (
      zh: '蓝牙链路已断开，请重新连接相机',
      en: 'BLE link dropped; reconnect the camera',
    );
  }
  if (has('gatt_status_') || has('disconnected')) {
    return (
      zh: '蓝牙连接被相机中断（空闲会自动断开），请在相机旁重试',
      en: 'The camera dropped the BLE link (it disconnects when idle); retry next to the camera',
    );
  }
  return (
    zh: '连接失败，请确认相机已开机且蓝牙未被其他设备占用',
    en: 'Connection failed; check the camera is on and not paired to another device',
  );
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

  /// 协商到的 ATT MTU（原生回调更新）。默认 23；DJI 请求 517。
  int _lastMtu = 23;

  DjiLinkState get state => _state;
  DjiCameraStatus get status => _status;
  String? get address => _address;
  int get mtu => _lastMtu;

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
    // 只认相机通道的 MTU：主 gatt（遥测硬件）协商出的数值与本链路无关，
    // 混着用会让分片尺寸算错。
    if (type == 'cameraMtu') {
      final v = e['value'];
      if (v is num && v > 0) _lastMtu = v.toInt();
      return;
    }
    if (type == 'bleNotification') {
      final uuid = e['characteristicUuid']?.toString().toLowerCase() ?? '';
      // 通知不一定只落在 fff4：部分机型（如 Pocket 3 之外的型号）走 fff5，
      // 只认 fff4 会把 07/45 配对响应整个丢掉，表现为「一直等不到回应」。
      if (!uuid.contains(djiBleNotifyUuid) &&
          !uuid.contains(djiBleWriteUuid)) {
        return;
      }
      final raw = e['bytes'];
      if (raw is! List || raw.isEmpty) return;
      final bytes = Uint8List.fromList(raw.map((x) => (x as num).toInt()).toList());
      _onDumlBytes(bytes);
    } else if ((type == 'cameraDisconnected' || type == 'disconnected') &&
        _state != DjiLinkState.disconnected) {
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

  /// DUML 帧无回执写（走**相机专用** GATT 通道，绝不碰主 gatt）。
  /// fff4 在绝大多数相机上只有 WRITE_NO_RESPONSE 属性；原生层按本通道
  /// 协商到的 MTU 自动分片，所以 51 字节配对帧在 MTU 23 下也能发出去。
  Future<Map<String, dynamic>> _write(Uint8List frame) =>
      Native.writeCameraBleCharacteristic(
        djiBleServiceUuid,
        djiBleWriteUuid,
        frame,
        withResponse: false,
      );

  Future<DjiLinkResult> connect(String address) async {
    try {
      _address = address;
      _lastMtu = 23;
      _setState(DjiLinkState.connecting);
      // v1.9.0-test18：走独立相机通道。以前走 connectBle（主 gatt），
      // 相机和遥测硬件抢同一个连接槽 —— 连上相机后再连 GPS，connectBle 里
      // 的 gatt?.close() 直接把相机断掉。相机通道与主 gatt 完全隔离，
      // 两条链路可以真正并存；也不再调 setBleAutoReconnect(false)（那是
      // 全局开关，会把遥测硬件的断线重连一起关掉）。
      final conn = await Native.connectCameraBle(address, mtu: 517);
      if (conn['ok'] != true) {
        _setState(DjiLinkState.failed);
        return DjiLinkResult.fail(conn['error']?.toString() ?? 'connect_failed');
      }
      // 等服务发现完成 + MTU 协商（517）。DUML 配对帧 51 字节，MTU 仍是
      // 23 时一次写放不下，必须等到协商结果（失败也会走到超时）。
      await _waitMtu(const Duration(milliseconds: 1200));
      final sub = await Native.subscribeCameraBleCharacteristic(
        djiBleServiceUuid,
        djiBleNotifyUuid,
      );
      if (sub['ok'] != true) {
        _setState(DjiLinkState.failed);
        return DjiLinkResult.fail(sub['error']?.toString() ?? 'notify_subscribe_failed');
      }
      // 通知也可能从 fff5 来，顺手订阅；失败不影响主链路。
      try {
        await Native.subscribeCameraBleCharacteristic(
          djiBleServiceUuid,
          djiBleWriteUuid,
        );
      } catch (_) {
        // 特征不存在（部分固件只有 fff4 通知）时忽略。
      }
      // fff4 在绝大多数相机上只有 WRITE_NO_RESPONSE 属性：先按无回执写。
      // 真失败（不可写/未连接）再试带回执；两次都失败也不中断——配对实际
      // 走 fff5，arm 只是把相机的配对窗口打开。
      var arm = await Native.writeCameraBleCharacteristic(
        djiBleServiceUuid,
        djiBleNotifyUuid,
        [0x01, 0x00],
        withResponse: false,
      );
      if (arm['ok'] != true) {
        arm = await Native.writeCameraBleCharacteristic(
          djiBleServiceUuid,
          djiBleNotifyUuid,
          [0x01, 0x00],
          withResponse: true,
        );
      }
      if (arm['ok'] != true) {
        _log('arm 写入失败（${arm['error'] ?? 'unknown'}），继续尝试配对');
      }
      // Mimo 抓包：配对前先发 00/2B `04 00` 唤醒，睡眠相机才响应 07/45。
      await _write(dumlSessionWake());
      await Future<void>.delayed(const Duration(milliseconds: 150));
      _setState(DjiLinkState.pairing);
      // identifier 必须固定且被相机认可：用 dji-remote/osmosis 通用 blob，
      // 相机按此 key 记住授权；换成自有短字符串会被当成新 App 反复要确认。
      const identifier = '284ae5b8d76b3375a04a6417ad71bea3';
      // fff5 是无回执写，首帧可能丢；协议要求同 identifier 重发。每 600ms
      // 重发一次、最多 3 次，比「写一次等 20 秒」可靠得多。
      final pinMsgId = _nextMsgId();
      var sent = 0;
      String? lastError;
      // 已配对时相机会立刻回 00 01；首次需用户在屏幕同意，给 20s 窗口。
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (DateTime.now().isBefore(deadline)) {
        if (_state == DjiLinkState.connected ||
            _state == DjiLinkState.awaitingApproval) {
          return DjiLinkResult.ok();
        }
        if (sent < 3) {
          final r = await _write(dumlSetPairingPin(identifier, msgId: pinMsgId));
          sent++;
          if (r['ok'] != true) {
            lastError = r['error']?.toString();
            if (sent >= 3) {
              _setState(DjiLinkState.failed);
              return DjiLinkResult.fail(lastError ?? 'pair_write_failed');
            }
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
      _setState(DjiLinkState.failed);
      return DjiLinkResult.fail(
        lastError == null ? 'pairing_timeout' : 'pairing_timeout:$lastError',
      );
    } catch (e) {
      _setState(DjiLinkState.failed);
      return DjiLinkResult.fail(e.toString());
    }
  }

  /// 等 MTU 协商结果（最多 [timeout]）；设备不支持大 MTU 时到点即返回。
  Future<void> _waitMtu(Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline) && _lastMtu < 100) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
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
    // 只断相机通道：以前调 disconnectBle() 会把主 gatt（遥测硬件）一起断掉。
    await Native.disconnectCameraBle();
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
