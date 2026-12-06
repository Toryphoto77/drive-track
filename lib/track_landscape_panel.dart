/// 赛道模式横屏布局（竖屏不走这里）。
///
/// 左栏只有赛道地图，右栏是唯一的仪表列。圈速列表、预测圈、
/// 理论最优、段速明细默认不放在这一列里，由调用方用底部表打开。
/// 全图模式只在地图角上留圈时 + Delta 两个胶囊，不再叠第二列仪表。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_locale.dart';
import 'gps_source_badge.dart';
import 'lean_estimator.dart';
import 'lean_gauge.dart';
import 'live_lap_timer_text.dart';
import 'track_live_g.dart';
import 'track_session_display.dart';
import 'track_timing.dart';

/// 仅赛道横屏记录时进入沉浸；切回竖屏、街道或离开记录页即恢复系统栏。
class TrackLandscapeImmersive extends StatefulWidget {
  const TrackLandscapeImmersive({
    super.key,
    required this.active,
    required this.child,
  });

  final bool active;
  final Widget child;

  @override
  State<TrackLandscapeImmersive> createState() =>
      _TrackLandscapeImmersiveState();
}

class _TrackLandscapeImmersiveState extends State<TrackLandscapeImmersive> {
  void _apply(bool active) {
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        active ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    if (widget.active) _apply(true);
  }

  @override
  void didUpdateWidget(covariant TrackLandscapeImmersive oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _apply(widget.active);
  }

  @override
  void dispose() {
    if (widget.active) _apply(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 悬浮在地图上的状态层，不参与 Column 排版，不占独立顶栏。
class TrackLandscapeStatusOverlay extends StatelessWidget {
  const TrackLandscapeStatusOverlay({
    super.key,
    required this.trackName,
    required this.gpsBadge,
  });

  final String trackName;
  final GpsSourceBadge gpsBadge;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      key: const Key('track-landscape-status-overlay'),
      left: 8,
      top: 8,
      right: 8,
      child: Row(
        children: [
          Container(
            key: const Key('track-landscape-gps-pill'),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(999)),
            child: gpsBadge,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xCC121212),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: Colors.white24),
              ),
              child: Text(
                trackName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 左 58% 地图 / 右 42% 仪表。全图时只留地图和角标。
class TrackLandscapeSplit extends StatelessWidget {
  const TrackLandscapeSplit({
    super.key,
    required this.map,
    required this.instruments,
    this.fullMap = false,
    this.mapOverlay,
    this.fullMapOverlay,
    this.mapFlex = 58,
    this.instrumentsFlex = 42,
  });

  final Widget map;
  final Widget instruments;
  final bool fullMap;
  final Widget? mapOverlay;
  final Widget? fullMapOverlay;
  final int mapFlex;
  final int instrumentsFlex;

  @override
  Widget build(BuildContext context) {
    final layeredMap = Stack(
      fit: StackFit.expand,
      children: [map, if (mapOverlay != null) mapOverlay!],
    );
    if (fullMap) {
      return Stack(
        fit: StackFit.expand,
        children: [layeredMap, if (fullMapOverlay != null) fullMapOverlay!],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: mapFlex, child: layeredMap),
        Expanded(flex: instrumentsFlex, child: instruments),
      ],
    );
  }
}

/// 横屏赛道唯一仪表列。顺序固定：圈时、Delta、分段、速度、
/// 横向 G + 倾角、暂停条（仅暂停时）、本节页脚。
class TrackLandscapeInstruments extends StatefulWidget {
  const TrackLandscapeInstruments({
    super.key,
    required this.currentLapNumber,
    required this.currentLapMs,
    required this.timerPaused,
    required this.timerLive,
    required this.liveDeltaMs,
    required this.showDelta,
    required this.sectorLabels,
    required this.sectorTimesMs,
    required this.sectorDeltasMs,
    required this.speedKmh,
    required this.speedColor,
    required this.latG,
    required this.longG,
    this.peakLat,
    this.peakLong,
    this.gCalibrated = true,
    required this.leanDeg,
    required this.leanQuality,
    required this.leanCalibrated,
    this.pitchDeg = 0,
    this.showLean = true,
    required this.autoPaused,
    required this.distanceKm,
    required this.elapsedLabel,
    this.liveInfo = '',
    this.onOpenDetails,
    this.onToggleFullMap,
  });

  final int currentLapNumber;
  final int? currentLapMs;
  final bool timerPaused;
  final bool timerLive;
  final int? liveDeltaMs;
  final bool showDelta;
  final List<String> sectorLabels;
  final List<int> sectorTimesMs;
  final List<int?> sectorDeltasMs;
  final double speedKmh;
  final Color speedColor;
  final double latG;
  final double longG;
  final double? peakLat;
  final double? peakLong;
  final bool gCalibrated;
  final double leanDeg;
  final LeanQuality leanQuality;
  final bool leanCalibrated;

  /// 车头抬起为正、车尾抬起为负，单位度；驱动姿态地平仪地平线上下平移。
  final double pitchDeg;

  /// 倾角只服务摩托，汽车/卡丁车的赛道横屏不显示倾角。
  final bool showLean;
  final bool autoPaused;
  final double distanceKm;
  final String elapsedLabel;
  final String liveInfo;
  final VoidCallback? onOpenDetails;
  final VoidCallback? onToggleFullMap;

  @override
  State<TrackLandscapeInstruments> createState() =>
      _TrackLandscapeInstrumentsState();
}

class _TrackLandscapeInstrumentsState extends State<TrackLandscapeInstruments> {
  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final delta = widget.showDelta ? widget.liveDeltaMs : null;
    final lapLabel = widget.currentLapNumber <= 0
        ? s.t('发车圈', 'Out lap')
        : s.t(
            '第 ${widget.currentLapNumber} 圈',
            'Lap ${widget.currentLapNumber}',
          );
    return ColoredBox(
      color: const Color(0xFF1E1E1E),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: LiveLapTimeText(
                      anchorMs: widget.currentLapMs,
                      lapNumber: widget.currentLapNumber,
                      paused: widget.timerPaused,
                      live: widget.timerLive,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 44,
                        fontWeight: FontWeight.bold,
                        height: 1,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  lapLabel,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Delta',
              style: const TextStyle(color: Colors.white54, fontSize: 11),
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                LapTimer.formatDelta(delta),
                key: const Key('track-landscape-delta'),
                style: TextStyle(
                  color: sectorDeltaColor(delta),
                  fontSize: 32,
                  fontWeight: FontWeight.bold,
                  height: 1.05,
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (widget.sectorLabels.isNotEmpty)
              Row(
                children: [
                  for (var i = 0; i < widget.sectorLabels.length; i++)
                    Expanded(
                      child: Container(
                        margin: EdgeInsets.only(
                          right: i == widget.sectorLabels.length - 1 ? 0 : 6,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF141414),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFF2A2A2A)),
                        ),
                        child: Column(
                          children: [
                            Text(
                              widget.sectorLabels[i],
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              i < widget.sectorTimesMs.length
                                  ? LapTimer.formatLapTime(
                                      widget.sectorTimesMs[i],
                                    )
                                  : '--:--.---',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  widget.speedKmh.toStringAsFixed(0),
                  style: TextStyle(
                    color: widget.speedColor,
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                    height: 1,
                  ),
                ),
                const SizedBox(width: 4),
                const Text(
                  'km/h',
                  style: TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TrackGCross(
              longG: widget.longG,
              latG: widget.latG,
              peakLong: widget.peakLong,
              peakLat: widget.peakLat,
              calibrated: widget.gCalibrated,
            ),
            const SizedBox(height: 4),
            // TEST81：摩托赛道横屏倾角改成带俯仰的姿态地平仪，
            // 出弯翘头 / 重刹翘尾直接看地平线上下移动；其他车型整块不显示。
            if (widget.showLean) ...[
              Center(
                child: LeanAttitudeGauge(
                  leanDeg: widget.leanDeg,
                  pitchDeg: widget.pitchDeg,
                  available: widget.leanCalibrated,
                  quality: widget.leanQuality,
                  size: 112,
                ),
              ),
              const SizedBox(height: 2),
            ],
            if (widget.showLean)
              Text(
                _leanLabel(s),
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            if (widget.autoPaused) ...[
              const SizedBox(height: 4),
              Container(
                key: const Key('track-landscape-pause'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.amber.withValues(alpha: 0.5),
                  ),
                ),
                child: Text(
                  s.t('已自动暂停 · 等待起步', 'Auto-paused · waiting to roll'),
                  style: const TextStyle(
                    color: Colors.amber,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 6),
            Text(
              '${s.t('本节', 'Session')} ${widget.elapsedLabel} · ${widget.distanceKm.toStringAsFixed(2)} km',
              style: const TextStyle(color: Colors.white54, fontSize: 11),
            ),
            if (widget.liveInfo.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  widget.liveInfo,
                  key: const Key('track-landscape-live-info'),
                  style: const TextStyle(
                    color: Colors.white60,
                    fontSize: 10,
                    height: 1.3,
                  ),
                ),
              ),
            Row(
              children: [
                if (widget.onOpenDetails != null)
                  TextButton(
                    key: const Key('track-landscape-details'),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: widget.onOpenDetails,
                    child: Text(
                      s.t('圈速明细', 'Lap detail'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                const Spacer(),
                if (widget.onToggleFullMap != null)
                  TextButton(
                    key: const Key('track-landscape-fullmap'),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: widget.onToggleFullMap,
                    child: Text(
                      s.t('全图', 'Full map'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _leanLabel(S s) {
    if (!widget.leanCalibrated) return s.t('倾角未标定', 'Lean n/a');
    if (widget.leanQuality == LeanQuality.unreliable) {
      return s.t('倾角 —', 'Lean —');
    }
    final lean = widget.leanDeg;
    final side = lean > 1
        ? s.t('右倾', 'right')
        : lean < -1
        ? s.t('左倾', 'left')
        : s.t('正直', 'upright');
    final weak = widget.leanQuality == LeanQuality.degraded
        ? s.t(' · 信号弱', ' · weak')
        : '';
    return s.t(
      '倾角 ${lean.abs().toStringAsFixed(0)}° $side$weak',
      'Lean ${lean.abs().toStringAsFixed(0)}° $side$weak',
    );
  }
}

/// 全图角标：只留圈时和 Delta，不放第二列仪表。
class TrackLandscapeMapCapsules extends StatelessWidget {
  const TrackLandscapeMapCapsules({
    super.key,
    required this.currentLapNumber,
    required this.currentLapMs,
    required this.timerPaused,
    required this.timerLive,
    required this.liveDeltaMs,
    required this.showDelta,
    this.topPadding = 8,
    this.onExitFullMap,
  });

  final int currentLapNumber;
  final int? currentLapMs;
  final bool timerPaused;
  final bool timerLive;
  final int? liveDeltaMs;
  final bool showDelta;
  final double topPadding;
  final VoidCallback? onExitFullMap;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final delta = showDelta ? liveDeltaMs : null;
    final lapLabel = currentLapNumber <= 0
        ? s.t('发车圈', 'Out lap')
        : s.t('第 $currentLapNumber 圈', 'Lap $currentLapNumber');
    return SafeArea(
      child: Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: EdgeInsets.fromLTRB(8, topPadding, 8, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _capsule(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      lapLabel,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(width: 8),
                    LiveLapTimeText(
                      anchorMs: currentLapMs,
                      lapNumber: currentLapNumber,
                      paused: timerPaused,
                      live: timerLive,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      LapTimer.formatDelta(delta),
                      style: TextStyle(
                        color: sectorDeltaColor(delta),
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (onExitFullMap != null)
                _capsule(
                  onTap: onExitFullMap,
                  child: Text(
                    s.t('仪表', 'Gauges'),
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _capsule({required Widget child, VoidCallback? onTap}) {
    final box = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xCC121212),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white24),
      ),
      child: child,
    );
    if (onTap == null) return box;
    return GestureDetector(onTap: onTap, child: box);
  }
}
