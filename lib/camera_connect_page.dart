import 'crash_log.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'app_notice.dart';
import 'camera_guide.dart';
import 'device_center.dart';
import 'device_scan_card.dart';
import 'dji_camera_link.dart';
import 'dji_remote_sheet.dart';
import 'gopro_protocol.dart';
import 'gopro_recorder.dart';
import 'native.dart';

/// 运动相机统一扫描页（v1.2.12）：一个入口、一张大卡片、扫描动画。
///
/// 像外接 GPS 连接页一样：点“扫描相机”一次扫完，
/// 搜到的相机按卡片列出，品牌自动识别、不用先选品牌，点行即连。
///
/// 品牌识别（纯函数，可单测）：
/// - 广播服务含 FEA6 → GoPro；名称含 GoPro → GoPro（名称仅提示，
///   真正连接仍走 FEA6 服务下的 GP-0072/0073 特征查找）。
/// - 名称含 Insta360 / DJI → 对应品牌，卡片明写“向导连接”。
/// - 两者都不是 → 未知品牌，不进相机列表（只计入扫描总数）。
///
/// 连接方式如实区分，绝不假装：
/// - GoPro：BLE 直连 + Get Version 查询
///   （connectBle → 订阅 GP-0073 → 下发 Get Version [0x01, 0x51]，
///   收到响应并解析通过后状态才变“已连接”）。
/// - Insta360 / DJI：现在仍只能走向导（连相机 Wi-Fi 热点、用各自 App），
///   点行即打开对应 CameraGuidePage，卡片上明确写“向导连接”，
///   本页不显示假的已连接状态。
///
/// 同步录像：首页「同步视频记录」开关已接通外接相机——已连接 GoPro 时
/// 下发 Open GoPro Set Shutter 命令控制它录像（GoPro 是唯一开放第三方
/// 快门的品牌），视频存在相机 SD 卡，需另行导入对齐；未连接相机时回退
/// 手机后置摄像头录像。本页连接卡上的「开始/停止同步录像」按钮与首页
/// 共用同一个全局控制器 [GoProRecorder]。Insta360 / DJI 不支持第三方
/// 快门控制，请在品牌 App 内录像。
///
/// 样式：深色 #121212 + 法拉利红 #E10600（走主题 primary，默认
/// #E10600），与 App 一致；全部提示走 app_notice.dart 顶部弹窗，
/// 不用底部 SnackBar。
/// 本页是独立 widget，不引用 main.dart 的类；设备中心只 push 本页。

enum CameraBrand { gopro, insta360, dji, unknown }

/// 运动相机连接状态的唯一共享源（首页药丸只读）。
///
/// 只有一个写入方：本页在 _goproStatus 变化时同步调
/// [updateCameraLinkStatus]；其余页面只通过 [cameraLinkStatus]
/// 监听显示，不自己猜状态。App 启动时默认未连接；状态只在内存里，
/// 不持久化；连接流程本身不改，只暴露状态。
final ValueNotifier<DeviceLinkStatus> cameraLinkStatus =
    ValueNotifier<DeviceLinkStatus>(DeviceLinkStatus.disconnected);

/// 相机页在连接状态变化时调用（唯一写入入口）。
void updateCameraLinkStatus(DeviceLinkStatus status) {
  cameraLinkStatus.value = status;
}

/// DJI 广播厂商 ID（ Ble 扫描回传的 companyId，已按无符号 16 位归一）：
/// - 0x08AA = 2218：DJI 官方 company id（Osmo Nano 等）
/// - 0xAA08 = 43528：字节序相反的同一 id（部分机型 / 抓包工具）
/// - 0xAAF7 = 43767：Xtra Edge Pro（Action 5 Pro 的壳品牌）company id
///
/// 竞品（Osmosis / node-osmo / 第三方蓝牙遥控器）识别大疆运动相机靠的就是
/// 这里的厂商数据 + FFF0 服务，**不是**去连相机的 Wi-Fi（相机热点根本不对
/// 第三方手机开放）。名称只是提示，不可靠：遥控器模式下可能是空名、
/// "XtraEdgePro-XXXX" 或别的名字。缺厂商数据时才会退回名称判断。
const Set<int> djiManufacturerIds = {0x08AA, 0xAA08, 0xAAF7};

/// 厂商数据首字节的 DJI 型号码：0x15 Action 5 Pro/Xtra、0x17 Osmo 360、
/// 0x19 Osmo Nano、0x20 Pocket 3。型号码决定后续 profile，也可作为识别依据。
const Set<int> djiModelBytes = {0x15, 0x17, 0x19, 0x20};

/// BLE 广播厂商数据是否属于 DJI 运动相机（纯函数，可单测）。
bool isDjiManufacturerData(dynamic raw) {
  if (raw is! List) return false;
  for (final item in raw) {
    if (item is! Map) continue;
    final id = item['companyId'];
    final isDjiId = id is num && djiManufacturerIds.contains(id.toInt());
    if (isDjiId) return true;
    final data = item['data'];
    if (data is List && data.isNotEmpty) {
      final first = data.first;
      // 型号字节只在“无 companyId”的裸广播里兜底；有明确公司 id 时
      // 必须以 DJI id 为准，否则 Apple 等厂商数据里出现 0x15 会误伤。
      final hasForeignId = id is num && id.toInt() != 0;
      if (!hasForeignId &&
          first is num &&
          djiModelBytes.contains(first.toInt())) {
        return true;
      }
    }
  }
  return false;
}

/// 品牌自动识别（纯函数）：广播事实优先，名称其次。
/// v1.8.6：放宽名称匹配——在售机型广播名五花八门（如 "Insta360 X4"、
/// "OSMO ACTION"、"ONE RS"），只 contains 品牌全称会漏掉大半。
/// v1.9.0：DJI 遥控器模式优先看厂商数据（见 [isDjiManufacturerData]）。
CameraBrand identifyCameraBrand(Map<String, dynamic> dev) {
  final uuids = ((dev['serviceUuids'] as List?) ?? [])
      .map((e) => e.toString())
      .toList();
  if (isGoProAdvertisement(uuids)) return CameraBrand.gopro;
  if (isDjiManufacturerData(dev['manufacturerData'])) return CameraBrand.dji;
  final name = (dev['name'] ?? '').toString().toLowerCase();
  if (name.contains('gopro') || name.contains('hero')) {
    return CameraBrand.gopro;
  }
  const insta = [
    'insta360',
    'insta',
    'one x',
    'one r',
    'one rs',
    'one x2',
    'one x3',
    'one x4',
    'ace pro',
    'acepro',
    'go 3',
    'go3',
    'flow',
  ];
  if (insta.any(name.contains)) return CameraBrand.insta360;
  const dji = [
    'dji',
    'osmo',
    // 遥控器模式下相机广播名可能只有遥控器前缀，不含 osmo/action。
    'rc-',
    'osmoaction',
    'action 5 pro',
    'action 4',
    'action 5',
    'action 6',
    'action4',
    'action5',
    'action6',
    'nano',
    // Action 5 Pro 的 BLE 广播名不走 OSMO/ACTION 系列，而是
    // "XtraEdgePro-XXXX"（与它的 Wi-Fi SSID 同名）。缺这个关键词会被
    // 当成未知品牌，在 _cameras 里被过滤掉——扫描列表里根本看不到相机。
    'xtraedgepro',
    'xtra edge',
  ];
  if (dji.any(name.contains)) return CameraBrand.dji;
  // 广播名为空时，FFF0 服务是 DJI 运动相机的可靠补充特征。
  // 不按 FFF0 单独判定：大量 BLE 小家电也用 FFF0，会淹没相机列表。
  if (name.isEmpty && uuids.any((u) => u.toLowerCase().contains('fff0'))) {
    return CameraBrand.dji;
  }
  return CameraBrand.unknown;
}

/// 名称看起来像运动相机（用于决定未识别品牌是否仍列入候选，避免列表
/// 被耳机 / 手环等无关 BLE 设备淹没）。
bool looksLikeActionCamera(String name) {
  final n = name.toLowerCase();
  const keys = [
    'gopro',
    'hero',
    'insta',
    'osmo',
    'action',
    'xtraedgepro',
    'xtra edge',
    'sjcam',
    'akas',
    ' yi ',
    'eken',
    'campark',
    'sport',
    'cam',
    'camera',
    'video',
    'dv ',
    'dash',
  ];
  return keys.any(n.contains);
}

String cameraBrandLabel(CameraBrand brand) => switch (brand) {
  CameraBrand.gopro => 'GoPro',
  CameraBrand.insta360 => 'Insta360',
  CameraBrand.dji => 'DJI',
  CameraBrand.unknown => '未知品牌',
};

/// 连接方式徽标文案：GoPro 直连，其余向导，绝不混淆。
String cameraConnectionLabel(CameraBrand brand) => switch (brand) {
  CameraBrand.gopro => 'BLE 直连',
  CameraBrand.insta360 => '向导连接',
  CameraBrand.dji => 'BLE 直连',
  CameraBrand.unknown => '未知品牌',
};

/// 是否只能走向导：Insta360 仍未适配；DJI 已支持 BLE 直连（配对+遥控）。
bool cameraBrandIsGuideOnly(CameraBrand brand) =>
    brand == CameraBrand.insta360;

CameraGuideBrand? cameraGuideBrandFor(CameraBrand brand) => switch (brand) {
  CameraBrand.insta360 => CameraGuideBrand.insta360,
  CameraBrand.dji => CameraGuideBrand.dji,
  _ => null,
};

/// 扫描到的相机行（纯数据，便于单测与去重逻辑复用）。
class ScannedCamera {
  const ScannedCamera({
    required this.address,
    required this.name,
    required this.brand,
    this.rssi,
  });

  final String address;
  final String name;
  final CameraBrand brand;
  final int? rssi;

  factory ScannedCamera.fromScan(Map<String, dynamic> dev) {
    final rssi = dev['rssi'];
    return ScannedCamera(
      address: (dev['address'] ?? '').toString(),
      name: (dev['name'] ?? '').toString(),
      brand: identifyCameraBrand(dev),
      rssi: rssi is num ? rssi.toInt() : null,
    );
  }
}

/// 扫描动画与扫描卡片见共用组件 device_scan_card.dart
///（[DeviceScanRipple] / [DeviceScanCard] / [DeviceScanRow]）：
///相机页与外接 GPS 页共用一套，动画节奏、卡片尺寸、字号层级一致。
///本页只保留扫描 / 连接逻辑，样式不再自留一份。
class CameraConnectPage extends StatefulWidget {
  const CameraConnectPage({super.key, this.onBack, this.compact = false});

  /// 返回上一页的回调；不传则用 Navigator.maybePop。
  final VoidCallback? onBack;

  /// 紧凑模式：去掉 Scaffold / AppBar，供设备中心底部扫描面板内嵌。
  final bool compact;

  @override
  State<CameraConnectPage> createState() => _CameraConnectPageState();
}

class _CameraConnectPageState extends State<CameraConnectPage> {
  final List<Map<String, dynamic>> _scanned = [];
  bool _scanning = false;
  String? _permNotice;
  bool _unfilteredLimited = false;

  DeviceLinkStatus _goproStatus = DeviceLinkStatus.disconnected;
  String? _goproAddress;
  int? _goproBattery; // 仅当原生层回传带地址的电量事件时才有值，否则始终为 null。
  String? _connectingAddress;

  /// 本页状态与全局共享状态同步写（首页药丸实时显示）。
  void _setGoproStatus(DeviceLinkStatus s) {
    _goproStatus = s;
    updateCameraLinkStatus(s);
  }

  StreamSubscription<Map<String, dynamic>>? _devSub;
  StreamSubscription<Map<String, dynamic>>? _btGpsSub;
  StreamSubscription<Map<String, dynamic>>? _dataSub;
  VoidCallback? _goproStatusListener;

  /// DJI 相机连接（独立于 GoPro 状态，两者不会同时连）。
  final DjiCameraLink _dji = DjiCameraLink();
  DjiLinkState _djiState = DjiLinkState.disconnected;
  DjiCameraStatus _djiStatus = const DjiCameraStatus();
  String? _djiAddress;
  bool _djiBusy = false;

  @override
  void initState() {
    super.initState();
    _dji.bindNotificationStream(Native.bleDataStream);
    _dji.onState = (s) {
      if (!mounted) return;
      setState(() => _djiState = s);
      updateCameraLinkStatus(
        s == DjiLinkState.connected
            ? DeviceLinkStatus.connected
            : s == DjiLinkState.connecting || s == DjiLinkState.pairing
                ? DeviceLinkStatus.connecting
                : DeviceLinkStatus.disconnected,
      );
    };
    _dji.onStatus = (st) {
      if (!mounted) return;
      setState(() => _djiStatus = st);
    };
    _dji.onLog = (m) {
      if (mounted) {
        showAppNotice(context, m, AppNoticeKind.info);
      }
    };
    _devSub = Native.bleDeviceStream.listen((e) {
      _addScanned(e);
    }, onError: (_) {});
    // 关键：无过滤 BLE 扫描（DJI Osmo 等不广播 FEA6 的相机走这条）的发现
    // 事件发在 btGpsDeviceStream 而非 bleDeviceStream（当初为隔离 GPS 扫描
    // 结果做的通道分离）。相机页若不监听这条，DJI 永远扫不到。这里只收
    // type=ble 的设备，经典蓝牙 SPP / 扫描失败等事件仍留给 GPS 页。
    _btGpsSub = Native.btGpsDeviceStream.listen((e) {
      final type = (e['type'] ?? '').toString();
      if (type == 'ble' || type.isEmpty) _addScanned(e);
    }, onError: (_) {});
    _dataSub = Native.bleDataStream.listen((e) {
      final type = (e['type'] ?? '').toString();
      final addr = (e['address'] ?? '').toString();
      if (!mounted) return;
      // v1.8.9：GoPro 已改走独立相机 GATT 通道，其连接/响应/快门状态全部
      // 由 GoProRecorder 内部处理（含 source:'camera' 的通知过滤）。本页
      // 不再从主 gatt 的 connected/disconnected/0073 事件改 GoPro 状态——
      // 那些事件现在属于遥测硬件或 DJI，误用会互相踩状态。
      if (type == 'battery' && addr.isNotEmpty) {
        // 原生层目前的 battery 事件不带 address（见 MainActivity），
        // 这里只在带 address 且与已连 GoPro 一致时记录；不带 address
        // 时不乱贴到某台设备。
        final v = e['value'];
        if (v is num && addr == _goproAddress) {
          setState(() => _goproBattery = v.toInt());
        }
      }
    }, onError: (_) {});
    // v1.8.9：GoPro 状态由全局 recorder 统一维护（独立相机通道），
    // 本页只镜像它的状态到 UI，不再自己解析 GATT 事件。
    _goproStatusListener = _syncGoproFromRecorder;
    GoProRecorder.instance.status.addListener(_goproStatusListener!);
    _syncGoproFromRecorder();
    // 紧凑模式（设备中心底部面板）：打开即开始扫描，省掉再点一次。
    if (widget.compact) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_scanning) _toggleScan();
      });
    }
  }

  /// 两条扫描流（页级 bleDeviceStream + 无过滤 btGpsDeviceStream）的设备
  /// 统一按地址去重入列表，新的结果插到最前。
  void _addScanned(Map<String, dynamic> e) {
    final addr = (e['address'] ?? '').toString();
    if (addr.isEmpty || !mounted) return;
    setState(() {
      _scanned.removeWhere((d) => d['address'] == addr);
      _scanned.insert(0, e);
    });
  }

  /// 把全局 GoPro recorder 的连接状态镜像到本页 UI。
  void _syncGoproFromRecorder() {
    if (!mounted) return;
    final rec = GoProRecorder.instance;
    final status = rec.status.value;
    final linkStatus = switch (status) {
      'connected' => DeviceLinkStatus.connected,
      'connecting' => DeviceLinkStatus.connecting,
      _ => DeviceLinkStatus.disconnected,
    };
    setState(() {
      _setGoproStatus(linkStatus);
      _goproAddress = status == 'connected' ? rec.address : null;
      if (status == 'disconnected') {
        _connectingAddress = null;
      }
    });
  }

  @override
  void dispose() {
    if (_scanning) Native.stopBleScan().catchError((_) {});
    _devSub?.cancel();
    _btGpsSub?.cancel();
    _dataSub?.cancel();
    if (_goproStatusListener != null) {
      GoProRecorder.instance.status.removeListener(_goproStatusListener!);
    }
    _dji.dispose();
    super.dispose();
  }

  List<ScannedCamera> get _cameras => _scanned
      .map(ScannedCamera.fromScan)
      .where(
        (c) =>
            c.address.isNotEmpty &&
            (c.brand != CameraBrand.unknown || looksLikeActionCamera(c.name)),
      )
      .toList();

  String _scanSummary() {
    final s = S.of(context);
    final cams = _cameras.length;
    final unknown = _cameras
        .where((c) => c.brand == CameraBrand.unknown)
        .length;
    if (_scanned.isEmpty) {
      return s.t('打开相机后点扫描', 'Power on the camera, then scan');
    }
    if (cams == 0) {
      return s.t(
        '已扫描 ${_scanned.length} 台设备，未发现运动相机。',
        'Scanned ${_scanned.length} devices; no action cameras found.',
      );
    }
    if (unknown > 0) {
      return s.t(
        '已扫描 ${_scanned.length} 台设备，找到 $cams 台相机（含 $unknown 台未识别品牌，可尝试连接）。',
        'Scanned ${_scanned.length} devices; found $cams cameras ($unknown unknown brand, try connecting).',
      );
    }
    return s.t(
      '已扫描 ${_scanned.length} 台设备，找到 $cams 台可识别的运动相机。',
      'Scanned ${_scanned.length} devices; found $cams action cameras.',
    );
  }

  /// 蓝牙 + 定位权限按系统流程申请（分步 requestStep），拒绝时
  /// 给明确提示 + 系统设置入口，不崩溃、不静默失败。
  Future<bool> _ensureBtPermissions() async {
    final s = S.of(context);
    try {
      final snap = await Native.checkPermissions();
      var btOk = snap['bluetooth'] == true;
      var locOk = snap['location'] == true;
      if (!btOk) {
        final r = await Native.requestStep('extras');
        btOk = r['bluetooth'] == true;
      }
      if (!locOk) {
        final r2 = await Native.requestStep('foreground');
        locOk = r2['location'] == true;
      }
      if (!mounted) return false;
      setState(
        () => _permNotice = (btOk && locOk)
            ? null
            : s.t(
                '需要蓝牙与定位权限：请在系统设置里为本 App 打开蓝牙与定位权限后重试。',
                'Bluetooth and location permissions are required. Enable them for this app in system settings and retry.',
              ),
      );
      return btOk && locOk;
    } catch (_) {
      if (mounted) {
        setState(
          () => _permNotice = s.t(
            '权限检查失败：请确认蓝牙已打开且权限已授予。',
            'Permission check failed: make sure Bluetooth is on and permissions are granted.',
          ),
        );
      }
      return false;
    }
  }

  /// 一次扫完：统一用无过滤扫描。GoPro 的 FEA6 广播服务 UUID 会出现在
  /// 无过滤扫描的 serviceUuids 里，DJI Osmo（空名 + FFF0）也只能靠无过滤
  /// 扫描发现。原来先起 FEA6 过滤扫描再起无过滤扫描，两个不同 callback 在
  /// Android 上第二次会 ALREADY_STARTED 失败，导致 DJI 那条永远不工作。
  /// 发现事件经 btGpsDeviceStream + bleDeviceStream 两路进同一列表按地址去重。
  /// 原生单 GATT 与扫描说明见 device_center.dart。
  Future<void> _toggleScan() async {
    final s = S.of(context);
    if (_scanning) {
      try {
        await Native.stopBleScan();
      } catch (e, st) { CrashLog.ignore(e, st); }
      if (!mounted) return;
      setState(() => _scanning = false);
      showAppNotice(
        context,
        s.t('已停止扫描。', 'Scan stopped.'),
        AppNoticeKind.info,
      );
      return;
    }
    if (!await _ensureBtPermissions()) {
      if (mounted && _permNotice != null) {
        showAppNotice(context, _permNotice!, AppNoticeKind.warning);
      }
      return;
    }
    try {
      // 先停掉可能残留的过滤扫描（bleScanCallback），再起单一无过滤扫描，
      // 避免 ALREADY_STARTED 让无过滤扫描静默失败。
      await Native.stopBleScan();
      final unfilteredOk = await Native.scanBleUnfiltered();
      if (!mounted) return;
      setState(() {
        _scanning = true;
        _unfilteredLimited = !unfilteredOk;
      });
    } catch (e) {
      if (!mounted) return;
      showAppNotice(
        context,
        s.t('扫描失败：$e', 'Scan failed: $e'),
        AppNoticeKind.error,
      );
    }
  }

  /// 点行即连：GoPro 走 BLE 直连 + Get Version 查询；
  /// Insta360 / DJI 打开对应连接向导（本 App 不直连）；
  /// 未识别品牌给降级提示（不静默失败）。
  Future<void> _connectCamera(ScannedCamera cam) async {
    if (cam.brand == CameraBrand.unknown) {
      final s = S.of(context);
      showAppNotice(
        context,
        s.t(
          '未识别的相机品牌：本 App 暂不支持 BLE 直连。可连接相机 Wi-Fi 热点，'
              '或在品牌 App 内导出视频后回到本 App 导入。',
          'Unknown camera brand: BLE direct control is not supported yet. '
              'Connect to the camera Wi-Fi hotspot, or export the video in the '
              'branded app and import it here.',
        ),
        AppNoticeKind.warning,
      );
      return;
    }
    if (cameraBrandIsGuideOnly(cam.brand)) {
      final guideBrand = cameraGuideBrandFor(cam.brand);
      if (guideBrand == null) return;
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => CameraGuidePage(
            brand: guideBrand,
            onBack: () => Navigator.of(context).pop(),
          ),
        ),
      );
      return;
    }
    // v1.9.0-test18：连接前先停扫。LOW_LATENCY 扫描会持续抢控制器时隙，
    // 刚建立的 GATT 链路几秒内就会因 supervision timeout 掉线；原生在链路
    // 建立后也会兜底停扫，两处都做，避免扫描未被停掉时把相机挤掉。
    if (_scanning) {
      try {
        await Native.stopBleScan();
      } catch (e, st) {
        CrashLog.ignore(e, st);
      }
      if (!mounted) return;
      setState(() => _scanning = false);
    }
    if (cam.brand == CameraBrand.gopro) {
      await _connectGoPro(cam);
      return;
    }
    if (cam.brand == CameraBrand.dji) {
      await _connectDji(cam);
    }
  }

  /// DJI 连接：BLE 直连 + 配对。配对成功后弹出遥控面板。
  Future<void> _connectDji(ScannedCamera cam) async {
    if (_djiBusy) return;
    setState(() => _djiBusy = true);
    try {
      if (_djiState == DjiLinkState.connected && _djiAddress == cam.address) {
        _showDjiRemoteSheet();
        return;
      }
      if (_goproStatus != DeviceLinkStatus.disconnected) {
        await _disconnectGoPro();
      }
      final result = await _dji.connect(cam.address);
      if (!mounted) return;
      if (!result.ok) {
        final hint = djiLinkErrorHint(result.error);
        showAppNotice(
          context,
          S.of(context).t(
            '大疆相机连接失败：${hint.zh}（${result.error}）',
            'DJI camera connection failed: ${hint.en} (${result.error})',
          ),
          AppNoticeKind.warning,
        );
        return;
      }
      setState(() => _djiAddress = cam.address);
      if (_djiState == DjiLinkState.awaitingApproval) {
        // 首次配对：告诉用户去相机屏幕点同意，然后后台等待。
        showAppNotice(
          context,
          S.of(context).t('请在相机屏幕点击“同意”完成配对',
              'Tap "Approve" on the camera screen to finish pairing'),
          AppNoticeKind.info,
        );
        final ok = await _dji.waitApproval();
        if (!mounted) return;
        if (!ok) {
          showAppNotice(
            context,
            S.of(context).t('等待配对同意超时，请重试', 'Pairing approval timed out; retry'),
            AppNoticeKind.warning,
          );
          return;
        }
      }
      _showDjiRemoteSheet();
    } finally {
      if (mounted) setState(() => _djiBusy = false);
    }
  }

  void _showDjiRemoteSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DjiRemoteSheet(
        link: _dji,
        initial: _dji.status,
        onDisconnect: () {
          _dji.disconnect();
          if (mounted) setState(() => _djiAddress = null);
        },
      ),
    );
  }

  /// GoPro 连接：先 connectBle，再订阅响应特征 GP-0073，最后下发 Get Version
  /// 只读查询（[0x01, 0x51]），绝不用快门命令作探测；收到响应并
  /// 解析通过后状态才变“已连接”。
  Future<void> _connectGoPro(ScannedCamera cam) async {
    final s = S.of(context);
    final address = cam.address;
    if (address.isEmpty) return;
    if (_goproAddress == address &&
        _goproStatus == DeviceLinkStatus.connected) {
      return;
    }
    if (!await _ensureBtPermissions()) {
      if (mounted && _permNotice != null) {
        showAppNotice(context, _permNotice!, AppNoticeKind.warning);
      }
      return;
    }
    // v1.8.9：GoPro 连接验证由 recorder 在独立相机 GATT 通道上完成，
    // 不碰遥测硬件占用的主 gatt——两者现在可以真正同时在线。
    setState(() {
      _setGoproStatus(DeviceLinkStatus.connecting);
      _connectingAddress = address;
    });
    showAppNotice(
      context,
      s.t('正在连接 GoPro（$address）…', 'Connecting to GoPro ($address)…'),
      AppNoticeKind.info,
    );
    final result = await GoProRecorder.instance.connect(address);
    if (!mounted) return;
    if (!result.ok) {
      setState(() {
        _setGoproStatus(DeviceLinkStatus.unavailable);
        _connectingAddress = null;
      });
      showAppNotice(
        context,
        s.t(
          'GoPro 连接失败：${result.error ?? 'unknown'}。请确认相机已开机、蓝牙已打开，'
              '且未被其它 App 占用（如 GoPro Quik）。',
          'GoPro connection failed: ${result.error ?? 'unknown'}. Make sure the camera is on, '
              'Bluetooth is enabled, and it is not in use by another app (e.g. GoPro Quik).',
        ),
        AppNoticeKind.warning,
      );
      return;
    }
    showAppNotice(
      context,
      s.t('GoPro 已连接。', 'GoPro connected.'),
      AppNoticeKind.success,
    );
  }

  Future<void> _disconnectGoPro() async {
    await GoProRecorder.instance.disconnect();
    if (!mounted) return;
    setState(() {
      _goproBattery = null;
      _connectingAddress = null;
    });
    showAppNotice(
      context,
      '已断开 GoPro。',
      AppNoticeKind.info,
    );
  }

  /// 开始 / 停止 GoPro 同步录像：下发 Open GoPro Set Shutter 命令。
  /// 只有 GoPro 支持第三方快门控制；Insta360 / DJI 不在这里提供假按钮。
  /// 视频存在相机 SD 卡，本 App 不并入行程视频，需另行导入对齐。
  Future<void> _toggleGoProRecording() async {
    final s = S.of(context);
    final rec = GoProRecorder.instance;
    if (!rec.isConnected) {
      showAppNotice(
        context,
        s.t('请先连接 GoPro 再控制录像。', 'Connect a GoPro first to control recording.'),
        AppNoticeKind.warning,
      );
      return;
    }
    final recording = rec.recording.value;
    final result = recording
        ? await rec.stopRecording()
        : await rec.startRecording();
    if (!mounted) return;
    if (result.ok) {
      setState(() {}); // 刷新按钮文案（录制中 / 开始）
      showAppNotice(
        context,
        recording
            ? s.t('已停止 GoPro 录像。', 'GoPro recording stopped.')
            : s.t('GoPro 已开始录像（存于相机 SD 卡）。',
                'GoPro recording started (saved to camera SD card).'),
        AppNoticeKind.success,
      );
    } else {
      showAppNotice(
        context,
        s.t('录像控制失败：${result.error ?? '未知原因'}',
            'Recording control failed: ${result.error ?? 'unknown'}'),
        AppNoticeKind.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cameras = _cameras;
    final connected = _goproStatus == DeviceLinkStatus.connected
        ? cameras.where(
            (c) => c.brand == CameraBrand.gopro && c.address == _goproAddress,
          )
        : const Iterable<ScannedCamera>.empty();
    final connectedCam = connected.isEmpty ? null : connected.first;
    final s = S.of(context);
    // 中部聚焦扫描台的状态/标题/按钮三件套，compact 与独立页共用一套文案。
    final scanStage = DeviceScanStage(
      title: s.t('连接运动相机', 'Connect camera'),
      statusLine: _scanning
          ? s.t('正在扫描附近相机…', 'Scanning nearby cameras…') +
                (_unfilteredLimited
                    ? s.t(
                        ' 部分相机可能看不到，请打开蓝牙权限。',
                        ' Some cameras may be missing. Check Bluetooth permission.',
                      )
                    : '')
          : _scanSummary(),
      icon: Icons.videocam,
      scanning: _scanning,
      scanLabel: s.t('扫描相机', 'Scan cameras'),
      stopLabel: s.t('停止扫描', 'Stop'),
      onScanToggle: _toggleScan,
      permNotice: _permNotice,
      onOpenSettings: () => Native.openAppSettings(),
    );
    if (widget.compact) {
      // 底部面板：动画居中在页面中部，状态文字/按钮在动画正下方；
      // 扫到的设备行下沉到底部列表，不再在顶部堆步骤条与空态卡片。
      return Column(
        children: [
          Expanded(child: Center(child: scanStage)),
          if (cameras.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                children: [
                  for (final cam in cameras) _cameraRow(cam, connectedCam),
                ],
              ),
            ),
        ],
      );
    }
    final body = ListView(
      padding: withAppBarTopInset(context, const EdgeInsets.all(16)),
      children: [
        // 独立相机页仍用横向扫描卡（与外接 GPS 独立页同一套）。
        DeviceScanCard(
          title: s.t('连接运动相机', 'Connect camera'),
          description: s.t(
            'GoPro / DJI 运动相机走 BLE 直连，Insta360 走向导。点行即连。',
            'GoPro / DJI cameras use BLE. Insta360 uses a guide. Tap a row.',
          ),
          icon: Icons.videocam,
          scanning: _scanning,
          scanLabel: s.t('扫描相机', 'Scan cameras'),
          stopLabel: s.t('停止扫描', 'Stop'),
          onScanToggle: _toggleScan,
          statusLine: _scanning
              ? s.t('正在扫描附近相机…', 'Scanning nearby cameras…') +
                    (_unfilteredLimited
                        ? s.t(
                            ' 部分相机可能看不到，请打开蓝牙权限。',
                            ' Some cameras may be missing. Check Bluetooth permission.',
                          )
                        : '')
              : _scanSummary(),
          permNotice: _permNotice,
          onOpenSettings: () => Native.openAppSettings(),
        ),
        if (cameras.isNotEmpty) const SizedBox(height: 12),
        for (final cam in cameras) _cameraRow(cam, connectedCam),
        if (connectedCam != null) ...[
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF0B0E13),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.t('已连接相机', 'Connected camera'),
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _disconnectGoPro,
                      child: Text(s.t('断开', 'Disconnect')),
                    ),
                  ],
                ),
                Text(
                  '${connectedCam.name} · ${connectedCam.address}',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
                const SizedBox(height: 4),
                Text(
                  _goproBattery == null
                      ? s.t('电量：—', 'Battery: —')
                      : s.t('电量：$_goproBattery%', 'Battery: $_goproBattery%'),
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                const SizedBox(height: 4),
                Text(
                  s.t('连接状态：已连接。', 'Status: connected.'),
                  style: const TextStyle(
                    color: Colors.greenAccent,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
                ValueListenableBuilder<bool>(
                  valueListenable: GoProRecorder.instance.recording,
                  builder: (_, recording, __) => SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _toggleGoProRecording,
                      style: FilledButton.styleFrom(
                        backgroundColor:
                            recording ? Colors.red.shade700 : null,
                      ),
                      icon: Icon(
                        recording
                            ? Icons.stop_circle
                            : Icons.fiber_manual_record,
                        size: 18,
                      ),
                      label: Text(
                        recording
                            ? s.t('停止同步录像', 'Stop synced recording')
                            : s.t('开始同步录像', 'Start synced recording'),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  s.t(
                    '录像存于相机 SD 卡；本 App 不自动并入行程，需另行导入对齐。',
                    'Recording is saved to the camera SD card; import it separately to align with the trip.',
                  ),
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ],
    );
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: widget.onBack ?? () => Navigator.of(context).maybePop(),
        ),
        title: Text(
          s.t('连接运动相机', 'Connect camera'),
          style: const TextStyle(color: Colors.white),
        ),
      ),
      body: body,
    );
  }

  Widget _cameraRow(ScannedCamera cam, ScannedCamera? connectedCam) {
    final isGuide = cameraBrandIsGuideOnly(cam.brand);
    final isUnknown = cam.brand == CameraBrand.unknown;
    final isConnecting = cam.brand == CameraBrand.gopro
        ? _connectingAddress == cam.address
        : cam.brand == CameraBrand.dji && _djiAddress == cam.address &&
            (_djiState == DjiLinkState.connecting ||
                _djiState == DjiLinkState.pairing ||
                _djiState == DjiLinkState.awaitingApproval);
    final isConnected = connectedCam != null && connectedCam.address == cam.address ||
        (cam.brand == CameraBrand.dji &&
            _djiState == DjiLinkState.connected &&
            _djiAddress == cam.address);
    final guide = isGuide
        ? cameraGuides[cameraGuideBrandFor(cam.brand)!]
        : null;
    // 行卡片走共用极简组件：名称 + 一行（品牌 / 信号 / 地址）+ 一个动作按钮。
    final s = S.of(context);
    final brandLabel = isUnknown
        ? s.t('未知品牌', 'Unknown brand')
        : cameraBrandLabel(cam.brand);
    final warning = isGuide || isUnknown;
    return DeviceScanRow(
      title: cam.name.isEmpty ? brandLabel : cam.name,
      badgeLabel: _connectionBadge(s, cam.brand),
      badgeIsWarning: warning,
      detail: isGuide
          ? (guide?.connectionSummary ?? '')
          : isUnknown
          ? s.t(
              '本 App 暂不支持 BLE 直连，点此查看导入方法。',
              'BLE direct not supported yet; tap for import help.',
            )
          : '',
      meta:
          '$brandLabel'
          '${cam.rssi != null ? s.t(' · 信号 ${cam.rssi}', ' · signal ${cam.rssi}') : ''}'
          '${isGuide
              ? s.t(' · 需向导', ' · guide')
              : isUnknown
              ? s.t(' · 未适配', ' · unsupported')
              : cam.brand == CameraBrand.dji &&
                      _djiAddress == cam.address &&
                      _djiState == DjiLinkState.connected
                  ? _djiStatus.recording == true
                      ? s.t(' · 录制中', ' · recording')
                      : s.t(' · 已连接', ' · connected')
                  : s.t(' · 可直连', ' · direct')}',
      actionLabel: isGuide
          ? s.t('配对', 'Pair')
          : isUnknown
          ? s.t('查看方法', 'Help')
          : s.t('连接', 'Connect'),
      actionIsOutline: warning,
      isConnecting: isConnecting,
      isConnected: isConnected,
      onTap: () => _connectCamera(cam),
    );
  }

  String _connectionBadge(S s, CameraBrand brand) => switch (brand) {
    CameraBrand.gopro => s.t('BLE 直连', 'BLE direct'),
    CameraBrand.insta360 => s.t('向导连接', 'Guided'),
    CameraBrand.dji => s.t('BLE 直连', 'BLE direct'),
    CameraBrand.unknown => s.t('未知品牌', 'Unknown brand'),
  };
}
