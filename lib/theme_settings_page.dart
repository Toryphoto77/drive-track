import 'package:flutter/material.dart';

import 'dart:io';
import 'dt_page_route.dart';
import 'app_notice.dart';

import 'app_bar_style.dart';
import 'app_icon_choice.dart';
import 'app_locale.dart';
import 'models.dart';
import 'vehicle_markers.dart';

/// 主题设置子页（全局黑色，不再分昼夜）。
///
/// 全 App 强制全局黑色：背景纯黑、文字白色系、卡片深色；
/// 主题设置只换强调色（主题色），不换底色，不提供昼夜档位、
/// 不随系统亮度。旧存档里若有 themeMode='light'/'system'，
/// 加载时一律忽略、按黑色处理。
/// 本页用 [DriveTrackTheme.dark] 包住整个 Scaffold 做即时预览。
/// 全 App 跟随要靠总协调接线（见文末接线清单）：MaterialApp 只传
/// 黑色 ThemeData，themeMode 固定 dark，否则别处可能随系统变浅。
///
/// 车队配色：以下 11 个预设颜色均为自设近似色，不是任何车队的官方
/// 配色表；页内有小字声明，绝不使用官方 Logo 图片、不编造品牌授权。
/// 自定义颜色入口：色板（预设圆点）+ 十六进制输入，非法值只报错、
/// 不崩溃、不改当前主题色。

// ------------------------------------------------------------------
// 数据模型与持久化键（总协调接入 store / AppPrefs 时照此键名写）
// ------------------------------------------------------------------
//
// 建议全部写进现有 profile.json（与 AppPrefs 同一文件，不另起文件，
// 避免主题散在两处）：
//   'themeAccent' : '#RRGGBB'                    （新键；旧键 'theme' 仅作
//                                                迁移兜底：新键缺失时读旧键）
//   'themePreset' : 预设 id，如 'ferrari'，自定义时为 'custom'
//                                                （新键，可选，用于回显选中态）
// 兼容：旧版 profile.json 只有 'theme' 时，accent 取旧键；旧键
// 'themeMode'（'light'/'dark'/'system'）一律忽略，全 App 强制黑色。
//
// class ThemeChoice 就是以上字段的内存模型，可直接 toJson/fromJson
// 进 profile.json；总协调在 AppPrefs.load/save 里只写这两个字段，
// 不需要为主题另建 Store 方法。

/// 主题选择：主题色 + 是否自定义（用于回显选中态）。无昼夜档位字段。
class ThemeChoice {
  final Color accent;
  final String presetId; // 预设 id，自定义时为 'custom'

  const ThemeChoice({required this.accent, required this.presetId});

  static const ThemeChoice defaults = ThemeChoice(
    accent: Color(0xFFE10600),
    presetId: 'ferrari',
  );

  Map<String, dynamic> toJson() => {
    'themeAccent':
        '#${accent.toARGB32().toRadixString(16).substring(2).toUpperCase()}',
    'themePreset': presetId,
  };

  static ThemeChoice fromJson(Map<String, dynamic> j) {
    // 旧 themeMode 键有意不读：light/system 旧档位一律按黑色处理。
    // 新键缺失时读旧键 'theme' 迁移；都缺失时用默认法拉利红。
    final hex = (j['themeAccent'] as String?) ?? (j['theme'] as String?);
    final accent = parseHexColor(hex) ?? const Color(0xFFE10600);
    return ThemeChoice(
      accent: accent,
      presetId: (j['themePreset'] as String?) ?? 'custom',
    );
  }
}

/// 严格解析 #RRGGBB（允许省略 #，不接受 3 位 / 8 位 / 非十六进制）。
/// 非法返回 null，调用方只显示错误、不抛异常、不崩溃。
Color? parseHexColor(String? raw) {
  if (raw == null) return null;
  final hex = raw.trim().replaceFirst('#', '');
  if (hex.length != 6) return null;
  final v = int.tryParse(hex, radix: 16);
  if (v == null) return null;
  return Color(0xFF000000 | v);
}

/// 一个车队主题色预设：id（存 themePreset 用）+ 中文名 + 自设近似色。
class ThemePreset {
  final String id;
  final String name;
  final String nameEn;
  final Color color;
  const ThemePreset(this.id, this.name, this.nameEn, this.color);
}

/// F1 车队主题色预设（2026 赛季 11 支车队；自设近似色，非官方配色表；无官方 Logo）。
/// 配色按各队 2026 涂装主色近似：红牛福特亮蓝、法拉利正红、迈凯伦木瓜橙、
/// 梅赛德斯银箭、奥迪钛银、阿斯顿马丁英伦绿、Alpine 电光蓝、威廉姆斯亮蓝、
/// Racing Bulls 暗蓝、哈斯丰田红、凯迪拉克黑白银灰。
class F1ThemePresets {
  static const List<ThemePreset> all = [
    ThemePreset('ferrari', '法拉利红', 'Ferrari Red', Color(0xFFE10600)),
    ThemePreset('mclaren', '迈凯伦木瓜橙', 'McLaren Papaya', Color(0xFFFF8000)),
    ThemePreset('redbull', '红牛福特蓝', 'Red Bull Ford Blue', Color(0xFF1B3A8C)),
    ThemePreset(
      'mercedes',
      '梅赛德斯银箭',
      'Mercedes Silver Arrow',
      Color(0xFFC8CDD2),
    ),
    ThemePreset(
      'astonmartin',
      '阿斯顿马丁绿',
      'Aston Martin Green',
      Color(0xFF006F62),
    ),
    ThemePreset('alpine', 'Alpine 蓝', 'Alpine Blue', Color(0xFF0090FF)),
    ThemePreset('williams', '威廉姆斯蓝', 'Williams Blue', Color(0xFF0080D8)),
    ThemePreset(
      'racingbulls',
      'Racing Bulls',
      'Racing Bulls',
      Color(0xFF6A9ED6),
    ),
    ThemePreset('haas', '哈斯丰田红', 'Haas Toyota Red', Color(0xFFC8102E)),
    ThemePreset('audi', '奥迪钛银', 'Audi Titanium', Color(0xFF9BA3AB)),
    ThemePreset(
      'cadillac',
      '凯迪拉克银灰',
      'Cadillac Silver',
      Color(0xFFB4B8BD),
    ),
  ];

  static ThemePreset? byId(String id) {
    // 旧版本把奥迪存成 'sauber'；2026 起 id 改为 'audi'，这里保留别名回显。
    final lookup = id == 'sauber' ? 'audi' : id;
    for (final p in all) {
      if (p.id == lookup) return p;
    }
    return null;
  }
}

/// 全局黑色唯一配色：背景纯黑、文字白色系、卡片深色、AppBar、按钮只换强调色。
class DriveTrackTheme {
  DriveTrackTheme._();

  static ThemeData dark(
    Color accent, {
    String fontFamily = 'Orbitron',
    List<String> fontFamilyFallback = const [],
  }) {
    const bg = Color(0xFF121212);
    const card = Color(0xFF1E1E1E);
    const text = Color(0xFFFFFFFF);
    const secondary = Color(0xFFFFFFFF70);
    // 选中态（ChoiceChip / FilterChip / SegmentedButton / FAB 等）统一
    // 由主题色派生。此前只覆盖了 primary，ColorScheme.dark 的
    // secondaryContainer 仍用 Material 默认青色，导致很多页面按钮、
    // 选中块显示为青蓝色，与用户设置的主题色不一致。
    final selectedFill = Color.alphaBlend(
      accent.withValues(alpha: 0.24),
      card,
    );
    return ThemeData(
      brightness: Brightness.dark,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      colorScheme: ColorScheme.dark(
        primary: accent,
        onPrimary: Colors.white,
        primaryContainer: Color.alphaBlend(
          accent.withValues(alpha: 0.30),
          bg,
        ),
        onPrimaryContainer: text,
        secondary: accent,
        onSecondary: Colors.white,
        secondaryContainer: selectedFill,
        onSecondaryContainer: text,
        tertiary: accent,
        onTertiaryContainer: text,
        tertiaryContainer: selectedFill,
        onSurface: text,
        surface: bg,
        surfaceContainerHighest: card,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: card,
        selectedColor: selectedFill,
        checkmarkColor: Colors.white,
        labelStyle: const TextStyle(color: text),
        secondaryLabelStyle: const TextStyle(color: text),
        side: const BorderSide(color: Color(0x33FFFFFF)),
        shape: const StadiumBorder(
          side: BorderSide(color: Color(0x33FFFFFF)),
        ),
      ),
      scaffoldBackgroundColor: bg,
      cardColor: card,
      cardTheme: const CardThemeData(color: card),
      appBarTheme: const AppBarTheme(
        // 顶栏改深色半透（#121212，65% 不透明，与磨砂导航栏
        // 约 0.65 的不透明度一致）。真正磨砂层由 DtAppBar 的
        // flexibleSpace（BackdropFilter 模糊 28）提供；此处只改
        // 全局兜底值，万一某处仍用原生 AppBar 也不回落到不透明。
        backgroundColor: Color(0xA6121212),
        foregroundColor: text,
        centerTitle: true,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      textTheme: const TextTheme(
        bodyLarge: TextStyle(color: text, fontSize: 16),
        bodyMedium: TextStyle(color: text, fontSize: 14),
        bodySmall: TextStyle(color: secondary, fontSize: 12),
        titleMedium: TextStyle(
          color: text,
          fontSize: 17,
          fontWeight: FontWeight.w700,
        ),
        titleSmall: TextStyle(color: secondary, fontSize: 13),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? accent : null,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? accent.withValues(alpha: 0.4)
              : null,
        ),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: DtFadeSlideTransitionsBuilder(),
          TargetPlatform.iOS: DtFadeSlideTransitionsBuilder(),
          TargetPlatform.linux: DtFadeSlideTransitionsBuilder(),
          TargetPlatform.macOS: DtFadeSlideTransitionsBuilder(),
          TargetPlatform.windows: DtFadeSlideTransitionsBuilder(),
          TargetPlatform.fuchsia: DtFadeSlideTransitionsBuilder(),
        },
      ),
    );
  }

  /// 强制全局黑色：不分档位、不随系统亮度，只换强调色。
  static ThemeData resolve(Color accent) => DriveTrackTheme.dark(accent);
}

/// 主题设置子页。
///
/// [initial] 为已存选择（总协调从 profile.json 读出后传入）；
/// 选择变化时调 [onAccentChanged]，由总协调持久化并应用到
/// MaterialApp；本页内部也立即 setState 做预览。
/// 主题设置内的“地图车标”分区（入口只在此处）。
///
/// “地图车标”入口在本分区承接：同一分区内切
/// 汽车 / 摩托 / 自行车三档，分别选轿车/跑车、摩托品牌风格、
/// 自行车类型；预览即新版俯视 3D 车标（见 vehicle_markers.dart）。
/// [initial] 为已存选择；[onChanged] 由总协调持久化到 profile.json
/// 的 vehicleMarkerCar / vehicleMarkerMoto / vehicleMarkerBike 三键。
class VehicleMarkerSettingsSection extends StatefulWidget {
  final VehicleMarkerSelection initial;
  final ValueChanged<VehicleMarkerSelection>? onChanged;
  final Color accentColor;

  const VehicleMarkerSettingsSection({
    super.key,
    this.initial = const VehicleMarkerSelection(),
    this.onChanged,
    this.accentColor = const Color(0xFFE10600),
  });

  @override
  State<VehicleMarkerSettingsSection> createState() =>
      _VehicleMarkerSettingsSectionState();
}

class _VehicleMarkerSettingsSectionState
    extends State<VehicleMarkerSettingsSection> {
  late VehicleMarkerSelection _sel = widget.initial;
  TripMode _tab = TripMode.car;

  /// 汽车 / 摩托两页用手势左右滑动切换；标签行也可点，二者状态同步。
  static const _tabs = <TripMode>[TripMode.car, TripMode.moto];
  late final PageController _pageCtrl = PageController(initialPage: 0);

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  void _goToTab(TripMode mode) {
    final index = _tabs.indexOf(mode);
    if (index < 0) return;
    _pageCtrl.animateToPage(
      index,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
    );
    setState(() => _tab = mode);
  }

  VehicleMarkerSelection _selectionForRow(String key) => switch (_tab) {
    TripMode.car => _sel.copyWith(
      streetCar: CarMarkerStyleLabel.fromStreetKey(key),
    ),
    TripMode.moto => _sel.copyWith(moto: MotoMarkerStyleLabel.fromKey(key)),
    TripMode.kart => _sel.copyWith(car: CarMarkerStyleLabel.fromKey(key)),
    TripMode.bike => _sel.copyWith(bike: BikeMarkerStyleLabel.fromKey(key)),
  };

  void _pick(TripMode mode, String key) {
    setState(() {
      _sel = switch (mode) {
        TripMode.car => _sel.copyWith(
          streetCar: CarMarkerStyleLabel.fromStreetKey(key),
        ),
        TripMode.moto => _sel.copyWith(moto: MotoMarkerStyleLabel.fromKey(key)),
        TripMode.kart => _sel.copyWith(car: CarMarkerStyleLabel.fromKey(key)),
        TripMode.bike => _sel.copyWith(bike: BikeMarkerStyleLabel.fromKey(key)),
      };
    });
    widget.onChanged?.call(_sel);
  }

  /// 车标名称与副文案随界面语言切换；模型层枚举仍只存中文，不改。
  String _markerName(S s, String key) => switch (key) {
    'sedan' => s.t('轿车', 'Sedan'),
    'sport' => s.t('跑车', 'Sports car'),
    'suv' => s.t('SUV', 'SUV'),
    'pickup' => s.t('皮卡', 'Pickup'),
    'offroad' => s.t('越野车', 'Off-road'),
    'porsche911' => s.t('911 风格', '911 style'),
    'ferrari488Pista' => s.t('488 Pista 风格', '488 Pista style'),
    'ducati' => s.t('杜卡迪风格', 'Ducati style'),
    'yamaha' => s.t('雅马哈风格', 'Yamaha style'),
    'honda' => s.t('本田风格', 'Honda style'),
    'kawasaki' => s.t('川崎风格', 'Kawasaki style'),
    'cfmoto' => s.t('春风风格', 'CFMOTO style'),
    'zmoto' => s.t('张雪机车风格', 'ZXMOTO style'),
    'road' => s.t('公路', 'Road'),
    'mountain' => s.t('山地', 'Mountain'),
    'city' => s.t('城市', 'City'),
    _ => key,
  };

  String _blurbFor(S s, String key) => switch (key) {
    'sedan' => s.t('三厢 · 修长车顶', 'Sedan · long roofline'),
    'sport' => s.t('低趴 · 尾翼', 'Low stance · spoiler'),
    'suv' => s.t('高车身 · 方正轮廓 · 行李架', 'Tall · boxy · roof rack'),
    'pickup' => s.t('驾驶舱 + 开放货斗', 'Cab + open bed'),
    'offroad' => s.t('粗轮胎 · 行李架 · 前杠', 'Fat tires · rack · bumper'),
    'porsche911' => s.t(
      '宽后轮拱 · 溜背 · 贯穿尾灯',
      'Wide haunches · fastback · light bar',
    ),
    'ferrari488Pista' => s.t(
      '中置引擎 · 宽体 · 四圆尾灯',
      'Mid-engine · wide body · quad lights',
    ),
    'ducati' => s.t('仿赛 · 宽整流罩', 'Sport · wide fairing'),
    'yamaha' => s.t('仿赛 · 均衡车身', 'Sport · balanced body'),
    'honda' => s.t('街车 · 窄车身', 'Naked · slim body'),
    'kawasaki' => s.t('仿赛 · 尖鼻', 'Sport · sharp nose'),
    'cfmoto' => s.t('街车 · 紧凑车体', 'Naked · compact body'),
    'zmoto' => s.t('仿赛 · 流线车身', 'Sport · streamlined body'),
    'road' => s.t('弯把 · 细胎', 'Drop bars · thin tires'),
    'mountain' => s.t('宽胎 · 平把', 'Wide tires · flat bars'),
    'city' => s.t('上翘把 · 通勤', 'Upright bars · commuter'),
    _ => '',
  };

  Widget _optionCard({
    required S s,
    required String key,
    required String label,
    required bool selected,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      label: s.t('$label车标', '$label marker'),
      child: Material(
        color: selected ? const Color(0xFF29232A) : const Color(0xFF15171C),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: selected ? widget.accentColor : Colors.white12,
            width: selected ? 1.8 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('vehicle-marker-option-${_tab.name}-$key'),
          onTap: () => _pick(_tab, key),
          child: Stack(
            alignment: Alignment.topCenter,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: VehicleMarkerPreviewTile(
                        selection: _selectionForRow(key),
                        mode: _tab,
                        selected: selected,
                        accentColor: widget.accentColor,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected ? Colors.white : Colors.white70,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _blurbFor(s, key),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 10, color: Colors.white38),
                    ),
                  ],
                ),
              ),
              Positioned(
                top: 3,
                right: 3,
                child: Icon(
                  selected ? Icons.check_circle : Icons.circle_outlined,
                  size: 16,
                  color: selected ? widget.accentColor : Colors.white24,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 某个 tab 下的风格列表（键 + 当前选中键）。
  List<({String key, String sel})> _optionsFor(TripMode mode) => switch (mode) {
    TripMode.car => streetCarMarkerStyles
        .map((e) => (key: e.key, sel: _sel.streetCar.key))
        .toList(),
    TripMode.moto => MotoMarkerStyle.values
        .map((e) => (key: e.key, sel: _sel.moto.key))
        .toList(),
    TripMode.kart => legacyCarMarkerStyles
        .map((e) => (key: e.key, sel: _sel.car.key))
        .toList(),
    TripMode.bike => BikeMarkerStyle.values
        .map((e) => (key: e.key, sel: _sel.bike.key))
        .toList(),
  };

  Widget _gridPage(BuildContext context, S s, TripMode mode) {
    final options = _optionsFor(mode);
    return LayoutBuilder(
      builder: (context, constraints) => GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: options.length,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: constraints.maxWidth >= 520 ? 3 : 2,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          mainAxisExtent: 128,
        ),
        itemBuilder: (context, index) {
          final option = options[index];
          return _optionCard(
            s: s,
            key: option.key,
            label: _markerName(s, option.key),
            selected: option.sel == option.key,
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final maxRows = _tabs
        .map((m) => _optionsFor(m).length)
        .reduce((a, b) => a > b ? a : b);
    final wide = MediaQuery.of(context).size.width >= 520;
    final crossCount = wide ? 3 : 2;
    final rows = (maxRows / crossCount).ceil();
    // 每页高度按行数算，手势切换时两页等宽等高层不跳动。
    final pageHeight = rows * 128.0 + (rows - 1) * 10.0;

    Widget tabLabel(TripMode mode, String text) {
      final active = _tab == mode;
      return Expanded(
        child: Semantics(
          button: true,
          selected: active,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _goToTab(mode),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: active
                    ? widget.accentColor.withValues(alpha: 0.18)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: active ? widget.accentColor : Colors.white12,
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? widget.accentColor : Colors.white70,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                tabLabel(TripMode.car, s.t('汽车', 'Car')),
                const SizedBox(width: 10),
                tabLabel(TripMode.moto, s.t('摩托', 'Moto')),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: pageHeight,
              child: PageView(
                key: const ValueKey('vehicle-marker-pager'),
                controller: _pageCtrl,
                onPageChanged: (index) {
                  if (index >= 0 && index < _tabs.length) {
                    setState(() => _tab = _tabs[index]);
                  }
                },
                children: [
                  _gridPage(context, s, TripMode.car),
                  _gridPage(context, s, TripMode.moto),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ThemeSettingsPage extends StatefulWidget {
  final ThemeChoice initial;
  final ValueChanged<ThemeChoice>? onAccentChanged;

  /// 第 8 项——地图车标选择（默认轿车/杜卡迪风格/公路）。
  /// 总协调接线：initial 传 appPrefs.vehicleSelection，
  /// onVehicleMarkerChanged 传 (sel) => appPrefs.setVehicleSelection(sel)。
  final VehicleMarkerSelection vehicleMarkerInitial;
  final ValueChanged<VehicleMarkerSelection>? onVehicleMarkerChanged;

  /// APP 图标选择，现只剩方向盘 / 方格旗两项（默认方向盘）。
  /// 总协调接线：appIconInitial 传 appPrefs.appIcon，
  /// onAppIconChanged 传持久化 + Native.setAppIcon 的回调。
  final String appIconInitial;
  final ValueChanged<String>? onAppIconChanged;

  /// 英文与数字字体；中文始终由系统默认字体回退（不再内嵌思源黑体）。
  final String latinFontInitial;
  final ValueChanged<String>? onLatinFontChanged;

  const ThemeSettingsPage({
    super.key,
    this.initial = ThemeChoice.defaults,
    this.onAccentChanged,
    this.vehicleMarkerInitial = const VehicleMarkerSelection(),
    this.onVehicleMarkerChanged,
    this.appIconInitial = AppIconChoice.steering,
    this.onAppIconChanged,
    this.latinFontInitial = 'orbitron',
    this.onLatinFontChanged,
  });

  @override
  State<ThemeSettingsPage> createState() => _ThemeSettingsPageState();
}

class _ThemeSettingsPageState extends State<ThemeSettingsPage> {
  late Color _accent = widget.initial.accent;
  // 旧版本把奥迪存成 'sauber'，2026 起预设 id 改为 'audi'，回显时先归一化。
  late String _presetId = widget.initial.presetId == 'sauber'
      ? 'audi'
      : widget.initial.presetId;
  late String _appIcon = AppIconChoice.normalize(widget.appIconInitial);
  late String _latinFont = widget.latinFontInitial == 'racingSansOne'
      ? 'racingSansOne'
      : 'orbitron';
  late final TextEditingController _hexCtrl = TextEditingController(
    text:
        '#${widget.initial.accent.toARGB32().toRadixString(16).substring(2).toUpperCase()}',
  );
  String? _hexError;
  // 自定义颜色输入框焦点态：聚焦时预览圆点与输入框描边改用主题 accent 色。
  late final FocusNode _hexFocusNode = FocusNode()
    ..addListener(() {
      if (_hexFocused != _hexFocusNode.hasFocus) {
        setState(() => _hexFocused = _hexFocusNode.hasFocus);
      }
    });
  bool _hexFocused = false;

  @override
  void dispose() {
    _hexCtrl.dispose();
    _hexFocusNode.dispose();
    super.dispose();
  }

  void _setAccent(Color c, String presetId) {
    setState(() {
      _accent = c;
      _presetId = presetId;
      _hexError = null;
      _hexCtrl.text =
          '#${c.toARGB32().toRadixString(16).substring(2).toUpperCase()}';
    });
    widget.onAccentChanged?.call(ThemeChoice(accent: c, presetId: presetId));
  }

  void _applyHex() {
    final c = parseHexColor(_hexCtrl.text);
    if (c == null) {
      // 非法值只报错、不崩溃、不改当前主题色。
      setState(
        () => _hexError = '格式不对：请输入 #RRGGBB，如 #E10600',
      );
      return;
    }
    _setAccent(c, 'custom');
  }

  /// 点选即切换 APP 图标。选择先写回 AppPrefs（调用方回调
  /// 里持久化 + 调 Native.setAppIcon 切桌面 alias），本页只负责回显
  /// 与提示；不另起第三张、不含旧转速表图。
  void _pickAppIcon(String key) {
    if (_appIcon == key) return;
    final s = S.of(context);
    setState(() => _appIcon = key);
    widget.onAppIconChanged?.call(key);
    showAppNotice(
      context,
      s.t(
        '桌面图标已切换，若桌面未立即刷新请稍等或重启启动器',
        'App icon switched. If the launcher has not refreshed, wait a moment or restart it.',
      ),
      AppNoticeKind.success,
    );
  }

  String _iconLabel(S s, String key) =>
      AppIconChoice.normalize(key) == AppIconChoice.checkered
      ? s.t('方格旗', 'Checkered flag')
      : s.t('方向盘', 'Steering wheel');

  String _iconDesc(S s, String key) =>
      AppIconChoice.normalize(key) == AppIconChoice.checkered
      ? s.t(
          '方格旗（炭灰底、飘动黑白方格旗、红速度线）',
          'Checkered flag (charcoal base, waving flag, red speed lines)',
        )
      : s.t(
          '方向盘（法拉利红底、深灰盘圈、白三辐）',
          'Steering wheel (Ferrari-red base, dark rim, white spokes)',
        );

  /// APP 图标分区卡：图标并排（小图 + 名称），点选即切换。
  Widget _appIconOption(S s, String key) {
    final selected = _appIcon == key;
    return Expanded(
      child: GestureDetector(
        onTap: () => _pickAppIcon(key),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF1E1E1E),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? _accent : Colors.white24,
              width: selected ? 2 : 1,
            ),
          ),
          child: Column(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Image.asset(
                  AppIconChoice.assetFor(key),
                  width: 72,
                  height: 72,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    _iconLabel(s, key),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.check_circle, size: 16, color: _accent),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              Text(
                _iconDesc(s, key),
                style: const TextStyle(fontSize: 11, color: Colors.white54),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _pickLatinFont(String key) {
    if (_latinFont == key) return;
    setState(() => _latinFont = key);
    widget.onLatinFontChanged?.call(key);
  }

  Widget _fontOption({
    required String key,
    required bool selected,
    required String title,
    required String subtitle,
    required Widget preview,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: GestureDetector(
        key: Key('font-option-$key'),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF1E1E1E),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? _accent : Colors.white24,
              width: selected ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                  if (selected)
                    Icon(Icons.check_circle, size: 16, color: _accent),
                ],
              ),
              const SizedBox(height: 8),
              preview,
              const SizedBox(height: 8),
              Text(
                subtitle,
                style: const TextStyle(fontSize: 11, color: Colors.white54),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Text(
        text,
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    // 去掉主题预览功能——不再渲染预览卡/预览图，也不再用
    // Theme 包住本页做页内预览；选色即通过 onAccentChanged 写回
    // AppPrefs 并在整个 App 内实时生效，返回首页即可看到新主题色。
    // 每项只留名称与一行必要说明，不再堆描述文字。
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(s.t('主题设置', 'Theme'))),
      body: ListView(
        padding: withAppBarTopInset(context, const EdgeInsets.only(bottom: 24)),
        children: [
          _sectionTitle(s.t('主题色', 'Accent color')),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      for (final p in F1ThemePresets.all)
                        GestureDetector(
                          onTap: () => _setAccent(p.color, p.id),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: p.color,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: _presetId == p.id
                                        ? Colors.white
                                        : Colors.transparent,
                                    width: 2,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              SizedBox(
                                width: 64,
                                child: Text(
                                  s.t(p.name, p.nameEn),
                                  style: const TextStyle(fontSize: 11),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    s.t(
                      '近似色，非官方配色表。',
                      'Approximate colors; not an official palette.',
                    ),
                    style: const TextStyle(fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
          _sectionTitle(s.t('自定义颜色', 'Custom color')),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 预览圆点：与上方色板预设圆点同为 36px 圆点；聚焦时
                      // 改用主题 accent 色描边，与输入框焦点态呼应。
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: _accent,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _hexFocused ? _accent : Colors.white24,
                            width: _hexFocused ? 2 : 1,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: _hexCtrl,
                          focusNode: _hexFocusNode,
                          textCapitalization: TextCapitalization.characters,
                          textInputAction: TextInputAction.done,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                          ),
                          decoration: InputDecoration(
                            filled: true,
                            fillColor: const Color(0xFF121212),
                            labelText: s.t(
                              '十六进制颜色（#RRGGBB）',
                              'Hex color (#RRGGBB)',
                            ),
                            labelStyle: const TextStyle(
                              color: Colors.white54,
                              fontSize: 13,
                            ),
                            floatingLabelStyle: TextStyle(
                              color: _accent,
                              fontSize: 13,
                            ),
                            hintText: '#E10600',
                            hintStyle: const TextStyle(
                              color: Colors.white38,
                              fontSize: 15,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 12,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: Colors.white24,
                                width: 1,
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: Colors.white24,
                                width: 1,
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(
                                color: _accent,
                                width: 1.5,
                              ),
                            ),
                            errorBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: Color(0xFFE53935),
                                width: 1,
                              ),
                            ),
                            focusedErrorBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: Color(0xFFE53935),
                                width: 1.5,
                              ),
                            ),
                            errorText: _hexError,
                            errorStyle: const TextStyle(
                              color: Color(0xFFE57373),
                              fontSize: 12,
                            ),
                          ),
                          onChanged: (_) {
                            // 输入中清掉旧报错；是否合法仍由点应用时
                            // parseHexColor 判定，解析逻辑未动。
                            if (_hexError != null) {
                              setState(() => _hexError = null);
                            }
                          },
                          onSubmitted: (_) => _applyHex(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _applyHex,
                        style: FilledButton.styleFrom(
                          backgroundColor: _accent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                        ),
                        child: Text(s.t('应用', 'Apply')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    s.t(
                      '输入 #RRGGBB 后点应用，非法值只提示、不改当前主题色。',
                      'Enter #RRGGBB and tap Apply. Invalid values only show an error; the current accent stays.',
                    ),
                    style: const TextStyle(fontSize: 11, color: Colors.white54),
                  ),
                ],
              ),
            ),
          ),
          // iOS 不支持 Android 的启动器 alias 切换，仅 Android 展示该分区。
          if (Platform.isAndroid) ...[
          // APP 图标分区。图标删减后只剩方向盘 / 方格旗两项，
          // 同一行并排；IntrinsicHeight 让两张卡等高，预览图同为 72×72。
          _sectionTitle(s.t('APP 图标', 'App icon')),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _appIconOption(s, AppIconChoice.steering),
                        const SizedBox(width: 12),
                        _appIconOption(s, AppIconChoice.checkered),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    s.t(
                      '点选即切换桌面与 App 图标；若未刷新请稍等或重启启动器。',
                      'Tap to switch the launcher and in-app icon; restart the launcher if it does not refresh.',
                    ),
                    style: const TextStyle(fontSize: 11, color: Colors.white54),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
          ],
          // 第 8 项——地图车标分区（原设置首页入口已删，功能在此）。
          _sectionTitle(s.t('地图车标', 'Map markers')),
          VehicleMarkerSettingsSection(
            initial: widget.vehicleMarkerInitial,
            onChanged: widget.onVehicleMarkerChanged,
            accentColor: _accent,
          ),
          // 英文与数字提供两款内置赛车字体；中文固定使用思源黑体 Bold。
          _sectionTitle(s.t('字体', 'Font')),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _fontOption(
                          key: 'orbitron',
                          selected: _latinFont == 'orbitron',
                          title: 'Orbitron',
                          subtitle: s.t('几何科技风格', 'Geometric tech style'),
                          preview: const Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('驰迹',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(height: 4),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  'DriveTrack 0123456789',
                                  style: TextStyle(
                                    fontFamily: 'Orbitron',
                                    fontSize: 12,
                                    color: Colors.white70,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          onTap: () => _pickLatinFont('orbitron'),
                        ),
                        const SizedBox(width: 12),
                        _fontOption(
                          key: 'racingSansOne',
                          selected: _latinFont == 'racingSansOne',
                          title: 'Racing Sans One',
                          subtitle: s.t('赛车斜体风格', 'Racing italic style'),
                          preview: const Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('驰迹',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(height: 4),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  'DriveTrack 0123456789',
                                  style: TextStyle(
                                    fontFamily: 'RacingSansOne',
                                    fontSize: 12,
                                    color: Colors.white70,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          onTap: () => _pickLatinFont('racingSansOne'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    s.t(
                      '英文与数字可切换；中文固定使用思源黑体 Bold。',
                      'English and numbers can switch; Chinese stays on Noto Sans CJK Bold.',
                    ),
                    style: const TextStyle(fontSize: 12, color: Colors.white54),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------- 总协调接线（不执行，仅供参考） ----------
// 1) AppPrefs.load/save 只写 profile.json 的 themeAccent / themePreset
//    两个键（见 ThemeChoice.toJson/fromJson，旧 'theme' 兜底；旧
//    'themeMode' 键一律忽略，不再读写昼夜档位）。
// 2) MaterialApp 改为全局黑色：
//      theme: DriveTrackTheme.dark(appPrefs.themeColor),
//      darkTheme: DriveTrackTheme.dark(appPrefs.themeColor),
//      themeMode: ThemeMode.dark,
//    不再传 light、不再随系统。
// 3) 设置页“主题”入口改为推 ThemeSettingsPage(initial: 当前 ThemeChoice,
//    onAccentChanged: 存主题色)，旧 settings_page.dart
//    里的主题色板 + 十六进制行由总协调决定保留或替换为本页入口。
