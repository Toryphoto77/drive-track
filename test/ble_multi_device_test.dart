import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 多设备蓝牙并存契约（v1.9.0-test18）。
///
/// 真机问题：先连运动相机，再去连 GPS 模块，相机立刻断联。
/// 根因是相机与遥测硬件当时**共用同一个 GATT 槽**——`connectBle` 里
/// 先 `gatt?.close()` 再建新连接，于是连 GPS 就把相机关掉了。
///
/// 这组用例把「一条链路一个槽」的结构钉死：任何人都不能把相机再改回
/// 主 gatt，也不能让任一链路去动另一条链路的资源。
String _read(String path) {
  final f = File(path);
  // 注意：本函数在 group 声明阶段就会被调用，不能用 expect（测试外断言）。
  if (!f.existsSync()) throw StateError('$path 不存在');
  return f.readAsStringSync();
}

/// 取出 Kotlin 分支 / 方法体：从签名后的第一个 `{` 开始做括号配平，
/// 跳过字符串字面量。比「找下一个同缩进声明」可靠——分支里常有注释和
/// 嵌套 lambda，缩进法会把后面的代码一起吞进来。
String _block(String source, String signature) {
  final at = source.indexOf(signature);
  if (at < 0) throw StateError('找不到 $signature');
  // 签名本身常带块起始（如 `"connectBle" -> {`）：此时左括号就在末尾，
  // 必须从这里开始配平，不能往后找下一个。
  var i = at + signature.length - 1;
  if (source[i] != '{') {
    i = source.indexOf('{', at + signature.length);
  }
  if (i < 0) throw StateError('$signature 后没有代码块');
  var depth = 0;
  var inStr = false;
  for (; i < source.length; i++) {
    final c = source[i];
    if (inStr) {
      if (c == '\\') {
        i++;
      } else if (c == '"') {
        inStr = false;
      }
      continue;
    }
    if (c == '"') {
      inStr = true;
    } else if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) return source.substring(at, i + 1);
    }
  }
  throw StateError('$signature 的代码块没有闭合');
}

void main() {
  group('相机与遥测硬件各自独占 GATT 槽', () {
    final mainActivity = _read(
        'android/app/src/main/kotlin/com/chixi/drive_track/MainActivity.kt');
    final dji = _read('lib/dji_camera_link.dart');

    test('原生层保留两条独立 GATT 通道，各有关闭与 MTU 记录', () {
      expect(mainActivity, contains('private var gatt: BluetoothGatt? = null'));
      expect(
          mainActivity, contains('private var cameraGatt: BluetoothGatt? = null'));
      expect(mainActivity, contains('private var currentMtu: Int = 23'));
      expect(mainActivity, contains('private var cameraMtu: Int = 23'));

      // 相机通道必须有自己的 MTU 回调，否则 DJI 的 51 字节 DUML 帧在
      // MTU 23 下会被截断（表现为能连上但配对无响应）。
      expect(mainActivity, contains('"type" to "cameraMtu"'));
      expect(mainActivity, contains('cameraWantedMtu'));
    });

    test('connectBle 只关主 gatt，绝不碰 cameraGatt', () {
      final body = _block(mainActivity, '"connectBle" -> {');
      expect(body, contains('gatt?.close()'));
      expect(body, isNot(contains('cameraGatt')),
          reason: '连 GPS 硬件不能关相机通道');
    });

    test('disconnectBle 只清主 gatt 与重连地址', () {
      final body = _block(mainActivity, '"disconnectBle" -> {');
      expect(body, contains('gatt?.close()'));
      expect(body, isNot(contains('cameraGatt')),
          reason: '断 GPS 硬件不能断相机');
    });

    test('相机通道有自己的断连入口，且不触发主链路重连', () {
      final body = _block(mainActivity, '"disconnectCameraBle" -> {');
      expect(body, contains('cameraGatt?.close()'));
      expect(body, isNot(contains('lastBleAddress')),
          reason: '相机断连不能改动主链路的自动重连地址');
    });

    test('DJI 相机链路全走 camera* 通道，不再占用主 gatt', () {
      expect(dji, contains('Native.connectCameraBle(address'));
      expect(dji, contains('Native.disconnectCameraBle()'));
      expect(dji, contains('Native.subscribeCameraBleCharacteristic'));
      expect(dji, contains('Native.writeCameraBleCharacteristic'));

      // 这些是主 gatt 的方法：相机链路里出现任何一个，就说明又抢槽了。
      expect(dji, isNot(contains('await Native.connectBle(')));
      expect(dji, isNot(contains('await Native.disconnectBle(')));
      expect(dji, isNot(contains('await Native.subscribeBleCharacteristic(')));
      expect(dji, isNot(contains('await Native.writeBleCharacteristic(')));
      // 全局自动重连开关属于遥测硬件，相机不能改（注释里提到不算，
      // 只检查真实调用）。
      expect(dji, isNot(contains('await Native.setBleAutoReconnect')));
    });

    test('DJI 只认相机通道的 MTU 与断连事件', () {
      expect(dji, contains("type == 'cameraMtu'"));
      expect(dji, contains('cameraDisconnected'));
    });
  });

  group('扫描不能把已连接的链路挤掉', () {
    final mainActivity = _read(
        'android/app/src/main/kotlin/com/chixi/drive_track/MainActivity.kt');
    final btGps = _read(
        'android/app/src/main/kotlin/com/chixi/drive_track/BtGpsManager.kt');
    final cameraPage = _read('lib/camera_connect_page.dart');

    test('链路建立即停扫，避免 LOW_LATENCY 长期抢时隙', () {
      expect(mainActivity, contains('private fun stopAllScans()'));
      // 主 gatt 与相机 gatt 两条链路的 CONNECTED 分支都要停扫。
      final occurrences = RegExp('stopAllScans\\(\\)').allMatches(mainActivity);
      expect(occurrences.length, greaterThanOrEqualTo(3),
          reason: '定义 1 处 + 两条链路 CONNECTED 各 1 处');
    });

    test('已有连接时扫描降级为 BALANCED', () {
      expect(mainActivity, contains('val busy = gatt != null || cameraGatt != null'));
      expect(mainActivity, contains('ScanSettings.SCAN_MODE_BALANCED'));
      expect(btGps, contains('hostBusy()'));
      expect(btGps, contains('SCAN_MODE_BALANCED'));
      // 宿主必须把这个回调接上，否则降级永远不生效。
      expect(mainActivity, contains('hostBusy = { gatt != null || cameraGatt != null }'));
    });

    test('相机页在连接前主动停扫', () {
      expect(cameraPage, contains('await Native.stopBleScan();'));
      // 停扫必须发生在分派到 GoPro/DJI 连接之前。
      final stop = cameraPage.indexOf('连接前先停扫');
      expect(stop, greaterThan(-1));
      expect(stop, lessThan(cameraPage.indexOf('await _connectDji(cam);')));
    });
  });

  group('多传输并存', () {
    final btGps = _read(
        'android/app/src/main/kotlin/com/chixi/drive_track/BtGpsManager.kt');
    final obd = _read(
        'android/app/src/main/kotlin/com/chixi/drive_track/ObdManager.kt');

    test('SPP UUID 必须是合法 36 字符 UUID', () {
      for (final source in [btGps, obd]) {
        final m = RegExp(r'UUID\.fromString\("([0-9A-Fa-f-]+)"\)')
            .allMatches(source);
        expect(m, isNotEmpty);
        for (final hit in m) {
          final raw = hit.group(1)!;
          expect(raw.length, 36,
              reason: 'SPP UUID 长度不合法：$raw（UUID.fromString 会抛异常）');
          expect(
            RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
                    r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
                .hasMatch(raw),
            isTrue,
            reason: 'SPP UUID 格式不合法：$raw',
          );
        }
      }
      expect(btGps, contains('00001101-0000-1000-8000-00805F9B34FB'));
      expect(obd, contains('00001101-0000-1000-8000-00805F9B34FB'));
    });

    test('OBD 走独立 SPP socket，不动 BLE 扫描与 GATT', () {
      expect(obd, contains('createRfcommSocketToServiceRecord'));
      expect(obd, isNot(contains('stopScan')));
      expect(obd, isNot(contains('cancelDiscovery')));
      expect(obd, isNot(contains('connectGatt')));
    });
  });
}
