import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_haptics.dart';
import 'app_notice.dart';
import 'confetti_celebration.dart';
import 'crash_log.dart';
import 'fatigue_reminder.dart';
import 'checkered_flag_icon.dart';

import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';

import 'models.dart';
import 'mount_calibration.dart';
import 'logic.dart';
import 'location_rate.dart';
import 'native.dart';
import 'tappable.dart';
import 'permission_gate.dart';
import 'recording_3d_map.dart';
import 'road_snap.dart';
import 'nearby_map_web.dart';
import 'recording_map_page.dart';
import 'recorder.dart';
import 'tunnel_gap.dart';
import 'obd_service.dart';
import 'store.dart';
import 'gps_source.dart';
import 'firmware_update_service.dart';
import 'widgets.dart';
// 统合模块
import 'countdown_page.dart';
import 'big_action_buttons.dart';
import 'device_center.dart';
import 'camera_connect_page.dart';
import 'gopro_recorder.dart';
import 'ble_device_link.dart';
import 'blediy_gps.dart';
import 'track_catalog.dart';
import 'track_encyclopedia.dart';
import 'track_guide.dart';
import 'track_library.dart';
import 'track_match.dart';
import 'track_progress.dart';
import 'track_knowledge_page.dart';
import 'track_library_page.dart';
import 'track_package_info_page.dart';
import 'track_submission.dart';
import 'track_submission_page.dart';
import 'cloud_track_submission.dart';
import 'track_package_editor.dart';
import 'track_package_selector.dart';
import 'track_timing.dart';
import 'track_widgets.dart';
import 'streak.dart';
import 'my_page.dart';
import 'profile_edit_page.dart';
import 'refined_map.dart';
import 'offline_vector_map.dart';
import 'weather_strip.dart';
import 'weather_service.dart';
import 'weather_page.dart';
// 统合模块
import 'glass_button.dart';
import 'gps_source_badge.dart';
import 'mode_switch.dart';
import 'theme_settings_page.dart';
import 'vehicle_markers.dart';
import 'map_import_page.dart';
import 'map_import_service.dart' as mis;
import 'trip_detail_modules.dart';
import 'recording_draft.dart';
import 'photo_points.dart';
import 'score_module.dart';
import 'lean_chart.dart';
import 'lean_gauge.dart';
import 'accel_module.dart';
import 'amap_service.dart';
import 'share_card_preview.dart';
import 'track_viz.dart';
import 'voice_service.dart';
import 'satellite_service.dart';
import 'track_settings_page.dart';
import 'live_telemetry_server.dart';
import 'track_landscape_panel.dart';
import 'track_session_display.dart';
import 'track_live_g.dart';
import 'track_sector_data.dart';
import 'ghost_source.dart';
import 'ghost_delta_hud.dart';
import 'track_analysis_page.dart';
import 'kart_prep_page.dart';
import 'track_creation.dart';
import 'track_creation_page.dart';
import 'track_day_log.dart';
import 'trip_analytics_page.dart';
import 'rider_progress_page.dart';
import 'runtime_tuning.dart';
import 'vehicle_profile.dart';
import 'vehicle_profile_page.dart';
import 'settings_home_page.dart';
import 'permission_settings_page.dart';
import 'voice_settings_page.dart';
import 'satellite_settings_page.dart';
import 'satellite_pill.dart';
// 统合模块
import 'frosted_nav_bar.dart';
import 'feed_page.dart';
import 'home_layout.dart';
import 'distance_format.dart';
import 'app_locale.dart';
import 'dt_page_route.dart';
import 'empty_hud.dart';

import 'hold_to_end_button.dart';
import 'sensor_calibration_page.dart';
import 'about_page.dart';
import 'app_icon_choice.dart';
import 'splash_page.dart';
import 'card_style.dart';
import 'disclaimer_page.dart';
import 'video_hud_page.dart';
import 'video_import_match.dart';
import 'video_review_page.dart';
import 'data_export_page.dart';
import 'fuel_page.dart';
import 'fuel_price.dart';
import 'update_service.dart';
import 'auto_start_monitor.dart';
import 'commute_report_page.dart';
import 'maintenance_page.dart';
import 'speed_limit_advisor.dart';
import 'trip_metrics.dart';
import 'home_status_card.dart';
import 'power_usage.dart';
import 'road_network_cache.dart';
import 'trip_conclusion_card.dart';
// 统合模块
import 'track_home_page.dart';
import 'performance_challenge.dart';
// 云端：腾讯 CloudBase（手机号短信为主，邮箱为备用，手动上传、
// 个人页云端入口）。环境 ID 只走 --dart-define，不进仓库。
// 没有非匿名会话时不进入记录界面。
import 'cloud_service.dart';
import 'public_profile_page.dart';

void _registerFontLicenses() {
  const fonts = [
    ('Orbitron', 'assets/fonts/Orbitron-OFL.txt'),
    ('Racing Sans One', 'assets/fonts/RacingSansOne-OFL.txt'),
  ];
  for (final (package, asset) in fonts) {
    LicenseRegistry.addLicense(() async* {
      final text = await rootBundle.loadString(asset);
      yield LicenseEntryWithLineBreaks([package], text);
    });
  }
}

void main() {
  // 全局兜底。后台闪退最常见的两类原因——
  // 1) 未捕获的异步异常（定位流 / 定时器 / 原生回调里抛出）；
  // 2) 原生侧 startForeground 抛 ForegroundServiceStartNotAllowedException。
  // 这里把 Dart 侧全部收口到 CrashLog（200KB 滚动、设置页可导出），
  // 并返回 true 避免未捕获异步异常直接终止进程。
  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();
      // v1.9.0-test11：放宽图片缓存（赛道缩略图/车标/头像常驻，减少重复解码掉帧）。
      tuneImageCache(PaintingBinding.instance.imageCache);
      _registerFontLicenses();
      FlutterError.onError = (details) {
        FlutterError.presentError(details);
        CrashLog.record(details.exception, details.stack, tag: 'flutter');
      };
      ui.PlatformDispatcher.instance.onError = (error, stack) {
        CrashLog.record(error, stack, tag: 'platform');
        return true;
      };
      // 全局默认只允许竖屏（用户要求：横屏只在记录页放开，
      // 其他页一律竖屏）。记录页在进入/退出记录态时另行放开/收回，
      // 见 _applyRecordingOrientation。
      unawaited(
        SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]),
      );
      runApp(const DriveTrackApp());
    },
    (error, stack) {
      CrashLog.record(error, stack, tag: 'zone');
    },
  );
}

// ---------- 本机偏好：主题色 / 个人资料 / 自带字体 ----------
// 全部只存本机 profile.json，不登录、不上传。用户名默认“柴西”（用户自报），
// ID 首次启动时本机生成纯数字（旧版 DT- 前缀会自动迁移），不编造任何真实身份信息。
class AppPrefs extends ChangeNotifier {
  Color themeColor = const Color(0xFFE10600); // 法拉利赛车红（默认）
  String username = '柴西';
  String userId = '';
  String bio = '';
  // 个人页邮箱（仅存本机 profile.json，不发验证码、
  // 不是账号登录绑定、不发到任何服务器）。
  String email = '';
  // 个人资料扩展字段（只存本机 profile.json，随昵称/简介
  // 一起同步到云端公开资料）：性别（''=未填，'男'/'女'）、生日
  // （'yyyy-MM-dd' 或 ''）、行业、座驾品牌、座驾型号。
  String gender = '';
  String birthday = '';
  String industry = '';
  String vehicleBrand = '';
  String vehicleModel = '';
  String? avatarPath;
  String latinFont = 'orbitron';
  bool countdownVibration = true; // v0.1.3：倒计时震动提醒开关（设置页）
  // 主题预设/车标/直连卫星（存 profile.json）
  // 全局黑色，无昼夜档位；旧 themeMode 档位键不再读写。
  String themePreset = 'ferrari';
  String vehicleCar = 'sedan';
  String vehicleStreetCar = 'porsche911';
  String vehicleMoto = 'ducati';
  String vehicleBike = 'road';
  bool directSatellite = false;
  // 油耗费用（追加项 4）：两项默认都为空，不预设数值；
  // 旧 profile.json 缺字段时兼容为空。见 fuel_page.dart 的口径说明。
  double? fuelConsumptionLPer100Km;
  double? fuelPricePerLiter;
  // 今日油价：常用地区（省名）+ 本机手动录入油价 JSON（都只存本机）。
  // 运营方发布表每页按需拉取，不落 profile.json。
  String fuelPriceRegion = '';
  String manualFuelPricesJson = '';
  // 电车能耗（kWh/100km）与维护基准：全部默认空，不预设数值。
  double? kwhPer100Km;
  double? lastServiceOdometerKm;
  double? lastTireChangeOdometerKm;
  double? lastBrakeChangeOdometerKm;
  String lastInspectionDate = '';
  // 持续行驶 30–60 秒后在通知栏提示开始记录（默认关闭，误判敏感）。
  bool autoStartPrompt = false;
  bool bluetoothEnabled = true;
  // 记录时保持屏幕常亮（默认开启，存 profile.json）；
  // 记录地图 3D 透视（默认开启，关闭为 2D 俯视示意，存 profile.json）。
  bool keepScreenOn = true;
  bool recordingMap3d = true;
  // 自用调试模式（存 profile.json）。开启后跳过赛道/卡丁的
  // 外接硬件门槛，方便无硬件联调；设置页有开关可随时恢复正常模式。
  bool debugMode = false;
  // 街道记录 3D 视角俯仰角（65° 默认 → 50° → 35°，存 profile.json）。
  double recordingMapPitch = 65.0;
  // 可切换启动图标（profile.json 'appIcon'，'steering' 默认，见 AppIconChoice）。
  String appIcon = 'steering';
  // 安全守则“今日内不再弹出”（按日期 + 模式 + 街道/赛道记，
  // 只存本机 profile.json，不上传）。
  String safetyAckDate = '';
  String safetyAckMode = '';
  bool safetyAckTrack = false;
  // 设备安装标定（方向 + 补偿角），只存本机 profile.json。
  MountCalibration mountCalibration = const MountCalibration();
  VehicleMarkerSelection get vehicleSelection => VehicleMarkerSelection(
    car: CarMarkerStyle.values.firstWhere(
      (e) => e.key == vehicleCar,
      orElse: () => CarMarkerStyle.sedan,
    ),
    streetCar: CarMarkerStyleLabel.fromStreetKey(vehicleStreetCar),
    moto: MotoMarkerStyle.values.firstWhere(
      (e) => e.key == vehicleMoto,
      orElse: () => MotoMarkerStyle.ducati,
    ),
    bike: BikeMarkerStyle.values.firstWhere(
      (e) => e.key == vehicleBike,
      orElse: () => BikeMarkerStyle.road,
    ),
  );
  bool _loading = false;
  bool _loaded = false;

  /// 偏好是否已从本机 profile.json 读出。
  /// 启动页据此决定是否已经可以按用户选择画图标。
  bool get loaded => _loaded;

  static String normalizeLatinFont(String? key) =>
      key == 'racingSansOne' ? 'racingSansOne' : 'orbitron';

  String get fontFamily =>
      latinFont == 'racingSansOne' ? 'RacingSansOne' : 'Orbitron';
  String get displayFont => fontFamily;
  List<String> get fontFamilyFallback => const [];

  static const List<(String, Color)> presets = [
    ('法拉利红', Color(0xFFE10600)),
    ('电光蓝', Color(0xFF2563EB)),
    ('赛道绿', Color(0xFF16A34A)),
    ('曜石紫', Color(0xFF7C3AED)),
  ];

  Future<void> load() async {
    if (_loaded || _loading) return;
    _loading = true;
    try {
      final dir = await Native.getFilesDir();
      final f = File('$dir/profile.json');
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final tc = j['theme'] as String?;
        if (tc != null) {
          final v = int.tryParse(tc.replaceFirst('#', ''), radix: 16);
          if (v != null) themeColor = Color(0xFF000000 | v);
        }
        // 旧 'themeMode' 键有意不读：旧 light/system 档位一律按全局黑色处理。
        themePreset = (j['themePreset'] as String?) ?? themePreset;
        vehicleCar = (j['vehicleMarkerCar'] as String?) ?? vehicleCar;
        vehicleStreetCar =
            (j['vehicleMarkerStreetCar'] as String?) ?? vehicleStreetCar;
        vehicleMoto = (j['vehicleMarkerMoto'] as String?) ?? vehicleMoto;
        vehicleBike = (j['vehicleMarkerBike'] as String?) ?? vehicleBike;
        directSatellite = (j['directSatellite'] as bool?) ?? directSatellite;
        keepScreenOn = (j['keepScreenOn'] as bool?) ?? keepScreenOn;
        recordingMap3d = (j['recordingMap3d'] as bool?) ?? recordingMap3d;
        debugMode = (j['debugMode'] as bool?) ?? debugMode;
        final rp = (j['recordingMapPitch'] as num?)?.toDouble();
        recordingMapPitch = (rp == 50.0 || rp == 35.0) ? rp! : 65.0;
        appIcon = AppIconChoice.normalize(j['appIcon'] as String?);
        safetyAckDate = (j['safetyAckDate'] as String?) ?? '';
        safetyAckMode = (j['safetyAckMode'] as String?) ?? '';
        safetyAckTrack = (j['safetyAckTrack'] as bool?) ?? false;
        mountCalibration = MountCalibration.fromJson(j['mountCalibration']);
        // 油耗两项：缺字段 / 非正数一律按空处理，不编默认值。
        final fc = (j['fuelConsumptionLPer100Km'] as num?)?.toDouble();
        fuelConsumptionLPer100Km = (fc != null && fc > 0) ? fc : null;
        final fp = (j['fuelPricePerLiter'] as num?)?.toDouble();
        fuelPricePerLiter = (fp != null && fp > 0) ? fp : null;
        fuelPriceRegion = (j['fuelPriceRegion'] as String?) ?? '';
        manualFuelPricesJson = (j['manualFuelPricesJson'] as String?) ?? '';
        trackSubmissionsJson = (j['trackSubmissionsJson'] as String?) ?? '';
        final kwh = (j['kwhPer100Km'] as num?)?.toDouble();
        kwhPer100Km = (kwh != null && kwh > 0) ? kwh : null;
        final svc = (j['lastServiceOdometerKm'] as num?)?.toDouble();
        lastServiceOdometerKm = (svc != null && svc >= 0) ? svc : null;
        final tire = (j['lastTireChangeOdometerKm'] as num?)?.toDouble();
        lastTireChangeOdometerKm = (tire != null && tire >= 0) ? tire : null;
        final brake = (j['lastBrakeChangeOdometerKm'] as num?)?.toDouble();
        lastBrakeChangeOdometerKm = (brake != null && brake >= 0) ? brake : null;
        lastInspectionDate = (j['lastInspectionDate'] as String?) ?? '';
        autoStartPrompt = (j['autoStartPrompt'] as bool?) ?? false;
        username = (j['username'] as String?) ?? username;
        countdownVibration = (j['countdownVibration'] as bool?) ?? true;
        userId = (j['userId'] as String?) ?? '';
        bio = (j['bio'] as String?) ?? '';
        email = (j['email'] as String?) ?? '';
        gender = (j['gender'] as String?) ?? '';
        birthday = (j['birthday'] as String?) ?? '';
        industry = (j['industry'] as String?) ?? '';
        vehicleBrand = (j['vehicleBrand'] as String?) ?? '';
        vehicleModel = (j['vehicleModel'] as String?) ?? '';
        avatarPath = j['avatarPath'] as String?;
        latinFont = normalizeLatinFont(j['latinFont'] as String?);
      }
      // 用户 ID 只保留最多 8 位纯数字。旧版把时间戳和随机数直接拼接，
      // 会显示十几位；超长 ID 保留末尾 8 位，空 ID 新生成 8 位。
      final oldUserId = userId;
      final digits = userId.replaceAll(RegExp(r'\D'), '');
      if (RegExp(r'^\d{1,8}$').hasMatch(userId)) {
        // 已符合规则，保持不变。
      } else if (digits.isNotEmpty) {
        userId = digits.length > 8
            ? digits.substring(digits.length - 8)
            : digits;
      } else {
        userId = '${math.Random().nextInt(90000000) + 10000000}';
      }
      if (userId != oldUserId) await save();
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
    _loaded = true;
    _loading = false;
    // 冷启动按持久化选择同步一次桌面 alias（例如备份恢复后
    // profile 换了选择、而 PackageManager 里还是旧 alias 时纠正回来；
    // 测试环境无原生通道时 invoke 会抛错，此处单独捕获、不影响加载）。
    try {
      await Native.setAppIcon(appIcon);
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
    notifyListeners();
  }

  Future<void> save() async {
    try {
      final dir = await Native.getFilesDir();
      await File('$dir/profile.json').writeAsString(
        jsonEncode({
          'theme':
              '#${themeColor.toARGB32().toRadixString(16).substring(2).toUpperCase()}',
          'username': username,
          'userId': userId,
          'bio': bio,
          'email': email,
          'gender': gender,
          'birthday': birthday,
          'industry': industry,
          'vehicleBrand': vehicleBrand,
          'vehicleModel': vehicleModel,
          'avatarPath': avatarPath,
          'latinFont': latinFont,
          'countdownVibration': countdownVibration,
          'themePreset': themePreset,
          'vehicleMarkerCar': vehicleCar,
          'vehicleMarkerStreetCar': vehicleStreetCar,
          'vehicleMarkerMoto': vehicleMoto,
          'vehicleMarkerBike': vehicleBike,
          'directSatellite': directSatellite,
          'keepScreenOn': keepScreenOn,
          'recordingMap3d': recordingMap3d,
          'debugMode': debugMode,
          'recordingMapPitch': recordingMapPitch,
          'appIcon': appIcon,
          'safetyAckDate': safetyAckDate,
          'safetyAckMode': safetyAckMode,
          'safetyAckTrack': safetyAckTrack,
          'mountCalibration': mountCalibration.toJson(),
          'fuelConsumptionLPer100Km': fuelConsumptionLPer100Km,
          'fuelPricePerLiter': fuelPricePerLiter,
          'fuelPriceRegion': fuelPriceRegion,
          'manualFuelPricesJson': manualFuelPricesJson,
          'trackSubmissionsJson': trackSubmissionsJson,
          'kwhPer100Km': kwhPer100Km,
          'lastServiceOdometerKm': lastServiceOdometerKm,
          'lastTireChangeOdometerKm': lastTireChangeOdometerKm,
          'lastBrakeChangeOdometerKm': lastBrakeChangeOdometerKm,
          'lastInspectionDate': lastInspectionDate,
          'autoStartPrompt': autoStartPrompt,
        }),
      );
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  Future<void> setMountCalibration(MountCalibration calibration) async {
    mountCalibration = calibration;
    notifyListeners();
    await save();
  }

  Future<void> setTheme(Color c) async {
    themeColor = c;
    notifyListeners();
    await save();
  }

  Future<void> setThemeChoice(ThemeChoice c) async {
    themePreset = c.presetId;
    themeColor = c.accent;
    notifyListeners();
    await save();
  }

  /// 切换启动图标选择并持久化；桌面 alias 的实际切换由
  /// 调用方经 Native.setAppIcon 执行（失败也不丢选择，下次冷启动
  /// load 完成后会重新按持久化选择同步一次 alias，见 load 末尾）。
  Future<void> setAppIcon(String key) async {
    appIcon = AppIconChoice.normalize(key);
    notifyListeners();
    await save();
  }

  /// 今日同一模式 + 同一街道/赛道档位是否已确认过安全守则。
  bool safetyAckedToday(TripMode mode, {required bool isTrack}) {
    final today = DateTime.now();
    final key = '${today.year}-${today.month}-${today.day}';
    return safetyAckDate == key &&
        safetyAckMode == mode.name &&
        safetyAckTrack == isTrack;
  }

  Future<void> setSafetyAckedToday(
    TripMode mode, {
    required bool isTrack,
  }) async {
    final today = DateTime.now();
    safetyAckDate = '${today.year}-${today.month}-${today.day}';
    safetyAckMode = mode.name;
    safetyAckTrack = isTrack;
    notifyListeners();
    await save();
  }

  Future<void> setVehicleSelection(VehicleMarkerSelection sel) async {
    vehicleCar = sel.car.key;
    vehicleStreetCar = sel.streetCar.key;
    vehicleMoto = sel.moto.key;
    vehicleBike = sel.bike.key;
    notifyListeners();
    await save();
  }

  Future<void> setDirectSatellite(bool v) async {
    directSatellite = v;
    notifyListeners();
    await save();
  }

  // 油耗费用：空 = 未填写；调用方（fuel_page.dart）已校验
  // 非空值必须 > 0，这里再兜底一次非正数按空存。
  Future<void> setFuelSettings(double? consumption, double? price) async {
    fuelConsumptionLPer100Km = (consumption != null && consumption > 0)
        ? consumption
        : null;
    fuelPricePerLiter = (price != null && price > 0) ? price : null;
    notifyListeners();
    await save();
  }

  // 用户赛道投稿队列（本机 JSON，运营审核用）。
  String trackSubmissionsJson = '';

  Future<void> setTrackSubmissionsJson(String json) async {
    trackSubmissionsJson = json;
    notifyListeners();
    await save();
  }

  Future<void> setFuelPriceRegion(String region) async {
    fuelPriceRegion = region.trim();
    notifyListeners();
    await save();
  }

  Future<void> setManualFuelPrices(List<ManualFuelPrice> prices) async {
    manualFuelPricesJson = encodeManualPrices(prices);
    notifyListeners();
    await save();
  }

  Future<void> setCountdownVibration(bool v) async {
    countdownVibration = v;
    notifyListeners();
    await save();
  }

  Future<void> setAutoStartPrompt(bool v) async {
    autoStartPrompt = v;
    notifyListeners();
    await save();
  }

  /// 维护基准与电耗设置（空值 = 未设置，不编默认）。
  Future<void> setMaintenanceSettings({
    double? lastServiceOdometerKm,
    double? lastTireChangeOdometerKm,
    double? lastBrakeChangeOdometerKm,
    String? lastInspectionDate,
    double? kwhPer100Km,
  }) async {
    if (lastServiceOdometerKm != null) {
      this.lastServiceOdometerKm = lastServiceOdometerKm >= 0
          ? lastServiceOdometerKm
          : null;
    }
    if (lastTireChangeOdometerKm != null) {
      this.lastTireChangeOdometerKm = lastTireChangeOdometerKm >= 0
          ? lastTireChangeOdometerKm
          : null;
    }
    if (lastBrakeChangeOdometerKm != null) {
      this.lastBrakeChangeOdometerKm = lastBrakeChangeOdometerKm >= 0
          ? lastBrakeChangeOdometerKm
          : null;
    }
    if (lastInspectionDate != null) {
      this.lastInspectionDate = lastInspectionDate;
    }
    if (kwhPer100Km != null) {
      this.kwhPer100Km = kwhPer100Km > 0 ? kwhPer100Km : null;
    }
    notifyListeners();
    await save();
  }

  Future<void> setKeepScreenOn(bool v) async {
    keepScreenOn = v;
    notifyListeners();
    await save();
  }

  Future<void> setRecordingMap3d(bool v) async {
    recordingMap3d = v;
    notifyListeners();
    await save();
  }

  /// 自用调试模式：跳过外接硬件门槛，恢复正常模式即关闭。
  Future<void> setDebugMode(bool v) async {
    debugMode = v;
    notifyListeners();
    await save();
  }

  /// 街道记录 3D 视角俯仰角（只取 65°/50°/35° 三档，其它值归到 65°）。
  Future<void> setRecordingMapPitch(double v) async {
    recordingMapPitch = (v == 50.0 || v == 35.0) ? v : 65.0;
    notifyListeners();
    await save();
  }

  Future<void> setLatinFont(String key) async {
    latinFont = normalizeLatinFont(key);
    notifyListeners();
    await save();
  }
}

final appPrefs = AppPrefs();

/// 启动后的入口。本机模式是默认形态：未配置云环境、离线或没有云端会话
/// 都直接进记录首页，云端登录只是可选能力（在“我的/账号”里按需登录）。
/// 不再用登录页挡住本机记录、历史与设置。
class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    return const PermissionGate(child: HomePage());
  }
}

class DriveTrackApp extends StatefulWidget {
  const DriveTrackApp({super.key});
  @override
  State<DriveTrackApp> createState() => _DriveTrackAppState();
}

class _DriveTrackAppState extends State<DriveTrackApp> {
  @override
  void initState() {
    super.initState();
    appPrefs.load();
    LocaleController.instance.load();
    LocationRateController.instance.load();
    // 云端一期：fire-and-forget，init 内部全包 try/catch，
    // 未配置（无 Key）或断网都不拖住启动、不崩。
    CloudService.instance.init();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appPrefs,
      builder: (_, __) {
        final accent = appPrefs.themeColor;
        return MaterialApp(
          title: '驰迹 DriveTrack',
          debugShowCheckedModeBanner: false,
          builder: (context, child) {
            // 中文回退到系统默认字体，全局字号减小一号。
            // 在系统字体缩放基础上再乘 0.9，保留无障碍大字体偏好。
            final mq = MediaQuery.of(context);
            final sysFactor = mq.textScaler.scale(14) / 14.0;
            return MediaQuery(
              data: mq.copyWith(textScaler: TextScaler.linear(sysFactor * 0.9)),
              child: LocaleScope(
                controller: LocaleController.instance,
                child: child ?? const SizedBox.shrink(),
              ),
            );
          },
          // 全局黑色：两套都传黑色、档位固定 dark，不随系统变浅。
          theme: DriveTrackTheme.dark(
            accent,
            fontFamily: appPrefs.fontFamily,
            fontFamilyFallback: appPrefs.fontFamilyFallback,
          ),
          darkTheme: DriveTrackTheme.dark(
            accent,
            fontFamily: appPrefs.fontFamily,
            fontFamilyFallback: appPrefs.fontFamilyFallback,
          ),
          themeMode: ThemeMode.dark,
          // 品牌开屏动画照旧：首帧只有启动页（纯黑底 + 图标 + 文字），
          // 动画跑完才进 /home，首页 widget 在动画完成前不构建。
          // TEST72：用户反馈的“白框套图标”是 Android 12+ 系统启动窗口
          // 画的图标底框，不是本页；修在原生 styles（iconless + 透明
          // 图标背景），本页视觉与时长都不动。
          // 冷启动黑底由原生 LaunchTheme 负责，偏好未读完时 appIconKey
          // 传 null，本页先留空位，不让默认图标抢先闪一帧。
          home: SplashPage(
            appIconKey: appPrefs.loaded ? appPrefs.appIcon : null,
          ),
          routes: {
            // 兼容旧跳转：本机模式默认直接进记录首页，账号登录是可选能力。
            '/home': (_) => const AuthGate(),
            DisclaimerPage.routeName: (_) => const DisclaimerPage(),
          },
        );
      },
    );
  }
}

String fmtDur(int ms) {
  final s = ms ~/ 1000;
  return '${(s ~/ 3600).toString().padLeft(2, '0')}:${((s % 3600) ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}

/// 维修区停站后缀（旗标头行用）。只在计时器 inPit 为真时
/// 显示“ · 维修区 · 停站 mm:ss”，停站时长取计时器 pitStopMs；
/// 不在维修区时返回空串，不显示、不编数。
String pitStopSuffix({required bool inPit, required int pitStopMs}) =>
    inPit ? ' · 维修区 · 停站 ${fmtDur(pitStopMs)}' : '';

/// 圈标记文案。flying（飞行圈）无标记，返回空串；
/// inLap / outLap 分别标“进站圈”/“出站圈”，与“不计圈”“最快”并存。
String lapKindTag(LapKind kind) => switch (kind) {
  LapKind.inLap => '进站圈',
  LapKind.outLap => '出站圈',
  LapKind.flying => '',
};

/// 圈速列表展开行文案。“S1 1:05.000 / S2 1:06.000 / S3
/// 1:04.000”；下标即段号（2 个分段点 = S1/S2/S3，1 个 = S1/S2），
/// 实际长度按 Lap.sectorsMs，不补缺失段。
String formatLapSectorTimes(Lap lap) {
  final parts = <String>[];
  for (var i = 0; i < lap.sectorsMs.length; i++) {
    parts.add('S${i + 1} ${LapTimer.formatLapTime(lap.sectorsMs[i])}');
  }
  return parts.join(' / ');
}

/// 首页上次记录只取真实赛道行程；街道与演示记录不参与。
TripMeta? latestTrackTrip(Iterable<TripMeta> metas) {
  TripMeta? latest;
  for (final meta in metas) {
    if (meta.demo || !meta.isTrackMode) continue;
    if (latest == null || meta.startMs > latest.startMs) latest = meta;
  }
  return latest;
}

String fmtDate(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.month}月${d.day}日 ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

String _fmtDateEn(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.month}/${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

// 安全守则分街道 / 赛道：
// - 街道模式（含骑行，骑行无赛道模式）：最前面放两条醒目声明
//   “不要在公开道路上追逐竞技驾驶”“不要超速驾驶”，与关于页
//   安全区最前面的两条置顶声明对应，用户开始前就能看到；
// - 赛道模式：最前面放“仅在正规封闭赛道使用”，街道的两条
//   不适用于封闭赛道，不放进赛道守则。
List<String> safetyItems(
  TripMode m, {
  bool isTrack = false,
  bool english = false,
}) {
  if (english) {
    final base = switch (m) {
      TripMode.car => [
        'Phone is mounted',
        'Do not use the phone while driving',
        'Seatbelt on',
        'Vehicle checked',
      ],
      TripMode.moto => [
        'Helmet and gloves on',
        'Mount is locked',
        'Do not use the phone while riding',
        'Bike checked',
      ],
      TripMode.kart => [
        'Helmet and gloves on',
        'Kart and harness checked',
        'Phone secured on body or mount',
        'Do not use the phone while driving',
      ],
      TripMode.bike => [
        'Helmet on',
        'Brakes and tires checked',
        'Lights ready at night',
        'Do not use the phone while riding',
      ],
    };
    if (isTrack) return ['Closed circuit only', ...base];
    return ['No racing on public roads', 'Do not speed', ...base];
  }
  final base = switch (m) {
    TripMode.car => ['手机已固定在支架上', '不开车时操作手机', '已系好安全带', '出发前已检查车况'],
    TripMode.moto => ['头盔、手套已戴好', '手机支架已锁紧', '不开车时操作手机', '出发前已检查车况'],
    TripMode.kart => ['头盔、手套已戴好', '已确认车辆与安全带', '手机已固定在身上或支架', '行驶中不操作手机'],
    TripMode.bike => ['头盔已戴好', '已检查刹车与轮胎', '夜骑已准备灯光', '骑行中不操作手机'],
  };
  if (isTrack) return ['仅在正规封闭赛道使用', ...base];
  return ['不要在公开道路上追逐竞技驾驶', '不要超速驾驶', ...base];
}

/// 口播版安全注意事项（开始记录语音用）：与 [safetyItems] 同源，
/// 红字置顶声明原样播出，其余条目只改说法不改意思（口语化压缩，
/// 如“不开车时操作手机”→“行车中不操作手机”），再加开录锁定提示。
/// 守则改了，口播跟着变，不另维护一份平行文案。
const _safetySpeechShort = {
  '手机已固定在支架上': '手机已固定',
  '不开车时操作手机': '行车中不操作手机',
  '出发前已检查车况': '车况已检查',
  '手机支架已锁紧': '支架已锁紧',
  '已检查刹车与轮胎': '刹车轮胎已检查',
  '夜骑已准备灯光': '夜骑灯光已准备',
};

String safetySpeechText(TripMode m, {bool isTrack = false}) {
  final items = safetyItems(m, isTrack: isTrack);
  final redCount = isTrack ? 1 : 2;
  final red = items.take(redCount).join('，');
  final rest = items
      .skip(redCount)
      .map((e) => _safetySpeechShort[e] ?? e)
      .join('，');
  return '安全提醒：$red。$rest。开录后界面锁定，只留暂停和结束。';
}

Future<void> unawaitedSaveBle(String address) async {
  try {
    final dir = await Native.getFilesDir();
    await File('$dir/last_ble.txt').writeAsString(address);
  } catch (e, st) {
    CrashLog.ignore(e, st);
  }
}

/// 越线检测接线：决定传给 [LapTimer] 的中心线。
///
/// 仅当包起终点已被采用（包 start 与记录首点 < 500m，见 _buildLapTimer
/// 的采用门控）且包中心线可用（≥ 2 点）时返回包中心线；其余情形
/// （无包、无起终点、离首点 ≥ 500m、中心线不足 2 点）返回 null，
/// [LapTimer] 对应边界回落半径法。起终点 / 分段点的采用逻辑仍在
/// _buildLapTimer 里，不动；本函数只决定中心线是否传。
/// 中心线不足 2 点时 tangentAtPoint 本就返回 null，显式返回 null
/// 只是让回落意图在接线处可见。
List<GeoPoint>? lapTimerCenterlineForPackage(
  TrackPackage? pkg,
  GeoPoint firstPoint,
) {
  final start = pkg?.start;
  if (start == null) return null;
  if (haversineM(start.lat, start.lon, firstPoint.lat, firstPoint.lon) >= 500) {
    return null;
  }
  if (pkg!.centerline.length < 2) return null;
  return pkg.centerline;
}

/// 排空时序：LapTimer 喂点排空（纯函数部分）。
/// 把 [points] 里自 [fedCount] 起未喂的点逐点喂给 [timer]，
/// 返回新的已喂点数。手机定位回调与外接 GPS 回调共用同一循环，
/// 逻辑与排空循环逐行一致，只改触发时机，不改排空
/// 逻辑、不改轨迹落点频率、不改存储频率。
int drainLapTimerPoints(LapTimer timer, List<TrackPoint> points, int fedCount) {
  var fed = fedCount;
  while (fed < points.length) {
    final p = points[fed++];
    // 气压高度只用于过线一致性校验：同一气压计在短时间内的相对
    // 变化可信，绝对值不当作真实海拔。无气压数据时传 null。
    final pressureAlt = p.pressureHpa > 0
        ? 44330.0 * (1 - math.pow(p.pressureHpa / 1013.25, 0.1903))
        : null;
    timer.addPoint(
      TimedPoint(
        lat: p.lat,
        lon: p.lon,
        speed: p.speed,
        timeMs: p.timeMs,
        // 未标定时车身坐标无效，不把未标定值当成传感器证据。
        longG: p.calibrated ? p.longG : null,
        rollDeg: p.calibrated ? p.roll : null,
        pitchDeg: p.calibrated ? p.pitch : null,
        altM: pressureAlt,
        // 999 是「没有精度数据」的哨兵值，不能当真实精度参与门控。
        satCount: p.satCount,
        hAccM: p.hAcc < 990 ? p.hAcc : null,
        speedAcc: p.speedAcc < 990 ? p.speedAcc : null,
      ),
    );
  }
  return fed;
}

/// 实时详情轮询器：底部弹层不在记录页的重建树里，靠它每 250ms
/// 重新执行 builder，从最新的 LapTimer / Recorder 读取圈号、圈列表与
/// 当前圈时间。只重建弹层内容，不影响背后的地图与记录性能。
class _LiveDetailPoller extends StatefulWidget {
  const _LiveDetailPoller({required this.builder});

  final WidgetBuilder builder;

  @override
  State<_LiveDetailPoller> createState() => _LiveDetailPollerState();
}

class _LiveDetailPollerState extends State<_LiveDetailPoller> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

/// 首页设备药丸的三态：connected=已连接（绿），lost=断联/连接中/异常（黄），
/// disconnected=未连接（灰）。三颗药丸共用同一套颜色语义。
enum _PillState { connected, lost, disconnected }

class _HomePageState extends State<HomePage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final Store store = Store();
  final Recorder rec = Recorder();
  // 赛道录制实时数据端口（自用调试）：开关 / 端口在赛道模式设置里，
  // 录制开始自动启动、结束自动停止，见 live_telemetry_server.dart。
  final LiveTelemetryServer _telemetry = LiveTelemetryServer();
  int tab = 0;
  // 动态页云端公开流：进入动态页时拉一次，pull-to-refresh 或切公开后重拉。
  // 空列表 = 未加载 / 未登录 / 无公开动态，界面照常显示本机公开行程。
  List<FeedCloudPost> _feedCloudPosts = const [];
  // 云端动态行（与 _feedCloudPosts 同序），供点卡片进公开详情用。
  List<CloudTripRow> _feedCloudRows = const [];
  bool _feedCloudLoading = false;
  // 模式行只有 car / moto / kart；历史设置若是
  // bike，索引会越界，回落到第一页。
  late final PageController _modeController = PageController(
    initialPage: kHomeModes.contains(rec.mode)
        ? kHomeModes.indexOf(rec.mode)
        : 0,
  );
  // 底栏五页改为 PageView，可以左右滑动切换；拖拽中的连续
  // 页码写进 _tabDrag，让选中药丸跟手，松手再 Q 弹收位。
  late final PageController _tabController = PageController();
  final ValueNotifier<double?> _tabDrag = ValueNotifier<double?>(null);
  // 记录页实时 Map 分页（计时页 / 地图页左右滑）。
  late final PageController _recMapPageController = PageController();
  int _recMapPageIndex = 0;

  /// 赛道横屏：true 时地图铺满，只留角上的圈时 / Delta 胶囊。
  bool _trackLandscapeFullMap = false;
  List<TripMeta> trips = [];
  WeatherInfo? weather;
  double? weatherLat, weatherLon;
  int weatherMs = 0;
  bool fetchingWeather = false;
  // 天气立即显示：初始即为加载态，绝不先显示“未获取”。
  // weatherLoading=true 且 weather==null 时天气条显示“加载中…”；
  // weatherFailed=true 且 weather==null 时才显示“未获取”并给重试入口；
  // 有上次缓存时先显示缓存（weatherFromCache），加载中追加“更新中…”。
  bool weatherLoading = true;
  bool weatherFailed = false;
  bool weatherFromCache = false;
  bool weatherStale = false;
  bool permGranted = false;
  // 录制草稿：记录中每 30 秒落盘一次，App 被杀后下次启动可恢复。
  RecordingDraftStore? _drafts;
  Timer? _draftTimer;
  bool _draftWriting = false;
  DateTime? _lastPauseTap;
  bool trimPrivacy = true;
  double riderKg = 85;
  bool autoReconnect = true;
  List<Map<String, dynamic>> bleDevices = [];
  String? bleConnected;
  // 当前 BLE 连接的广播名：用来判断是不是自研硬件（只有自研硬件才认
  // start/stop 这类私有命令，第三方 NUS GPS 不能发）。
  String? _bleConnectedName;
  StreamSubscription? _locSub, _senSub, _bleDevSub, _bleDataSub;
  // 滑动菜单 / 同步视频 / 收藏 / 我的页分区
  // 菜单手感：动画 350ms → 200ms，曲线 easeOutCubic（起手快），
  // 位移/缩放/圆角由同一动画值同步驱动（见 build 里的 easeOutCubic 变换）。
  // 菜单动画只驱动 build 里的 AnimatedBuilder 做位移/缩放；不要再
  // addListener 里 setState，否则 200ms 内每帧都会重建整页（菜单、
  // 地图、轨迹全都陪跑），表现为打开/收起菜单时明显掉帧。
  late final AnimationController _menuAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  );
  // 赛道模式 / 地图 / 外接 GPS 状态
  bool trackMode = false;
  // 分级触感：疲劳监控实例（赛道 + 街道通用，连续驾驶/圈数/动作变形任一触发）。
  final FatigueMonitor _fatigue = FatigueMonitor();
  // Confetti 庆祝 trigger：每次新最快圈变更时 +1，强制组件重放。
  int _confettiTrigger = 0;
  String _confettiLabel = '';
  // 自定义跑山/道路：trackMode 必须为 false，确保不创建 LapTimer、不产生单圈。
  bool customRoadMode = false;
  TrackInfo? selectedTrack;
  // 赛道库：与 selectedTrack 同生命周期，选中包时一并设定，供计时
  // 取包的经纬度起终点 / 分段点（无包数据时回落旧行为）。
  TrackPackage? selectedPackage;
  LapTimer? liveLapTimer;
  int _lapFedCount = 0;
  // 排空时序：_drainLapTimer 在途标志，防两次排空同时建计时器
  //（见 _drainLapTimer 注释）。只在 _drainLapTimer 内读写。
  bool _lapDrainRunning = false;
  // 记录页没有瓦片源（用 Recording3dMap 自绘）；
  // mapZoom / mapHeadingUp 继续作 3D 地图的缩放与跟随状态。
  double mapZoom = 16;
  bool mapHeadingUp = true;
  bool _nearbyMapFailed = false;
  // 常亮实际状态（以原生返回值为准，绝不假装已开启）：
  // _keepScreenOnActual=true 才是真的常亮中；原生返回 false 时
  // _keepScreenOnFailed=true，记录页显示“常亮未开启”并提示检查。
  bool _keepScreenOnActual = false;
  bool _keepScreenOnFailed = false;
  WeatherData? extWeather;
  final BleDiyGpsFeed _blediyFeed = BleDiyGpsFeed();
  final _externalFixController = StreamController<ExternalGpsFix>.broadcast();
  bool _blediyActive = false;
  // 外接 GPS 每句都可能有“最新 fix”，但只有真正产生新定位的语句才能
  // 注入轨迹；否则 GGA+RMC+VTG 会把 25Hz 写成 50/75Hz。
  ExternalGpsFix? _lastInjectedExternalFix;

  /// 录制中的实时数值走独立 notifier，只重建记录页内容；
  /// 不再每 160ms 对首页整棵 Scaffold（菜单/顶栏/行程页）setState。
  final ValueNotifier<int> _liveTick = ValueNotifier<int>(0);
  int _lastHomeRebuildMs = 0;
  RecState _lastLiveRecState = RecState.idle;
  bool _lastLiveRecording = false;
  // 当前 UI 已反映的模式。滑动 PageView 时 rec.mode 会变，但之前没有
  // setState，模式图标/文案会停在旧值，看起来像“切了但卡住”。
  TripMode _lastUiMode = TripMode.car;

  /// 轨迹点只在数量变化时重新映射，避免每次刷新都整表复制。
  List<Recording3dPoint>? _cached3dPoints;
  int _cached3dLen = -1;
  // 分段刷色缓存键：圈数 / 当前圈号 / 已完成分段数任一变化都要重算，
  // 否则跑完一段后轮廓不会从速度色切到绿/紫。
  String _cached3dColorKey = '';
  List<GeoPoint>? _cachedTrailGeo;
  int _cachedTrailGeoLen = -1;

  List<Recording3dPoint> _build3dPoints() {
    final pts = rec.points;
    final colorKey = _trackPointColorKey();
    final cached = _cached3dPoints;
    final rebuild =
        cached == null ||
        pts.length < _cached3dLen ||
        colorKey != _cached3dColorKey;
    if (rebuild) {
      final colors = _trackPointColors(pts.length);
      _cached3dPoints = [
        for (var i = 0; i < pts.length; i++)
          Recording3dPoint(
            lat: pts[i].lat,
            lon: pts[i].lon,
            speedKmh: pts[i].speed * 3.6,
            color: colors[i],
          ),
      ];
      _cached3dLen = pts.length;
      _cached3dColorKey = colorKey;
    } else if (pts.length > _cached3dLen) {
      // 追加式缓存：只映射新增点，不再整表复制历史轨迹。
      final from = _cached3dLen;
      final colors = _trackPointColors(pts.length, startIndex: from);
      for (var i = from; i < pts.length; i++) {
        _cached3dPoints!.add(
          Recording3dPoint(
            lat: pts[i].lat,
            lon: pts[i].lon,
            speedKmh: pts[i].speed * 3.6,
            color: colors[i],
          ),
        );
      }
      _cached3dLen = pts.length;
    }
    return _cached3dPoints!;
  }

  /// 分段刷色的缓存键，见 [_cached3dColorKey]。
  String _trackPointColorKey() {
    final t = liveLapTimer;
    if (t == null) return '';
    return '${t.laps.length}|${t.currentLapNumber}|'
        '${t.currentCompletedSectorsMs.length}';
  }

  /// 分段「个人最佳」参照（ms/段）：历史行程最佳 与 本次会话已完成
  /// 计入圈最佳的较小值。分段卡片刷紫与地图轮廓刷色共用此口径。
  ///
  /// 修复（用户实测）：紫色原本只比历史行程最佳（_trackSectorBests，
  /// 行程保存后才刷新），本次会话刚跑出的最快圈不在其中。于是第 4 圈
  /// 即使明显放慢，只要仍快于旧的历史最佳就被刷成紫色，与卡片底部
  /// “紫 = 个人最佳分段”的描述不符。把本次会话已完成圈的最佳并入
  /// 参照后，慢于会话最快圈的分段会正确降级为黄 / 绿。
  /// 当前正在跑的圈（number >= currentLapNumber）不参与，避免自比。
  List<int> _mergedSectorBests(String trackKey) {
    final timer = liveLapTimer;
    return mergedSectorBests(
      _trackSectorBests[trackKey] ?? const <int>[],
      timer?.laps ?? const <Lap>[],
      timer?.currentLapNumber ?? 0,
    );
  }

  /// 逐点分段刷色（紫 = 快于该赛道历史最佳分段；绿 = 快于上一计入圈；
  /// 黄 = 慢于上一计入圈；null = 无可比数据，沿用速度色）。
  ///
  /// 与 TrackSessionDisplay 的分段格共用 sectorHighlightFor，口径一致：
  /// 出场圈 / 不计圈的圈不参与比较；个人最佳只取历史行程，不含本次。
  List<Color?> _trackPointColors(int count, {int startIndex = 0}) {
    final timer = liveLapTimer;
    final result = List<Color?>.filled(count, null);
    if (timer == null) return result;
    final lapNos = timer.pointLapNumbers;
    final secs = timer.pointSectorIndexes;
    if (lapNos.isEmpty || secs.isEmpty) return result;
    final laps = timer.laps;
    final byNo = {for (final l in laps) l.number: l};
    final st = selectedTrack;
    final trackKey = st == null
        ? ''
        : (st.id.isNotEmpty ? st.id : 'name:${st.nameCn}');
    final bestRaw = trackKey.isEmpty
        ? const <int>[]
        : _mergedSectorBests(trackKey);
    final currentNo = timer.currentLapNumber;
    final completed = timer.currentCompletedSectorsMs;

    Lap? previousCountedBefore(int lapNo) {
      Lap? prev;
      for (final l in laps) {
        if (!l.counted || l.number >= lapNo) continue;
        if (prev == null || l.number > prev.number) prev = l;
      }
      return prev;
    }

    Color? colorFor(int lapNo, int sector) {
      int? timeMs;
      Lap? prev;
      if (lapNo == currentNo) {
        if (sector < completed.length) timeMs = completed[sector];
        prev = previousCountedBefore(lapNo);
      } else {
        final lap = byNo[lapNo];
        if (lap == null || !lap.counted) return null;
        if (sector < lap.sectorsMs.length) timeMs = lap.sectorsMs[sector];
        prev = previousCountedBefore(lapNo);
      }
      if (timeMs == null || timeMs <= 0) return null;
      final highlight = sectorHighlightFor(
        personalBestMs: sector < bestRaw.length && bestRaw[sector] > 0
            ? bestRaw[sector]
            : null,
        previousLapMs: prev != null && sector < prev.sectorsMs.length
            ? prev.sectorsMs[sector]
            : null,
        sectorMs: timeMs,
      );
      // 地图轮廓只刷绿 / 紫（用户要的“比前一圈快”信号）；
      // 慢于上一圈不刷黄，避免整条轮廓被黄色盖住、失去速度色基准。
      if (highlight == SectorHighlight.green ||
          highlight == SectorHighlight.purple) {
        return sectorHighlightColor(highlight);
      }
      return null;
    }

    final n = count < lapNos.length
        ? (count < secs.length ? count : secs.length)
        : (lapNos.length < secs.length ? lapNos.length : secs.length);
    for (var i = startIndex; i < n; i++) {
      final sector = secs[i];
      if (sector == null) continue;
      result[i] = colorFor(lapNos[i], sector);
    }
    return result;
  }

  List<GeoPoint> _buildTrailGeo() {
    final pts = rec.points;
    if (_cachedTrailGeo == null || pts.length < _cachedTrailGeoLen) {
      _cachedTrailGeo = pts.map((p) => GeoPoint(p.lat, p.lon)).toList();
      _cachedTrailGeoLen = pts.length;
    } else if (pts.length > _cachedTrailGeoLen) {
      // 追加式缓存：只补新增坐标，避免每帧整表复制。
      for (var i = _cachedTrailGeoLen; i < pts.length; i++) {
        _cachedTrailGeo!.add(GeoPoint(pts[i].lat, pts[i].lon));
      }
      _cachedTrailGeoLen = pts.length;
    }
    return _cachedTrailGeo!;
  }

  bool get _menuOpen => _menuAnim.value > 0.5;
  bool videoEnabled = false; // 驾车/摩托开始前勾选，默认关闭
  bool bleEnabled = true; // v0.1.4：App 内蓝牙停用开关
  bool videoActive = false;
  // 本趟视频来源：true = 外接 GoPro（快门控制，视频在相机 SD 卡），
  // false = 手机后置摄像头。停录时据此决定走哪条停止逻辑。
  bool _videoSourceIsGopro = false;
  StreamSubscription<bool>? _videoStateSub;
  String? videoError;
  // 沿途照片打点：本趟记录中的打点（坐标+时间，无照片也可），
  // 结束时随 saveTrip 存入行程；行程太短未保存时直接丢弃（无照片文件可删）。
  List<PhotoPoint> livePhotoPoints = [];
  Set<String> favorites = {};
  int myTab = 0; // 0 行程 1 动态 2 收藏 3 成就
  // 车辆档案（设置页入口加载，默认车辆用于新行程绑定）、
  // 赛道行程最佳圈（列表卡片用，加载失败为 null 即“暂无圈速”）、
  // 列表多选删除 / 油耗分组区间状态。
  VehicleLibrary? vehicleLibrary;
  Map<String, int?> trackBestLapMs = {};
  Map<String, ({Trip trip, Lap lap})> _trackHistoryBests = {};
  /// 最佳圈摘要刷新的代次号：该方法在启动/删除/新记录等多处被调用，
  /// 旧调用发现代次已变就直接退出，避免多轮全量加载叠在一起拖慢界面。
  int _bestLapsRefreshToken = 0;
  // Ghost 多参照源：赛道页可切换；historyTrips 为同赛道历史 Trip 列表，
  // 进入赛道模式时异步预热（见 _ensureGhostHistoryLoaded）。
  List<Trip> _trackHistoryTrips = [];
  GhostRef? _selectedGhostRef;
  bool _ghostHistoryLoading = false;
  // 每赛道各分段最佳用时（与 _trackHistoryBests 同一套 key）：
  // 我的页 / 我的主页最佳圈卡片按分段着色时用，取真实计入圈的最小值，
  // 缺段就不补，界面对缺失段显示占位。
  Map<String, List<int>> _trackSectorBests = {};
  // 我的页“一键上传”进行中：按钮置灰并显示进度，避免重复触发。
  bool _uploadingAll = false;
  // 上次已解锁成就的 title 集合：用于检测新解锁、触发 haptics。
  final Set<String> _unlockedAchievementTitles = {};
  // 成就基线是否已建立。冷启动时 trips 从空集异步加载，若在 build 阶段
  // 检测会把「历史已达成」误判为「本次新解锁」而连续震动；因此基线只在
  // _init 读完行程后静默建立一次，之后运行期真正新解锁才震动。
  bool _achievementBaselineReady = false;
  bool _listSelecting = false;
  final Set<String> _selectedTripIds = {};

  /// 赛道实况是否显示 Delta（赛道设置页“显示 Delta”开关，
  /// 默认 true）。本字段在 _init 读盘、设置页 onChanged 回写；
  /// 开关默认开启，值取自持久化偏好。
  TrackSettings _trackSettings = TrackSettings.defaults;
  bool _showTrackDelta = true;
  bool _sessionGoalReminderSent = false;

  final TrackGeofenceMonitor _trackGeofence = TrackGeofenceMonitor();
  bool _autoStartInProgress = false;
  bool _autoStopInProgress = false;

  // ---- 街道模式这批新增功能的状态 ----
  /// 驾驶专注模式：记录中只留速度 / 里程时间 / G 环 / 大标记键。
  bool _focusMode = false;

  /// 持续行驶 30–60 秒后提示开始（默认关闭，见 appPrefs.autoStartPrompt）。
  final AutoStartMonitor _autoStartMonitor = AutoStartMonitor();

  /// 路段限速优先、用户阈值兜底；迟滞与补报仍在 VoiceService。
  final SpeedLimitAdvisor _speedLimitAdvisor = SpeedLimitAdvisor();

  /// 路网区域缓存：贴路 / 隧道补段 / 限速共用，避免 25Hz 打网络。
  final RoadNetworkCache<RoadWay> _roadNetworkCache =
      RoadNetworkCache<RoadWay>();
  int _lastSpeedLimitCalcMs = 0;

  /// 停车降频状态（保留手动 10/20/25Hz 保护期，见 power_usage.dart）。
  int? _parkedSinceMs;
  bool _rateParked = false;
  int? _batteryPercent;

  /// 低电量语音轮询节流：记录中每 60 秒读一次手机电量。
  int _lastBatteryVoiceCheckMs = 0;

  /// 地图静态层缓存：父级 10Hz 重建时复用同一个 widget，
  /// 实时位置由 rec.liveFix 驱动 CustomPaint 重绘（RepaintBoundary 隔离）。
  Widget? _cachedStreetMap;
  String _cachedStreetMapKey = '';

  /// 模式图标点击的目标模式。翻页动画落位前，onPageChanged 途经的
  /// 中间页一律忽略，避免“点了卡丁车先闪成摩托”“门槛回退退到中间页”。
  TripMode? _pendingMode;
  Timer? _pendingModeTimer;

  @override
  void initState() {
    super.initState();
    // 设备管理命令的响应行统一交给 BLE 链路；高频 gps / imu 帧不含 id。
    _blediyFeed.onJsonLine = BleDeviceLink.instance.handleLine;
    WidgetsBinding.instance.addObserver(this);
    _videoStateSub = Native.videoRecordingState.listen((active) {
      if (!mounted || videoActive == active) return;
      // 外接 GoPro 录像由快门状态驱动，手机原生录像状态流不应覆盖它
      // （GoPro 录像期间原生流可能发 false，会把 REC 图标误关）。
      if (_videoSourceIsGopro) return;
      // 相机异常断开也走这里，红点与原生通知同步消失。
      setState(() => videoActive = active);
    });
    // 外接 GoPro 快门状态 → REC 图标：在相机页点停止录像时也能同步
    // 关掉记录页红点；记录页自己开录时本回调与 videoActive 值一致，不重建。
    GoProRecorder.instance.recording.addListener(_onGoproRecordingChanged);
    _lastUiMode = rec.mode;
    rec.addListener(() {
      if (!mounted) return;
      final recordingNow = rec.isRecording || rec.state == RecState.paused;
      // 只有录制状态 / 模式切换才重建整页；实时数字通知局部
      // AnimatedBuilder，避免菜单、顶栏、其它 Tab 每 160ms 陪跑。
      // 模式必须纳入判断：滑动 PageView 只改 rec.mode，不经过点击入口，
      // 不重建的话图标和模式文案会停在旧值。
      if (rec.state != _lastLiveRecState ||
          recordingNow != _lastLiveRecording ||
          rec.mode != _lastUiMode) {
        _lastLiveRecState = rec.state;
        _lastLiveRecording = recordingNow;
        _lastUiMode = rec.mode;
        setState(() {});
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastHomeRebuildMs < 160) return;
      _lastHomeRebuildMs = now;
      _liveTick.value++;
    });
    // 隧道缺口状态 → 语音看门狗：同一份状态，不重复播报。
    rec.gapStatus.addListener(() {
      final s = rec.gapStatus.value;
      VoiceService.instance.setGapLost(
        s == GapStatus.lost || s == GapStatus.estimating,
      );
    });
    // 隧道补段路网：缺口起点周围取 tunnel=yes 优先的折线。
    rec.gapRoadFetcher = (lat, lon) async {
      try {
        final ways = await _roadNetworkCache.fetch(lat, lon, (a, b) async {
          final result = await fetchRoadWaysAround(a, b);
          return result.ways;
        });
        if (ways == null || ways.isEmpty) return null;
        return chooseGapPolyline(
          lat,
          lon,
          ways.map((w) => (points: w.points, tunnel: w.tunnel)).toList(),
        );
      } catch (_) {
        return null;
      }
    };
    // 街道贴路路网：当前位置周围的全部 ways（贴路按行进方向
    // 挑同向路段，取数失败返回 null，贴路自动跳过）。区域缓存 +
    // 节流：25Hz 定位不会每点都打网络。
    rec.roadWaysFetcher = (lat, lon) async {
      final ways = await _roadNetworkCache.fetch(lat, lon, (a, b) async {
        try {
          final result = await fetchRoadWaysAround(a, b);
          return result.ways;
        } catch (_) {
          return null;
        }
      });
      // 带 OSM width / lanes / oneway 解析结果：显示层据此做
      // 路面走廊约束；无宽度时 SnapWay.widthM=0 自动回退旧行为。
      return ways
          ?.map(
            (w) => SnapWay(
              w.points,
              widthM: w.effectiveWidthM,
              oneway: w.oneway,
            ),
          )
          .toList();
    };
    _init();
  }

  // 从系统设置页回来（本次启动内刚给上定位权限）也要立即
  // 拉天气，不等下一次定位事件——权限回调后没重拉是旧 bug 之一。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _triggerWeatherOnLaunch();
    } else if (state == AppLifecycleState.paused) {
      // 切后台 / 熄屏前立刻落一次草稿：后台被系统回收时最多只丢
      // 最后几秒，不依赖 30 秒周期的下一次定时写。
      unawaited(_writeDraft());
    }
  }

  /// 动态页关注按钮：切本机点赞态并刷新索引，不引入云端好友关系。
  Future<void> _toggleFeedFollow(String tripId, bool followed) async {
    await store.updateTripSocial(tripId, toggleLike: true);
    trips = await store.loadIndex();
    if (mounted) setState(() {});
  }

  /// 动态页「编辑标题」：改本机行程显示名并刷新索引。
  Future<void> _editFeedTripTitle(String tripId, String newTitle) async {
    await store.updateTripTitle(tripId, newTitle);
    trips = await store.loadIndex();
    if (mounted) setState(() {});
  }

  /// 动态页「取消公开」：本机行程下架（isPublic=false），数据仍保留。
  Future<void> _unpublishFeedTrip(String tripId) async {
    await store.updateTripSocial(tripId, isPublic: false);
    trips = await store.loadIndex();
    if (mounted) setState(() {});
  }

  /// 动态页「删除行程」：走 store 唯一删除钩子（索引 + 收藏清理），
  /// 删除后刷新列表。二次确认在 FeedPage 内完成。
  Future<void> _deleteFeedTrip(String tripId) async {
    await store.deleteTrip(tripId);
    trips = await store.loadIndex();
    if (mounted) setState(() {});
  }

  /// 拉云端全局公开流并装成 FeedCloudPost。
  /// 未配置 / 未登录 / 网络失败都只留空列表，不弹错、不阻断本机动态。
  /// 昵称取自公开资料（缺省回退短用户 ID），头像取公开桶字节。
  Future<void> _loadFeedCloud() async {
    if (_feedCloudLoading) return;
    final svc = CloudService.instance;
    if (!svc.isConfigured) return;
    setState(() => _feedCloudLoading = true);
    try {
      final rows = await svc.listFeedTrips();
      if (mounted) setState(() => _feedCloudRows = rows);
      final posts = <FeedCloudPost>[];
      for (final r in rows) {
        final profile = await svc.fetchPublicProfile(r.owner);
        Uint8List? avatar;
        if (profile != null && profile.avatarPath.isNotEmpty) {
          avatar = await svc.downloadAvatar(profile);
        }
        final shortId = r.owner.length <= 8
            ? r.owner
            : '${r.owner.substring(0, 8)}…';
        posts.add(FeedCloudPost(
          // 用 storage_path 里的本机 trip id 做去重键（与本机 TripMeta.id 对齐）；
          // 没有时回退云端行 id，仍可正常展示。
          id: _feedLocalIdFromPath(r.storagePath) ?? r.id,
          ownerId: r.owner,
          authorName: (profile?.nickname ?? '').trim().isEmpty
              ? shortId
              : profile!.nickname.trim(),
          avatarBytes: avatar,
          mode: TripMode.values.firstWhere(
            (m) => m.name == r.mode,
            orElse: () => TripMode.car,
          ),
          startMs: r.startedAtMs,
          distanceM: r.distanceM,
          score: r.score.toDouble(),
          durationS: r.durationS,
          maxSpeedKmh: r.maxSpeedKmh,
          isTrackMode: false,
          // 用户名下方显示车型：优先车型名，没填车型时退回品牌。
          vehicleBrand: profile?.vehicleBrand ?? '',
          vehicleModel: profile?.vehicleModel ?? '',
        ));
      }
      if (mounted) setState(() => _feedCloudPosts = posts);
    } catch (_) {
      // 云端失败保留已加载的本机动态，不把界面打成错误态。
    } finally {
      if (mounted) setState(() => _feedCloudLoading = false);
    }
  }

  /// 从已加载的云端公开行里按 FeedCloudPost.id 找回原行。
  /// id 优先匹配 storage_path 里的本机 trip id，其次匹配云端行 id。
  Future<CloudTripRow?> _cloudRowForFeedId(String id) async {
    for (final r in _feedCloudRows) {
      if (r.id == id || _feedLocalIdFromPath(r.storagePath) == id) return r;
    }
    return null;
  }

  /// storage_path 形如 `public-files/<uid>/<tripId>.json`，取倒数第二段
  /// 当本机 trip id；取不到返回 null。
  String? _feedLocalIdFromPath(String path) {
    final parts = path.split('/');
    if (parts.length < 2) return null;
    final file = parts.last;
    if (!file.endsWith('.json')) return null;
    return file.substring(0, file.length - 5);
  }

  Future<void> _init() async {
    await VoiceService.instance.load();
    _trackSettings = await TrackSettingsStore.load();
    _showTrackDelta = _trackSettings.showDelta;
    SatelliteService.instance.start();
    // 进入记录页即拉一次原生缓存快照，卫星药丸不必等实时流首帧
    // 才显示颗数（此前进页常显示“—”）。
    SatelliteService.instance.refreshSnapshot();
    if (appPrefs.directSatellite) SatelliteService.instance.setDirectMode(true);
    await store.init();
    await appPrefs.load();
    // 首页统一状态卡：电量与剩余存储一次读取，失败不阻塞。
    unawaited(
      Native.getBatteryPercent().then((v) {
        if (mounted && v != null) setState(() => _batteryPercent = v);
      }),
    );
    // 安装标定随 profile.json 持久化，启动即套用到姿态解算。
    rec.setMountCalibration(appPrefs.mountCalibration);
    // 丢星推算用融合层气压高度锁高；无气压数据时保持 altValid=false。
    rec.baroAltitudeReader = () => _blediyFeed.fusion.latestBaro?.altitudeM;
    // 自研硬件 IMU 接管：连接后 G 值 / 姿态 / 气压改用设备数据，
    // 手机传感器不再写入轨迹点（断流 3 秒自动回落）。
    _blediyFeed.onImu = (imu) {
      rec.onHardwareImu(
        latG: imu.latG ?? 0,
        rollDeg: imu.rollDeg ?? 0,
        pitchDeg: imu.pitchDeg ?? 0,
        ax: imu.ax,
        ay: imu.ay,
        az: imu.az,
      );
    };
    rec.baroPressureReader = () {
      final pa = _blediyFeed.fusion.latestBaro?.pressurePa;
      return pa == null || pa <= 0 ? null : pa / 100;
    };
    // OBD 服务挂录制器：实时车速写 rec.obdSpeedMs（只供隧道推算用）、
    // 每秒一条实测采样进 rec.obdSamples；不断开不写，GPS 正常时
    // 绝不拿 OBD 速度替换实测点里的 GPS 速度（Recorder 已保证）。
    obdService.attachRecorder(rec);
    // 旧索引无赛道/车辆键时回填（读不到回退全量加载 Trip，
    // 见 Store.migrateIndexTrackFields），不丢旧数据。
    trips = await store.migrateIndexTrackFields();
    favorites = await store.loadFavorites();
    vehicleLibrary = await store.loadVehicleLibrary();
    _drafts = RecordingDraftStore(store.dir);
    _refreshTrackBestLaps();
    await _loadCachedWeather();
    // 静默建立成就基线：历史已达成成就记为「已解锁」，不在冷启动震动。
    // 必须等 trips 加载完（上面 migrateIndexTrackFields 已完成）再做。
    _primeAchievementBaseline(_achievements());
    if (mounted) setState(() {});
    // 上次记录中被系统杀掉 / 划掉：提示把草稿救回成行程。
    WidgetsBinding.instance.addPostFrameCallback((_) => _offerDraftRecovery());
    // 进首页即触发天气（见 _triggerWeatherOnLaunch 注释的根因）。
    await _triggerWeatherOnLaunch();
    _locSub = Native.locationStream.listen((e) async {
      // 外接 GPS 超时回落：5 秒无新定位即切回手机 GPS。
      if (_blediyActive && _blediyFeed.shouldFallbackToPhoneGps()) {
        _blediyActive = false;
        rec.externalGpsActive = false;
        // 街道语音：外接 GPS 断开回落时播一次（赛道模式不跑）。
        if (rec.isRecording && !trackMode) {
          VoiceService.instance.announceGpsFallback();
        }
      }
      final receivedMs = DateTime.now().millisecondsSinceEpoch;
      final geoSample = TrackGeofenceSample(
        point: GeoPoint(
          (e['lat'] as num?)?.toDouble() ?? 0,
          (e['lon'] as num?)?.toDouble() ?? 0,
        ),
        timeMs: (e['timeMs'] as num?)?.toInt() ?? receivedMs,
        receivedMs: receivedMs,
        speedMs: (e['speed'] as num?)?.toDouble() ?? 0,
        hAccM: (e['hAcc'] as num?)?.toDouble(),
      );
      await _handleAutoStartFix(geoSample);
      rec.onLocation(e);
      // 分级触感：疲劳监控连续驾驶心跳（每定位点累加时长）。
      if (rec.isRecording) _fatigue.markDriveTick();
      _handleStreetAutomation(e);
      // 实测手机 GPS 输出频率（HUD 只显示实测值，不拿请求档位冒充）。
      if (geoSample.point.lat != 0 || geoSample.point.lon != 0) {
        LocationRateController.instance.noteFix();
      }
      // 实时数据端口：定位点原样推一份（无客户端时内部直接返回）。
      _telemetry.pushFix(rec, timer: liveLapTimer);
      SatelliteService.instance.noteLocationProvider(e['provider'] as String?);
      // 语音事件：街道走 noteStreetDynamics（低速门控 + 急变线 / 高G过弯），
      // 赛道保留原纵向事件与压弯提示，圈速播报另走 _drainLapTimer。
      if (rec.isRecording && rec.calibrated) {
        final th = ModeThresholds.of(rec.mode);
        if (trackMode) {
          if (rec.smoothLong > th.harshAccel) {
            VoiceService.instance.announceEvent(
              kind: VoiceEventKind.harshAccel,
              longG: rec.smoothLong,
              speedKmh: rec.curSpeed * 3.6,
            );
          } else if (rec.smoothLong < th.harshBrake) {
            VoiceService.instance.announceEvent(
              kind: VoiceEventKind.harshBrake,
              longG: rec.smoothLong,
              speedKmh: rec.curSpeed * 3.6,
            );
          }
          if (rec.mode == TripMode.moto && rec.rollDeg.abs() > 30) {
            VoiceService.instance.announceEvent(
              kind: VoiceEventKind.leanOver,
              leanDeg: rec.rollDeg,
              speedKmh: rec.curSpeed * 3.6,
            );
          }
        } else {
          unawaited(VoiceService.instance.noteStreetDynamics(
            latG: rec.smoothLat,
            longG: rec.smoothLong,
            speedKmh: rec.curSpeed * 3.6,
            harshAccelG: th.harshAccel,
            harshBrakeG: th.harshBrake,
            harshCornerG: th.harshCorner,
          ));
        }
      }
      // 街道语音：起步 / 超速 / 里程时间 / 低精度（VoiceService 内节流）；
      // 赛道模式不跑（圈速播报走 _drainLapTimer 的 announceLap）。
      if (rec.isRecording && !trackMode) {
        VoiceService.instance.noteStreetLocation(
          speedKmh: rec.curSpeed * 3.6,
          hAcc: rec.curHAcc,
          distanceKm: rec.distanceM / 1000,
          elapsedMs: rec.elapsedMs,
        );
      }
      // 低电量提醒：记录中每 60 秒读一次手机电量，街道 / 赛道共用。
      if (rec.isRecording) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (nowMs - _lastBatteryVoiceCheckMs >= 60000) {
          _lastBatteryVoiceCheckMs = nowMs;
          unawaited(Native.getBatteryPercent().then((v) {
            if (v != null) VoiceService.instance.noteBatteryLevel(v);
          }));
        }
      }
      // 赛道实时计时：赛道模式下，首点定为起终点，逐点喂 LapTimer
      //（排空见 _drainLapTimer；外接 GPS 回调里同样触发，见 _bleDataSub）。
      await _drainLapTimer();
      _handleAutoStopFix(geoSample);
      final lat = (e['lat'] as num?)?.toDouble() ?? 0;
      final lon = (e['lon'] as num?)?.toDouble() ?? 0;
      if (lat != 0) _maybeWeather(lat, lon);
      if (rec.mode == TripMode.bike &&
          rec.sensorStatus != 'ok' &&
          rec.points.length >= 2) {
        final a = rec.points[rec.points.length - 2];
        final b = rec.points.last;
        final d = haversineM(a.lat, a.lon, b.lat, b.lon);
        // 任一点无海拔时坡度不可信（旧外接占位 0 会造出假坡），置 0。
        final slope = (d > 1 && a.altValid && b.altValid)
            ? (b.alt - a.alt) / d
            : 0.0;
        rec.applyEstimatedPower(slope, riderKg);
      }
    }, onError: (_) {});
    _senSub = Native.sensorStream.listen((e) {
      rec.onSensor(e);
      // 实时数据端口：IMU 原始帧（默认降采样 50Hz，客户端可提频）。
      _telemetry.pushImu(rec, e);
    }, onError: (_) {});
    _bleDevSub = Native.bleDeviceStream.listen((e) {
      setState(() {
        final addr = e['address'] as String? ?? '';
        bleDevices.removeWhere((d) => d['address'] == addr);
        bleDevices.add(e);
      });
    }, onError: (_) {});
    _bleDataSub = Native.bleDataStream.listen((e) async {
      // BleDIY 外接 GPS：通用通知按特征 UUID 分发，NMEA 特征
      //（NUS TX …0003、NMEA UART TX …1103）的字节喂给 NMEA 解析器；
      // 有效定位注入 Recorder（provider='external'），超时/断线立即
      // 回落手机 GPS（Recorder.externalGpsActive=false）。
      // SPP 文本（sppNmea）走同一解析器与同一接管/回落规则。
      var fedExternalFix = false;
      if (e['type'] == 'bleNotification') {
        final uuid = (e['characteristicUuid'] as String? ?? '').toLowerCase();
        final bytes =
            (e['bytes'] as List?)?.map((v) => (v as num).toInt()).toList() ??
            <int>[];
        if ((uuid.contains('0003') || uuid.contains('1103')) &&
            bytes.isNotEmpty) {
          _blediyFeed.feedBytes(bytes);
          final fix = _blediyFeed.lastEmitted;
          if (fix != null &&
              !identical(fix, _lastInjectedExternalFix) &&
              !_blediyFeed.shouldFallbackToPhoneGps()) {
            final receivedMs = DateTime.now().millisecondsSinceEpoch;
            // 设备真实采样时标（UTC 锚点/设备时基换算，含延时补偿），
            // 不再用收包墙钟充当定位时间。
            final sampleMs = fix.sampleTimeMs ?? receivedMs;
            // 重连后设备会补传离线缓存，这些帧的时标早于当前轨迹末尾。
            // 直接追加会把时间轴写乱（轨迹倒退、里程变负），这里丢弃
            // 明显滞后的补传帧；它们仍在设备 SD 里，可走整场回传导入。
            final lastMs = rec.lastFixTimeMs;
            final staleReplay = lastMs > 0 && sampleMs + 1500 < lastMs;
            if (staleReplay) return;
            _lastInjectedExternalFix = fix;
            // dispose 时 _bleDataSub.cancel() 是异步的，队列里可能还有在途
            // 事件正在投递；此时 controller 已 close，再 add 会抛
            // "Bad state: Cannot add new events after calling close"。守住。
            if (!_externalFixController.isClosed) {
              _externalFixController.add(fix);
            }
            _blediyActive = true;
            final speedValid = fix.speedMps != null;
            await _handleAutoStartFix(
              TrackGeofenceSample(
                point: GeoPoint(fix.lat, fix.lon),
                timeMs: sampleMs,
                receivedMs: receivedMs,
                speedMs: speedValid ? fix.speedMps! : rec.curSpeed,
                hAccM: fix.hAcc,
              ),
            );
            rec.externalGpsActive = true;
            rec.onExternalFix(
              fix.lat,
              fix.lon,
              speedValid ? fix.speedMps! : rec.curSpeed,
              fix.bearingDeg ?? rec.curHeading,
              sampleMs,
              altM: fix.altitudeM,
              // 精度 / 卫星数必须带上：此前漏传导致界面“定位精度 —”，
              // 且贴路逻辑只能用 30m 兜底精度，把车贴到道路中心线。
              hAccM: fix.hAcc,
              vAccM: fix.vAcc,
              satCount: fix.satellites,
              speedValid: speedValid,
            );
            fedExternalFix = true;
          }
        }
      }
      if (e['type'] == 'sppNmea') {
        final line = (e['line'] ?? '').toString();
        if (line.isNotEmpty) {
          _blediyFeed.feedLine(line);
          final fix = _blediyFeed.lastEmitted;
          if (fix != null &&
              !identical(fix, _lastInjectedExternalFix) &&
              !_blediyFeed.shouldFallbackToPhoneGps()) {
            final receivedMs = DateTime.now().millisecondsSinceEpoch;
            final sampleMs = fix.sampleTimeMs ?? receivedMs;
            // SPP 文本通道同 BLE：断线重连补传的旧帧不追加进当前轨迹。
            final lastMs = rec.lastFixTimeMs;
            final staleReplay = lastMs > 0 && sampleMs + 1500 < lastMs;
            if (staleReplay) return;
            _lastInjectedExternalFix = fix;
            // dispose 时 _bleDataSub.cancel() 是异步的，队列里可能还有在途
            // 事件正在投递；此时 controller 已 close，再 add 会抛
            // "Bad state: Cannot add new events after calling close"。守住。
            if (!_externalFixController.isClosed) {
              _externalFixController.add(fix);
            }
            _blediyActive = true;
            final speedValid = fix.speedMps != null;
            await _handleAutoStartFix(
              TrackGeofenceSample(
                point: GeoPoint(fix.lat, fix.lon),
                timeMs: sampleMs,
                receivedMs: receivedMs,
                speedMs: speedValid ? fix.speedMps! : rec.curSpeed,
                hAccM: fix.hAcc,
              ),
            );
            rec.externalGpsActive = true;
            rec.onExternalFix(
              fix.lat,
              fix.lon,
              speedValid ? fix.speedMps! : rec.curSpeed,
              fix.bearingDeg ?? rec.curHeading,
              sampleMs,
              altM: fix.altitudeM,
              // 精度 / 卫星数必须带上：此前漏传导致界面“定位精度 —”，
              // 且贴路逻辑只能用 30m 兜底精度，把车贴到道路中心线。
              hAccM: fix.hAcc,
              vAccM: fix.vAcc,
              satCount: fix.satellites,
              speedValid: speedValid,
            );
            fedExternalFix = true;
          }
        }
      }
      // 排空时序：外接 GPS（BLE/SPP，25Hz）的定位点由此回调
      // 直接落点，不经过手机定位回调；此前排空只在手机定位事件里
      // 跑，实时显示最多滞后约 1 秒。在此同样触发一次排空，只改
      // 触发时机，不改排空逻辑、不改落点/存储频率（见 _drainLapTimer）。
      if (fedExternalFix) {
        await _drainLapTimer();
        final fix = _blediyFeed.latest!;
        final receivedMs = DateTime.now().millisecondsSinceEpoch;
        _handleAutoStopFix(
          TrackGeofenceSample(
            point: GeoPoint(fix.lat, fix.lon),
            timeMs: receivedMs,
            receivedMs: receivedMs,
            speedMs: fix.speedMps ?? rec.curSpeed,
            hAccM: fix.hAcc,
          ),
        );
      }
      // 硬件门槛心跳：记录最近定位时间与更新率，门槛据此放行。
      if (fedExternalFix) _markExternalFix();
      // 实时数据端口：外接 GPS 注入点同样推一份（与手机定位共用去重）。
      if (fedExternalFix) _telemetry.pushFix(rec, timer: liveLapTimer);
      // 街道语音：外接 GPS 定位同样刷新 GPS 看门狗（手机定位
      // 回调不经过外接路径；只刷新看门狗，不跑超速/里程等街道播报，
      // 那些仍以手机定位回调的 noteStreetLocation 为准）。
      if (fedExternalFix && rec.isRecording && !trackMode) {
        VoiceService.instance.noteExternalFix();
      }
      if (e['type'] == 'sppDisconnected') {
        _blediyFeed.reset();
        _blediyActive = false;
        rec.externalGpsActive = false;
        connectedExternalGpsAddress.value = null;
        if (externalGpsStatus.value.connected) {
          updateExternalGpsStatus(ExternalGpsStatus.disconnected);
        }
      }
      if (e['type'] == 'disconnected') {
        _blediyFeed.reset();
        _blediyActive = false;
        rec.externalGpsActive = false;
        connectedExternalGpsAddress.value = null;
        if (externalGpsStatus.value.connected) {
          updateExternalGpsStatus(ExternalGpsStatus.disconnected);
        }
      }
      rec.onBleData(e);
      // 自研硬件 / 第三方传感器电量：battery 事件走 BLE 私有通道，
      // 与手机电量各算一路，避免互相压制。
      if (e['type'] == 'battery' && e['value'] is num) {
        unawaited(VoiceService.instance.noteBatteryLevel(
          (e['value'] as num).toInt(),
          isHardware: true,
        ));
      }
      // 外接 GPS + 硬件 IMU 路径：V4.6 的定位不走手机回调，必须在这里
      // 用刚落地的传感器值补一次街道事件播报，否则急加速 / 急刹 /
      // 急变线 / 高G过弯对外接 GPS 用户永远不会触发。
      if (fedExternalFix && rec.isRecording && rec.calibrated && !trackMode) {
        final th = ModeThresholds.of(rec.mode);
        unawaited(VoiceService.instance.noteStreetDynamics(
          latG: rec.smoothLat,
          longG: rec.smoothLong,
          speedKmh: rec.curSpeed * 3.6,
          harshAccelG: th.harshAccel,
          harshBrakeG: th.harshBrake,
          harshCornerG: th.harshCorner,
        ));
      }
      if (e['type'] == 'connected') {
        bleConnected = e['address'] as String?;
        _bleConnectedName = (e['name'] ?? '').toString();
        if (bleConnected != null) {
          // 全局命令通道必须跟着当前连接走：设备页 / OTA 页会新建
          // FirmwareUpdateService，但首页标定等入口直接 new 服务实例，
          // 不在这里写地址就会一直是 no_address。
          BleDeviceLink.instance.address = bleConnected;
          unawaitedSaveBle(bleConnected!);
          unawaited(
            _onSavedDeviceConnected(bleConnected!, _bleConnectedName ?? ''),
          );
        }
      }
      if (e['type'] == 'servicesDiscovered') {
        // GATT 服务发现完成后补一次订阅：连接瞬间订阅常报 not_found。
        unawaited(_resubscribeExternalGps());
      }
      if (e['type'] == 'disconnected') {
        bleConnected = null;
        _bleConnectedName = null;
        if (BleDeviceLink.instance.address != null) {
          BleDeviceLink.instance.address = null;
        }
      }
      if (mounted) setState(() {});
    }, onError: (_) {});
    // 开机自动重连：已配对（已保存）的外接设备只要在开机广告，进 App
    // 就直接连上并订阅 NMEA，不必再走一遍扫描配对流程。
    unawaited(_autoReconnectSavedDevice());
  }

  /// 已保存的外接设备连上后：写入全局连接状态（设备中心未打开时
  /// 赛道门槛也能据此放行），并自动订阅 NMEA 特征。
  Future<void> _onSavedDeviceConnected(String addr, String eventName) async {
    try {
      final saved = await DeviceCenterStore.load();
      final hit = saved.where((d) => d.address == addr).toList();
      // 只认设备中心登记过的外接设备；功率计 / 心率带等小配件不冒充 GPS。
      if (hit.isEmpty) return;
      final device = hit.first;
      // iOS 的 connected 事件有时拿不到 peripheral.name，用设备中心保存的
      // 名字兜底，否则自研硬件会被当成第三方设备，不认 start/stop。
      if (_bleConnectedName == null || _bleConnectedName!.isEmpty) {
        _bleConnectedName = device.name;
      }
      connectedExternalGpsAddress.value = addr;
      if (!externalGpsStatus.value.connected) {
        updateExternalGpsStatus(
          ExternalGpsStatus(
            connected: true,
            deviceName: device.name.isNotEmpty
                ? device.name
                : (eventName.isNotEmpty ? eventName : addr),
            channel: 'ble',
          ),
        );
      }
      await _subscribeSaved(device);
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  /// 是否连着自研硬件（广播名带 DriveTrack）。只有自研硬件才认
  /// start/stop 等私有命令，第三方 NUS GPS / 心率带不能发。
  bool get _isDriveTrackHardware =>
      (_bleConnectedName ?? '').toLowerCase().contains('drivetrack');

  /// 让设备本地记录跟随 App 的录制生命周期：
  /// 开始录制时下发 start 建立新的 session 文件，结束时下发 stop 落盘。
  /// 只有连的是自研硬件才发；失败只记录，不影响手机端记录。
  Future<void> _syncDeviceSession(
    bool start, {
    DeviceLapLine? startLine,
    List<DeviceLapLine> sectorLines = const [],
  }) async {
    if (!_isDriveTrackHardware) return;
    final addr = bleConnected;
    if (addr == null || addr.isEmpty) return;
    try {
      final service = FirmwareUpdateService(address: addr);
      if (start) {
        await service.startDeviceRecording(
          startLine: startLine,
          sectorLines: sectorLines,
        );
      } else {
        await service.stopDeviceRecording();
      }
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  /// 把当前赛道包的起终点 / 分段点换算成固件可用的计时线（中心点 +
  /// 行车方向 + 判定半宽）。包缺失、离当前位置超过 500 m、或中心线
  /// 算不出方向时返回空，不编造计时线去触发错误圈速。
  (DeviceLapLine?, List<DeviceLapLine>) _deviceLapSetup() {
    final pkg = selectedPackage;
    final start = pkg?.start;
    if (pkg == null || start == null) {
      return (null, const <DeviceLapLine>[]);
    }
    final lat = rec.curLat;
    final lon = rec.curLon;
    if ((lat != 0 || lon != 0) &&
        haversineM(start.lat, start.lon, lat, lon) > 500) {
      return (null, const <DeviceLapLine>[]);
    }
    final centerline = pkg.centerline;
    if (centerline.length < 2) {
      return (null, const <DeviceLapLine>[]);
    }
    final sectors = pkg.sectorPoints.take(2).toList();
    final reversed = _deviceCenterlineReversed(pkg, sectors);
    final width = _trackSettings.crossingRadiusM;
    final minMs = _trackSettings.minLapSec * 1000;

    DeviceLapLine? lineFor(int index, GeoPoint point) {
      var tangent = tangentAtPoint(centerline, point);
      if (tangent == null) return null;
      if (reversed) {
        tangent = TrackDirection(-tangent.east, -tangent.north);
      }
      return DeviceLapLine(
        index: index,
        lat: point.lat,
        lon: point.lon,
        headingDeg: _headingDeg(tangent),
        halfWidthM: width,
        minLapMs: minMs,
      );
    }

    final startLine = lineFor(0, start);
    if (startLine == null) {
      return (null, const <DeviceLapLine>[]);
    }
    final sectorLines = <DeviceLapLine>[];
    if (_trackSettings.sectorMode == TrackSectorMode.threeSegment) {
      for (var i = 0; i < sectors.length; i++) {
        final line = lineFor(i + 1, sectors[i]);
        if (line != null) sectorLines.add(line);
      }
    }
    return (startLine, sectorLines);
  }

  /// 中心线是否按行车反方向排序：与 LapTimer 的纠正条件一致
  /// （两个分段点、沿中心线从起终点出发先遇到 S2 再遇到 S1）。
  bool _deviceCenterlineReversed(TrackPackage pkg, List<GeoPoint> sectors) {
    final start = pkg.start;
    if (start == null || sectors.length != 2) return false;
    final cl = pkg.centerline;
    if (cl.length < 2) return false;
    final f0 = centerlineFractionAt(cl, start);
    final f1 = centerlineFractionAt(cl, sectors[0]);
    final f2 = centerlineFractionAt(cl, sectors[1]);
    if (f0 == null || f1 == null || f2 == null) return false;
    final d1 = (f1 - f0) % 1.0;
    final d2 = (f2 - f0) % 1.0;
    return d1 > d2;
  }

  /// 东 / 北单位向量转真北航向（0°=北，顺时针）。
  double _headingDeg(TrackDirection t) {
    final deg = math.atan2(t.east, t.north) * 180 / math.pi;
    return deg < 0 ? deg + 360 : deg;
  }

  Future<void> _subscribeSaved(SavedDevice device) async {
    final addr = device.address;
    if (addr == null || addr.isEmpty) return;
    final service = device.serviceUuid.isNotEmpty
        ? device.serviceUuid
        : nordicUartServiceUuid;
    final tx = device.characteristicUuid.isNotEmpty
        ? device.characteristicUuid
        : nordicUartTxUuid;
    try {
      await Native.subscribeBleCharacteristic(addr, service, tx);
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  /// 服务发现完成 / 自动重连后补订阅；地址与已保存设备一致才订阅。
  Future<void> _resubscribeExternalGps() async {
    final addr = connectedExternalGpsAddress.value;
    if (addr == null || addr.isEmpty) return;
    try {
      final saved = await DeviceCenterStore.load();
      final hit = saved.where((d) => d.address == addr).toList();
      if (hit.isEmpty) return;
      await _subscribeSaved(hit.first);
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  /// 开机自动重连已保存的外接设备（只试第一台，BLE 单连接）。
  Future<void> _autoReconnectSavedDevice() async {
    try {
      final saved = await DeviceCenterStore.load();
      final targets = saved.where((d) => (d.address ?? '').isNotEmpty).toList();
      if (targets.isEmpty || externalGpsStatus.value.connected) return;
      final snap = await Native.checkPermissions();
      if (snap['bluetooth'] != true) return;
      final device = targets.first;
      await Native.setBleAutoReconnect(true);
      // 自动重连绝不能主动拉系统配对框；只有用户手动连接时才允许
      // 请求配对，避免设备开机进 App 就弹“PIN 码或配对密钥不正确”。
      await Native.connectBle(device.address!, requestBond: false);
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  /// 过线反馈：短震动 + 一帧全屏闪光（个人最佳绿、否则红）。
  /// 语音播报在调用点紧接着执行；三者同时出现，驾驶中不需要看屏。
  Color? _lapFlashColor;
  Timer? _lapFlashTimer;
  void _lapCrossingFeedback({required bool isBest, bool vibrate = true}) {
    if (!mounted) return;
    // 分级触感：普通过线走 lineCrossing，最佳圈走 newLapRecord 庆祝。
    if (vibrate) {
      if (isBest) {
        unawaited(AppHaptics.newLapRecord());
        // 新最快圈 Confetti 庆祝。
        setState(() {
          _confettiTrigger++;
          _confettiLabel = '新最快圈！';
        });
      } else {
        unawaited(AppHaptics.lineCrossing());
      }
    }
    _lapFlashTimer?.cancel();
    setState(
      () => _lapFlashColor = isBest
          ? const Color(0xFF22C55E)
          : const Color(0xFFE10600),
    );
    _lapFlashTimer = Timer(const Duration(milliseconds: 320), () {
      if (mounted) setState(() => _lapFlashColor = null);
    });
  }

  /// 外接定位的“最近一次定位时间 + 更新率”写入全局状态，供赛道硬件门槛判定。
  /// 1Hz 节流：外接点可能 25Hz，避免每个点都通知监听方重建。
  int _lastFixStatusMs = 0;
  void _markExternalFix() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastFixStatusMs < 1000) return;
    _lastFixStatusMs = now;
    final st = externalGpsStatus.value;
    if (!st.connected) return;
    updateExternalGpsStatus(
      st.copyWith(
        lastFixAtMs: now,
        sampleRateHz: _blediyFeed.hz,
        fixMode: _blediyFeed.latest?.fixMode,
      ),
    );
  }

  ({Lap? lap, List<TrackPoint> points}) _trackReference() {
    final timer = liveLapTimer;
    switch (_trackSettings.deltaReference) {
      case TrackDeltaReference.sessionBest:
        return (lap: timer?.bestLap, points: rec.points);
      case TrackDeltaReference.trackBest:
        final track = selectedTrack;
        if (track == null) return (lap: null, points: const <TrackPoint>[]);
        final hit =
            _trackHistoryBests[track.id] ??
            _trackHistoryBests['name:${track.nameCn}'];
        return hit == null
            ? (lap: null, points: const <TrackPoint>[])
            : (lap: hit.lap, points: hit.trip.points);
      case TrackDeltaReference.lapNumber:
        if (timer == null) return (lap: null, points: rec.points);
        for (final lap in timer.laps) {
          if (lap.counted && lap.number == _trackSettings.referenceLapNumber) {
            return (lap: lap, points: rec.points);
          }
        }
        return (lap: null, points: rec.points);
    }
  }

  // === Ghost 多参照源（第二阶段：切换单一 ghost + 同时开两个 ghost 对比作为后续扩展） ===

  GhostSourceProvider _currentGhostProvider() {
    return GhostSourceProvider(
      store: store,
      // Recorder 本身没 tripId（saveTrip 时才生成），空串不触发"排除当前 Trip"
      // 的过滤（见 GhostSourceProvider.loadTrackHistoryTrips）。
      currentTripId: '',
      trackId: selectedTrack?.id,
      mode: rec.mode,
    );
  }

  /// 当前有效的 GhostRef（_selectedGhostRef 优先，否则 fallback
  /// 到原 _trackReference）。统一供 ghostPos / HUD 读取。
  GhostRef? _effectiveGhostRef() {
    if (_selectedGhostRef != null) return _selectedGhostRef;
    final t = _trackReference();
    if (t.lap == null) return null;
    final slice = t.points.length >= 2 ? t.points : const <TrackPoint>[];
    if (slice.length < 2) return null;
    return GhostRef(
      source: GhostSource.sessionBest,
      lap: t.lap!,
      points: slice,
      label: '参照圈',
    );
  }

  /// 进入赛道模式后异步预热历史 Trip 列表，BottomSheet 第一次打开
  /// 时就有数据。防抖：同一赛道只加载一次，加载中不并发。
  Future<void> _ensureGhostHistoryLoaded() async {
    if (_ghostHistoryLoading) return;
    if (selectedTrack == null) return;
    final track = selectedTrack!;
    // 已经加载过（且 trackId 没变）就跳过。
    final sameLoaded =
        _trackHistoryTrips.isNotEmpty &&
        _trackHistoryTrips.first.trackId == track.id;
    if (sameLoaded) return;
    _ghostHistoryLoading = true;
    try {
      final prov = _currentGhostProvider();
      final trips = await prov.loadTrackHistoryTrips(maxCount: 15);
      if (!mounted) return;
      setState(() {
        _trackHistoryTrips = trips;
        _ghostHistoryLoading = false;
        // 默认选"今日最快"（sessionBest）——首次进入赛道模式时
        // 如果 timer 已有 bestLap，就用它初始化 _selectedGhostRef；
        // 否则保持 null（HUD 显示 "Ghost 关闭"）。
        if (_selectedGhostRef == null && liveLapTimer != null) {
          final sb = prov.sessionBestRef(
            points: rec.points,
            timer: liveLapTimer!,
          );
          if (sb != null) _selectedGhostRef = sb;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _ghostHistoryLoading = false);
    }
  }

  /// 当前可选 GhostRef 列表（UI BottomSheet 用）。
  List<GhostRef> _availableGhostRefs() {
    final timer = liveLapTimer;
    if (timer == null) return const [];
    final prov = _currentGhostProvider();
    return prov.collectAvailable(
      livePoints: rec.points,
      timer: timer,
      historyTrips: _trackHistoryTrips,
    );
  }

  /// 幽灵车按赛道进度的对齐上下文。
  ///
  /// 只有“已知赛道中心线 + 起终点 + 当前圈起点 + 当前圈至少两个点”才可用；
  /// 缺一条就返回 null，调用方回退旧的时间对齐，不假装能定位进度。
  ({double progress, List<GeoPoint> centerline, GeoPoint start, bool reversed})?
  _ghostSpatialContext() {
    final pkg = selectedPackage;
    final timer = liveLapTimer;
    if (pkg == null || !pkg.hasCenterline || pkg.start == null) return null;
    if (timer == null) return null;
    final lapStart = timer.currentLapStartMs;
    if (lapStart == null) return null;
    final now = rec.lastFixTimeMs > 0 ? rec.lastFixTimeMs : lapStart;
    final current = rec.points
        .where((p) => p.timeMs >= lapStart && p.timeMs <= now)
        .toList();
    if (current.length < 2) return null;
    final series = trackProgressSeries(
      centerline: pkg.centerline,
      start: pkg.start!,
      points: current,
      reversed: timer.centerlineReversed,
    );
    if (series.length < 2) return null;
    return (
      progress: series.last.progress,
      centerline: pkg.centerline,
      start: pkg.start!,
      reversed: timer.centerlineReversed,
    );
  }

  /// 同一赛道进度处的幽灵车位置；优先按中心线弧长，缺数据时返回 null。
  ({double lat, double lon, double headingDeg})? _ghostPositionSpatially(
    GhostRef ref,
  ) {
    final ctx = _ghostSpatialContext();
    if (ctx == null) return null;
    return ghostPositionAtProgress(
      centerline: ctx.centerline,
      start: ctx.start,
      referencePoints: ref.points,
      progress: ctx.progress,
      reversed: ctx.reversed,
    );
  }

  /// 车辆到 ghost 位置的球面距离（米）；null = 无 ghost / ghost 没算出来。
  double? _ghostDistanceM() {
    final ref = _effectiveGhostRef();
    final timer = liveLapTimer;
    if (ref == null || timer == null) return null;
    final curMs = timer.currentLapMs;
    if (curMs == null || curMs < 0) return null;
    final pos = ghostPositionAt(ref.points, curMs);
    if (pos == null) return null;
    if (rec.curLat == 0 || rec.curLon == 0) return null;
    return haversineDistanceM(rec.curLat, rec.curLon, pos.lat, pos.lon);
  }

  /// 实时 Delta：当前圈已用时长 − 参照圈“同一赛道进度”的已用时长。
  /// 为正 = 到这个位置比参照圈慢；为负 = 领先。
  ///
  /// 有已知中心线时走位置对齐（文章里说的 spatial alignment）：
  /// 比较的是相同弧长位置，不是相同墙钟时刻，也不是参照圈总圈速。
  /// 没有中心线 / 进度算不出来时回退旧的“当前用时 − 参照圈总圈速”，
  /// 并在界面文案上仍按旧口径显示，不冒称位置对齐。
  int? _ghostDeltaMs() {
    final ref = _effectiveGhostRef();
    final timer = liveLapTimer;
    if (ref == null || timer == null) return null;
    final curMs = timer.currentLapMs;
    if (curMs == null) return null;
    final ctx = _ghostSpatialContext();
    if (ctx != null) {
      final refElapsed = referenceElapsedMsAtProgress(
        centerline: ctx.centerline,
        start: ctx.start,
        referencePoints: ref.points,
        progress: ctx.progress,
        reversed: ctx.reversed,
      );
      if (refElapsed != null) return curMs - refElapsed;
    }
    return curMs - ref.lap.durationMs;
  }

  /// 赛中实时 Delta（按赛道位置的连续 delta，v1.9.1）：
  /// 当前圈跑到此刻的已用时长 − 参照圈跑到同一赛道进度的已用时长。
  /// 负值 = 此刻比参照圈快，正值 = 慢；每个定位点都会更新。
  ///
  /// 与旧的 liveDeltaMsFor（预测圈 − 最佳圈，分段级、段内常数）不同：
  /// 这是用户要的“此刻这个位置我比参照圈快/慢”。参照圈用
  /// _trackReference 的设置口径（本节最佳 / 历史最佳 / 指定圈），
  /// 点集必须是参照圈那一圈（lapSliceFrom 切出），不是整节轨迹。
  /// 有中心线才算得出进度；算不出返回 null，由调用方回退分段级 Delta。
  int? _livePositionDeltaMs() {
    final timer = liveLapTimer;
    final pkg = selectedPackage;
    if (timer == null || pkg == null || !pkg.hasCenterline || pkg.start == null) {
      return null;
    }
    final ref = _trackReference();
    if (ref.lap == null || ref.points.length < 2) return null;
    final lapStart = timer.currentLapStartMs;
    if (lapStart == null) return null;
    final now = rec.lastFixTimeMs > 0 ? rec.lastFixTimeMs : lapStart;
    final currentPoints = rec.points
        .where((p) => p.timeMs >= lapStart && p.timeMs <= now)
        .toList();
    if (currentPoints.length < 2) return null;
    final referencePoints = lapSliceFrom(ref.points, ref.lap!);
    if (referencePoints.length < 2) return null;
    return positionDeltaMs(
      centerline: pkg.centerline,
      start: pkg.start!,
      currentPoints: currentPoints,
      referencePoints: referencePoints,
      reversed: timer.centerlineReversed,
    );
  }

  /// 当前分段相对 ghost 参照圈的 delta（ms）。
  int? _currentSectorDeltaVsGhost() {
    final ref = _effectiveGhostRef();
    final timer = liveLapTimer;
    if (ref == null || timer == null) return null;
    final completed = timer.currentCompletedSectorsMs;
    final idx = completed.length; // 当前分段索引 = 已完成数
    if (idx >= ref.lap.sectorsMs.length) return null;
    var sumCurrent = 0;
    for (final s in completed) sumCurrent += s;
    final curElapsed = timer.currentSectorElapsedMs;
    if (curElapsed == null) return null;
    sumCurrent += curElapsed;
    var sumGhostBefore = 0;
    for (var i = 0; i < idx; i++) {
      sumGhostBefore += ref.lap.sectorsMs[i];
    }
    final ghostTargetEnd = sumGhostBefore + ref.lap.sectorsMs[idx];
    return sumCurrent - ghostTargetEnd;
  }

  String _trackReferenceLabel(S s) => switch (_trackSettings.deltaReference) {
    TrackDeltaReference.sessionBest => s.t(
      '参照：本节最佳圈',
      'Reference: session best',
    ),
    TrackDeltaReference.trackBest => s.t(
      '参照：本赛道历史最佳',
      'Reference: track history best',
    ),
    TrackDeltaReference.lapNumber => s.t(
      '参照：本节第 ${_trackSettings.referenceLapNumber} 圈',
      'Reference: session lap ${_trackSettings.referenceLapNumber}',
    ),
  };

  String _trackLiveInfoText(S s, {bool includeReference = true}) {
    final parts = <String>[if (includeReference) _trackReferenceLabel(s)];
    final target = _trackSettings.targetLapMs;
    final timer = liveLapTimer;
    if (target != null) {
      final reference = _trackReference().lap;
      final predicted = timer?.predictedLapMsVs(reference);
      Lap? last;
      if (timer != null) {
        for (final lap in timer.laps.reversed) {
          if (lap.counted) {
            last = lap;
            break;
          }
        }
      }
      final basis = predicted != null ? 'predicted' : 'last';
      final value = predicted ?? last?.durationMs;
      final delta = value == null ? null : value - target;
      final basisLabel = basis == 'predicted'
          ? s.t('预测差', 'predicted Δ')
          : s.t('上圈差', 'last lap Δ');
      parts.add(
        '${s.t('目标', 'Target')} ${LapTimer.formatLapTime(target)}'
        '${_showTrackDelta ? ' · $basisLabel ${LapTimer.formatDelta(delta)}' : ''}',
      );
    }
    final completed = timer?.laps.where((l) => l.counted).length ?? 0;
    final goal = trackSessionGoalProgress(
      _trackSettings,
      completedLaps: completed,
      elapsedMs: rec.elapsedMs,
    );
    if (goal.targetLaps != null) {
      final remaining = math.max(0, goal.targetLaps! - completed);
      parts.add(
        s.t(
          '本节 $completed/${goal.targetLaps} 圈 · 剩 $remaining 圈',
          'Session $completed/${goal.targetLaps} laps · $remaining left',
        ),
      );
    } else if (goal.remainingMs != null) {
      final remaining = goal.remainingMs!;
      parts.add(
        remaining <= 0
            ? s.t('本节目标时长已完成', 'Session duration goal reached')
            : s.t(
                '本节剩余 ${fmtDur(remaining)}',
                'Session ${fmtDur(remaining)} left',
              ),
      );
    }
    return parts.join('\n');
  }

  void _maybeSessionGoalReminder() {
    if (_sessionGoalReminderSent || !_trackSettings.sessionGoalReminder) return;
    final completed = liveLapTimer?.laps.where((l) => l.counted).length ?? 0;
    final goal = trackSessionGoalProgress(
      _trackSettings,
      completedLaps: completed,
      elapsedMs: rec.elapsedMs,
    );
    if (!goal.reminderDue) return;
    _sessionGoalReminderSent = true;
    final isLaps = goal.targetLaps != null;
    if (mounted) {
      showAppNotice(
        context,
        isLaps
            ? S
                  .of(context)
                  .t('本节目标还剩最后 1 圈', 'One lap left in your session goal')
            : S
                  .of(context)
                  .t('本节目标还剩最后 1 分钟', 'One minute left in your session goal'),
        AppNoticeKind.warning,
      );
    }
    if (_trackSettings.lapVoiceMode != TrackLapVoiceMode.off) {
      unawaited(
        VoiceService.instance.announceSessionGoalReminder(laps: isLaps),
      );
    }
  }

  /// 排空时序：手机定位回调与外接 GPS 回调共用的 LapTimer
  /// 喂点排空。只触发排空：把 rec.points 里尚未喂入的点逐点喂给
  /// LapTimer（循环见顶层 drainLapTimerPoints，与排空
  /// 循环逐行一致），不改排空逻辑、不改轨迹落点频率、不改存储频率。
  /// 圈速本身不受影响（addPoint 用点 timeMs 计时）。
  /// 外接 GPS（BLE/SPP，25Hz）下定位点不经过手机定位回调，
  /// 此前实时显示最多滞后约 1 秒，故外接数据回调里同样调一次
  /// 本方法。[_lapDrainRunning] 防并发：两次排空若同时在途，
  /// 第二次直接返回（在途那次恢复时已能看到全部已落点，不会丢点）；
  /// 否则两次排空可能各建一个 LapTimer，后建的会顶掉已喂点的那个，
  /// 造成计时丢失。
  Future<void> _drainLapTimer() async {
    // 赛道自动暂停中也要排空：定位点在自动暂停时继续落点，LapTimer
    // 靠这些点自己暂停 / 恢复计时（3 秒停车暂停、5 km/h 以上恢复），
    // 排空一停，计时器的自动恢复就收不到起步点。
    if (!trackMode ||
        selectedTrack == null ||
        (!rec.isRecording && !rec.isAutoPaused) ||
        rec.points.isEmpty)
      return;
    if (_lapDrainRunning) return;
    _lapDrainRunning = true;
    try {
      liveLapTimer ??= await _buildLapTimer();
      // 实时数据端口拿到同一份计时器（1Hz state 帧读当前圈 / 最佳圈）。
      _telemetry.timer = liveLapTimer;
      final prevBest = liveLapTimer!.bestLap?.durationMs;
      final prevLapCount = liveLapTimer!.laps.length;
      // 赛道语音新增：发车圈过线（开始计时）与分段 Delta
      // 播报。排空前记下旧状态，排空后只报新增的部分，不重复报。
      final prevCrossed = liveLapTimer!.hasCrossedStartLine;
      final prevSectorCount = liveLapTimer!.currentCompletedSectorsMs.length;
      _lapFedCount = drainLapTimerPoints(
        liveLapTimer!,
        rec.points,
        _lapFedCount,
      );
      // 计时真正开始（第一次过起终点线）后，才允许赛道自动暂停：
      // 起跑线前等待不暂停（见 Recorder.trackAutoPauseTick）。
      if (liveLapTimer!.hasCrossedStartLine) rec.trackTimingStarted = true;
      final lapCompleted = liveLapTimer!.laps.length > prevLapCount;
      final voiceMode = _trackSettings.lapVoiceMode;
      // 实时数据端口：计时真正开始时推一次 session 事件（与语音策略无关）。
      if (!prevCrossed && liveLapTimer!.hasCrossedStartLine) {
        _telemetry.pushSession('timing_started');
      }
      if (!prevCrossed &&
          liveLapTimer!.hasCrossedStartLine &&
          voiceMode == TrackLapVoiceMode.everyLap) {
        VoiceService.instance.announceTimingStarted();
      }
      // 分级触感：delta 翻转 / 破分段紫 状态缓存（跨排空有效）。
      double _lastDeltaMs = 0;
      // 分段 Delta 与直播使用同一参照圈；分段进度始终推给实时数据端口，
      // 语音播报仍只在“每圈播报 + 分段语音”策略下启用。
      if (!lapCompleted) {
        final done = liveLapTimer!.currentCompletedSectorsMs.length;
        final deltas = liveLapTimer!.currentSectorDeltasVs(
          _trackReference().lap,
        );
        for (var i = prevSectorCount; i < done; i++) {
          final d = i < deltas.length ? deltas[i] : null;
          _telemetry.pushSector(
            index: i,
            deltaMs: d,
            bestMs: liveLapTimer!.bestLap?.durationMs,
          );
          // 分级触感：破分段紫（delta < -100ms 明显快于参照）。
          if (d != null && d < -100) unawaited(AppHaptics.segmentPurple());
          // delta 正负翻转（被反超）。
          if (d != null && _lastDeltaMs > 0 && d < 0) {
            unawaited(AppHaptics.deltaFlip());
          }
          if (voiceMode == TrackLapVoiceMode.everyLap &&
              _trackSettings.sectorDeltaVoice &&
              d != null) {
            VoiceService.instance.announceSector(sectorIndex: i, deltaMs: d);
          }
          if (d != null) _lastDeltaMs = d.toDouble();
        }
      }
      if (lapCompleted) {
        var bestBefore = prevBest;
        final newLaps = liveLapTimer!.laps.skip(prevLapCount).toList();
        for (final done in newLaps) {
          final previousBest = bestBefore;
          final isBest =
              done.counted &&
              (previousBest == null || done.durationMs < previousBest);
          // 实时数据端口：每圈都推（含停留不计圈 / 进站出站），
          // 工程师按 dwell / kind 自行过滤。
          _telemetry.pushLap(done, isBest: isBest, bestMs: previousBest);
          if (!done.counted) continue;
          if (isBest) {
            bestBefore = done.durationMs;
            // 最佳圈语音与震动统一走 Notifier，两个开关不再失效。
            unawaited(
              BestLapNotifier.notifyBestLap(
                settings: _trackSettings,
                voice: VoiceService.instance,
                lap: done,
              ),
            );
          } else if (voiceMode == TrackLapVoiceMode.everyLap) {
            VoiceService.instance.announceLap(
              lapNumber: done.number,
              lapMs: done.durationMs,
              deltaVsBestMs: done.durationMs - previousBest!,
            );
          }
          // 分级触感：累计圈数喂给疲劳监控（完成一圈即累加）。
          _fatigue.markLapDone(lapNumber: done.number);
          // 最佳圈震动由 Notifier 控制；普通圈保留既有过线震动。
          _lapCrossingFeedback(isBest: isBest, vibrate: !isBest);
        }
      }
      _maybeSessionGoalReminder();
    } finally {
      _lapDrainRunning = false;
    }
  }

  Future<LapTimer> _buildLapTimer() async {
    final ts = await TrackSettingsStore.load();
    final args = ts.lapTimerArgs;
    // 赛道包起终点 / 分段点：仅当用户确实在该赛道附近（包起终点与
    // 记录首点 < 500m）才采用；否则回落记录首点（旧行为），避免
    // 在错误地点永远触发不了圈。无包起终点时同样回落旧行为。
    var startFinish = GeoPoint(rec.points.first.lat, rec.points.first.lon);
    var sectors = const <GeoPoint>[];
    final pkg = selectedPackage;
    // 维修区入口/出口（包 pitIn/pitOut，null = 待核）。
    // 只在包起终点/分段点同一 500m 门控内采用，门控外传 null；
    // 中心线传入逻辑不动（仍走 lapTimerCenterlineForPackage）。
    GeoPoint? pitIn;
    GeoPoint? pitOut;
    final packageStart = pkg?.start;
    if (pkg != null && packageStart != null && rec.points.isNotEmpty) {
      final d = haversineM(
        packageStart.lat,
        packageStart.lon,
        rec.points.first.lat,
        rec.points.first.lon,
      );
      if (d < 500) {
        startFinish = packageStart;
        sectors = ts.sectorMode == TrackSectorMode.threeSegment
            ? pkg.sectorPoints
            : const <GeoPoint>[];
        pitIn = pkg.pitIn;
        pitOut = pkg.pitOut;
      }
    }
    return LapTimer(
      startFinish: startFinish,
      crossingRadiusM: args.crossingRadiusM,
      minLapMs: args.minLapMs,
      dwellThresholdMs: args.dwellThresholdMs,
      dwellSpeedMs: args.dwellSpeedMs,
      countFirstLap: args.countFirstLap,
      countOutLaps: args.countOutLaps,
      countInLaps: args.countInLaps,
      // 赛道自动暂停：停车低于 2 km/h 满 3 秒暂停计时，
      // 车速回升到 5 km/h 以上恢复（迟滞防抖动）；与 Recorder 的
      // 赛道自动暂停同口径，两边一起停、一起恢复（见 track_timing.dart）。
      autoPauseThresholdMs: 3000,
      autoPauseSpeedMs: 2 / 3.6,
      autoResumeSpeedMs: 5 / 3.6,
      sectorPoints: sectors,
      pitIn: pitIn,
      pitOut: pitOut,
      // 越线检测接线：包中心线由此传入（起终点/分段点
      // 采用门控内的包才传，见 lapTimerCenterlineForPackage）；
      // 无包/无中心线时传 null，LapTimer 回落半径法。
      centerline: lapTimerCenterlineForPackage(
        pkg,
        GeoPoint(rec.points.first.lat, rec.points.first.lon),
      ),
    );
  }

  Future<void> _syncTrackAutomation() async {
    if (rec.state != RecState.idle ||
        !_trackSettings.autoStart ||
        !trackMode ||
        selectedTrack == null ||
        selectedPackage?.start == null) {
      return;
    }
    await _requestPerm();
    if (!permGranted || rec.state != RecState.idle) return;
    try {
      await Native.startLocation();
    } catch (_) {
      if (mounted) {
        showAppNotice(
          context,
          S
              .of(context)
              .t(
                '自动开始待命失败：无法启动定位',
                'Auto-start standby failed: location unavailable',
              ),
          AppNoticeKind.warning,
        );
      }
    }
  }

  /// 街道模式自动化：持续行驶提示 / 路段限速 / 停车降频。
  /// 只在手机与外接 GPS 两条定位流共用；赛道模式不跑。
  void _handleStreetAutomation(Map<String, dynamic> e) {
    if (trackMode) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final speedKmh = ((e['speed'] as num?)?.toDouble() ?? 0) * 3.6;
    if (!rec.isRecording && rec.state == RecState.idle) {
      if (appPrefs.autoStartPrompt) {
        if (_autoStartMonitor.tick(speedKmh: speedKmh, nowMs: now)) {
          unawaited(Native.showStartSuggestion());
        }
      } else if (_autoStartMonitor.hinted) {
        _autoStartMonitor.reset();
      }
    } else if (_autoStartMonitor.hinted) {
      // 已开始记录：撤回仍挂在通知栏的提示。
      _autoStartMonitor.reset();
      unawaited(Native.cancelStartSuggestion());
    }
    if (now - _lastSpeedLimitCalcMs >= 2000) {
      _lastSpeedLimitCalcMs = now;
      _refreshSegmentSpeedLimit(now);
    }
    VoiceService.instance.setSegmentLimitKmh(
      _speedLimitAdvisor.effectiveLimitKmh(nowMs: now),
      fromSegment: _speedLimitAdvisor.segmentActive(nowMs: now),
    );
    // 停车降频：30 秒未移动 → 1Hz；车速回到 5km/h → 恢复请求档位。
    if (rec.isRecording) {
      if (speedKmh >= 5) {
        _parkedSinceMs = null;
        if (_rateParked) {
          _rateParked = false;
          unawaited(LocationRateController.instance.setParked(false));
        }
      } else {
        _parkedSinceMs ??= now;
        if (!_rateParked && now - _parkedSinceMs! >= 30000) {
          _rateParked = true;
          unawaited(LocationRateController.instance.setParked(true));
        }
      }
    } else if (_rateParked) {
      _rateParked = false;
      _parkedSinceMs = null;
      unawaited(LocationRateController.instance.setParked(false));
    }
  }

  /// 用缓存路网里最近一条带 maxspeed 的道路更新路段限速。
  /// 2 秒一次、只读缓存，不发网络。
  void _refreshSegmentSpeedLimit(int nowMs) {
    final ways = _roadNetworkCache.current;
    if (ways == null || ways.isEmpty) {
      _speedLimitAdvisor.updateSegment(null, nowMs: nowMs);
      return;
    }
    final lat = rec.curLat;
    final lon = rec.curLon;
    if (lat == 0 && lon == 0) return;
    double bestD = 30;
    double? bestLimit;
    for (final w in ways) {
      final kmh = w.maxspeedKmh;
      if (kmh == null) continue;
      for (final p in w.points) {
        final d = haversineM(lat, lon, p.$1, p.$2);
        if (d <= bestD) {
          bestD = d;
          bestLimit = kmh;
        }
      }
    }
    _speedLimitAdvisor.updateSegment(
      bestLimit,
      nowMs: nowMs,
      source: bestLimit == null ? '' : 'OSM',
    );
  }

  Future<void> _handleAutoStartFix(TrackGeofenceSample sample) async {
    final start = selectedPackage?.start;
    if (_autoStartInProgress ||
        rec.state != RecState.idle ||
        !_trackSettings.autoStart ||
        !trackMode ||
        selectedTrack == null ||
        start == null) {
      return;
    }
    if (!_trackGeofence.updateStart(
      sample,
      start,
      _trackSettings.crossingRadiusM,
    )) {
      return;
    }
    _autoStartInProgress = true;
    try {
      await _beginRecording(rec.mode);
      if (rec.isRecording && mounted) {
        showAppNotice(
          context,
          S
              .of(context)
              .t(
                '已通过起终点围栏确认，自动开始记录',
                'Start/finish geofence confirmed; recording started',
              ),
          AppNoticeKind.success,
        );
      }
    } finally {
      _autoStartInProgress = false;
    }
  }

  void _handleAutoStopFix(TrackGeofenceSample sample) {
    final pkg = selectedPackage;
    if (_autoStopInProgress ||
        !rec.isRecording ||
        !_trackSettings.autoStop ||
        !trackMode ||
        pkg == null ||
        pkg.centerline.length < 2 ||
        liveLapTimer?.hasCrossedStartLine != true) {
      return;
    }
    if (!_trackGeofence.updateStop(sample, pkg.centerline)) return;
    _autoStopInProgress = true;
    if (mounted) {
      showAppNotice(
        context,
        S
            .of(context)
            .t(
              '已持续离开赛道，自动结束并保存记录',
              'You left the track; recording will stop and save',
            ),
        AppNoticeKind.warning,
      );
    }
    unawaited(() async {
      try {
        await _endTrip();
      } finally {
        _autoStopInProgress = false;
        _trackGeofence.resetStop();
      }
    }());
  }

  /// 模式切换只改 rec.mode，不触碰记录流程；记录中不展示模式切换器。
  ///
  /// 第三档为卡丁车（历史骑行行程仍可打开）；
  /// 卡丁车等价于进入赛道模式，进入前必须先通过硬件门槛。
  void _selectMode(TripMode m) {
    if (rec.mode == m) {
      // 模式已经是它，但页面可能还没翻到位（例如动画被打断）：补一次翻页。
      final i = kHomeModes.indexOf(m);
      if (i >= 0 && _modeController.hasClients) {
        final cur = (_modeController.page ?? i.toDouble()).round();
        if (cur != i) {
          _modeController.animateToPage(
            i,
            duration: const Duration(milliseconds: 350),
            curve: Curves.easeInOut,
          );
        }
      }
      return;
    }
    if (m == TripMode.kart && !_requireTrackHardware()) return;
    final i = kHomeModes.indexOf(m);
    if (i < 0) return;
    // 点击即落状态（不再等 onPageChanged），并记录目标模式：
    // 翻页动画途经的中间页不写回 rec.mode，避免 car→kart 时先闪成 moto。
    setState(() {
      _pendingMode = m;
      if (m == TripMode.kart) {
        trackMode = true;
        rec.roadSnapEnabled = false;
      }
      // 本次 setState 已经覆盖模式变化，先记下，避免 rec 通知再触发一次整页重建。
      _lastUiMode = m;
      rec.setMode(m);
    });
    _pendingModeTimer?.cancel();
    _pendingModeTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted && _pendingMode == m) setState(() => _pendingMode = null);
    });
    if (_modeController.hasClients) {
      _modeController.animateToPage(
        i,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeInOut,
      );
    }
  }

  /// 赛道 / 卡丁的硬件门槛：未就绪时弹说明并返回 false。
  /// 自用调试模式可直接放行，设置页开关可随时恢复正常模式。
  bool _requireTrackHardware() {
    final st = externalGpsStatus.value;
    if (kHardwareGateBypass || appPrefs.debugMode || st.hardwareReady)
      return true;
    _showHardwareGateSheet(st);
    return false;
  }

  /// 开录前的“赛道已选定”门槛（对三种模式统一）。
  ///
  /// - 街道模式（trackMode=false）：不拦。
  /// - 已选到可用赛道包：放行。
  /// - 卡丁车：没有可用赛道就进卡丁车准备页选择或创建（原有行为）。
  /// - 汽车 / 摩托：选了赛道模式却没有选中赛道，说明多半是没搜到自己所在的
  ///   赛道。此前会静默退回街道记录页，用户以为在跑赛道、其实没有起终点与
  ///   圈速。现在改为拦下并引导“实录建赛道 / 卫星图绘制 / 选已有赛道”。
  bool _requireTrackReady(TripMode mode) {
    if (!trackMode) return true;
    final problem = kartTrackProblem(selectedPackage);
    if (problem == null) return true;
    if (mode == TripMode.kart) {
      if (mounted) {
        showAppNotice(
          context,
          '$problem。可在卡丁车准备页选择或创建赛道',
          AppNoticeKind.warning,
        );
      }
      _openKartPrep();
      return false;
    }
    if (mounted) _showNoTrackSheet(mode);
    return false;
  }

  /// 汽车 / 摩托在赛道模式下赛道不完整时的引导弹层。
  /// 不提供“就这么录”的入口：没有起终点就没有圈速，录成街道行程会误导用户。
  ///
  /// 区分“没选”和“选了但缺数据”。此前无论是否已选赛道都写
  /// “还没有选定赛道”，用户明明选过仍被这句话误导；现在给出真实缺失项，
  /// 并直接提供补全入口。
  void _showNoTrackSheet(TripMode mode) {
    final modeName = mode == TripMode.moto ? '摩托' : '汽车';
    final pkg = selectedPackage;
    final problem = kartTrackProblem(pkg);
    final pickedButIncomplete = pkg != null && problem != null;
    final title = pickedButIncomplete ? '已选赛道还缺必要数据' : '$modeName赛道模式：还没有选定赛道';
    final body = pickedButIncomplete
        ? '「${pkg.nameCn}」$problem。补全中心线与起终点后即可用于计时，'
              '无需重新跑一圈。'
        : '赛道库里没找到你所在的赛道时，可以直接实录自建：沿赛道跑完一圈，'
              '系统会用这圈的轨迹闭合出中心线与起终点，之后就能计时。';
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141414),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              body,
              style: const TextStyle(
                fontSize: 13,
                height: 1.5,
                color: Colors.white70,
              ),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton.icon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  if (pickedButIncomplete) {
                    unawaited(_editTrackPackage(pkg));
                  } else {
                    unawaited(
                      _openCustomTrackCreator(CustomTrackMethod.measured),
                    );
                  }
                },
                icon: Icon(
                  pickedButIncomplete ? Icons.edit_road : Icons.route,
                  size: 18,
                ),
                label: Text(pickedButIncomplete ? '补全当前赛道' : '实录建赛道（跑一圈自动闭合）'),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      if (pickedButIncomplete) {
                        _openTrackCatalogSheet();
                      } else {
                        unawaited(
                          _openCustomTrackCreator(CustomTrackMethod.satellite),
                        );
                      }
                    },
                    child: Text(pickedButIncomplete ? '重新选择赛道' : '卫星图绘制'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      if (pickedButIncomplete) {
                        unawaited(
                          _openCustomTrackCreator(CustomTrackMethod.measured),
                        );
                      } else {
                        _openTrackCatalogSheet();
                      }
                    },
                    child: Text(pickedButIncomplete ? '实测重建' : '选已有赛道'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.center,
              child: TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(S.current.t('取消', 'Cancel')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 编辑已选中的赛道包，保存后写库并保持选中。
  Future<void> _editTrackPackage(TrackPackage pkg) async {
    await Navigator.push<void>(
      context,
      DtPageRoute(
        builder: (_) => TrackPackageEditorPage(
          package: pkg,
          onSave: (updated) async {
            try {
              await TrackLibraryService.instance.savePackage(updated);
              if (!mounted) return;
              setState(() {
                trackMode = true;
                rec.roadSnapEnabled = false;
                selectedTrack = trackInfoForPackage(updated);
                selectedPackage = updated;
              });
              _trackGeofence.reset();
              unawaited(_syncTrackAutomation());
              showAppNotice(
                context,
                '赛道已更新：${updated.nameCn}',
                AppNoticeKind.success,
              );
            } catch (_) {
              if (mounted) {
                showAppNotice(context, '赛道保存失败，请重试', AppNoticeKind.error);
              }
            }
          },
        ),
      ),
    );
  }

  /// 当前可用于建赛/匹配的定位点；未就绪时返回 null（不猜测）。
  GeoPoint? _currentFixGeoPoint() {
    final fix = _blediyFeed.latest;
    final at =
        _blediyFeed.lastFixAt?.millisecondsSinceEpoch ??
        externalGpsStatus.value.lastFixAtMs;
    if (!external3DFixReady(fix, at)) return null;
    return GeoPoint(fix!.lat, fix.lon);
  }

  void _showHardwareGateSheet(ExternalGpsStatus st) {
    final String reason;
    if (!st.connected) {
      reason = '赛道与卡丁计时需要连接外接定位硬件。手机 GPS 的采样与精度受机型限制，无法保证圈速精度。';
    } else if (st.binaryOnly) {
      reason = '当前连接的是二进制协议设备，协议尚未支持解析，暂时不能用于计时。';
    } else if (st.lastFixAtMs <= 0) {
      reason = '设备已连接，但还没收到定位数据。请到空旷处等待定位后再试。';
    } else if (st.sampleRateHz > 0 && st.sampleRateHz < 5) {
      reason = '当前定位约 ${st.sampleRateHz.toStringAsFixed(0)}Hz，低于赛道计时要求的 5Hz。';
    } else {
      reason = '定位数据已中断，请检查设备连接与定位状态。';
    }
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141414),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('需要连接硬件',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              reason,
              style: const TextStyle(
                fontSize: 13,
                height: 1.5,
                color: Colors.white70,
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: Text(S.current.t('稍后', 'Later')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _openDeviceCenter();
                    },
                    child: Text(S.current.t('去连接设备', 'Connect device')),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 底部导航五页同壳：0 首页 / 1 设备 / 2 记录 / 3 动态 / 4 我的。
  /// 设备中心不再 push 独立路由，切 tab 走同一个 PageView。
  /// 点导航时页面滑过去，药丸由 _tabDrag 跟手 + 松手 Q 弹收位。
  void _goTab(int i) {
    if (i < 0 || i > 4 || i == tab) return;
    setState(() => tab = i);
    if (_tabController.hasClients) {
      _tabController.animateToPage(
        i,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    }
  }

  /// 底栏长按/横拖时，让外层 PageView 与选中药丸使用同一个连续页码。
  void _onNavDrag(double page) {
    final p = page.clamp(0.0, 4.0).toDouble();
    _tabDrag.value = p;
    if (!_tabController.hasClients) return;
    final position = _tabController.position;
    if (!position.hasViewportDimension || !position.hasContentDimensions) {
      return;
    }
    final pixels = (p * position.viewportDimension)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    position.jumpTo(pixels);
  }

  /// 松手后无论是否已跨过 onPageChanged，都从当前连续位置吸附到目标页。
  void _finishNavDrag(int i) {
    if (i < 0 || i > 4) return;
    if (tab != i) setState(() => tab = i);
    _tabDrag.value = null;
    if (_tabController.hasClients) {
      _tabController.animateToPage(
        i,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    }
  }

  /// 只处理 PageView 自己的横向滚动（depth 0），页内的纵向列表忽略。
  /// 直接由 metrics 计算连续页码，同时覆盖手指拖动与 animateToPage。
  bool _onTabScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    double? pageFromMetrics() {
      final viewport = n.metrics.viewportDimension;
      if (viewport <= 0) return null;
      return (n.metrics.pixels / viewport).clamp(0.0, 4.0).toDouble();
    }

    if (n is ScrollStartNotification || n is ScrollUpdateNotification) {
      _tabDrag.value =
          pageFromMetrics() ?? _tabController.page ?? tab.toDouble();
    } else if (n is ScrollEndNotification) {
      _tabDrag.value = null;
    }
    return false;
  }

  void _toggleMenu() {
    if (_menuAnim.value > 0.5) {
      _menuAnim.reverse();
    } else {
      _menuAnim.forward();
    }
  }

  void _closeMenu() {
    if (_menuAnim.value > 0) _menuAnim.reverse();
  }

  void _menuAction(VoidCallback action) {
    _closeMenu();
    Future.microtask(action);
  }

  // 菜单“安全说明”：改推独立免责声明页（disclaimer_page.dart）；
  // 关于页已不再放安全 / 免责区（见 about_page.dart）。
  // 方法名不用 _showSafety：该名已被开始记录前的安全守则流程占用。
  void _openSafetySection() {
    Navigator.push(
      context,
      DtPageRoute(builder: (_) => const DisclaimerPage()),
    );
  }

  // 关于是独立路由页（AboutPage），
  // 只在左拉菜单里，点进同一页。
  void _showAbout() {
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => AboutPage(
          // 版本号唯一来源：构建脚本从 pubspec.yaml 注入
          // APP_VERSION / APP_VERSION_CODE，AboutPage 默认值即取这两个常量。
          versionName: kAppVersionName,
          versionCode: kAppVersionCode,
          packageName: 'com.chixi.drive_track',
          channelLabel: '正式版',
          displayFont: appPrefs.displayFont,
          appIconKey: appPrefs.appIcon,
          updateConfig: const UpdateConfig.domestic(),
          onOpenBackup: () => Navigator.push(
            context,
            DtPageRoute(builder: (_) => DataExportPage(store: store)),
          ),
        ),
      ),
    );
  }

  /// 常亮开关：原生返回 false/抛错时不改 _keepScreenOnActual
  /// 为开启；关闭失败时保持旧值（flag 大概率仍在），不谎报已关闭。
  /// 另：FLAG_KEEP_SCREEN_ON 只属于当前窗口，Activity 销毁即失效，
  /// 这里的 dispose 关闭只是双保险，绝不让常亮在 App 退出后残留。
  Future<bool> _setKeepScreenOn(bool enable) async {
    try {
      final ok = await Native.setKeepScreenOn(enable);
      if (!mounted) return ok;
      setState(() {
        if (ok) {
          _keepScreenOnActual = enable;
          _keepScreenOnFailed = false;
        } else if (enable) {
          _keepScreenOnFailed = true;
        }
      });
      return ok;
    } catch (_) {
      if (mounted && enable) setState(() => _keepScreenOnFailed = true);
      return false;
    }
  }

  /// GoPro 快门状态变化：只在「本趟视频来源是 GoPro」时同步 REC 图标，
  /// 避免影响手机录像路径。相机页/记录页任一处停止录像都能同步红点。
  void _onGoproRecordingChanged() {
    if (!mounted || !_videoSourceIsGopro) return;
    final active = GoProRecorder.instance.recording.value;
    if (videoActive == active) return;
    setState(() => videoActive = active);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    GoProRecorder.instance.recording.removeListener(_onGoproRecordingChanged);
    unawaited(_videoStateSub?.cancel());
    if (_keepScreenOnActual) Native.setKeepScreenOn(false);
    _menuAnim.dispose();
    _liveTick.dispose();
    _modeController.dispose();
    _tabController.dispose();
    _tabDrag.dispose();
    _pendingModeTimer?.cancel();
    _recMapPageController.dispose();
    _lapFlashTimer?.cancel();
    _locSub?.cancel();
    _senSub?.cancel();
    _bleDevSub?.cancel();
    _bleDataSub?.cancel();
    unawaited(_externalFixController.close());
    _draftTimer?.cancel();
    _telemetry.dispose();
    rec.dispose();
    super.dispose();
  }

  /// 天气根因（查到的三点，修法对应下面三个方法）：
  /// ① _init 从不启动定位、从不拉天气：定位只在标定表/开录时才
  ///    startLocation，天气只在 locationStream 事件里 _maybeWeather
  ///    触发——刚进首页无定位事件时 weather 恒为 null，于是首屏
  ///    直接显示“天气未获取”，哪怕权限早已授予；
  /// ② 权限回调后没重拉：PermissionGate 走完授权不通知 HomePage，
  ///    HomePage 也没有 resumed 监听，设置页里刚给的权限要等下次
  ///    定位事件才生效；
  /// ③ 失败状态被缓存：旧 _maybeWeather 失败时不置任何失败标志，
  ///    weather 仍为 null，界面无法区分“加载中”与“已失败”，
  ///    也没有上次天气缓存可先显示。
  /// 修法：进首页权限已给即 startLocation + 立即拉取并显示加载态；
  /// resumed 与 _requestPerm 授予后都重拉；失败才置 weatherFailed
  /// 并给重试入口；有缓存先显示缓存 + “更新中…”；无权限时不拉
  /// 也不假装有天气（无缓存时仍显示未获取，但那是真实无权限态）。
  Future<void> _loadCachedWeather() async {
    try {
      final dir = await Native.getFilesDir();
      final f = File('$dir/weather_cache.json');
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      weather = WeatherInfo(
        (j['temp'] as num?)?.toDouble() ?? 0,
        (j['windSpeed'] as num?)?.toDouble() ?? 0,
        (j['windDir'] as num?)?.toDouble() ?? 0,
        (j['visibility'] as num?)?.toDouble() ?? 0,
        (j['code'] as num?)?.toInt() ?? 0,
        (j['precipProb'] as num?)?.toDouble() ?? 0,
        (j['summary'] as String?) ?? '',
      );
      weatherLat = (j['lat'] as num?)?.toDouble();
      weatherLon = (j['lon'] as num?)?.toDouble();
      weatherMs = (j['ms'] as num?)?.toInt() ?? 0;
      weatherFromCache = true;
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  Future<void> _saveCachedWeather() async {
    if (weather == null || weatherLat == null || weatherLon == null) return;
    try {
      final dir = await Native.getFilesDir();
      await File('$dir/weather_cache.json').writeAsString(
        jsonEncode({
          'lat': weatherLat,
          'lon': weatherLon,
          'ms': weatherMs,
          'temp': weather!.temp,
          'windSpeed': weather!.windSpeed,
          'windDir': weather!.windDir,
          'visibility': weather!.visibility,
          'code': weather!.code,
          'precipProb': weather!.precipProb,
          'summary': weather!.summary,
        }),
      );
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
  }

  Future<void> _triggerWeatherOnLaunch() async {
    try {
      final status = await Native.checkPermissions();
      permGranted = (status['location'] == true);
    } catch (_) {
      permGranted = false;
    }
    if (!mounted) return;
    if (!permGranted) {
      // 无权限：不拉取、不假装有天气；有缓存时仍可显示缓存旧数据。
      setState(() => weatherLoading = false);
      return;
    }
    // 10 分钟新鲜度 + 位置短路——已有天气且在 10 分钟内
    // （且未移出缓存坐标 10 km）时不重拉，直接用缓存天气。
    if (weather != null &&
        !weatherNeedsRefresh(
          hasWeather: true,
          weatherMs: weatherMs,
          nowMs: DateTime.now().millisecondsSinceEpoch,
          cachedLat: weatherLat,
          cachedLon: weatherLon,
          lat: weatherLat,
          lon: weatherLon,
        )) {
      setState(() => weatherLoading = false);
      return;
    }
    setState(() => weatherLoading = true);
    try {
      await Native.startLocation();
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
    // 有缓存坐标时不等首次定位事件，立即用缓存坐标拉一次；
    // 定位拿到后 locationStream 还会再触发一次刷新。
    if (weatherLat != null && weatherLon != null) {
      await _fetchWeatherAt(weatherLat!, weatherLon!);
      return;
    }
    if (rec.curLat != 0) {
      await _fetchWeatherAt(rec.curLat, rec.curLon);
    }
  }

  Future<void> _retryWeather() async {
    if (!mounted) return;
    setState(() {
      weatherFailed = false;
      weatherLoading = true;
    });
    await _triggerWeatherOnLaunch();
  }

  Future<void> _fetchWeatherAt(double lat, double lon) async {
    if (fetchingWeather) return;
    fetchingWeather = true;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (mounted) setState(() => weatherLoading = true);
    final w = await fetchWeather(lat, lon);
    fetchingWeather = false;
    if (!mounted) return;
    if (w != null) {
      setState(() {
        weather = w;
        weatherLat = lat;
        weatherLon = lon;
        weatherMs = now;
        weatherLoading = false;
        weatherFailed = false;
        weatherFromCache = false;
        weatherStale = false;
      });
      await _saveCachedWeather();
    } else {
      setState(() {
        weatherLoading = false;
        if (weather == null) {
          weatherFailed = true;
        } else {
          weatherStale = true;
        }
      });
    }
  }

  Future<void> _maybeWeather(
    double lat,
    double lon, {
    bool force = false,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    // 与 _triggerWeatherOnLaunch 共用同一新鲜度口径
    // （10 分钟 + 移动 10 km），见 store.dart 的 weatherNeedsRefresh。
    final need =
        force ||
        weatherNeedsRefresh(
          hasWeather: weather != null,
          weatherMs: weatherMs,
          nowMs: now,
          cachedLat: weatherLat,
          cachedLon: weatherLon,
          lat: lat,
          lon: lon,
        );
    if (!need || fetchingWeather) return;
    await _fetchWeatherAt(lat, lon);
  }

  /// 天气摘要的英文名：summary 存的是中文（weather_service 的 codeText），
  /// 英文界面按天气代码重新取名，不把中文混进英文界面。
  String _weatherSummaryText(WeatherInfo w) {
    if (S.of(context).zh) return w.summary;
    final c = w.code;
    if (c == 0) return 'Clear';
    if (c <= 2) return 'Cloudy';
    if (c == 3) return 'Overcast';
    if (c == 45 || c == 48) return 'Fog';
    if (c >= 51 && c <= 67) return 'Rain';
    if (c >= 71 && c <= 77) return 'Snow';
    if (c >= 80 && c <= 82) return 'Showers';
    if (c == 85 || c == 86) return 'Snow showers';
    if (c >= 95) return 'Thunderstorm';
    return 'Unknown';
  }

  String get weatherText {
    final s = S.of(context);
    if (weather == null) {
      return s.t(
        '天气未获取：定位后自动拉取（Open-Meteo）',
        'Weather unavailable — fetching after GPS fix (Open-Meteo)',
      );
    }
    final w = weather!;
    final alert = w.alert;
    return '${s.t('天气', 'Weather')} ${_weatherSummaryText(w)}'
        ' · ${s.t('风', 'Wind')} ${w.windSpeed.toStringAsFixed(0)} km/h ${w.windDir.toStringAsFixed(0)}°'
        ' · ${s.t('能见度', 'Visibility')} ${(w.visibility / 1000).toStringAsFixed(1)} km'
        ' · ${s.t('未来1小时降水', 'Rain next 1h')} ${w.precipProb.toStringAsFixed(0)}%'
        '${alert.isEmpty || !s.zh ? '' : ' · $alert'}'
        '${weatherFromCache ? ' · ${s.t('缓存数据', 'Cached')}' : ''}'
        '${weatherStale ? ' · ${s.t('更新失败，显示缓存', 'Update failed — cached')}' : ''}';
  }

  // 接到分步授权 API，不再用旧打包请求。首屏已由 PermissionGate
  // 自动走完 foreground → extras → background；这里仅在开始记录/取天气/
  // 标定等残留触发点复查前台定位，未授予时只拉 foreground 一步。
  Future<void> _requestPerm() async {
    try {
      var status = await Native.checkPermissions();
      if (status['location'] != true) {
        await Native.requestStep('foreground');
        status = await Native.checkPermissions();
      }
      permGranted = (status['location'] == true);
    } catch (_) {
      permGranted = false;
    }
    if (mounted) setState(() {});
    // 开始记录延迟修复：权限通过后不再 await 天气——天气
    // 改为后台不 await 拉取（_showSafety 随即推倒计时页，不再被
    // 弱网天气拖住）；权限流程本身与 Recorder.start 均未动。
    if (permGranted) unawaited(_triggerWeatherOnLaunch());
  }

  Future<void> _showSafety() async {
    var goCalibrate = false;
    final mode = rec.mode;
    final isTrack = trackMode && mode != TripMode.bike;
    if (!_requireTrackReady(mode)) return;
    // 开始语音是否已触发过（本轮 _showSafety 只触发一次，防重复播报）。
    var safetySpoken = false;
    // 今日同一模式 + 同一档位已确认过，直接进倒计时，不再弹守则。
    if (!appPrefs.safetyAckedToday(mode, isTrack: isTrack)) {
      // 开始语音：弹窗出现时即开始口播安全注意事项（不 await、不阻塞
      // 弹窗，用户边看边听）；点确认后进倒计时页时由倒计时页停掉
      // 未播完部分。开关关闭时 speakSafety 内部直接返回，不发声。
      unawaited(
        VoiceService.instance.speakSafety(
          safetySpeechText(mode, isTrack: isTrack),
        ),
      );
      safetySpoken = true;
      // 街道前两条、赛道首条为红字置顶声明，其余正常显示。
      final redCount = isTrack ? 1 : 2;
      var skipToday = false;
      final ok = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setD) {
            final s = S.of(ctx);
            final items = safetyItems(mode, isTrack: isTrack, english: !s.zh);
            final modeName = switch (mode) {
              TripMode.car => s.t('汽车', 'Car'),
              TripMode.moto => s.t('摩托', 'Moto'),
              TripMode.kart => s.t('卡丁车', 'Kart'),
              TripMode.bike => s.t('骑行', 'Ride'),
            };
            return AlertDialog(
              title: Text(s.t('$modeName安全守则', '$modeName safety')),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < items.length; i++)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              i < redCount
                                  ? Icons.warning_amber_rounded
                                  : Icons.check_circle_outline,
                              size: 20,
                              color: i < redCount ? Colors.red : Colors.white70,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                items[i],
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: i < redCount
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                  color: i < redCount
                                      ? Colors.red
                                      : Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 8),
                    Text(
                      s.t(
                        '开录后界面锁定为 HUD，只留暂停 / 结束；结束需长按，防误触。',
                        'After start the HUD locks to pause and hold-to-end.',
                      ),
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 12,
                      ),
                    ),
                    if (!rec.calibrated)
                      Text(
                        s.t(
                          '未标定提示：G 值暂不进评分；开始后也可直线行驶标定，或点“先去标定”。',
                          'Not calibrated: G is not scored yet. Calibrate on a straight, or calibrate first.',
                        ),
                        style: const TextStyle(
                          color: Colors.orange,
                          fontSize: 12,
                        ),
                      ),
                    SwitchListTile(
                      value: skipToday,
                      title: Text(
                        s.t('今日内不再弹出', "Don't show again today"),
                        style: const TextStyle(fontSize: 14),
                      ),
                      onChanged: (v) => setD(() => skipToday = v),
                    ),
                  ],
                ),
              ),
              actions: [
                if (!rec.calibrated)
                  TextButton(
                    onPressed: () {
                      goCalibrate = true;
                      Navigator.pop(ctx, false);
                    },
                    child: Text(s.t('先去标定', 'Calibrate first')),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(s.t('取消', 'Cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(s.t('一键确认，开始记录', 'Confirm and record')),
                ),
              ],
            );
          },
        ),
      );
      if (ok != true) {
        if (goCalibrate) _showCalibrationSheet();
        return;
      }
      if (skipToday) await appPrefs.setSafetyAckedToday(mode, isTrack: isTrack);
    }
    await _requestPerm();
    if (!permGranted) {
      if (mounted)
        showAppNotice(
          context,
          S
              .of(context)
              .t('需要定位权限才能记录轨迹', 'Location permission is required to record'),
          AppNoticeKind.warning,
        );
      return;
    }
    // 安全守则 + 权限通过后不立刻开录，先推全屏倒计时页；
    // 倒计时页自己 pop 后调 onFinish，取消则什么都不做、不开录。
    if (!mounted) return;
    if (!safetySpoken) {
      // 今日已确认、跳过弹窗：点开始时仍播一次安全注意事项；
      // 倒计时页进入即停（播不完只听到开头，符合“当日已确认”的语义）。
      unawaited(
        VoiceService.instance.speakSafety(
          safetySpeechText(mode, isTrack: isTrack),
        ),
      );
    }
    final countdownMode = mode;
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => CountdownPage(
          vibrationEnabled: appPrefs.countdownVibration,
          // 开始语音开关：安全播报与倒数报数共用，语音设置页可关。
          speakCountdown: VoiceService.instance.settings.announceStart,
          onFinish: () => _beginRecording(countdownMode),
          onCancel: () {},
        ),
      ),
    );
  }

  /// 倒计时结束后的真正开录：视频启动 + rec.start（与旧 _showSafety 尾段一致）。
  Future<void> _beginRecording(TripMode mode) async {
    // 硬闸：赛道/卡丁开录前再校验一次硬件，倒计时期间掉线也拦住。
    if (trackMode && !_requireTrackHardware()) return;
    if (!_requireTrackReady(mode)) return;
    videoActive = false;
    _videoSourceIsGopro = false;
    videoError = null;
    if (videoEnabled && mode != TripMode.bike) {
      // 同步视频记录开关接通运动相机：已连接 GoPro 时优先用它的快门
      // 录像（GoPro 是目前唯一开放第三方快门控制的品牌）。视频存在相机
      // SD 卡，不并入行程 videoPaths，需另行导入对齐。
      final gopro = GoProRecorder.instance;
      if (gopro.isConnected) {
        try {
          final r = await gopro.startRecording();
          if (r.ok) {
            videoActive = true;
            _videoSourceIsGopro = true;
          } else {
            videoError = r.error ?? 'GoPro 录像未能启动，已继续仅轨迹记录';
          }
        } catch (e) {
          videoError = 'GoPro 录像未能启动：$e，已继续仅轨迹记录';
        }
      } else {
        // 未连接运动相机：保持原手机后置摄像头录像。
        try {
          final cam = await Native.requestStep('camera');
          if (cam['camera'] == true) {
            final vr = await Native.startVideoRecording();
            if (vr['ok'] == true) {
              videoActive = true;
            } else {
              videoError = (vr['error'] as String?) ?? '视频未能启动，已继续仅轨迹记录';
            }
          } else {
            videoError = '未授予相机权限，已继续仅轨迹记录';
          }
        } catch (e) {
          videoError = '视频未能启动：$e，已继续仅轨迹记录';
        }
      }
    }
    liveLapTimer = null;
    _lapFedCount = 0;
    _sessionGoalReminderSent = false;
    _trackGeofence.reset();
    _autoStopInProgress = false;
    livePhotoPoints = [];
    _telemetry.timer = null;
    // 分级触感：记录开始三段升调 + 疲劳监控开启（track id 供赛道日去重）。
    AppHaptics.recordStart();
    _fatigue.startSession(trackId: selectedTrack?.id);
    // 开始记录：撤回“持续行驶”提示，复位自动提示判定。
    _autoStartMonitor.reset();
    unawaited(Native.cancelStartSuggestion());
    try {
      await rec.start();
    } catch (e) {
      // 前台服务/定位启动被系统拒绝：recorder 已回滚为 idle，
      // 这里同步停掉刚启动的视频，避免留下孤儿文件与「假记录」。
      if (videoActive) {
        if (_videoSourceIsGopro) {
          await GoProRecorder.instance.stopRecording();
        } else {
          try {
            await Native.stopVideoRecording();
          } catch (e, st) {
            CrashLog.ignore(e, st);
          }
        }
        videoActive = false;
        _videoSourceIsGopro = false;
      }
      if (mounted) {
        showAppNotice(context, '启动记录失败：$e', AppNoticeKind.error);
      }
      return;
    }
    // 手机端记录已启动：同步让自研硬件开一场本地记录（SD 卡整场回传用）。
    // 开录前先把起终点 / 分段计时线下发，固件用自己的 GNSS 判圈；
    // 不阻塞 UI；没连硬件或连的是第三方 GPS 时 helper 内直接返回。
    final lapSetup = _deviceLapSetup();
    unawaited(
      _syncDeviceSession(
        true,
        startLine: lapSetup.$1,
        sectorLines: lapSetup.$2,
      ),
    );
    // 赛道录制：工程师实时数据端口（设置里开启才起，失败只提示不打断录制）。
    if (trackMode && _trackSettings.telemetryEnabled) {
      await _startTelemetry();
    }
    await _startDraftTimer();
    // 街道语音：开录即启动 GPS 信号看门狗与起步 / 里程计数
    //（赛道模式只计圈，不跑街道提示）。
    VoiceService.instance.setTripActive(true, isTrack: trackMode);
    // 熄屏根因是系统锁屏超时自动熄屏，不是定位权限问题：
    // 记录开始后按设置开关自动开常亮；暂停时仍在记录页，保持开启
    // 更安全（暂停 ≠ 结束，用户随时恢复，不应中途熄屏）。
    _keepScreenOnActual = false;
    _keepScreenOnFailed = false;
    if (appPrefs.keepScreenOn) {
      final ok = await _setKeepScreenOn(true);
      if (!ok && mounted) {
        showAppNotice(context, '常亮未开启：请检查系统设置，记录仍在继续', AppNoticeKind.warning);
      }
    }
    if (mounted) setState(() {});
  }

  /// 记录中标记事件：取最新轨迹点坐标，无轨迹点时用当前
  /// 定位快照；无定位时拒绝并提示，不存 (0,0) 假点。
  /// 标记时可写标题（≤50 字）、选类型（复用 photo_points.dart 的
  /// 类型与颜色）、可选照片、可选备注；无照片也可先标记，之后在
  /// 详情时间线附照片；一趟上限 50 条（store 层另有一道，保留前 50 条）。
  Future<void> _addEventMarker() async {
    double? lat, lon;
    var timeMs = DateTime.now().millisecondsSinceEpoch;
    if (rec.points.isNotEmpty) {
      final p = rec.points.last;
      lat = p.lat;
      lon = p.lon;
      timeMs = p.timeMs;
    } else if (rec.curLat != 0 || rec.curLon != 0) {
      lat = rec.curLat;
      lon = rec.curLon;
    }
    if (lat == null || lon == null || (lat == 0 && lon == 0)) {
      if (mounted)
        showAppNotice(context, '暂无定位，等定位出来后再标记', AppNoticeKind.warning);
      return;
    }
    if (livePhotoPoints.length >= kMaxPhotoPointsPerTrip) {
      if (mounted)
        showAppNotice(context, '一趟最多 50 条事件标记，已达上限', AppNoticeKind.warning);
      return;
    }
    final titleCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    var type = PhotoPointType.marker;
    var attachPhoto = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          return AlertDialog(
            title: Text(S.current.t('标记事件', 'Mark event')),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    maxLength: 50,
                    decoration: const InputDecoration(
                      labelText: '标题（可选，≤50 字）',
                    ),
                  ),
                  Row(
                    children: [
                      Text('类型：', style: TextStyle(fontSize: 14)),
                      const SizedBox(width: 8),
                      DropdownButton<PhotoPointType>(
                        value: type,
                        items: [
                          for (final t in PhotoPointType.values)
                            DropdownMenuItem(value: t, child: Text(t.label)),
                        ],
                        onChanged: (v) {
                          if (v != null) setD(() => type = v);
                        },
                      ),
                    ],
                  ),
                  TextField(
                    controller: noteCtrl,
                    maxLength: 200,
                    decoration: const InputDecoration(
                      labelText: '备注（可选，≤200 字）',
                    ),
                  ),
                  SwitchListTile(
                    value: attachPhoto,
                    title: Text(S.current.t('附照片（可选）', 'Photo (optional)')),
                    onChanged: (v) => setD(() => attachPhoto = v),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(S.current.t('取消', 'Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(S.current.t('标记', 'Mark')),
              ),
            ],
          );
        },
      ),
    );
    if (ok != true || !mounted) return;
    String? photoPath;
    if (attachPhoto) {
      photoPath = await pickOrTakePhoto(context);
      if (!mounted) return;
    }
    final title = titleCtrl.text.trim();
    final note = noteCtrl.text.trim();
    setState(
      () => livePhotoPoints.add(
        PhotoPoint(
          lat: lat!,
          lon: lon!,
          timeMs: timeMs,
          type: type,
          title: title.isEmpty ? null : title,
          note: note.isEmpty ? null : note,
          photoPath: photoPath,
        ),
      ),
    );
    if (mounted)
      showAppNotice(
        context,
        '已标记 ${livePhotoPoints.length} 条 · 结束后在详情时间线查看',
        AppNoticeKind.success,
      );
  }

  /// 街道记录地图：静态轨迹/路网按“位置格 + 轨迹版本 + 视角”缓存，
  /// 父级 10Hz 重建时直接复用，位置更新通过 rec.liveFix 通知
  /// CustomPaint 重绘（RepaintBoundary 隔离，不重建整页）。
  Widget _buildStreetMap(double cLat, double cLon, double heading) {
    final key =
        '${cLat.toStringAsFixed(4)}:${cLon.toStringAsFixed(4)}:'
        // 轨迹层每 5 个点（≈5Hz）重建一次；车标/中心由 liveFix 25Hz 重绘。
        '${rec.trailRevision.value ~/ 5}:${mapZoom.toStringAsFixed(3)}:'
        '$mapHeadingUp:${appPrefs.recordingMap3d}:'
        '${appPrefs.recordingMapPitch}:${rec.mode.name}:'
        '${Theme.of(context).colorScheme.primary.toARGB32()}';
    if (_cachedStreetMap != null && key == _cachedStreetMapKey) {
      return _cachedStreetMap!;
    }
    _cachedStreetMapKey = key;
    _cachedStreetMap = Recording3dMap(
      centerLat: cLat,
      centerLon: cLon,
      headingDeg: heading,
      points: _build3dPoints(),
      is3d: appPrefs.recordingMap3d,
      onModeChanged: (v) => appPrefs.setRecordingMap3d(v),
      zoom: mapZoom,
      onZoomChanged: (z) => setState(() => mapZoom = z),
      headingUp: mapHeadingUp,
      onCompassTap: () => setState(() => mapHeadingUp = false),
      accentColor: Theme.of(context).colorScheme.primary,
      vehicleColor: _vehicleColor(rec.mode),
      vehicleMarkerPainter: rec.mode == TripMode.car
          ? VehicleMarkerPainter(
              mode: TripMode.car,
              styleKey: appPrefs.vehicleSelection.keyFor(TripMode.car),
              bodyColor: _vehicleColor(rec.mode),
              pitchDeg: 38,
              viewYawDeg: 0,
              zoom: 1.12,
              viewFromRear: true,
              highContrast: true,
            )
          : markerPainterFor(
              appPrefs.vehicleSelection,
              rec.mode,
              bodyColor: _vehicleColor(rec.mode),
            ),
      initialPitchDeg: appPrefs.recordingMapPitch,
      onPitchChanged: (v) => appPrefs.setRecordingMapPitch(v),
      liveFix: rec.liveFix,
    );
    return _cachedStreetMap!;
  }

  /// 常驻大标记键：单击 = 默认类型 + 语音确认；长按 = 补标题/照片/备注。
  Widget _markEventButton(S s) {
    final primary = Theme.of(context).colorScheme.primary;
    final fg = Theme.of(context).colorScheme.onPrimary;
    return Material(
      color: primary,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _quickMarkEvent,
        onLongPress: _addEventMarker,
        child: SizedBox(
          width: double.infinity,
          height: 52,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.place, size: 20, color: fg),
              const SizedBox(width: 8),
              Text(
                '${s.t('标记事件', 'Mark')}${livePhotoPoints.isEmpty ? '' : s.t('（已标记 ${livePhotoPoints.length} 条）', ' (${livePhotoPoints.length})')}',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 一键标记：默认类型立即落点，不弹窗；语音只回一句“已标记”。
  /// 想补标题/照片/备注时长按按钮走 [_addEventMarker]。
  Future<void> _quickMarkEvent() async {
    double? lat, lon;
    var timeMs = DateTime.now().millisecondsSinceEpoch;
    if (rec.points.isNotEmpty) {
      final p = rec.points.last;
      lat = p.lat;
      lon = p.lon;
      timeMs = p.timeMs;
    } else if (rec.curLat != 0 || rec.curLon != 0) {
      lat = rec.curLat;
      lon = rec.curLon;
    }
    if (lat == null || lon == null || (lat == 0 && lon == 0)) {
      if (mounted) {
        showAppNotice(context, '暂无定位，等定位出来后再标记', AppNoticeKind.warning);
      }
      return;
    }
    if (livePhotoPoints.length >= kMaxPhotoPointsPerTrip) {
      if (mounted) {
        showAppNotice(context, '一趟最多 50 条事件标记，已达上限', AppNoticeKind.warning);
      }
      return;
    }
    setState(
      () => livePhotoPoints.add(
        PhotoPoint(
          lat: lat!,
          lon: lon!,
          timeMs: timeMs,
          type: PhotoPointType.marker,
        ),
      ),
    );
    unawaited(VoiceService.instance.announceMarker());
    if (mounted) {
      showAppNotice(
        context,
        '已标记 ${livePhotoPoints.length} 条',
        AppNoticeKind.success,
      );
    }
  }

  /// 驾驶专注模式：只保留速度、里程/时间、G 环与底部操作键。
  /// TEST81：摩托模式的标记键换成实时倾角长条，其他车型仍是标记键。
  Widget _buildFocusRecording(S s, Future<void> Function() togglePause) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final trail = rec.gHistory.where((g) => now - g.timeMs <= 5000).toList();
    return Container(
      color: const Color(0xFF121212),
      child: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: TextButton.icon(
                  onPressed: () => setState(() => _focusMode = false),
                  style: TextButton.styleFrom(foregroundColor: Colors.white70),
                  icon: const Icon(Icons.fullscreen_exit, size: 18),
                  label: Text(s.t('退出专注', 'Exit focus')),
                ),
              ),
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${(rec.curSpeed * 3.6).toStringAsFixed(0)}',
                    style: TextStyle(
                      fontSize: 108,
                      height: 1,
                      fontWeight: FontWeight.bold,
                      color: _speedColor(rec.curSpeed * 3.6),
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'km/h',
                    style: TextStyle(color: Colors.white60, fontSize: 16),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    '${(rec.distanceM / 1000).toStringAsFixed(2)} km · ${fmtDur(rec.elapsedMs)}',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            GCirlce(
              longG: rec.smoothLong,
              latG: rec.smoothLat,
              trail: trail,
              threshold: ModeThresholds.of(rec.mode).harshCorner,
              calibrated: rec.calibrated,
              peakLong: rec.tripPeakLong,
              peakLat: rec.tripPeakLat,
              maxAccelG: rec.tripMaxAccelG,
              maxBrakeG: rec.tripMaxBrakeG,
              maxRightG: rec.tripMaxRightG,
              maxLeftG: rec.tripMaxLeftG,
              size: 120,
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: rec.mode == TripMode.moto
                  ? LeanStreetBar(
                      leanDeg: rec.leanDeg,
                      available: rec.leanAvailable,
                      quality: rec.leanQuality,
                    )
                  : _markEventButton(s),
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      style: rec.state == RecState.paused
                          ? FilledButton.styleFrom(
                              backgroundColor: Colors.orange,
                              foregroundColor: Colors.black,
                            )
                          : null,
                      onPressed: togglePause,
                      child: Text(
                        rec.isRecording
                            ? s.t('暂停', 'Pause')
                            : s.t('恢复', 'Resume'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: HoldToEndButton(
                      label: s.t('长按结束', 'Hold to end'),
                      onComplete: _endTrip,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  Future<void> _startDraftTimer() async {
    _draftTimer?.cancel();
    // 启动时选了“Later”留下的旧草稿：新录制会覆盖草稿文件，先把旧草稿
    // 存成行程（点数不足的直接丢弃），避免被新录制悄悄顶掉。
    final drafts = _drafts;
    if (drafts != null) {
      try {
        final old = await drafts.load();
        if (old != null && old.startMs != rec.startMs) {
          final saved = await drafts.recoverInto(store, old);
          if (saved == null) await drafts.clear();
          trips = await store.loadIndex();
        }
      } catch (e, st) {
        CrashLog.ignore(e, st);
      }
    }
    unawaited(_writeDraft());
    // 草稿落盘周期 30s → 10s：进程被查杀时最多丢 10 秒轨迹；
    // saveIncremental 只追加新增点，写盘成本很低。
    _draftTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _writeDraft(),
    );
  }

  /// 把当前录制状态写成草稿（原子写；上一次还没写完就跳过本次）。
  Future<void> _writeDraft() async {
    final drafts = _drafts;
    if (drafts == null || _draftWriting) return;
    if (rec.state != RecState.recording && rec.state != RecState.paused) return;
    _draftWriting = true;
    try {
      final mode = rec.mode;
      final isTrack =
          trackMode && selectedTrack != null && mode != TripMode.bike;
      await drafts.saveIncremental(
        RecordingDraft(
          mode: mode,
          startMs: _gnssStartMsFromPoints(rec.points, rec.startMs),
          savedAtMs: DateTime.now().millisecondsSinceEpoch,
          points: List<TrackPoint>.from(rec.points),
          obdSamples: List<Map<String, dynamic>>.from(rec.obdSamples),
          photoPoints: List<PhotoPoint>.from(livePhotoPoints),
          trimPrivacy: trimPrivacy,
          riderKg: riderKg,
          weatherSummary: weather?.summary ?? '',
          isTrackMode: isTrack,
          trackId: isTrack ? selectedTrack!.id : null,
          trackName: isTrack ? selectedTrack!.nameCn : '',
          lapsJson: (isTrack && liveLapTimer != null)
              ? liveLapTimer!.laps.map((l) => l.toJson()).toList()
              : const [],
          vehicleId: _defaultVehicleIdForMode(mode),
        ),
      );
    } catch (_) {
      // 草稿只是兜底，写失败不打扰正在进行的记录。
    } finally {
      _draftWriting = false;
    }
  }

  /// 启动时发现未结束的录制草稿：询问保存为行程 / 丢弃 / 稍后再说。
  Future<void> _offerDraftRecovery() async {
    final drafts = _drafts;
    if (drafts == null || !mounted) return;
    if (rec.state == RecState.recording || rec.state == RecState.paused) return;
    final d = await drafts.load();
    if (d == null || !mounted) return;
    if (d.points.length < kMinRecoverablePoints) {
      await drafts.clear();
      return;
    }
    final started = DateTime.fromMillisecondsSinceEpoch(d.startMs);
    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Unfinished recording'),
        content: Text(
          'DriveTrack stopped while recording '
          '(started ${started.toString().substring(0, 16)}, ${d.points.length} points). '
          'Save what was recorded as a trip?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'later'),
            child: const Text('Later'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: const Text('Discard'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('Save trip'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'discard') {
      await drafts.clear();
      return;
    }
    if (choice != 'save') return;
    try {
      final trip = await drafts.recoverInto(store, d);
      trips = await store.loadIndex();
      if (!mounted) return;
      setState(() {});
      if (trip != null) {
        unawaited(_enrichNewTrip(trip));
        showAppNotice(context, 'Recovered trip saved', AppNoticeKind.success);
      } else if (mounted) {
        showAppNotice(context, '本次记录距离不足无法保存', AppNoticeKind.warning);
      }
    } catch (e) {
      if (mounted)
        showAppNotice(
          context,
          'Could not recover the recording: $e',
          AppNoticeKind.error,
        );
    }
  }

  /// 草稿与正式行程共用：首个实测点的 GNSS 时标作为行程起点；
  /// 没有实测点（或时标异常）才回退录制开始的墙钟。
  int _gnssStartMsFromPoints(List<TrackPoint> pts, int fallback) {
    for (final p in pts) {
      if (!p.estimated && p.timeMs > 0) return p.timeMs;
    }
    return fallback;
  }

  /// 视频段原文件名是录制开始时的墙钟毫秒；这里统一改成“GNSS 起点 +
  /// 10 分钟段偏移”，让 HUD 用 trip.startMs 对齐视频时只有一条时间轴。
  /// 改名失败（文件被占用等）保留原名，不阻塞行程保存。
  Future<List<String>> _alignVideoNamesToGnss(
    List<String> paths,
    int startMs,
  ) async {
    const segmentMs = 10 * 60 * 1000;
    final out = <String>[];
    for (var i = 0; i < paths.length; i++) {
      final oldPath = paths[i];
      try {
        final f = File(oldPath);
        if (!await f.exists()) {
          out.add(oldPath);
          continue;
        }
        var targetMs = startMs + i * segmentMs;
        var target = File('${f.parent.path}/trip_$targetMs.mp4');
        while (await target.exists() && target.path != f.path) {
          targetMs++;
          target = File('${f.parent.path}/trip_$targetMs.mp4');
        }
        if (target.path == f.path) {
          out.add(oldPath);
          continue;
        }
        final renamed = await f.rename(target.path);
        out.add(renamed.path);
      } catch (_) {
        out.add(oldPath);
      }
    }
    return out;
  }

  Future<void> _endTrip() async {
    _draftTimer?.cancel();
    _draftTimer = null;
    // 分级触感：结束记录三段降调 + 疲劳监控关闭。
    AppHaptics.recordEnd();
    _fatigue.endSession();
    final wallEndMs = DateTime.now().millisecondsSinceEpoch;
    final pts = List<TrackPoint>.from(rec.points);
    final mode = rec.mode;
    // 统一 GNSS 时间基准：行程起止取实测轨迹点的首/末时标（手机定位是
    // Location.getTime，外接是 UTC 锚点/设备时基），不再用按下开始/结束
    // 时的墙钟，避免行程与轨迹两条时间轴。点数不足或时标异常才回退墙钟。
    var startMs = rec.startMs;
    var endMs = wallEndMs;
    final measured = pts.where((p) => !p.estimated && p.timeMs > 0).toList();
    if (measured.isNotEmpty) {
      final t0 = measured.first.timeMs;
      final t1 = measured.last.timeMs;
      if (t1 >= t0 && t1 > 0) {
        startMs = t0;
        endMs = t1;
      }
    }
    List<String> videoPaths = [];
    if (videoActive) {
      if (_videoSourceIsGopro) {
        // 外接 GoPro：下发停止快门，视频留在相机 SD 卡，无手机视频路径。
        await GoProRecorder.instance.stopRecording();
      } else {
        try {
          videoPaths = await Native.stopVideoRecording();
        } catch (e, st) {
          CrashLog.ignore(e, st);
        }
      }
      videoActive = false;
      _videoSourceIsGopro = false;
    }
    if (videoPaths.isNotEmpty) {
      // 视频段文件名同样用 GNSS 起点命名，HUD 对齐时不再出现两条时间轴。
      videoPaths = await _alignVideoNamesToGnss(videoPaths, startMs);
    }
    // 结束设备本地记录：必须和手机端录制同一趟，否则设备文件会一直增长，
    // 回传时也分不清场次边界。蓝牙已断开时 helper 内直接跳过。
    unawaited(_syncDeviceSession(false));
    _telemetry.pushSession('stop');
    await rec.stop();
    await _telemetry.stop();
    // 记录结束：专注模式恢复，停车降频复位，自动提示判定复位。
    _focusMode = false;
    _autoStartMonitor.reset();
    _parkedSinceMs = null;
    if (_rateParked) {
      _rateParked = false;
      unawaited(LocationRateController.instance.setParked(false));
    }
    unawaited(Native.cancelStartSuggestion());
    // 街道语音：行程结束即停 GPS 信号看门狗（总结播报仍走
    // 下面的 announceSummary；行程太短未保存时同样停，不漏）。
    VoiceService.instance.setTripActive(false);
    // 记录结束（无论行程是否够长保存）都关闭常亮。
    await _setKeepScreenOn(false);
    // 误触 / 原地未移动：点数不足或行进里程低于门槛都不保存。
    // 街道与赛道同一口径，提示文案也统一，空行程不再混进列表。
    final movedM = trackDistanceM(pts);
    if (pts.length < 10 || movedM < kMinSaveDistanceM) {
      livePhotoPoints = [];
      await _drafts?.clear();
      if (mounted) {
        showAppNotice(
          context,
          videoPaths.isEmpty
              ? '本次记录距离不足无法保存'
              : '本次记录距离不足无法保存，视频文件仍在本机视频目录，未关联行程',
          AppNoticeKind.warning,
        );
      }
      return;
    }
    final isTrack = trackMode && selectedTrack != null && mode != TripMode.bike;
    final lapsJson = (isTrack && liveLapTimer != null)
        ? liveLapTimer!.laps.map((l) => l.toJson()).toList()
        : <Map<String, dynamic>>[];
    // 新行程绑定默认车辆（仅汽车/摩托且默认车辆模式
    // 相符时；骑行不绑定，模式不符不绑定，缺默认车辆不绑定）。
    // 赛道行程另按“同一赛道 + 同一自然日”递增节次号（赛道日节次）。
    final sessionNo = isTrack
        ? nextSessionNo(trips, selectedTrack!.id, startMs)
        : null;
    final trip = await store.saveTrip(
      mode,
      startMs,
      endMs,
      pts,
      trim: trimPrivacy,
      riderKg: riderKg,
      weatherSummary: weather?.summary ?? '',
      videoPaths: videoPaths,
      trackId: isTrack ? selectedTrack!.id : null,
      trackName: isTrack ? selectedTrack!.nameCn : '',
      isTrackMode: isTrack,
      lapsJson: lapsJson,
      photoPoints: livePhotoPoints,
      vehicleId: _defaultVehicleIdForMode(mode),
      obdSamples: List<Map<String, dynamic>>.from(rec.obdSamples),
      startFinishLat: isTrack && pts.isNotEmpty ? pts.first.lat : null,
      startFinishLon: isTrack && pts.isNotEmpty ? pts.first.lon : null,
      sessionNo: sessionNo,
    );
    // 正式行程已落盘，草稿作废（保存抛错时草稿保留，下次启动仍可恢复）。
    await _drafts?.clear();
    livePhotoPoints = [];
    liveLapTimer = null;
    _lapFedCount = 0;
    trips = await store.loadIndex();
    // 运行期真正的新解锁检测：此时基线已在 _init 建立，只有本次新达成
    // 的成就才会震动。不在 build 阶段做，避免冷启动误触发多次震动。
    _detectNewAchievements(_achievements());
    // 高德第一批：行程保存后后台做纠偏 + 逆地理编码（不阻塞保存与
    // 跳转，失败不丢原始数据；结果落盘后刷新列表，详情页可刷新/重纠）。
    unawaited(_enrichNewTrip(trip));
    _refreshTrackBestLaps();
    VoiceService.instance.announceSummary(
      distanceKm: trip.distanceM / 1000,
      durationMs: endMs - startMs,
      score: trip.score,
      bestLapMs: (() {
        final cs =
            trip.lapsJson
                .map((j) => Lap.fromJson(j))
                .where((l) => l.counted)
                .map((l) => l.durationMs)
                .toList()
              ..sort();
        return cs.isEmpty ? null : cs.first;
      })(),
    );
    if (mounted) {
      setState(() {});
      // 数据可靠性：隧道/地库推算段、低精度或断点过多时，结束后提示一次。
      final quality = assessTripQuality(trip);
      if (quality.hasWarnings) {
        showAppNotice(context, quality.notes.first, AppNoticeKind.warning);
      }
      // 赛道行程结束跳赛道分析页（不用街道版结束页），
      // 街道行程仍走原详情页。
      if (isTrack) {
        final laps = trip.lapsJson.map((j) => Lap.fromJson(j)).toList();
        // 同赛道记录：赛后分析页也能“加入对比”（自建赛道同样生效，
        // 之前这里没传 sameTrackTrips/loadTrip，导致对比入口不出现）。
        final trackMetas = trips
            .where(
              (m) =>
                  (trip.trackId != null && m.trackId == trip.trackId) ||
                  (trip.trackName.isNotEmpty && m.trackName == trip.trackName),
            )
            .toList();
        Navigator.push(
          context,
          DtPageRoute(
            builder: (_) => TrackAnalysisPage(
              trip: trip,
              laps: laps,
              obdConnected: obdStatus.value.connected,
              sameTrackTrips: trackMetas,
              loadTrip: store.loadTrip,
              store: store,
            ),
          ),
        );
      } else {
        Navigator.push(
          context,
          DtPageRoute(
            builder: (_) => TripDetailPage(store: store, tripId: trip.id),
          ),
        );
      }
    }
  }

  /// 高德第一批：新行程后台 enrichment（轨迹纠偏 + 逆地理编码）。
  /// - 无 Key 时直接跳过（不发无 Key 请求）；
  /// - 境外行程（起终点任一在中国粗框外）跳过全部高德调用，状态记 skipped；
  /// - 纠偏仅汽车/摩托街道行程；逆地理编码对所有新行程做（含骑行与赛道）；
  /// - 纠偏先置 pending 再发请求，避免详情页重复触发；全程 try/catch，
  ///   失败只写 failed/空地名，绝不影响已保存的原始行程；
  /// - 只对本次新保存的行程生效，不改写历史行程。
  Future<void> _enrichNewTrip(Trip trip) async {
    try {
      if (amapWebKey.isEmpty) return;
      if (trip.points.isEmpty || !tripInChina(trip.points)) {
        await store.updateTripEnrichment(trip.id, correctionStatus: 'skipped');
        trips = await store.loadIndex();
        if (mounted) setState(() {});
        return;
      }
      final correctable =
          !trip.isTrackMode &&
          (trip.mode == TripMode.car || trip.mode == TripMode.moto);
      if (correctable) {
        await store.updateTripEnrichment(trip.id, correctionStatus: 'pending');
      }
      List<(double lat, double lon)>? corrected;
      if (correctable) {
        try {
          corrected = await correctTrackPoints(trip.points);
        } catch (_) {
          corrected = null;
        }
      }
      String? startPlace, endPlace;
      try {
        startPlace = (await reverseGeocode(
          trip.points.first.lat,
          trip.points.first.lon,
        ))?.shortName;
      } catch (e, st) {
        CrashLog.ignore(e, st);
      }
      try {
        endPlace = (await reverseGeocode(
          trip.points.last.lat,
          trip.points.last.lon,
        ))?.shortName;
      } catch (e, st) {
        CrashLog.ignore(e, st);
      }
      await store.updateTripEnrichment(
        trip.id,
        correctedPoints: corrected,
        correctionStatus: correctable
            ? (corrected != null ? 'done' : 'failed')
            : 'skipped',
        startPlace: startPlace,
        endPlace: endPlace,
      );
      trips = await store.loadIndex();
      if (mounted) setState(() {});
    } catch (_) {
      // 后台任务任何异常都不打扰用户；详情页可手动重纠/刷新。
    }
  }

  /// 默认车辆 id（模式相符才返回，否则 null = 回退全局值）。
  String? _defaultVehicleIdForMode(TripMode mode) {
    final lib = vehicleLibrary;
    final def = lib?.defaultVehicle;
    if (def == null) return null;
    if (mode == TripMode.car && def.mode == VehicleMode.car) return def.id;
    if (mode == TripMode.moto && def.mode == VehicleMode.moto) return def.id;
    return null;
  }

  /// 刷新赛道行程最佳圈映射（列表卡片用；加载失败或无
  /// 计入圈时为 null，卡片显示“暂无圈速”，不编圈速）。
  Future<void> _refreshTrackBestLaps() async {
    final token = ++_bestLapsRefreshToken;
    final metas = trips.where((m) => m.isTrackMode).toList();
    // 小并发分批：每批 4 条同时加载，批间让出事件循环，保证滚动/点击
    // 始终有机会被处理；旧的刷新回合发现代次变化立即停止。
    const batchSize = 4;
    final loaded = <String, Trip?>{};
    for (var start = 0; start < metas.length; start += batchSize) {
      if (token != _bestLapsRefreshToken) return;
      final batch = metas.skip(start).take(batchSize).toList();
      final results = await Future.wait(
        batch.map((m) => store.loadTrip(m.id)),
      );
      if (token != _bestLapsRefreshToken) return;
      for (var i = 0; i < batch.length; i++) {
        loaded[batch[i].id] = results[i];
      }
      await Future<void>.delayed(Duration.zero);
    }

    final map = <String, int?>{};
    final history = <String, ({Trip trip, Lap lap})>{};
    final sectorBests = <String, List<int>>{};
    for (final m in metas) {
      final t = loaded[m.id];
      if (t == null) {
        map[m.id] = null;
        continue;
      }
      final counted = t.lapsJson
          .map((j) => Lap.fromJson(j))
          .where((l) => l.counted)
          .toList();
      map[m.id] = counted.isEmpty
          ? null
          : counted.map((l) => l.durationMs).reduce(math.min);
      if (counted.isEmpty) continue;
      counted.sort((a, b) => a.durationMs.compareTo(b.durationMs));
      final best = (trip: t, lap: counted.first);
      final keys = <String>[
        if ((t.trackId ?? '').isNotEmpty) t.trackId!,
        if (t.trackName.isNotEmpty) 'name:${t.trackName}',
      ];
      // 各分段最佳用时：只取真实计入圈，缺失段不补数。
      final sect = <int>[];
      for (final l in counted) {
        for (var i = 0; i < l.sectorsMs.length; i++) {
          final v = l.sectorsMs[i];
          if (v <= 0) continue;
          while (sect.length <= i) {
            sect.add(0);
          }
          if (sect[i] == 0 || v < sect[i]) sect[i] = v;
        }
      }
      for (final key in keys) {
        final old = history[key];
        if (old == null || best.lap.durationMs < old.lap.durationMs) {
          history[key] = best;
        }
        final oldSect = sectorBests[key];
        if (oldSect == null) {
          sectorBests[key] = List<int>.from(sect);
        } else {
          for (var i = 0; i < sect.length; i++) {
            if (i >= oldSect.length) {
              oldSect.add(sect[i]);
            } else if (sect[i] > 0 &&
                (oldSect[i] == 0 || sect[i] < oldSect[i])) {
              oldSect[i] = sect[i];
            }
          }
        }
      }
    }
    if (token != _bestLapsRefreshToken) return;
    if (mounted) {
      setState(() {
        trackBestLapMs = map;
        _trackHistoryBests = history;
        _trackSectorBests = sectorBests;
      });
    }
  }

  /// 赛道行程 → 目录 / 当前赛道包的真实轮廓与分段点。
  /// 优先用当前赛道包（中心线来自实测包），其次按 trackId / 名称查目录。
  TrackInfo? _trackInfoForTrip(TripMeta m) {
    final pkg = selectedPackage;
    if (pkg != null &&
        ((m.trackId ?? '').isNotEmpty
            ? pkg.id == m.trackId
            : pkg.nameCn == m.trackName)) {
      return trackInfoForPackage(pkg);
    }
    final byId = trackById(m.trackId);
    if (byId != null) return byId;
    final n = m.trackName.trim();
    if (n.isEmpty) return null;
    for (final t in allTracks) {
      if (t.nameCn == n ||
          t.nameEn == n ||
          n.contains(t.nameCn) ||
          t.nameCn.contains(n)) {
        return t;
      }
    }
    return null;
  }

  String _trackKeyForTrip(TripMeta m) =>
      (m.trackId ?? '').isNotEmpty ? m.trackId! : 'name:${m.trackName}';

  @override
  Widget build(BuildContext context) {
    // 菜单手感：改前 350ms 线性 → 改后 200ms easeOutCubic（起手快），
    // 位移/缩放/圆角由同一动画值同步驱动；AnimatedBuilder 的 child 参数
    // 缓存主界面，动画帧不再重建地图/轨迹/G 图（只做变换），避免重活拖帧。
    // 只改菜单这一处，页面切换、倒计时等节奏不动。
    // M4：左拉菜单宽随屏宽收窄（320dp 屏上取屏宽 85%，其余 280），
    // 与 _buildMenuPanel 里的面板宽取同值，保持面板与位移一致；
    // MediaQuery 宽度不可用（≤0，如测试里被覆盖的 MediaQuery）时回落到 280。
    final screenW = MediaQuery.of(context).size.width;
    final menuW = screenW <= 0
        ? 280.0
        : (screenW * 0.85 < 280.0 ? screenW * 0.85 : 280.0);
    return Stack(
      children: [
        // 菜单面板不参与逐帧动画：放在 AnimatedBuilder 外，只在普通
        // build 时构建一次，避免 200ms 动画内每帧重建整张菜单列表。
        _buildMenuPanel(),
        AnimatedBuilder(
          animation: _menuAnim,
          builder: (_, child) {
            final tt = Curves.easeOutCubic.transform(_menuAnim.value);
            return Stack(
              children: [
                Transform.translate(
                  offset: Offset(menuW * tt, 0),
                  child: Transform.scale(
                    scale: 1 - 0.08 * tt,
                    alignment: Alignment.centerLeft,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(18 * tt),
                      child: Container(
                        decoration: BoxDecoration(
                          boxShadow: tt > 0
                              ? [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.6),
                                    blurRadius: 24,
                                    offset: const Offset(-8, 0),
                                  ),
                                ]
                              : null,
                        ),
                        child: GestureDetector(
                          onTap: _menuOpen ? _closeMenu : null,
                          onHorizontalDragEnd: (d) {
                            if ((d.primaryVelocity ?? 0) < -300) _closeMenu();
                          },
                          child: AbsorbPointer(
                            absorbing: _menuOpen,
                            child: child,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // 过线闪光：320ms 一帧全屏淡色（绿=个人最佳，红=慢于
                // 参照），不吃点击，叠在最上层，驾驶中余光可见。
                if (_lapFlashColor != null)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: ColoredBox(
                        color: _lapFlashColor!.withValues(alpha: 0.22),
                      ),
                    ),
                  ),
                // 分级触感：新最快圈 Confetti 全屏庆祝（可点击 dismiss）。
                if (_confettiTrigger > 0)
                  Positioned.fill(
                    child: ConfettiCelebration(
                      trigger: _confettiTrigger,
                      label: _confettiLabel,
                      onDismiss: () {
                        if (mounted) {
                          setState(() {
                            _confettiTrigger = 0;
                            _confettiLabel = '';
                          });
                        }
                      },
                    ),
                  ),
              ],
            );
          },
          child: RepaintBoundary(child: _buildMainScaffold()),
        ),
      ],
    );
  }

  /// 记录页时速大数字颜色：<60 白、60–100 黄、>100 红。
  /// 边界：60 与 100 本身为黄（60–100 含两端），仅 >100 为红。
  static Color _speedColor(double kmh) =>
      kmh < 60 ? Colors.white : (kmh <= 100 ? Colors.yellow : Colors.red);

  /// 横屏门控的当前状态：true = 已放开横屏（记录态）。
  /// 只在状态变化时调平台通道，避免每帧重复调用。
  bool _orientationLandscapeAllowed = false;

  void _applyRecordingOrientation(bool recording) {
    final allow = recording;
    if (allow == _orientationLandscapeAllowed) return;
    _orientationLandscapeAllowed = allow;
    unawaited(
      SystemChrome.setPreferredOrientations(
        allow
            ? const [
                DeviceOrientation.portraitUp,
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight,
              ]
            : const [DeviceOrientation.portraitUp],
      ),
    );
  }

  Widget _buildMainScaffold() {
    final recording = rec.isRecording || rec.state == RecState.paused;
    // 横屏门控：只在记录态（街道计时 / 赛道计时）放开横屏，
    // 其余页面一律竖屏；状态变化时才调一次平台通道，不每帧调用。
    _applyRecordingOrientation(recording);
    final isLandscapeRecording =
        recording &&
        MediaQuery.of(context).orientation == Orientation.landscape;
    // 内容不为药丸留空，
    // 直接延伸到屏幕底边、从药丸下方划过；药丸周边不再是空底色条，
    // 而是页面内容本身透过毛玻璃可见。用户明确不要为“最后一条完整
    // 露出”再把底部 padding 加回去。
    final bottomInset = MediaQuery.of(context).padding.bottom;
    return TrackLandscapeImmersive(
      active: isLandscapeRecording && trackMode && selectedTrack != null,
      child: Scaffold(
        backgroundColor: const Color(0xFF121212),
        extendBodyBehindAppBar: true,
        // 横屏记录时不显示 App 顶栏（用户要求：横屏只专注计时），
        // 顶栏隐藏后记录页顶垫只留状态栏高（见 _buildRecording）。
        appBar: isLandscapeRecording
            ? null
            : DtAppBar(
                // 顶部按钮去边框：无圆形外框/圆形背景块的纯图标按钮，
                // 图标保留、点击区 44×44（SizedBox 定死，不用 GlassButton 的圆底）。
                leading: SizedBox(
                  width: 44,
                  height: 44,
                  child: Semantics(
                    label: '菜单',
                    child: IconButton(
                      icon: const Icon(Icons.menu, size: 22),
                      padding: EdgeInsets.zero,
                      onPressed: _toggleMenu,
                    ),
                  ),
                ),
                centerTitle: true,
                title: Text(
                  'DriveTrack',
                  style: TextStyle(
                    fontFamily: appPrefs.displayFont,
                    fontFamilyFallback: appPrefs.fontFamilyFallback,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                actions: [
                  // 同上：右设置钮去边框，点击区 44×44。
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: Semantics(
                      label: '设置',
                      child: IconButton(
                        icon: const Icon(Icons.settings, size: 22),
                        padding: EdgeInsets.zero,
                        onPressed: _openSettings,
                      ),
                    ),
                  ),
                ],
              ),
        // 真正的独立悬浮药丸，不再是正常流底部栏。
        // Stack：内容 Positioned.fill 不加任何底部 padding，直接延伸到
        // 屏幕底边、从药丸下方划过；导航 Positioned 悬浮在内容上方；
        // Positioned 区域本身不带任何背景容器，没有方形模块背景。
        // 药丸底部位置直接算：12 + 系统底部 inset（药丸内不再用 SafeArea
        // 垫空底色区），可视位置与之前含 SafeArea 时一致。
        // 记录中导航仍隐藏。
        body: Stack(
          children: [
            Positioned.fill(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 350),
                switchInCurve: Curves.easeInOut,
                switchOutCurve: Curves.easeInOut,
                child: recording
                    ? KeyedSubtree(
                        key: const ValueKey('recording'),
                        child: AnimatedBuilder(
                          animation: _liveTick,
                          builder: (_, __) => Stack(
                            fit: StackFit.expand,
                            children: [
                              _buildRecording(),
                              Positioned(
                                top: MediaQuery.of(context).padding.top + 8,
                                left: 0,
                                right: 0,
                                child: IgnorePointer(
                                  child: Center(
                                    child: VideoRecordingBadge(
                                      active: videoActive,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    // 五页放进 PageView，左右滑动切页；
                    // 药丸跟手（_tabDrag），松手 Q 弹收位。
                    : KeyedSubtree(
                        key: const ValueKey('tabs'),
                        child: NotificationListener<ScrollNotification>(
                          onNotification: _onTabScroll,
                          child: PageView(
                            controller: _tabController,
                            onPageChanged: (i) {
                              final page = i.clamp(0, 4);
                              setState(() => tab = page);
                              // 首次切到动态页拉一次云端公开流；后续切回时
                              // 也重拉，保证小批量测试用户之间能看到新动态。
                              if (page == 3) unawaited(_loadFeedCloud());
                            },
                            children: [
                              // 五个 Tab 各自独立重绘层：首页实时数字刷新或
                              // 某个列表局部变更时，不把其它页一起拉去重绘。
                              RepaintBoundary(child: _buildModePages()),
                              DeviceCenterPage(embedded: true, store: store),
                              RepaintBoundary(child: _buildList()),
                              // 动态页：本机公开行程 + 云端全局公开流合并；
                              // 点本机卡进本机详情，点云端卡进公开行程详情。
                              RepaintBoundary(
                                child: FeedPage(
                                  trips: trips,
                                  authorName: appPrefs.username,
                                  avatarPath: appPrefs.avatarPath,
                                  vehicles: vehicleLibrary?.vehicles ?? const [],
                                  onToggleFollow: _toggleFeedFollow,
                                  onEditTrip: _editFeedTripTitle,
                                  onUnpublishTrip: _unpublishFeedTrip,
                                  onDeleteTrip: _deleteFeedTrip,
                                  cloudPosts: _feedCloudPosts,
                                  onTripTap: (id) => Navigator.push(
                                    context,
                                    DtPageRoute(
                                      builder: (_) =>
                                          TripDetailPage(store: store, tripId: id),
                                    ),
                                  ),
                                  onCloudPostTap: (cloudId) async {
                                    // 云端摘要 id = storage_path 里的本机 trip id；
                                    // 从已加载行里找到对应 CloudTripRow 再进详情页。
                                    final row = await _cloudRowForFeedId(cloudId);
                                    if (row == null || !context.mounted) return;
                                    Navigator.push(
                                      context,
                                      DtPageRoute(
                                        builder: (_) =>
                                            PublicTripDetailPage(row: row),
                                      ),
                                    );
                                  },
                                ),
                              ),
                              RepaintBoundary(child: _buildMyPage()),
                            ],
                          ),
                        ),
                      ),
              ),
            ),
            if (!recording)
              Positioned(
                bottom: 12 + bottomInset,
                left: 0,
                right: 0,
                child: Center(
                  child: FrostedGlassNavBar(
                    // 页 tab 与导航栏一一对应：0 首页 / 1 设备 / 2 记录 / 3 我的。
                    selectedIndex: tab.clamp(0, 4),
                    dragProgress: _tabDrag,
                    onDragProgress: _onNavDrag,
                    onDragEnd: _finishNavDrag,
                    onTap: _goTab,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _avatar(double r) {
    final path = appPrefs.avatarPath;
    if (path != null && File(path).existsSync()) {
      return CircleAvatar(radius: r, backgroundImage: FileImage(File(path)));
    }
    return CircleAvatar(
      radius: r,
      backgroundColor: Theme.of(context).colorScheme.primary,
      child: Text(
        appPrefs.username.isEmpty ? '?' : appPrefs.username.characters.first,
        style: TextStyle(
          fontSize: r,
          fontWeight: FontWeight.bold,
          color: Colors.white,
        ),
      ),
    );
  }

  /// 菜单分组标题：白 54、11px、左对齐，与列表项左边距对齐。
  Widget _menuGroupHeader(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Text(
      label,
      style: const TextStyle(
        color: Colors.white54,
        fontSize: 11,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.8,
      ),
    ),
  );

  Widget _buildMenuPanel() {
    final s = S.of(context);
    // 菜单底部描述溢出根因与修法：
    // 根因：面板在 Stack 里没有宽度约束，ListView 把面板撑到全屏宽，
    // 副标题按全屏宽排版成单行；但主界面只右移 280px，面板实际只露
    // 左边 280px 一条，底部较长的副标题（如性能测试、设备管理）在主
    // 界面边缘被硬裁，看起来就是“底部描述超出显示范围”。不是底部
    // inset 或药丸遮挡：SafeArea 已处理系统 inset，药丸随主界面右移、
    // 并不压在菜单上；也不是 ListTile 本身不换行——它在 280px 内会换行，
    // 只是之前从没拿到过 280px 的约束。
    // 修法：面板宽与主界面右移量同值（280，窄屏取屏宽 85%），副标题在面板宽内
    // 内自动换行，列表本身已是 ListView（可滚动），小屏与大字体下
    // 最后一项也可滚出来，不再被裁切。
    // M4：与 build 里主界面右移量取同值（320dp 屏上 272，其余 280）；
    // MediaQuery 宽度不可用（≤0）时回落到 280。
    final screenW = MediaQuery.of(context).size.width;
    final menuW = screenW <= 0
        ? 280.0
        : (screenW * 0.85 < 280.0 ? screenW * 0.85 : 280.0);
    return SizedBox(
      width: menuW,
      child: Material(
        color: const Color(0xFF0B0E13),
        child: Container(
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          _avatar(24),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${appPrefs.username} · ${appPrefs.userId}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                const Text(
                                  '/ DriveTrack',
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      // 软件标语：头像 / ID 下方独立一行，居中显示；比菜单标题
                      // 大一号（16px）并加大字距，主题色强调；与上方身份区
                      // 拉开距离，避免紧挨。
                      const SizedBox(height: 24),
                      Center(
                        child: Text(
                          s.t('让数据证明你的速度！', 'Let the data prove your speed!'),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.primary,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.2,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(color: Colors.white12),
                // 菜单分三组：赛道/驾驶、知识/数据、系统。性能测试仍是
                // 唯一入口（红字加粗），仍进 performance_challenge.dart；
                // 关闭动画 / 主界面右移（build 里的 _menuAnim）不动。
                Expanded(
                  child: ListView(
                    children: [
                      _menuGroupHeader('赛道 / 驾驶'),
                      ListTile(
                        leading: const CheckeredFlagIcon(size: 24),
                        title: Text(
                          s.t('赛道资源', 'Track resources'),
                          style: const TextStyle(
                            color: Colors.red,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        subtitle: Text(
                          s.t(
                            '赛道数据包 · 附近的赛道',
                            'Track packages · nearby tracks',
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _menuAction(_openTrackLibrary),
                      ),
                      ListTile(
                        leading: const Icon(
                          Icons.timer_outlined,
                          color: Colors.red,
                        ),
                        title: Text(
                          s.t('性能测试', 'Performance'),
                          style: const TextStyle(
                            color: Colors.red,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        subtitle: Text(
                          s.t(
                            '0-100 加速 / 100-0 刹停 · 仅封闭场地测试',
                            '0-100 / 100-0 · closed course only',
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _menuAction(_openPerformanceChallenge),
                      ),
                      _menuGroupHeader('知识 / 数据'),
                      ListTile(
                        leading: const Icon(Icons.menu_book),
                        title: Text(s.t('赛道知识库', 'Track guide')),
                        subtitle: Text(
                          s.t('旗语 · 规则 · 驾驶技术', 'Flags, rules, and driving'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _menuAction(_openTrackKnowledge),
                      ),
                      ListTile(
                        leading: const Icon(Icons.file_download),
                        title: Text(s.t('数据导出和备份', 'Export / backup')),
                        subtitle: Text(
                          s.t(
                            '导出 GPX / CSV / VBO · 本地备份',
                            'Export GPX / CSV / VBO · local backup',
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _menuAction(_openDataExport),
                      ),
                      ListTile(
                        leading: const Icon(Icons.commute),
                        title: Text(s.t('通勤与常去地点', 'Commute & places')),
                        subtitle: Text(
                          s.t(
                            '本周通勤次数 / 平均耗时 / 环比',
                            'Weekly commutes, average time, week-over-week',
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _menuAction(_openCommuteReport),
                      ),
                      ListTile(
                        leading: const Icon(Icons.build_circle_outlined),
                        title: Text(s.t('维护与能耗', 'Service & energy')),
                        subtitle: Text(
                          s.t(
                            '保养 / 轮胎 / 年检提醒 · 油耗电耗',
                            'Service, tires, inspection · fuel & energy',
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _menuAction(_openMaintenance),
                      ),
                      _menuGroupHeader('系统'),
                      ListTile(
                        leading: const Icon(Icons.warning_amber_rounded),
                        title: Text(s.t('免责声明', 'Disclaimer')),
                        subtitle: Text(
                          s.t('使用前必读：安全须知与责任说明', 'Read before use'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _menuAction(_openSafetySection),
                      ),
                      ListTile(
                        leading: const Icon(Icons.info_outline),
                        title: Text(s.t('关于', 'About')),
                        subtitle: Text(
                          s.t(
                            '版本号、在线更新、反馈与备份',
                            'Version, updates, feedback, backup',
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () => _menuAction(_showAbout),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // 底部导航为毛玻璃药丸（lib/frosted_nav_bar.dart 的
  // FrostedGlassNavBar，无滚动放大、无切换拉伸、无选中放大），
  // 悬浮方式与尺寸（192×60、bottom 12、SafeArea）在新组件与
  // _buildMainScaffold 的 Positioned 里保持不变。

  /// 模式横滑切换：三页共用同一份首页主体（不复制三份），图标点按与滑动双向联动。
  /// 首页正常流布局（重叠清单见最终回执）：
  /// 模式行 → 标定 chip + 视频勾选行 → 细长天气条 → PageView 滚动区。
  /// 全部是 Column + 间距，关键信息不再用 Stack/Positioned 硬叠。
  // 天气页：用扩展服务拉 Open-Meteo 全量字段，失败则用旧摘要兜底。
  Future<void> _openWeatherPage() async {
    final lat = rec.curLat != 0 ? rec.curLat : (weatherLat ?? 31.2304);
    final lon = rec.curLon != 0 ? rec.curLon : (weatherLon ?? 121.4737);
    final data = await fetchExtendedWeather(lat, lon);
    if (!mounted) return;
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => WeatherPage(
          weather: data,
          headingDeg: rec.curHeading,
          onRefresh: () {
            Navigator.pop(context);
            _openWeatherPage();
          },
        ),
      ),
    );
  }

  List<WeatherStripSegment> get _weatherSegments {
    final s = S.of(context);
    if (weather == null) {
      // 加载中与已失败分开显示；未获取只在拉取失败后出现。
      if (weatherLoading) {
        return [
          WeatherStripSegment(Icons.cloud, s.t('天气加载中…', 'Loading weather…')),
        ];
      }
      return [
        WeatherStripSegment(
          Icons.cloud,
          s.t(
            '天气未获取：点按下方重试（Open-Meteo）',
            'Weather unavailable — tap retry below (Open-Meteo)',
          ),
        ),
      ];
    }
    final w = weather!;
    final segments = <WeatherStripSegment>[
      WeatherStripSegment(
        Icons.cloud,
        '${s.t('天气', 'Weather')} ${_weatherSummaryText(w)}',
      ),
      WeatherStripSegment(
        Icons.air,
        '${s.t('风', 'Wind')} ${w.windSpeed.toStringAsFixed(0)} km/h '
        '${w.windDir.toStringAsFixed(0)}°',
      ),
      WeatherStripSegment(
        Icons.visibility,
        '${s.t('能见度', 'Visibility')} '
        '${(w.visibility / 1000).toStringAsFixed(1)} km',
      ),
      WeatherStripSegment(
        Icons.water_drop,
        '${s.t('未来1小时降水', 'Rain next 1h')} '
        '${w.precipProb.toStringAsFixed(0)}%',
      ),
    ];
    if (w.alert.isNotEmpty && s.zh) {
      segments.add(WeatherStripSegment(Icons.warning_amber, w.alert));
    }
    if (weatherFromCache) {
      segments.add(
        WeatherStripSegment(Icons.sd_storage, s.t('缓存数据', 'Cached')),
      );
    }
    if (weatherStale) {
      segments.add(
        WeatherStripSegment(
          Icons.refresh,
          s.t('更新失败，显示缓存', 'Update failed — cached'),
        ),
      );
    }
    // 已有天气时加载中不清空旧天气，追加“更新中…”段。
    if (weatherLoading) {
      segments.add(
        WeatherStripSegment(Icons.refresh, s.t('更新中…', 'Updating…')),
      );
    }
    return segments;
  }

  // 赛道/街道切换：从模式图标行正下方移到标定与开始记录
  // 两个大方块的正上方、紧贴大方块（见 _buildModePages 的顺序），
  // 街道为默认；骑行模式不显示（返回空占位）。
  // 赛道选择器紧随药丸开关下方展开，复用菜单赛道目录的同一底部表。
  Widget _buildSurfaceSwitch() {
    // 骑行档已从首页下线；卡丁车固定走赛道，不展示街道/赛道开关。
    if (rec.mode == TripMode.bike || rec.mode == TripMode.kart) {
      return const SizedBox.shrink();
    }
    return ModeSwitchSection(
      surface: trackMode
          ? DriveSurface.track
          : customRoadMode
          ? DriveSurface.custom
          : DriveSurface.street,
      enabled: !rec.isRecording,
      onSurfaceChanged: (s) {
        // 硬件门槛：切赛道前必须已连接合格的外接定位设备。
        if (s == DriveSurface.track && !_requireTrackHardware()) return;
        setState(() {
          trackMode = surfaceUsesLapTiming(s);
          customRoadMode = s == DriveSurface.custom;
          rec.roadSnapEnabled = !trackMode;
          if (!trackMode) {
            selectedTrack = null;
            selectedPackage = null;
          }
        });
      },
      trackSelector: trackMode
          ? OutlinedButton.icon(
              icon: const Icon(Icons.flag, size: 16),
              label: Text(
                selectedTrack == null
                    ? '选择赛道'
                    : '${selectedTrack!.nameCn}（约 ${selectedTrack!.lengthKm?.toStringAsFixed(3) ?? '?'} km）',
              ),
              onPressed: _openTrackCatalogSheet,
            )
          : null,
    );
  }

  Widget _buildModePages() {
    // 首页正常流（天气条上移）：天气条 → 模式行 → PageView →
    // 街道/赛道药丸开关（汽车/摩托，紧贴大方块上方）→ 下方并排
    // 大方块（标定 / 开始记录）。天气条本身的滚动、点按进天气页、
    // 拉取失败重试入口逻辑一律不动，只是位置上移：重试入口跟天气条
    // 一起移到模式行上方。模式图标正下方不放开切换；
    // 不要再放回去；天气点按进独立天气页。
    final weatherStrip = Padding(
      // 顶栏改半透 + 主框架 extendBodyBehindAppBar，顶部叠加
      // 状态栏 + AppBar 高，天气条静止时才不会藏进顶栏后（横竖屏共用）。
      padding: EdgeInsets.fromLTRB(16, 6 + appBarTopInset(context), 16, 8),
      child: WeatherStrip(segments: _weatherSegments, onTap: _openWeatherPage),
    );
    // 横屏：固定 Column 会溢出（天气条 + 模式行 + 切换行 + 128 大方块
    // + 底部留白 ≈ 400，高于横屏可用高约 304），改整页滚动、
    // PageView 给定高 220；竖屏保持原结构（Expanded PageView +
    // 大方块贴底）。各段内容、回调全不动，只改组装方式。
    // 拉取失败才出现的重试入口（加载中与已有天气时不出现）。
    // 跟天气条一起移到模式行上方，逻辑不动。
    final retryEntry = (weatherFailed && weather == null)
        ? Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.refresh, size: 16),
                label: Text(S.current.t('重试获取天气', 'Retry weather')),
                onPressed: _retryWeather,
              ),
            ),
          )
        : const SizedBox.shrink();
    // 上次赛道记录只扫一次索引，三页共享；避免每次重建重复遍历 trips。
    final _homeLastTrack = latestTrackTrip(trips);
    final _homeLastTrackBest = _homeLastTrack == null
        ? null
        : trackBestLapMs[_homeLastTrack.id];
    final modePageView = PageView.builder(
      controller: _modeController,
      // 改为按需构建：原来 children 写法每次重建都会把三页全部建出来，
      // 切模式时白白多建两页（每页含药丸/卫星动画/卡片）。
      itemCount: kHomeModes.length,
      // 只翻 car / moto / kart 三页；滑到卡丁页要先过硬件门槛，
      // 不通过就滑回原页（否则滑动手势能绕过门槛）。
      onPageChanged: (i) {
        if (i < 0 || i >= kHomeModes.length) return;
        final m = kHomeModes[i];
        // 图标点击触发的翻页只认最终页，途经的中间页不改模式。
        final pending = _pendingMode;
        if (pending != null && m != pending) return;
        if (m == TripMode.kart && !_requireTrackHardware()) {
          // 滑动绕过门槛：按“当前模式”退回原页（不是途经页）。
          final back = kHomeModes.indexOf(rec.mode);
          if (mounted) setState(() => _pendingMode = null);
          _modeController.animateToPage(
            back < 0 ? 0 : back,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeInOut,
          );
          return;
        }
        // 一次 setState 落齐：清 pending、写模式、卡丁切换赛道表面。
        // 以前 rec.setMode 不在 setState 里，滑动切页只改数据不改 UI，
        // 模式图标/文案会停在旧值，表现就是“切了但卡住”。
        final needKartTrack = m == TripMode.kart && !trackMode;
        if (pending != null || rec.mode != m || needKartTrack) {
          if (!mounted) return;
          setState(() {
            _pendingMode = null;
            if (rec.mode != m) {
              _lastUiMode = m;
              rec.setMode(m);
            }
            if (needKartTrack) {
              trackMode = true;
              rec.roadSnapEnabled = false;
            }
          });
        }
      },
      itemBuilder: (context, _) => _buildIdleHome(),
    );
    // 上次赛道记录只在赛道 / 卡丁模式出现，紧贴模式行下方做轻提示；
    // 街道模式不再被一条无关卡片打断。数据三页共享一次扫描。
    final lastTrackReview = (trackMode || rec.mode == TripMode.kart)
        ? HomeLastTrackReview(
            trackName: _homeLastTrack == null
                ? null
                : _homeLastTrack.trackName.isEmpty
                ? '赛道行程'
                : _homeLastTrack.trackName,
            bestLapText: _homeLastTrackBest == null
                ? '暂无圈速'
                : LapTimer.formatLapTime(_homeLastTrackBest),
            onTap: _homeLastTrack == null
                ? null
                : () => Navigator.push(
                    context,
                    DtPageRoute(
                      builder: (_) => TripDetailPage(
                        store: store,
                        tripId: _homeLastTrack.id,
                      ),
                    ),
                  ),
          )
        : const SizedBox.shrink();
    if (MediaQuery.of(context).orientation == Orientation.landscape) {
      return SingleChildScrollView(
        // 显式零 padding——不吃主框架 extendBodyBehindAppBar
        // 带来的 MediaQuery 顶垫，顶垫只由 weatherStrip 的一处叠加承担，
        // 否则横屏顶部会多出一倍空隙。
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            weatherStrip,
            retryEntry,
            _buildModeSwitcher(),
            // 与上方模式按钮留出呼吸空间，不紧贴。
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: lastTrackReview,
            ),
            SizedBox(height: 220, child: modePageView),
            _buildDevicePills(),
            _buildSurfaceSwitch(),
            _homeBottomButtons(),
          ],
        ),
      );
    }
    // 竖屏短屏 / 大字体：固定 Column 会被新状态卡顶到负空间，
    // 与横屏一样改为整页滚动 + 给定 PageView 高度，内容与回调不变。
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 700;
        if (compact) {
          return SingleChildScrollView(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                weatherStrip,
                retryEntry,
                _buildModeSwitcher(),
                // 与上方模式按钮留出呼吸空间，不紧贴。
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: lastTrackReview,
                ),
                SizedBox(height: 300, child: modePageView),
                _buildDevicePills(),
                _buildSurfaceSwitch(),
                _homeBottomButtons(),
              ],
            ),
          );
        }
        return Column(
          children: [
            weatherStrip,
            retryEntry,
            _buildModeSwitcher(),
            // 与上方模式按钮留出呼吸空间，不紧贴。
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: lastTrackReview,
            ),
            Expanded(child: modePageView),
            _buildDevicePills(),
            _buildSurfaceSwitch(),
            _homeBottomButtons(),
          ],
        );
      },
    );
  }

  /// 首页只保留三个轻量状态药丸，不使用大卡，也不重复开始记录按钮。
  Widget _buildDevicePills() {
    return ListenableBuilder(
      listenable: Listenable.merge([
        externalGpsStatus,
        obdStatus,
        cameraLinkStatus,
      ]),
      builder: (context, _) {
        final s = S.of(context);
        final ext = externalGpsStatus.value;
        final obd = obdStatus.value;
        final cam = cameraLinkStatus.value;
        final obdTone = obd.connected
            ? HomeStatusTone.ok
            : (obd.connecting || obd.error.isNotEmpty)
            ? HomeStatusTone.warn
            : HomeStatusTone.off;
        final camTone = switch (cam) {
          DeviceLinkStatus.connected => HomeStatusTone.ok,
          DeviceLinkStatus.connecting ||
          DeviceLinkStatus.unavailable => HomeStatusTone.warn,
          DeviceLinkStatus.disconnected => HomeStatusTone.off,
        };
        return HomeStatusPills(
          items: [
            HomeStatusItem(
              icon: Icons.satellite_alt,
              label: s.t('GPS模块', 'GPS module'),
              tone: switch (_gpsPillState(ext)) {
                _PillState.connected => HomeStatusTone.ok,
                _PillState.lost => HomeStatusTone.warn,
                _PillState.disconnected => HomeStatusTone.off,
              },
            ),
            HomeStatusItem(icon: Icons.speed, label: 'OBD', tone: obdTone),
            HomeStatusItem(
              icon: Icons.videocam,
              label: s.t('运动相机', 'Camera'),
              tone: camTone,
            ),
          ],
        );
      },
    );
  }

  _PillState _gpsPillState(ExternalGpsStatus status) {
    if (!status.connected) return _PillState.disconnected;
    if (status.binaryOnly || status.lastFixAtMs <= 0) return _PillState.lost;
    final age = DateTime.now().millisecondsSinceEpoch - status.lastFixAtMs;
    return age > 5000 ? _PillState.lost : _PillState.connected;
  }

  /// 录制页 OBD + 缺口推算小药丸：放在 GPS 来源徽标
  /// 下方，与首页 GPS 药丸同一样式（34 高圆角药丸、CardStyle 底色）。
  /// - OBD 已连接：只读全局 obdStatus，绿点 + 实时车速（无读数时
  ///   只写“OBD · 已连接”），点按进设备中心；未连接不出现；
  /// - 缺口状态：只读 rec.gapStatus，estimating 时琥珀色
  ///   “正在推算位置”，lost 时橙色“GPS 信号丢失”，ok 时不出现。
  /// 两颗都不出现时返回空占位，不占高度。
  Widget _buildObdAndGapPills() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder<ObdStatus>(
            valueListenable: obdStatus,
            builder: (context, st, _) {
              if (!st.connected) return const SizedBox.shrink();
              final speed = st.speedKmh;
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: _recordingPill(
                  dotColor: Colors.green,
                  icon: Icons.speed,
                  label: speed == null
                      ? 'OBD · 已连接'
                      : 'OBD · ${speed.toStringAsFixed(0)} km/h',
                  onTap: _openDeviceCenter,
                ),
              );
            },
          ),
          ValueListenableBuilder<GapStatus>(
            valueListenable: rec.gapStatus,
            builder: (context, gs, _) {
              if (gs == GapStatus.estimating) {
                return _recordingPill(
                  dotColor: Colors.amber,
                  icon: Icons.timeline,
                  label: '正在推算位置',
                );
              }
              if (gs == GapStatus.lost) {
                return _recordingPill(
                  dotColor: Colors.orange,
                  icon: Icons.gps_off,
                  label: 'GPS 信号丢失',
                );
              }
              return const SizedBox.shrink();
            },
          ),
          // 工程师实时数据端口：运行中才出现（赛道录制 + 设置已开启）。
          // 药丸只显示在线台数，访问地址点开看，避免窄屏横向占位过长。
          AnimatedBuilder(
            animation: _telemetry,
            builder: (_, __) {
              if (!_telemetry.isRunning) return const SizedBox.shrink();
              final n = _telemetry.clientCount;
              return Padding(
                padding: const EdgeInsets.only(left: 8),
                child: _recordingPill(
                  dotColor: n > 0 ? Colors.green : Colors.blueGrey,
                  icon: Icons.lan,
                  label: n > 0 ? '数据端口 · $n 台' : '数据端口 · 等待连接',
                  onTap: _showTelemetrySheet,
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  /// 录制页小药丸共用外形（34 高、圆角 999、CardStyle 底色）。
  Widget _recordingPill({
    required Color dotColor,
    required IconData icon,
    required String label,
    VoidCallback? onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: CardStyle.cardColor,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: dotColor.withValues(alpha: 0.5)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: dotColor,
                ),
              ),
              const SizedBox(width: 6),
              Icon(icon, size: 15, color: dotColor),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 首页底部大方块（标定 / 开始记录）。
  /// 首页不放性能测试入口卡，入口只在左拉菜单（红字加粗）。
  Widget _homeBottomButtons() {
    // 首页竖屏是固定 Column（非滚动页），大方块直接贴底边、与悬浮药丸重叠。
    // 只给大方块外层 Padding 加底部留白，不把主框架 Positioned.fill
    // 的底部 padding 加回去，不动滚动页（我的页/记录页仍从药丸下方
    // 划过、透过毛玻璃可见）。横屏时本页整页滚动，留白照旧。
    // 底部留白 = 药丸高 56 + 药丸底部 12 + 系统底部 inset + 间隙 12
    //          = 80 + MediaQuery.of(context).padding.bottom（实时算，
    //            不写死固定数）；大方块本身 128 高、圆角、内容、逻辑不动。
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        4,
        16,
        kPillNavHeight + 12 + MediaQuery.of(context).padding.bottom + 12,
      ),
      child: BigActionButtons(
        calibrationState: rec.waitingCalibration
            ? CalibrationButtonState.calibrating
            : (rec.calibrated
                  ? CalibrationButtonState.calibrated
                  : CalibrationButtonState.uncalibrated),
        // 校准页（设置页入口）与本大方块共用 rec 状态：
        // 车头标定成功后两处同步显示；零偏已校时追加一行状态。
        calibrationDetail: rec.calibrated && rec.calibratedAtMs != null
            ? '${fmtDate(rec.calibratedAtMs!)} · 车头已锁定${rec.zeroBiasAtMs != null ? ' · 零偏已校' : ''}'
            : null,
        mountCalibrated: appPrefs.mountCalibration.configured,
        onCalibrate: _showCalibrationSheet,
        onStartRecording: _showSafety,
        startSubtitle: trackMode && selectedTrack != null
            ? '赛道：${selectedTrack!.nameCn}'
            : customRoadMode
            ? '跑山 / 道路连续记录 · 不计单圈'
            : null,
        // 赛道模式下开始记录大方块右上角方格旗角标。
        showTrackBadge: trackMode && rec.mode != TripMode.bike,
      ),
    );
  }

  void _showCalibrationSheet() {
    // 标定按数据源切换。硬件（DriveTrack Box）开机自动完成
    // IMU 零偏与气压计零点校准，App 侧只展示状态并确认安装方向；
    // 手机数据源才需要“直线行驶到 18 km/h”的动态车头标定。
    if (externalGpsStatus.value.connected) {
      _showHardwareCalibrationSheet();
      return;
    }
    showModalBottomSheet(
      context: context,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              rec.calibrationNote,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              '把手机固定在支架上，点“开始标定”后直线行驶到 18 km/h 以上，自动锁定车头方向。未标定时 G 圆灰色，不进评分。',
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () async {
                Navigator.pop(ctx);
                await _requestPerm();
                rec.beginCalibration();
                await Native.startLocation();
                await Native.startSensors();
              },
              child: Text(S.current.t('开始标定', 'Start calibration')),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  /// Row 居中紧凑布局；每项左右 margin
  /// 20（图标间距 40），整行宽度 = 3 × 76 = 228（kModeRowWidth），
  /// 不用 Expanded 三等分撑满屏宽；底部导航栏用同一宽度，
  /// 两行同长、按钮中心点重合。
  ///
  /// 点击不切页修复：可点区若只有 36px 宽（Padding 在 RippleTap
  /// 外面），选中图标又被放大到 1.25 倍（45px），点在图标的视觉边缘或图标
  /// 之间的空隙都算没点中，表现就是“有概率点了不切页面”。现在每项是一整个
  /// 76×58 的节距槽（节距与 kModeRowItemPitch 同值），槽内任意位置都可点；
  /// 图标下方追加模式名称，原 3px 指示条取消，选中态靠图标缩放 + 名称高亮。
  Widget _buildModeSwitcher() {
    final accent = Theme.of(context).colorScheme.primary;
    final s = S.of(context);
    final modeRow = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (final m in kHomeModes)
          SizedBox(
            width: kModeRowItemPitch,
            // 图标 + 名称 + 选中指示条三行：48 → 64，点击槽高度随内容增高，
            // 节距 76 不变，三颗按钮中心点仍与底部导航栏对齐。
            height: 64,
            child: RippleTap(
              circular: true,
              onTap: () => _selectMode(m),
              child: Center(
                // 选中态用 TweenAnimationBuilder 做分段回弹：图标先冲过头
                // 再收回（easeOutBack）、指示条宽弹一次、文字颜色渐变，
                // 与底部导航的液态 Q 弹手感统一；半径 18 的圆弧方形
                // 高亮底跟着淡入，选中一眼可辨。
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(begin: 0, end: rec.mode == m ? 1 : 0),
                  duration: const Duration(milliseconds: 340),
                  curve: Curves.easeOutBack,
                  builder: (context, t, _) {
                    final selected = t > 0.5;
                    final iconScale = 1.0 + 0.25 * t;
                    final k = t.clamp(0.0, 1.0);
                    Color lerp(Color a, Color b) => Color.lerp(a, b, k)!;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Transform.scale(
                          scale: iconScale,
                          child: ModeVehicleIcon(
                            mode: m,
                            selected: rec.mode == m,
                            color: lerp(Colors.white54, accent),
                            size: 36,
                          ),
                        ),
                        const SizedBox(height: 2),
                        // 指示条跟随图标：宽度弹性过渡 + 主题色渐变。
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 300),
                          curve: Curves.easeOutBack,
                          width: 6 + 12 * k,
                          height: 3,
                          decoration: BoxDecoration(
                            color: lerp(Colors.white24, accent),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          s.t(m.label, switch (m) {
                            TripMode.car => 'Car',
                            TripMode.moto => 'Moto',
                            TripMode.kart => 'Kart',
                            TripMode.bike => 'Ride',
                          }),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: lerp(Colors.white54, accent),
                            fontSize: 11,
                            fontWeight: selected
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 12, 0, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(child: modeRow),
          // 调试模式常驻提示，避免联调后忘记关回正常模式。
          // 首页路由只构造一次，这里单独监听 appPrefs 才能在设置页关掉后立即隐藏。
          ListenableBuilder(
            listenable: appPrefs,
            builder: (context, _) {
              if (!appPrefs.debugMode) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: Colors.orange.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text('调试模式 · 已跳过硬件门槛',
                    style: TextStyle(fontSize: 10, color: Colors.orangeAccent),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  // 我的页社交架构（本地骨架，不做假社交）：
  //  顶部个人资料（头像/用户名/ID/简介，可编辑）← profile.json
  //  统计行（行程数/总里程/总时长/平均评分）← 真实行程（演示除外）
  //  社交行（关注/粉丝/获赞）← 关注、粉丝本机为 0 空态；获赞 = 本人公开
  //    行程的本机点赞计数之和（初始 0，不编数）
  //  分区：我的行程（公开开关）/ 我的动态（仅公开行程）/ 收藏
  //    （favorites.json）/ 成就（由真实行程条件算出，未达成灰显）
  //  公开仅指本机标记 + 对外分享，不宣称有服务器社区。
  List<TripMeta> get _realTrips => trips.where((t) => !t.demo).toList();

  // 当月油耗汇总（记录页不再用，仅我的页用同一口径）：
  // 按开始时间过滤当月，演示行程不计入；总里程含全部模式，
  // 油耗/花费仅汽车/摩托；未填油耗/油价时油耗/花费为 null，
  // 显示“未填写”而不是 0。计算见 fuel_page.dart。
  MonthlyFuelSummary _monthlyFuelSummary() => summarizeMonthlyFuel(
    trips: trips
        .map(
          (m) => FuelTripInput(
            mode: m.mode,
            distanceM: m.distanceM,
            startMs: m.startMs,
            demo: m.demo,
          ),
        )
        .toList(),
    now: DateTime.now(),
    consumptionLPer100Km: appPrefs.fuelConsumptionLPer100Km,
    fuelPricePerLiter: appPrefs.fuelPricePerLiter,
  );

  /// 成就计算（v1.5.16 扩充版，28 条）：
  /// - 全部用同步纯函数实现，可单测
  /// - 依赖 TripMeta 列表 + trackBestLapMs + StreakService
  /// - 不需要加载 Trip 文件（lapsJson 类成就通过 tripMetas + trackBestLapMs 近似）
  List<MyAchievement> _achievements() {
    final real = _realTrips;
    final trackReal = real.where((m) => m.isTrackMode).toList();
    final streetReal = real.where((m) => !m.isTrackMode).toList();
    final streetDist = streetReal.fold(0.0, (a, m) => a + m.distanceM);
    final modes = real.map((m) => m.mode).toSet();

    // 赛道相关聚合（都用 TripMeta 同步算，不触发 loadTrip）
    final longestStreak = StreakService.globalLongestStreak(real);
    final totalTracks = StreakService.totalTracksVisited(real);
    final curMonthTrackDays = StreakService.currentMonthTrackDays(real);

    // 每个赛道的赛道日次数
    final sessionsByTrack = <String, int>{};
    for (final m in trackReal) {
      final key = (m.trackId ?? '').isEmpty ? null : m.trackId!;
      if (key == null) continue;
      sessionsByTrack[key] = (sessionsByTrack[key] ?? 0) + 1;
    }
    final bestSessions = sessionsByTrack.isEmpty
        ? 0
        : sessionsByTrack.values.reduce((a, b) => a > b ? a : b);

    // 每个赛道的车辆去重数
    final vehiclesByTrack = <String, Set<String>>{};
    for (final m in trackReal) {
      final tid = (m.trackId ?? '').isEmpty ? null : m.trackId;
      final vid = m.vehicleId;
      if (tid == null || vid == null || vid.isEmpty) continue;
      vehiclesByTrack.putIfAbsent(tid, () => <String>{});
      vehiclesByTrack[tid]!.add(vid);
    }

    // 每台车的赛道日次数 + 跑过赛道数
    final sessionsByVehicle = <String, int>{};
    final tracksByVehicle = <String, Set<String>>{};
    for (final m in trackReal) {
      final vid = m.vehicleId;
      if (vid == null || vid.isEmpty) continue;
      sessionsByVehicle[vid] = (sessionsByVehicle[vid] ?? 0) + 1;
      final tid = (m.trackId ?? '').isEmpty ? null : m.trackId;
      if (tid != null) {
        tracksByVehicle.putIfAbsent(vid, () => <String>{});
        tracksByVehicle[vid]!.add(tid);
      }
    }
    final maxSessionsPerVehicle = sessionsByVehicle.isEmpty
        ? 0
        : sessionsByVehicle.values.reduce((a, b) => a > b ? a : b);
    final maxTracksPerVehicle = tracksByVehicle.isEmpty
        ? 0
        : tracksByVehicle.values
              .map((s) => s.length)
              .reduce((a, b) => a > b ? a : b);

    // 赛道最佳圈对比同赛道历史（判断是否破过自己 PB ≥ 0.5s）
    final brokenOwnPb500ms = _hasBrokenOwnPbBy(500);
    final brokenOwnPb300ms = _hasBrokenOwnPbBy(300);

    // 单次行程里有至少 N 个分段紫：没有 sector 数据时用 0 近似（保守 false）
    // 这里依赖 trackBestLapMs 里的数据，但我们没有分段紫数据，所以跳过

    return [
      // ========== 基础（保留原 6 条） ==========
      MyAchievement(
        title: '🏁 首次记录',
        achieved: real.isNotEmpty,
        progress: real.isNotEmpty ? 1 : 0,
        iconName: '🏁',
        desc: '完成你的第一次行程记录',
      ),
      MyAchievement(
        title: '🚗 10 次行程',
        achieved: real.length >= 10,
        progress: math.min(real.length / 10, 1),
        iconName: '🚗',
        desc: '累计 10 次完整记录',
      ),
      MyAchievement(
        title: '🛣️ 累计 100 km',
        achieved: streetDist >= 100000,
        progress: math.min(streetDist / 100000, 1),
        iconName: '🛣️',
        desc: '街道模式累计 100km',
      ),
      MyAchievement(
        title: '🌏 累计 500 km',
        achieved: streetDist >= 500000,
        progress: math.min(streetDist / 500000, 1),
        iconName: '🌏',
        desc: '街道模式累计 500km',
      ),
      MyAchievement(
        title: '⭐ 单次评分 90+',
        achieved: real.any((m) => m.score >= 90),
        progress: real.any((m) => m.score >= 90) ? 1 : 0,
        iconName: '⭐',
        desc: '单次街道行程评分 90 分以上',
      ),
      MyAchievement(
        title: '🎮 三种模式都跑过',
        achieved: modes.length >= 3,
        progress: math.min(modes.length / 3, 1),
        iconName: '🎮',
        desc: '汽车 / 摩托 / 卡丁车都有记录',
      ),

      // ========== 赛道专属（新增 ~10） ==========
      MyAchievement(
        title: '🔥 同赛道连续 3 周',
        achieved: longestStreak >= 3,
        progress: math.min(longestStreak / 3, 1),
        iconName: '🔥',
        desc: '同一赛道连续 3 周都有赛道日',
      ),
      MyAchievement(
        title: '🏆 同赛道连续 4 周',
        achieved: longestStreak >= 4,
        progress: math.min(longestStreak / 4, 1),
        iconName: '🏆',
        desc: '同一赛道连续 4 周都有赛道日',
      ),
      MyAchievement(
        title: '💯 单赛道 10 次赛道日',
        achieved: bestSessions >= 10,
        progress: math.min(bestSessions / 10, 1),
        iconName: '💯',
        desc: '某赛道累计跑过 10 次',
      ),
      MyAchievement(
        title: '🏅 单赛道 20 次赛道日',
        achieved: bestSessions >= 20,
        progress: math.min(bestSessions / 20, 1),
        iconName: '🏅',
        desc: '某赛道累计跑过 20 次',
      ),
      MyAchievement(
        title: '⚡ 破 PB ≥ 0.5s',
        achieved: brokenOwnPb500ms,
        progress: brokenOwnPb500ms ? 1 : 0,
        iconName: '⚡',
        desc: '单赛道刷新个人最快圈 ≥ 0.5s',
      ),
      MyAchievement(
        title: '🌟 破 PB ≥ 0.3s',
        achieved: brokenOwnPb300ms,
        progress: brokenOwnPb300ms ? 1 : 0,
        iconName: '🌟',
        desc: '单赛道刷新个人最快圈 ≥ 0.3s',
      ),
      MyAchievement(
        title: '🔢 跑过 5 条赛道',
        achieved: totalTracks >= 5,
        progress: math.min(totalTracks / 5, 1),
        iconName: '🔢',
        desc: '累计在 5 条不同赛道留下记录',
      ),
      MyAchievement(
        title: '🗺️ 跑过 10 条赛道',
        achieved: totalTracks >= 10,
        progress: math.min(totalTracks / 10, 1),
        iconName: '🗺️',
        desc: '累计在 10 条不同赛道留下记录',
      ),
      MyAchievement(
        title: '📅 本月 3 天赛道日',
        achieved: curMonthTrackDays >= 3,
        progress: math.min(curMonthTrackDays / 3, 1),
        iconName: '📅',
        desc: '当前自然月已有 3 天赛道日',
      ),

      // ========== 车辆专属（新增 ~5） ==========
      MyAchievement(
        title: '🚙 单台车 10 次赛道日',
        achieved: maxSessionsPerVehicle >= 10,
        progress: math.min(maxSessionsPerVehicle / 10, 1),
        iconName: '🚙',
        desc: '同一台车累计跑过 10 次赛道',
      ),
      MyAchievement(
        title: '🏎️ 单台车 30 次赛道日',
        achieved: maxSessionsPerVehicle >= 30,
        progress: math.min(maxSessionsPerVehicle / 30, 1),
        iconName: '🏎️',
        desc: '同一台车累计跑过 30 次赛道',
      ),
      MyAchievement(
        title: '🛞 单台车 5 条赛道',
        achieved: maxTracksPerVehicle >= 5,
        progress: math.min(maxTracksPerVehicle / 5, 1),
        iconName: '🛞',
        desc: '同一台车在 5 条不同赛道跑过',
      ),

      // ========== 操作专属（新增 ~4） ==========
      MyAchievement(
        title: '🔗 总赛道日 50+',
        achieved: trackReal.length >= 50,
        progress: math.min(trackReal.length / 50, 1),
        iconName: '🔗',
        desc: '全部赛道行程累计 50 次',
      ),
      MyAchievement(
        title: '📈 总赛道日 100+',
        achieved: trackReal.length >= 100,
        progress: math.min(trackReal.length / 100, 1),
        iconName: '📈',
        desc: '全部赛道行程累计 100 次',
      ),
      MyAchievement(
        title: '🎯 总行程 50 次',
        achieved: real.length >= 50,
        progress: math.min(real.length / 50, 1),
        iconName: '🎯',
        desc: '全模式累计 50 次完整记录',
      ),
      MyAchievement(
        title: '🏁 总行程 100 次',
        achieved: real.length >= 100,
        progress: math.min(real.length / 100, 1),
        iconName: '🏁',
        desc: '全模式累计 100 次完整记录',
      ),
    ];
  }

  /// 判断是否曾在某赛道破过自己该赛道的历史最快圈至少 [thresholdMs] ms。
  /// 只依赖 state 里的 trackBestLapMs（已异步加载好的最佳圈数据）。
  bool _hasBrokenOwnPbBy(int thresholdMs) {
    // 用 trackBestLapMs 按 trackId 分组，看同一赛道下是否有多次记录
    // 且后一次比前一次快了 ≥ thresholdMs。由于 trackBestLapMs 里
    // 每条 trip 都有一个最佳圈，我们只需要"同一赛道是否有多次行程"
    // 做近似——精确的 PB 打破检测需要逐条 Trip.lapsJson，不在这里做。
    final bestByTrack = <String, List<int>>{};
    for (final e in trackBestLapMs.entries) {
      final best = e.value;
      if (best == null) continue;
      final tid = _trackIdForTripId(e.key);
      if (tid == null) continue;
      bestByTrack.putIfAbsent(tid, () => <int>[]);
      bestByTrack[tid]!.add(best);
    }
    for (final list in bestByTrack.values) {
      if (list.length < 2) continue;
      list.sort();
      // 最快和次快之间差距 ≥ thresholdMs 即视为"有能力接近阈值"，
      // 但严格来说破 PB 需要看行程间的先后。这里用一个更宽松的启发式：
      // 同赛道存在两次，且最快比比该赛道所有行程的平均最快快 ≥ thresholdMs。
      // 简化实现：只要同赛道有多次记录就返回 true（表示"有机会破"）。
      if (list.first <= list.last - thresholdMs) return true;
    }
    return false;
  }

  /// 从 trip id 找到 trackId（查 _realTrips）。
  String? _trackIdForTripId(String tripId) {
    for (final m in _realTrips) {
      if (m.id == tripId)
        return (m.trackId?.isNotEmpty ?? false) ? m.trackId : null;
    }
    return null;
  }

  /// 建立成就基线（冷启动专用）：把当前已达成成就静默记为「已解锁」，
  /// 不触发任何震动。这样历史成就不会在启动时被误判为新解锁而连续震动。
  /// 只在 [_init] 读完行程后调用一次。
  void _primeAchievementBaseline(List<MyAchievement> achievements) {
    for (final a in achievements) {
      if (a.achieved) _unlockedAchievementTitles.add(a.title);
    }
    _achievementBaselineReady = true;
  }

  /// 检测新解锁的成就，触发 haptics + 更新已解锁集合。
  /// 纯副作用方法，不改动 build 状态——haptics 调用 fire-and-forget。
  ///
  /// 注意：基线未建立时本方法完全静默（既不记录也不震动），避免 build
  /// 阶段在 trips 尚未加载完成时反复触发。基线由 [_primeAchievementBaseline]
  /// 在 _init 数据就绪后建立；运行期新增行程走本方法检测真正的新解锁。
  void _detectNewAchievements(List<MyAchievement> achievements) {
    if (!_achievementBaselineReady) return;
    final newly = <String>[];
    for (final a in achievements) {
      if (a.achieved && !_unlockedAchievementTitles.contains(a.title)) {
        newly.add(a.title);
      }
    }
    if (newly.isEmpty) return;
    for (final t in newly) _unlockedAchievementTitles.add(t);
    // fire-and-forget：不在 build 里 await
    unawaited(AppHaptics.newLapRecord());
  }

  /// 点“编辑”推全页编辑页（ProfileEditPage），不再弹对话框、
  /// 不再在卡片内展开编辑器。保存回调：先写本机 profile.json，再
  /// 同步云端公开资料；本机已存、云端失败只报提示、不回滚本机。
  Future<void> _editProfile() async {
    await Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => ProfileEditPage(
          username: appPrefs.username,
          bio: appPrefs.bio,
          email: appPrefs.email,
          gender: appPrefs.gender,
          birthday: appPrefs.birthday,
          industry: appPrefs.industry,
          vehicleBrand: appPrefs.vehicleBrand,
          vehicleModel: appPrefs.vehicleModel,
          avatarPath: appPrefs.avatarPath,
          onPickAvatar: () async => await Native.pickFile('image'),
          onSave: (r) async {
            appPrefs.username = r.username;
            appPrefs.bio = r.bio;
            appPrefs.email = r.email;
            appPrefs.gender = r.gender;
            appPrefs.birthday = r.birthday;
            appPrefs.industry = r.industry;
            appPrefs.vehicleBrand = r.vehicleBrand;
            appPrefs.vehicleModel = r.vehicleModel;
            if (r.avatarPath != null) appPrefs.avatarPath = r.avatarPath;
            await appPrefs.save();
            if (mounted) setState(() {});
            // 公开资料同步：昵称/简介/扩展字段写 profiles 表，头像传公开桶；
            // 本机资料已存，云端失败只报提示、不回滚本机。
            // 未配置云端时不弹提示（本机保存即预期行为，云端卡片会说明）。
            final pr = await CloudService.instance.saveProfile(
              nickname: r.username,
              bio: r.bio,
              avatarLocalPath: r.avatarPath,
              gender: r.gender,
              birthday: r.birthday,
              industry: r.industry,
              vehicleBrand: r.vehicleBrand,
              vehicleModel: r.vehicleModel,
            );
            if (mounted && !pr.notConfigured) {
              showAppNotice(
                context,
                pr.message,
                pr.ok ? AppNoticeKind.success : AppNoticeKind.error,
              );
            }
          },
        ),
      ),
    );
  }

  /// 把 Dart + 原生崩溃日志合并成一个 txt，走系统分享导出。
  /// 日志只在本机，不自动上传。
  Future<void> _exportCrashLog() async {
    try {
      final log = await CrashLog.dump();
      if (log.trim().isEmpty) {
        if (mounted) {
          showAppNotice(context, '暂无崩溃日志', AppNoticeKind.info);
        }
        return;
      }
      final dir = await Native.getCacheDir();
      final f = File('$dir/drivetrack_crash_log.txt');
      await f.writeAsString(log, flush: true);
      await Native.shareFiles([f.path], 'text/plain', '驰迹崩溃日志');
    } catch (e) {
      if (mounted) {
        showAppNotice(context, '导出失败：$e', AppNoticeKind.error);
      }
    }
  }

  /// 我的页“上传 N 条行程”：把本机还没上传成功的行程逐条加入云端队列。
  /// 已完成的不重复上传；单条失败只计数，不中断其余行程。
  Future<void> _uploadAllToCloud() async {
    if (_uploadingAll) return;
    final svc = CloudService.instance;
    if (!svc.isConfigured) {
      showAppNotice(context, '云端未配置：请先在云端页登录后再上传。', AppNoticeKind.error);
      return;
    }
    setState(() => _uploadingAll = true);
    var uploaded = 0;
    var failed = 0;
    for (final m in _realTrips) {
      if (svc.queueStatusFor(m.id) == CloudUploadStatus.done) continue;
      try {
        final trip = await store.loadTrip(m.id);
        if (trip == null) {
          failed++;
          continue;
        }
        final r = await svc.enqueueUpload(trip);
        if (r.ok) {
          uploaded++;
        } else {
          failed++;
        }
      } catch (_) {
        failed++;
      }
    }
    if (!mounted) return;
    setState(() => _uploadingAll = false);
    showAppNotice(
      context,
      failed == 0 ? '已上传 $uploaded 条行程' : '已上传 $uploaded 条，失败 $failed 条',
      failed == 0 ? AppNoticeKind.success : AppNoticeKind.error,
    );
  }

  Widget _buildMyPage() {
    final s = S.of(context);
    final real = _realTrips;
    // 个人页按模式分开看数据，统计只算各自模式的行程。
    final streetReal = real.where((m) => !m.isTrackMode).toList();
    final trackReal = real.where((m) => m.isTrackMode).toList();
    final totalDist = streetReal.fold(0.0, (a, m) => a + m.distanceM);
    final totalDur = streetReal.fold(0, (a, m) => a + (m.endMs - m.startMs));
    final avgScore = streetReal.isEmpty
        ? 0.0
        : streetReal.fold(0.0, (a, m) => a + m.score) / streetReal.length;
    final trackDist = trackReal.fold(0.0, (a, m) => a + m.distanceM);
    final trackDur = trackReal.fold(0, (a, m) => a + (m.endMs - m.startMs));
    String tripModeLabel(TripMeta m) => s.t(m.mode.label, switch (m.mode) {
      TripMode.car => 'Car',
      TripMode.moto => 'Moto',
      TripMode.kart => 'Kart',
      TripMode.bike => 'Ride',
    });

    // 行摘要与记录页 / 详情页同一口径：街道给评分，赛道给最佳圈。
    String tripTitle(TripMeta m) {
      final dist = '${(m.distanceM / 1000).toStringAsFixed(2)} km';
      if (m.isTrackMode) {
        final best = trackBestLapMs[m.id];
        final bestText = best == null
            ? s.t('暂无圈速', 'no lap')
            : '${s.t('最佳圈', 'best lap')} ${LapTimer.formatLapTime(best)}';
        final name = m.trackName.isEmpty
            ? s.t('赛道行程', 'Track trip')
            : m.trackName;
        return '${s.t('赛道', 'Track')} · $name · ${tripModeLabel(m)} · $dist · $bestText';
      }
      return '${s.t('街道', 'Street')} · ${tripModeLabel(m)} · $dist · '
          '${s.t('评分', 'Score')} ${m.score.toStringAsFixed(0)}';
    }

    MyTripItem item(TripMeta m) => MyTripItem(
      id: m.id,
      title: tripTitle(m),
      // 高德逆地理编码：两端地名都有时追加“起点 → 终点”，缺一端时
      // 不拼半句（只显示日期），避免“地名 → 终点”这种半成品。
      subtitle:
          '${fmtDate(m.startMs)}${m.startPlace.isNotEmpty && m.endPlace.isNotEmpty ? ' · ${m.startPlace} → ${m.endPlace}' : ''}',
      isFavorite: favorites.contains(m.id),
      isPublic: m.isPublic,
      onTap: () => Navigator.push(
        context,
        DtPageRoute(
          builder: (_) => TripDetailPage(store: store, tripId: m.id),
        ),
      ),
      onToggleFavorite: () async {
        favorites = await store.toggleFavorite(m.id);
        if (mounted) setState(() {});
      },
      onTogglePublic: () async {
        final nt = await store.updateTripSocial(m.id, isPublic: !m.isPublic);
        trips = await store.loadIndex();
        if (mounted) setState(() {});
        // 已上传的行程改公开标记后重新发布（搬桶 + 改云端行）；
        // 没上传过的下次上传时按新标记走对应桶。
        if (nt != null &&
            CloudService.instance.queueStatusFor(m.id) ==
                CloudUploadStatus.done) {
          final r = await CloudService.instance.republishTrip(nt);
          if (mounted) {
            showAppNotice(
              context,
              r.message,
              r.ok ? AppNoticeKind.success : AppNoticeKind.error,
            );
          }
        }
      },
    );
    String modeText(TripMode m) => switch (m) {
      TripMode.car => s.t('汽车', 'Car'),
      TripMode.moto => s.t('摩托', 'Moto'),
      TripMode.kart => s.t('卡丁车', 'Kart'),
      TripMode.bike => s.t('骑行', 'Ride'),
    };
    String trackNameOf(TripMeta m) =>
        m.trackName.isEmpty ? s.t('赛道行程', 'Track trip') : m.trackName;
    // 只统计已拿到真实最佳圈的赛道行程：加载中/无计入圈的一律不补数。
    final trackLaps =
        real
            .where((m) => m.isTrackMode && trackBestLapMs[m.id] != null)
            .toList()
          ..sort(
            (a, b) => trackBestLapMs[a.id]!.compareTo(trackBestLapMs[b.id]!),
          );
    MyBestLap? bestLap;
    if (trackLaps.isNotEmpty) {
      final m = trackLaps.first;
      final info = _trackInfoForTrip(m);
      final sect = _trackSectorBests[_trackKeyForTrip(m)] ?? const <int>[];
      bestLap = MyBestLap(
        trackName: trackNameOf(m),
        time: LapTimer.formatLapTime(trackBestLapMs[m.id]),
        meta: '${fmtDate(m.startMs)} · ${modeText(m.mode)}',
        onTap: () => Navigator.push(
          context,
          DtPageRoute(
            builder: (_) => TripDetailPage(store: store, tripId: m.id),
          ),
        ),
        outline: info == null
            ? const <Offset>[]
            : [for (final p in info.outline) Offset(p.x, p.y)],
        sectorPoints: info == null
            ? const <Offset>[]
            : [for (final p in info.sectorPoints) Offset(p.x, p.y)],
        sectorBestMs: [for (final v in sect) v > 0 ? v : null],
      );
    }
    // 每个赛道取最快的一次；副信息给下场次数和日期，不编名次。
    final bestByTrack = <String, TripMeta>{};
    final sessionsByTrack = <String, int>{};
    for (final m in trackLaps) {
      final key = (m.trackId ?? '').isEmpty ? m.trackName : m.trackId!;
      sessionsByTrack[key] = (sessionsByTrack[key] ?? 0) + 1;
      final cur = bestByTrack[key];
      if (cur == null || trackBestLapMs[m.id]! < trackBestLapMs[cur.id]!) {
        bestByTrack[key] = m;
      }
    }
    final bestTrackEntries = bestByTrack.entries.toList()
      ..sort(
        (a, b) =>
            trackBestLapMs[a.value.id]!.compareTo(trackBestLapMs[b.value.id]!),
      );
    final trackBests = [
      for (final e in bestTrackEntries.take(5))
        MyTrackBest(
          trackName: trackNameOf(e.value),
          time: LapTimer.formatLapTime(trackBestLapMs[e.value.id]),
          meta: s.t(
            '${sessionsByTrack[e.key] ?? 1} 次 · ${fmtDate(e.value.startMs)}',
            '${sessionsByTrack[e.key] ?? 1} sessions · ${fmtDate(e.value.startMs)}',
          ),
          onTap: () => Navigator.push(
            context,
            DtPageRoute(
              builder: (_) => TripDetailPage(store: store, tripId: e.value.id),
            ),
          ),
        ),
    ];
    final profileStats = [
      MyStat(label: s.t('行程', 'Trips'), value: '${streetReal.length}'),
      MyStat(
        label: s.t('总里程', 'Distance'),
        value: formatDistanceKm(totalDist / 1000),
      ),
      MyStat(label: s.t('总时长', 'Time'), value: fmtDur(totalDur)),
      MyStat(
        label: s.t('平均评分', 'Avg score'),
        value: avgScore.toStringAsFixed(0),
      ),
    ];
    final profileTrackStats = [
      MyStat(label: s.t('赛道行程', 'Sessions'), value: '${trackReal.length}'),
      MyStat(
        label: s.t('赛道里程', 'Track km'),
        value: formatDistanceKm(trackDist / 1000),
      ),
      MyStat(label: s.t('赛道用时', 'Track time'), value: fmtDur(trackDur)),
      MyStat(
        label: s.t('最快圈速', 'Best lap'),
        value: trackLaps.isEmpty
            ? s.t('暂无', 'None')
            : LapTimer.formatLapTime(trackBestLapMs[trackLaps.first.id]),
      ),
    ];
    final profileAchievements = _achievements();
    // 成就检测不在 build 阶段做：冷启动时 trips 尚未加载完，build 会被
    // 多次触发，曾导致历史成就被误判为新解锁而连续震动。基线在 _init
    // 数据就绪后静默建立，运行期新解锁由存档流程显式调用检测。

    return MyPage(
      avatarPath: appPrefs.avatarPath,
      username: appPrefs.username,
      userId: appPrefs.userId,
      bio: appPrefs.bio,
      email: appPrefs.email,
      gender: appPrefs.gender,
      birthday: appPrefs.birthday,
      industry: appPrefs.industry,
      vehicleBrand: appPrefs.vehicleBrand,
      vehicleModel: appPrefs.vehicleModel,
      onEditProfile: _editProfile,
      vehicle: vehicleLibrary?.defaultVehicle,
      vehicleSelection: appPrefs.vehicleSelection,
      onOpenGarage: _openVehicleProfiles,
      garageCount: vehicleLibrary?.vehicles.length ?? 0,
      vehicles: vehicleLibrary?.vehicles ?? const [],
      onStartRecording: () => _goTab(0),
      onOpenTripsTab: () => _goTab(2),
      stats: profileStats,
      trackStats: profileTrackStats,
      // 当月汇总：与记录页同一函数、同一口径；未填写时
      // 油耗/花费显示“未填写”，不是 0。
      monthlyStats: (() {
        final summary = _monthlyFuelSummary();
        return [
          MyStat(
            label: s.t('本月里程', 'Month km'),
            value: '${summary.totalDistanceKm.toStringAsFixed(1)} km',
          ),
          MyStat(
            label: s.t('本月油耗', 'Fuel'),
            value: summary.totalLiters == null
                ? s.t('未填写', 'Not set')
                : '${summary.totalLiters!.toStringAsFixed(2)} L',
          ),
          MyStat(
            label: s.t('本月花费', 'Cost'),
            value: summary.totalCost == null
                ? s.t('未填写', 'Not set')
                : '${summary.totalCost!.toStringAsFixed(2)}',
          ),
        ];
      })(),
      monthlyNote: s.t(
        '里程含全部模式。油耗与花费仅汽车/摩托估算，演示不计。',
        'Distance includes all modes. Fuel cost is a car/moto estimate.',
      ),
      trips: real.map(item).toList(),
      posts: real.where((m) => m.isPublic).map(item).toList(),
      favorites: real.where((m) => favorites.contains(m.id)).map(item).toList(),
      achievements: profileAchievements,
      initialSection: MyPageSection.values[myTab.clamp(0, 3)],
      onSectionChanged: (sec) =>
          setState(() => myTab = MyPageSection.values.indexOf(sec)),
      bestLap: bestLap,
      trackBests: trackBests,
      onUploadAll: _uploadAllToCloud,
      uploading: _uploadingAll,
      cloudTotal: real.length,
      accentColor: Theme.of(context).colorScheme.primary,
    );
  }

  Color _vehicleColor(TripMode m) {
    final sel = appPrefs.vehicleSelection;
    return m == TripMode.moto
        ? sel.moto.accent
        : Theme.of(context).colorScheme.primary;
  }

  // 设置改为独立路由页（不再是弹窗）。顶部、菜单、我的页都进同一页。
  // 旧弹窗里的主题/自带字体/头像/隐私截断/传感器重连/人车重量行已保留在
  // 设置页的“更多”区与对应入口里（见 settings_page.dart 末尾的扩展区，
  // 统合时通过回调接回 _showSensors / 字体导入 / 头像导入），不丢功能。
  // 设置改为入口列表页（SettingsHomePage），每行一个子页；
  // 旧长页 SettingsPage 不再从主界面进入，资料编辑入口已从设置侧移除。
  void _openSettings() {
    Navigator.push(
      context,
      DtPageRoute(
        // 设置页里的调试开关要即时回显，这里监听 appPrefs 重建。
        builder: (_) => ListenableBuilder(
          listenable: appPrefs,
          builder: (context, __) => SettingsHomePage(
            onOpenPermission: _openPermissionSettings,
            onOpenTheme: _openThemeSettings,
            onOpenVoice: _openVoiceSettings,
            onOpenTrack: _openTrackSettings,
            onOpenLocation: _openLocationSettings,
            // 设置页传感器校准入口（复用现有标定逻辑，见 sensor_calibration_page.dart）。
            onOpenSensorCalibration: _openSensorCalibration,
            onOpenMapImport: _openMapImport,
            // 油耗费用入口（设置页“地图车标”之后，见 settings_home_page.dart）。
            onOpenFuel: () => Navigator.push(
              context,
              DtPageRoute(
                builder: (_) => FuelSettingsPage(
                  initialConsumption: appPrefs.fuelConsumptionLPer100Km,
                  initialPrice: appPrefs.fuelPricePerLiter,
                  onSaved: (c, p) => appPrefs.setFuelSettings(c, p),
                  // 今日油价：运营方 JSON（多 CDN）+ 本机录入 + 常用地区。
                  fuelPriceService: FuelPriceService(),
                  manualPrices: parseManualPrices(appPrefs.manualFuelPricesJson),
                  initialProvince: appPrefs.fuelPriceRegion,
                  onManualPricesChanged: (prices) async {
                    await appPrefs.setManualFuelPrices(prices);
                  },
                  onProvinceChanged: (p) => appPrefs.setFuelPriceRegion(p),
                  // 自动定位 province：当前坐标 → 高德逆地理 → 匹配油价表省份。
                  // 任一环节失败返回 null，页面保留已存地区，绝不编造。
                  resolveProvince: () async {
                    final lat = rec.curLat;
                    final lon = rec.curLon;
                    if (lat == 0 && lon == 0) return null;
                    final place = await reverseGeocode(lat, lon);
                    if (place == null) return null;
                    final address = place.formattedAddress.isNotEmpty
                        ? place.formattedAddress
                        : place.shortName;
                    return matchProvinceFromAddress(
                      address,
                      kChinaProvinceNames,
                    );
                  },
                ),
              ),
            ),
            // 车辆档案入口（油耗费用之后）；车库行直接展示当前车辆。
            onOpenVehicle: _openVehicleProfiles,
            currentVehicle: vehicleLibrary?.defaultVehicle,
            // 崩溃日志导出（Dart + 原生合并，仅本机）。
            onExportCrashLog: _exportCrashLog,
            onOpenTrackReview: () => Navigator.push(
              context,
              DtPageRoute(
                builder: (_) => TrackSubmissionReviewPage(
                  store: CallbackSubmissionStore(
                    read: () => appPrefs.trackSubmissionsJson,
                    write: appPrefs.setTrackSubmissionsJson,
                  ),
                  loadRemote: CloudService.instance.listTrackSubmissions,
                  submitReview: (sub, decision, note) =>
                      CloudService.instance.reviewCloudTrackSubmission(
                    sub,
                    decision: decision,
                    reviewNote: note,
                  ),
                ),
              ),
            ),
            countdownVibration: appPrefs.countdownVibration,
            onCountdownVibrationChanged: (v) =>
                appPrefs.setCountdownVibration(v),
            keepScreenOn: appPrefs.keepScreenOn,
            onKeepScreenOnChanged: (v) => appPrefs.setKeepScreenOn(v),
            recordingMap3d: appPrefs.recordingMap3d,
            onRecordingMap3dChanged: (v) => appPrefs.setRecordingMap3d(v),
            autoStartPrompt: appPrefs.autoStartPrompt,
            onAutoStartPromptChanged: (v) => appPrefs.setAutoStartPrompt(v),
            videoRecording: videoEnabled,
            onVideoRecordingChanged: (v) => setState(() => videoEnabled = v),
            trimPrivacy: trimPrivacy,
            onTrimPrivacyChanged: (v) => setState(() => trimPrivacy = v),
          ),
        ),
      ),
    );
  }

  // 设置子页的直达入口（供 _openSettings 的入口列表与
  // 侧拉菜单“设置快捷”共用，同一子页不写两套跳转逻辑）。
  /// 车辆档案入口：推 VehicleProfilePage；onChanged 里
  /// 保存车辆库，检测到车辆被删时用 Store 批量回退绑定行程
  /// （行程本身不删），随后刷新索引与列表。
  Future<void> _openVehicleProfiles() async {
    final lib = await store.loadVehicleLibrary();
    if (!mounted) return;
    var prevIds = lib.vehicles.map((v) => v.id).toSet();
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => VehicleProfilePage(
          initialProfiles: lib.vehicles,
          initialFuelLogs: lib.fuelLogs,
          initialDefaultVehicleId: lib.defaultVehicleId,
          onChanged: (next) async {
            await store.saveVehicleLibrary(next);
            final deleted = prevIds
                .where((id) => !next.vehicles.any((v) => v.id == id))
                .toList();
            for (final id in deleted) {
              await store.rebindTripsAfterVehicleDeleted(id);
            }
            prevIds = next.vehicles.map((v) => v.id).toSet();
            vehicleLibrary = next;
            trips = await store.loadIndex();
            _refreshTrackBestLaps();
            if (mounted) setState(() {});
          },
        ),
      ),
    );
  }

  void _openPermissionSettings() {
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => PermissionSettingsPage(
          videoRecording: videoEnabled,
          onVideoRecordingChanged: (v) => setState(() => videoEnabled = v),
          bluetoothEnabled: bleEnabled,
          onBluetoothChanged: (v) => setState(() => bleEnabled = v),
          voiceEnabled: VoiceService.instance.settings.enabled,
          onVoiceChanged: (v) => VoiceService.instance.updateSettings(
            VoiceService.instance.settings.copyWith(enabled: v),
          ),
        ),
      ),
    );
  }

  void _openThemeSettings() {
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => ThemeSettingsPage(
          initial: ThemeChoice(
            accent: appPrefs.themeColor,
            presetId: appPrefs.themePreset,
          ),
          onAccentChanged: (c) => appPrefs.setThemeChoice(c),
          vehicleMarkerInitial: appPrefs.vehicleSelection,
          onVehicleMarkerChanged: (sel) => appPrefs.setVehicleSelection(sel),
          // APP 图标切换——先持久化选择，再调原生切桌面 alias；
          // 原生失败也不丢选择，下次冷启动按持久化选择重新同步。
          appIconInitial: appPrefs.appIcon,
          onAppIconChanged: (key) async {
            await appPrefs.setAppIcon(key);
            await Native.setAppIcon(key);
          },
          latinFontInitial: appPrefs.latinFont,
          onLatinFontChanged: appPrefs.setLatinFont,
        ),
      ),
    );
  }

  // 赛道记录数据分析页（TrackHomePage：赛道行程分组 + 分析 +
  // 模式说明），由记录页入口卡片进入。
  // 入口只做查看/分析，不再要求外接定位硬件就绪（开录前的硬件门槛
  // 仍在 _beginRecording 里保留）。
  void _openTrackHome() {
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => TrackHomePage(
          metas: trips,
          bestLapMsByTripId: trackBestLapMs,
          loadTrip: store.loadTrip,
          onDeleteTrip: _deleteTrackTrip,
          store: store,
        ),
      ),
    );
  }

  /// 删除一条赛道行程：走 store.deleteTrip（同时清索引、收藏、
  /// 照片副本与文件），成功后刷新行程索引与该赛道最佳圈。
  Future<bool> _deleteTrackTrip(TripMeta m) async {
    try {
      await store.deleteTrip(m.id);
    } catch (_) {
      return false;
    }
    final metas = await store.loadIndex();
    await _refreshTrackBestLaps();
    if (mounted) setState(() => trips = metas);
    return true;
  }

  /// 卡丁车准备页：确认硬件、手机放置，再拉起现有赛道选择。
  void _openKartPrep() {
    if (!_requireTrackHardware()) return;
    Navigator.push(
      context,
      DtPageRoute(
        builder: (pageCtx) => KartPrepPage(
          selectedTrackName:
              selectedPackage?.nameCn ?? selectedTrack?.nameCn ?? '',
          onPickTrack: () {
            Navigator.of(pageCtx).pop();
            _openTrackCatalogSheet();
          },
          onConnectDevice: () {
            Navigator.of(pageCtx).pop();
            _openDeviceCenter();
          },
          onCreateMeasuredTrack: () {
            Navigator.of(pageCtx).pop();
            unawaited(_openCustomTrackCreator(CustomTrackMethod.measured));
          },
          onCreateSatelliteTrack: () {
            Navigator.of(pageCtx).pop();
            unawaited(_openCustomTrackCreator(CustomTrackMethod.satellite));
          },
          onCreateAutoTrack: () {
            Navigator.of(pageCtx).pop();
            unawaited(_openAutoTrackCreator());
          },
        ),
      ),
    );
  }

  /// 自动采集建赛：穿戴装备前布防一次，上车后按速度自动开始 / 停车自动
  /// 收尾并保存草稿；赛后用户可再到赛道库/编辑器微调中心线与起终点。
  Future<void> _openAutoTrackCreator() async {
    if (!_requireTrackHardware()) return;
    final result = await Navigator.push<CustomTrackResult>(
      context,
      DtPageRoute(
        builder: (_) => CustomTrackCreatePage(
          initialMethod: CustomTrackMethod.measured,
          fixStream: _externalFixController.stream,
          initialFix: _blediyFeed.latest,
          initialFixAtMs: externalGpsStatus.value.lastFixAtMs,
          autoMode: true,
          onAutoDraft: (pkg) {
            // 页面内已生成草稿，这里只负责持久化与提示（不进编辑器）。
            unawaited(_saveAutoDraft(pkg));
          },
        ),
      ),
    );
    if (result == null || !mounted) return;
    // 结果已由 onAutoDraft 处理；此处仅兜底（回调未触发时补存）。
    if (!result.autoSaved) await _saveAutoDraft(result.package);
  }

  Future<void> _saveAutoDraft(TrackPackage pkg) async {
    try {
      await TrackLibraryService.instance.savePackage(pkg);
      if (!mounted) return;
      setState(() {
        trackMode = true;
        rec.roadSnapEnabled = false;
        selectedTrack = trackInfoForPackage(pkg);
        selectedPackage = pkg;
      });
      _trackGeofence.reset();
      unawaited(_syncTrackAutomation());
      showAppNotice(
        context,
        '赛道已自动采集并保存草稿：${pkg.nameCn}（可在编辑器微调）',
        AppNoticeKind.success,
      );
    } catch (_) {
      if (mounted) {
        showAppNotice(context, '赛道草稿保存失败，请在赛道库重试', AppNoticeKind.error);
      }
    }
  }

  /// 两种建赛方式都先形成草稿，再在同一个编辑器里核对并保存。
  Future<void> _openCustomTrackCreator(CustomTrackMethod method) async {
    if (!_requireTrackHardware()) return;
    final initialAnchor = (rec.curLat != 0 || rec.curLon != 0)
        ? GeoPoint(rec.curLat, rec.curLon)
        : null;
    final result = await Navigator.push<CustomTrackResult>(
      context,
      DtPageRoute(
        builder: (_) => CustomTrackCreatePage(
          initialMethod: method,
          fixStream: _externalFixController.stream,
          initialFix: _blediyFeed.latest,
          initialFixAtMs: externalGpsStatus.value.lastFixAtMs,
          initialAnchor: initialAnchor,
        ),
      ),
    );
    if (result == null || !mounted) return;
    await Navigator.push<void>(
      context,
      DtPageRoute(
        builder: (_) => TrackPackageEditorPage(
          package: result.package,
          initialCenter: result.initialCenter,
          initialSatelliteOn: result.initialSatelliteOn,
          onSave: (pkg) async {
            try {
              await TrackLibraryService.instance.savePackage(pkg);
              if (!mounted) return;
              setState(() {
                trackMode = true;
                rec.roadSnapEnabled = false;
                selectedTrack = trackInfoForPackage(pkg);
                selectedPackage = pkg;
              });
              _trackGeofence.reset();
              unawaited(_syncTrackAutomation());
              showAppNotice(
                context,
                '赛道已保存并选中：${pkg.nameCn}',
                AppNoticeKind.success,
              );
            } catch (_) {
              if (mounted) {
                showAppNotice(context, '赛道保存失败，请重试', AppNoticeKind.error);
              }
            }
          },
        ),
      ),
    );
  }

  /// 抽屉“赛道库”入口：直推赛道库页（数据包管理器）。
  void _openTrackLibrary() {
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) =>
            TrackLibraryPage(metas: trips, loadTrip: store.loadTrip),
      ),
    );
  }

  // 左侧菜单“赛道知识库”入口，静态参考页（9 分类 × 25 篇），
  // 内容见 track_knowledge.dart，规则以当年规则与当日简报为准。
  void _openTrackKnowledge() {
    Navigator.push(
      context,
      DtPageRoute(builder: (_) => const TrackKnowledgePage()),
    );
  }

  // 性能测试挑战主入口（首页）与记录页小入口共用同一页。
  void _openPerformanceChallenge() {
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => PerformanceChallengePage(
          onBack: () => Navigator.of(context).pop(),
          recorder: rec,
          environmentReader: () => _blediyFeed.fusion.latestBaro,
          // 0-400 只认自研硬件供数（BLE 外接 GNSS 正在接管定位）。
          hardwareCheck: () => rec.externalGpsActive,
        ),
      ),
    );
  }

  void _openVoiceSettings() {
    Navigator.push(
      context,
      DtPageRoute(builder: (_) => const VoiceSettingsPage()),
    );
  }

  void _openTrackSettings() {
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => TrackSettingsPage(
          onChanged: (ts) {
            final wasTelemetryEnabled = _trackSettings.telemetryEnabled;
            final oldTelemetryPort = _trackSettings.telemetryPort;
            if (mounted) {
              final old = _trackSettings;
              setState(() {
                _trackSettings = ts;
                _showTrackDelta = ts.showDelta;
                if (ts.liveLayout == TrackLiveLayout.dataFirst) {
                  _trackLandscapeFullMap = false;
                }
              });
              if (old.sessionGoalType != ts.sessionGoalType ||
                  old.sessionGoalLaps != ts.sessionGoalLaps ||
                  old.sessionGoalMinutes != ts.sessionGoalMinutes) {
                _sessionGoalReminderSent = false;
              }
              if (old.autoStart != ts.autoStart ||
                  old.autoStop != ts.autoStop) {
                _trackGeofence.reset();
              }
              unawaited(_syncTrackAutomation());
              // 录制中改端口设置：立即按新值重起 / 停掉端口（不重建录制）。
              if (trackMode &&
                  rec.isRecording &&
                  (wasTelemetryEnabled != ts.telemetryEnabled ||
                      oldTelemetryPort != ts.telemetryPort)) {
                if (!ts.telemetryEnabled) {
                  unawaited(_telemetry.stop());
                } else {
                  unawaited(_startTelemetry());
                }
              }
            }
          },
          onOpenSensorCalibration: _openSensorCalibration,
          onOpenSectorEditor: selectedPackage == null
              ? null
              : () => _editTrackPackage(selectedPackage!),
          sectorEditorTrackName: selectedPackage?.nameCn,
          onOpenSubmissions: () => Navigator.push(
            context,
            DtPageRoute(
              builder: (_) => TrackSubmissionPage(
                store: CallbackSubmissionStore(
                  read: () => appPrefs.trackSubmissionsJson,
                  write: appPrefs.setTrackSubmissionsJson,
                ),
                transport: CloudBaseSubmissionTransport(),
                loadRemote: CloudService.instance.listTrackSubmissions,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 启动工程师实时数据端口。失败只提示，不打断录制（端口被占用等
  /// 情况录制照常进行）。
  Future<void> _startTelemetry() async {
    final ok = await _telemetry.start(
      rec: rec,
      port: _trackSettings.telemetryPort,
      trackName: selectedTrack?.nameCn ?? '',
    );
    if (!ok && mounted) {
      showAppNotice(
        context,
        '实时数据端口启动失败：${_telemetry.lastError ?? '未知错误'}',
        AppNoticeKind.warning,
      );
    }
    if (ok) {
      // 计时器可能已先建成（录制中打开端口 / 换端口），同步给端口。
      _telemetry.timer = liveLapTimer;
      _telemetry.pushSession('start');
    }
    if (mounted) setState(() {});
  }

  /// 录制页「数据端口」药丸点开的说明：访问地址 + 复制 + 使用提示。
  Future<void> _showTelemetrySheet() async {
    final ips = _telemetry.addresses;
    final port = _telemetry.port;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141414),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.lan, size: 18, color: Colors.white),
                SizedBox(width: 8),
                Text('工程师实时数据端口',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text('端口 $port · 已连接 ${_telemetry.clientCount} 台',
              style: const TextStyle(fontSize: 13, color: Colors.white70),
            ),
            const SizedBox(height: 14),
            if (ips.isEmpty)
              Text('未获取到局域网地址：请确认手机已连接 Wi-Fi 后重新开始录制。',
                style: TextStyle(fontSize: 13, color: Colors.orange),
              ),
            if (ips.isNotEmpty) ...[
              _telemetryUrlRow('查看页', _telemetry.viewerUrl),
              const SizedBox(height: 6),
              _telemetryUrlRow('WebSocket', _telemetry.wsUrl),
              const SizedBox(height: 6),
              _telemetryUrlRow('配对码', _telemetry.pairingCode),
              if (ips.length > 1)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('其他网卡：${ips.skip(1).join('、')}',
                    style: const TextStyle(fontSize: 12, color: Colors.white38),
                  ),
                ),
            ],
            const SizedBox(height: 14),
            Text('手机与电脑连同一 Wi-Fi，浏览器打开查看页即可实时看速度、圈速、G 值与曲线；'
              '录制结束端口自动关闭。查看页/WebSocket 链接已带配对 key，等同于访问凭证，'
              '请只发给可信任的工程师，不要公开分享。',
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: Colors.white54,
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(S.current.t('知道了', 'Got it')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _telemetryUrlRow(String label, String url) {
    return Row(
      children: [
        SizedBox(
          width: 84,
          child: Text(
            label,
            style: const TextStyle(fontSize: 13, color: Colors.white54),
          ),
        ),
        Expanded(
          child: SelectableText(
            url,
            style: const TextStyle(fontSize: 13, color: Colors.white),
          ),
        ),
        IconButton(
          tooltip: '复制',
          icon: const Icon(Icons.copy, size: 18),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: url));
            if (mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text(S.current.t('已复制', 'Copied'))));
            }
          },
        ),
      ],
    );
  }

  void _openLocationSettings() {
    Navigator.push(
      context,
      DtPageRoute(builder: (_) => const SatelliteSettingsPage()),
    );
  }

  /// 硬件数据源下的「标定」：只读 `/api/status` 的自动校准结果，
  /// 并确认一次安装方向；不再要求用户行驶到 18 km/h。
  ///
  /// 自动校准由固件开机完成（IMU 零偏 / 气压计零点），App 不重复
  /// 触发，避免两套校准互相覆盖。
  void _showHardwareCalibrationSheet() {
    final service = FirmwareUpdateService();
    DeviceRuntimeStatus? status;
    var loading = true;
    var fetched = false;
    var mount = appPrefs.mountCalibration;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0B0E13),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          Future<void> refresh() async {
            setSheet(() => loading = true);
            final s = await service.readStatus();
            if (!ctx.mounted) return;
            setSheet(() {
              loading = false;
              status = s;
            });
          }

          if (!fetched) {
            fetched = true;
            WidgetsBinding.instance.addPostFrameCallback((_) => refresh());
          }

          Future<void> confirmMount() async {
            final picked = await showDialog<MountOrientation>(
              context: ctx,
              builder: (d) => SimpleDialog(
                title: Text(S.current.t('选择设备安装方向', 'Choose device orientation')),
                children: [
                  for (final o in MountOrientation.values)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(d, o),
                      child: Text(o.label),
                    ),
                ],
              ),
            );
            if (picked == null) return;
            final next = MountCalibration(
              orientation: picked,
              yawOffsetDeg: mount.yawOffsetDeg,
              calibratedAtMs: DateTime.now().millisecondsSinceEpoch,
            );
            rec.setMountCalibration(next);
            await appPrefs.setMountCalibration(next);
            if (!ctx.mounted) return;
            setSheet(() => mount = next);
          }

          final device = externalGpsStatus.value.deviceName;
          return SafeArea(
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text('硬件校准状态',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '重新检测',
                          onPressed: loading ? null : refresh,
                          icon: loading
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.refresh),
                        ),
                      ],
                    ),
                    Text(
                      device.isEmpty
                          ? '设备开机后会自动完成 IMU 与气压计校准，无需行驶标定。'
                          : '$device 开机后会自动完成 IMU 与气压计校准，无需行驶标定。',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 12),
                    _hwStatusRow(
                      '陀螺 / 加速度计',
                      status?.imuReady,
                      '已校准',
                      '校准中',
                      loading,
                    ),
                    _hwStatusRow(
                      '气压计',
                      status?.baroReady,
                      '零点已校',
                      '校准中',
                      loading,
                    ),
                    _hwStatusRow(
                      '卫星定位',
                      status?.hasFix,
                      status?.satellites == null
                          ? '已定位'
                          : '已定位 · ${status!.satellites} 颗',
                      '等待定位',
                      loading,
                    ),
                    const Divider(height: 24),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('安装方向',
                                style: TextStyle(fontSize: 13),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                mount.configured
                                    ? mount.summary
                                    : '尚未确认（${mount.orientation.label}）',
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        OutlinedButton(
                          onPressed: confirmMount,
                          child: Text(mount.configured ? '重新确认' : '确认方向'),
                        ),
                      ],
                    ),
                    if (!mount.configured) ...[
                      const SizedBox(height: 8),
                      Text('确认前请先选好安装姿态：装歪会让姿态角整体偏移，'
                        '横装可在“传感器校准”里补 ±90° 补偿角。',
                        style: TextStyle(
                          color: Colors.white38,
                          fontSize: 11,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _hwStatusRow(
    String label,
    bool? ok,
    String okText,
    String pendingText,
    bool loading,
  ) {
    final Color color;
    final String text;
    if (ok == true) {
      color = const Color(0xFF22C55E);
      text = okText;
    } else if (ok == false) {
      color = const Color(0xFFF59E0B);
      text = pendingText;
    } else {
      color = Colors.white38;
      text = loading ? '读取中…' : '未读取到';
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(Icons.circle, size: 8, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: const TextStyle(fontSize: 13))),
          Text(text, style: TextStyle(color: color, fontSize: 12)),
        ],
      ),
    );
  }

  // 传感器校准页：车头标定启动复用旧标定底部表同一流程
  // （权限复查 + beginCalibration + startLocation + startSensors）。
  void _openSensorCalibration() {
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => SensorCalibrationPage(
          recorder: rec,
          onSaveMountCalibration: (calibration) async {
            rec.setMountCalibration(calibration);
            await appPrefs.setMountCalibration(calibration);
          },
          onStartHeadingCalibration: () async {
            await _requestPerm();
            rec.beginCalibration();
            await Native.startLocation();
            await Native.startSensors();
          },
        ),
      ),
    );
  }

  void _openMapImport() {
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => MapImportPage(
          onRequestImport: (kind) async {
            final path = await Native.pickFile('file');
            if (path == null) return null;
            final extErr = checkSupportedExtension(path);
            if (extErr != null) return MapImportResult.fail(extErr);
            try {
              final res = await mis.MapImportService.instance.importFile(
                File(path),
              );
              final pageKind = res.kind == 'tiles'
                  ? MapImportKind.tileZip
                  : res.kind == 'overlay'
                  ? (res.format == 'kml'
                        ? MapImportKind.kml
                        : MapImportKind.geojson)
                  : MapImportKind.styleJson;
              return MapImportResult.ok(
                ImportedMapResource(
                  id: res.id,
                  name: res.name,
                  kind: pageKind,
                  enabled: res.enabled,
                  sizeBytes: 0,
                ),
              );
            } on mis.MapImportException catch (e) {
              return MapImportResult.fail(e.message);
            } catch (e) {
              return MapImportResult.fail('导入失败：$e');
            }
          },
          onToggle: (r) =>
              mis.MapImportService.instance.setEnabled(r.id, r.enabled),
          onDelete: (r) => mis.MapImportService.instance.deleteResource(r.id),
        ),
      ),
    );
  }

  void _openDataExport() {
    Navigator.push(
      context,
      DtPageRoute(builder: (_) => DataExportPage(store: store)),
    );
  }

  void _openCommuteReport() {
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) =>
            CommuteReportPage(metas: trips, loadTrip: store.loadTrip),
      ),
    );
  }

  void _openMaintenance() {
    final odometerKm = trips
        .where((m) => !m.demo)
        .fold<double>(0, (a, m) => a + m.distanceM / 1000);
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => MaintenancePage(
          odometerKm: odometerKm,
          fuelLPer100Km: appPrefs.fuelConsumptionLPer100Km,
          fuelPricePerLiter: appPrefs.fuelPricePerLiter,
          kwhPer100Km: appPrefs.kwhPer100Km,
          lastServiceOdometerKm: appPrefs.lastServiceOdometerKm,
          lastTireChangeOdometerKm: appPrefs.lastTireChangeOdometerKm,
          lastBrakeChangeOdometerKm: appPrefs.lastBrakeChangeOdometerKm,
          lastInspectionDate: appPrefs.lastInspectionDate,
          onSave: appPrefs.setMaintenanceSettings,
        ),
      ),
    );
  }

  /// 赛道选择（赛道库版）：底部弹出包列表，选中即把该包定为本次赛道
  /// （trackMode=true + selectedTrack 为包适配的 TrackInfo +
  /// selectedPackage 为包本身，供计时取经纬度起终点 / 分段点）。
  /// 行首 ⓘ 打开简介页（官方条目走 TrackDetailPage，用户赛道走
  /// TrackPackageInfoPage），简介页点“在赛道模式中使用该赛道”时
  /// 以条目 / 包作为结果返回，本处再设为本次赛道并关闭选择器。
  /// 骑行模式下选了赛道也不会进赛道计时（_endTrip 的 isTrack 判定
  /// 排除骑行），切回汽车/摩托后该选择仍有效。
  void _openTrackCatalogSheet() async {
    // 选赛道即进入赛道计时链路，先过硬件门槛。
    if (!_requireTrackHardware()) return;
    // 点击后立刻弹出赛道库，不再先 await 资源加载。
    //
    // 旧实现是 `await loadAll()` 之后才 showModalBottomSheet：加载期间
    // 没有任何反馈，资源多 / 磁盘慢时用户会觉得按钮“完全失效”；一旦
    // 加载抛错，回调直接中断，更加毫无反应。现在把加载、失败与重试
    // 都放进表内（_TrackCatalogSheet），保证任何情况下点击都有可见响应。
    //
    // 定位自动匹配改成数据就绪后异步补一次，不阻塞弹表、失败也不影响
    // 表内正常选赛道。
    TrackLibraryService.instance.loadAll().then<void>((snap) {
      if (!mounted || selectedPackage != null) return;
      final autoMatched = matchTrackAt(_currentFixGeoPoint(), snap.official);
      final picked = autoMatched?.package;
      if (picked == null) return;
      setState(() {
        trackMode = true;
        rec.roadSnapEnabled = false;
        selectedTrack = trackInfoForPackage(picked);
        selectedPackage = picked;
      });
      _trackGeofence.reset();
      unawaited(_syncTrackAutomation());
      showAppNotice(
        context,
        '已按定位匹配赛道：${picked.nameCn}（约 ${autoMatched!.distanceM.round()} m）',
        AppNoticeKind.success,
      );
    }, onError: (_) {});

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (_, ctrl) => _TrackCatalogSheet(
          scrollController: ctrl,
          selectedId: selectedTrack?.id,
          here: _currentFixGeoPoint(),
          onSelected: (pkg) {
            final problem = kartTrackProblem(pkg);
            setState(() {
              trackMode = true;
              rec.roadSnapEnabled = false;
              selectedTrack = trackInfoForPackage(pkg);
              selectedPackage = pkg;
            });
            _trackGeofence.reset();
            unawaited(_syncTrackAutomation());
            Navigator.pop(ctx);
            if (problem != null) {
              showAppNotice(
                context,
                '已选「${pkg.nameCn}」，但$problem，开始计时前需补全',
                AppNoticeKind.warning,
              );
            }
          },
          onInfo: (pkg) async {
            final entry = encyclopediaTracks
                .where((e) => e.id == pkg.id)
                .firstOrNull;
            if (entry != null) {
              final picked = await Navigator.push<EncyclopediaTrack>(
                ctx,
                DtPageRoute(
                  builder: (_) => TrackDetailPage(track: entry, package: pkg),
                ),
              );
              if (picked != null && ctx.mounted) {
                setState(() {
                  trackMode = true;
                  rec.roadSnapEnabled = false;
                  selectedTrack = trackInfoForPackage(pkg);
                  selectedPackage = pkg;
                });
                _trackGeofence.reset();
                unawaited(_syncTrackAutomation());
                Navigator.pop(ctx);
              }
            } else {
              final picked = await Navigator.push<TrackPackage>(
                ctx,
                DtPageRoute(builder: (_) => TrackPackageInfoPage(
                  package: pkg,
                  onSubmit: pkg.isUserTrack
                      ? () => Navigator.push(
                            context,
                            DtPageRoute(
                              builder: (_) => TrackSubmissionPage(
                                store: CallbackSubmissionStore(
                                  read: () => appPrefs.trackSubmissionsJson,
                                  write: appPrefs.setTrackSubmissionsJson,
                                ),
                                transport: CloudBaseSubmissionTransport(),
                                loadRemote: CloudService.instance.listTrackSubmissions,
                                initialPackage: pkg,
                              ),
                            ),
                          )
                      : null,
                )),
              );
              if (picked != null && ctx.mounted) {
                setState(() {
                  trackMode = true;
                  rec.roadSnapEnabled = false;
                  selectedTrack = trackInfoForPackage(picked);
                  selectedPackage = picked;
                });
                _trackGeofence.reset();
                unawaited(_syncTrackAutomation());
                Navigator.pop(ctx);
              }
            }
          },
        ),
      ),
    );
  }

  void _openDeviceCenter() {
    // 底栏设备页：与记录/我的同壳同切换动画。若当前不在主壳
    //（例如设置子页），仍 push 独立页（带返回），chrome 保持可用。
    final route = ModalRoute.of(context);
    final onRoot = route?.isFirst ?? true;
    if (onRoot) {
      _goTab(1);
      return;
    }
    Navigator.push(
      context,
      DtPageRoute(builder: (_) => DeviceCenterPage(store: store)),
    );
  }

  Future<void> _showSensors() async {
    // 下次自动连上次设备（本机文件持久化，非云端）
    try {
      final dir = await Native.getFilesDir();
      final f = File('$dir/last_ble.txt');
      if (await f.exists() && bleConnected == null) {
        final last = (await f.readAsString()).trim();
        if (last.isNotEmpty) await Native.connectBle(last);
      }
    } catch (e, st) {
      CrashLog.ignore(e, st);
    }
    await Native.startBleScan();
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          return AlertDialog(
            title: Text(S.current.t('骑行传感器（BLE）', 'Cycling sensor (BLE)')),
            content: SizedBox(
              width: double.maxFinite,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (rec.bleBatteryNote != null)
                    Text(
                      rec.bleBatteryNote!,
                      style: const TextStyle(color: Colors.orange),
                    ),
                  Text('已连接：${bleConnected ?? '无'}',
                    style: const TextStyle(color: Colors.white70),
                  ),
                  const SizedBox(height: 8),
                  if (bleDevices.isEmpty) Text(S.current.t('正在扫描…请把传感器唤醒（转动曲柄 / 踩踏）', 'Scanning... wake sensor (pedal/crank)')),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: bleDevices.map((d) {
                        final addr = d['address'] as String? ?? '';
                        return ListTile(
                          title: Text(d['name'] as String? ?? addr),
                          subtitle: Text(
                            '${d['type'] as String? ?? '未知'} · 信号 ${d['rssi'] ?? ''}',
                          ),
                          trailing: bleConnected == addr
                              ? const Icon(Icons.check, color: Colors.green)
                              : null,
                          onTap: () async {
                            await Native.connectBle(addr);
                            setD(() {});
                          },
                        );
                      }).toList(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () async => Native.disconnectBle(),
                          child: Text(S.current.t('断开', 'Disconnect')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () async {
                            await Native.zeroCalibrate();
                            if (context.mounted)
                              showAppNotice(
                                context,
                                '已向功率计发送归零请求（设备支持时生效）',
                                AppNoticeKind.success,
                              );
                          },
                          child: Text(S.current.t('功率计归零', 'Zero power meter')),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // 外接设备中心：运动相机 + 其他传感器 + BleDIY GPS 入口。
                  OutlinedButton.icon(
                    icon: const Icon(Icons.devices),
                    label: Text(S.current.t('外接设备中心（运动相机 / 其他传感器 / BleDIY GPS）', 'External devices (camera / sensors / GPS)')),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _openDeviceCenter();
                    },
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  await Native.stopBleScan();
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                child: Text(S.current.t('关闭', 'Close')),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildIdleHome() {
    // 两颗药丸下移到本页屏幕中间。做法不是固定大间距
    // （小屏会溢出、大屏仍偏上），而是三段式真居中：
    // 本页是 PageView 里 Expanded 的一页、高度有界，LayoutBuilder
    // 拿到该页高度后，SingleChildScrollView 内用 ConstrainedBox
    //（minHeight = 页高 − 纵向 padding 8+24）把 Column 撑满整页，
    // Column 用 spaceBetween 在“顶部留白 / 药丸组 / 底部组”三段间
    // 均分剩余空间。上次赛道记录已移到模式行下方，只在赛道模式
    // 出现，不再作为独立卡片夹在每页顶部。
    const topGroup = SizedBox(height: 12);
    // 两颗药丸同宽 kTogglePillWidth = 280（见 satellite_pill.dart），
    // 之间 SizedBox 高 10；开关逻辑与默认值不动。
    // （CompactTogglePill：视觉高 32 / 字 14 / 整行可点区 44），
    // 两颗药丸上下排在同一区域、同一 Column 内居中对齐；只改
    // 开关组件与布局，视频录制逻辑（videoEnabled → _beginRecording
    // 的相机/录像流程）原封不动，默认仍关闭。
    final pillsGroup = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rec.mode != TripMode.bike)
          Center(
            child: CompactTogglePill(
              icon: Icons.videocam,
              label: '同步视频记录',
              value: videoEnabled,
              onChanged: (v) => setState(() => videoEnabled = v),
            ),
          ),
        // 两颗药丸之间明确间距 10（框线/阴影只在各自药丸
        // 容器内，不再视觉挤在一起）；骑行模式无视频药丸时此间距
        // 不出现，卫星药丸直接接在实时行下方。
        if (rec.mode != TripMode.bike) const SizedBox(height: 10),
        // 不显示“同步视频：已开启（开始后以后置摄像头录像）”这一行。
        // 它是夹在视频药丸和直连卫星药丸之间的一段说明文字，开启后多出一行，
        // 直接把直连卫星按钮往下挤（用户反馈“文字侵占直连卫星按钮”）。
        // 视频开关自身的开/关状态已经足够表达，不需要再占一行。
        if (videoError != null)
          Center(
            child: Text('视频提示：$videoError',
              style: const TextStyle(color: Colors.orange, fontSize: 12),
            ),
          ),
        // 开始前快速开关改成与定位子页同款紧凑 pill
        // （视觉高 32 / 字 14 / 整行可点区 44）。AnimatedBuilder 跟随
        // SatelliteService，卫星数实时更新；暂无快照时显示“—”，不编数。
        Center(
          child: AnimatedBuilder(
            animation: SatelliteService.instance,
            builder: (_, __) {
              final svc = SatelliteService.instance;
              return CompactSatellitePill(
                value: appPrefs.directSatellite,
                satelliteCount: svc.latest == null ? null : svc.visibleCount,
                onChanged: (v) async {
                  final r = await SatelliteService.instance.setDirectMode(v);
                  if ((r['ok'] as bool?) == true) {
                    await appPrefs.setDirectSatellite(v);
                    if (mounted) setState(() {});
                  } else if (mounted) {
                    showAppNotice(
                      context,
                      '直连卫星切换失败：${r['error'] ?? '请先授予定位权限'}',
                      AppNoticeKind.error,
                    );
                  }
                },
              );
            },
          ),
        ),
      ],
    );
    final bottomGroup = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 20),
        if (rec.mode == TripMode.bike)
          OutlinedButton.icon(
            icon: const Icon(Icons.bluetooth),
            label: Text(S.current.t('骑行传感器', 'Cycling sensor')),
            onPressed: _showSensors,
          ),
        if (rec.bleBatteryNote != null)
          Text(
            rec.bleBatteryNote!,
            style: const TextStyle(color: Colors.orange, fontSize: 12),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final centered = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [topGroup, pillsGroup, bottomGroup],
        );
        // PageView 约束有界时才做撑满居中；无界时退回普通滚动列，
        // 避免 Expanded/撑满约束在无界高度下报错。
        if (!constraints.maxHeight.isFinite) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: centered,
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight - 32),
            child: centered,
          ),
        );
      },
    );
  }

  /// 记录页分页指示点（圆点 + 文字），点按切页。
  Widget _recMapPageTab(int index, String label) {
    final active = _recMapPageIndex == index;
    return RippleTap(
      onTap: () {
        if (_recMapPageIndex != index) {
          _recMapPageController.animateToPage(
            index,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          );
        }
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: active ? const Color(0xFFE10600) : Colors.white38,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: active ? Colors.white : Colors.white54,
              fontSize: 12,
              fontWeight: active ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecording() {
    final s = S.of(context);
    final cLat = rec.curLat != 0
        ? rec.curLat
        : (rec.points.isNotEmpty ? rec.points.last.lat : 31.2304);
    final cLon = rec.curLon != 0
        ? rec.curLon
        : (rec.points.isNotEmpty ? rec.points.last.lon : 121.4737);
    final now = DateTime.now().millisecondsSinceEpoch;
    final trail = rec.gHistory.where((g) => now - g.timeMs <= 5000).toList();
    // 赛道面板判定只看模式选择，不看 liveLapTimer：计时器是首个 GPS 点
    // 到达后才异步建成，旧条件（timer != null）会让赛道模式开局回落
    // 到街道 3D 地图，这就是“很大概率还是街道界面”的根因。
    final isTrackPage = trackMode && selectedTrack != null;
    // 赛道自动暂停开关：赛道模式开、街道模式关（街道绝不
    // 自动暂停，见 Recorder.trackAutoPauseTick）。
    rec.trackAutoPauseEnabled = isTrackPage;
    // Ghost 历史列表异步预热：每次进入赛道模式（或换赛道）时
    // 在 postFrame 触发一次，不阻塞 build。
    if (isTrackPage) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _ensureGhostHistoryLoaded();
      });
    }
    // 暂停/恢复切换（500ms 内连点防抖）；赛道紧凑按钮与
    // 街道半宽按钮共用同一份逻辑，只改布局，不改行为。
    Future<void> togglePause() async {
      final now = DateTime.now();
      if (_lastPauseTap != null &&
          now.difference(_lastPauseTap!).inMilliseconds < 500)
        return;
      _lastPauseTap = now;
      if (rec.isRecording) {
        await rec.pause();
        _telemetry.pushSession('pause');
      } else {
        await rec.resume();
        _telemetry.pushSession('resume');
      }
      setState(() {});
    }

    // 暂停态按钮改成琥珀色，与顶部暂停横幅同色，一眼可辨。
    // 记录中仍用主题色，不改变原有主操作视觉。
    ButtonStyle? pauseButtonStyle() => rec.state == RecState.paused
        ? FilledButton.styleFrom(
            backgroundColor: Colors.orange,
            foregroundColor: Colors.black,
          )
        : null;

    // === 幽灵车（多参照源优先，fallback 原 _trackReference） ===
    final activeGhostRef = _effectiveGhostRef();
    final ghostPos =
        (isTrackPage &&
            liveLapTimer != null &&
            activeGhostRef != null &&
            liveLapTimer!.currentLapNumber >= 1 &&
            !liveLapTimer!.inPit &&
            liveLapTimer!.currentLapMs != null)
        ? (_ghostPositionSpatially(activeGhostRef) ??
            ghostPositionAt(activeGhostRef.points, liveLapTimer!.currentLapMs!))
        : null;
    // 已知赛道（中心线至少 2 点）打开地图即显示叠加层并锁在赛道上，
    // 不等第一次过起终点线。没有中心线时仍等 hasCrossedStartLine
    // （第一次过线后为真并保持到本节结束）。与幽灵车门控“有最佳圈”
    // 不是同一个状态：过线后第 1 圈才开始，叠加层已在，幽灵车仍须
    // 等参考圈。街道模式不受门控影响。
    final trackCenterline = isTrackPage
        ? (selectedPackage?.centerline ?? const <GeoPoint>[])
        : const <GeoPoint>[];
    final hasCrossedStartLine = liveLapTimer?.hasCrossedStartLine ?? false;
    final showTrackOverlay = showTrackOverlayFor(
      isTrack: isTrackPage,
      hasCrossedStartLine: hasCrossedStartLine,
      hasKnownCircuit: trackCenterline.length >= 2,
    );
    final isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    final isImmersiveTrackLandscape = isLandscape && isTrackPage;
    final gpsBadge = GpsSourceBadge(
      externalActive: _blediyActive && !_blediyFeed.shouldFallbackToPhoneGps(),
      fallingBack: _blediyActive && _blediyFeed.shouldFallbackToPhoneGps(),
      deviceName: () {
        final n = externalGpsStatus.value.deviceName.trim();
        return n.isEmpty ? null : n;
      }(),
      hz: _blediyFeed.hz,
      phoneHz: LocationRateController.instance.measuredHz,
      satelliteCount: (_blediyActive && !_blediyFeed.shouldFallbackToPhoneGps())
          ? _blediyFeed.satelliteCount
          : (SatelliteService.instance.visibleCount > 0
                ? SatelliteService.instance.visibleCount
                : null),
      accuracyM: rec.curHAcc >= 999 ? null : rec.curHAcc,
    );
    final topWidgets = <Widget>[
      // 街道与竖屏保留原顶栏间距；赛道横屏由系统沉浸和地图浮层承接。
      if (!isImmersiveTrackLandscape)
        SizedBox(
          height: isLandscape
              ? MediaQuery.of(context).padding.top
              : appBarTopInset(context),
        ),
      // 驾驶专注模式入口：记录中一键折叠到速度/里程时间/G 环/大标记键。
      if (!isTrackPage)
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: TextButton.icon(
              onPressed: () => setState(() => _focusMode = true),
              style: TextButton.styleFrom(
                foregroundColor: Colors.white70,
                backgroundColor: Colors.black38,
                visualDensity: VisualDensity.compact,
              ),
              icon: const Icon(Icons.center_focus_strong, size: 16),
              label: Text(
                '专注模式',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
        ),
      // 赛道模式隐藏顶部天气条容器（整块不渲染）；街道模式
      // 保留原样。GpsSourceBadge 在其下原样原位保留。
      if (!isTrackPage)
        RippleTap(
          onTap: _openWeatherPage,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: const Color(0xFF0F172A),
            child: Row(
              children: [
                const Icon(Icons.cloud, size: 16, color: Colors.white),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    weather?.summary ?? '天气',
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  rec.state == RecState.paused ? '已暂停' : '记录中',
                  style: const TextStyle(color: Colors.orange, fontSize: 12),
                ),
                // 常亮状态一眼可辨：开启=常亮中，开关关了=常亮已关闭，
                // 开关开但原生失败=常亮未开启（与实际返回值一致，不假装）。
                const SizedBox(width: 8),
                Icon(
                  _keepScreenOnActual
                      ? Icons.brightness_high
                      : Icons.brightness_low,
                  size: 14,
                  color: _keepScreenOnActual
                      ? Colors.yellowAccent
                      : (_keepScreenOnFailed ? Colors.orange : Colors.white54),
                ),
                Text(
                  _keepScreenOnActual
                      ? '常亮中'
                      : (!appPrefs.keepScreenOn ? '常亮已关闭' : '常亮未开启'),
                  style: TextStyle(
                    color: _keepScreenOnActual
                        ? Colors.yellowAccent
                        : Colors.white54,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      // A 路：GPS 来源徽标（只在记录中显示）。生效态实时判定：
      // _blediyActive 为真且未超时才算外接，回落瞬间即变灰，不在已回落
      // 时仍显示外接。设备名状态里无现成映射，传 null 由徽标省略，不编名。
      // 卫星数：外接态取 GGA 星数，手机态取手机 GNSS 可见星数，无数据为 null。
      if (!isImmersiveTrackLandscape)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          child: gpsBadge,
        ),
      // 手动暂停要有明显标识——整宽琥珀色横幅，任何方向、
      // 任何分页都固定在顶部可见，不再只靠底栏按钮文字变化。
      if (rec.state == RecState.paused)
        Container(
          key: const ValueKey('recording-paused-banner'),
          width: double.infinity,
          color: const Color(0xFFB45309),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.pause_circle_filled,
                color: Colors.white,
                size: 20,
              ),
              const SizedBox(width: 8),
              Text(
                s.t(
                  '已暂停 · 计时已停止，点“恢复”继续记录',
                  'Paused · timer stopped, tap Resume to continue',
                ),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      // OBD + 缺口推算小药丸（照 GPS 药丸模式，别堆）：
      // - OBD 已连接：绿点 + 实时车速，点按进设备中心；
      // - 缺口推算中：琥珀色“正在推算位置”；丢星未推算：橙色“GPS 信号丢失”。
      // 定位正常时两颗都不出现。
      _buildObdAndGapPills(),
      // 记录页不放性能测试小入口，入口只在左拉菜单（红字加粗）。
      // 职业赛道面板顶部小字：只给赛道名、圈数、本节用时，安静待着。
      // Delta 不再放这里：旧的 currentDeltaMs 是“当前圈已用 - 最佳圈
      // 总时长”，开圈不久时恒为很大的负值，会误导；真正的实时 Delta
      // （分段级）放在下方 TrackSessionDisplay 主角区。
      // 计时器未建成时显示“等待定位”，不回落街道面板。
      if (isTrackPage && !isImmersiveTrackLandscape)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          color: const Color(0xFF111111),
          child: Row(
            children: [
              const Icon(Icons.flag, size: 14, color: Colors.redAccent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  // 横屏赛道的圈号 / 本节用时只出现在右侧仪表，顶栏只留赛道名，
                  // 避免和仪表列再写一遍。
                  isLandscape
                      ? '${selectedTrack!.nameCn}'
                            '${liveLapTimer == null ? ' · ${s.t('等待定位', 'Waiting for GPS')}' : ''}'
                            '${pitStopSuffix(inPit: liveLapTimer?.inPit ?? false, pitStopMs: liveLapTimer?.pitStopMs ?? 0)}'
                      : liveLapTimer == null
                      ? '${selectedTrack!.nameCn} · 等待定位，计时即将开始'
                      : '${selectedTrack!.nameCn} · ${liveLapTimer!.currentLapNumber <= 0 ? '发车圈' : '第 ${liveLapTimer!.currentLapNumber} 圈'}'
                            ' · 本节用时 ${fmtDur(rec.elapsedMs)}'
                            '${liveLapTimer!.isPaused ? ' · 已自动暂停' : ''}'
                            '${pitStopSuffix(inPit: liveLapTimer!.inPit, pitStopMs: liveLapTimer!.pitStopMs)}',
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      // Ghost + Delta HUD（赛道模式专属）——每 250ms 由父级 _timer
      // 驱动 setState，实时刷新 ghost 距离 / 速度差 / 当前分段 delta。
      // 点击打开 BottomSheet 切换 ghost 参照源；无 ghost 时整块仍渲染
      // 但占位 "--"，避免顶部栏忽高忽低。
      if (isTrackPage && !isImmersiveTrackLandscape)
        GhostDeltaHUD(
          ref: _effectiveGhostRef(),
          distanceM: _ghostDistanceM(),
          deltaMs: _ghostDeltaMs(),
          currentSectorIndex: liveLapTimer?.currentCompletedSectorsMs.length,
          currentSectorDeltaMs: _currentSectorDeltaVsGhost(),
          onTap: () {
            final refs = _availableGhostRefs();
            final cur = _effectiveGhostRef();
            showGhostToggleSheet(
              context: context,
              available: refs,
              current: cur,
              onSelect: (r) {
                setState(() {
                  _selectedGhostRef = r;
                });
              },
            );
          },
        ),
      // 赛道模式：地图区不再显示地图，只显示方案 A 的
      // TrackSessionDisplay（大数字当前圈 + 分段色块 + 上一圈 /
      // 最佳圈 / 预测圈小字，参照圈默认本节最佳圈）；街道模式仍用
      // Recording3dMap。分段 delta 与预测圈由 LapTimer 新 API
      // （currentSectorDeltasVsBest / predictedLapMsVsBest）算好
      // 传入：已完成分段传带正负号的 delta，未完成分段传 null
      // （显示灰色 '--'，是未完成状态不是缺口）；无参照圈分段
      // 数据时预测圈保持 null（占位），不编数。上一圈 / 最佳圈 /
      // 当前圈 / 暂停态均为 LapTimer 实测值。待核赛道传
      // sectorSourceNote“扇区待核”，估算赛道传“估算分段”。
      // 注意：本处不合成任何扇区点——LapTimer 的 sectorPoints
      // 由 _buildLapTimer 从赛道包取（包起终点与记录首点 < 500m
      // 时采用包 sectorPoints，否则为空；见 _buildLapTimer）；
      // 目录归一化轮廓点不是经纬度，绝不能换算成 GeoPoint 冒充
      // 扇区点。无包分段点的赛道计时器无扇区点，预测圈 / Delta /
      // 最优圈三者均为占位，分段格全为 '--'。
      // 记录页分页（计时页 / 地图页左右滑）：第 0 页为现有
      // 内容原样不动（赛道 SingleChildScrollView、街道 Recording3dMap），
      // 第 1 页为实时地图 RecordingMapPage（只看不操作）。
      // GpsSourceBadge、天气条、赛道旗标头行在 PageView 之外原样原位。
    ];
    // 横屏分栏：下面三段（PageView / 页指示点 / 底部面板）先建成
    // 局部变量，末尾按方向组装——竖屏保持原 Column 结构，横屏
    // 改左右分栏。内容、顺序、回调全不动，只改组装方式。
    final pageViewWidget = PageView(
      controller: _recMapPageController,
      onPageChanged: (i) {
        if (_recMapPageIndex != i) setState(() => _recMapPageIndex = i);
      },
      children: [
        if (isTrackPage)
          _trackLivePage(
            context,
            s,
            ghost: ghostPos,
            showTrackOverlay: showTrackOverlay,
            trackCenterline: trackCenterline,
            // 详情：原大数字面板整体搬进可上滑的详情卡。赛道记录页
            // 改为地图优先（竞品 RaceChrono / Harry's 记录页同样是
            // 地图为主、圈速数字悬浮），数字仍随时可下拉查看。
            detailBuilder: (ctx) => SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: Builder(
                builder: (_) {
                  final timer = liveLapTimer;
                  final sectorData = sectorDataFor(selectedTrack!.id);
                  // 分段标签以计时器实际配置的扇区点为准——
                  // 包分段点是经纬度实点，2 点 = S1/S2/S3、1 点 = S1/S2；
                  // 分数制 sectorData 只作无实点时的回落。勒芒等“包有
                  // 实点、分数数据却为 pending”的赛道，旧写法会把整行
                  // 分段格盖成“扇区待核”，delta 在算但格子不显示。
                  // 无实点时仍按 sectorData 标签 + 来源标注显示 '--'。
                  final hasSectorPoints =
                      timer != null && timer.sectorPoints.isNotEmpty;
                  final labels = hasSectorPoints
                      ? (timer.sectorPoints.length >= 2
                            ? const ['S1', 'S2', 'S3']
                            : const ['S1', 'S2'])
                      : (sectorData?.sectorLabels ?? const []);
                  final completedDeltas =
                      timer?.currentSectorDeltasVs(_trackReference().lap) ??
                      const <int?>[];
                  final count = labels.length > completedDeltas.length
                      ? labels.length
                      : completedDeltas.length;
                  final sectorDeltasMs = List<int?>.generate(
                    count,
                    (i) =>
                        i < completedDeltas.length ? completedDeltas[i] : null,
                  );
                  final laps = timer?.laps ?? const <Lap>[];
                  final bestMs = timer?.bestLap?.durationMs;
                  // F1 式分段刷色数据（见 track_session_display.dart）：
                  // - 紫 = 快于个人最佳分段：历史行程最佳 与 本次会话
                  //   已完成计入圈最佳的较小值（_mergedSectorBests）。
                  //   v1.9.1 修复：原只比历史行程（保存后才刷新），导致
                  //   放慢圈仍被旧历史最佳刷成紫；纳入会话最佳后，慢于
                  //   会话最快圈的分段正确降级为黄 / 绿。
                  // - 绿/黄 = 快于 / 慢于上一计入成绩的圈：出场圈、无效圈
                  //   不参与比较，否则第 2 圈会被慢速出场圈刷成一片绿。
                  final st = selectedTrack;
                  final trackKey = st == null
                      ? ''
                      : (st.id.isNotEmpty ? st.id : 'name:${st.nameCn}');
                  final bestSectorsRaw = trackKey.isEmpty
                      ? const <int>[]
                      : _mergedSectorBests(trackKey);
                  final sectorBestTimesMs = <int?>[
                    for (final v in bestSectorsRaw) v > 0 ? v : null,
                  ];
                  Lap? prevCountedLap;
                  final curLapNumber = timer?.currentLapNumber ?? 0;
                  for (final l in laps) {
                    if (!l.counted || l.number >= curLapNumber) continue;
                    if (prevCountedLap == null ||
                        l.number > prevCountedLap.number) {
                      prevCountedLap = l;
                    }
                  }
                  final sectorPrevTimesMs = <int?>[
                    for (final v in prevCountedLap?.sectorsMs ?? const <int>[])
                      v,
                  ];
                  // 职业面板接线（诚实口径，见 track_session_display.dart）：
                  // - 预测圈：LapTimer.predictedLapMsVsBest（已完成分段实测 +
                  //   参照圈剩余分段，参照圈 = 本节最佳圈）；无分段点 / 无
                  //   参照圈时 getter 本身返回 null，显示占位，不编数。
                  // - 实时 Delta 只认真实扇区点：liveDeltaMsFor 内部按
                  //   hasSectorPoints 门控，Delta = 预测圈 - 最佳圈（分段级）。
                  // - 最优圈：有真实扇区点时才传 sessionOptimalLapMs（内部
                  //   先按最佳圈段数过滤，避免退化半圈与真实分段混算）；
                  //   无扇区点时传 null，不拿前后半圈拼假最优圈。
                  final completedTimes =
                      timer?.currentCompletedSectorsMs ?? const <int>[];
                  final predictedMs = timer?.predictedLapMsVs(
                    _trackReference().lap,
                  );
                  // v1.9.1：优先按赛道位置逐点算实时 Delta（此刻快慢），
                  // 有中心线且进度可算时用它；否则回退分段级 Delta。
                  final liveDelta = _livePositionDeltaMs() ??
                      liveDeltaMsFor(
                        predictedLapMs: predictedMs,
                        bestLapMs: _trackReference().lap?.durationMs,
                        hasSectorPoints: hasSectorPoints,
                      );
                  final currentSectorIndex =
                      hasSectorPoints && completedTimes.length < labels.length
                      ? completedTimes.length
                      : null;
                  final optimalLapMs = hasSectorPoints
                      ? sessionOptimalLapMs(laps)
                      : null;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TrackSessionDisplay(
                        currentLapNumber: timer?.currentLapNumber ?? 0,
                        currentLapMs: timer?.currentLapMs,
                        // 大计时直播刷新：独立 ticker 插值，只重建大数字；
                        // 暂停须合并 LapTimer 自动暂停与记录手动暂停，
                        // 否则手动暂停期间显示仍会插值往前跑。
                        timerLive: true,
                        timerPaused:
                            (timer?.isPaused ?? false) ||
                            rec.state == RecState.paused,
                        sectorDeltasMs: sectorDeltasMs,
                        showDelta: _showTrackDelta,
                        deltaSensitivity: _trackSettings.deltaSensitivity,
                        // 卡丁车用精简档（大数字 + Delta 边缘条）。
                        compact: rec.mode == TripMode.kart,
                        sectorTimesMs: completedTimes,
                        sectorBestTimesMs: sectorBestTimesMs,
                        sectorPrevTimesMs: sectorPrevTimesMs,
                        currentSectorIndex: currentSectorIndex,
                        liveDeltaMs: liveDelta,
                        sectorLabels: labels,
                        bestLapMs: bestMs,
                        predictedLapMs: predictedMs,
                        optimalLapMs: optimalLapMs,
                        referenceNote: _trackReferenceLabel(s),
                        // 有真实扇区点时不标“扇区待核”：分段点来自赛道包
                        // 经纬度实点（模拟器推导的待核状态见包 sectorNote
                        // 与赛道 ⓘ 页，本行只标分段点是否真实存在）。
                        sectorSourceNote: hasSectorPoints
                            ? '真实分段点'
                            : (sectorData?.sourceLabel ?? '扇区待核'),
                        isPaused: timer?.isPaused ?? false,
                        liveGSource: LiveGSource(
                          listenable: rec,
                          longG: () => rec.smoothLong,
                          latG: () => rec.smoothLat,
                          calibrated: () => rec.calibrated,
                          peakLong: () => rec.tripPeakLong,
                          peakLat: () => rec.tripPeakLat,
                          trail: () {
                            final nowMs = DateTime.now().millisecondsSinceEpoch;
                            return [
                              for (final g in rec.gHistory)
                                if (nowMs - g.timeMs <= 5000)
                                  (longG: g.longG, latG: g.latG),
                            ];
                          },
                        ),
                      ),
                      // 摩托：实时倾角后视图（垂直 = 直立，左右倾显示角度）。
                      // 走 rec.leanDeg / leanQuality，未标定不编数字。
                      if (rec.mode == TripMode.moto) ...[
                        const SizedBox(height: 12),
                        _trackLiveLeanCard(),
                      ],
                      _trackLiveInfoCard(s, includeReference: false),
                      const SizedBox(height: 12),
                      // 段速 + 到下一计时线距离行（赛道页内，
                      // TrackSessionDisplay 下方）。段速取计时器
                      // sectorSpeeds（与分段标签等长，未开始的段为 null，
                      // 只取 GPS 实测点）；无真实分段点时显示占位
                      // “段速 --”，不编数。下一计时线距离取计时器
                      // nextLineDistanceM，为 null 时该段不显示。
                      // 卡丁精简档不显示分段段速，减少干扰。
                      if (rec.mode != TripMode.kart)
                        TrackSectorSpeedRow(
                          sectorSpeeds:
                              timer?.sectorSpeeds ?? const <SectorSpeed?>[],
                          sectorLabels: labels,
                          hasSectorPoints: hasSectorPoints,
                          nextLineDistanceM: timer?.nextLineDistanceM,
                        ),
                      const SizedBox(height: 12),
                      _trackLapListCard(
                        laps,
                        bestMs,
                        hasSectorPoints: hasSectorPoints,
                      ),
                      const SizedBox(height: 12),
                      _trackSpeedCard(),
                    ],
                  );
                },
              ),
            ),
          )
        else
          // 计时页固定使用 OSM 自绘地图；高德 3D 只放在横划「地图」页。
          _buildStreetMap(cLat, cLon, rec.curHeading),
        // 第 1 页：实时地图（只看不操作）。状态行：街道模式为用时 + 里程。
        // 赛道模式按竞品做法去掉普通地图页（赛道记录只保留
        // 计时 HUD + 可选 3D 跟随），因此仅街道模式挂载本页。
        if (!isTrackPage)
          if (nearbyMapAvailable && !_nearbyMapFailed)
            // 地图页四角圆弧：底图作为一张卡片落在页面里，四周留白，
            // 圆角由 ClipRRect 裁切（WebView / 自绘层都吃这一层裁切）。
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                // TEST81：街道地图只读，倾角已改到底部长条；Stack 保留
                // 只为后续叠加层留位，IgnorePointer 不吞横划手势。
                child: Stack(
                  children: [
                    // WebView 不接收触摸，避免吞掉计时 / 地图页的横划手势。
                    IgnorePointer(
                      child: NearbyDarkMap(
                    centerLat: cLat,
                    centerLon: cLon,
                    zoom: mapZoom,
                    follow: true,
                    headingUp: mapHeadingUp,
                    vehicleLat: rec.curLat,
                    vehicleLon: rec.curLon,
                    vehicleHeadingDeg: rec.curHeading,
                    recordingTrail: rec.points,
                    is3d: true,
                    pitchDeg: 50,
                    showBuildings: true,
                        // 打开路名 / 地名 / 湖泊水域等注记（深色底图上显示）。
                        showLabels: true,
                        onFailed: () {
                          if (mounted) setState(() => _nearbyMapFailed = true);
                        },
                      ),
                    ),
                    // TEST82：地图页叠加行车数据 HUD（车速/里程/用时/精度/限速）。
                    // IgnorePointer 不吞计时 / 地图页的横划手势。
                    Positioned(
                      top: 8,
                      left: 8,
                      child: IgnorePointer(
                        child: StreetDriveHud(
                          speedKmh: rec.curSpeed * 3.6,
                          speedColor: _speedColor(rec.curSpeed * 3.6),
                          distanceKm: rec.distanceM / 1000,
                          elapsedLabel: fmtDur(rec.elapsedMs),
                          accuracyLabel:
                              '${s.t('定位精度', 'Accuracy')} ${formatAccuracyM(rec.curHAcc)}',
                          limitLabel:
                              '${s.t('限速', 'Limit')} ${VoiceService.instance.effectiveSpeedLimitKmh.round()}',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                // TEST81：fallback 街道地图同样不再叠加倾角角标。
                child: Stack(
                  children: [
                    IgnorePointer(
                      child: RecordingMapPage(
              isTrack: isTrackPage,
              centerline: trackCenterline,
              start: isTrackPage ? selectedPackage?.start : null,
              finish: isTrackPage ? selectedPackage?.finish : null,
              sectorPoints: liveLapTimer?.sectorPoints ?? const <GeoPoint>[],
              trail: _buildTrailGeo(),
              trailSectorIndexes:
                  liveLapTimer?.pointSectorIndexes ?? const <int?>[],
              curLat: rec.curLat,
              curLon: rec.curLon,
              curHeading: rec.curHeading,
              ghostLat: ghostPos?.lat,
              ghostLon: ghostPos?.lon,
              ghostHeading: ghostPos?.headingDeg,
              showTrackOverlay: showTrackOverlay,
              statusLine: isTrackPage
                  ? trackMapStatusLine(
                      hasTimer: liveLapTimer != null,
                      hasCrossedStartLine: hasCrossedStartLine,
                      lapLabel: (liveLapTimer?.currentLapNumber ?? 0) <= 0
                          ? '发车圈'
                          : '第 ${liveLapTimer!.currentLapNumber} 圈',
                      currentLapDuration: fmtDur(
                        liveLapTimer?.currentLapMs ?? rec.elapsedMs,
                      ),
                    )
                  : '用时 ${fmtDur(rec.elapsedMs)} · 里程 ${(rec.distanceM / 1000).toStringAsFixed(2)} km',
                      ),
                    ),
                    // TEST81：街道摩托倾角改底部长条，地图不再叠加圆形角标。
                    // TEST82：fallback 地图页同样叠加行车数据 HUD。
                    Positioned(
                      top: 8,
                      left: 8,
                      child: IgnorePointer(
                        child: StreetDriveHud(
                          speedKmh: rec.curSpeed * 3.6,
                          speedColor: _speedColor(rec.curSpeed * 3.6),
                          distanceKm: rec.distanceM / 1000,
                          elapsedLabel: fmtDur(rec.elapsedMs),
                          accuracyLabel:
                              '${s.t('定位精度', 'Accuracy')} ${formatAccuracyM(rec.curHAcc)}',
                          limitLabel:
                              '${s.t('限速', 'Limit')} ${VoiceService.instance.effectiveSpeedLimitKmh.round()}',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
    // 页指示点（计时 / 地图），可点切换。
    // 赛道模式只有一个计时页，不再显示分页点。
    final pageTabs = isTrackPage
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _recMapPageTab(0, s.t('计时', 'Timing')),
                const SizedBox(width: 16),
                _recMapPageTab(1, s.t('地图', 'Map')),
              ],
            ),
          );
    // 记录页底部面板底色统一为卡片色 #1E1E1E（仅改色，不改结构/逻辑）。
    // 底部按钮只在计时页（第 0 页）显示，地图页不显示操作区。
    // 本面板只用于竖屏（横屏用 landscapeControls）；竖屏
    // 组装时直接作 Column 子级、不包 Flexible（见末尾注释）。
    final bottomPanelWidget = Container(
      color: CardStyle.cardColor,
      child: SingleChildScrollView(
        // 显式零 padding——不吃主框架 extendBodyBehindAppBar
        // 带来的 MediaQuery 顶垫，否则底部面板顶部会多出一段空隙。
        padding: EdgeInsets.zero,
        child: Container(
          padding: const EdgeInsets.all(12),
          color: CardStyle.cardColor,
          child: Column(
            children: [
              // 赛道面板不用街道的速度/G 值区，只留标记/暂停/结束。
              if (!isTrackPage) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${(rec.curSpeed * 3.6).toStringAsFixed(0)}',
                            style: TextStyle(
                              fontSize: 44,
                              fontWeight: FontWeight.bold,
                              color: _speedColor(rec.curSpeed * 3.6),
                            ),
                          ),
                          const Text(
                            'km/h',
                            style: TextStyle(color: Colors.white60),
                          ),
                          Text(
                            s.t(
                              '时速区间：<60 白 · 60–100 黄 · >100 红',
                              '<60 white · 60–100 yellow · >100 red',
                            ),
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 11,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '${s.t('里程', 'Distance')} ${(rec.distanceM / 1000).toStringAsFixed(2)} km · ${fmtDur(rec.elapsedMs)}',
                            style: const TextStyle(color: Colors.white70),
                          ),
                          Text(
                            '${s.t('定位精度', 'Accuracy')} ${formatAccuracyM(rec.curHAcc)}',
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                          Text(
                            '${s.t('限速', 'Limit')} ${VoiceService.instance.effectiveSpeedLimitKmh.round()}'
                            '${VoiceService.instance.effectiveSpeedLimitKmh != VoiceService.instance.settings.speedLimitKmh ? s.t('（路段）', ' (road)') : ''}'
                            ' · ${estimateRecordingPower(hz: LocationRateController.instance.effectiveHz, screenOn: true, externalGps: _blediyActive, batteryPercent: _batteryPercent).label}',
                            style: const TextStyle(
                              color: Colors.white38,
                              fontSize: 11,
                            ),
                          ),
                          // TEST81：摩托倾角放在本面板下方的独立长条
                          // （LeanStreetBar，替换原标记按钮），数据栏这里
                          // 不再重复显示，避免占用速度 / G 环版面。
                          if (rec.mode == TripMode.bike)
                            Text('功率 ${rec.powerW == null ? '—' : '${rec.powerW!.toStringAsFixed(0)}W${rec.powerEstimated ? '（估算）' : ''}'} · 踏频 ${rec.cadenceRpm == null ? '未接入' : '${rec.cadenceRpm!.toStringAsFixed(0)} rpm'} · 心率 ${rec.heartRate ?? '—'}',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    RippleTap(
                      circular: true,
                      onTap: () => Navigator.push(
                        context,
                        DtPageRoute(builder: (_) => GPage(rec: rec)),
                      ),
                      child: GCirlce(
                        longG: rec.smoothLong,
                        latG: rec.smoothLat,
                        trail: trail,
                        threshold: ModeThresholds.of(rec.mode).harshCorner,
                        calibrated: rec.calibrated,
                        peakLong: rec.tripPeakLong,
                        peakLat: rec.tripPeakLat,
                        maxAccelG: rec.tripMaxAccelG,
                        maxBrakeG: rec.tripMaxBrakeG,
                        maxRightG: rec.tripMaxRightG,
                        maxLeftG: rec.tripMaxLeftG,
                        size: 110,
                      ),
                    ),
                  ],
                ),
                // TEST79：摩托倾角已移到地图页角标（小半圆仪表），
                // 下方数据栏不再放倾角卡，把版面留给 G 圆与遥测数据。
                const SizedBox(height: 10),
              ],
              // TEST81：摩托街道模式把「标记事件」按钮换成实时倾角长条；
              // 其他车型保留标记入口不变（仅限摩托做这个替换）。
              // 赛道模式依旧不显示标记按钮（赛道页不做标记）。
              if (!isTrackPage) ...[
                if (rec.mode == TripMode.moto)
                  LeanStreetBar(
                    leanDeg: rec.leanDeg,
                    available: rec.leanAvailable,
                    quality: rec.leanQuality,
                  )
                else ...[
                  _markEventButton(s),
                  const SizedBox(height: 4),
                  Text(
                    s.t(
                      '单击快速标记（语音确认）· 长按补标题/照片/备注',
                      'Tap to mark · long-press for title/photo/note',
                    ),
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
              ],
              const SizedBox(height: 10),
              // 赛道模式底部按钮改为紧凑暂停按钮（96×48）+
              // Expanded 长按结束（红色、48 高，仍只响应 onLongPress
              // 防误触）；结束计时保持手动，不加任何自动结束或自动
              // 结束弹窗。街道模式保持现有两个半宽按钮不动。
              Row(
                children: [
                  if (isTrackPage)
                    SizedBox(
                      width: 96,
                      height: 48,
                      child: FilledButton(
                        style: pauseButtonStyle(),
                        onPressed: togglePause,
                        child: Text(
                          rec.isRecording
                              ? s.t('暂停', 'Pause')
                              : s.t('恢复', 'Resume'),
                        ),
                      ),
                    )
                  else
                    Expanded(
                      child: FilledButton(
                        style: pauseButtonStyle(),
                        onPressed: togglePause,
                        child: Text(
                          rec.isRecording
                              ? s.t('暂停', 'Pause')
                              : s.t('恢复', 'Resume'),
                        ),
                      ),
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: HoldToEndButton(
                      label: s.t('长按结束', 'Hold to end'),
                      onComplete: _endTrip,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                rec.calibrationNote,
                style: const TextStyle(color: Colors.white54, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
    // 街道横屏控制列：大速度 + 暂停 / 长按结束。赛道横屏不走这里，
    // 见下方 TrackLandscapeSplit。只在计时页（第 0 页）显示。
    final landscapeControls = Container(
      color: CardStyle.cardColor,
      padding: const EdgeInsets.all(16),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${(rec.curSpeed * 3.6).toStringAsFixed(0)}',
              style: TextStyle(
                fontSize: 56,
                fontWeight: FontWeight.bold,
                color: _speedColor(rec.curSpeed * 3.6),
              ),
            ),
            const Text('km/h', style: TextStyle(color: Colors.white60)),
            const SizedBox(height: 4),
            Text('里程 ${(rec.distanceM / 1000).toStringAsFixed(2)} km · ${fmtDur(rec.elapsedMs)}',
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 24),
            SizedBox(
              height: 64,
              child: FilledButton(
                style: pauseButtonStyle(),
                onPressed: togglePause,
                child: Text(
                  rec.isRecording ? s.t('暂停', 'Pause') : s.t('恢复', 'Resume'),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            HoldToEndButton(
              label: s.t('长按结束', 'Hold to end'),
              height: 64,
              fontSize: 18,
              borderRadius: BorderRadius.circular(16),
              onComplete: _endTrip,
            ),
            const SizedBox(height: 12),
            Text(
              rec.calibrationNote,
              style: const TextStyle(color: Colors.white54, fontSize: 11),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
    // ---- 按方向组装（竖屏原样 / 横屏左右分栏）----
    // 驾驶专注模式：街道记录中只留速度、里程时间、G 环与底部操作键
    // （摩托为倾角长条，其他车型为标记键），其余全部折叠；停车/结束恢复。
    if (_focusMode && !isTrackPage) {
      return _buildFocusRecording(s, togglePause);
    }
    // 赛道横屏：左 58% 只放赛道地图，右 42% 只放一列仪表。
    // 不再把第 0 页的 TrackSessionDisplay / 段速 / 圈速列表 / 速度卡
    // 铺在左边（那些和右栏重复）。圈速明细进底部表；全图只留角标。
    // 街道横屏保持原来的 PageView + 控制列。竖屏保持原 Column。
    if (isLandscape && isTrackPage) {
      final timer = liveLapTimer;
      final hasSectorPoints = timer != null && timer.sectorPoints.isNotEmpty;
      final labels = !hasSectorPoints
          ? const <String>[]
          : (timer.sectorPoints.length >= 2
                ? const ['S1', 'S2', 'S3']
                : const ['S1', 'S2']);
      final liveDelta = _livePositionDeltaMs() ??
          liveDeltaMsFor(
            predictedLapMs: timer?.predictedLapMsVs(_trackReference().lap),
            bestLapMs: _trackReference().lap?.durationMs,
            hasSectorPoints: hasSectorPoints,
          );
      final timerPaused =
          (timer?.isPaused ?? false) || rec.state == RecState.paused;
      final map = RecordingMapPage(
        isTrack: true,
        // 赛道横屏同样只画矢量赛道图，避免卫星瓦片失败时整屏发黑。
        useTiles: false,
        centerline: trackCenterline,
        start: selectedPackage?.start,
        finish: selectedPackage?.finish,
        sectorPoints: timer?.sectorPoints ?? const <GeoPoint>[],
        trail: _buildTrailGeo(),
        trailSectorIndexes: liveLapTimer?.pointSectorIndexes ?? const <int?>[],
        curLat: rec.curLat,
        curLon: rec.curLon,
        curHeading: rec.curHeading,
        ghostLat: ghostPos?.lat,
        ghostLon: ghostPos?.lon,
        ghostHeading: ghostPos?.headingDeg,
        showTrackOverlay: showTrackOverlay,
        statusLine: '',
      );
      return Column(
        children: [
          ...topWidgets,
          Expanded(
            child: TrackLandscapeSplit(
              fullMap: _trackLandscapeFullMap,
              mapFlex: _trackSettings.liveLayout == TrackLiveLayout.mapFirst
                  ? 58
                  : 42,
              instrumentsFlex:
                  _trackSettings.liveLayout == TrackLiveLayout.mapFirst
                  ? 42
                  : 58,
              map: map,
              mapOverlay: TrackLandscapeStatusOverlay(
                trackName: selectedTrack!.nameCn,
                gpsBadge: gpsBadge,
              ),
              instruments: TrackLandscapeInstruments(
                currentLapNumber: timer?.currentLapNumber ?? 0,
                currentLapMs: timer?.currentLapMs,
                timerPaused: timerPaused,
                timerLive: true,
                liveDeltaMs: liveDelta,
                showDelta: _showTrackDelta,
                sectorLabels: labels,
                sectorTimesMs:
                    timer?.currentCompletedSectorsMs ?? const <int>[],
                sectorDeltasMs:
                    timer?.currentSectorDeltasVs(_trackReference().lap) ??
                    const <int?>[],
                liveInfo: _trackLiveInfoText(s),
                speedKmh: rec.curSpeed * 3.6,
                speedColor: _speedColor(rec.curSpeed * 3.6),
                latG: rec.smoothLat,
                longG: rec.smoothLong,
                peakLat: rec.tripPeakLat,
                peakLong: rec.tripPeakLong,
                gCalibrated: rec.calibrated,
                leanDeg: rec.leanDeg,
                pitchDeg: rec.pitchDeg,
                leanQuality: rec.leanQuality,
                leanCalibrated: rec.calibrated,
                // 倾角只给摩托；汽车/卡丁车赛道横屏不显示倾角。
                showLean: rec.mode == TripMode.moto,
                autoPaused: rec.isAutoPaused || (timer?.isPaused ?? false),
                distanceKm: rec.distanceM / 1000,
                elapsedLabel: fmtDur(rec.elapsedMs),
                onOpenDetails: _openTrackLandscapeDetails,
                onToggleFullMap: () =>
                    setState(() => _trackLandscapeFullMap = true),
              ),
              fullMapOverlay: TrackLandscapeMapCapsules(
                currentLapNumber: timer?.currentLapNumber ?? 0,
                currentLapMs: timer?.currentLapMs,
                timerPaused: timerPaused,
                timerLive: true,
                liveDeltaMs: liveDelta,
                showDelta: _showTrackDelta,
                topPadding: 60,
                onExitFullMap: () =>
                    setState(() => _trackLandscapeFullMap = false),
              ),
            ),
          ),
        ],
      );
    }
    if (isLandscape) {
      // 街道横屏：右栏宽取屏宽 42%，夹在 300~380。
      final panelW = (MediaQuery.of(context).size.width * 0.42).clamp(
        300.0,
        380.0,
      );
      return Column(
        children: [
          ...topWidgets,
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      Expanded(child: pageViewWidget),
                      pageTabs,
                    ],
                  ),
                ),
                if (_recMapPageIndex == 0)
                  SizedBox(width: panelW, child: landscapeControls),
              ],
            ),
          ),
        ],
      );
    }
    return Column(
      children: [
        ...topWidgets,
        Expanded(child: pageViewWidget),
        pageTabs,
        // 竖屏回归：底部面板不包 Flexible。横屏分栏时
        // 误把底部面板包进 Flexible（默认 flex 1），它与 Expanded
        // 的 PageView 平分剩余空间：PageView 只拿到一半高度、赛道
        // 面板从分段格处被拦腰截断，剩下一半空间在屏底空着——这就是
        // 用户截图里竖屏赛道计时页的问题根因。底部面板按内容高度
        // 自然排列，Expanded 的 PageView 拿走全部剩余高度。
        if (_recMapPageIndex == 0) bottomPanelWidget,
      ],
    );
  }

  /// 赛道记录第 0 页（竖屏）：全屏 3D 地图 + 悬浮计时条 + 速度/G 窄条。
  ///
  /// [detail] 是原大数字面板（当前圈 / 分段 / 圈列表 / 速度卡），
  /// 点右下角「详情」从底部弹出；地图不再被面板挤到只剩一小块。
  Widget _trackLivePage(
    BuildContext context,
    S s, {
    required List<GeoPoint> trackCenterline,
    required ({double lat, double lon, double headingDeg})? ghost,
    required bool showTrackOverlay,
    required WidgetBuilder detailBuilder,
  }) {
    final timer = liveLapTimer;
    final bestMs = timer?.bestLap?.durationMs;
    final reference = _trackReference().lap;
    final hasSectorPoints = timer != null && timer.sectorPoints.isNotEmpty;
    final liveDelta = _livePositionDeltaMs() ??
        liveDeltaMsFor(
          predictedLapMs: timer?.predictedLapMsVs(reference),
          bestLapMs: reference?.durationMs,
          hasSectorPoints: hasSectorPoints,
        );
    final combinedG = math.sqrt(
      rec.smoothLong * rec.smoothLong + rec.smoothLat * rec.smoothLat,
    );
    final lapNo = timer?.currentLapNumber ?? 0;
    final lapMs = timer?.currentLapMs ?? rec.elapsedMs;
    // 第 1 项：赛道记录页改画真实赛道轮廓 + 车辆实时轨迹。
    // 只用包的经纬度中心线与 GPS 实测点，不加载在线瓦片：无网 / 瓦片
    // 失败时也总能看见完整赛道与自己的行进路线，不会整屏发黑。
    final map = RecordingMapPage(
      isTrack: true,
      useTiles: false,
      centerline: trackCenterline,
      start: selectedPackage?.start,
      finish: selectedPackage?.finish,
      sectorPoints: timer?.sectorPoints ?? const <GeoPoint>[],
      trail: _buildTrailGeo(),
      trailSectorIndexes: timer?.pointSectorIndexes ?? const <int?>[],
      curLat: rec.curLat,
      curLon: rec.curLon,
      curHeading: rec.curHeading,
      ghostLat: ghost?.lat,
      ghostLon: ghost?.lon,
      ghostHeading: ghost?.headingDeg,
      showTrackOverlay: showTrackOverlay,
      statusLine: '',
    );
    if (_trackSettings.liveLayout == TrackLiveLayout.dataFirst) {
      // 数据优先仍保留一条赛道图：地图在上、数据在下，
      // 不再因为选“数据优先”就完全看不到赛道和行进路线。
      return Column(
        children: [
          SizedBox(height: 200, child: map),
          // 数据优先布局直接把详情嵌在页内：页面本身随 rec 通知重建，
          // builder 每次都读最新 LapTimer，不会停在旧圈。
          Expanded(child: detailBuilder(context)),
        ],
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        map,
        // 顶部悬浮计时条：当前圈 / 最佳圈 / Delta，半透明不挡地图。
        Positioned(
          top: 10,
          left: 10,
          right: 10,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white12),
            ),
            child: Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      timer == null
                          ? s.t('等待定位', 'Waiting for GPS')
                          : lapNo <= 0
                          ? s.t('发车圈', 'Out lap')
                          : s.t('第 $lapNo 圈', 'Lap $lapNo'),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                      ),
                    ),
                    Text(
                      LapTimer.formatLapTime(lapMs),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 26,
                        fontWeight: FontWeight.bold,
                        fontFeatures: [ui.FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${s.t('最佳', 'Best')} ${LapTimer.formatLapTime(bestMs)}',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                      ),
                    ),
                    Text(
                      liveDelta == null
                          ? 'Δ --'
                          : 'Δ ${liveDelta > 0 ? '+' : '-'}'
                                '${(liveDelta.abs() / 1000).toStringAsFixed(2)}',
                      style: TextStyle(
                        color: liveDelta == null
                            ? Colors.white38
                            : (liveDelta <= 0
                                  ? const Color(0xFF22C55E)
                                  : const Color(0xFFF87171)),
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        Positioned(top: 96, left: 10, right: 10, child: _trackLiveInfoCard(s)),
        // 底部窄条：速度 / 合成 G + 详情入口。
        Positioned(
          left: 10,
          right: 10,
          bottom: 10,
          child: Row(
            children: [
              _liveChip(
                icon: Icons.speed,
                value: (rec.curSpeed * 3.6).toStringAsFixed(0),
                unit: 'km/h',
              ),
              const SizedBox(width: 8),
              _liveChip(
                icon: Icons.bolt,
                value: combinedG.toStringAsFixed(2),
                unit: 'G',
              ),
              const Spacer(),
              FilledButton.tonalIcon(
                onPressed: () => _openTrackLiveDetail(detailBuilder),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.black.withValues(alpha: 0.6),
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.keyboard_arrow_up, size: 18),
                label: Text(s.t('详情', 'Details')),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _trackLiveInfoCard(S s, {bool includeReference = true}) {
    final text = _trackLiveInfoText(s, includeReference: includeReference);
    if (text.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 11,
          height: 1.35,
        ),
      ),
    );
  }

  Widget _liveChip({
    required IconData icon,
    required String value,
    required String unit,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Icon(icon, size: 14, color: Colors.white54),
          const SizedBox(width: 6),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.bold,
              fontFeatures: [ui.FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 3),
          Text(
            unit,
            style: const TextStyle(color: Colors.white54, fontSize: 10),
          ),
        ],
      ),
    );
  }

  /// 赛道记录页「详情」：原大数字面板从底部弹出，地图保持全屏。
  ///
  /// 关键：底部弹层不在记录页的 rebuild 树里，若只传一个当时构建好的
  /// Widget，面板会永远停在弹出那一刻的圈号与数据（用户实测：已经跑
  /// 到第 3 圈，详情里仍只有第 1 圈，当前圈时间还在旧值上累加）。
  /// 这里传 Builder，并用 _LiveDetailPoller 定时重建，圈列表、当前圈号、
  /// 当前圈时间与分段 delta 都从最新的 LapTimer 读取。
  void _openTrackLiveDetail(WidgetBuilder detailBuilder) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0B0E13),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.88,
        child: SafeArea(child: _LiveDetailPoller(builder: detailBuilder)),
      ),
    );
  }

  /// 实时倾角卡（仅摩托）：TEST81 改为带俯仰的飞机姿态地平仪。
  /// 天地随车身 roll 反向旋转、随 pitch 上下平移：出弯翘头 / 重刹翘尾
  /// 一眼可见；峰值仍取本趟 roll 绝对值最大值，作为文字保留。
  /// 倾角是车身 roll（IMU），不冒充车手挂出身体的视觉倾角。
  Widget _trackLiveLeanCard() {
    // 本次峰值取已记录轨迹点里绝对值最大的 roll（带符号），不是编造值。
    double peak = 0;
    for (final p in rec.points) {
      if (p.roll.abs() > peak.abs()) peak = p.roll;
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.two_wheeler, size: 16, color: Colors.white54),
              const SizedBox(width: 6),
              Text('实时倾角',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              Text(
                rec.leanAvailable ? 'IMU 融合' : '未标定',
                style: const TextStyle(color: Colors.white38, fontSize: 10),
              ),
            ],
          ),
          const SizedBox(height: 2),
          LeanAttitudeGauge(
            leanDeg: rec.leanDeg,
            pitchDeg: rec.pitchDeg,
            available: rec.leanAvailable,
            quality: rec.leanQuality,
            size: 176,
          ),
          const SizedBox(height: 4),
          Text(
            peak == 0
                ? '本次峰值 —'
                : '本次峰值 ${peak >= 0 ? '+' : ''}${peak.toStringAsFixed(0)}°',
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
        ],
      ),
    );
  }

  /// 赛道横屏「圈速明细」：圈列表、段速、预测 / 最佳 / 理论最优。
  ///
  /// 说明：弹层内容由 [_LiveDetailPoller] 定时重建，见上方详情弹层。
  /// 默认不占左右栏，只从仪表列的文字按钮打开。
  void _openTrackLandscapeDetails() {
    final track = selectedTrack;
    if (track == null) return;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF121212),
      isScrollControlled: true,
      builder: (ctx) {
        // 与竖屏详情同一问题：弹层不随记录页刷新。这里每 250ms 从最新
        // 的 LapTimer 重建，跑着看也不会停在开弹层时的圈号上。
        return SafeArea(
          child: _LiveDetailPoller(
            builder: (ctx) {
              final s = S.of(ctx);
              final timer = liveLapTimer;
              final sectorData = sectorDataFor(track.id);
              final hasSectorPoints =
                  timer != null && timer.sectorPoints.isNotEmpty;
              final labels = hasSectorPoints
                  ? (timer.sectorPoints.length >= 2
                        ? const ['S1', 'S2', 'S3']
                        : const ['S1', 'S2'])
                  : (sectorData?.sectorLabels ?? const <String>[]);
              final laps = timer?.laps ?? const <Lap>[];
              final bestMs = timer?.bestLap?.durationMs;
              final optimal = hasSectorPoints
                  ? sessionOptimalLapMs(laps)
                  : null;
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  Text(
                    s.t('圈速明细', 'Lap detail'),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${s.t('预测圈', 'Predicted')} ${LapTimer.formatLapTime(timer?.predictedLapMsVs(_trackReference().lap))}',
                  ),
                  Text(
                    '${s.t('最佳圈', 'Best')} ${LapTimer.formatLapTime(bestMs)}',
                  ),
                  Text(
                    '${s.t('理论最优', 'Optimal')} ${LapTimer.formatLapTime(optimal)}',
                  ),
                  const SizedBox(height: 12),
                  TrackSectorSpeedRow(
                    sectorSpeeds: timer?.sectorSpeeds ?? const <SectorSpeed?>[],
                    sectorLabels: labels,
                    hasSectorPoints: hasSectorPoints,
                    nextLineDistanceM: timer?.nextLineDistanceM,
                  ),
                  const SizedBox(height: 12),
                  _trackLapListCard(
                    laps,
                    bestMs,
                    hasSectorPoints: hasSectorPoints,
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  /// 赛道面板：圈速列表卡（最新圈在上；最快圈红字标“最快”；
  /// 停留不计圈的圈标“不计圈”，不参与最快圈比较）。
  /// 每圈在总时间下方展开 S1/S2/S3 用时（取 Lap.sectorsMs；
  /// 只有计时器有真实分段点时才展开，无分段点只显示总时间，不把
  /// 退化两段当前真实分段）；圈标记新增 Lap.kind：inLap“进站圈”、
  /// outLap“出站圈”，与“不计圈”“最快”并存；“发车圈”仍由旗标
  /// 头行 currentLapNumber<=0 显示，不动。
  Widget _trackLapListCard(
    List<Lap> laps,
    int? bestMs, {
    required bool hasSectorPoints,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF141414),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF2A2A2A)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('圈速列表',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          if (laps.isEmpty)
            Text('暂无完成圈',
              style: TextStyle(color: Colors.white54, fontSize: 13),
            )
          else
            for (final lap in laps.reversed)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text('第 ${lap.number} 圈',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                          ),
                        ),
                        const Spacer(),
                        if (lapKindTag(lap.kind).isNotEmpty)
                          Text(
                            '${lapKindTag(lap.kind)} ',
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                        if (!lap.counted)
                          Text('不计圈 ',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          )
                        else if (bestMs != null && lap.durationMs == bestMs)
                          Text('最快 ',
                            style: TextStyle(
                              color: Color(0xFFE10600),
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        Text(
                          LapTimer.formatLapTime(lap.durationMs),
                          style: TextStyle(
                            color:
                                (lap.counted &&
                                    bestMs != null &&
                                    lap.durationMs == bestMs)
                                ? const Color(0xFFE10600)
                                : Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                    if (hasSectorPoints && lap.sectorsMs.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          formatLapSectorTimes(lap),
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 12,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  /// 赛道面板：速度卡。不用街道面板的 G 值圆与速度区间图例。
  /// 不显示“里程”和“用时”两行，只留速度与定位精度。
  /// 职业面板里它降级放在圈速列表下面：内边距与字号都缩小，
  /// 不抢计时区风头。
  Widget _trackSpeedCard() {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF141414),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF2A2A2A)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${(rec.curSpeed * 3.6).toStringAsFixed(0)}',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.bold,
                    color: _speedColor(rec.curSpeed * 3.6),
                  ),
                ),
                const Text('km/h', style: TextStyle(color: Colors.white60)),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('定位精度 ${formatAccuracyM(rec.curHAcc)}',
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 单条删除确认（长按卡片触发）与批量删除确认共用
  /// 文案：删除行程文件 + 索引 + 收藏孤儿 id，视频文件保留。
  Future<void> _confirmDeleteTrips(List<String> ids) async {
    if (ids.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ids.length == 1 ? '删除这趟行程？' : '删除所选 ${ids.length} 趟行程？'),
        content: Text(S.current.t('删除后行程文件、索引与收藏记录一并删除，视频文件保留。', 'Deletes trip files, index and favorites; videos kept.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(S.current.t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(S.current.t('删除', 'Delete')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await store.deleteTrips(ids);
    trips = await store.loadIndex();
    favorites = await store.loadFavorites();
    trackBestLapMs.removeWhere((k, _) => !trips.any((m) => m.id == k));
    _selectedTripIds.removeAll(ids);
    if (_selectedTripIds.isEmpty) _listSelecting = false;
    if (mounted) setState(() {});
  }

  /// 记录页（2b/2c/2d）：
  /// - 没有演示卡、没有生成入口；列表与统计口径
  ///   一律排除 demo（旧演示行程文件仍在索引里时也不再出现，
  ///   分析页与油耗页的 demo 过滤保持不变，不靠本页兜底）。
  /// - 记录页不放油耗汇总卡：本页不出现当月/按车辆分组油耗卡，
  ///   油耗汇总只留在油耗页 / 车辆档案相关页与我的页（_monthlyFuelSummary
  ///   仍供我的页共用，不动）。
  /// - 排版：深色底 #121212 + 法拉利红 #E10600 点缀，统一卡片、
  ///   字号层级与按钮样式；分区清晰：标题 + 分析入口、赛道记录数据分析入口、
  ///   列表；不再并排一堆小按钮。
  /// - 列表卡片统一为“模式或赛道名 + 日期 + 里程/时长 + 关键指标
  ///   （街道给评分，赛道给最佳圈，无圈速写暂无圈速）”。
  /// - 单条长按删除、多选批量删除保留（已有，不丢）；
  ///   空态写“暂无行程”。底部导航本身（216×56 方案 A 悬浮药丸）
  ///   与主题色不动。赛道行程的详情 / 图鉴 / 分析统一走赛道页
  ///   （_openTrackHome）。
  Widget _buildList() {
    final s = S.of(context);
    // 按钮 / 强调色统一取用户主题色，不再写死法拉利红。
    final red = Theme.of(context).colorScheme.primary;
    // 演示行程排除在外；赛道行程统一收进「赛道记录数据分析」页，
    // 不再出现在记录页列表里（列表只留街道行程）。
    final realTrips = trips.where((m) => !m.demo && !m.isTrackMode).toList();

    String modeLabel(TripMeta m) => switch (m.mode) {
      TripMode.car => s.t('汽车', 'Car'),
      TripMode.moto => s.t('摩托', 'Moto'),
      TripMode.kart => s.t('卡丁车', 'Kart'),
      TripMode.bike => s.t('骑行', 'Ride'),
    };

    // 街道 / 赛道统一口径：赛道行带赛道名，街道行不带评分以外的赛道字样。
    String cardTitle(TripMeta m) {
      if (m.isTrackMode) {
        final name = m.trackName.isEmpty
            ? s.t('赛道行程', 'Track trip')
            : m.trackName;
        return '${s.t('赛道', 'Track')} · $name · ${modeLabel(m)}';
      }
      return '${s.t('街道', 'Street')} · ${modeLabel(m)}';
    }

    String keyMetric(TripMeta m) {
      if (m.isTrackMode) {
        final best = trackBestLapMs[m.id];
        // 无该 id（尚未加载完）与 null（无计入圈）都显示暂无圈速，绝不编圈速。
        return best == null
            ? s.t('最佳圈：暂无圈速', 'Best lap: none')
            : s.t(
                '最佳圈：${LapTimer.formatLapTime(best)}',
                'Best ${LapTimer.formatLapTime(best)}',
              );
      }
      return s.t(
        '评分：${m.score.toStringAsFixed(0)}',
        'Score ${m.score.toStringAsFixed(0)}',
      );
    }

    String whenLabel(int ms) {
      if (s.zh) return fmtDate(ms);
      final d = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${d.month}/${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    }

    Color modeCue(TripMeta m) {
      if (m.isTrackMode) return Theme.of(context).colorScheme.primary;
      return switch (m.mode) {
        TripMode.car => const Color(0xFF60A5FA),
        TripMode.moto => const Color(0xFFFBBF24),
        TripMode.kart => const Color(0xFFF87171),
        TripMode.bike => const Color(0xFF4ADE80),
      };
    }

    return Container(
      color: const Color(0xFF121212),
      child: Column(
        children: [
          // 分区一：标题 + 分析入口。
          Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              12 + appBarTopInset(context),
              16,
              4,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: red),
                    ),
                    icon: const Icon(Icons.analytics_outlined, size: 18),
                    label: Text(
                      s.t('行程分析', 'Analysis'),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    onPressed: () => Navigator.push(
                      context,
                      DtPageRoute(
                        builder: (_) => TripAnalyticsPage(
                          metas: realTrips,
                          loadTrip: store.loadTrip,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: red),
                    ),
                    icon: const Icon(Icons.trending_up, size: 18),
                    label: Text(
                      s.t('车手进步曲线', 'Progress curve'),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    onPressed: () => Navigator.push(
                      context,
                      DtPageRoute(
                        builder: (_) => RiderProgressPage(
                          metas: realTrips,
                          loadTrip: store.loadTrip,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  s.t(
                    '街道模式统计累积的数据分析；赛道模式只统计圈速。进步曲线看同一赛道多次圈速的变化趋势。',
                    'Street: cumulative analysis. Track: lap times. Progress curve shows lap trends across sessions on the same track.',
                  ),
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
          // 分区二：赛道 / 卡丁唯一入口（醒目红底卡片）。
          // 卡丁档走准备页（确认硬件、手机放置，再选赛道）。
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: rec.mode == TripMode.kart ? _openKartPrep : _openTrackHome,
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: red.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: red),
                ),
                child: Row(
                  children: [
                    Icon(
                      rec.mode == TripMode.kart
                          ? Icons.sports_motorsports_outlined
                          : Icons.flag,
                      color: red,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            rec.mode == TripMode.kart
                                ? s.t('卡丁车准备', 'Kart prep')
                                : s.t('赛道记录数据分析', 'Track analysis'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            rec.mode == TripMode.kart
                                ? s.t(
                                    '硬件状态 · 手机放置 · 选择赛道',
                                    'Hardware · phone placement · track',
                                  )
                                : s.t(
                                    '我的赛道行程 · 圈速与弯角分析',
                                    'My track trips · lap and corner analysis',
                                  ),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right, color: Colors.white70),
                  ],
                ),
              ),
            ),
          ),
          // 分区三：选择 / 批量删除条（仅选择模式下出现，不与分析入口并排）。
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _listSelecting
                        ? s.t(
                            '已选 ${_selectedTripIds.length} 趟',
                            '${_selectedTripIds.length} selected',
                          )
                        : s.t(
                            '长按卡片可删除。视频文件保留。',
                            'Long-press a card to delete. Video files stay.',
                          ),
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    _listSelecting = !_listSelecting;
                    if (!_listSelecting) _selectedTripIds.clear();
                  }),
                  child: Text(
                    _listSelecting
                        ? s.t('取消选择', 'Cancel')
                        : s.t('选择', 'Select'),
                    style: TextStyle(color: red, fontWeight: FontWeight.bold),
                  ),
                ),
                if (_listSelecting)
                  TextButton(
                    onPressed: _selectedTripIds.isEmpty
                        ? null
                        : () => _confirmDeleteTrips(_selectedTripIds.toList()),
                    child: Text(
                      s.t('删除所选', 'Delete'),
                      style: TextStyle(color: red, fontWeight: FontWeight.bold),
                    ),
                  ),
              ],
            ),
          ),
          // 分区四：行程列表。
          Expanded(
            child: realTrips.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: EmptyHud(
                        icon: Icons.route,
                        status: s.t('暂无行程', 'No trips yet'),
                        actionLabel: s.t('开始记录', 'Start recording'),
                        onAction: () => _goTab(0),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount: realTrips.length,
                    itemBuilder: (ctx, i) {
                      final m = realTrips[i];
                      final selected = _selectedTripIds.contains(m.id);
                      final cue = modeCue(m);
                      final score = m.score.clamp(0, 100).toDouble();
                      return DriveTrackCard(
                        margin: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 6,
                        ),
                        padding: EdgeInsets.zero,
                        onTap: () {
                          if (_listSelecting) {
                            setState(() {
                              if (selected) {
                                _selectedTripIds.remove(m.id);
                              } else {
                                _selectedTripIds.add(m.id);
                              }
                            });
                            return;
                          }
                          Navigator.push(
                            context,
                            DtPageRoute(
                              builder: (_) =>
                                  TripDetailPage(store: store, tripId: m.id),
                            ),
                          );
                        },
                        child: GestureDetector(
                          onLongPress: _listSelecting
                              ? null
                              : () => _confirmDeleteTrips([m.id]),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                            child: Row(
                              children: [
                                if (_listSelecting)
                                  Checkbox(
                                    value: selected,
                                    activeColor: red,
                                    onChanged: (v) => setState(() {
                                      if (v == true) {
                                        _selectedTripIds.add(m.id);
                                      } else {
                                        _selectedTripIds.remove(m.id);
                                      }
                                    }),
                                  )
                                else
                                  Container(
                                    width: 4,
                                    height: 64,
                                    decoration: BoxDecoration(
                                      color: cue,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ),
                                const SizedBox(width: 10),
                                Container(
                                  width: 52,
                                  height: 40,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: CardStyle.innerCardColor,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: CardStyle.borderColor,
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.route,
                                    size: 18,
                                    color: cue,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        cardTitle(m),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 16,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        whenLabel(m.startMs),
                                        style: const TextStyle(
                                          color: Colors.white54,
                                          fontSize: 12,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${(m.distanceM / 1000).toStringAsFixed(2)} km · ${fmtDur(m.endMs - m.startMs)}',
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 13,
                                        ),
                                      ),
                                      if (m.gpsSource != GpsSource.unknown) ...[
                                        const SizedBox(height: 5),
                                        GpsSourceChip(source: m.gpsSource),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (m.isTrackMode)
                                  SizedBox(
                                    width: 64,
                                    child: Text(
                                      keyMetric(m),
                                      textAlign: TextAlign.end,
                                      style: TextStyle(
                                        color: cue,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  )
                                else
                                  SizedBox(
                                    width: 44,
                                    height: 44,
                                    child: Stack(
                                      alignment: Alignment.center,
                                      children: [
                                        CircularProgressIndicator(
                                          value: score / 100,
                                          strokeWidth: 3,
                                          backgroundColor: Colors.white12,
                                          color: cue,
                                        ),
                                        Text(
                                          m.score.toStringAsFixed(0),
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class GPage extends StatefulWidget {
  final Recorder rec;
  const GPage({super.key, required this.rec});
  @override
  State<GPage> createState() => _GPageState();
}

class _GPageState extends State<GPage> {
  @override
  void initState() {
    super.initState();
    widget.rec.addListener(_tick);
  }

  void _tick() => mounted ? setState(() {}) : null;

  @override
  void dispose() {
    widget.rec.removeListener(_tick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final rec = widget.rec;
    final now = DateTime.now().millisecondsSinceEpoch;
    final trail = rec.gHistory.where((g) => now - g.timeMs <= 5000).toList();
    final mag = math.sqrt(
      rec.smoothLong * rec.smoothLong + rec.smoothLat * rec.smoothLat,
    );
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(s.t('G 值实时', 'Live G'))),
      body: SingleChildScrollView(
        padding: withAppBarTopInset(context, const EdgeInsets.all(16)),
        child: Column(
          children: [
            GCirlce(
              longG: rec.smoothLong,
              latG: rec.smoothLat,
              trail: trail,
              threshold: ModeThresholds.of(rec.mode).harshCorner,
              calibrated: rec.calibrated,
              peakLong: rec.tripPeakLong,
              peakLat: rec.tripPeakLat,
              maxAccelG: rec.tripMaxAccelG,
              maxBrakeG: rec.tripMaxBrakeG,
              maxRightG: rec.tripMaxRightG,
              maxLeftG: rec.tripMaxLeftG,
              size: 260,
            ),
            const SizedBox(height: 12),
            Text(
              s.t(
                '当前纵向 ${rec.smoothLong.toStringAsFixed(2)}g · 横向 ${rec.smoothLat.toStringAsFixed(2)}g · 合成 ${mag.toStringAsFixed(2)}g',
                'Now long ${rec.smoothLong.toStringAsFixed(2)}g · lat ${rec.smoothLat.toStringAsFixed(2)}g · combined ${mag.toStringAsFixed(2)}g',
              ),
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            Text(
              s.t(
                '峰值保持：纵向 ${rec.peakHoldLong.toStringAsFixed(2)}g · 横向 ${rec.peakHoldLat.toStringAsFixed(2)}g（保持 2 秒）',
                'Peak hold: long ${rec.peakHoldLong.toStringAsFixed(2)}g · lat ${rec.peakHoldLat.toStringAsFixed(2)}g (2 seconds)',
              ),
              style: const TextStyle(color: Colors.white70),
            ),
            Text(
              s.t(
                '本趟峰值：纵向 ${rec.tripPeakLong.toStringAsFixed(2)}g · 横向 ${rec.tripPeakLat.toStringAsFixed(2)}g',
                'Trip peak: long ${rec.tripPeakLong.toStringAsFixed(2)}g · lat ${rec.tripPeakLat.toStringAsFixed(2)}g',
              ),
              style: const TextStyle(color: Colors.white70),
            ),
            Text(
              s.t(
                '姿态：俯仰 ${rec.pitchDeg.toStringAsFixed(1)}° · 横滚 ${rec.rollDeg.toStringAsFixed(1)}°',
                'Attitude: pitch ${rec.pitchDeg.toStringAsFixed(1)}° · roll ${rec.rollDeg.toStringAsFixed(1)}°',
              ),
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                s.t(
                  '最近 60 秒波形（青=纵向，品红=横向，橙虚线=阈值）',
                  'Last 60 seconds (cyan long, magenta lat, orange threshold)',
                ),
              ),
            ),
            const SizedBox(height: 6),
            GWaveform(
              history: rec.gHistory,
              threshold: ModeThresholds.of(rec.mode).harshCorner,
            ),
            const SizedBox(height: 8),
            Text(
              rec.calibrated
                  ? s.t('已标定', 'Calibrated')
                  : s.t(
                      '未标定：G 值仅作参考，不进评分和事件统计',
                      'Not calibrated: G is a guide only, and is not scored',
                    ),
              style: TextStyle(
                color: rec.calibrated ? Colors.green : Colors.orange,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class TripDetailPage extends StatefulWidget {
  final Store store;
  final String tripId;
  const TripDetailPage({super.key, required this.store, required this.tripId});
  @override
  State<TripDetailPage> createState() => _TripDetailPageState();
}

class _TripDetailPageState extends State<TripDetailPage> {
  Trip? trip;
  List<TripMeta> metas = [];
  VehicleLibrary? vehicleLibrary;
  bool photoPointsTruncated = false;
  int scrub = -1;
  TripEvent? selectedEvent;
  bool sharing = false;
  bool sharingFile = false;
  // 高德第一批：纠偏轨迹显示开关（默认看纠偏）、分享静态图加载态与缓存。
  bool showCorrected = true;
  bool loadingShareMap = false;
  Uint8List? shareMapBytes;
  // 详情页派生数据缓存。build 在拖动回放滑块时会高频触发，
  // 之前每次都重算分段 / 裁剪 / 地图点（O(点数)），长行程明显卡顿。
  String _derivedKey = '';
  // trimmedPoints 也只按行程内容算一次：同一行程重复 build 不重复裁剪。
  String _trimKey = '';
  List<TrackPoint> _trimmedCache = const [];
  List<TrackPoint> _trimmedFor(Trip trip) {
    final key = '${trip.id}|${trip.points.length}';
    if (_trimKey != key) {
      _trimKey = key;
      _trimmedCache = widget.store.trimmedPoints(trip);
    }
    return _trimmedCache;
  }

  List<double> _cachedSplits = const [];
  List<TrackPoint> _cachedShown = const [];
  List<RefinedTrackPoint> _cachedMapPoints = const [];
  // v1.9.0-test11：不依赖回放滑块 scrub 的派生值也一并缓存，
  // 避免拖动滑块/切评分筛选时反复 O(n) 全量遍历（长行程卡顿主因）。
  List<TripEvent> _cachedCorners = const [];
  List<TripEvent> _cachedOthers = const [];
  List<TripMeta> _cachedTrend = const [];
  TripMeta? _cachedDetailMeta;
  double _cachedAvgPower = 0;
  double _cachedAvgCad = 0;
  bool _hasPowerEstimate = false;
  bool _hasCadence = false;
  final GlobalKey _previewCardKey = GlobalKey();
  String selectedScoreKey = '';
  bool leanMountedConfirmed = false;
  bool previewTrim = true;
  // 云端一期：手动上传（用户在详情页点按钮才传）。
  bool cloudUploading = false;

  int _vehicleKind(TripMode m) {
    final sel = appPrefs.vehicleSelection;
    return switch (m) {
      TripMode.car => sel.car == CarMarkerStyle.sport ? 1 : 0,
      TripMode.moto => 2,
      TripMode.kart => sel.car == CarMarkerStyle.sport ? 1 : 0,
      TripMode.bike => 3,
    };
  }

  Color _vehicleColor(TripMode m) {
    final sel = appPrefs.vehicleSelection;
    return m == TripMode.moto
        ? sel.moto.accent
        : Theme.of(context).colorScheme.primary;
  }

  /// 解除某段视频与行程的关联（仅移除链接，不删文件，避免误删素材）。
  Future<void> _removeVideoLink(String vp) async {
    final t = trip;
    if (t == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(S.current.t('移除关联视频？', 'Remove linked video?')),
        content: Text(S.current.t('只会解除这条行程与该视频的关联，视频文件本身不会被删除。', 'Only unlinks the video; the file is not deleted.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(S.current.t('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(S.current.t('移除', 'Remove')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final paths = t.videoPaths.where((p) => p != vp).toList();
    final updated = await widget.store.updateTripVideoPaths(t.id, paths);
    if (updated != null && mounted) setState(() => trip = updated);
  }

  Widget _pillButton(
    String label,
    IconData icon,
    VoidCallback? onTap, {
    bool selected = false,
  }) {
    final accent = Theme.of(context).colorScheme.primary;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? accent : accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: accent.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: selected ? Colors.white : accent),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: selected ? Colors.white : Colors.white,
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _sharePreviewImage() async {
    if (trip == null) return;
    setState(() => sharing = true);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    try {
      final boundary =
          _previewCardKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      final img = await boundary.toImage(pixelRatio: 2);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      final dir = await widget.store.cacheDir();
      final path = '$dir/share_card.png';
      await File(path).writeAsBytes(data!.buffer.asUint8List());
      await Native.shareFiles(
        [path],
        'image/png',
        '驰迹 ${trip!.mode.label}行程 · 评分 ${trip!.score.toStringAsFixed(0)}',
      );
    } catch (e) {
      if (mounted) showAppNotice(context, '分享失败：$e', AppNoticeKind.error);
    }
    if (mounted) setState(() => sharing = false);
  }

  @override
  void initState() {
    super.initState();
    _load();
    offlineVectorSettings.addListener(_onOfflineVectorChanged);
    unawaited(offlineVectorSettings.load());
    // 云端一期：init 完成后再刷新一次，上传按钮状态才准
    // （队列在 init 里加载；未配置时 Future 立即完成）。
    CloudService.instance.initialized.then((_) {
      if (mounted) setState(() {});
    });
  }

  void _onOfflineVectorChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    offlineVectorSettings.removeListener(_onOfflineVectorChanged);
    super.dispose();
  }

  Future<void> _load() async {
    // 三份数据并行读取。之前串行 await 三次磁盘 IO，
    // 行程 JSON（含全部轨迹点）又是最重的一份，详情页因此长时间转圈。
    final results = await Future.wait<Object?>([
      widget.store.loadTrip(widget.tripId),
      widget.store.loadIndex(),
      widget.store.loadVehicleLibrary(),
    ]);
    if (!mounted) return;
    setState(() {
      trip = results[0] as Trip?;
      metas = (results[1] as List<TripMeta>?) ?? const [];
      vehicleLibrary = results[2] as VehicleLibrary?;
    });
  }

  /// 高德第一批：详情页刷新（后台 enrichment 完成后点“刷新”可见结果）。
  Future<void> _refreshTrip() async {
    final t = await widget.store.loadTrip(widget.tripId);
    if (mounted && t != null) {
      setState(() {
        trip = t;
        // 轨迹点可能已变化，让 build 里的派生缓存失效重算。
        _derivedKey = '';
        _trimKey = '';
      });
    }
  }

  /// 云端一期：手动上传本行程（点按钮才传，不自动传）。
  /// 未配置时只提示、不崩；上传中按钮禁用；结果用通知报。
  Future<void> _uploadTripToCloud() async {
    final t = trip;
    if (t == null || cloudUploading) return;
    if (!CloudService.instance.isConfigured) {
      if (mounted) {
        showAppNotice(
          context,
          '云端未配置：构建时未注入 CLOUDBASE_ENV_ID',
          AppNoticeKind.warning,
        );
      }
      return;
    }
    setState(() => cloudUploading = true);
    final r = await CloudService.instance.enqueueUpload(t);
    if (!mounted) return;
    setState(() => cloudUploading = false);
    showAppNotice(
      context,
      r.message,
      r.ok ? AppNoticeKind.success : AppNoticeKind.error,
    );
  }

  String get _cloudUploadLabel {
    if (cloudUploading) return '上传中…';
    final s = trip == null
        ? null
        : CloudService.instance.queueStatusFor(trip!.id);
    return switch (s) {
      CloudUploadStatus.done => '已上传到云端',
      CloudUploadStatus.pending || CloudUploadStatus.uploading => '上传中…',
      CloudUploadStatus.failed => '上传失败 · 点此重试',
      null => '上传到云端',
    };
  }

  /// 高德第一批：手动纠偏/重纠（仅汽车/摩托街道行程，UI 侧已门控；
  /// pending 时不重复触发）。纠偏失败时仍可再点；地名缺失时顺带补调。
  Future<void> _retryTripCorrection() async {
    final t = trip;
    if (t == null || t.correctionStatus == 'pending') return;
    await widget.store.updateTripEnrichment(t.id, correctionStatus: 'pending');
    final reloaded = await widget.store.loadTrip(t.id);
    if (mounted && reloaded != null) setState(() => trip = reloaded);
    List<(double lat, double lon)>? corrected;
    try {
      corrected = await correctTrackPoints(t.points);
    } catch (_) {
      corrected = null;
    }
    String? startPlace, endPlace;
    if (t.startPlace.isEmpty && t.points.isNotEmpty) {
      try {
        startPlace = (await reverseGeocode(
          t.points.first.lat,
          t.points.first.lon,
        ))?.shortName;
      } catch (e, st) {
        CrashLog.ignore(e, st);
      }
    }
    if (t.endPlace.isEmpty && t.points.isNotEmpty) {
      try {
        endPlace = (await reverseGeocode(
          t.points.last.lat,
          t.points.last.lon,
        ))?.shortName;
      } catch (e, st) {
        CrashLog.ignore(e, st);
      }
    }
    final nt = await widget.store.updateTripEnrichment(
      t.id,
      correctedPoints: corrected,
      correctionStatus: corrected != null ? 'done' : 'failed',
      startPlace: startPlace,
      endPlace: endPlace,
    );
    if (mounted && nt != null) setState(() => trip = nt);
  }

  /// 高德第一批：纠偏行 UI（仅汽车/摩托与骑行；赛道行程不进详情页，
  /// 此处仍守卫）。状态机：pending 进行中、done 切原始/纠偏、
  /// failed 可重纠、skipped/none 按原因给说明（骑行/境外/无 Key 不给按钮）。
  Widget _correctionRow(Trip t) {
    if (t.isTrackMode) return const SizedBox.shrink();
    final actions = <Widget>[];
    String label;
    if (t.mode == TripMode.bike) {
      label = '骑行行程不自动纠偏，避免贴到机动车道';
    } else if (amapWebKey.isEmpty) {
      label = '未配置高德 Key，轨迹纠偏不可用';
    } else if (t.correctionStatus == 'pending') {
      label = '高德轨迹纠偏进行中…';
      actions.add(_pillButton('刷新', Icons.refresh, _refreshTrip));
    } else if (t.correctionStatus == 'done' && t.correctedPoints.isNotEmpty) {
      label = '地图轨迹为纠偏后显示（遥测数据仍为原始记录）';
      actions.add(
        _pillButton(
          '原始',
          Icons.route,
          () => setState(() => showCorrected = false),
          selected: !showCorrected,
        ),
      );
      actions.add(
        _pillButton(
          '纠偏',
          Icons.route,
          () => setState(() => showCorrected = true),
          selected: showCorrected,
        ),
      );
      actions.add(_pillButton('刷新', Icons.refresh, _refreshTrip));
    } else if (t.correctionStatus == 'done') {
      label = '纠偏结果为空，当前显示原始轨迹';
      actions.add(_pillButton('手动重纠', Icons.refresh, _retryTripCorrection));
    } else if (t.correctionStatus == 'failed') {
      label = '纠偏失败，当前显示原始轨迹';
      actions.add(_pillButton('手动重纠', Icons.refresh, _retryTripCorrection));
      actions.add(_pillButton('刷新', Icons.refresh, _refreshTrip));
    } else if (t.correctionStatus == 'skipped') {
      label = '境外行程不走高德纠偏';
    } else {
      label = '尚未纠偏';
      actions.add(_pillButton('手动纠偏', Icons.refresh, _retryTripCorrection));
    }
    // 操作按钮靠右垂直排列：横向并排时长标签被挤成一条细缝，
    // 还把右侧文字挡住；改为文字占满左侧、按钮竖排在右缘。
    final labelWidget = Text(
      label,
      style: const TextStyle(color: Colors.white54, fontSize: 12, height: 1.35),
    );
    if (actions.isEmpty) return labelWidget;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: labelWidget),
        const SizedBox(width: 12),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(height: 6),
              actions[i],
            ],
          ],
        ),
      ],
    );
  }

  /// 详情页统一卡片容器：同底色、同圆角、同内边距，避免同一页
  /// 卡片宽窄/内距不一带来的“大大小小”观感。
  Widget _detailCard(Widget child, {EdgeInsetsGeometry? padding}) {
    return Container(
      padding: padding ?? const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: child,
    );
  }

  /// 高德第一批：分享卡用静态地图图片（内存 → 缓存文件 → 网络）。
  /// 与卡面轨迹同一口径：按行程存储的隐私开关截取后的点列；
  /// 境外行程、无 Key、点数不足、生成失败一律返回 null，
  /// 调用方回落现有卡面轨迹，不堵住分享。
  Future<Uint8List?> _ensureShareMapImage(Trip t) async {
    if (shareMapBytes != null) return shareMapBytes;
    try {
      if (amapWebKey.isEmpty) return null;
      if (t.points.isEmpty || !tripInChina(t.points)) return null;
      final dir = await widget.store.cacheDir();
      final path = '$dir/share_map_${t.id}.png';
      final f = File(path);
      if (await f.exists()) {
        final cached = await f.readAsBytes();
        if (cached.isNotEmpty) {
          shareMapBytes = Uint8List.fromList(cached);
          return shareMapBytes;
        }
      }
      final pts = widget.store.trimmedPoints(t);
      if (pts.length < 2) return null;
      final bytes = await fetchStaticMapImage(
        pts.map((p) => (p.lat, p.lon)).toList(),
      );
      if (bytes == null) return null;
      try {
        await f.writeAsBytes(bytes);
      } catch (e, st) {
        CrashLog.ignore(e, st);
      }
      shareMapBytes = bytes;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// 行程相册：改动（附照片/改备注/删点）经相册页 onChanged
  /// 回传后落盘；失败时提示且不改界面上的 trip，避免假装已保存。
  /// 走 updateTripPhotoPointsChecked，超 50 条截断时
  /// 卡片明示“只保留了前 50 条”，不报成全部保存成功。
  Future<void> _savePhotoPoints(List<PhotoPoint> pts) async {
    final t = trip;
    if (t == null) return;
    final r = await widget.store.updateTripPhotoPointsChecked(t.id, pts);
    if (r.trip != null && mounted) {
      setState(() {
        trip = r.trip;
        photoPointsTruncated = r.truncated;
      });
    }
  }

  void _openAlbum({String? focusPointId}) {
    final t = trip;
    if (t == null) return;
    Navigator.push(
      context,
      DtPageRoute(
        builder: (_) => TripAlbumPage(
          initialPhotoPoints: t.photoPoints,
          trackPoints: t.points.map((p) => (lat: p.lat, lon: p.lon)).toList(),
          onChanged: _savePhotoPoints,
          focusPointId: focusPointId,
        ),
      ),
    );
  }

  /// 给最新一个未附照片的打点附照片（拍照或相册选取二选一，
  /// 见 photo_points.dart 的 pickOrTakePhoto）。
  Future<void> _attachToLatestUnphotographed() async {
    final t = trip;
    if (t == null) return;
    final idx = t.photoPoints.lastIndexWhere((p) => !p.hasPhoto);
    if (idx < 0) {
      if (mounted) showAppNotice(context, '全部照片点都已有照片', AppNoticeKind.info);
      return;
    }
    final path = await pickOrTakePhoto(context);
    if (path == null || !mounted) return;
    final pts = List<PhotoPoint>.of(t.photoPoints);
    pts[idx] = pts[idx].copyWith(photoPath: path);
    await _savePhotoPoints(pts);
  }

  double _fitZoom(List<TrackPoint> pts) {
    if (pts.isEmpty) return 14;
    var minLat = pts.first.lat,
        maxLat = pts.first.lat,
        minLon = pts.first.lon,
        maxLon = pts.first.lon;
    for (final p in pts) {
      minLat = math.min(minLat, p.lat);
      maxLat = math.max(maxLat, p.lat);
      minLon = math.min(minLon, p.lon);
      maxLon = math.max(maxLon, p.lon);
    }
    final span = math.max(maxLon - minLon, (maxLat - minLat) * 1.5);
    if (span < 0.01) return 16;
    if (span < 0.03) return 14;
    if (span < 0.1) return 12;
    return 10;
  }

  Future<void> _shareFile(String kind) async {
    if (trip == null || sharingFile) return;
    setState(() => sharingFile = true);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    try {
      final dir = await widget.store.cacheDir();
      final trimmed = trip!.trimPrivacy;
      // 赛道包只查一次，GPX 航点与 CSV 分段门控共用。
      // 注：TrackPackage 无 startFinish 字段，起终线取 pkg.start
      //（与计时接线 _buildLapTimer 同口径），缺失时回落 pkg.finish。
      GeoPoint? startFinish;
      var sectorPoints = const <GeoPoint>[];
      bool? hasSectorPoints;
      final trackId = trip!.trackId;
      if (trip!.isTrackMode && trackId != null && trackId.isNotEmpty) {
        final pkg = (await TrackLibraryService.instance.loadAll()).packageById(
          trackId,
        );
        if (pkg != null) {
          hasSectorPoints = pkg.hasSectors;
          if (pkg.hasSectors || pkg.start != null || pkg.finish != null) {
            startFinish = pkg.start ?? pkg.finish;
            sectorPoints = pkg.sectorPoints;
          }
        }
      }
      if (kind == 'gpx') {
        final path = '$dir/trip_${trip!.id}.gpx';
        await File(path).writeAsString(
          widget.store.toGpx(
            trip!,
            trimmed: trimmed,
            startFinish: startFinish,
            sectorPoints: sectorPoints,
          ),
        );
        await Native.shareFiles(
          [path],
          'application/gpx+xml',
          '驰迹 GPX（${trimmed ? '已截掉首尾' : '完整轨迹'}）',
        );
      } else {
        // 逐点 CSV 保持单一列结构；圈速另存一张表一起分享。
        final path = '$dir/trip_${trip!.id}.csv';
        await File(path).writeAsString(
          widget.store.toCsv(
            trip!,
            trimmed: false,
            hasSectorPoints: hasSectorPoints,
          ),
        );
        final files = <String>[path];
        final laps = widget.store.toLapsCsv(
          trip!,
          hasSectorPoints: hasSectorPoints,
        );
        if (laps.isNotEmpty) {
          final lapsPath = '$dir/trip_${trip!.id}_laps.csv';
          await File(lapsPath).writeAsString(laps);
          files.add(lapsPath);
        }
        await Native.shareFiles(
          files,
          'text/csv',
          '驰迹 CSV（完整数据${files.length > 1 ? ' + 圈速表' : ''}）',
        );
      }
    } finally {
      if (mounted) setState(() => sharingFile = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = trip;
    if (t == null)
      return Scaffold(
        extendBodyBehindAppBar: true,
        appBar: DtAppBar(title: Text(s.t('行程详情', 'Trip'))),
        body: const Center(child: CircularProgressIndicator()),
      );
    final _fk = selectedScoreKey.isEmpty
        ? null
        : scoreKeyToEventKinds(selectedScoreKey);
    final _kinds = (_fk == null || _fk.isEmpty) ? null : _fk;
    // 高德第一批：纠偏完成且开关开时，地图画纠偏轨迹（回放滑块、
    // 各遥测图与车辆标记仍用原始点，遥测口径不动）。
    final useCorrected =
        t.correctionStatus == 'done' &&
        t.correctedPoints.isNotEmpty &&
        showCorrected;
    // 只有行程或纠偏开关变化时才重算这几份派生数据；
    // 拖动回放滑块等高频 rebuild 直接复用缓存。
    // v1.9.0-test11：把 paceSplits/_trimmedFor 也移进缓存块——
    // 它们都是 O(点数) 全量遍历，之前写在 if 外，每次 rebuild 白算。
    final kindsKey = _kinds?.join(',') ?? '';
    final derivedKey =
        '${t.id}|$useCorrected|${t.points.length}|'
        '${t.correctedPoints.length}|${t.events.length}|$kindsKey|${metas.length}';
    if (_derivedKey != derivedKey) {
      _cachedSplits = paceSplitsKm(t.points);
      _cachedShown = _trimmedFor(t);
      _cachedMapPoints = useCorrected
          ? t.correctedPoints
                .map(
                  (p) => RefinedTrackPoint(lat: p.$1, lon: p.$2, speedKmh: 0),
                )
                .toList()
          : t.points
                .map(
                  (p) => RefinedTrackPoint(
                    lat: p.lat,
                    lon: p.lon,
                    speedKmh: p.speed * 3.6,
                    estimated: p.estimated,
                  ),
                )
                .toList();
      // 事件筛选（受评分筛选 _kinds 影响，已并入 derivedKey）。
      _cachedCorners = t.events
          .where(
            (e) =>
                e.kind == 'corner' &&
                (_kinds == null || _kinds.contains(e.kind)),
          )
          .toList()
        ..sort((a, b) => b.peakLatG.abs().compareTo(a.peakLatG.abs()));
      _cachedOthers = t.events
          .where(
            (e) =>
                e.kind != 'corner' &&
                (_kinds == null || _kinds.contains(e.kind)),
          )
          .toList();
      // 同模式最近 6 场趋势。
      _cachedTrend = metas
          .where((m) => m.mode == t.mode)
          .take(6)
          .toList()
          .reversed
          .toList();
      // GPS 来源标签取索引 TripMeta（与列表同口径，不重算轨迹点）。
      _cachedDetailMeta = null;
      for (final m in metas) {
        if (m.id == t.id) {
          _cachedDetailMeta = m;
          break;
        }
      }
      // 平均功率 / 平均踏频：单次遍历同时算均值与"有估算功率"标志。
      var powerSum = 0.0, powerN = 0, cadSum = 0.0, cadN = 0;
      var hasPowerEst = false;
      for (final p in t.points) {
        final pw = p.powerW;
        if (pw != null) {
          powerSum += pw;
          powerN++;
        }
        final cd = p.cadenceRpm;
        if (cd != null) {
          cadSum += cd;
          cadN++;
        }
        if (p.powerEstimated) hasPowerEst = true;
      }
      _cachedAvgPower = powerN == 0 ? 0 : powerSum / powerN;
      _cachedAvgCad = cadN == 0 ? 0 : cadSum / cadN;
      _hasPowerEstimate = hasPowerEst;
      _hasCadence = cadN > 0;
      _derivedKey = derivedKey;
    }
    final splits = _cachedSplits;
    final shown = _cachedShown;
    final mapPoints = _cachedMapPoints;
    final corners = _cachedCorners;
    final others = _cachedOthers;
    final trend = _cachedTrend;
    final detailMeta = _cachedDetailMeta;
    final avgPower = _cachedAvgPower;
    final avgCad = _cachedAvgCad;
    final centerPt = scrub >= 0 && scrub < t.points.length
        ? t.points[scrub]
        : t.points[t.points.length ~/ 2];
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        leading: GlassButton.back(onPressed: () => Navigator.pop(context)),
        title: Text(
          // 与列表 / 我的页同一分类口径：街道行不带赛道名，赛道行带赛道名。
          '${t.isTrackMode ? s.t('赛道 · ${t.trackName.isEmpty ? s.t('赛道行程', 'Track trip') : t.trackName} · ${s.t(t.mode.label, switch (t.mode) {
                  TripMode.car => 'Car',
                  TripMode.moto => 'Moto',
                  TripMode.kart => 'Kart',
                  TripMode.bike => 'Ride',
                })}', 'Track · ${t.trackName.isEmpty ? 'Track trip' : t.trackName} · ${switch (t.mode) {
                  TripMode.car => 'Car',
                  TripMode.moto => 'Moto',
                  TripMode.kart => 'Kart',
                  TripMode.bike => 'Ride',
                }}') : s.t('街道 · ${s.t(t.mode.label, switch (t.mode) {
                  TripMode.car => 'Car',
                  TripMode.moto => 'Moto',
                  TripMode.kart => 'Kart',
                  TripMode.bike => 'Ride',
                })}', 'Street · ${switch (t.mode) {
                  TripMode.car => 'Car',
                  TripMode.moto => 'Moto',
                  TripMode.kart => 'Kart',
                  TripMode.bike => 'Ride',
                }}')} · ${s.zh ? fmtDate(t.startMs) : _fmtDateEn(t.startMs)}',
        ),
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 本页 extendBodyBehindAppBar = true，内容默认从屏幕顶部
                // 开始排，第一张卡片会被半透明顶栏盖住上半截；下滑也拉不
                // 出来（它本来就在滚动内容的最顶端）。这里补一段与顶栏
                // 等高的间距，让首卡完整落在顶栏下方。
                SizedBox(height: appBarTopInset(context)),
                // 首屏结论卡：评分 / 关键数字 / 主要扣分 / 一条改进 + 趋势。
                TripConclusionCard(
                  trip: t,
                  scoreTrend: scoreTrendDelta(
                    t.score,
                    metas
                        .where((m) => m.id != t.id && m.mode == t.mode)
                        .toList(),
                  ),
                ),
                // 数据可靠性：推算段 / 低精度 / 断点 / 缺海拔说明。
                TripQualityCard(report: assessTripQuality(t)),
                // 重构：关键指标条置顶——用户打开详情页第一眼看到核心数据。
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: TelemetryKpiStrip(trip: t),
                ),
                // 详情页地图同步精细化（跟随关闭、北向上、源切换回调为空时内部切换）。
                // v1.9：开启「离线矢量地图」后改用 MapLibre 渲染同一份轨迹；
                // 未开启或未下载区域时仍走高德/谷歌在线栅格。
                ListenableBuilder(
                  listenable: offlineVectorSettings,
                  builder: (context, _) {
                    if (offlineVectorSettings.enabled) {
                      return OfflineVectorMapView(
                        points: mapPoints
                            .map((p) => GeoPoint(p.lat, p.lon))
                            .toList(growable: false),
                        height: 320,
                        accentColor: Theme.of(context).colorScheme.primary,
                      );
                    }
                    return RefinedMap(
                      centerLat: centerPt.lat,
                      centerLon: centerPt.lon,
                      headingDeg: centerPt.heading,
                      accuracyMeters: centerPt.hAcc >= 999 ? 0 : centerPt.hAcc,
                      zoom: _fitZoom(t.points),
                      points: mapPoints,
                      follow: false,
                      headingUp: false,
                      height: 320,
                      accentColor: Theme.of(context).colorScheme.primary,
                      vehicleMarkerKind: _vehicleKind(t.mode),
                      vehicleMarkerColor: _vehicleColor(t.mode),
                      vehicleMarkerPainter: markerPainterFor(
                        appPrefs.vehicleSelection,
                        t.mode,
                        bodyColor: _vehicleColor(t.mode),
                      ),
                    );
                  },
                ),
                // 起终点信息卡片化（重构：原来裸文字改为卡片容器）。
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _detailCard(
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 高德逆地理编码：有地名显示地名，缺失端回落坐标。
                        Row(
                          children: [
                            Icon(
                              Icons.location_on_outlined,
                              size: 16,
                              color: Colors.white54,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${t.startPlace.isNotEmpty ? t.startPlace : (t.points.isEmpty ? '—' : '${t.points.first.lat.toStringAsFixed(5)},${t.points.first.lon.toStringAsFixed(5)}')} → ${t.endPlace.isNotEmpty ? t.endPlace : (t.points.isEmpty ? '—' : '${t.points.last.lat.toStringAsFixed(5)},${t.points.last.lon.toStringAsFixed(5)}')}',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        _correctionRow(t),
                        // GPS 来源标签（详情页头部，与起终点地名、
                        // 纠偏行并列展示；unknown 不显示）。
                        if (detailMeta != null &&
                            detailMeta.gpsSource != GpsSource.unknown) ...[
                          const SizedBox(height: 6),
                          GpsSourceChip(source: detailMeta.gpsSource),
                        ],
                      ],
                    ),
                  ),
                ),
                // 回放控制条（重构：卡片化 + 精致滑块）。
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _detailCard(
                    Column(
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.play_circle_outline,
                              size: 16,
                              color: Colors.white54,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              s.t('拖动回放', 'Scrub'),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              scrub < 0
                                  ? s.t('终点', 'End')
                                  : (s.zh
                                        ? fmtDate(t.points[scrub].timeMs)
                                        : _fmtDateEn(t.points[scrub].timeMs)),
                              style: const TextStyle(
                                color: Colors.white54,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                        Slider(
                          value: (scrub < 0 ? t.points.length - 1 : scrub)
                              .toDouble(),
                          min: 0,
                          max: (t.points.length - 1).toDouble(),
                          onChanged: (v) => setState(() => scrub = v.toInt()),
                        ),
                        // TEST79：拖动回放滑块时，该点字段行数会随数值位数
                        // （0.55g / -0.55g、精度 m 有无）在 1 行/2 行间切换，
                        // 加上此前 scrub<0 时整行不渲染，卡片高度反复跳变，
                        // 数据查看体验很差。改为始终占位 + 固定两行高度，
                        // 文字自然换行不丢字段，卡片高度恒定。
                        ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 34),
                          child: Align(
                            alignment: Alignment.topLeft,
                            child: Text(
                              scrub >= 0
                                  ? s.t(
                                      '该点：${(t.points[scrub].speed * 3.6).toStringAsFixed(0)} km/h · 纵向 ${t.points[scrub].longG.toStringAsFixed(2)}g · 横向 ${t.points[scrub].latG.toStringAsFixed(2)}g · 精度 ${t.points[scrub].hAcc >= 999 ? '—' : '${t.points[scrub].hAcc.toStringAsFixed(0)} m'}',
                                      'Point: ${(t.points[scrub].speed * 3.6).toStringAsFixed(0)} km/h · Long ${t.points[scrub].longG.toStringAsFixed(2)}g · Lat ${t.points[scrub].latG.toStringAsFixed(2)}g · Acc ${t.points[scrub].hAcc >= 999 ? '—' : '${t.points[scrub].hAcc.toStringAsFixed(0)} m'}',
                                    )
                                  : s.t('拖动滑块查看该点数据', 'Drag slider to read a point'),
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 遥测区：KPI 条已移到地图上方，这里只放图表。
                      Text(
                        s.t('数据分析 · 遥测', 'Telemetry'),
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        s.t(
                          '仅行程实测数据，非官方分析。拖回放滑块或点曲线，各图同步；速度曲线顶部的三角是事件（急加速绿 / 急刹红 / 弯道黄）。',
                          'Measured data from this trip, not an official analysis. The scrubber and the charts stay in sync. Triangles on the speed line are events (green accel, red brake, yellow corner).',
                        ),
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TripSpeedChartCard(
                        points: t.points,
                        events: t.events,
                        onPointSelected: (i) => setState(() => scrub = i),
                        selectedIndex: scrub >= 0 ? scrub : null,
                      ),
                      const SizedBox(height: 12),
                      TripGChartCard(
                        points: t.points,
                        onPointSelected: (i) => setState(() => scrub = i),
                        selectedIndex: scrub >= 0 ? scrub : null,
                      ),
                      const SizedBox(height: 12),
                      TripAltitudeCard(points: t.points),
                      if (t.mode != TripMode.bike) ...[
                        const SizedBox(height: 12),
                        AccelSection(
                          points: t.points,
                          onPointSelected: (i) => setState(() => scrub = i),
                        ),
                      ],
                      if (t.mode == TripMode.moto) ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Checkbox(
                              value: leanMountedConfirmed,
                              onChanged: (v) => setState(
                                () => leanMountedConfirmed = v ?? false,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                s.t(
                                  '本次手机已固定在车上（勾选后才显示压弯曲线）',
                                  'The phone was fixed to the bike (check to show the lean chart)',
                                ),
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                        LeanChartSection(
                          trip: t,
                          isCalibratedAndMounted:
                              leanMountedConfirmed &&
                              t.points.any((p) => p.calibrated),
                          onEventTap: (e) => setState(() {
                            scrub = e.startIndex;
                            selectedEvent = e;
                          }),
                          onPointSelected: (i) => setState(() => scrub = i),
                        ),
                      ],
                      const SizedBox(height: 16),
                      // 手动事件标记入口已下线：旧行程的 photoPoints 数据保留在
                      // trip 里（不删除），详情页不再显示标记 / 时间线入口。
                      // 赛道模式不显示油耗费用：赛道复盘只看圈速与遥测。
                      if (t.mode != TripMode.bike && !t.isTrackMode) ...[
                        const SizedBox(height: 12),
                        Builder(
                          builder: (_) {
                            final lib = vehicleLibrary;
                            VehicleProfile? vehicle;
                            if (lib != null && t.vehicleId != null) {
                              for (final v in lib.vehicles) {
                                if (v.id == t.vehicleId) vehicle = v;
                              }
                            }
                            return TripFuelCard(
                              trip: t,
                              consumptionLPer100Km:
                                  appPrefs.fuelConsumptionLPer100Km,
                              fuelPricePerLiter: appPrefs.fuelPricePerLiter,
                              vehicleConsumptionLPer100Km:
                                  vehicle?.consumptionLPer100Km,
                              measuredConsumptionLPer100Km:
                                  (lib != null && t.vehicleId != null)
                                  ? lib.measuredFor(t.vehicleId!)
                                  : null,
                              vehicleName: vehicle?.name,
                            );
                          },
                        ),
                      ],
                      // 赛道模式不显示道路类型：赛道内是赛道，不做道路估算。
                      if (!t.isTrackMode) ...[
                        const SizedBox(height: 12),
                        TripRoadTypeCard(points: t.points),
                      ],
                      // 赛道行程：赛道名 + 圈速表（由存入的 lapsJson 重建，不重算街道评分）。
                      // 统合接线：详情页赛道图与选择器共用同一 TrackInfo.outline
                      // 数据源（TrackDetailCard），不再是旧示意轮廓；按 trackId 查目录，
                      // 查不到时只显示赛道名行。计时分段可视化（TrackVizSection）的
                      // hasSectorPoints 指真实圈速分段计时数据，与目录示意分段点是两
                      // 回事，故不随目录分段点改动，仍按实测分段数据走。
                      if (t.isTrackMode) ...[
                        const SizedBox(height: 8),
                        Text(
                          s.t(
                            '赛道：${t.trackName} · 赛道模式（示意轮廓，非官方测绘）',
                            'Track: ${t.trackName} · track mode (a sketch, not an official survey)',
                          ),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        Builder(
                          builder: (_) {
                            TrackInfo? matched;
                            for (final tr in allTracks) {
                              if (tr.id == t.trackId) matched = tr;
                            }
                            if (matched == null) return const SizedBox.shrink();
                            return TrackDetailCard(track: matched);
                          },
                        ),
                        const SizedBox(height: 6),
                        const SizedBox(height: 6),
                        Builder(
                          builder: (_) {
                            final laps = t.lapsJson
                                .map((j) => Lap.fromJson(j))
                                .toList();
                            final counted = laps
                                .where((l) => l.counted)
                                .toList();
                            counted.sort(
                              (a, b) => a.durationMs.compareTo(b.durationMs),
                            );
                            LapStability? stab;
                            if (counted.length >= 2) {
                              final mean =
                                  counted
                                      .map((l) => l.durationMs.toDouble())
                                      .reduce((a, b) => a + b) /
                                  counted.length;
                              var sq = 0.0;
                              for (final l in counted) {
                                sq +=
                                    (l.durationMs - mean) *
                                    (l.durationMs - mean);
                              }
                              stab = LapStability(
                                count: counted.length,
                                meanMs: mean,
                                stdDevMs: math.sqrt(sq / counted.length),
                                rangeMs:
                                    (counted
                                                .map((l) => l.durationMs)
                                                .reduce(math.max) -
                                            counted
                                                .map((l) => l.durationMs)
                                                .reduce(math.min))
                                        .toDouble(),
                              );
                            }
                            return LapTable(
                              currentLapMs: null,
                              lastLap: laps.isEmpty ? null : laps.last,
                              bestLap: counted.isEmpty ? null : counted.first,
                              deltaMs: null,
                              laps: counted,
                              stability: stab,
                              dwellLapCount: laps
                                  .where((l) => l.dwellNotCounted)
                                  .length,
                              hasSectorPoints: false,
                            );
                          },
                        ),
                      ],
                      if (t.isTrackMode) ...[
                        const SizedBox(height: 12),
                        Builder(
                          builder: (_) {
                            final laps = t.lapsJson
                                .map((j) => Lap.fromJson(j))
                                .toList();
                            final counted =
                                laps.where((l) => l.counted).toList()..sort(
                                  (a, b) =>
                                      a.durationMs.compareTo(b.durationMs),
                                );
                            final best = counted.isEmpty ? null : counted.first;
                            final sectors = <SectorTime>[];
                            if (best != null) {
                              for (var i = 0; i < best.sectorsMs.length; i++) {
                                var sBest = best.sectorsMs[i];
                                for (final l in counted) {
                                  if (i < l.sectorsMs.length &&
                                      l.sectorsMs[i] < sBest)
                                    sBest = l.sectorsMs[i];
                                }
                                sectors.add(
                                  SectorTime(
                                    durationMs: best.sectorsMs[i],
                                    sessionBestMs: sBest,
                                    personalBestMs: sBest,
                                  ),
                                );
                              }
                            }
                            final half = t.points.length ~/ 2;
                            final firstAvg = t.points.isEmpty
                                ? 0.0
                                : t.points
                                          .sublist(
                                            0,
                                            half == 0 ? t.points.length : half,
                                          )
                                          .map((p) => p.speed * 3.6)
                                          .reduce((a, b) => a + b) /
                                      (half == 0 ? t.points.length : half);
                            final secondAvg = t.points.isEmpty || half == 0
                                ? 0.0
                                : t.points
                                          .sublist(half)
                                          .map((p) => p.speed * 3.6)
                                          .reduce((a, b) => a + b) /
                                      (t.points.length - half);
                            final bestSeg = math.max(firstAvg, secondAvg);
                            return TrackVizSection(
                              currentLapNumber: laps.length,
                              currentLapMs: null,
                              bestLap: best,
                              deltaMs: null,
                              sectors: sectors,
                              hasSectorPoints: false,
                              segmentSpeeds: [
                                SegmentSpeed(
                                  label: '前半圈',
                                  avgSpeedKmh: firstAvg,
                                  bestSpeedKmh: bestSeg,
                                ),
                                SegmentSpeed(
                                  label: '后半圈',
                                  avgSpeedKmh: secondAvg,
                                  bestSpeedKmh: bestSeg,
                                ),
                              ],
                            );
                          },
                        ),
                      ],
                      if (t.mode == TripMode.moto)
                        Text('最大压弯角 ${t.maxLean.toStringAsFixed(0)}°（仅固定+标定后可信）',
                        ),
                      if (t.mode == TripMode.bike)
                        Text('平均功率 ${avgPower.toStringAsFixed(0)}W${_hasPowerEstimate ? '（估算）' : ''} · 平均踏频 ${_hasCadence ? '${avgCad.toStringAsFixed(0)} rpm' : '未接入'}',
                        ),
                      const SizedBox(height: 12),
                      DrivingScoreCard(
                        total: t.score,
                        subScores: t.subScores,
                        reasons: t.scoreReasons,
                        isTrackMode: t.isTrackMode,
                        selectedKey: selectedScoreKey.isEmpty
                            ? null
                            : selectedScoreKey,
                        onFilterChanged: (k) =>
                            setState(() => selectedScoreKey = k),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        s.t(
                          '历次同模式评分趋势（左旧右新）',
                          'Score trend for this mode (old on the left)',
                        ),
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: trend.map((m) {
                          return Expanded(
                            child: Column(
                              children: [
                                Text(
                                  m.score.toStringAsFixed(0),
                                  style: const TextStyle(fontSize: 10),
                                ),
                                Container(
                                  height: (m.score / 100 * 40).clamp(2, 40),
                                  color: Theme.of(context).colorScheme.primary,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        s.t('G 值复盘', 'G review'),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      GScatter(
                        points: t.points,
                        threshold: ModeThresholds.of(t.mode).harshCorner,
                        size: 220,
                      ),
                      Text(
                        s.t(
                          '每个点是一秒轨迹点，橙圈是本趟最大合成 G；下方是纵向（青）/横向（品红）G 随时间变化',
                          'Each dot is one second. The orange ring is this trip’s peak combined G. Below, long G is cyan and lat G is magenta.',
                        ),
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                      GWaveform(
                        history: t.points
                            .map((p) => GSample(p.timeMs, p.longG, p.latG))
                            .toList(),
                        threshold: ModeThresholds.of(t.mode).harshCorner,
                      ),
                      const SizedBox(height: 12),
                      if (corners.isNotEmpty) ...[
                        Text(
                          s.t('过弯榜（按横向 G 排序）', 'Corners (by lateral G)'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        for (final e in corners)
                          ListTile(
                            title: Text('入弯 ${(e.entrySpeed * 3.6).toStringAsFixed(0)} → 弯中 ${(e.minSpeed * 3.6).toStringAsFixed(0)} → 出弯 ${(e.exitSpeed * 3.6).toStringAsFixed(0)} km/h',
                            ),
                            subtitle: Text('横向 ${e.peakLatG.abs().toStringAsFixed(2)}g · ${(e.endMs - e.startMs) ~/ 1000} 秒'
                              '${t.mode == TripMode.moto ? ' · 左倾 ${e.maxLeanLeft.toStringAsFixed(0)}° 右倾 ${e.maxLeanRight.toStringAsFixed(0)}°' : ''}',
                            ),
                            onTap: () => setState(() {
                              scrub = e.startIndex;
                              selectedEvent = e;
                            }),
                          ),
                      ],
                      if (t.mode == TripMode.moto) ...[
                        Text(
                          s.t('压弯分布', 'Lean'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text('超 30° 累计：${t.points.where((p) => p.roll.abs() > 30).length} 秒 · 最大左倾 ${t.events.fold(0.0, (a, e) => math.max(a, e.maxLeanLeft)).toStringAsFixed(0)}° · 最大右倾 ${t.events.fold(0.0, (a, e) => math.max(a, e.maxLeanRight)).toStringAsFixed(0)}°',
                        ),
                      ],
                      if (others.isNotEmpty) ...[
                        Text(
                          s.t('全部事件', 'All events'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        for (final e in others)
                          ListTile(
                            title: Text('${e.label}：纵向 ${e.peakLongG.toStringAsFixed(2)}g · 横向 ${e.peakLatG.toStringAsFixed(2)}g',
                            ),
                            subtitle: Text('速度 ${(e.entrySpeed * 3.6).toStringAsFixed(0)} → ${(e.exitSpeed * 3.6).toStringAsFixed(0)} km/h · ${(e.endMs - e.startMs) ~/ 1000} 秒',
                            ),
                            onTap: () => setState(() {
                              scrub = e.startIndex;
                              selectedEvent = e;
                            }),
                          ),
                      ],
                      if (t.mode == TripMode.bike && splits.isNotEmpty) ...[
                        Text(
                          s.t('每公里配速', 'Pace per km'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        for (var i = 0; i < splits.length; i++)
                          Text('第 ${i + 1} 公里：${splits[i].toStringAsFixed(2)} min/km',
                          ),
                      ],
                      if (selectedEvent != null) ...[
                        Text(
                          s.t('选中事件的 G 波形小图', 'G trace for the selected event'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text('${selectedEvent!.label} · 纵向峰值 ${selectedEvent!.peakLongG.toStringAsFixed(2)}g · 横向峰值 ${selectedEvent!.peakLatG.toStringAsFixed(2)}g',
                        ),
                        GWaveform(
                          history: t.points
                              .sublist(
                                selectedEvent!.startIndex,
                                selectedEvent!.endIndex + 1,
                              )
                              .map((p) => GSample(p.timeMs, p.longG, p.latG))
                              .toList(),
                          threshold: ModeThresholds.of(t.mode).harshCorner,
                        ),
                      ],
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          _pillButton(
                            t.isPublic ? '公开到我的动态 ✓' : '公开到我的动态',
                            Icons.public,
                            () async {
                              final nt = await widget.store.updateTripSocial(
                                t.id,
                                isPublic: !t.isPublic,
                              );
                              if (nt != null && mounted)
                                setState(() => trip = nt);
                              // 已上传的行程改公开标记后重新发布（搬桶 + 改云端行）；
                              // 没上传过的下次上传时按新标记走对应桶。
                              if (nt != null &&
                                  CloudService.instance.queueStatusFor(t.id) ==
                                      CloudUploadStatus.done) {
                                final r = await CloudService.instance
                                    .republishTrip(nt);
                                if (mounted) {
                                  showAppNotice(
                                    context,
                                    r.message,
                                    r.ok
                                        ? AppNoticeKind.success
                                        : AppNoticeKind.error,
                                  );
                                }
                              }
                            },
                            selected: t.isPublic,
                          ),
                          const SizedBox(width: 8),
                          Semantics(
                            label: '点赞（本机计数）',
                            child: IconButton(
                              icon: Icon(
                                t.liked
                                    ? Icons.favorite
                                    : Icons.favorite_border,
                                color: t.liked ? Colors.red : null,
                              ),
                              onPressed: () async {
                                final nt = await widget.store.updateTripSocial(
                                  t.id,
                                  toggleLike: true,
                                );
                                if (nt != null && mounted)
                                  setState(() => trip = nt);
                              },
                            ),
                          ),
                          Text('${t.likes}'),
                        ],
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _pillButton(
                            '分享卡预览',
                            Icons.share,
                            loadingShareMap
                                ? null
                                : () async {
                                    // 高德第一批：先取分享静态图（失败则 null 回落
                                    // 卡面原有轨迹），再进预览页，绝不堵住分享。
                                    setState(() => loadingShareMap = true);
                                    Uint8List? mapBytes;
                                    try {
                                      mapBytes = await _ensureShareMapImage(t);
                                    } finally {
                                      if (mounted) {
                                        setState(() => loadingShareMap = false);
                                      }
                                    }
                                    if (!mounted) return;
                                    // 分享卡分段行门控——赛道包有无真实
                                    // 分段点；查不到包/查包失败时为 null（卡面走
                                    // 保守门控，只显示 3 段分段行）。
                                    bool? hasSectors;
                                    final tid = t.trackId;
                                    if (t.isTrackMode &&
                                        tid != null &&
                                        tid.isNotEmpty) {
                                      try {
                                        hasSectors =
                                            (await TrackLibraryService.instance
                                                    .loadAll())
                                                .packageById(tid)
                                                ?.hasSectors;
                                      } catch (_) {
                                        hasSectors = null;
                                      }
                                    }
                                    // 街道模板默认模糊起终点各 500 米；
                                    // 轨迹太短无法截断时回落到已截首尾的轨迹。
                                    final safeTrail = trimEndsByDistance(
                                      shown,
                                      t.isTrackMode ? 0 : 500,
                                    );
                                    final sharePoints = safeTrail.isEmpty
                                        ? shown
                                        : safeTrail;
                                    Navigator.push(
                                      context,
                                      DtPageRoute(
                                        builder: (_) => ShareCardPreviewPage(
                                          trip: t,
                                          videoPath: t.videoPaths.isEmpty
                                              ? null
                                              : t.videoPaths.first,
                                          trimPrivacy: previewTrim,
                                          hasSectorPoints: hasSectors,
                                          initialStyle: t.isTrackMode
                                              ? ShareCardStyle.racing
                                              : ShareCardStyle.street,
                                          onTrimPrivacyChanged: (v) =>
                                              setState(() => previewTrim = v),
                                          cardBoundaryKey: _previewCardKey,
                                          mapImageBytes: mapBytes,
                                          trajectoryWidget: SizedBox(
                                            height: 160,
                                            child: CustomPaint(
                                              size: const Size(
                                                double.infinity,
                                                160,
                                              ),
                                              painter: TrajectoryPainter(
                                                sharePoints,
                                                sharePoints.isEmpty
                                                    ? 0
                                                    : sharePoints
                                                              .map((p) => p.lat)
                                                              .reduce(
                                                                (a, b) => a + b,
                                                              ) /
                                                          sharePoints.length,
                                                sharePoints.isEmpty
                                                    ? 0
                                                    : sharePoints
                                                              .map((p) => p.lon)
                                                              .reduce(
                                                                (a, b) => a + b,
                                                              ) /
                                                          sharePoints.length,
                                                _fitZoom(sharePoints),
                                                0,
                                                -1,
                                                Theme.of(context)
                                                    .colorScheme
                                                    .primary,
                                              ),
                                            ),
                                          ),
                                          onShareImage: _sharePreviewImage,
                                          onShareGpx: () => _shareFile('gpx'),
                                          onShareCsv: () => _shareFile('csv'),
                                          onShareVideo: t.videoPaths.isEmpty
                                              ? null
                                              : () => Native.shareFiles(
                                                  [t.videoPaths.first],
                                                  'video/mp4',
                                                  '驰迹行程视频',
                                                ),
                                        ),
                                      ),
                                    );
                                  },
                          ),
                          _pillButton(
                            '分享 GPX',
                            Icons.file_download,
                            sharingFile ? null : () => _shareFile('gpx'),
                          ),
                          _pillButton(
                            '分享 CSV',
                            Icons.file_download,
                            sharingFile ? null : () => _shareFile('csv'),
                          ),
                          _pillButton(
                            _cloudUploadLabel,
                            Icons.cloud_upload,
                            cloudUploading ? null : _uploadTripToCloud,
                          ),
                          _pillButton(
                            t.videoPaths.isEmpty ? '同步视频 · 暂无' : '同步视频',
                            Icons.videocam,
                            t.videoPaths.isEmpty
                                ? () {
                                    if (mounted)
                                      showAppNotice(
                                        context,
                                        '暂无关联视频',
                                        AppNoticeKind.info,
                                      );
                                  }
                                : () => Native.shareFiles(
                                    [t.videoPaths.first],
                                    'video/mp4',
                                    '驰迹行程视频',
                                  ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        s.t(
                          '分享走系统分享，不登录不上传。GPX 默认按隐私开关截掉首尾；CSV 为完整数据，请自行注意隐私。上传到云端是手动上传完整轨迹（不截首尾），只传你点的这一条。',
                          'Sharing uses the system sheet. It does not sign you in or upload. GPX trims the ends when the privacy switch is on. CSV is the full file. A cloud upload is manual, complete, and only the trip you tap.',
                        ),
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // 视频区单独成 sliver：小屏首帧不提前构建，滚动到底部才加载。
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: _videoSection(s, t),
            ),
          ),
        ],
      ),
    );
  }

  /// 关联视频区（播放 / 回顾 / HUD 合成 / 分享 / 移除关联）。
  Widget _videoSection(S s, Trip t) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          s.t('同步视频', 'Video'),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: () async {
              final updated = await openVideoSyncFlow(
                context,
                store: widget.store,
                preselectedTrip: t,
              );
              if (!mounted || updated == null) return;
              setState(() => trip = updated);
            },
            icon: const Icon(Icons.video_call_outlined, size: 18),
            label: Text(s.t('同步 / 添加视频', 'Sync / add video')),
          ),
        ),
        const SizedBox(height: 10),
        if (t.videoPaths.isEmpty)
          Text(
            s.t('暂无关联视频', 'No linked video'),
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
        if (t.videoPaths.isNotEmpty) ...[
          Text('共 ${t.videoPaths.length} 段（每段最长 10 分钟自动分段），视频仅存本机。',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
          for (final vp in t.videoPaths)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Semantics(
                    label: '视频回顾（应用内叠加）',
                    child: IconButton(
                      icon: const Icon(Icons.ondemand_video),
                      onPressed: () => Navigator.push(
                        context,
                        DtPageRoute(
                          builder: (_) => VideoReviewPage(
                            trip: t,
                            initialSegment: t.videoPaths.indexOf(vp),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Semantics(
                    label: '系统播放器播放',
                    child: IconButton(
                      icon: const Icon(Icons.play_arrow),
                      onPressed: () => Native.playVideo(vp),
                    ),
                  ),
                  // 视频处理 / HUD 合成（对齐 → 预览 → 导出）。
                  Semantics(
                    label: '视频 HUD 合成',
                    child: IconButton(
                      icon: const Icon(Icons.movie_filter_outlined),
                      onPressed: () async {
                        await Navigator.push(
                          context,
                          DtPageRoute(
                            builder: (_) => VideoHudPage(
                              trip: t,
                              store: widget.store,
                              initialVideoPath: vp,
                            ),
                          ),
                        );
                        // 编辑页可能解除关联：回来重读行程刷新列表。
                        if (!mounted) return;
                        final nt = await widget.store.loadTrip(t.id);
                        if (nt != null && mounted) {
                          setState(() => trip = nt);
                        }
                      },
                    ),
                  ),
                  Semantics(
                    label: '分享视频',
                    child: IconButton(
                      icon: const Icon(Icons.share),
                      onPressed: () =>
                          Native.shareFiles([vp], 'video/mp4', '驰迹行程视频'),
                    ),
                  ),
                  // 解除关联（不删文件），导入错配可重选。
                  Semantics(
                    label: '移除关联',
                    child: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _removeVideoLink(vp),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

/// 赛道库底部表内容。
///
/// 职责单一：拉取赛道库并在表内呈现「加载中 / 失败可重试 / 选择器」三种
/// 状态。放在表内而不是弹表前 await，是为了让点击「选择赛道」永远立即
/// 有可见响应——这是 “切换模式后点按钮完全没反应”的直接原因：
/// 加载期间没有任何反馈，一旦加载抛错回调直接中断。
class _TrackCatalogSheet extends StatefulWidget {
  const _TrackCatalogSheet({
    required this.scrollController,
    required this.selectedId,
    required this.onSelected,
    required this.onInfo,
    this.here,
  });

  final ScrollController scrollController;
  final String? selectedId;
  final ValueChanged<TrackPackage> onSelected;
  final ValueChanged<TrackPackage> onInfo;

  /// 打开选择赛道时的定位快照（构造时取一次，列表生命周期内不随定位抖动刷新）。
  final GeoPoint? here;

  @override
  State<_TrackCatalogSheet> createState() => _TrackCatalogSheetState();
}

class _TrackCatalogSheetState extends State<_TrackCatalogSheet> {
  late Future<LibrarySnapshot> _future;

  @override
  void initState() {
    super.initState();
    _future = TrackLibraryService.instance.loadAll();
  }

  void _retry() {
    setState(() => _future = TrackLibraryService.instance.loadAll());
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<LibrarySnapshot>(
      future: _future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SizedBox(
            height: 220,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(height: 12),
                  Text('正在读取赛道资源…',
                    style: TextStyle(color: Colors.white60, fontSize: 12),
                  ),
                ],
              ),
            ),
          );
        }
        final lib = snap.data;
        if (snap.hasError || lib == null) {
          return SizedBox(
            height: 220,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('赛道资源读取失败',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  TextButton(onPressed: _retry, child: Text(S.current.t('重试', 'Retry'))),
                ],
              ),
            ),
          );
        }
        // 列表自带 scrollController 惰性滚动：2598 包只构建进入视口的
        // 卡片，不再一次性 map 全部自绘示意图（进入即卡死的根因）。
        return TrackPackageSelector(
          packages: lib.official,
          userTracks: lib.userTracks,
          selectedId: widget.selectedId,
          onSelected: widget.onSelected,
          onInfo: widget.onInfo,
          scrollController: widget.scrollController,
          here: widget.here,
        );
      },
    );
  }
}
