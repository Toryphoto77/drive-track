import 'dart:io';

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'card_style.dart';
import 'home_layout.dart';
import 'models.dart';
import 'native.dart';
import 'store.dart';
import 'vehicle_profile.dart';

/// 动态页（底栏第 5 项）：赛道视频与赛道数据的分享中心。
///
/// 版式参考用户提供的动态流截图：顶部四个文字标签 + 下划线指示条，
/// 每条动态是「用户行（头像 / 昵称 / 地点 / 车型 + 关注钮）→ 16:9 视频
/// 封面 → 日期时间 + 浏览量」，不再另起一张统计 hero 卡。
///
/// 定位仍不变：不联网、不编造内容，只展示来自本机真实公开行程的数据；
/// 头像 / 昵称 / 车库由调用方传入，点卡片进真实行程详情。
class FeedPage extends StatefulWidget {
  final List<TripMeta> trips;

  /// 点动态卡片进行程详情；不传则卡片不可点。
  final void Function(String tripId)? onTripTap;

  /// 本机用户资料（动态卡的用户行展示），不传时回退本机默认文案。
  final String? authorName;
  final String? avatarPath;
  final List<VehicleProfile> vehicles;

  /// 关注按钮：传了才生效，回调只改调用方状态；本机版本用「本机点赞」
  /// 语义，不伪造服务器好友关系。
  final void Function(String tripId, bool followed)? onToggleFollow;

  const FeedPage({
    super.key,
    this.trips = const [],
    this.onTripTap,
    this.authorName,
    this.avatarPath,
    this.vehicles = const [],
    this.onToggleFollow,
  });

  @override
  State<FeedPage> createState() => _FeedPageState();
}

class _FeedPageState extends State<FeedPage> {
  /// 0 = 推荐，1 = 赛道，2 = 关注（本机点赞过），3 = 最近。
  int _filter = 0;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    // 只展示本机标记为公开的行程，且倒序；演示行程不计入。
    final publicTrips = widget.trips.where((t) => t.isPublic && !t.demo).toList()
      ..sort((a, b) => b.startMs.compareTo(a.startMs));
    List<TripMeta> shown;
    switch (_filter) {
      case 1:
        shown = publicTrips.where((t) => t.isTrackMode).toList();
        break;
      case 2:
        shown = publicTrips.where((t) => t.liked).toList();
        break;
      case 3:
        shown = publicTrips.take(10).toList();
        break;
      default:
        // 推荐不编造算法：公开行程按真实评分排，同分再按时间。
        shown = [...publicTrips]
          ..sort((a, b) {
            final byScore = b.score.compareTo(a.score);
            return byScore != 0 ? byScore : b.startMs.compareTo(a.startMs);
          });
    }

    return SingleChildScrollView(
      padding: withAppBarTopInset(
        context,
        EdgeInsets.fromLTRB(
          0,
          0,
          0,
          kPillNavHeight + 12 + MediaQuery.paddingOf(context).bottom + 16,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 顶部标签栏：四个文字标签 + 主题色下划线指示条，无药丸背景。
          _filterBar(s, accent),
          const SizedBox(height: 8),
          if (shown.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _emptyCard(s, publicTrips.isEmpty),
            )
          else
            for (final t in shown) ...[
              _tripCard(context, t, accent),
              const SizedBox(height: 6),
            ],
        ],
      ),
    );
  }

  /// 顶部四标签栏：参考截图用文字标签 + 主题色下划线指示条，标签切换用
  /// 滑动下划线（AnimatedPositioned），不用带底色的药丸。
  Widget _filterBar(S s, Color accent) {
    // 语义只取本机真实数据：关注 = 本机点赞过的公开行程。
    final labels = [
      s.t('推荐', 'For you'),
      s.t('赛道', 'Track'),
      s.t('关注', 'Followed'),
      s.t('最近', 'Recent'),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final slot = constraints.maxWidth / labels.length;
        const indicatorW = 40.0;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 46,
              child: Stack(
                children: [
                  Row(
                    children: [
                      for (var i = 0; i < labels.length; i++)
                        Expanded(
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              onTap: () {
                                if (_filter != i) setState(() => _filter = i);
                              },
                              splashColor: accent.withValues(alpha: 0.12),
                              highlightColor: Colors.transparent,
                              child: Center(
                                child: Text(
                                  labels[i],
                                  style: TextStyle(
                                    color: _filter == i
                                        ? accent
                                        : Colors.white54,
                                    fontSize: 15,
                                    fontWeight:
                                        _filter == i
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  // 下划线指示条：选中标签下方，随标签滑动。
                  Positioned(
                    left: _filter * slot + (slot - indicatorW) / 2,
                    bottom: 3,
                    width: indicatorW,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutBack,
                      height: 3,
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Container(height: 1, color: Colors.white.withValues(alpha: 0.08)),
          ],
        );
      },
    );
  }

  Widget _emptyCard(S s, bool noPublicAtAll) => Container(
    padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
    decoration: BoxDecoration(
      color: CardStyle.cardColor,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: CardStyle.borderColor),
    ),
    child: Column(
      children: [
        Icon(Icons.video_library_outlined, size: 40, color: Colors.white30),
        const SizedBox(height: 12),
        Text(
          noPublicAtAll
              ? s.t('还没有公开的动态', 'No shared posts yet')
              : s.t('该分类下暂无动态', 'Nothing in this category'),
          style: const TextStyle(color: Colors.white70, fontSize: 14),
        ),
        const SizedBox(height: 6),
        Text(
          noPublicAtAll
              ? s.t(
                  '在「记录」页把行程标记为公开后，会显示在这里，未来可分享视频与数据。',
                  'Mark a trip public on the Trips tab to see it here. Video & data sharing coming soon.',
                )
              : s.t('切换到「推荐」查看其它动态。', 'Switch to For you to see other posts.'),
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white38, fontSize: 12),
        ),
      ],
    ),
  );

  String _modeLabel(S s, TripMode mode) => switch (mode) {
    TripMode.car => s.t('汽车', 'Car'),
    TripMode.moto => s.t('摩托', 'Moto'),
    TripMode.kart => s.t('卡丁车', 'Kart'),
    TripMode.bike => s.t('骑行', 'Ride'),
  };

  Widget _dataCover(S s, TripMeta t, Color accent, String distance) {
    final title =
        t.trackName.isNotEmpty
            ? t.trackName
            : (t.startPlace.isNotEmpty ? t.startPlace : _modeLabel(s, t.mode));
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: 0.20),
            const Color(0xFF111318),
            accent.withValues(alpha: 0.10),
          ],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -12,
            bottom: -18,
            child: Icon(
              Icons.route,
              size: 110,
              color: Colors.white.withValues(alpha: 0.05),
            ),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.video_library_outlined, size: 28, color: accent),
                const SizedBox(height: 8),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${t.score.toStringAsFixed(0)} · $distance',
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 动态卡：用户行（头像 / 昵称 / 地点 · 车型 + 关注）→ 16:9 封面 →
  /// 日期时间 + 浏览量，结构与参考截图一致；数据全部来自本机真实行程。
  Widget _tripCard(BuildContext context, TripMeta t, Color accent) {
    final s = S.of(context);
    final d = DateTime.fromMillisecondsSinceEpoch(t.startMs);
    final date =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}:${d.second.toString().padLeft(2, '0')}';
    final distance =
        t.distanceM >= 1000
            ? '${(t.distanceM / 1000).toStringAsFixed(2)} km'
            : '${t.distanceM.toStringAsFixed(0)} m';
    final title =
        t.trackName.isNotEmpty
            ? t.trackName
            : (t.startPlace.isNotEmpty
                ? t.startPlace
                : _modeLabel(s, t.mode));
    final video = t.videoPaths.isEmpty ? null : t.videoPaths.first;
    // 用户行：本机昵称 + 起点地名；车型优先取行程绑定的车库档案。
    final author = widget.authorName?.trim().isNotEmpty == true
        ? widget.authorName!.trim()
        : s.t('我', 'Me');
    final place = t.startPlace.trim();
    VehicleProfile? boundVehicle;
    if (t.vehicleId != null) {
      for (final v in widget.vehicles) {
        if (v.id == t.vehicleId) {
          boundVehicle = v;
          break;
        }
      }
    }
    final vehicleText = boundVehicle == null
        ? ''
        : [
            if (boundVehicle.brand?.trim().isNotEmpty == true)
              boundVehicle.brand!.trim(),
            if (boundVehicle.model?.trim().isNotEmpty == true)
              boundVehicle.model!.trim(),
          ].join(' ');
    final avatarPath = widget.avatarPath;
    final hasAvatar = avatarPath != null && File(avatarPath).existsSync();
    final followed = t.liked;

    return RepaintBoundary(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTripTap == null ? null : () => widget.onTripTap!(t.id),
          splashColor: accent.withValues(alpha: 0.08),
          highlightColor: Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 1) 用户行：头像 + 昵称 / 地点 + 车型，右侧关注按钮。
                Row(
                  children: [
                    CircleAvatar(
                      radius: 22,
                      backgroundColor: accent.withValues(alpha: 0.18),
                      backgroundImage: hasAvatar ? FileImage(File(avatarPath)) : null,
                      child: hasAvatar
                          ? null
                          : Text(
                              author.characters.first,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            place.isEmpty ? author : '$author  $place',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            vehicleText.isEmpty ? title : vehicleText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    // 关注按钮：点击走回调切本机点赞态；没有回调时仍保留视觉
                    // 反馈但不落盘（不编造服务器好友关系）。
                    SizedBox(
                      height: 34,
                      child: OutlinedButton(
                        onPressed: () =>
                            widget.onToggleFollow?.call(t.id, !followed),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.28),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                        ),
                        child: Text(
                          followed ? s.t('已关注', 'Following') : s.t('关注', 'Follow'),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                // 2) 16:9 视频封面（无视频时用本机数据封面占位）。
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child:
                        video == null
                            ? _dataCover(s, t, accent, distance)
                            : _FeedThumbnail(path: video, accent: accent),
                  ),
                ),
                const SizedBox(height: 8),
                // 3) 日期时间 + 浏览量（本机用点赞数作为互动量展示）。
                Row(
                  children: [
                    Text(
                      date,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                    const Spacer(),
                    const Icon(
                      Icons.visibility_outlined,
                      size: 15,
                      color: Colors.white38,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${t.likes}',
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 动态卡的视频封面：复用原生抽帧缓存，失败只画占位，不编造缩略图。
class _FeedThumbnail extends StatefulWidget {
  const _FeedThumbnail({required this.path, required this.accent});

  final String path;
  final Color accent;

  @override
  State<_FeedThumbnail> createState() => _FeedThumbnailState();
}

class _FeedThumbnailState extends State<_FeedThumbnail> {
  List<String> _thumbs = const [];

  @override
  void initState() {
    super.initState();
    Native.videoThumbnails(widget.path, count: 1).then((list) {
      if (!mounted) return;
      setState(() => _thumbs = list);
    });
  }

  @override
  Widget build(BuildContext context) {
    final thumb = _thumbs.isEmpty ? null : _thumbs.first;
    final hasThumb = thumb != null && File(thumb).existsSync();
    return Stack(
      fit: StackFit.expand,
      children: [
        if (hasThumb)
          Image.file(
            File(thumb),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _fallback(),
          )
        else
          _fallback(),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x22000000), Color(0x00000000), Color(0x33000000)],
            ),
          ),
        ),
        const Center(
          child: Icon(
            Icons.play_circle_fill,
            size: 46,
            color: Color(0xCCFFFFFF),
          ),
        ),
      ],
    );
  }

  Widget _fallback() => Container(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          widget.accent.withValues(alpha: 0.18),
          const Color(0xFF111318),
        ],
      ),
    ),
    child: Icon(
      Icons.movie_creation_outlined,
      size: 40,
      color: widget.accent.withValues(alpha: 0.60),
    ),
  );
}
