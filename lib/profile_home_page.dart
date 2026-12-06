import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'cloud_service.dart';
import 'glass_button.dart';
import 'my_page.dart';
import 'track_catalog.dart';
import 'vehicle_brand_logo.dart';
import 'vehicle_profile.dart';

/// v1.8.6：个人主页（按设计稿重做）。
///
/// 与「我的」页的分工不变：
/// - 「我的」页 = 管理台（分区列表、公开开关、上传、编辑）；
/// - 个人主页 = 对外展示的形象页（车手卡 / 最速单圈 / 计时板 /
///   赛道足迹 / 成就 / 维修区入口）。
///
/// 本版视觉口径（对齐设计稿）：
/// - 顶部车手卡 + 赛道/日常分段切换；
/// - 赛道视图：最速单圈 → TIMING BOARD → 四格统计 → TRACKS → BADGES；
/// - 日常视图：数据墙 + BADGES；
/// - 底部 PIT 维修区：公开管理 / 收藏 / 动态 / 云端同步；
/// - 分享按钮从「我的」页移到本页顶栏。
///
/// 规则（不变）：
/// - 数据全部由构造函数传入，本页不做存储与网络请求；
/// - 没有真实圈速 / 行程时显示空态，不编数字；
/// - 赛道元素图案全部用 CustomPainter 现画，不依赖图片资源。
class ProfileHomePage extends StatefulWidget {
  final String username;
  final String userId;
  final String bio;
  final String? avatarPath;
  final Color accentColor;

  /// 默认车辆 / 车型摘要（空 = 显示“默认车辆”）。
  final String vehicleLabel;

  /// 默认车辆完整档案：用于车手卡展示真实车标与品牌车型。
  final VehicleProfile? vehicle;

  /// 日常驾驶统计（行程 / 总里程 / 总时长 / 平均评分）。
  final List<MyStat> stats;

  /// 赛道统计（赛道行程 / 赛道里程 / 赛道用时 / 最快圈速）。
  final List<MyStat> trackStats;

  /// 生涯最速单圈（无真实圈速时为 null）。
  final MyBestLap? bestLap;

  /// 各赛道最佳圈速 → 计时板 / 赛道足迹。
  final List<MyTrackBest> trackBests;

  /// 成就（未解锁的以灰态展示）。
  final List<MyAchievement> achievements;

  final VoidCallback? onEditProfile;

  /// 分享名片：从「我的」页移到这里（顶栏按钮）。
  final VoidCallback? onShare;

  /// 维修区计数与入口：数字为 0 时也如实显示 0，不隐藏。
  final int totalTrips;
  final int publicCount;
  final int favoriteCount;
  final int postCount;
  final VoidCallback? onOpenPublic;
  final VoidCallback? onOpenFavorites;
  final VoidCallback? onOpenPosts;

  /// 云端同步：与「我的」页同一口径（CloudService 本机队列）。
  final VoidCallback? onUploadAll;
  final bool uploading;
  final int cloudTotal;

  /// 赛道日连续打卡 / 月度统计 / 赛道总数（由外部预先算好传入，
  /// 本页不依赖 Store 或 StreakService）。null = 不显示该 chip。
  final int? streakLongestWeeks;
  final int? streakMonthlyTrackDays;
  final int? streakTotalTracks;

  const ProfileHomePage({
    super.key,
    required this.username,
    required this.userId,
    required this.bio,
    this.avatarPath,
    this.accentColor = const Color(0xFFE10600),
    this.vehicleLabel = '',
    this.vehicle,
    this.stats = const [],
    this.trackStats = const [],
    this.bestLap,
    this.trackBests = const [],
    this.achievements = const [],
    this.onEditProfile,
    this.onShare,
    this.totalTrips = 0,
    this.publicCount = 0,
    this.favoriteCount = 0,
    this.postCount = 0,
    this.onOpenPublic,
    this.onOpenFavorites,
    this.onOpenPosts,
    this.onUploadAll,
    this.uploading = false,
    this.cloudTotal = 0,
    this.streakLongestWeeks,
    this.streakMonthlyTrackDays,
    this.streakTotalTracks,
  });

  @override
  State<ProfileHomePage> createState() => _ProfileHomePageState();
}

class _ProfileHomePageState extends State<ProfileHomePage> {
  /// 默认视图与「我的」页一致：有真实赛道成绩先看赛道。
  late MyDriveMode _mode = (widget.bestLap == null && widget.trackBests.isEmpty)
      ? MyDriveMode.street
      : MyDriveMode.track;

  Color get _accent => widget.accentColor;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      backgroundColor: const Color(0xFF000000),
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        leading: GlassButton.back(onPressed: () => Navigator.pop(context)),
        title: Text(
          s.t('我的主页', 'My profile'),
          style: const TextStyle(fontSize: 15),
        ),
        actions: [
          if (widget.onShare != null)
            GlassButton(
              icon: Icons.ios_share,
              tooltip: s.t('分享', 'Share'),
              onPressed: widget.onShare!,
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: SingleChildScrollView(
        padding: withAppBarTopInset(
          context,
          EdgeInsets.fromLTRB(
            16,
            8,
            16,
            28 + MediaQuery.paddingOf(context).bottom,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _heroCard(context, s),
            const SizedBox(height: 12),
            _streakRow(),
            _modeSwitch(s),
            const SizedBox(height: 12),
            if (_mode == MyDriveMode.track)
              ..._trackView(context, s)
            else
              ..._streetView(s),
            const SizedBox(height: 14),
            _pitCard(context, s),
            const SizedBox(height: 12),
            Center(
              child: Text(
                s.t('完整行程在「记录」页', 'Full trips live in Records'),
                style: const TextStyle(color: Colors.white24, fontSize: 11),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _trackView(BuildContext context, S s) {
    return [
      _bestLapHero(context, s),
      if (widget.trackBests.isNotEmpty) ...[
        const SizedBox(height: 12),
        _timingBoard(s),
      ],
      if (widget.trackStats.isNotEmpty) ...[
        const SizedBox(height: 12),
        _statsStrip(widget.trackStats),
      ],
      if (widget.achievements.isNotEmpty) ...[
        const SizedBox(height: 12),
        _badgesCard(s),
      ],
    ];
  }

  List<Widget> _streetView(S s) {
    return [
      if (widget.stats.isNotEmpty) _statGrid(widget.stats),
      if (widget.achievements.isNotEmpty) ...[
        const SizedBox(height: 12),
        _badgesCard(s),
      ],
    ];
  }

  // ---------------- 车手卡 ----------------

  /// 车手卡（大卡片）——视觉参考三合一：
  ///   Dragy —— 右边缘竖向方格旗条（终线感）；
  ///   F1 App —— 赛道地图背景（CustomPainter 低透明度轮廓）；
  ///   Ferrari Team App —— 波浪线装饰 + 座驾三项用竖线细线分隔。
  Widget _heroCard(BuildContext context, S s) {
    final profileVehicle = widget.vehicle;
    final vehicle = profileVehicle == null
        ? (widget.vehicleLabel.trim().isEmpty
              ? s.t('尚未设置默认车辆', 'No default vehicle')
              : widget.vehicleLabel.trim())
        : [
            profileVehicle.brand,
            profileVehicle.model,
          ].whereType<String>().where((v) => v.trim().isNotEmpty).join(' ');
    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          borderRadius: BorderRadius.circular(28),
        ),
        child: Stack(
          children: [
            // F1 App 风格：深色渐变底
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      _accent.withValues(alpha: 0.46),
                      const Color(0xFF1A1517),
                      const Color(0xFF09090B),
                    ],
                    stops: const [0, 0.48, 1],
                  ),
                ),
              ),
            ),
            // Ferrari App 风格：底部赛道波浪线装饰（3 层叠加）
            Positioned(
              left: -20,
              right: -20,
              bottom: -30,
              height: 120,
              child: CustomPaint(
                painter: _WaveLinePainter(
                  color: _accent.withValues(alpha: 0.55),
                  amplitude: 18,
                  frequency: 2.6,
                ),
              ),
            ),
            // F1 App 风格：赛道地图低透明度轮廓
            Positioned(
              right: -66,
              top: -34,
              width: 270,
              height: 190,
              child: CustomPaint(
                painter: _CircuitPainter(
                  color: Colors.white.withValues(alpha: 0.12),
                  strokeWidth: 3,
                  closedLoop: true,
                ),
              ),
            ),
            // Dragy 风格：终线方格旗（右上角方形）
            Positioned(
              right: 14,
              top: 12,
              child: _checkerFlag(size: 68, opacity: 0.08),
            ),
            // Dragy 风格：右边缘竖向方格旗条（终线延伸）
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: 11,
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _CheckerStripePainter(
                    color: Colors.white.withValues(alpha: 0.18),
                    rows: 12,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 26, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 22,
                        height: 3,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        'DRIVER PROFILE',
                        style: TextStyle(
                          fontSize: 10,
                          letterSpacing: 2.2,
                          fontWeight: FontWeight.w800,
                          color: Colors.white70,
                        ),
                      ),
                      const Spacer(),
                      if (widget.onEditProfile != null)
                        _pill(
                          label: s.t('编辑资料', 'Edit'),
                          onTap: widget.onEditProfile!,
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      _avatar(78),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.username,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 30,
                                height: 1.05,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.4,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 7),
                            Text(
                              'DRIVETRACK  /  ID ${widget.userId}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 10,
                                letterSpacing: 1,
                                color: Colors.white54,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              widget.bio.isEmpty
                                  ? s.t('记录每一次出发', 'Make every drive count')
                                  : widget.bio,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.white70,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  // Ferrari App 风格：座驾一行用竖线细线分隔
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.28),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.10),
                      ),
                    ),
                    child: Row(
                      children: [
                        _heroCell(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: VehicleBrandLogo(
                              brand: profileVehicle?.brand,
                              size: 34,
                            ),
                          ),
                        ),
                        _heroCell(
                          flex: 1,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  vehicle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                                if (profileVehicle != null)
                                  Text(
                                    s.t('当前座驾', 'Current vehicle'),
                                    style: const TextStyle(
                                      fontSize: 9.5,
                                      letterSpacing: 1.2,
                                      color: Colors.white38,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        _heroCell(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _accent.withValues(alpha: 0.18),
                                border: Border.all(
                                  color: _accent.withValues(alpha: 0.72),
                                  width: 1.5,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: const Text(
                                'DT',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                  letterSpacing: 0.4,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Ferrari App 风格：车手卡内用细线 (1px) 分隔的三列单元格。
  Widget _heroCell({required Widget child, int flex = 0}) {
    final sep = Container(
      width: 1,
      height: 26,
      color: Colors.white.withValues(alpha: 0.12),
    );
    final widget = Container(child: child);
    if (flex == 0) {
      return Row(mainAxisSize: MainAxisSize.min, children: [sep, widget, sep]);
    }
    return Expanded(
      child: Row(
        children: [
          sep,
          Expanded(child: widget),
          sep,
        ],
      ),
    );
  }

  Widget _avatar(double size) {
    final path = widget.avatarPath;
    Widget inner;
    if (path != null && path.isNotEmpty) {
      final f = File(path);
      inner = f.existsSync()
          ? Image.file(f, width: size, height: size, fit: BoxFit.cover)
          : _avatarFallback(size);
    } else {
      inner = _avatarFallback(size);
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: const Color(0xFF2A2A2A),
        border: Border.all(color: _accent.withValues(alpha: 0.9), width: 2.5),
        boxShadow: [
          BoxShadow(
            color: _accent.withValues(alpha: 0.26),
            blurRadius: 16,
            spreadRadius: 1,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: inner,
    );
  }

  Widget _avatarFallback(double size) {
    final name = widget.username.trim();
    final ch = name.isEmpty ? '?' : name.characters.first;
    return Container(
      color: _accent.withValues(alpha: 0.22),
      alignment: Alignment.center,
      child: Text(
        ch,
        style: TextStyle(
          fontSize: size * 0.38,
          fontWeight: FontWeight.bold,
          color: Colors.white,
        ),
      ),
    );
  }

  /// 药丸按钮：黑底 + 细亮边框（编辑 / 上传用）。
  Widget _pill({required String label, required VoidCallback? onTap}) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
          ),
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }

  // ---------------- 赛道日 streak 横条 ----------------

  Widget _streakRow() {
    final chips = <Widget>[];
    final lw = widget.streakLongestWeeks;
    if (lw != null && lw > 0) {
      chips.add(_streakChip('🔥 最长 ${lw} 周'));
    }
    final md = widget.streakMonthlyTrackDays;
    if (md != null && md > 0) {
      chips.add(_streakChip('📅 本月 ${md} 天'));
    }
    final tt = widget.streakTotalTracks;
    if (tt != null && tt > 0) {
      chips.add(_streakChip('🏁 ${tt} 条赛道'));
    }
    if (chips.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Row(
        children: [
          for (var i = 0; i < chips.length; i++) ...[
            chips[i],
            if (i < chips.length - 1) const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }

  Widget _streakChip(String label) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: _accent.withValues(alpha: 0.3)),
    ),
    child: Text(label, style: const TextStyle(fontSize: 11)),
  );

  // ---------------- 赛道 / 日常 分段切换 ----------------

  Widget _modeSwitch(S s) {
    return Container(
      height: 44,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFF111113),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          _modeButton(s.t('赛道', 'Track'), MyDriveMode.track),
          const SizedBox(width: 4),
          _modeButton(s.t('日常', 'Daily'), MyDriveMode.street),
        ],
      ),
    );
  }

  Widget _modeButton(String label, MyDriveMode mode) {
    final selected = _mode == mode;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (_mode == mode) return;
          setState(() => _mode = mode);
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? _accent : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: selected ? Colors.white : Colors.white54,
            ),
          ),
        ),
      ),
    );
  }

  // ---------------- 卡片标题 ----------------

  Widget _cardHeader(String title, String subtitle, {String? trailing}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 3,
          height: 14,
          decoration: BoxDecoration(
            color: _accent,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 7),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 9.5,
                letterSpacing: 1.6,
                fontWeight: FontWeight.w700,
                color: Colors.white.withValues(alpha: 0.62),
              ),
            ),
            const SizedBox(height: 1),
            Text(
              subtitle,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ],
        ),
        const Spacer(),
        if (trailing != null)
          Text(
            trailing,
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
      ],
    );
  }

  Widget _card({required Widget child, EdgeInsets? padding}) {
    return Container(
      padding: padding ?? const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF141416),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
      ),
      child: child,
    );
  }

  // ---------------- 最速单圈 ----------------

  /// 最佳圈主卡（赛道成绩卡）——视觉参考：
  ///   Dragy —— 方格旗装饰；
  ///   F1 App —— 大数字仪表盘感；
  ///   Ferrari Team App —— 赛道成绩卡（细线分隔 + 赛道名加粗）。
  Widget _bestLapHero(BuildContext context, S s) {
    final b = widget.bestLap;
    final hero = Container(
      height: 190,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _accent.withValues(alpha: 0.45)),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_accent.withValues(alpha: 0.24), const Color(0xFF141416)],
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          // F1 App 风格：赛道地图轮廓（更亮一点）
          Positioned(
            right: -28,
            top: -12,
            bottom: -18,
            width: 238,
            child: CustomPaint(
              painter: _CircuitPainter(
                color: _accent.withValues(alpha: 0.34),
                strokeWidth: 2.4,
                closedLoop: true,
                outline: _outlineFor(widget.bestLap?.trackName ?? ''),
              ),
            ),
          ),
          // Dragy 风格：左侧方格旗竖条（终线延伸）
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 11,
            child: IgnorePointer(
              child: CustomPaint(
                painter: _CheckerStripePainter(
                  color: _accent.withValues(alpha: 0.55),
                  rows: 10,
                ),
              ),
            ),
          ),
          // Dragy 风格：右上角方格旗（终线）
          Positioned(
            right: 12,
            top: 10,
            child: _checkerFlag(size: 56, opacity: 0.14),
          ),
          Positioned(
            left: 26,
            right: 20,
            top: 12,
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: const Text(
                    'PB',
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                      color: Colors.white70,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(26, 13, 20, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'BEST LAP',
                      style: TextStyle(
                        fontSize: 9.5,
                        letterSpacing: 1.6,
                        fontWeight: FontWeight.w700,
                        color: Colors.white.withValues(alpha: 0.62),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      s.t('· 最佳圈', '· best'),
                      style: const TextStyle(
                        fontSize: 9.5,
                        letterSpacing: 1.2,
                        color: Colors.white38,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                if (b == null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 26),
                    child: Text(
                      s.t('还没有有效圈速，去赛道跑一圈', 'No valid lap yet. Hit the track.'),
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 13,
                      ),
                    ),
                  )
                else ...[
                  // F1 App 风格：大数字 tabular + 红色发光
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      b.time,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 52,
                        height: 1.0,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.5,
                        color: Colors.white,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        shadows: [
                          Shadow(
                            color: _accent.withValues(alpha: 0.62),
                            blurRadius: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  // Ferrari App 风格：赛道名加粗
                  Text(
                    b.trackName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    b.meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 10.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
          // Ferrari App 风格：底部细线分隔（成绩卡感）
          Positioned(
            left: 26,
            right: 20,
            bottom: 8,
            child: IgnorePointer(
              child: Container(
                height: 1,
                color: Colors.white.withValues(alpha: 0.10),
              ),
            ),
          ),
          if (b?.onTap != null)
            Positioned.fill(
              child: Material(
                color: Colors.transparent,
                child: InkWell(onTap: b!.onTap),
              ),
            ),
        ],
      ),
    );
    return hero;
  }

  // ---------------- 计时板 ----------------

  Widget _timingBoard(S s) {
    final list = widget.trackBests;
    return _card(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardHeader(
            'TIMING BOARD',
            s.t('各赛道最佳', 'Best per circuit'),
            trailing: '${list.length}',
          ),
          const SizedBox(height: 6),
          for (var i = 0; i < list.length; i++) ...[
            if (i > 0)
              Container(height: 1, color: Colors.white.withValues(alpha: 0.06)),
            _timingRow(list[i], i),
          ],
        ],
      ),
    );
  }

  /// 按赛道名从目录里取重绘轮廓；找不到返回 null（退回示意曲线）。
  List<Offset>? _outlineFor(String name) {
    final n = name.trim();
    if (n.isEmpty) return null;
    for (final t in allTracks) {
      if (t.nameCn == n ||
          t.nameEn == n ||
          n.contains(t.nameCn) ||
          t.nameCn.contains(n)) {
        if (t.outline.length < 2) return null;
        return [for (final p in t.outline) Offset(p.x, p.y)];
      }
    }
    return null;
  }

  Widget _timingRow(MyTrackBest t, int index) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: t.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: Text(
                  '${index + 1}'.padLeft(2, '0'),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: index == 0 ? _accent : Colors.white38,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              SizedBox(
                width: 46,
                height: 30,
                child: CustomPaint(
                  painter: _CircuitPainter(
                    color: Colors.white.withValues(alpha: 0.62),
                    strokeWidth: 1.5,
                    closedLoop: true,
                    variant: index,
                    outline: _outlineFor(t.trackName),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.trackName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      t.meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        color: Colors.white38,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                t.time,
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------- 四格统计条 ----------------

  Widget _statsStrip(List<MyStat> list) {
    final items = list.take(4).toList();
    return _card(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0)
              Container(
                width: 1,
                height: 26,
                color: Colors.white.withValues(alpha: 0.08),
              ),
            Expanded(
              child: Column(
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      items[i].value,
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    items[i].label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 9.5,
                      color: Colors.white54,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ---------------- 日常数据墙 ----------------

  /// 日常数据墙——视觉参考三合一：
  ///   Dragy —— 大读数 + 三列次级统计；
  ///   F1 App —— 仪表盘感（tabular 数字 + 红色发光 + 速度环装饰）；
  ///   Ferrari Team App —— 波浪线装饰 + 1-2-2 类布局的竖线分隔。
  Widget _statGrid(List<MyStat> list) {
    if (list.isEmpty) return const SizedBox.shrink();
    // 总里程作为数据墙主读数，其余真实统计收进同一面墙，避免四张孤立小卡。
    final primaryIndex = list.length > 1 ? 1 : 0;
    final primary = list[primaryIndex];
    final secondary = [
      for (var i = 0; i < list.length; i++)
        if (i != primaryIndex) list[i],
    ].take(3).toList();
    return _card(
      padding: EdgeInsets.zero,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 164,
              child: Stack(
                children: [
                  // F1 App 风格：深色渐变底
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            _accent.withValues(alpha: 0.18),
                            const Color(0xFF141416),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // F1 App 风格：赛道地图低透明度轮廓
                  Positioned(
                    right: -35,
                    top: -30,
                    width: 210,
                    height: 175,
                    child: CustomPaint(
                      painter: _CircuitPainter(
                        color: _accent.withValues(alpha: 0.28),
                        strokeWidth: 2.5,
                      ),
                    ),
                  ),
                  // F1 App 风格：速度环装饰（仪表盘感）
                  Positioned(
                    right: 6,
                    bottom: -6,
                    width: 120,
                    height: 70,
                    child: CustomPaint(
                      painter: _SpeedRingPainter(
                        accent: _accent,
                        progress: 0.72,
                      ),
                    ),
                  ),
                  // Ferrari App 风格：底部波浪线装饰
                  Positioned(
                    left: -10,
                    right: -10,
                    bottom: -16,
                    height: 60,
                    child: CustomPaint(
                      painter: _WaveLinePainter(
                        color: _accent.withValues(alpha: 0.42),
                        amplitude: 10,
                        frequency: 2.8,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            // F1 App 风格：红色 accent 小装饰点（起点线感）
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: _accent,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: _accent.withValues(alpha: 0.5),
                                    blurRadius: 6,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            const Text(
                              'DRIVING DISTANCE',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.8,
                              ),
                            ),
                          ],
                        ),
                        const Spacer(),
                        // F1 App 风格：大数字 tabular + 红色发光
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            primary.value,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 46,
                              height: 1,
                              fontWeight: FontWeight.w900,
                              color: Colors.white,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              shadows: [
                                Shadow(
                                  color: _accent.withValues(alpha: 0.45),
                                  blurRadius: 18,
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          primary.label,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(vertical: 16),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
                ),
              ),
              child: Row(
                children: [
                  for (var i = 0; i < secondary.length; i++) ...[
                    if (i > 0)
                      Container(
                        width: 1,
                        height: 32,
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    Expanded(child: _wallStat(secondary[i])),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _wallStat(MyStat stat) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              stat.value,
              maxLines: 1,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: _accent.withValues(alpha: 0.92),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            stat.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white54, fontSize: 10),
          ),
        ],
      ),
    );
  }

  // ---------------- 成就 ----------------

  Widget _badgesCard(S s) {
    final achieved = widget.achievements.where((a) => a.achieved).length;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardHeader(
            'BADGES',
            s.t('成就', 'Achievements'),
            trailing: '$achieved/${widget.achievements.length}',
          ),
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 12,
            children: [
              for (final a in widget.achievements) _achievementTile(a),
            ],
          ),
        ],
      ),
    );
  }

  Widget _achievementTile(MyAchievement a) {
    final p = a.achieved ? 1.0 : (a.progress ?? 0).clamp(0.0, 1.0);
    return SizedBox(
      width: 84,
      child: Column(
        children: [
          SizedBox(
            width: 64,
            height: 64,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 64,
                  height: 64,
                  child: CircularProgressIndicator(
                    value: p,
                    strokeWidth: 4,
                    strokeCap: StrokeCap.round,
                    backgroundColor: Colors.white.withValues(alpha: 0.08),
                    valueColor: AlwaysStoppedAnimation<Color>(
                      a.achieved ? _accent : _accent.withValues(alpha: 0.55),
                    ),
                  ),
                ),
                Icon(
                  a.achieved ? Icons.emoji_events : Icons.lock_outline,
                  size: 22,
                  color: a.achieved ? _accent : Colors.white30,
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            a.title,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              height: 1.25,
              fontWeight: a.achieved ? FontWeight.w600 : FontWeight.w400,
              color: a.achieved ? Colors.white : Colors.white38,
            ),
          ),
          if (!a.achieved && a.progress != null)
            Text(
              '${(p * 100).round()}%',
              style: TextStyle(
                fontSize: 10,
                color: _accent.withValues(alpha: 0.7),
              ),
            ),
        ],
      ),
    );
  }

  // ---------------- 维修区 ----------------

  Widget _pitCard(BuildContext context, S s) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF141416),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 8),
            child: _cardHeader('PIT', s.t('维修区', 'Pit lane')),
          ),
          _pitRow(
            icon: Icons.public,
            title: s.t('公开管理', 'Public'),
            value: s.t(
              '${widget.publicCount} 条公开 · 共 ${widget.totalTrips}',
              '${widget.publicCount} public · ${widget.totalTrips} total',
            ),
            onTap: widget.onOpenPublic,
          ),
          _pitRow(
            icon: Icons.star_border,
            title: s.t('收藏', 'Favorites'),
            value: '${widget.favoriteCount}',
            onTap: widget.onOpenFavorites,
          ),
          _pitRow(
            icon: Icons.bolt,
            title: s.t('动态', 'Posts'),
            value: '${widget.postCount}',
            onTap: widget.onOpenPosts,
          ),
          _cloudRow(context, s),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  Widget _pitRow({
    required IconData icon,
    required String title,
    required String value,
    VoidCallback? onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
            ),
          ),
          child: Row(
            children: [
              Icon(icon, size: 15, color: Colors.white54),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: Colors.white38,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              if (onTap != null) ...[
                const SizedBox(width: 4),
                const Icon(
                  Icons.chevron_right,
                  size: 16,
                  color: Colors.white24,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 云端同步行：与「我的」页同一口径（CloudService 本机队列）。
  Widget _cloudRow(BuildContext context, S s) {
    final svc = CloudService.instance;
    return FutureBuilder<void>(
      future: svc.initialized,
      builder: (context, snap) {
        final done = svc.doneCount;
        final pending = svc.pendingCount;
        final unsynced = (widget.cloudTotal - done - pending).clamp(
          0,
          widget.cloudTotal,
        );
        final waiting = pending + unsynced;
        final configured = svc.isConfigured;
        final value = !configured
            ? s.t('未配置', 'Not configured')
            : waiting == 0
            ? s.t('已上传 $done 条', '$done uploaded')
            : s.t('已上传 $done · 待上传 $waiting', '$done up · $waiting waiting');
        return Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: Colors.white.withValues(alpha: 0.06)),
            ),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.cloud_upload_outlined,
                size: 15,
                color: Colors.white54,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  s.t('云端同步', 'Cloud sync'),
                  style: const TextStyle(
                    fontSize: 13,
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: Colors.white38,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              if (widget.onUploadAll != null &&
                  configured &&
                  (waiting > 0 || widget.uploading)) ...[
                const SizedBox(width: 10),
                Material(
                  color: widget.uploading ? Colors.white12 : _accent,
                  borderRadius: BorderRadius.circular(999),
                  child: InkWell(
                    onTap: widget.uploading ? null : widget.onUploadAll,
                    borderRadius: BorderRadius.circular(999),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Text(
                        widget.uploading
                            ? s.t('上传中…', 'Uploading…')
                            : waiting == 0
                            ? s.t('全部已上传', 'All synced')
                            : s.t('上传', 'Upload'),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: widget.uploading
                              ? Colors.white54
                              : Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  // ---------------- 装饰：方格旗 ----------------

  Widget _checkerFlag({required double size, required double opacity}) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _CheckerPainter(
          color: Colors.white.withValues(alpha: opacity),
        ),
      ),
    );
  }
}

/// 环形赛道线：用固定比例的控制点画一条闭合/开口赛道，
/// 不同 [variant] 轻微变化，避免卡片图案完全一样。
class _CircuitPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;
  final bool closedLoop;
  final int variant;

  /// 真实赛道轮廓（归一化 0~1，来自 track_catalog 的重绘轮廓）。
  /// 有值时按原比例绘制，不再用 variant 的示意曲线。
  final List<Offset>? outline;

  const _CircuitPainter({
    required this.color,
    this.strokeWidth = 2,
    this.closedLoop = false,
    this.variant = 0,
    this.outline,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final path = Path();
    final points = outline;
    if (points != null && points.length >= 2) {
      // 等比缩放并居中：先取轮廓包围盒，再映射到画布内（留 6% 边距）。
      var minX = points.first.dx, maxX = points.first.dx;
      var minY = points.first.dy, maxY = points.first.dy;
      for (final p in points) {
        if (p.dx < minX) minX = p.dx;
        if (p.dx > maxX) maxX = p.dx;
        if (p.dy < minY) minY = p.dy;
        if (p.dy > maxY) maxY = p.dy;
      }
      final bw = (maxX - minX).clamp(1e-6, 1.0);
      final bh = (maxY - minY).clamp(1e-6, 1.0);
      final scale = (w * 0.88 / bw) < (h * 0.88 / bh)
          ? (w * 0.88 / bw)
          : (h * 0.88 / bh);
      final dx = (w - bw * scale) / 2 - minX * scale;
      final dy = (h - bh * scale) / 2 - minY * scale;
      path.moveTo(points.first.dx * scale + dx, points.first.dy * scale + dy);
      for (var i = 1; i < points.length; i++) {
        path.lineTo(points[i].dx * scale + dx, points[i].dy * scale + dy);
      }
      if (closedLoop) path.close();
    } else {
      switch (variant % 3) {
        case 0:
          path
            ..moveTo(w * 0.08, h * 0.72)
            ..cubicTo(
              w * 0.02,
              h * 0.38,
              w * 0.20,
              h * 0.16,
              w * 0.40,
              h * 0.22,
            )
            ..cubicTo(
              w * 0.58,
              h * 0.28,
              w * 0.56,
              h * 0.50,
              w * 0.70,
              h * 0.52,
            )
            ..cubicTo(
              w * 0.86,
              h * 0.54,
              w * 0.94,
              h * 0.34,
              w * 0.97,
              h * 0.22,
            )
            ..cubicTo(
              w * 1.00,
              h * 0.62,
              w * 0.86,
              h * 0.86,
              w * 0.64,
              h * 0.86,
            )
            ..cubicTo(
              w * 0.40,
              h * 0.86,
              w * 0.28,
              h * 0.66,
              w * 0.08,
              h * 0.72,
            );
          break;
        case 1:
          path
            ..moveTo(w * 0.10, h * 0.30)
            ..cubicTo(
              w * 0.24,
              h * 0.06,
              w * 0.58,
              h * 0.10,
              w * 0.66,
              h * 0.30,
            )
            ..cubicTo(
              w * 0.74,
              h * 0.50,
              w * 0.52,
              h * 0.56,
              w * 0.54,
              h * 0.72,
            )
            ..cubicTo(
              w * 0.56,
              h * 0.90,
              w * 0.86,
              h * 0.92,
              w * 0.92,
              h * 0.70,
            )
            ..cubicTo(
              w * 0.96,
              h * 0.54,
              w * 0.82,
              h * 0.44,
              w * 0.70,
              h * 0.52,
            );
          break;
        default:
          path
            ..moveTo(w * 0.06, h * 0.60)
            ..cubicTo(
              w * 0.10,
              h * 0.20,
              w * 0.44,
              h * 0.08,
              w * 0.62,
              h * 0.24,
            )
            ..cubicTo(
              w * 0.80,
              h * 0.40,
              w * 0.58,
              h * 0.54,
              w * 0.66,
              h * 0.70,
            )
            ..cubicTo(
              w * 0.74,
              h * 0.86,
              w * 0.94,
              h * 0.80,
              w * 0.95,
              h * 0.58,
            )
            ..cubicTo(
              w * 0.96,
              h * 0.42,
              w * 0.84,
              h * 0.34,
              w * 0.72,
              h * 0.44,
            );
          break;
      }
      if (closedLoop) path.close();
    }
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_CircuitPainter old) =>
      old.color != color ||
      old.strokeWidth != strokeWidth ||
      old.closedLoop != closedLoop ||
      old.variant != variant ||
      old.outline != outline;
}

/// 方格旗：右上角装饰，四格棋盘格。
class _CheckerPainter extends CustomPainter {
  final Color color;
  const _CheckerPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    const cells = 4;
    final cw = size.width / cells;
    final ch = size.height / cells;
    for (var r = 0; r < cells; r++) {
      for (var c = 0; c < cells; c++) {
        if ((r + c).isEven) {
          canvas.drawRect(Rect.fromLTWH(c * cw, r * ch, cw, ch), paint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_CheckerPainter old) => old.color != color;
}

// ---------------------------------------------------------------------------
// 下面三个 CustomPainter 是 1.5.8 视觉强化新加的装饰，参考：
//   Dragy —— 方格旗竖条（_CheckerStripePainter）
//   F1 App —— 速度环 / 仪表盘感（_SpeedRingPainter）
//   Ferrari Team App —— 赛道波浪线（_WaveLinePainter）
// ---------------------------------------------------------------------------

/// 竖向方格旗条：贴在卡片右边缘，一条细长的黑白交替方格，
/// 作为 Dragy 风格的终线装饰。宽度一般 10~14px。
class _CheckerStripePainter extends CustomPainter {
  final Color color;
  final int rows;
  const _CheckerStripePainter({required this.color, this.rows = 10});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rh = h / rows;
    final paint = Paint()..color = color;
    for (var r = 0; r < rows; r++) {
      if (r.isEven) {
        canvas.drawRect(Rect.fromLTWH(0, r * rh, w, rh), paint);
      }
    }
    // 细亮边
    canvas.drawLine(
      Offset(w - 0.5, 0),
      Offset(w - 0.5, h),
      Paint()
        ..color = color.withValues(alpha: 0.55)
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_CheckerStripePainter old) =>
      old.color != color || old.rows != rows;
}

/// 赛道波浪线：Ferrari Team App 风格，用 3 条不同厚度的缓波曲线
/// 叠加，营造"赛道延伸"的装饰感。
class _WaveLinePainter extends CustomPainter {
  final Color color;
  final double amplitude;
  final double frequency;
  const _WaveLinePainter({
    required this.color,
    this.amplitude = 14,
    this.frequency = 3.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final layers = [
      _Layer(thickness: 2.2, alpha: 1.0, yOffset: h * 0.55),
      _Layer(thickness: 1.4, alpha: 0.65, yOffset: h * 0.62),
      _Layer(thickness: 1.0, alpha: 0.40, yOffset: h * 0.48),
    ];
    for (final l in layers) {
      final path = Path()..moveTo(0, l.yOffset);
      for (var x = 0.0; x <= w; x += 2) {
        final t = x / w;
        final y =
            l.yOffset +
            amplitude *
                (1 - (x - w * 0.5).abs() / (w * 0.6)) *
                (0.55 + 0.45 * math.sin(frequency * t * 3.14159));
        path.lineTo(x, y.clamp(0.0, h));
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = l.thickness
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = color.withValues(alpha: l.alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_WaveLinePainter old) =>
      old.color != color ||
      old.amplitude != amplitude ||
      old.frequency != frequency;
}

class _Layer {
  final double thickness;
  final double alpha;
  final double yOffset;
  const _Layer({
    required this.thickness,
    required this.alpha,
    required this.yOffset,
  });
}

/// 速度环：F1 仪表盘风格的半圆环仪表，红色弧段表示"当前接近上限"，
/// 纯装饰，数值固定为 0.72（表示 72%），让数据卡有仪表盘感。
class _SpeedRingPainter extends CustomPainter {
  final Color accent;
  final double progress; // 0~1
  const _SpeedRingPainter({required this.accent, this.progress = 0.72});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w * 0.50;
    final cy = h * 0.52;
    final r = (w < h ? w : h) * 0.32;
    // 底色弧（浅灰）
    final bgPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..color = Colors.white.withValues(alpha: 0.14);
    canvas.drawArc(
      Rect.fromCircle(center: Offset(cx, cy), radius: r),
      3.14159, // 180°
      3.14159, // 扫过 180°（下半圆）
      false,
      bgPaint,
    );
    // 红色进度弧（上半圆反过来扫）
    final fgPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        startAngle: 3.14159,
        endAngle: 3.14159 + 3.14159,
        colors: [
          accent.withValues(alpha: 0.10),
          accent.withValues(alpha: 0.75),
        ],
      ).createShader(Rect.fromCircle(center: Offset(cx, cy), radius: r));
    canvas.drawArc(
      Rect.fromCircle(center: Offset(cx, cy), radius: r),
      3.14159,
      3.14159 * progress.clamp(0.0, 1.0),
      false,
      fgPaint,
    );
  }

  @override
  bool shouldRepaint(_SpeedRingPainter old) =>
      old.accent != accent || old.progress != progress;
}
