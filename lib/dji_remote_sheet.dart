/// DJI 运动相机遥控面板：录像启停、状态、电量、WiFi 凭证。
///
/// 只显示真实读到的状态；ACK 只表示命令收到，录制状态以相机推送为准。
/// 录制状态未确认时不高亮，避免给用户假反馈。
library;

import 'package:flutter/material.dart';

import 'app_locale.dart';
import 'dji_camera_link.dart';
import 'native.dart';

class DjiRemoteSheet extends StatefulWidget {
  final DjiCameraLink link;
  final DjiCameraStatus initial;
  final VoidCallback onDisconnect;

  const DjiRemoteSheet({
    super.key,
    required this.link,
    required this.initial,
    required this.onDisconnect,
  });

  @override
  State<DjiRemoteSheet> createState() => _DjiRemoteSheetState();
}

class _DjiRemoteSheetState extends State<DjiRemoteSheet> {
  DjiCameraStatus _status = const DjiCameraStatus();
  String? _hint;
  bool _busy = false;
  bool _wifiConnecting = false;
  bool _wifiConnected = false;

  @override
  void initState() {
    super.initState();
    _status = widget.initial;
    widget.link.onStatus = (s) {
      if (!mounted) return;
      setState(() => _status = s);
    };
  }

  Future<void> _record(int action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _hint = null;
    });
    final r = await widget.link.record(action);
    if (!mounted) return;
    final s = S.of(context);
    setState(() {
      _busy = false;
      _hint = r.ok
          ? action == 1
              ? s.t('已下发开始录制，等待相机状态确认', 'Start sent; waiting for camera state')
              : s.t('已下发停止录制，等待文件收尾', 'Stop sent; waiting for file finalize')
          : s.t('命令失败：${r.error}', 'Command failed: ${r.error}');
    });
  }

  Future<void> _fetchWifi() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _hint = null;
    });
    final r = await widget.link.requestWifiCredentials();
    if (!mounted) return;
    final s = S.of(context);
    setState(() {
      _busy = false;
      _hint = r.ok
          ? s.t('WiFi 凭证请求已发出', 'WiFi credentials requested')
          : s.t('读取失败：${r.error}', 'Failed: ${r.error}');
    });
  }

  /// 连接相机 WiFi 热点：用原生 WifiNetworkSpecifier（Android 10+ 弹一次系统确认）。
  /// 大疆热点密码是从相机 DUML 读到的真实密码，不是猜的默认值。
  Future<void> _connectCameraWifi() async {
    final ssid = _status.ssid;
    final password = _status.password;
    if (ssid == null || password == null) {
      setState(() => _hint = S.of(context).t(
          '请先点“读取相机 WiFi 凭证”', 'Read camera WiFi credentials first'));
      return;
    }
    setState(() {
      _busy = true;
      _wifiConnecting = true;
      _hint = null;
    });
    try {
      // 传完整 SSID 作前缀：原生前缀匹配对精确名称同样成立。
      final r = await Native.connectDeviceHotspot(
        prefix: ssid,
        password: password,
      );
      if (!mounted) return;
      final s = S.of(context);
      setState(() {
        _busy = false;
        _wifiConnecting = false;
        _wifiConnected = r['ok'] == true;
        _hint = _wifiConnected
            ? s.t('相机 WiFi 已连接，可访问 192.168.2.1 下载原片',
                'Camera WiFi connected; 192.168.2.1 is reachable')
            : s.t('连接失败：${r['reason'] ?? 'unknown'}（需在系统确认框点允许）',
                'Failed: ${r['reason'] ?? 'unknown'} (approve the system prompt)');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _wifiConnecting = false;
        _hint = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final recording = _status.recording;
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF121212),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        20 + MediaQuery.of(context).padding.bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Text(
                  s.t('大疆相机遥控', 'DJI camera remote'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  widget.onDisconnect();
                  Navigator.of(context).pop();
                },
                child: Text(s.t('断开', 'Disconnect')),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              _chip(
                recording == null
                    ? s.t('录制状态：未知', 'Record: unknown')
                    : recording
                        ? s.t('● 录制中', '● Recording')
                        : s.t('○ 待机', '○ Idle'),
                active: recording == true,
              ),
              _chip(_status.batteryPercent == null
                  ? s.t('电量：—', 'Battery: —')
                  : s.t('电量 ${_status.batteryPercent}%',
                      'Battery ${_status.batteryPercent}%')),
              if (_status.recordSeconds != null)
                _chip(s.t('时长 ${_status.recordSeconds}s',
                    'Time ${_status.recordSeconds}s')),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : () => _record(1),
                  icon: const Icon(Icons.fiber_manual_record),
                  label: Text(s.t('开始录像', 'Start')),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFE10600),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _record(0),
                  icon: const Icon(Icons.stop),
                  label: Text(s.t('停止录像', 'Stop')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _busy ? null : _fetchWifi,
            icon: const Icon(Icons.wifi),
            label: Text(s.t('读取相机 WiFi 凭证', 'Read camera WiFi credentials')),
          ),
          if (_status.ssid != null) ...[
            const SizedBox(height: 8),
            SelectableText(
              '${s.t('SSID', 'SSID')}: ${_status.ssid}\n'
              '${s.t('密码', 'Password')}: ${_status.password ?? '—'}',
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _connectCameraWifi,
              icon: const Icon(Icons.link),
              label: Text(_wifiConnecting
                  ? s.t('正在连接相机 WiFi…', 'Connecting to camera WiFi…')
                  : _wifiConnected
                      ? s.t('相机 WiFi 已连接', 'Camera WiFi connected')
                      : s.t('连接相机 WiFi 下载原片', 'Connect camera WiFi')),
            ),
            Text(
              s.t('BLE 只传控制；视频请从相机 WiFi 下载后导入。',
                  'BLE carries control only; download videos from camera WiFi.'),
              style: const TextStyle(color: Colors.white38, fontSize: 11),
            ),
          ],
          if (_hint != null) ...[
            const SizedBox(height: 10),
            Text(
              _hint!,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Widget _chip(String label, {bool active = false}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active ? const Color(0x33E10600) : Colors.white10,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? Colors.white : Colors.white70,
            fontSize: 12,
          ),
        ),
      );
}
