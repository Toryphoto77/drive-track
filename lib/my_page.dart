import 'dart:io';

import 'package:flutter/material.dart';

import 'app_bar_style.dart';

import 'app_locale.dart';
import 'card_style.dart';
import 'cloud_page.dart';
import 'empty_hud.dart';
import 'cloud_service.dart';
import 'home_layout.dart';
import 'track_widgets.dart';
import 'vehicle_brand_logo.dart';
import 'vehicle_markers.dart';
import 'vehicle_profile.dart';

/// 全新个人页（v0.1.3 分工：个人页 UI 重做）。
///
/// 规则：
/// - 数据全部由构造函数传入，不引用 main.dart 的任何类；
/// - 社交数字只显示传入的真实本机数字：为 0 时显示“暂无”，不编数；
/// - 分组卡：资料 / 数据各一张大卡；行程、动态、收藏、成就按分区
///   合并进一张列表卡，行间用细分隔线，不再每行一张小卡片堆叠；
///   统一圆角 26、卡片间距 12、按钮统一药丸、横条统一细圆角进度条
///   （高 4）配主题色，不出现参差不齐的裸 Text 行；
/// - 本文件只提供 widget，不做任何存储、网络与删除旧文案的操作；
///   替换旧 _buildMyPage 与删除旧提示文案由总协调负责。
///
/// 主题：黑底 + 法拉利红（默认 #E10600，可由 [accentColor] 覆盖，
/// 与设置页主题色保持一致的传入方式）。

/// 个人页分区：行程 / 动态 / 收藏 / 成就。
enum MyPageSection { trips, posts, favorites, achievements }

/// 个人页数据视图：赛道模式 / 日常驾驶。
/// v1.7.2：两种模式的数据不再摊在同一页，用顶部按钮切换后分别展示。
enum MyDriveMode { track, street }

extension MyDriveModeLabel on MyDriveMode {
  String label(S s) => switch (this) {
    MyDriveMode.track => s.t('赛道模式', 'Track'),
    MyDriveMode.street => s.t('日常驾驶', 'Daily'),
  };
}

extension MyPageSectionLabel on MyPageSection {
  String get label => switch (this) {
    MyPageSection.trips => '行程',
    MyPageSection.posts => '动态',
    MyPageSection.favorites => '收藏',
    MyPageSection.achievements => '成就',
  };
}

/// 一条统计：[progress] 为 0..1 的真实进度（例如里程相对目标），
/// 为 null 时不画进度条，绝不由 widget 自己编造进度。
class MyStat {
  final String label;
  final String value;
  final double? progress;
  const MyStat({required this.label, required this.value, this.progress});
}

/// 行程 / 动态 / 收藏共用的行数据（由调用方传入已过滤的真实列表）。
class MyTripItem {
  final String id;
  final String title;
  final String subtitle;
  final bool isFavorite;
  final bool isPublic;
  final VoidCallback? onTap;
  final VoidCallback? onToggleFavorite;
  final VoidCallback? onTogglePublic;
  const MyTripItem({
    required this.id,
    required this.title,
    required this.subtitle,
    this.isFavorite = false,
    this.isPublic = false,
    this.onTap,
    this.onToggleFavorite,
    this.onTogglePublic,
  });
}

/// 一条成就：[achieved] 由调用方按本机真实行程条件算出；
/// [progress] 为 0..1 的真实进度，为 null 时只显示达成 / 未达成。
/// [iconName] 可选图标/emoji，[desc] 可选富文本描述。
class MyAchievement {
  final String title;
  final bool achieved;
  final double? progress;
  final String? iconName;
  final String? desc;
  const MyAchievement({
    required this.title,
    required this.achieved,
    this.progress,
    this.iconName,
    this.desc,
  });
}

/// 我的页顶部的“最佳圈速”摘要：赛道名 / 时间 / 副信息（日期、车型）。
/// 只展示调用方传入的真实最佳圈，没有就不显示这张卡，不编圈速。
///
/// 第 7 项：附带归一化赛道轮廓、分段点与各分段最佳时间，
/// 用于在成绩卡上画完整赛道图并按分段着色标注。
class MyBestLap {
  final String trackName;
  final String time;
  final String meta;
  final VoidCallback? onTap;
  final List<Offset> outline;
  final List<Offset> sectorPoints;
  final List<int?> sectorBestMs;
  const MyBestLap({
    required this.trackName,
    required this.time,
    required this.meta,
    this.onTap,
    this.outline = const <Offset>[],
    this.sectorPoints = const <Offset>[],
    this.sectorBestMs = const <int?>[],
  });
}

/// “各赛道最佳圈速”列表里的一行：赛道名 / 最快圈 / 副信息（次数、日期）。
class MyTrackBest {
  final String trackName;
  final String time;
  final String meta;
  final VoidCallback? onTap;
  const MyTrackBest({
    required this.trackName,
    required this.time,
    required this.meta,
    this.onTap,
  });
}

/// 编辑页回传的结果：用户名 / 简介 / 头像本机路径 / 扩展资料，由
/// 总协调持久化（写回 profile.json 的同名字段）并同步云端公开资料。
/// 邮箱仅存本机，不发服务器。
class ProfileEditResult {
  final String username;
  final String bio;
  final String? avatarPath;
  final String email;
  final String gender;
  final String birthday;
  final String industry;
  final String vehicleBrand;
  final String vehicleModel;
  const ProfileEditResult({
    required this.username,
    required this.bio,
    this.avatarPath,
    this.email = '',
    this.gender = '',
    this.birthday = '',
    this.industry = '',
    this.vehicleBrand = '',
    this.vehicleModel = '',
  });
}

class MyPage extends StatefulWidget {
  /// 头像本机文件路径；为 null 或文件不存在时显示默认头像图标。
  final String? avatarPath;
  final String username;
  final String userId;
  final String bio;

  /// v1.0.7：邮箱（本机存储，见 ProfileEditResult 说明）。
  final String email;

  /// v1.8.6：编辑页收集但此前未在主页展示的资料字段。空串 = 未填写，
  /// 不显示对应标签，避免主页一片“—”。
  final String gender;
  final String birthday;
  final String industry;
  final String vehicleBrand;
  final String vehicleModel;

  /// 编辑入口：v1.5.1 起点“编辑”推全页编辑页（ProfileEditPage），
  /// 不再在卡片内展开编辑器、不再弹对话框。
  final VoidCallback? onEditProfile;

  /// 空态主操作：去首页开始记录。
  final VoidCallback? onStartRecording;

  /// 打开底栏「记录」（index 2）。个人页的行程区只做公开开关，
  /// 完整行程列表在记录页。
  final VoidCallback? onOpenTripsTab;

  /// 统计卡：调用方传入（行程数 / 总里程 / 总时长 / 平均评分等）。
  final List<MyStat> stats;

  /// v0.1.7 当月汇总统计（可选）：传了才在统计卡下方另起一张
  /// 当月卡，不挤进原有统计行；[monthlyNote] 为当月卡下方的口径说明。
  final List<MyStat> monthlyStats;
  final String monthlyNote;

  /// 最佳圈速摘要（null = 没有真实赛道圈速，不显示这张卡）。
  final MyBestLap? bestLap;

  /// 各赛道最佳圈速（调用方已排序、截断）。
  final List<MyTrackBest> trackBests;

  /// 一键上传本机行程到云端；null = 未提供入口。
  final VoidCallback? onUploadAll;

  /// 上传进行中：按钮置灰并显示“上传中…”。
  final bool uploading;

  /// 本机真实行程总数（用于算“待上传”条数，不编数）。
  final int cloudTotal;

  /// 赛道模式统计（赛道行程数 / 赛道里程 / 赛道用时 / 最快圈速）。
  /// TEST71 起本页不再展示这四格卡（与顶部最佳圈卡重复），字段保留以
  /// 兼容调用方与数据口径，不影响个人主页 / 分析页继续使用该数据。
  final List<MyStat> trackStats;

  final List<MyTripItem> trips;
  final List<MyTripItem> posts;
  final List<MyTripItem> favorites;
  final List<MyAchievement> achievements;

  final MyPageSection initialSection;
  final ValueChanged<MyPageSection>? onSectionChanged;
  final Color accentColor;

  /// 默认座驾与当前外观选择。模型使用本机三维网格，不冒充精确车型复刻。
  final VehicleProfile? vehicle;
  final VehicleMarkerSelection vehicleSelection;

  /// 整个座驾展示区进入车库；没有车辆时同一位置显示添加空态。
  final VoidCallback? onOpenGarage;
  final int garageCount;

  /// 车库内全部车辆，用于卡片内左右滑动切换。未传时回退到 [vehicle]
  /// 单辆；空列表时显示添加空态。
  final List<VehicleProfile> vehicles;

  const MyPage({
    super.key,
    this.avatarPath,
    required this.username,
    required this.userId,
    required this.bio,
    this.email = '',
    this.gender = '',
    this.birthday = '',
    this.industry = '',
    this.vehicleBrand = '',
    this.vehicleModel = '',
    this.onEditProfile,
    this.onStartRecording,
    this.onOpenTripsTab,
    required this.stats,
    this.monthlyStats = const [],
    this.monthlyNote = '',
    this.bestLap,
    this.trackBests = const [],
    this.onUploadAll,
    this.uploading = false,
    this.cloudTotal = 0,
    this.trackStats = const [],
    required this.trips,
    required this.posts,
    required this.favorites,
    required this.achievements,
    this.initialSection = MyPageSection.trips,
    this.onSectionChanged,
    this.accentColor = const Color(0xFFE10600),
    this.vehicle,
    this.vehicleSelection = const VehicleMarkerSelection(),
    this.onOpenGarage,
    this.garageCount = 0,
    this.vehicles = const [],
  });

  @override
  State<MyPage> createState() => _MyPageState();
}

class _MyPageState extends State<MyPage> {
  late MyPageSection _section = widget.initialSection;

  /// 默认视图：有真实赛道圈速时先看赛道，否则先看日常驾驶。
  late MyDriveMode _mode = widget.bestLap == null
      ? MyDriveMode.street
      : MyDriveMode.track;

  /// 车库多车左右滑动：只在本页持有 controller，退出即释放。
  /// 一次只显示一辆，滑动切换；不展示车辆剪影图。
  final PageController _garageController = PageController(viewportFraction: 0.92);
  int _garagePage = 0;

  @override
  void dispose() {
    _garageController.dispose();
    super.dispose();
  }

  void _selectMode(MyDriveMode mode) {
    if (_mode == mode) return;
    setState(() => _mode = mode);
  }

  @override
  void didUpdateWidget(covariant MyPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // v0.1.7 菜单“收藏”跳转必需：已在我的页时，父级 initialSection
    // 变化（如切到收藏分区）同步到内部 _section；否则只改 myTab
    // 不会切换已挂载页面的分区。
    if (widget.initialSection != oldWidget.initialSection) {
      _section = widget.initialSection;
    }
  }

  // v1.0.2 卡片统一：大卡 #1E1E1E、圆角 26、细亮边框（见 card_style.dart）。

  void _select(MyPageSection section) {
    setState(() => _section = section);
    widget.onSectionChanged?.call(section);
  }

  Widget _card({required Widget child, EdgeInsets? padding}) {
    return DriveTrackCard(
      padding: padding ?? const EdgeInsets.all(16),
      child: child,
    );
  }

  /// 列表分组卡：一张卡装多行，行间用细线分隔，替代每行一张小卡。
  Widget _groupCard(List<Widget> children) {
    return _card(
      padding: EdgeInsets.zero,
      child: ClipRRect(
        borderRadius: CardStyle.cardBorderRadius,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }

  /// 组内分隔线：左侧缩进 14，右侧贯通，和行内容对齐。
  Widget _dividerLine() {
    return Container(
      height: 1,
      margin: const EdgeInsets.only(left: 14),
      color: Colors.white.withValues(alpha: 0.06),
    );
  }

  /// 细圆角进度条：高 4，底色白 12%，前景主题色，进度 clamp 到 0..1。
  Widget _thinBar(double progress) {
    final p = progress.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: Container(
        height: 4,
        color: Colors.white12,
        child: Align(
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: p,
            child: Container(color: widget.accentColor),
          ),
        ),
      ),
    );
  }

  /// 药丸按钮：选中态红底黑字，未选中态黑底白字 + 白 12% 边框。
  /// 注意：本方法不包 Expanded（避免放进 SizedBox 等非 Flex 父级时
  /// 报错）；需要均分宽度的场景由调用方在外层包 Expanded。
  Widget _pillButton({
    required String label,
    required bool selected,
    required VoidCallback? onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            // v1.0.3：选中态用当前主题色（默认法拉利红），不再写死截图蓝；
            // 未选中边框用统一细亮边框。
            color: selected ? CardStyle.accent(context) : Colors.black54,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? CardStyle.accent(context)
                  : CardStyle.borderColor,
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: selected ? Colors.white : Colors.white,
              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }

  Widget _avatar() {
    final path = widget.avatarPath;
    final file = path != null && path.isNotEmpty ? File(path) : null;
    final hasFile = file != null && file.existsSync();
    return Container(
      // 72 → 60：个人页重做后头部只保留身份信息，不靠大头像撑高度。
      width: 60,
      height: 60,
      // v1.7.0：去掉主题色描边——头像本身已是圆形照片/图标，外加一圈
      // 红框在深色背景上显得突兀；未上传头像时靠黑色底区分边界。
      decoration: const BoxDecoration(shape: BoxShape.circle),
      child: ClipOval(
        child: hasFile
            ? Image.file(file, fit: BoxFit.cover)
            : Container(
                color: Colors.black54,
                child: Icon(Icons.person, size: 30, color: widget.accentColor),
              ),
      ),
    );
  }

  /// 资料卡右上角的小图标操作（编辑资料等），比文字药丸更省横向空间。
  Widget _iconAction({
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    return Tooltip(
      message: label,
      child: Semantics(
        label: label,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: CardStyle.borderColor),
              ),
              child: Icon(icon, size: 18, color: Colors.white70),
            ),
          ),
        ),
      ),
    );
  }

  /// 资料卡内的社交行：公开动态 / 关注 / 粉丝。
  ///
  /// 与资料卡合并为一张卡，不再单独占一张卡片。不编造数据：动态数取
  /// 本机公开行程（posts）；关注 / 粉丝云端暂无接口，显示 0。
  Widget _socialCells(S s) {
    Widget cell(String value, String label, {bool muted = false}) => Expanded(
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.bold,
              color: muted ? Colors.white38 : Colors.white,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
        ],
      ),
    );
    return Row(
      children: [
        cell('${widget.posts.length}', s.t('公开动态', 'Posts')),
        Container(width: 1, height: 28, color: CardStyle.borderColor),
        cell('0', s.t('关注', 'Following'), muted: true),
        Container(width: 1, height: 28, color: CardStyle.borderColor),
        cell('0', s.t('粉丝', 'Followers'), muted: true),
      ],
    );
  }

  /// 个人页头部（重做）：头像 + 名字/ID + 编辑图标一行；简介与邮箱
  /// 单行截断，资料标签只在填写过时出现。座驾从卡内 178px 大展示
  /// 拆成独立的紧凑入口行（见 [_vehicleShowcase]），首屏能直接看到
  /// 数据区与分区切换，不用先滚过一整屏资料。
  Widget _profileCard() {
    final s = S.of(context);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _avatar(),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.username,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'ID · ${widget.userId}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // 编辑仍推全页编辑页，只是入口从文字药丸改成图标按钮。
              _iconAction(
                icon: Icons.edit_outlined,
                label: s.t('编辑资料', 'Edit profile'),
                onTap: widget.onEditProfile,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            widget.bio.isEmpty
                ? s.t('暂无简介，点编辑添加', 'No bio yet. Tap edit.')
                : widget.bio,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: widget.bio.isEmpty ? Colors.white38 : Colors.white70,
              fontSize: 12,
            ),
          ),
          if (widget.email.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              widget.email,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white54, fontSize: 11),
            ),
          ],
          // 展示编辑页已收集的资料（性别 / 生日 / 行业 / 座驾），未填不占位。
          if (_hasProfileInfo) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 6, children: _infoChips()),
          ],
          // 社交行合并进资料卡：细线分隔，不再单独占一张卡片。
          const SizedBox(height: 12),
          Container(height: 1, color: Colors.white.withValues(alpha: 0.06)),
          const SizedBox(height: 12),
          _socialCells(s),
        ],
      ),
    );
  }

  bool get _hasProfileInfo =>
      widget.gender.isNotEmpty ||
      widget.birthday.isNotEmpty ||
      widget.industry.isNotEmpty ||
      (widget.vehicleBrand.isNotEmpty || widget.vehicleModel.isNotEmpty);

  List<Widget> _infoChips() {
    final entries = <(IconData, String)>[
      if (widget.gender.isNotEmpty) (Icons.person_outline, widget.gender),
      if (widget.birthday.isNotEmpty) (Icons.cake_outlined, widget.birthday),
      if (widget.industry.isNotEmpty) (Icons.work_outline, widget.industry),
      if (widget.vehicleBrand.isNotEmpty || widget.vehicleModel.isNotEmpty)
        (
          Icons.directions_car,
          [
            widget.vehicleBrand,
            widget.vehicleModel,
          ].where((e) => e.isNotEmpty).join(' '),
        ),
    ];
    return entries
        .map(
          (e) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: Colors.white12),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(e.$1, size: 13, color: Colors.white54),
                const SizedBox(width: 5),
                Text(
                  e.$2,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
        )
        .toList();
  }

  /// 「我的车库」入口：一次展示一辆车，绑定多辆（汽车 / 摩托）时左右
  /// 滑动切换，底部小圆点提示当前位置；不再展示车辆剪影图。
  /// 没有车辆时同一位置显示添加空态。整块点按仍进入车库管理页。
  Widget _vehicleShowcase(S s) {
    final accent = widget.accentColor;
    // 车库列表以传入的车辆为准；未传列表时回退到单辆 vehicle（兼容旧调用）。
    final cars = widget.vehicles.isNotEmpty
        ? widget.vehicles
        : (widget.vehicle == null
              ? const <VehicleProfile>[]
              : <VehicleProfile>[widget.vehicle!]);
    final total = cars.isEmpty ? widget.garageCount : cars.length;

    Widget carInfo(VehicleProfile v) {
      final brandModel = [v.brand, v.model]
          .where((e) => e != null && e.trim().isNotEmpty)
          .map((e) => e!.trim())
          .join(' ');
      final name = brandModel.isNotEmpty ? brandModel : v.name;
      final detail = [
        v.mode == VehicleMode.moto ? s.t('摩托', 'Moto') : s.t('汽车', 'Car'),
        if (v.trimName != null && v.trimName!.trim().isNotEmpty)
          v.trimName!.trim(),
        if (v.modelYear != null && v.modelYear!.trim().isNotEmpty)
          v.modelYear!.trim(),
        if (v.hasConsumption)
          '${v.consumptionLPer100Km!.toStringAsFixed(1)} L/100km',
      ].join(' · ');
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          VehicleBrandLogo(brand: v.brand, size: 44),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              // 不写 mainAxisSize 时 Column 默认 max，在 Row 里会撑满
              // 车标 44px 的高度、内容靠上排、底部留白，视觉上车标就
              // “偏下”。设为 min 后整块文字按自身高度在 Row 里居中。
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name.isEmpty ? s.t('我的车辆', 'My vehicle') : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  detail.isEmpty ? s.t('查看车辆档案', 'View vehicle') : detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: widget.onOpenGarage,
        borderRadius: BorderRadius.circular(14),
        child: Ink(
          key: const ValueKey('my-vehicle-showcase'),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.035),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    s.t('我的车库', 'My garage'),
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (cars.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        s.t('当前车辆', 'Current'),
                        style: TextStyle(color: accent, fontSize: 10),
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (total > 1)
                    Text(
                      s.t(
                        '${_garagePage + 1}/$total 辆 · 左右滑动',
                        '${_garagePage + 1}/$total · swipe',
                      ),
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 11,
                      ),
                    ),
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: Colors.white38,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (cars.isEmpty)
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.035),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Icon(Icons.add, size: 22, color: accent),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.t('添加我的第一辆车', 'Add my first vehicle'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            s.t('建立车辆档案，记录更贴近实车', 'Add a vehicle profile'),
                            style: const TextStyle(
                              color: Colors.white38,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                )
              else ...[
                SizedBox(
                  height: 56,
                  child: PageView.builder(
                    controller: _garageController,
                    itemCount: cars.length,
                    onPageChanged: (i) => setState(() => _garagePage = i),
                    itemBuilder: (context, i) => Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: carInfo(cars[i]),
                    ),
                  ),
                ),
                if (cars.length > 1) ...[
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var i = 0; i < cars.length; i++)
                        Container(
                          width: i == _garagePage ? 14 : 5,
                          height: 5,
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          decoration: BoxDecoration(
                            color: i == _garagePage
                                ? accent
                                : Colors.white24,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 数据卡：累计统计 + 本月汇总合并进同一张大卡，中间细线分隔；
  /// 两张表都是调用方传入的真实数据，不在这里计算或补数。
  Widget _statsCard() {
    final hasMonthly = widget.monthlyStats.isNotEmpty;
    if (widget.stats.isEmpty && !hasMonthly) return const SizedBox.shrink();
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.stats.isNotEmpty)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < widget.stats.length; i++) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      children: [
                        // v0.1.9 总里程不换行：数字与单位同一行——maxLines 1
                        // + softWrap false 禁止在空格处折行，FittedBox
                        // scaleDown 在栏宽内自适应缩小字号，不截断、不把
                        // 单位挤到下一行。千分位分组由调用方负责。
                        SizedBox(
                          width: double.infinity,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              widget.stats[i].value,
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                              ),
                              maxLines: 1,
                              softWrap: false,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.stats[i].label,
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 12,
                          ),
                        ),
                        if (widget.stats[i].progress != null) ...[
                          const SizedBox(height: 8),
                          _thinBar(widget.stats[i].progress!),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          if (hasMonthly) ...[
            if (widget.stats.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(height: 1, color: Colors.white.withValues(alpha: 0.06)),
              const SizedBox(height: 10),
            ],
            Text(
              '本月汇总',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Colors.white70,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < widget.monthlyStats.length; i++) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      children: [
                        SizedBox(
                          width: double.infinity,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              widget.monthlyStats[i].value,
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                              ),
                              maxLines: 1,
                              softWrap: false,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.monthlyStats[i].label,
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
            if (widget.monthlyNote.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                widget.monthlyNote,
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
            ],
          ],
        ],
      ),
    );
  }

  /// 最佳圈速卡（赛道模式的“战果”）：赛道名 + 大号圈速 + 日期/车型。
  /// 没有真实圈速时给一张空态卡，引导去赛道记录一圈，不编数字。
  Widget _bestLapCard() {
    final s = S.of(context);
    final b = widget.bestLap;
    final accent = CardStyle.accent(context);
    if (b == null) {
      return _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.timer_outlined, size: 20, color: accent),
                ),
                const SizedBox(width: 12),
                Text(
                  s.t('最佳圈速', 'Best lap'),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              s.t('还没有赛道圈速', 'No lap times yet'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            Text(
              s.t(
                '在赛道模式下跑完一圈，这里会自动记录你的最快圈。',
                'Run a lap in track mode and your best lap shows up here.',
              ),
              style: const TextStyle(color: Colors.white38, fontSize: 12),
            ),
            if (widget.onStartRecording != null) ...[
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: widget.onStartRecording,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(color: accent.withValues(alpha: 0.6)),
                    minimumSize: const Size.fromHeight(42),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: Text(s.t('去赛道跑一圈', 'Record a lap')),
                ),
              ),
            ],
          ],
        ),
      );
    }
    final body = Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: CardStyle.cardColor,
        borderRadius: CardStyle.cardBorderRadius,
        // 最佳圈本身是主角，不再用整圈主题色描边制造告警感。
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.flag_outlined, size: 20, color: accent),
              ),
              const SizedBox(width: 10),
              Text(
                s.t('最佳圈速', 'Best lap'),
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  b.trackName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                b.time,
                style: const TextStyle(
                  fontSize: 38,
                  height: 1,
                  fontWeight: FontWeight.bold,
                  letterSpacing: -1,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Text(
                  'BEST',
                  style: TextStyle(
                    color: accent,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            b.meta,
            style: const TextStyle(color: Colors.white38, fontSize: 12),
          ),
          // 第 7 项：完整赛道图 + 分段着色 + 各分段最佳时间。
          if (b.outline.length >= 3) ...[
            const SizedBox(height: 14),
            SizedBox(
              height: 1,
              child: ColoredBox(color: Colors.white.withValues(alpha: 0.06)),
            ),
            const SizedBox(height: 10),
            BestLapSectorMap(
              outline: b.outline,
              sectorPoints: b.sectorPoints,
              sectorBestMs: b.sectorBestMs,
              height: 140,
              showCaption: true,
            ),
          ],
        ],
      ),
    );
    if (b.onTap == null) return body;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: b.onTap,
        borderRadius: CardStyle.cardBorderRadius,
        child: body,
      ),
    );
  }

  /// 各赛道最佳圈速：一行一条，名次用序号，时间为右对齐等宽数字。
  Widget _trackBestCard() {
    if (widget.trackBests.isEmpty) return const SizedBox.shrink();
    final s = S.of(context);
    final accent = CardStyle.accent(context);
    return _groupCard([
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
        child: Row(
          children: [
            Text(
              s.t('各赛道最佳圈速', 'Best laps by track'),
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
            ),
            const Spacer(),
            Text(
              '${widget.trackBests.length}',
              style: const TextStyle(color: Colors.white38, fontSize: 12),
            ),
          ],
        ),
      ),
      for (var i = 0; i < widget.trackBests.length; i++) ...[
        _dividerLine(),
        InkWell(
          onTap: widget.trackBests[i].onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 11, 16, 11),
            child: Row(
              children: [
                SizedBox(
                  width: 22,
                  child: Text(
                    '${i + 1}',
                    style: TextStyle(
                      color: i < 3 ? accent : Colors.white38,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.trackBests[i].trackName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.trackBests[i].meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white38,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  widget.trackBests[i].time,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ]);
  }

  /// 云端卡（重做）：管理入口与上传动作压到同一行——点整行进云端页，
  /// 右侧图标按钮直接上传。计数仍只取 CloudService 的真实状态，不编数。
  Widget _cloudCard() {
    final s = S.of(context);
    final svc = CloudService.instance;
    final accent = CardStyle.accent(context);
    return FutureBuilder<void>(
      future: svc.initialized,
      builder: (context, snap) {
        final done = svc.doneCount;
        final pending = svc.pendingCount;
        final failed = svc.failedCount;
        // 本机还没进队列的行程也算“待上传”，这样首装后按钮就能用。
        final unsynced = (widget.cloudTotal - done - pending).clamp(
          0,
          widget.cloudTotal,
        );
        final waiting = pending + unsynced;
        final configured = svc.isConfigured;
        final subtitle = !configured
            ? s.t('云端未配置 · 登录后可上传', 'Cloud not configured')
            : waiting == 0 && failed == 0
            ? s.t('已上传 $done 条 · 全部同步', '$done uploaded · all synced')
            : s.t(
                '已上传 $done 条 · 待上传 $waiting 条 · 失败 $failed 条',
                '$done uploaded · $waiting waiting · $failed failed',
              );
        final canUpload = configured && !widget.uploading && waiting > 0;
        return _card(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: InkWell(
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const CloudPage()),
              );
            },
            borderRadius: BorderRadius.circular(14),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    Icons.cloud_upload_outlined,
                    size: 19,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.t('云端同步', 'Cloud sync'),
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white38,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.onUploadAll != null) ...[
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 34,
                    height: 34,
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      tooltip: widget.uploading
                          ? s.t('上传中', 'Uploading')
                          : s.t('上传 $waiting 条', 'Upload $waiting'),
                      icon: widget.uploading
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white70,
                              ),
                            )
                          : Icon(Icons.cloud_upload, size: 18, color: accent),
                      onPressed: canUpload ? widget.onUploadAll : null,
                    ),
                  ),
                ],
                const Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: Colors.white38,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 分区分段控件（v1.5.1 重做，替代旧的四个独立药丸）：
  /// - 旧药丸的文字错位：标签与数字拼在同一个 Text 里（'行程 12'），
  ///   中文与数字混排时基线不一致、看起来错位；现标签与数字分开
  ///   两个 Text、同一行居中，窄屏下 FittedBox 等比缩小不断行；
  /// - 每段 Expanded 均分、内容用 alignment.center + textAlign.center
  ///   双重居中。
  Widget _sectionBar() {
    final s = S.of(context);
    final achieved = widget.achievements.where((a) => a.achieved).length;
    final values = MyPageSection.values;
    final index = values.indexOf(_section);
    (String, String) parts(MyPageSection section) => switch (section) {
      MyPageSection.trips => (s.t('行程', 'Trips'), '${widget.trips.length}'),
      MyPageSection.posts => (s.t('动态', 'Feed'), '${widget.posts.length}'),
      MyPageSection.favorites => (
        s.t('收藏', 'Saved'),
        '${widget.favorites.length}',
      ),
      MyPageSection.achievements => (
        s.t('成就', 'Badges'),
        '$achieved/${widget.achievements.length}',
      ),
    };
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: CardStyle.borderColor),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: Stack(
          children: [
            // 选中块整段滑动（220ms）：切换分区时手指停在原地就能看到
            // 高亮移动，比每段各自变色更容易确认当前所在位置。
            AnimatedAlign(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment(-1 + 2 * index / (values.length - 1), 0),
              child: FractionallySizedBox(
                widthFactor: 1 / values.length,
                heightFactor: 1,
                child: Container(
                  decoration: BoxDecoration(
                    color: CardStyle.accent(context),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
            Row(
              children: [
                for (final section in values)
                  Expanded(
                    child: _sectionSegment(
                      label: parts(section).$1,
                      count: parts(section).$2,
                      selected: _section == section,
                      onTap: () => _select(section),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionSegment({
    required String label,
    required String count,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          height: 44,
          alignment: Alignment.center,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: selected ? Colors.white : Colors.white70,
                    fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  count,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: selected ? Colors.white : Colors.white54,
                    fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 赛道模式 / 日常驾驶切换：两段药丸，选中态主题色。
  /// 两个视图的数据各自成组，不混在同一屏里。
  Widget _driveModeBar() {
    final s = S.of(context);
    return Container(
      height: 40,
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: CardStyle.borderColor),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: Row(
          children: [
            for (final mode in MyDriveMode.values)
              Expanded(
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () => _selectMode(mode),
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _mode == mode
                            ? CardStyle.accent(context)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        mode.label(s),
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: _mode == mode
                              ? FontWeight.bold
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _tripRow(MyTripItem item, {bool showPublicToggle = false}) {
    final s = S.of(context);
    // 每行独立重绘层：切换收藏/公开或长列表滚动时，不重绘整张列表卡。
    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                // 公开管理列表不是第二套行程浏览器，行本身不进详情。
                onTap: showPublicToggle ? null : item.onTap,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        item.subtitle,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (!showPublicToggle) ...[
              const SizedBox(width: 8),
              Semantics(
                label: s.t('收藏', 'Save'),
                child: IconButton(
                  icon: Icon(
                    item.isFavorite ? Icons.star : Icons.star_border,
                    color: item.isFavorite
                        ? widget.accentColor
                        : Colors.white54,
                  ),
                  onPressed: item.onToggleFavorite,
                ),
              ),
              const Icon(Icons.chevron_right, color: Colors.white38),
            ] else
              _pillButton(
                label: item.isPublic
                    ? s.t('公开', 'Public')
                    : s.t('仅自己', 'Private'),
                selected: item.isPublic,
                onTap: item.onTogglePublic,
              ),
          ],
        ),
      ),
    );
  }

  Widget _openTripsRow() {
    final s = S.of(context);
    return InkWell(
      onTap: widget.onOpenTripsTab,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(Icons.list_alt, size: 20, color: CardStyle.accent(context)),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.t('打开行程记录', 'Open trips'),
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s.t('完整行程在「记录」页', 'Full list is on the Trips tab'),
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, size: 18, color: Colors.white38),
          ],
        ),
      ),
    );
  }

  /// 组内小标题：公开范围说明，替代原来卡外的裸标题 + 提示两行。
  Widget _visibilityHeader() {
    final s = S.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t('公开范围', 'Visibility'),
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
          ),
          const SizedBox(height: 2),
          Text(
            s.t(
              '只切换是否公开。完整行程在「记录」页。',
              'Publish toggles only. Full trips are on the Trips tab.',
            ),
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
        ],
      ),
    );
  }

  /// 单枚成就徽章：图标在上、标题在下，整枚居中。
  /// [图标居中] 是用户明确要求：此前是左图标 + 右文字的列表行，
  /// 现改为与「我的主页」成就区一致的居中徽章。
  Widget _achievementBadge(MyAchievement a) {
    final p = a.achieved ? 1.0 : (a.progress ?? 0).clamp(0.0, 1.0);
    return SizedBox(
      width: 84,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 64,
            height: 64,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (a.achieved || a.progress != null)
                  SizedBox(
                    width: 64,
                    height: 64,
                    child: CircularProgressIndicator(
                      value: p,
                      strokeWidth: 4,
                      strokeCap: StrokeCap.round,
                      backgroundColor: Colors.white.withValues(alpha: 0.08),
                      valueColor: AlwaysStoppedAnimation<Color>(
                        a.achieved
                            ? widget.accentColor
                            : widget.accentColor.withValues(alpha: 0.55),
                      ),
                    ),
                  ),
                Icon(
                  a.achieved ? Icons.emoji_events : Icons.lock_outline,
                  size: 24,
                  color: a.achieved ? widget.accentColor : Colors.white30,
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
              fontSize: 11.5,
              height: 1.25,
              fontWeight: a.achieved ? FontWeight.w600 : FontWeight.w400,
              color: a.achieved ? Colors.white : Colors.white38,
            ),
          ),
          if (!a.achieved && a.progress != null)
            Text(
              '${(p * 100).round()}%',
              style: const TextStyle(color: Colors.white38, fontSize: 10),
            ),
        ],
      ),
    );
  }

  Widget _emptyHud({required IconData icon, required String status}) {
    final s = S.of(context);
    return EmptyHud(
      icon: icon,
      status: status,
      actionLabel: s.t('开始记录', 'Start recording'),
      onAction: widget.onStartRecording,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    // 底栏药丸盖住滚动末尾：留出药丸高 + 距底 12 + 系统底 inset + 间隙。
    final bottomPad =
        kPillNavHeight + 12 + MediaQuery.paddingOf(context).bottom + 16;
    // 重做后的结构：紧凑身份区 → 我的车库 → 数据分区 → 吸顶的行程分区栏
    // → 列表。记录入口只在首页 / 记录页出现，本页不再重复放按钮。
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: withAppBarTopInset(
            context,
            const EdgeInsets.fromLTRB(16, 16, 16, 0),
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _profileCard(),
                if (widget.onOpenGarage != null) ...[
                  const SizedBox(height: 12),
                  _vehicleShowcase(s),
                ],
                const SizedBox(height: 12),
                // 赛道模式 / 日常驾驶各看各的数据，不再全部摊在一页。
                _driveModeBar(),
                const SizedBox(height: 12),
                // TEST71：赛道行程 / 里程 / 用时 / 最快圈速四格卡已移除，
                // 与顶部「最佳圈速」「各赛道最佳圈」两张卡重复；数据仍可在
                // 个人主页 / 记录分析页查看。赛道模式只留“战果”两张卡。
                if (_mode == MyDriveMode.track) ...[
                  _bestLapCard(),
                  const SizedBox(height: 12),
                  if (widget.trackBests.isNotEmpty) ...[
                    _trackBestCard(),
                    const SizedBox(height: 12),
                  ],
                ] else ...[
                  _statsCard(),
                  if (widget.stats.isNotEmpty || widget.monthlyStats.isNotEmpty)
                    const SizedBox(height: 12),
                ],
                // 云端同步：真实计数 + 图标式一键上传，点整行进管理页。
                _cloudCard(),
              ],
            ),
          ),
        ),
        SliverPersistentHeader(
          pinned: true,
          delegate: _StickyHeaderDelegate(
            height: 56,
            child: Container(
              color: const Color(0xFF121212),
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
              child: _sectionBar(),
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, bottomPad),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_section == MyPageSection.trips) ...[
                  if (widget.trips.isEmpty) ...[
                    _groupCard([
                      _openTripsRow(),
                      _dividerLine(),
                      _visibilityHeader(),
                    ]),
                    const SizedBox(height: 8),
                    _emptyHud(
                      icon: Icons.route,
                      status: s.t('暂无行程', 'No trips yet'),
                    ),
                  ] else
                    _groupCard([
                      _openTripsRow(),
                      _dividerLine(),
                      _visibilityHeader(),
                      for (final t in widget.trips) ...[
                        _dividerLine(),
                        _tripRow(t, showPublicToggle: true),
                      ],
                    ]),
                ],
                if (_section == MyPageSection.posts) ...[
                  if (widget.posts.isEmpty)
                    _emptyHud(
                      icon: Icons.dynamic_feed,
                      status: s.t('暂无动态', 'No posts yet'),
                    )
                  else
                    _groupCard([
                      for (var i = 0; i < widget.posts.length; i++) ...[
                        if (i > 0) _dividerLine(),
                        _tripRow(widget.posts[i]),
                      ],
                    ]),
                ],
                if (_section == MyPageSection.favorites) ...[
                  if (widget.favorites.isEmpty)
                    _emptyHud(
                      icon: Icons.star_border,
                      status: s.t('暂无收藏', 'No saved trips'),
                    )
                  else
                    _groupCard([
                      for (var i = 0; i < widget.favorites.length; i++) ...[
                        if (i > 0) _dividerLine(),
                        _tripRow(widget.favorites[i]),
                      ],
                    ]),
                ],
                if (_section == MyPageSection.achievements) ...[
                  if (widget.achievements.isEmpty)
                    _emptyHud(
                      icon: Icons.emoji_events_outlined,
                      status: s.t('暂无成就', 'No badges yet'),
                    )
                  else
                    _groupCard([
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 18, 12, 18),
                        child: Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 12,
                          runSpacing: 16,
                          children: [
                            for (final a in widget.achievements)
                              _achievementBadge(a),
                          ],
                        ),
                      ),
                    ]),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 分区栏吸顶用的固定高度 Sliver delegate。
/// 仅负责布局，不改任何交互与数据。
class _StickyHeaderDelegate extends SliverPersistentHeaderDelegate {
  final double height;
  final Widget child;

  const _StickyHeaderDelegate({required this.height, required this.child});

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return SizedBox.expand(child: child);
  }

  @override
  bool shouldRebuild(covariant _StickyHeaderDelegate oldDelegate) =>
      height != oldDelegate.height || child != oldDelegate.child;
}
