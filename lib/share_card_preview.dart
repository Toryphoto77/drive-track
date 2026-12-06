/// 分享卡预览页。
///
/// 这是预览页，不是系统分享 sheet：页面内先让用户看卡面、换风格、
/// 切隐私开关，再点下方小按钮分享。
/// 预览页用毛玻璃与黑红主题一致（深色风格）；极简白底风格仅卡面变白，
/// 页面底色仍为黑，避免整页风格跳变。
/// 分享动作全部由调用方注入回调（[ShareCardPreviewPage.onShareImage] /
/// [ShareCardPreviewPage.onShareGpx] / [ShareCardPreviewPage.onShareCsv]），
/// 本文件不直连系统分享、不读 store、不写文件，总协调在详情页把
/// 已有分享逻辑接进来即可。
/// 轨迹图：调用方可传 [trajectoryWidget]（例如已有的轨迹 CustomPaint）；
/// 不传时只显示占位框，不画假轨迹、不拿未截断轨迹冒充截断后轨迹。
/// 里程 / 时长 / 最高速度 / 最大 G / 评分取自 Trip 的真实 getter 与字段；
/// [trimPrivacy] 为真时卡面只标注“轨迹已截掉首尾”，不改写统计数字
/// （统计口径与现有详情页分享卡一致：统计为整趟，轨迹显示截断）。

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'models.dart';
import 'track_sector_data.dart';
import 'track_timing.dart';

/// 卡面风格。
enum ShareCardStyle {
  /// 黑红赛车。
  racing,

  /// 深色科幻。
  sciFi,

  /// 极简白底。
  minimal,

  /// 街道模板：中性暗灰底 + 青绿点缀，适合日常通勤分享。
  street,
}

extension ShareCardStyleLabel on ShareCardStyle {
  String label(S s) => switch (this) {
    ShareCardStyle.racing => s.t('黑红赛车', 'Racing red'),
    ShareCardStyle.sciFi => s.t('深色科幻', 'Sci-fi dark'),
    ShareCardStyle.minimal => s.t('极简白底', 'Minimal white'),
    ShareCardStyle.street => s.t('街道', 'Street'),
  };
}

String _modeLabel(S s, TripMode mode) => switch (mode) {
  TripMode.car => s.t('汽车', 'Car'),
  TripMode.moto => s.t('摩托', 'Motorcycle'),
  TripMode.kart => s.t('卡丁车', 'Kart'),
  TripMode.bike => s.t('骑行', 'Bike'),
};

String _fmtDur(int ms) {
  final s = ms ~/ 1000;
  return '${(s ~/ 3600).toString().padLeft(2, '0')}:'
      '${((s % 3600) ~/ 60).toString().padLeft(2, '0')}:'
      '${(s % 60).toString().padLeft(2, '0')}';
}

String _fmtDate(int ms, BuildContext context) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final hm =
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  if (S.of(context).zh) return '${d.year}年${d.month}月${d.day}日 $hm';
  return '${d.year}/${d.month}/${d.day} $hm';
}

/// 模式亮点：只用 Trip 自带事件 / 轨迹算出，不编造。
/// 汽车取横向 G 最大的过弯；摩托取最大压弯角（仅作展示，是否可信
/// 由详情页的标定门控另行把关，本预览不重复断言）；骑行取平均功率
/// （估算时标注“估算”）。
String shareCardHighlight(Trip trip) {
  final s = S.current;
  switch (trip.mode) {
    case TripMode.car || TripMode.kart:
      final corners = trip.events.where((e) => e.kind == 'corner').toList();
      if (corners.isEmpty) return s.t('无偏急过弯', 'No sharp corners');
      final c = corners.reduce(
        (a, b) => a.peakLatG.abs() > b.peakLatG.abs() ? a : b,
      );
      return s.t(
        '最快过弯：入弯 ${(c.entrySpeed * 3.6).toStringAsFixed(0)} km/h · '
            '横向 ${c.peakLatG.abs().toStringAsFixed(2)}g',
        'Fastest corner: entry ${(c.entrySpeed * 3.6).toStringAsFixed(0)} km/h · '
            'lateral ${c.peakLatG.abs().toStringAsFixed(2)}g',
      );
    case TripMode.moto:
      return trip.points.isEmpty
          ? s.t('暂无压弯数据', 'No lean data yet')
          : s.t(
              '最大压弯角：${trip.maxLean.toStringAsFixed(0)}°',
              'Max lean angle: ${trip.maxLean.toStringAsFixed(0)}°',
            );
    case TripMode.bike:
      final powers = trip.points
          .where((p) => p.powerW != null)
          .map((p) => p.powerW!)
          .toList();
      final avgPow = powers.isEmpty
          ? 0.0
          : powers.reduce((a, b) => a + b) / powers.length;
      final est = trip.points.any((p) => p.powerEstimated);
      return s.t(
        '平均功率 ${avgPow.toStringAsFixed(0)}W${est ? '（估算）' : ''}',
        'Average power ${avgPow.toStringAsFixed(0)}W${est ? ' (estimated)' : ''}',
      );
  }
}

/// 最佳圈分段行文案（B 路）：仅赛道行程且最佳圈有分段时
/// 返回 `最佳圈分段 S1 … · S2 … · S3 …`，否则返回 null（调用方整行
/// 不显示，不占位、不写“--”冒充）。
/// - 最佳圈口径复用 [sessionBestLap]（分析页同款，只看计入圈里
///   最快的一圈），不取第一圈、不另算最短 durationMs；
/// - 分段用时一律用 [LapTimer.formatLapTime]，不自己拼毫秒格式；
/// - 段数按最佳圈 sectorsMs 实际长度显示（1 段只 S1，2 段 S1/S2，
///   3 段全显），缺失的段不补 0；
/// - 诚实门控 [hasSectorPoints]（调用方告知的“该行程赛道包有无
///   真实分段点”）：false 时返回 null；null（未告知）时只在
///   sectorsMs 长度 ≥3 时显示（3 段只能来自 2 个真实分段点），
///   2 段一律不显示——无分段点的行程在 Lap 层仍带 2 段退化半圈
///   （见 track_timing.dart），与“1 个真实分段点”的 2 段无法
///   区分，宁可少显示也不把半圈当分段成绩。
String? shareCardBestLapSectors(Trip trip, {bool? hasSectorPoints}) {
  if (!trip.isTrackMode) return null;
  if (hasSectorPoints == false) return null;
  final laps = <Lap>[];
  for (final j in trip.lapsJson) {
    try {
      laps.add(Lap.fromJson(j));
    } catch (_) {
      // 单条坏圈跳过，不让卡面崩掉；不编数。
    }
  }
  final best = sessionBestLap(laps);
  if (best == null || best.sectorsMs.isEmpty) return null;
  if (hasSectorPoints == null && best.sectorsMs.length < 3) return null;
  final parts = <String>[];
  for (var i = 0; i < best.sectorsMs.length; i++) {
    parts.add('S${i + 1} ${LapTimer.formatLapTime(best.sectorsMs[i])}');
  }
  return '最佳圈分段 ${parts.join(' · ')}';
}

/// 纯卡面（不带 Scaffold / 按钮组）：详情页如需把卡面嵌进已有页面
/// 用这个；需要完整预览流程（含风格切换与按钮组）用
/// [ShareCardPreviewPage]，它内部复用同一张卡面。
class ShareCardView extends StatelessWidget {
  final Trip trip;
  final String? videoPath;
  final bool trimPrivacy;
  final Widget? trajectoryWidget;
  final Uint8List? mapImageBytes;
  final ShareCardStyle style;
  final GlobalKey? cardBoundaryKey;

  /// 该行程赛道包有无真实分段点（调用方告知）；null = 未
  /// 告知，见 [shareCardBestLapSectors] 的保守门控。
  final bool? hasSectorPoints;

  const ShareCardView({
    super.key,
    required this.trip,
    this.videoPath,
    this.trimPrivacy = true,
    this.trajectoryWidget,
    this.mapImageBytes,
    this.style = ShareCardStyle.racing,
    this.cardBoundaryKey,
    this.hasSectorPoints,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final trip = this.trip;
    final dark = style != ShareCardStyle.minimal;
    final bg = switch (style) {
      ShareCardStyle.racing => const Color(0xFF0B1226),
      ShareCardStyle.sciFi => const Color(0xFF0A1A1A),
      ShareCardStyle.minimal => Colors.white,
      ShareCardStyle.street => const Color(0xFF14181C),
    };
    final accent = switch (style) {
      ShareCardStyle.sciFi => const Color(0xFF22D3EE),
      ShareCardStyle.street => const Color(0xFF34D399),
      _ => const Color(0xFFE10600),
    };
    final titleColor = dark ? Colors.white : Colors.black87;
    final subColor = dark ? Colors.white70 : Colors.black54;
    final highlightColor = style == ShareCardStyle.minimal
        ? const Color(0xFFE10600)
        : const Color(0xFF7DD3FC);
    final dateWeather = trip.weatherSummary.isEmpty
        ? _fmtDate(trip.startMs, context)
        : '${_fmtDate(trip.startMs, context)} · ${trip.weatherSummary}';
    final card = Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: style == ShareCardStyle.sciFi ||
                  style == ShareCardStyle.street
              ? accent.withValues(alpha: 0.5)
              : Colors.white.withValues(alpha: 0.12),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${s.t('驰迹 DriveTrack', 'DriveTrack')} · ${_modeLabel(s, trip.mode)}',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: accent,
                  ),
                ),
              ),
              if (trip.score > 0 && !trip.isTrackMode)
                Text(
                  s.t(
                    '${trip.score.toStringAsFixed(0)} 分',
                    '${trip.score.toStringAsFixed(0)} pts',
                  ),
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: titleColor,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 160,
            child: mapImageBytes != null
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.memory(
                      mapImageBytes!,
                      width: double.infinity,
                      height: 160,
                      fit: BoxFit.cover,
                    ),
                  )
                : trajectoryWidget ??
                      Container(
                        decoration: BoxDecoration(
                          color: dark
                              ? Colors.white.withValues(alpha: 0.06)
                              : Colors.black.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Center(
                          child: Text(
                            s.t('轨迹缩略图占位', 'Track thumbnail placeholder'),
                            style: TextStyle(color: subColor, fontSize: 13),
                          ),
                        ),
                      ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              _kv(
                s.t('里程', 'Distance'),
                '${(trip.distanceM / 1000).toStringAsFixed(2)} km',
                titleColor,
                subColor,
              ),
              _kv(
                s.t('时长', 'Duration'),
                _fmtDur(trip.endMs - trip.startMs),
                titleColor,
                subColor,
              ),
              _kv(
                s.t('最高', 'Top'),
                '${(trip.maxSpeed * 3.6).toStringAsFixed(0)} km/h',
                titleColor,
                subColor,
              ),
              _kv(
                s.t('最大 G', 'Max G'),
                trip.points.isEmpty
                    ? s.t('暂无', 'N/A')
                    : trip.maxG.toStringAsFixed(2),
                titleColor,
                subColor,
              ),
              if (!trip.isTrackMode)
                _kv(
                  s.t('评分', 'Score'),
                  trip.score.toStringAsFixed(0),
                  titleColor,
                  subColor,
                ),
            ],
          ),
          const SizedBox(height: 8),
          // B 路：最佳圈分段行。只在赛道行程且最佳圈有分段
          // 时出现（见 shareCardBestLapSectors），放在统计行与模式
          // 亮点行之间；无分段时整行不出现，不占位。
          if (shareCardBestLapSectors(trip, hasSectorPoints: hasSectorPoints)
              case final sectorsText?) ...[
            Text(
              sectorsText,
              style: TextStyle(color: titleColor, fontSize: 13),
            ),
            const SizedBox(height: 4),
          ],
          Text(
            shareCardHighlight(trip),
            style: TextStyle(color: highlightColor, fontSize: 13),
          ),
          const SizedBox(height: 4),
          Text(dateWeather, style: TextStyle(color: subColor, fontSize: 12)),
          if (videoPath != null) ...[
            const SizedBox(height: 4),
            Text(
              s.t(
                '含同步视频：${videoPath!.split('/').last}',
                'Includes synced video: ${videoPath!.split('/').last}',
              ),
              style: TextStyle(color: subColor, fontSize: 12),
            ),
          ],
          if (trimPrivacy)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                s.t(
                  '隐私：分享轨迹已截掉首尾',
                  'Privacy: shared track has its ends trimmed',
                ),
                style: TextStyle(color: subColor, fontSize: 12),
              ),
            ),
        ],
      ),
    );
    if (cardBoundaryKey != null) {
      return RepaintBoundary(key: cardBoundaryKey, child: card);
    }
    return card;
  }

  Widget _kv(String label, String value, Color titleColor, Color subColor) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('$label ', style: TextStyle(color: subColor, fontSize: 12)),
        Text(
          value,
          style: TextStyle(
            color: titleColor,
            fontSize: 13,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }
}

/// 分享卡预览页：风格切换 + 毛玻璃外框 + 隐私开关 + 下方分享按钮组。
class ShareCardPreviewPage extends StatefulWidget {
  final Trip trip;

  /// 关联视频路径（可选）；不传则卡面不显示视频行、不显示分享视频按钮。
  final String? videoPath;

  /// 是否截断首尾隐私（开关状态由调用方持有，变化时回传）。
  final bool trimPrivacy;

  /// 隐私开关变化回调；不传则开关只读显示。
  final ValueChanged<bool>? onTrimPrivacyChanged;

  /// 调用方传入的轨迹图 Widget；不传则显示占位框。
  final Widget? trajectoryWidget;

  /// 高德第一批：分享静态地图图片（调用方在进预览页前取好）；
  /// 非空时卡面轨迹区显示这张图（只用于分享卡片，不进记录页），
  /// 为空时回落 trajectoryWidget / 占位框。
  final Uint8List? mapImageBytes;

  /// 卡面风格初始值；页内可切换，切换状态只留本页。
  final ShareCardStyle initialStyle;

  /// 供调用方截图分享用的卡面 boundary key（可选）：
  /// 调用方把同一个 key 传给本页，并在 onShareImage 里用它截图。
  final GlobalKey? cardBoundaryKey;

  /// 下方小按钮组回调，全部由调用方注入；为 null 的按钮不显示。
  final VoidCallback? onShareImage;
  final VoidCallback? onShareGpx;
  final VoidCallback? onShareCsv;
  final VoidCallback? onShareVideo;

  /// 该行程赛道包有无真实分段点（调用方告知），转发给
  /// [ShareCardView]；null = 未告知，见 [shareCardBestLapSectors]。
  final bool? hasSectorPoints;

  const ShareCardPreviewPage({
    super.key,
    required this.trip,
    this.videoPath,
    this.trimPrivacy = true,
    this.onTrimPrivacyChanged,
    this.trajectoryWidget,
    this.mapImageBytes,
    this.initialStyle = ShareCardStyle.racing,
    this.cardBoundaryKey,
    this.onShareImage,
    this.onShareGpx,
    this.onShareCsv,
    this.onShareVideo,
    this.hasSectorPoints,
  });

  @override
  State<ShareCardPreviewPage> createState() => _ShareCardPreviewPageState();
}

class _ShareCardPreviewPageState extends State<ShareCardPreviewPage> {
  late ShareCardStyle _style = widget.initialStyle;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      backgroundColor: const Color(0xFF000000),
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(s.t('分享卡预览', 'Share card preview'))),
      body: SingleChildScrollView(
        padding: withAppBarTopInset(context, const EdgeInsets.all(16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<ShareCardStyle>(
              segments: ShareCardStyle.values
                  .map((v) => ButtonSegment(value: v, label: Text(v.label(s))))
                  .toList(),
              selected: {_style},
              onSelectionChanged: (v) => setState(() => _style = v.first),
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF000000).withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.12),
                    ),
                  ),
                  padding: const EdgeInsets.all(10),
                  child: ShareCardView(
                    trip: widget.trip,
                    videoPath: widget.videoPath,
                    trimPrivacy: widget.trimPrivacy,
                    trajectoryWidget: widget.trajectoryWidget,
                    mapImageBytes: widget.mapImageBytes,
                    style: _style,
                    cardBoundaryKey: widget.cardBoundaryKey,
                    hasSectorPoints: widget.hasSectorPoints,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  s.t('截断首尾隐私', 'Trim track ends'),
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
                const Spacer(),
                Switch(
                  value: widget.trimPrivacy,
                  onChanged: widget.onTrimPrivacyChanged,
                ),
              ],
            ),
            if (widget.trimPrivacy)
              Text(
                s.t(
                  '开启后分享的轨迹将截掉首尾，统计数字仍为整趟',
                  'When on, shared tracks have their ends trimmed; stats still cover the whole trip',
                ),
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.onShareImage != null)
                  FilledButton.icon(
                    icon: const Icon(Icons.share),
                    label: Text(s.t('分享图片', 'Share image')),
                    onPressed: widget.onShareImage,
                  ),
                if (widget.onShareGpx != null)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.file_download),
                    label: Text(s.t('分享 GPX', 'Share GPX')),
                    onPressed: widget.onShareGpx,
                  ),
                if (widget.onShareCsv != null)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.file_download),
                    label: Text(s.t('分享 CSV', 'Share CSV')),
                    onPressed: widget.onShareCsv,
                  ),
                if (widget.onShareVideo != null && widget.videoPath != null)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.videocam),
                    label: Text(s.t('分享视频', 'Share video')),
                    onPressed: widget.onShareVideo,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              s.t(
                '分享走系统分享，不上传；CSV 为完整数据，请注意隐私。',
                'Sharing uses the system share sheet and uploads nothing; the CSV contains full data, so mind your privacy.',
              ),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
