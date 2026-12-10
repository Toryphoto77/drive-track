import 'package:flutter/material.dart';

import 'account_page.dart';
import 'app_bar_style.dart';
import 'app_locale.dart';
import 'card_style.dart';
import 'cloud_service.dart';
import 'dt_page_route.dart';
import 'glass_button.dart';
import 'map_resources_page.dart';
import 'map_tile_source.dart';
import 'vehicle_profile.dart';

/// 设置页标准分组行：图标底色块 + 标题/副标题 + 右侧 chevron / 自定义控件。
/// 抽成顶层函数，供本页分组与自包含的账号行复用，避免两套行样式。
Widget settingsGroupRow(
  BuildContext context, {
  required IconData icon,
  required String title,
  String? subtitle,
  VoidCallback? onTap,
  Widget? trailing,
}) {
  final accent = Theme.of(context).colorScheme.primary;
  // v1.8.5：设置行改扁平化——不再给每行套图标色块/卡片外框，
  // 只保留图标本身 + 文案，靠分组标题和细分割线建立层级。
  final content = Padding(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
    child: Row(
      children: [
        Icon(icon, size: 20, color: accent),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: Colors.white54,
                    height: 1.3,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (trailing != null)
          trailing
        else if (onTap != null)
          const Icon(Icons.chevron_right, size: 16, color: Colors.white30),
      ],
    ),
  );
  if (onTap == null) return content;
  return InkWell(onTap: onTap, child: content);
}

/// 账号与云端分组里的账号行（v1.7.0）：自身读取 CloudService 状态，
/// 从账号管理页返回后刷新副标题。
class AccountSettingsRow extends StatefulWidget {
  const AccountSettingsRow({super.key});

  @override
  State<AccountSettingsRow> createState() => _AccountSettingsRowState();
}

class _AccountSettingsRowState extends State<AccountSettingsRow> {
  @override
  void initState() {
    super.initState();
    CloudService.instance.initialized.then((_) {
      if (mounted) setState(() {});
    });
  }

  String _subtitle(S s) {
    final svc = CloudService.instance;
    if (!svc.isConfigured) return s.t('云端未配置', 'Cloud not configured');
    if (svc.isAnonymous) return s.t('未登录', 'Not signed in');
    final phone = svc.currentUserPhone;
    if (phone != null && phone.isNotEmpty) return phone;
    final email = svc.currentUserEmail;
    if (email != null && email.isNotEmpty) return email;
    return s.t('已登录', 'Signed in');
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return settingsGroupRow(
      context,
      icon: Icons.account_circle,
      title: s.t('账号管理', 'Account'),
      subtitle: _subtitle(s),
      onTap: () async {
        await Navigator.of(context)
            .push(DtPageRoute(builder: (_) => const AccountPage()));
        if (mounted) setState(() {});
      },
    );
  }
}

/// v1.8.3：地图源选择行（高德 / 谷歌）。
/// 地图源独立选择页：与 LanguageSettingsPage 同一风格。
/// 列出可选源，选中项右侧显示 check，点击即切换并返回。
class MapSourceSettingsPage extends StatelessWidget {
  const MapSourceSettingsPage({super.key});

  String _label(S s, MapTileSource source) => switch (source) {
    MapTileSource.amap => s.t('高德地图', 'AMap'),
    MapTileSource.google => s.t('谷歌地图', 'Google Maps'),
  };

  String _desc(S s, MapTileSource source) => switch (source) {
    MapTileSource.amap => s.t(
      '国内直连，路网与卫星瓦片稳定（GCJ-02）',
      'Direct in China, stable road and satellite tiles (GCJ-02)',
    ),
    MapTileSource.google => s.t(
      '需要网络可达，海外或已配置网络时使用（WGS-84）',
      'Needs reachable Google; use abroad or with working access (WGS-84)',
    ),
  };

  IconData _icon(MapTileSource source) => switch (source) {
    MapTileSource.amap => Icons.navigation_outlined,
    MapTileSource.google => Icons.public,
  };

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(s.t('地图源', 'Map source'))),
      body: ListenableBuilder(
        listenable: mapTileSourceStore,
        builder: (context, _) {
          final current = mapTileSourceStore.source;
          return ListView(
            padding: withAppBarTopInset(
              context,
              const EdgeInsets.fromLTRB(16, 8, 16, 28),
            ),
            children: [
              DriveTrackCard(
                margin: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(Icons.map_outlined, color: accent),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.t(
                              '当前底图 · ${_label(s, current)}',
                              'Current · ${_label(s, current)}',
                            ),
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _desc(s, current),
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Colors.white54,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              _sectionLabel(context, s.t('选择底图', 'Choose a basemap')),
              for (final source in MapTileSource.values)
                DriveTrackCard(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: EdgeInsets.zero,
                  borderColor: current == source
                      ? accent.withValues(alpha: 0.55)
                      : null,
                  onTap: () {
                    mapTileSourceStore.setSource(source);
                    Navigator.of(context).pop();
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
                    child: Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: current == source
                                ? accent.withValues(alpha: 0.16)
                                : Colors.white.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Icon(
                            _icon(source),
                            size: 22,
                            color: current == source ? accent : Colors.white70,
                          ),
                        ),
                        const SizedBox(width: 13),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    _label(s, source),
                                    style: const TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (current == source) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: accent.withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        s.t('使用中', 'Active'),
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: accent,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                _desc(s, source),
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.white54,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          current == source
                              ? Icons.check_circle
                              : Icons.radio_button_unchecked,
                          size: current == source ? 22 : 20,
                          color: current == source ? accent : Colors.white24,
                        ),
                      ],
                    ),
                  ),
                ),
              _sectionLabel(context, s.t('离线地图', 'Offline maps')),
              DriveTrackCard(
                margin: const EdgeInsets.only(bottom: 12),
                padding: EdgeInsets.zero,
                onTap: () {
                  final nav = Navigator.of(context);
                  nav.pop();
                  nav.push(
                    DtPageRoute(builder: (_) => const MapResourcesPage()),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: Icon(
                          Icons.download_for_offline_outlined,
                          size: 22,
                          color: accent,
                        ),
                      ),
                      const SizedBox(width: 13),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.t('地图资源', 'Map resources'),
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              s.t(
                                '按省 / 市 / 区县下载离线矢量包，管理栅格缓存',
                                'Download offline vector packs by region; manage raster cache',
                              ),
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: Colors.white54,
                                height: 1.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: Colors.white24,
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  s.t(
                    '切源只影响在线底图；已下载的离线区域不受影响，可在「地图资源」里单独管理。',
                    'Switching affects online basemaps only; downloaded areas are managed in Map resources.',
                  ),
                  style: const TextStyle(
                    fontSize: 11,
                    color: Colors.white38,
                    height: 1.5,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String text) {
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 12,
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            text,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.white70,
              letterSpacing: 0.4,
            ),
          ),
        ],
      ),
    );
  }
}

///
/// 国内默认高德（GCJ-02，瓦片可达）；谷歌仅在用户确认网络可达时使用。
/// 写入 [mapTileSourceStore] 后各地图组件监听自动换源，无需重启。
class MapSourceSettingsRow extends StatefulWidget {
  const MapSourceSettingsRow({super.key});

  @override
  State<MapSourceSettingsRow> createState() => _MapSourceSettingsRowState();
}

class _MapSourceSettingsRowState extends State<MapSourceSettingsRow> {
  @override
  void initState() {
    super.initState();
    mapTileSourceStore.addListener(_onChanged);
    mapTileSourceStore.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    mapTileSourceStore.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final current = mapTileSourceStore.source;
    return settingsGroupRow(
      context,
      icon: Icons.map_outlined,
      title: s.t('地图源', 'Map source'),
      subtitle: current == MapTileSource.google
          ? s.t('谷歌（需网络可达）', 'Google (network permitting)')
          : s.t('高德（国内推荐）', 'AMap (China)'),
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: () {
        Navigator.of(context)
            .push(DtPageRoute(builder: (_) => const MapSourceSettingsPage()));
      },
    );
  }
}

/// v1.5.8 设置首页重新设计：按「驾驶 / 设备 / 外观 / 记录 / 调试」分组，
/// 每组一张圆角卡，组内行用细分隔线，不再一长串同权重入口。
///
/// - 入口行：图标底色块 + 标题/副标题 + chevron，整行可点；
/// - 开关行：同版式，右侧直接给开关，不再混用 Card + SwitchListTile；
/// - 调试分组只在本机自用版出现（回调为空时整组不渲染）。
class SettingsHomePage extends StatelessWidget {
  final VoidCallback onOpenPermission;
  final VoidCallback onOpenTheme;
  final VoidCallback onOpenVoice;
  final VoidCallback onOpenTrack;
  final VoidCallback onOpenLocation;
  // v0.1.9 传感器校准入口：可选回调，未传时不显示该入口。
  final VoidCallback? onOpenSensorCalibration;
  final VoidCallback onOpenMapImport;
  // v0.1.7 油耗费用入口：可选回调，未传时不显示该入口（不破坏旧调用方）。
  final VoidCallback? onOpenFuel;
  // v1.2.0 车辆档案入口：可选回调，未传时不显示该入口。
  final VoidCallback? onOpenVehicle;

  /// 当前默认车辆：已添加车辆时车库行直接显示它的信息。
  final VehicleProfile? currentVehicle;
  final bool countdownVibration;
  final ValueChanged<bool> onCountdownVibrationChanged;
  // v0.1.8：记录时保持屏幕常亮 / 记录地图 3D 透视（可选参数，
  // 旧调用方不传时默认开启，不破坏旧调用）。
  final bool keepScreenOn;
  final ValueChanged<bool>? onKeepScreenOnChanged;
  final bool recordingMap3d;
  final ValueChanged<bool>? onRecordingMap3dChanged;

  /// 持续行驶 30–60 秒后通知栏提示开始（默认关闭）。
  final bool autoStartPrompt;
  final ValueChanged<bool>? onAutoStartPromptChanged;
  final bool videoRecording;
  final ValueChanged<bool> onVideoRecordingChanged;
  final bool trimPrivacy;
  final ValueChanged<bool> onTrimPrivacyChanged;

  /// v1.6.1：导出崩溃日志（Dart + 原生合并）。null = 不渲染该入口。
  final VoidCallback? onExportCrashLog;

  /// 赛道投稿审核（运营/自用版入口）。null = 不渲染该入口。
  final VoidCallback? onOpenTrackReview;

  const SettingsHomePage({
    super.key,
    required this.onOpenPermission,
    required this.onOpenTheme,
    required this.onOpenVoice,
    required this.onOpenTrack,
    required this.onOpenLocation,
    this.onOpenSensorCalibration,
    required this.onOpenMapImport,
    this.onOpenFuel,
    this.onOpenVehicle,
    this.currentVehicle,
    required this.countdownVibration,
    required this.onCountdownVibrationChanged,
    this.keepScreenOn = true,
    this.onKeepScreenOnChanged,
    this.recordingMap3d = true,
    this.onRecordingMap3dChanged,
    this.autoStartPrompt = false,
    this.onAutoStartPromptChanged,
    required this.videoRecording,
    required this.onVideoRecordingChanged,
    required this.trimPrivacy,
    required this.onTrimPrivacyChanged,
    this.onExportCrashLog,
    this.onOpenTrackReview,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final accent = Theme.of(context).colorScheme.primary;

    Widget row({
      required IconData icon,
      required String title,
      String? subtitle,
      VoidCallback? onTap,
      Widget? trailing,
    }) {
      return settingsGroupRow(
        context,
        icon: icon,
        title: title,
        subtitle: subtitle,
        onTap: onTap,
        trailing: trailing,
      );
    }

    Widget switchRow({
      required IconData icon,
      required String title,
      String? subtitle,
      required bool value,
      required ValueChanged<bool>? onChanged,
    }) {
      return row(
        icon: icon,
        title: title,
        subtitle: subtitle,
        trailing: Switch(value: value, onChanged: onChanged),
      );
    }

    Widget group(String title, List<Widget> children) {
      // 去掉每组外框：分组标题 + 行内细分割线即可建立层级，
      // 页面更透气，长列表也不会变成一串重复卡片。
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 22, 18, 10),
            child: Row(
              children: [
                Container(
                  width: 3,
                  height: 12,
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.white70,
                    letterSpacing: 0.4,
                  ),
                ),
              ],
            ),
          ),
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              const Divider(
                height: 1,
                thickness: 1,
                indent: 52,
                endIndent: 18,
                color: Color(0x14FFFFFF),
              ),
            children[i],
          ],
        ],
      );
    }

    final driveRows = <Widget>[
      row(
        icon: Icons.flag,
        title: s.t('赛道模式设置', 'Track mode'),
        subtitle: s.t('圈速判定、分段、Delta、最佳圈提醒', 'Laps, sectors, delta'),
        onTap: onOpenTrack,
      ),
      if (onOpenSensorCalibration != null)
        row(
          icon: Icons.sensors,
          title: s.t('传感器校准', 'Sensor calibration'),
          subtitle: s.t('静置校零、车头标定、罗盘提示', 'Level, heading, compass'),
          onTap: onOpenSensorCalibration!,
        ),
      if (onOpenVehicle != null)
        row(
          icon: Icons.directions_car,
          title: s.t('我的车库', 'My garage'),
          subtitle: () {
            final v = currentVehicle;
            if (v == null) {
              return s.t('车辆、油耗与加油记录', 'Vehicles, fuel and logs');
            }
            final parts = [v.brand, v.model]
                .where((e) => e != null && e.trim().isNotEmpty)
                .map((e) => e!.trim())
                .toList();
            final name = parts.isNotEmpty ? parts.join(' ') : v.name;
            final mode = v.mode == VehicleMode.moto
                ? s.t('摩托', 'Moto')
                : s.t('汽车', 'Car');
            return name.isEmpty ? mode : '$name · $mode';
          }(),
          onTap: onOpenVehicle!,
        ),
      if (onOpenFuel != null)
        row(
          icon: Icons.local_gas_station,
          title: s.t('油耗费用', 'Fuel cost'),
          subtitle: s.t('百公里油耗与油价，行程自动估算', 'Consumption and price'),
          onTap: onOpenFuel!,
        ),
    ];

    final deviceRows = <Widget>[
      row(
        icon: Icons.verified_user,
        title: s.t('权限检查', 'Permissions'),
        subtitle: s.t('补齐授权或去系统设置取消授权', 'Grant access or open system settings'),
        onTap: onOpenPermission,
      ),
      row(
        icon: Icons.satellite_alt,
        title: s.t('定位', 'Location'),
        subtitle: s.t('直连卫星模式、卫星数', 'GNSS-only mode, satellite count'),
        onTap: onOpenLocation,
      ),
      row(
        icon: Icons.map,
        title: s.t('地图资源导入', 'Map import'),
        subtitle: s.t(
          '离线瓦片包、GeoJSON/KML 叠加、底图样式',
          'Offline tiles and overlays',
        ),
        onTap: onOpenMapImport,
      ),
      // v1.8.3：国内网络下地图源优先高德，谷歌为可选。
      const MapSourceSettingsRow(),
    ];

    final lookRows = <Widget>[
      row(
        icon: Icons.palette,
        title: s.t('主题设置', 'Theme'),
        subtitle: s.t('全局黑色、F1 车队近似色、自定义颜色', 'Black UI, accent color'),
        onTap: onOpenTheme,
      ),
      row(
        icon: Icons.record_voice_over,
        title: s.t('语音设置', 'Voice'),
        subtitle: s.t('播报开关、语速、音调、播报项', 'Speech, rate, pitch'),
        onTap: onOpenVoice,
      ),
    ];

    final recordRows = <Widget>[
      if (onKeepScreenOnChanged != null)
        switchRow(
          icon: Icons.brightness_high,
          title: s.t('记录时保持屏幕常亮', 'Keep screen on while recording'),
          subtitle: s.t(
            '记录开始自动开启，结束自动关闭',
            'On when recording starts, off when it ends',
          ),
          value: keepScreenOn,
          onChanged: onKeepScreenOnChanged,
        ),
      if (onRecordingMap3dChanged != null)
        switchRow(
          icon: Icons.threed_rotation,
          title: s.t('记录地图 3D 透视', '3D recording map'),
          subtitle: s.t(
            '关闭为 2D 俯视，非真实建筑/路网',
            'Off is a flat view, not real buildings',
          ),
          value: recordingMap3d,
          onChanged: onRecordingMap3dChanged,
        ),
      if (onAutoStartPromptChanged != null)
        switchRow(
          icon: Icons.notifications_active_outlined,
          title: s.t('持续行驶后提示开始', 'Suggest recording after driving'),
          subtitle: s.t(
            '默认关闭；连续行驶 45 秒后在通知栏提示，误判多时可关掉',
            'Off by default; prompts after 45 s of continuous driving',
          ),
          value: autoStartPrompt,
          onChanged: onAutoStartPromptChanged,
        ),
      switchRow(
        icon: Icons.videocam,
        title: s.t('同步视频录制（App 内停用）', 'In-app video (off)'),
        subtitle: s.t('关闭后不再调用相机与麦克风', 'Off: no camera or microphone'),
        value: videoRecording,
        onChanged: onVideoRecordingChanged,
      ),
      switchRow(
        icon: Icons.vibration,
        title: s.t('倒计时震动提醒', 'Countdown vibration'),
        subtitle: s.t(
          '3-2-1 每秒短震，GO 时长震',
          'Short buzz each count, long buzz on GO',
        ),
        value: countdownVibration,
        onChanged: onCountdownVibrationChanged,
      ),
      switchRow(
        icon: Icons.location_off,
        title: s.t('分享轨迹截掉首尾', 'Trim ends when sharing'),
        subtitle: s.t('不暴露具体住址', 'Hides your home address'),
        value: trimPrivacy,
        onChanged: onTrimPrivacyChanged,
      ),
    ];

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        leading: GlassButton.back(onPressed: () => Navigator.pop(context)),
        title: Text(s.t('设置', 'Settings')),
      ),
      body: ListView(
        padding: withAppBarTopInset(context, const EdgeInsets.only(bottom: 28)),
        children: [
          const SizedBox(height: 8),
          group(s.t('通用', 'General'), [
            settingsGroupRow(
              context,
              icon: Icons.translate,
              title: s.t('语言', 'Language'),
              subtitle: LocaleScope.of(context).lang == AppLang.zh
                  ? '中文'
                  : 'English',
              onTap: () => Navigator.of(
                context,
              ).push(DtPageRoute(builder: (_) => const LanguageSettingsPage())),
            ),
            const AccountSettingsRow(),
          ]),
          group(s.t('驾驶与赛道', 'Driving & track'), driveRows),
          group(s.t('设备与地图', 'Devices & maps'), deviceRows),
          group(s.t('外观与语音', 'Look & voice'), lookRows),
          group(s.t('记录偏好', 'Recording'), recordRows),
          if (onExportCrashLog != null || onOpenTrackReview != null)
            group(s.t('帮助与诊断', 'Help & diagnostics'), [
              if (onOpenTrackReview != null)
                row(
                  icon: Icons.fact_check_outlined,
                  title: s.t('赛道投稿审核', 'Track submission review'),
                  subtitle: s.t(
                    '审核用户投稿的赛道，通过后按赛道资源流程发布',
                    'Review submitted tracks; approved ones follow the resource release flow',
                  ),
                  onTap: onOpenTrackReview,
                ),
              if (onExportCrashLog != null)
                row(
                  icon: Icons.bug_report,
                  title: s.t('导出崩溃日志', 'Export crash log'),
                  subtitle: s.t(
                    '闪退/异常记录（仅本机，200KB 上限，可分享给开发者）',
                    'Local crash log only (200KB cap), share with the developer',
                  ),
                  onTap: onExportCrashLog,
                ),
            ]),
        ],
      ),
    );
  }
}
