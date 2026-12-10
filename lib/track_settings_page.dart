import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'native.dart';
import 'track_timing.dart';
import 'voice_service.dart';

/// 赛道模式设置子页 + 设置模型。
///
/// 持久化：本页自己读写 Native.getFilesDir() 下的 `track_settings.json`
/// （见 [TrackSettingsStore]），键名见 [TrackSettings.toJson]。
/// 总协调不需要另起存储，也不要把同一份设置再抄进 profile.json。
/// 计时逻辑接线（本文件不改 track_timing.dart，见文件末尾接线说明）：
/// 构造 LapTimer 时从本设置取值，不要用 LapTimer 的默认值硬编码两份。

/// 分段方式：前后半圈会忽略包分段点；赛道包分段使用实际 S1/S2 点，
/// 包未设点时回落前后半圈。默认使用赛道包分段。
enum TrackSectorMode { halves, threeSegment }

extension TrackSectorModeLabel on TrackSectorMode {
  String get key => name;
  String get label => switch (this) {
    TrackSectorMode.halves => '前后半圈',
    TrackSectorMode.threeSegment => '三段示意',
  };
  static TrackSectorMode fromKey(String? k) =>
      TrackSectorMode.values.firstWhere(
        (e) => e.name == k,
        orElse: () => TrackSectorMode.threeSegment,
      );
}

/// 圈速语音策略。关闭时也不播发车与分段语音；震动策略独立。
enum TrackLapVoiceMode { everyLap, bestOnly, off }

/// 直播 Delta 参照。指定圈号指本节同圈号的计入圈，尚未出现时显示占位。
enum TrackDeltaReference { sessionBest, trackBest, lapNumber }

enum TrackSessionGoalType { none, laps, duration }

/// 记录页布局倾向；横屏的临时全图按钮仍保留，不是第二份持久化开关。
enum TrackLiveLayout { mapFirst, dataFirst }

T _enumFromName<T extends Enum>(List<T> values, String? key, T fallback) =>
    values.firstWhere((e) => e.name == key, orElse: () => fallback);

/// 解析目标圈速 mm:ss.mmm。格式错误、秒数超界均返回 null，不猜用户输入。
int? parseTargetLapMs(String input) {
  final m = RegExp(r'^(\d{1,3}):([0-5]\d)\.(\d{3})$').firstMatch(input.trim());
  if (m == null) return null;
  return int.parse(m.group(1)!) * 60000 +
      int.parse(m.group(2)!) * 1000 +
      int.parse(m.group(3)!);
}

typedef TrackSessionGoalProgress = ({
  int completedLaps,
  int? targetLaps,
  int? remainingMs,
  bool reminderDue,
});

/// 本节目标进度与最后提醒。提醒只负责“到期”判定，调用方须每节只消费一次。
TrackSessionGoalProgress trackSessionGoalProgress(
  TrackSettings settings, {
  required int completedLaps,
  required int elapsedMs,
}) {
  switch (settings.sessionGoalType) {
    case TrackSessionGoalType.none:
      return (
        completedLaps: completedLaps,
        targetLaps: null,
        remainingMs: null,
        reminderDue: false,
      );
    case TrackSessionGoalType.laps:
      final remaining = settings.sessionGoalLaps - completedLaps;
      return (
        completedLaps: completedLaps,
        targetLaps: settings.sessionGoalLaps,
        remainingMs: null,
        reminderDue: remaining == 1,
      );
    case TrackSessionGoalType.duration:
      final remaining = settings.sessionGoalMinutes * 60000 - elapsedMs;
      return (
        completedLaps: completedLaps,
        targetLaps: null,
        remainingMs: remaining,
        reminderDue: remaining > 0 && remaining <= 60000,
      );
  }
}

class TrackColorSchemes {
  static const Map<String, (String, Color)> presets = {
    'red': ('红色', Color(0xFFE53935)),
    'blue': ('蓝色', Color(0xFF1E88E5)),
    'green': ('绿色', Color(0xFF43A047)),
    'amber': ('琥珀', Color(0xFFFB8C00)),
    'purple': ('紫色', Color(0xFF8E24AA)),
  };
  static Color colorOf(String key) =>
      presets[key]?.$2 ?? const Color(0xFFE53935);
  static String nameOf(String key) => presets[key]?.$1 ?? '红色';
}

class TrackSettings {
  final double crossingRadiusM;
  final int minLapSec;
  final int dwellThresholdSec;
  final double dwellSpeedMs;
  final TrackSectorMode sectorMode;
  final TrackLapVoiceMode lapVoiceMode;
  final bool sectorDeltaVoice;
  final bool bestLapVibration;
  final bool countFirstLap;
  final bool countOutLaps;
  final bool countInLaps;
  final bool showDelta;

  /// Delta 显示灵敏度（1~5，默认 3）：越高，越小的时间差也能在
  /// Delta 条上明显看出。只影响条的刻度，不改变 delta 数值本身。
  final int deltaSensitivity;
  final TrackDeltaReference deltaReference;
  final int referenceLapNumber;
  final int? targetLapMs;
  final TrackSessionGoalType sessionGoalType;
  final int sessionGoalLaps;
  final int sessionGoalMinutes;
  final bool sessionGoalReminder;
  final TrackLiveLayout liveLayout;
  final bool autoStart;
  final bool autoStop;
  final String trackColorKey;

  /// 赛道录制时开启工程师实时数据端口（自用调试，默认关闭）。
  /// 开启后仅在赛道 / 卡丁录制期间监听局域网端口（见
  /// live_telemetry_server.dart），录制结束自动关闭。
  final bool telemetryEnabled;

  /// 实时数据端口号，默认 8765。范围 1024~65535，非法值回落默认。
  final int telemetryPort;

  const TrackSettings({
    required this.crossingRadiusM,
    required this.minLapSec,
    required this.dwellThresholdSec,
    required this.dwellSpeedMs,
    required this.sectorMode,
    required this.lapVoiceMode,
    required this.sectorDeltaVoice,
    required this.bestLapVibration,
    required this.countFirstLap,
    required this.countOutLaps,
    required this.countInLaps,
    required     this.showDelta,
    this.deltaSensitivity = 3,
    required this.deltaReference,
    required this.referenceLapNumber,
    required this.targetLapMs,
    required this.sessionGoalType,
    required this.sessionGoalLaps,
    required this.sessionGoalMinutes,
    required this.sessionGoalReminder,
    required this.liveLayout,
    required this.autoStart,
    required this.autoStop,
    required this.trackColorKey,
    this.telemetryEnabled = false,
    this.telemetryPort = 8765,
  });

  static const defaults = TrackSettings(
    crossingRadiusM: 30,
    minLapSec: 30,
    dwellThresholdSec: 30,
    dwellSpeedMs: 0.5,
    sectorMode: TrackSectorMode.threeSegment,
    lapVoiceMode: TrackLapVoiceMode.everyLap,
    sectorDeltaVoice: true,
    bestLapVibration: true,
    // 首圈默认计入。出场圈由 LapTimer 的“发车圈”天然承担：
    // 第一次过线前不计时、不产生 Lap，这就是唯一的一圈出场圈。
    // 第一次过线后的第 1 个计时圈直接计入成绩，避免“前两圈都不算”。
    countFirstLap: true,
    countOutLaps: true,
    countInLaps: true,
    showDelta: true,
    deltaSensitivity: 3,
    deltaReference: TrackDeltaReference.sessionBest,
    referenceLapNumber: 1,
    targetLapMs: null,
    sessionGoalType: TrackSessionGoalType.none,
    sessionGoalLaps: 10,
    sessionGoalMinutes: 20,
    sessionGoalReminder: true,
    liveLayout: TrackLiveLayout.mapFirst,
    autoStart: false,
    autoStop: false,
    trackColorKey: 'red',
    telemetryEnabled: false,
    telemetryPort: 8765,
  );

  TrackSettings copyWith({
    double? crossingRadiusM,
    int? minLapSec,
    int? dwellThresholdSec,
    double? dwellSpeedMs,
    TrackSectorMode? sectorMode,
    TrackLapVoiceMode? lapVoiceMode,
    bool? sectorDeltaVoice,
    bool? bestLapVibration,
    bool? countFirstLap,
    bool? countOutLaps,
    bool? countInLaps,
    bool? showDelta,
    int? deltaSensitivity,
    TrackDeltaReference? deltaReference,
    int? referenceLapNumber,
    int? targetLapMs,
    bool clearTargetLap = false,
    TrackSessionGoalType? sessionGoalType,
    int? sessionGoalLaps,
    int? sessionGoalMinutes,
    bool? sessionGoalReminder,
    TrackLiveLayout? liveLayout,
    bool? autoStart,
    bool? autoStop,
    String? trackColorKey,
    bool? telemetryEnabled,
    int? telemetryPort,
  }) => TrackSettings(
    crossingRadiusM: (crossingRadiusM ?? this.crossingRadiusM).clamp(
      10.0,
      100.0,
    ),
    minLapSec: (minLapSec ?? this.minLapSec).clamp(10, 120),
    dwellThresholdSec: (dwellThresholdSec ?? this.dwellThresholdSec).clamp(
      10,
      120,
    ),
    dwellSpeedMs: (dwellSpeedMs ?? this.dwellSpeedMs).clamp(0.3, 2.0),
    sectorMode: sectorMode ?? this.sectorMode,
    lapVoiceMode: lapVoiceMode ?? this.lapVoiceMode,
    sectorDeltaVoice: sectorDeltaVoice ?? this.sectorDeltaVoice,
    bestLapVibration: bestLapVibration ?? this.bestLapVibration,
    countFirstLap: countFirstLap ?? this.countFirstLap,
    countOutLaps: countOutLaps ?? this.countOutLaps,
    countInLaps: countInLaps ?? this.countInLaps,
    showDelta: showDelta ?? this.showDelta,
    deltaSensitivity: (deltaSensitivity ?? this.deltaSensitivity).clamp(1, 5),
    deltaReference: deltaReference ?? this.deltaReference,
    referenceLapNumber: (referenceLapNumber ?? this.referenceLapNumber).clamp(
      1,
      99,
    ),
    targetLapMs: clearTargetLap ? null : (targetLapMs ?? this.targetLapMs),
    sessionGoalType: sessionGoalType ?? this.sessionGoalType,
    sessionGoalLaps: (sessionGoalLaps ?? this.sessionGoalLaps).clamp(2, 999),
    sessionGoalMinutes: (sessionGoalMinutes ?? this.sessionGoalMinutes).clamp(
      5,
      480,
    ),
    sessionGoalReminder: sessionGoalReminder ?? this.sessionGoalReminder,
    liveLayout: liveLayout ?? this.liveLayout,
    autoStart: autoStart ?? this.autoStart,
    autoStop: autoStop ?? this.autoStop,
    trackColorKey: trackColorKey ?? this.trackColorKey,
    telemetryEnabled: telemetryEnabled ?? this.telemetryEnabled,
    telemetryPort: _snapTelemetryPort(telemetryPort ?? this.telemetryPort),
  );

  Map<String, dynamic> toJson() => {
    // 设置版本：v3 起“首圈计入”默认开启（仅发车圈算出场圈）。
    // v2 曾把首圈默认关闭，与 LapTimer 自带发车圈叠加成“两圈出场圈”，
    // 升级到 v3 后统一按新默认处理，除非用户在 v3 里显式关掉。
    'v': 3,
    'crossing_radius_m': crossingRadiusM,
    'min_lap_sec': minLapSec,
    'dwell_threshold_sec': dwellThresholdSec,
    'dwell_speed_ms': dwellSpeedMs,
    'sector_mode': sectorMode.key,
    'lap_voice_mode': lapVoiceMode.name,
    'sector_delta_voice': sectorDeltaVoice,
    'best_lap_vibration': bestLapVibration,
    'count_first_lap': countFirstLap,
    'count_out_laps': countOutLaps,
    'count_in_laps': countInLaps,
    'show_delta': showDelta,
    'delta_sensitivity': deltaSensitivity,
    'delta_reference': deltaReference.name,
    'reference_lap_number': referenceLapNumber,
    'target_lap_ms': targetLapMs,
    'session_goal_type': sessionGoalType.name,
    'session_goal_laps': sessionGoalLaps,
    'session_goal_minutes': sessionGoalMinutes,
    'session_goal_reminder': sessionGoalReminder,
    'live_layout': liveLayout.name,
    'auto_start': autoStart,
    'auto_stop': autoStop,
    'track_color': trackColorKey,
    'telemetry_enabled': telemetryEnabled,
    'telemetry_port': telemetryPort,
  };

  /// 端口只认 1024~65535（1024 以下是系统保留端口），非法值回落默认。
  static int _snapTelemetryPort(int v) {
    if (v < 1024 || v > 65535) return 8765;
    return v;
  }

  static TrackSettings fromJson(Map<String, dynamic> j) => TrackSettings(
    crossingRadiusM: ((j['crossing_radius_m'] as num?)?.toDouble() ?? 30).clamp(
      10.0,
      100.0,
    ),
    minLapSec: ((j['min_lap_sec'] as num?)?.toInt() ?? 30).clamp(10, 120),
    dwellThresholdSec: ((j['dwell_threshold_sec'] as num?)?.toInt() ?? 30)
        .clamp(10, 120),
    dwellSpeedMs: ((j['dwell_speed_ms'] as num?)?.toDouble() ?? 0.5).clamp(
      0.3,
      2.0,
    ),
    sectorMode: TrackSectorModeLabel.fromKey(j['sector_mode'] as String?),
    lapVoiceMode: j['lap_voice_mode'] != null
        ? _enumFromName(
            TrackLapVoiceMode.values,
            j['lap_voice_mode'] as String?,
            TrackLapVoiceMode.everyLap,
          )
        : ((j['best_lap_voice'] as bool?) ?? true
              ? TrackLapVoiceMode.everyLap
              : TrackLapVoiceMode.off),
    sectorDeltaVoice: (j['sector_delta_voice'] as bool?) ?? true,
    bestLapVibration: (j['best_lap_vibration'] as bool?) ?? true,
    // v3 之前的文件里 count_first_lap=false 是旧默认值，不代表用户显式
    // 选择关闭；统一迁移到新默认 true（只留发车圈做出场圈）。
    // v3 文件尊重用户显式设置，缺省时才回落 true。
    countFirstLap: (j['v'] as int?) == 3
        ? ((j['count_first_lap'] as bool?) ?? true)
        : true,
    countOutLaps: (j['count_out_laps'] as bool?) ?? true,
    countInLaps: (j['count_in_laps'] as bool?) ?? true,
    showDelta: (j['show_delta'] as bool?) ?? true,
    deltaSensitivity: ((j['delta_sensitivity'] as num?)?.toInt() ?? 3).clamp(
      1,
      5,
    ),
    deltaReference: _enumFromName(
      TrackDeltaReference.values,
      j['delta_reference'] as String?,
      TrackDeltaReference.sessionBest,
    ),
    referenceLapNumber: ((j['reference_lap_number'] as num?)?.toInt() ?? 1)
        .clamp(1, 99),
    targetLapMs: (j['target_lap_ms'] as num?)?.toInt(),
    sessionGoalType: _enumFromName(
      TrackSessionGoalType.values,
      j['session_goal_type'] as String?,
      TrackSessionGoalType.none,
    ),
    sessionGoalLaps: ((j['session_goal_laps'] as num?)?.toInt() ?? 10).clamp(
      2,
      999,
    ),
    sessionGoalMinutes: ((j['session_goal_minutes'] as num?)?.toInt() ?? 20)
        .clamp(5, 480),
    sessionGoalReminder: (j['session_goal_reminder'] as bool?) ?? true,
    liveLayout: _enumFromName(
      TrackLiveLayout.values,
      j['live_layout'] as String?,
      TrackLiveLayout.mapFirst,
    ),
    autoStart: (j['auto_start'] as bool?) ?? false,
    autoStop: (j['auto_stop'] as bool?) ?? false,
    trackColorKey: (j['track_color'] as String?) ?? 'red',
    telemetryEnabled: (j['telemetry_enabled'] as bool?) ?? false,
    telemetryPort: _snapTelemetryPort(
      (j['telemetry_port'] as num?)?.toInt() ?? 8765,
    ),
  );

  ({
    double crossingRadiusM,
    int minLapMs,
    int dwellThresholdMs,
    double dwellSpeedMs,
    bool countFirstLap,
    bool countOutLaps,
    bool countInLaps,
  })
  get lapTimerArgs => (
    crossingRadiusM: crossingRadiusM,
    minLapMs: minLapSec * 1000,
    dwellThresholdMs: dwellThresholdSec * 1000,
    dwellSpeedMs: dwellSpeedMs,
    countFirstLap: countFirstLap,
    countOutLaps: countOutLaps,
    countInLaps: countInLaps,
  );

  Color get trackColor => TrackColorSchemes.colorOf(trackColorKey);
}

/// 本机存储：Native.getFilesDir() 下的 track_settings.json。
class TrackSettingsStore {
  static const String fileName = 'track_settings.json';

  static Future<TrackSettings> load() async {
    try {
      final dir = await Native.getFilesDir();
      final f = File('$dir/$fileName');
      if (!await f.exists()) return TrackSettings.defaults;
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return TrackSettings.fromJson(j);
    } catch (_) {
      return TrackSettings.defaults;
    }
  }

  static Future<void> save(TrackSettings s) async {
    try {
      final dir = await Native.getFilesDir();
      await File('$dir/$fileName').writeAsString(jsonEncode(s.toJson()));
    } catch (_) {
      // 写盘失败不阻塞界面；本次会话内设置仍生效。
    }
  }
}

/// 最佳圈提醒触发器（总协调在检测到新最快圈时调这个，不要自己拼语音文案）。
/// - 语音：lapVoiceMode 非 off 且 VoiceService 总开关开启时，
///   走 voice.announceLap(isBest: true)；
/// - 震动：settings.bestLapVibration 为 true 时 HapticFeedback 一次。
/// 两个开关都关时什么都不做。
class BestLapNotifier {
  static Future<void> notifyBestLap({
    required TrackSettings settings,
    required VoiceService voice,
    required Lap lap,
  }) async {
    if (settings.lapVoiceMode != TrackLapVoiceMode.off) {
      await voice.announceLap(
        lapNumber: lap.number,
        lapMs: lap.durationMs,
        isBest: true,
      );
    }
    if (settings.bestLapVibration) {
      HapticFeedback.mediumImpact();
    }
  }
}

class TrackSettingsPage extends StatefulWidget {
  /// 初始值：不传时本页从 [TrackSettingsStore] 加载；
  /// 传了则以它为起点，之后每次改动仍会写回 Store（单一存储源）。
  final TrackSettings? initial;

  /// 改动回调：总协调可在此把新设置同步给正在跑的 LapTimer
  /// （LapTimer 构造后阈值不可改，需用新阈值重建计时器，见文末接线说明）。
  final ValueChanged<TrackSettings>? onChanged;

  /// IMU 标定入口回调：总协调传推传感器校准页的跳转（main.dart 的
  /// _openSensorCalibration，需 Recorder）。不传时入口只显示提示。
  final VoidCallback? onOpenSensorCalibration;

  /// 已选赛道包的分段点编辑入口；null 表示尚未选包，按钮会明确禁用。
  final VoidCallback? onOpenSectorEditor;
  final String? sectorEditorTrackName;

  /// 用户赛道投稿入口（我的投稿 / 审核）；null 时不显示。
  final VoidCallback? onOpenSubmissions;

  const TrackSettingsPage({
    super.key,
    this.initial,
    this.onChanged,
    this.onOpenSensorCalibration,
    this.onOpenSectorEditor,
    this.sectorEditorTrackName,
    this.onOpenSubmissions,
  });

  @override
  State<TrackSettingsPage> createState() => _TrackSettingsPageState();
}

class _TrackSettingsPageState extends State<TrackSettingsPage> {
  TrackSettings _s = TrackSettings.defaults;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    if (widget.initial != null) {
      _s = widget.initial!;
      _loaded = true;
    } else {
      TrackSettingsStore.load().then((v) {
        if (!mounted) return;
        setState(() {
          _s = v;
          _loaded = true;
        });
      });
    }
  }

  Future<void> _apply(TrackSettings next) async {
    setState(() => _s = next);
    widget.onChanged?.call(next);
    await TrackSettingsStore.save(next);
  }

  Future<void> _editTargetLap() async {
    final s = S.of(context);
    final controller = TextEditingController(
      text: _s.targetLapMs == null
          ? ''
          : LapTimer.formatLapTime(_s.targetLapMs),
    );
    var invalid = false;
    int? parsed;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(s.t('设置目标圈速', 'Set target lap time')),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.datetime,
            decoration: InputDecoration(
              hintText: '01:30.000',
              labelText: 'mm:ss.mmm',
              errorText: invalid
                  ? s.t(
                      '请输入有效时间，秒为 00–59，毫秒为三位',
                      'Use a valid time: seconds 00–59 and three millisecond digits',
                    )
                  : null,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.t('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () {
                parsed = parseTargetLapMs(controller.text);
                if (parsed == null || parsed! <= 0) {
                  setDialogState(() => invalid = true);
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: Text(s.t('确定', 'OK')),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true && parsed != null) {
      await _apply(_s.copyWith(targetLapMs: parsed));
    }
    controller.dispose();
  }

  /// 端口号编辑：只接受 1024~65535，非法输入不写盘、原样保留旧值。
  Future<void> _editTelemetryPort() async {
    final s = S.of(context);
    final ctrl = TextEditingController(text: '${_s.telemetryPort}');
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('实时数据端口', 'Live data port')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            hintText: s.t(
              '1024 ~ 65535，默认 8765',
              '1024–65535, default 8765',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(ctx, int.tryParse(ctrl.text.trim())),
            child: Text(s.t('保存', 'Save')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (v == null) return;
    if (v < 1024 || v > 65535) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              s.t(
                '端口需在 1024~65535 之间',
                'Port must be between 1024 and 65535',
              ),
            ),
          ),
        );
      }
      return;
    }
    await _apply(_s.copyWith(telemetryPort: v));
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(s.t('赛道模式设置', 'Track mode'))),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: withAppBarTopInset(context, const EdgeInsets.all(16)),
              children: [
                _section(s.t('圈速判定', 'Lap detection')),
                ListTile(
                  title: Text(s.t('起终点判定半径', 'Start/finish radius')),
                  subtitle: Text(
                    s.t(
                      '${_s.crossingRadiusM.round()} 米（默认 30 米；越大越不易漏判，也越易误触发）',
                      '${_s.crossingRadiusM.round()} m (default 30 m; larger is less likely to miss a lap but easier to trigger falsely)',
                    ),
                  ),
                ),
                Slider(
                  value: _s.crossingRadiusM,
                  min: 10,
                  max: 100,
                  divisions: 18,
                  label: s.t(
                    '${_s.crossingRadiusM.round()} 米',
                    '${_s.crossingRadiusM.round()} m',
                  ),
                  onChanged: (v) => _apply(_s.copyWith(crossingRadiusM: v)),
                ),
                ListTile(
                  title: Text(s.t('最短圈时长', 'Minimum lap time')),
                  subtitle: Text(
                    s.t(
                      '${_s.minLapSec} 秒（10–120 秒，默认 30 秒；更短的重复过线不计圈）',
                      '${_s.minLapSec} s (10–120 s, default 30 s; shorter repeat crossings are ignored)',
                    ),
                  ),
                ),
                Slider(
                  value: _s.minLapSec.toDouble(),
                  min: 10,
                  max: 120,
                  divisions: 22,
                  label: s.t('${_s.minLapSec} 秒', '${_s.minLapSec} s'),
                  onChanged: (v) => _apply(_s.copyWith(minLapSec: v.round())),
                ),
                _section(s.t('停车暂停', 'Stopped pause')),
                ListTile(
                  title: Text(s.t('停车持续时长', 'Stop duration')),
                  subtitle: Text(
                    s.t(
                      '${_s.dwellThresholdSec} 秒（默认 30 秒；低于阈值满此时长暂停计时，本圈不计）',
                      '${_s.dwellThresholdSec} s (default 30 s; timing pauses after this long below the threshold and the lap is not counted)',
                    ),
                  ),
                ),
                Slider(
                  value: _s.dwellThresholdSec.toDouble(),
                  min: 10,
                  max: 120,
                  divisions: 22,
                  label: s.t(
                    '${_s.dwellThresholdSec} 秒',
                    '${_s.dwellThresholdSec} s',
                  ),
                  onChanged: (v) =>
                      _apply(_s.copyWith(dwellThresholdSec: v.round())),
                ),
                ListTile(
                  title: Text(s.t('停车速度阈值', 'Stop speed threshold')),
                  subtitle: Text(
                    s.t(
                      '${_s.dwellSpeedMs.toStringAsFixed(1)} m/s（默认 0.5 m/s）',
                      '${_s.dwellSpeedMs.toStringAsFixed(1)} m/s (default 0.5 m/s)',
                    ),
                  ),
                ),
                Slider(
                  value: _s.dwellSpeedMs,
                  min: 0.3,
                  max: 2.0,
                  divisions: 17,
                  label: '${_s.dwellSpeedMs.toStringAsFixed(1)} m/s',
                  onChanged: (v) => _apply(_s.copyWith(dwellSpeedMs: v)),
                ),
                _section(s.t('分段模式', 'Sector mode')),
                RadioGroup<TrackSectorMode>(
                  groupValue: _s.sectorMode,
                  onChanged: (v) =>
                      v == null ? null : _apply(_s.copyWith(sectorMode: v)),
                  child: Column(
                    children: [
                      RadioListTile<TrackSectorMode>(
                        title: Text(s.t('前后半圈', 'Halves')),
                        subtitle: Text(
                          s.t(
                            '忽略包分段点，按圈时长中点切两段',
                            'Ignore package points and split the lap at its midpoint',
                          ),
                        ),
                        value: TrackSectorMode.halves,
                      ),
                      RadioListTile<TrackSectorMode>(
                        title: Text(s.t('赛道包分段', 'Package sectors')),
                        subtitle: Text(
                          s.t(
                            '使用赛道包 S1/S2 实点；未设时按前后半圈显示',
                            'Use package S1/S2 points; otherwise shown as halves',
                          ),
                        ),
                        value: TrackSectorMode.threeSegment,
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: widget.onOpenSectorEditor,
                      icon: const Icon(Icons.edit_location_alt),
                      label: Text(s.t('编辑自定义分段点', 'Edit sector points')),
                    ),
                  ),
                ),
                if (widget.onOpenSubmissions != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: widget.onOpenSubmissions,
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: Text(s.t('我的赛道投稿', 'My track submissions')),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                  child: Text(
                    widget.onOpenSectorEditor == null
                        ? s.t(
                            '先在首页选择赛道包；支持 1–2 个分段点。',
                            'Select a track package first; 1–2 sector points are supported.',
                          )
                        : s.t(
                            '当前赛道：${widget.sectorEditorTrackName ?? ''}。使用赛道包编辑器落点、拖动、吸附并保存。',
                            'Track: ${widget.sectorEditorTrackName ?? ''}. Place, drag, snap and save in the package editor.',
                          ),
                    style: const TextStyle(color: Colors.grey, fontSize: 12),
                  ),
                ),
                _section(s.t('计时圈计入规则', 'Counted laps')),
                SwitchListTile(
                  title: Text(s.t('计入首个计时圈', 'Count the first timed lap')),
                  subtitle: Text(
                    s.t(
                      '默认开启：第一次过线前的发车圈已算出场圈（不计成绩），过线后的第一圈计入成绩；关闭则第一圈也不计',
                      'On by default: the pre-start lap is already the out lap (excluded); the first lap after the line counts. Turn off to exclude lap 1 too',
                    ),
                  ),
                  value: _s.countFirstLap,
                  onChanged: (v) => _apply(_s.copyWith(countFirstLap: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('出站圈', 'Out laps')),
                  subtitle: Text(
                    s.t(
                      '关闭后仍保留记录，但不进最佳圈和统计',
                      'Kept in history but excluded from bests and statistics',
                    ),
                  ),
                  value: _s.countOutLaps,
                  onChanged: (v) => _apply(_s.copyWith(countOutLaps: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('进站圈', 'In laps')),
                  subtitle: Text(
                    s.t(
                      '关闭后仍保留记录，但不进最佳圈和统计',
                      'Kept in history but excluded from bests and statistics',
                    ),
                  ),
                  value: _s.countInLaps,
                  onChanged: (v) => _apply(_s.copyWith(countInLaps: v)),
                ),
                _section(s.t('圈速语音', 'Lap voice')),
                RadioGroup<TrackLapVoiceMode>(
                  groupValue: _s.lapVoiceMode,
                  onChanged: (v) {
                    if (v != null) _apply(_s.copyWith(lapVoiceMode: v));
                  },
                  child: Column(
                    children: [
                      RadioListTile<TrackLapVoiceMode>(
                        title: Text(s.t('每圈播报', 'Every lap')),
                        value: TrackLapVoiceMode.everyLap,
                      ),
                      RadioListTile<TrackLapVoiceMode>(
                        title: Text(s.t('仅最佳圈', 'Best laps only')),
                        value: TrackLapVoiceMode.bestOnly,
                      ),
                      RadioListTile<TrackLapVoiceMode>(
                        title: Text(s.t('关闭圈速语音', 'Lap voice off')),
                        value: TrackLapVoiceMode.off,
                      ),
                    ],
                  ),
                ),
                SwitchListTile(
                  title: Text(s.t('分段 Delta 语音', 'Sector delta voice')),
                  subtitle: Text(
                    s.t(
                      '仅在“每圈播报”下生效；小于 0.1 秒不播',
                      'Only with “Every lap”; changes under 0.1 s stay silent',
                    ),
                  ),
                  value:
                      _s.sectorDeltaVoice &&
                      _s.lapVoiceMode == TrackLapVoiceMode.everyLap,
                  onChanged: _s.lapVoiceMode == TrackLapVoiceMode.everyLap
                      ? (v) => _apply(_s.copyWith(sectorDeltaVoice: v))
                      : null,
                ),
                _section(s.t('最佳圈震动', 'Best lap vibration')),
                SwitchListTile(
                  title: Text(s.t('震动提醒', 'Vibration alert')),
                  subtitle: Text(
                    s.t('新最快圈时震动一次', 'Vibrate once on a new best lap'),
                  ),
                  value: _s.bestLapVibration,
                  onChanged: (v) => _apply(_s.copyWith(bestLapVibration: v)),
                ),
                _section(s.t('显示', 'Display')),
                SwitchListTile(
                  title: Text(s.t('显示 Delta', 'Show delta')),
                  subtitle: Text(
                    s.t(
                      '当前圈与参照圈的差值（负值表示更快）',
                      'Difference from the reference lap (negative means faster)',
                    ),
                  ),
                  value: _s.showDelta,
                  onChanged: (v) => _apply(_s.copyWith(showDelta: v)),
                ),
                if (_s.showDelta)
                  ListTile(
                    title: Text(s.t('Delta 灵敏度', 'Delta sensitivity')),
                    subtitle: Text(
                      s.t(
                        '越高，越小的时间差也越容易在 Delta 条上看出（当前 ${_s.deltaSensitivity}/5）',
                        'Higher makes smaller time gaps visible on the delta bar (now ${_s.deltaSensitivity}/5)',
                      ),
                    ),
                    trailing: SizedBox(
                      width: 120,
                      child: Slider(
                        value: _s.deltaSensitivity.toDouble(),
                        min: 1,
                        max: 5,
                        divisions: 4,
                        label: '${_s.deltaSensitivity}',
                        onChanged: (v) =>
                            _apply(_s.copyWith(deltaSensitivity: v.round())),
                      ),
                    ),
                  ),
                RadioGroup<TrackDeltaReference>(
                  groupValue: _s.deltaReference,
                  onChanged: (v) {
                    if (v != null) _apply(_s.copyWith(deltaReference: v));
                  },
                  child: Column(
                    children: [
                      RadioListTile<TrackDeltaReference>(
                        title: Text(s.t('参照：本节最佳圈', 'Reference: session best')),
                        value: TrackDeltaReference.sessionBest,
                      ),
                      RadioListTile<TrackDeltaReference>(
                        title: Text(
                          s.t('参照：本赛道历史最佳', 'Reference: track history best'),
                        ),
                        subtitle: Text(
                          s.t(
                            '无历史计入圈时直播显示 --',
                            'Shows -- without a counted historical lap',
                          ),
                        ),
                        value: TrackDeltaReference.trackBest,
                      ),
                      RadioListTile<TrackDeltaReference>(
                        title: Text(
                          s.t('参照：本节指定圈号', 'Reference: session lap number'),
                        ),
                        value: TrackDeltaReference.lapNumber,
                      ),
                    ],
                  ),
                ),
                if (_s.deltaReference == TrackDeltaReference.lapNumber)
                  ListTile(
                    title: Text(s.t('指定圈号', 'Reference lap number')),
                    subtitle: Text(
                      s.t(
                        '第 ${_s.referenceLapNumber} 圈；尚未完成时显示 --',
                        'Lap ${_s.referenceLapNumber}; shows -- until completed',
                      ),
                    ),
                    trailing: SizedBox(
                      width: 150,
                      child: Slider(
                        value: _s.referenceLapNumber.toDouble(),
                        min: 1,
                        max: 30,
                        divisions: 29,
                        onChanged: (v) =>
                            _apply(_s.copyWith(referenceLapNumber: v.round())),
                      ),
                    ),
                  ),
                ListTile(
                  title: Text(s.t('目标圈速', 'Target lap time')),
                  subtitle: Text(
                    s.t(
                      _s.targetLapMs == null
                          ? '未设置；格式 mm:ss.mmm'
                          : '${LapTimer.formatLapTime(_s.targetLapMs)}；直播显示预测圈 / 上圈与目标的差值',
                      _s.targetLapMs == null
                          ? 'Not set; use mm:ss.mmm'
                          : '${LapTimer.formatLapTime(_s.targetLapMs)}; live delta uses prediction / last lap',
                    ),
                  ),
                  onTap: _editTargetLap,
                  trailing: _s.targetLapMs == null
                      ? const Icon(Icons.edit)
                      : IconButton(
                          tooltip: s.t('清除目标', 'Clear target'),
                          icon: const Icon(Icons.clear),
                          onPressed: () =>
                              _apply(_s.copyWith(clearTargetLap: true)),
                        ),
                ),
                _section(s.t('本节目标', 'Session goal')),
                RadioGroup<TrackSessionGoalType>(
                  groupValue: _s.sessionGoalType,
                  onChanged: (v) {
                    if (v != null) _apply(_s.copyWith(sessionGoalType: v));
                  },
                  child: Column(
                    children: [
                      RadioListTile<TrackSessionGoalType>(
                        title: Text(s.t('不限', 'No goal')),
                        value: TrackSessionGoalType.none,
                      ),
                      RadioListTile<TrackSessionGoalType>(
                        title: Text(s.t('目标圈数', 'Lap count')),
                        value: TrackSessionGoalType.laps,
                      ),
                      RadioListTile<TrackSessionGoalType>(
                        title: Text(s.t('目标时长', 'Duration')),
                        value: TrackSessionGoalType.duration,
                      ),
                    ],
                  ),
                ),
                if (_s.sessionGoalType == TrackSessionGoalType.laps) ...[
                  ListTile(
                    title: Text(
                      s.t(
                        '${_s.sessionGoalLaps} 个计入圈',
                        '${_s.sessionGoalLaps} counted laps',
                      ),
                    ),
                    subtitle: Text(
                      s.t(
                        '最后 1 圈提醒；不会自动结束记录',
                        'One-lap reminder; recording does not stop automatically',
                      ),
                    ),
                  ),
                  Slider(
                    value: _s.sessionGoalLaps.toDouble(),
                    min: 2,
                    max: 100,
                    divisions: 98,
                    onChanged: (v) =>
                        _apply(_s.copyWith(sessionGoalLaps: v.round())),
                  ),
                ],
                if (_s.sessionGoalType == TrackSessionGoalType.duration) ...[
                  ListTile(
                    title: Text(
                      s.t(
                        '${_s.sessionGoalMinutes} 分钟',
                        '${_s.sessionGoalMinutes} minutes',
                      ),
                    ),
                    subtitle: Text(
                      s.t(
                        '最后 1 分钟提醒；不会自动结束记录',
                        'One-minute reminder; recording does not stop automatically',
                      ),
                    ),
                  ),
                  Slider(
                    value: _s.sessionGoalMinutes.toDouble(),
                    min: 5,
                    max: 120,
                    divisions: 23,
                    onChanged: (v) =>
                        _apply(_s.copyWith(sessionGoalMinutes: v.round())),
                  ),
                ],
                if (_s.sessionGoalType != TrackSessionGoalType.none)
                  SwitchListTile(
                    title: Text(s.t('最后阶段提醒', 'Final-stage reminder')),
                    subtitle: Text(
                      s.t('语音与界面提示各一次', 'One voice and visual reminder'),
                    ),
                    value: _s.sessionGoalReminder,
                    onChanged: (v) =>
                        _apply(_s.copyWith(sessionGoalReminder: v)),
                  ),
                _section(s.t('直播布局', 'Live layout')),
                RadioGroup<TrackLiveLayout>(
                  groupValue: _s.liveLayout,
                  onChanged: (v) {
                    if (v != null) _apply(_s.copyWith(liveLayout: v));
                  },
                  child: Column(
                    children: [
                      RadioListTile<TrackLiveLayout>(
                        title: Text(s.t('地图优先', 'Map first')),
                        subtitle: Text(
                          s.t(
                            '竖屏地图 + 详情弹层；横屏 58% 地图',
                            'Portrait map with details sheet; 58% landscape map',
                          ),
                        ),
                        value: TrackLiveLayout.mapFirst,
                      ),
                      RadioListTile<TrackLiveLayout>(
                        title: Text(s.t('数据优先', 'Data first')),
                        subtitle: Text(
                          s.t(
                            '竖屏直接显示完整数据；横屏 58% 仪表',
                            'Full portrait data; 58% landscape instruments',
                          ),
                        ),
                        value: TrackLiveLayout.dataFirst,
                      ),
                    ],
                  ),
                ),
                _section(s.t('自动记录', 'Automatic recording')),
                SwitchListTile(
                  title: Text(s.t('起终点围栏自动开始', 'Auto-start at start/finish')),
                  subtitle: Text(
                    s.t(
                      '需已选有起终点的赛道包；新鲜且精度合格的定位在围栏内持续移动至少 1 秒才触发，默认关闭',
                      'Requires a package start/finish; fresh accurate fixes must move inside the geofence for at least 1 s. Off by default',
                    ),
                  ),
                  value: _s.autoStart,
                  onChanged: (v) => _apply(_s.copyWith(autoStart: v)),
                ),
                SwitchListTile(
                  title: Text(s.t('离开赛道自动结束', 'Auto-stop after leaving')),
                  subtitle: Text(
                    s.t(
                      '需赛道包中心线；连续 20 秒距中心线超过 200 米且持续远离才结束，回到赛道立即取消',
                      'Requires a centerline; stops only after 20 s beyond 200 m while moving away. Returning cancels',
                    ),
                  ),
                  value: _s.autoStop,
                  onChanged: (v) => _apply(_s.copyWith(autoStop: v)),
                ),
                _section(s.t('工程师实时数据端口', 'Live telemetry port')),
                SwitchListTile(
                  title: Text(s.t('赛道录制时开启', 'Enable during track recording')),
                  subtitle: Text(
                    s.t(
                      '赛道 / 卡丁录制期间在本机开放局域网端口，把 GPS、IMU、圈速实时推给电脑；录制结束自动关闭',
                      'Opens a LAN port while recording track/kart sessions and streams GPS, IMU and lap data; closes on stop',
                    ),
                  ),
                  value: _s.telemetryEnabled,
                  onChanged: (v) =>
                      _apply(_s.copyWith(telemetryEnabled: v)),
                ),
                ListTile(
                  leading: const Icon(Icons.lan),
                  title: Text(s.t('端口号', 'Port')),
                  subtitle: Text('${_s.telemetryPort}'),
                  trailing: const Icon(Icons.edit, size: 18),
                  onTap: _editTelemetryPort,
                ),
                Text(
                  s.t(
                    '用法：手机连 Wi-Fi，录制页顶部「数据端口」药丸里看访问地址；'
                        '同一 Wi-Fi 下电脑浏览器打开 http://手机IP:端口/ 即可实时查看，'
                        '也可连 ws://手机IP:端口/ws 自己接数据。无鉴权，请在可信网络里使用。',
                    'Usage: connect the phone to Wi-Fi and open the “data port” pill on the recording page for the address. '
                        'On the same Wi-Fi, open http://phone-ip:port/ in a browser, or connect to ws://phone-ip:port/ws. '
                        'No authentication; use only on trusted networks.',
                  ),
                  style: const TextStyle(
                    color: Colors.grey,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
                _section(s.t('赛道图配色', 'Track colors')),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final e in TrackColorSchemes.presets.entries)
                      ChoiceChip(
                        label: Text(s.t(e.value.$1, _trackColorNameEn(e.key))),
                        selected: _s.trackColorKey == e.key,
                        selectedColor: e.value.$2.withValues(alpha: 0.25),
                        onSelected: (_) =>
                            _apply(_s.copyWith(trackColorKey: e.key)),
                      ),
                  ],
                ),
                const SizedBox(height: 24),
                OutlinedButton(
                  onPressed: () => _apply(TrackSettings.defaults),
                  child: Text(s.t('恢复默认', 'Restore defaults')),
                ),
                const SizedBox(height: 16),
                Text(
                  s.t(
                    '判定与计时圈规则从下一趟生效；语音、显示、目标和自动控制在本次会话即时更新。',
                    'Detection and lap filters apply to the next trip; voice, display, goals and automation update now.',
                  ),
                  style: const TextStyle(color: Colors.grey),
                ),
              ],
            ),
    );
  }

  /// 赛道图配色英文名（预设中文名留在 TrackColorSchemes 里，不改）。
  String _trackColorNameEn(String key) => switch (key) {
    'red' => 'Red',
    'blue' => 'Blue',
    'green' => 'Green',
    'amber' => 'Amber',
    'purple' => 'Purple',
    _ => key,
  };

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 4),
    child: Text(
      title,
      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
    ),
  );
}

/// ---- 总协调把阈值传给计时逻辑的方法（本文件不改 track_timing.dart） ----
///
/// 赛道开始时（构造 LapTimer 的唯一位置）：
/// ```dart
/// final settings = await TrackSettingsStore.load();
/// final args = settings.lapTimerArgs;
/// final timer = LapTimer(
///   startFinish: startFinish,
///   crossingRadiusM: args.crossingRadiusM,
///   minLapMs: args.minLapMs,
///   dwellThresholdMs: args.dwellThresholdMs,
///   dwellSpeedMs: args.dwellSpeedMs,
///   countFirstLap: args.countFirstLap,
///   countOutLaps: args.countOutLaps,
///   countInLaps: args.countInLaps,
///   sectorPoints: sectorPoints, // 来自赛道页的 S1/S2 点，与本设置无关
/// );
/// ```
/// 行程中用户在设置页改了值：通过 TrackSettingsPage 的 onChanged 收到
/// 新值后，只更新“下一趟”的待用设置，不要重建正在跑的 LapTimer。
/// 新最快圈出现时（timer.bestLap 变化且 counted）调
/// BestLapNotifier.notifyBestLap(settings: settings, voice: voice, lap: best)。
/// Delta 显示：showDelta 为 false 时隐藏 timer.currentDeltaMs 一行，
/// 不改动计时逻辑本身。
///
/// ---- 外置设备与采样的口径（v1.8.5-test37 起本页不再展示该段） ----
/// - 外接 GPS / IMU 标定 / 定位输出频率统一在设备中心与设备详情维护，
///   本页只保留赛道计时相关设置与底部“恢复默认”。
/// - 自研硬件 GNSS 频率在设备详情的 FirmwareUpdateService.setGnssRate
///   中真正下发；本页不保存 sample_rate_hz 这类未生效的假设置。
