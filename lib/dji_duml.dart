/// DJI DUML 帧协议（纯算法，只用于连接用户自己的相机）。
///
/// 用于 Osmo Action 4/5/6 的 BLE 控制通道：GATT 服务 FFF0，
/// 写特征 FFF5（Write-Without-Response），通知特征 FFF4。
///
/// 帧格式（SOF=0x55，与 dji-vcam 真实抓包 / osmosis 交叉验证）：
///   [0] SOF, [1] len_lo, [2] (ver<<2)|len_hi, [3] CRC8(header[0:3]),
///   [4] target 低字节 = 发送方 App(0x02),
///   [5] target 高字节 = 接收方（Camera 0x01 / WiFi 0x07 / DDS 0x28）,
///   [6:8] msgId（BLE 大端，真实抓包 34 12）, [8] flags,
///   [9] cmdSet, [10] cmdId, [11..] payload, 末 2 字节 CRC16(LE)。
///
/// 关键：target 是「两字节小端 0xRRAA」（接收方在高字节），
/// 之前把 0x0702 当单字节 receiver 用 &0xff 截成 0x02，配对帧发给了自己，
/// 这是 BLE 一直连不上的根因。残留的单字节地址常量仅供解析显示用。
///
/// 只实现我们实际用到的命令：配对、WiFi 凭证、录像启停、状态订阅。
/// 不枚举/写入任何可能让相机死机的模式命令。
library;

import 'dart:typed_data';

/// 单字节模块地址（解析时用）。
const int dumlApp = 0x02; // 手机 App
const int dumlCamera = 0x01; // 相机
const int dumlWifiAddr = 0x07; // WiFi 子系统
const int dumlDds = 0x28; // XRCE-DDS（状态订阅用）

/// 两字节 target = 0xRRAA：低字节发送方 App，高字节接收方。
int dumlTarget(int receiver) => (receiver << 8) | dumlApp;

/// App → WiFi / Camera / DDS 的 target 常量。
const int dumlToWifi = 0x0702;
const int dumlToCamera = 0x0102;
const int dumlToApp = 0x0202;
const int dumlToDds = 0x2802;
const int dumlToSession = 0xf002; // 0x00/2B 会话心跳（唤醒用）
const int dumlTo1C = 0x1c02; // 0x53/10 唤醒帧用

/// 命令类型。
const int dumlRequest = 0x40;
const int dumlResponse = 0xc0;
const int dumlNotify = 0x00;

int _crc8(List<int> data) {
  var c = 0x77;
  for (final b in data) {
    c ^= b & 0xff;
    for (var i = 0; i < 8; i++) {
      c = (c & 1) != 0 ? ((c >> 1) ^ 0x8c) & 0xff : (c >> 1) & 0xff;
    }
  }
  return c & 0xff;
}

int _crc16(List<int> data) {
  var c = 0x3692;
  for (final b in data) {
    c ^= b & 0xff;
    for (var i = 0; i < 8; i++) {
      c = (c & 1) != 0 ? ((c >> 1) ^ 0x8408) & 0xffff : (c >> 1) & 0xffff;
    }
  }
  return c & 0xffff;
}

void _packString(BytesBuilder out, String s) {
  final b = s.codeUnits;
  out.add([b.length & 0xff]);
  out.add(b);
}

/// 构造一条 DUML 请求帧。
///
/// [target] 是两字节小端目标（低字节发送方，高字节接收方，见 [dumlTarget]）；
/// [cmdSet]/[cmdId] 命令号；[payload] 命令参数；
/// [msgId] BLE 上以大端写入 [6:8]，同一请求重发必须保持不变。
Uint8List buildDumlFrame({
  required int target,
  required int cmdSet,
  required int cmdId,
  List<int> payload = const [],
  int flags = dumlRequest,
  int msgId = 0x1234,
  int version = 1,
}) {
  final total = 13 + payload.length;
  final lenHi = (total >> 8) & 0x03;
  final b = BytesBuilder(copy: false)
    ..add([
      0x55,
      total & 0xff,
      ((version & 0x3f) << 2) | lenHi,
      0, // CRC8 占位
      target & 0xff, // 发送方（低字节）
      (target >> 8) & 0xff, // 接收方（高字节）
      (msgId >> 8) & 0xff,
      msgId & 0xff,
      flags & 0xff,
      cmdSet & 0xff,
      cmdId & 0xff,
    ])
    ..add(payload);
  final list = b.takeBytes();
  list[3] = _crc8(list.sublist(0, 3));
  final crc = _crc16(list);
  return Uint8List.fromList([...list, crc & 0xff, (crc >> 8) & 0xff]);
}

class DumlFrame {
  final int sender;
  final int receiver;
  final int target;
  final int msgId;
  final int flags;
  final int cmdSet;
  final int cmdId;
  final Uint8List payload;

  const DumlFrame({
    required this.sender,
    required this.receiver,
    required this.target,
    required this.msgId,
    required this.flags,
    required this.cmdSet,
    required this.cmdId,
    required this.payload,
  });

  bool get isResponse => flags == dumlResponse;
  bool get isSuccess => payload.isNotEmpty && payload.first == 0;

  String get commandLabel => '$cmdSet/${cmdId.toRadixString(16).padLeft(2, '0')}';
}

/// 从通知字节流中解析出一条完整 DUML 帧。
/// 返回 null 表示当前数据不足或校验失败；调用方应累积缓冲后重试。
DumlFrame? parseDumlFrame(Uint8List bytes, {int maxFrameBytes = 4096}) {
  if (bytes.length < 13 || bytes.first != 0x55) return null;
  final total = bytes[1] | ((bytes[2] & 0x03) << 8);
  if (total < 13 || total > maxFrameBytes || total > bytes.length) return null;
  if (_crc8(bytes.sublist(0, 3)) != bytes[3]) return null;
  final crc = _crc16(bytes.sublist(0, total - 2));
  if (crc != (bytes[total - 2] | (bytes[total - 1] << 8))) return null;
  return DumlFrame(
    sender: bytes[4],
    receiver: bytes[5],
    target: bytes[4] | (bytes[5] << 8),
    msgId: (bytes[6] << 8) | bytes[7],
    flags: bytes[8],
    cmdSet: bytes[9],
    cmdId: bytes[10],
    payload: Uint8List.sublistView(bytes, 11, total - 2),
  );
}

/// 常用命令构造。

/// 会话心跳 / 唤醒帧：Mimo 抓包在配对前先发 00/2B `04 00`。
/// 睡眠中的相机不发这一帧可能完全不回 07/45。
Uint8List dumlSessionWake({int msgId = 0x802b}) => buildDumlFrame(
      target: dumlToSession,
      cmdSet: 0x00,
      cmdId: 0x2b,
      payload: [0x04, 0x00],
      msgId: msgId,
    );

/// 会话保活：配对后 Mimo 每 0.5-1s 发 00/2B `01 01`。
Uint8List dumlSessionKeepalive({int msgId = 0x802b}) => buildDumlFrame(
      target: dumlToSession,
      cmdSet: 0x00,
      cmdId: 0x2b,
      payload: [0x01, 0x01],
      msgId: msgId,
    );

/// 配对 PIN：target=App→WiFi（0x0702），
/// payload = PackString(identifier) + PackString('osmo')。
Uint8List dumlSetPairingPin(String identifier,
        {int msgId = 0x8092}) =>
    buildDumlFrame(
      target: dumlToWifi,
      cmdSet: 0x07,
      cmdId: 0x45,
      payload: () {
        final b = BytesBuilder(copy: false);
        _packString(b, identifier);
        _packString(b, 'osmo');
        return b.takeBytes();
      }(),
      msgId: msgId,
    );

/// 对 07/46 配对确认请求回 ACK（flags=0xC0, payload=0x00）。
/// 不回 ACk 相机会认为链路失效并断开。
Uint8List dumlPairApprovalAck({int msgId = 0x8092}) => buildDumlFrame(
      target: dumlToWifi,
      cmdSet: 0x07,
      cmdId: 0x46,
      flags: dumlResponse,
      payload: [0x00],
      msgId: msgId,
    );

/// 获取相机 WiFi SSID / 密码 / MAC。
Uint8List dumlGetWifiSsid({int msgId = 0x8007}) => buildDumlFrame(
      target: dumlToWifi,
      cmdSet: 0x07,
      cmdId: 0x07,
      msgId: msgId,
    );

Uint8List dumlGetWifiPassword({int msgId = 0x800e}) => buildDumlFrame(
      target: dumlToWifi,
      cmdSet: 0x07,
      cmdId: 0x0e,
      msgId: msgId,
    );

Uint8List dumlGetWifiMac({int msgId = 0x800c}) => buildDumlFrame(
      target: dumlToWifi,
      cmdSet: 0x07,
      cmdId: 0x0c,
      msgId: msgId,
    );

/// 唤醒相机 WiFi AP，payload = PackString(ssid)+PackString(password)。
Uint8List dumlConnectToWifi(String ssid, String password,
        {int msgId = 0x8c19}) =>
    buildDumlFrame(
      target: dumlToWifi,
      cmdSet: 0x07,
      cmdId: 0x47,
      payload: () {
        final b = BytesBuilder(copy: false);
        _packString(b, ssid);
        _packString(b, password);
        return b.takeBytes();
      }(),
      msgId: msgId,
    );

/// 录像控制：start/stop/pause/resume，payload = [01/00/02/03]。
Uint8List dumlRecordControl(int action, {int msgId = 0x8002}) =>
    buildDumlFrame(
      target: dumlToCamera,
      cmdSet: 0x02,
      cmdId: 0x02,
      payload: [action & 0xff],
      msgId: msgId,
    );

/// 从 PackString 响应里读字符串（响应 payload 首字节是 status）。
String? parseDumlPackedString(Uint8List payload) {
  if (payload.length < 2) return null;
  final n = payload[1];
  if (n == 0 || payload.length < 2 + n) return null;
  return String.fromCharCodes(payload.sublist(2, 2 + n));
}

/// 订阅 DDS topic（00/99 -> 0x28），payload 为 XRCE-DDS 订阅 blob。
Uint8List dumlSubscribeTopic(List<int> topicBlob, {int msgId = 0x8000}) =>
    buildDumlFrame(
      target: dumlToDds,
      cmdSet: 0x00,
      cmdId: 0x99,
      payload: topicBlob,
      msgId: msgId,
    );
