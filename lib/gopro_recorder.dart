import 'dart:async';

import 'package:flutter/foundation.dart';

import 'crash_log.dart';
import 'gopro_protocol.dart';
import 'native.dart';

/// GoPro 录像控制结果。
class GoProShutterResult {
  const GoProShutterResult({required this.ok, this.error});
  final bool ok;
  final String? error;

  /// 成功结果的便捷构造（命名避开实例字段 ok）。
  static const success = GoProShutterResult(ok: true);
}

/// GoPro 录像全局控制器（单例）。
///
/// 职责边界：
/// - 独占管理「独立相机 GATT 通道」——GoPro 的连接验证与快门控制都走
///   Native.connectCameraBle / writeCameraBleCharacteristic 这一套专用连接，
///   与遥测硬件占用的主 gatt 并存、互不挤占（v1.8.9）。
/// - 相机页只负责扫描出 GoPro 并把地址交给 [connect]；连上/断开的状态
///   由本控制器统一维护，首页「同步视频记录」开关开/停记录时调
///   [startRecording] / [stopRecording] 下发 Open GoPro Set Shutter 命令。
/// - Insta360 / DJI 不支持第三方快门控制，本控制器不假装控制它们。
/// - 录像状态通过 [recording] 暴露，录制页 REC 图标读取它。
/// - GoPro 视频存在相机 SD 卡，本 App 不把它并入行程 videoPaths；
///   需要时用既有的「视频导入 + 元数据对齐」流程从 SD 卡导入。
class GoProRecorder {
  GoProRecorder._();
  static final GoProRecorder instance = GoProRecorder._();

  /// 当前已登记的 GoPro BLE 地址（仅 GoPro 可控制快门）。
  String? _address;
  String? get address => _address;

  /// 是否有一台已连接、可下发快门的 GoPro。
  bool get isConnected => _address != null && _address!.isNotEmpty;

  /// GoPro 是否正在录像（本 App 下发的快门状态）。
  final ValueNotifier<bool> recording = ValueNotifier<bool>(false);

  /// 连接状态通知：'connected' / 'connecting' / 'disconnected'。
  final ValueNotifier<String> status = ValueNotifier<String>('disconnected');

  StreamSubscription<Map<String, dynamic>>? _respSub;
  Completer<GoProCommandResponse?>? _pendingVersion;
  Completer<GoProCommandResponse?>? _pendingShutter;

  /// 相机页扫到 GoPro 后调用：在独立通道上连接 + 订阅响应 + 验证版本。
  /// 返回 ok 且收到版本响应后才登记地址、置为已连接；失败回滚。
  Future<GoProShutterResult> connect(String address) async {
    if (address.isEmpty) {
      return const GoProShutterResult(ok: false, error: '无效的相机地址');
    }
    status.value = 'connecting';
    _respSub ??= Native.bleDataStream.listen(_onBleData, onError: (_) {});
    try {
      final conn = await Native.connectCameraBle(address);
      if ((conn['ok'] as bool?) != true) {
        _reset('disconnected');
        return GoProShutterResult(
          ok: false,
          error: (conn['error'] as String?) ?? '相机连接失败',
        );
      }
      final sub = await Native.subscribeCameraBleCharacteristic(
        goproAdvertisedServiceUuid,
        goproCommandResponseUuid,
      );
      if ((sub['ok'] as bool?) != true) {
        await Native.disconnectCameraBle();
        _reset('disconnected');
        return GoProShutterResult(
          ok: false,
          error: (sub['error'] as String?) ?? '响应订阅失败',
        );
      }
      // 版本查询：收到 0x51 响应才算真正连上。
      final waiter = Completer<GoProCommandResponse?>();
      _pendingVersion = waiter;
      final wr = await Native.writeCameraBleCharacteristic(
        goproAdvertisedServiceUuid,
        goproCommandWriteUuid,
        buildGoProGetVersion(),
      );
      if ((wr['ok'] as bool?) != true) {
        _pendingVersion = null;
        await Native.disconnectCameraBle();
        _reset('disconnected');
        return GoProShutterResult(
          ok: false,
          error: (wr['error'] as String?) ?? '版本查询下发失败',
        );
      }
      final resp = await waiter.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => null,
      );
      _pendingVersion = null;
      if (resp == null || !resp.ok) {
        await Native.disconnectCameraBle();
        _reset('disconnected');
        return const GoProShutterResult(
          ok: false,
          error: 'GoPro 未响应版本查询（可能固件差异或被其它 App 占用）',
        );
      }
      _address = address;
      status.value = 'connected';
      return GoProShutterResult.success;
    } catch (e, st) {
      CrashLog.ignore(e, st);
      try {
        await Native.disconnectCameraBle();
      } catch (_) {}
      _reset('disconnected');
      return GoProShutterResult(ok: false, error: 'GoPro 连接异常：$e');
    }
  }

  /// 断开独立通道并清空登记。
  Future<void> disconnect() async {
    try {
      await Native.disconnectCameraBle();
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
    _reset('disconnected');
  }

  /// 直接登记地址（底层原语）：相机页正常连接走 [connect]，此处供
  /// 已验证过的会话恢复等场景直接置位；空地址不改现状。
  void bind(String address) {
    if (address.isEmpty) return;
    _address = address;
    status.value = 'connected';
  }

  /// 相机页断开 / 状态复位时清空地址（同步版，供 UI 回调使用）。
  void unbind() => _reset('disconnected');

  void _reset(String nextStatus) {
    _address = null;
    _completePending(null);
    if (recording.value) recording.value = false;
    status.value = nextStatus;
  }

  /// 独立通道收到 GP-0073 通知：按 commandId 分流版本响应与快门响应。
  void _onBleData(Map<String, dynamic> e) {
    if ((e['type'] ?? '').toString() != 'bleNotification') return;
    // 相机通道通知带 source:'camera'；主 gatt 的硬件通知不会误入这里。
    if ((e['source'] ?? '').toString() != 'camera') return;
    final cu = (e['characteristicUuid'] ?? '').toString().toLowerCase();
    if (!cu.contains('0073')) return;
    final bytes =
        (e['bytes'] as List?)?.map((v) => (v as num).toInt()).toList() ??
        <int>[];
    final commandId = bytes.length >= 2 ? bytes[1] : -1;
    if (commandId == 0x51 && _pendingVersion != null) {
      final resp = parseGoProCommandResponse(bytes, expectedCommandId: 0x51);
      final c = _pendingVersion;
      if (c != null && !c.isCompleted) c.complete(resp);
      _pendingVersion = null;
      return;
    }
    if (commandId == 0x01) {
      final resp = parseGoProCommandResponse(bytes, expectedCommandId: 0x01);
      if (resp.error == null) {
        final c = _pendingShutter;
        if (c != null && !c.isCompleted) c.complete(resp);
        _pendingShutter = null;
      }
    }
  }

  void _completePending(GoProCommandResponse? resp) {
    final c = _pendingShutter;
    if (c != null && !c.isCompleted) c.complete(resp);
    _pendingShutter = null;
  }

  Future<GoProShutterResult> startRecording() => _shutter(
    buildGoProStartRecording(),
    true,
  );

  Future<GoProShutterResult> stopRecording() => _shutter(
    buildGoProStopRecording(),
    false,
  );

  /// 下发 Set Shutter 命令（走独立相机通道，不碰硬件主连接）。
  ///
  /// 以 GATT 写入成功为准（Open GoPro 的 Set Shutter 收到即执行）；
  /// 0x01 快门响应用于纠正——收到 status != 0 时回滚状态并返回错误。
  /// 响应超时不维持续待，保持乐观状态（不同固件回包行为不一致）。
  Future<GoProShutterResult> _shutter(List<int> cmd, bool target) async {
    if (!isConnected) {
      return const GoProShutterResult(
        ok: false,
        error: '未连接 GoPro，无法控制快门',
      );
    }
    _respSub ??= Native.bleDataStream.listen(_onBleData, onError: (_) {});
    final waiter = Completer<GoProCommandResponse?>();
    _pendingShutter = waiter;
    try {
      final r = await Native.writeCameraBleCharacteristic(
        goproAdvertisedServiceUuid,
        goproCommandWriteUuid,
        cmd,
      );
      if ((r['ok'] as bool?) != true) {
        _completePending(null);
        return GoProShutterResult(
          ok: false,
          error: (r['error'] as String?) ?? '快门命令写入失败',
        );
      }
      // 写入成功即乐观置位；快门响应到达后纠正。
      recording.value = target;
      final resp = await waiter.future.timeout(
        const Duration(milliseconds: 800),
        onTimeout: () => null,
      );
      if (resp != null && !resp.ok) {
        recording.value = !target;
        return GoProShutterResult(
          ok: false,
          error: 'GoPro 拒绝快门命令（status=${resp.status}）',
        );
      }
      return GoProShutterResult.success;
    } catch (e, st) {
      CrashLog.ignore(e, st);
      _completePending(null);
      return GoProShutterResult(ok: false, error: '快门命令异常：$e');
    }
  }
}
