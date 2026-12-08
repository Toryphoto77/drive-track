import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'vehicle_brand_logo.dart';
import 'vehicle_catalog.dart';
import 'vehicle_profile.dart';

/// 从离线资料库新增或更换车辆：品牌 → 车系 → 年款/配置 → 参数确认。
/// 同时也提供「手动编辑参数」：旧版自定义档案、资料库没有的老年份
/// 车辆，以及需要修正参考参数时都能直接改，保存结果仍沿用 VehicleProfile。
class VehicleCatalogPage extends StatefulWidget {
  final VehicleProfile? existing;
  final String newId;

  const VehicleCatalogPage({super.key, this.existing, required this.newId});

  @override
  State<VehicleCatalogPage> createState() => _VehicleCatalogPageState();
}

enum _CatalogStep { brand, model, trim, confirm, manual }

class _VehicleCatalogPageState extends State<VehicleCatalogPage> {
  _CatalogStep _step = _CatalogStep.brand;
  VehicleBrand? _brand;
  VehicleModel? _model;
  VehicleTrim? _trim;
  String _query = '';
  VehicleMode? _modeFilter;

  final _manualKeys = <String, TextEditingController>{};
  VehicleMode _manualMode = VehicleMode.car;

  TextEditingController _ctl(String key, String initial) =>
      _manualKeys.putIfAbsent(key, () => TextEditingController(text: initial));

  @override
  void dispose() {
    for (final c in _manualKeys.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    if (existing == null) return;
    final trimId = existing.catalogTrimId;
    if (trimId != null) {
      final trim = vehicleTrimById(trimId);
      if (trim != null) {
        for (final brand in vehicleCatalogBrands) {
          for (final model in vehicleModelsForBrand(brand.id)) {
            if (model.trims.any((t) => t.id == trim.id)) {
              _brand = brand;
              _model = model;
              _trim = trim;
              _step = _CatalogStep.confirm;
              return;
            }
          }
        }
      }
    }
    // 旧版自定义档案 / 资料库里查不到对应配置的老年款车辆：
    // 直接进手动编辑，保留原有全部资料，不再强制重选一遍资料库。
    _brand = vehicleBrandByName(existing.brand);
    _step = _CatalogStep.manual;
  }

  void _back() {
    switch (_step) {
      case _CatalogStep.brand:
        Navigator.pop(context);
      case _CatalogStep.model:
        setState(() => _step = _CatalogStep.brand);
      case _CatalogStep.trim:
        setState(() => _step = _CatalogStep.model);
      case _CatalogStep.confirm:
        setState(() => _step = _CatalogStep.trim);
      case _CatalogStep.manual:
        Navigator.pop(context);
    }
  }

  String _title(S s) {
    if (widget.existing != null && _step == _CatalogStep.confirm) {
      return s.t('确认车辆参数', 'Confirm vehicle');
    }
    return switch (_step) {
      _CatalogStep.brand => s.t('选择品牌', 'Choose brand'),
      _CatalogStep.model => s.t('选择车系', 'Choose model'),
      _CatalogStep.trim => s.t('选择年款与配置', 'Choose year & trim'),
      _CatalogStep.confirm => s.t('确认车辆参数', 'Confirm vehicle'),
      _CatalogStep.manual => s.t('编辑车辆参数', 'Edit vehicle'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      backgroundColor: const Color(0xFF0B0B0D),
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        leading: IconButton(
          onPressed: _back,
          icon: const Icon(Icons.arrow_back_ios_new, size: 18),
        ),
        title: Text(_title(s)),
      ),
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        child: KeyedSubtree(
          key: ValueKey(_step),
          child: switch (_step) {
            _CatalogStep.brand => _brandView(s),
            _CatalogStep.model => _modelView(s),
            _CatalogStep.trim => _trimView(s),
            _CatalogStep.confirm => _confirmView(s),
            _CatalogStep.manual => _manualView(s),
          },
        ),
      ),
    );
  }

  EdgeInsets _pagePadding(BuildContext context) => withAppBarTopInset(
    context,
    EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom),
  );

  Widget _progress(S s, int active) {
    final labels = [s.t('品牌', 'Brand'), s.t('车系', 'Model'), s.t('配置', 'Trim')];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0)
              Expanded(
                child: Container(
                  height: 1,
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  color: i < active ? const Color(0xFFE10600) : Colors.white12,
                ),
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i <= active
                        ? const Color(0xFFE10600)
                        : Colors.white.withValues(alpha: 0.07),
                  ),
                  child: Text(
                    '${i + 1}',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: i <= active ? Colors.white : Colors.white38,
                    ),
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  labels[i],
                  style: TextStyle(
                    fontSize: 11,
                    color: i <= active ? Colors.white : Colors.white38,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _brandView(S s) {
    final q = _query.trim().toLowerCase();
    final brands = vehicleCatalogBrands.where((brand) {
      if (q.isNotEmpty &&
          !brand.name.toLowerCase().contains(q) &&
          !brand.nameEn.toLowerCase().contains(q)) {
        return false;
      }
      final models = vehicleModelsForBrand(brand.id);
      return _modeFilter == null ||
          models.any((model) => model.mode == _modeFilter);
    }).toList();
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: withAppBarTopInset(
              context,
              const EdgeInsets.fromLTRB(16, 8, 16, 0),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.t('选择真实车辆资料', 'Choose from vehicle data'),
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  s.t(
                    '${vehicleCatalogBrands.length} 个品牌 · 参数随年款配置自动写入',
                    '${vehicleCatalogBrands.length} brands · specs filled from the selected trim',
                  ),
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                if (widget.existing != null &&
                    widget.existing!.catalogTrimId == null) ...[
                  const SizedBox(height: 10),
                  Text(
                    s.t(
                      '这是旧版自定义档案，请重新选择对应配置。',
                      'Legacy custom profile: choose its catalog trim again.',
                    ),
                    style: const TextStyle(
                      color: Colors.orangeAccent,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                TextField(
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: s.t('搜索品牌 / Brand', 'Search brand'),
                    prefixIcon: const Icon(Icons.search, size: 20),
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.055),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _modeChip(null, s.t('全部', 'All')),
                    const SizedBox(width: 8),
                    _modeChip(VehicleMode.car, s.t('汽车', 'Cars')),
                    const SizedBox(width: 8),
                    _modeChip(VehicleMode.moto, s.t('摩托', 'Motorcycles')),
                  ],
                ),
                const SizedBox(height: 14),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 0.94,
            ),
            delegate: SliverChildBuilderDelegate((context, i) {
              final brand = brands[i];
              return Material(
                color: Colors.white.withValues(alpha: 0.045),
                borderRadius: BorderRadius.circular(18),
                child: InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: () => setState(() {
                    _brand = brand;
                    _model = null;
                    _trim = null;
                    _step = _CatalogStep.model;
                  }),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      VehicleBrandLogo(brand: brand.name, size: 48),
                      const SizedBox(height: 9),
                      Text(
                        brand.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${vehicleModelsForBrand(brand.id).length} ${s.t('车系', 'models')}',
                        style: const TextStyle(
                          color: Colors.white38,
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }, childCount: brands.length),
          ),
        ),
      ],
    );
  }

  Widget _modeChip(VehicleMode? mode, String label) {
    final selected = _modeFilter == mode;
    return GestureDetector(
      onTap: () => setState(() => _modeFilter = mode),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFFE10600)
              : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : Colors.white54,
          ),
        ),
      ),
    );
  }

  Widget _selectedBrandHeader(S s) {
    final brand = _brand!;
    return Row(
      children: [
        VehicleBrandLogo(brand: brand.name, size: 42),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                brand.name,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              Text(
                brand.nameEn,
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

  Widget _modelView(S s) {
    final models = vehicleModelsForBrand(_brand!.id);
    return ListView(
      padding: _pagePadding(context),
      children: [
        _progress(s, 1),
        _selectedBrandHeader(s),
        const SizedBox(height: 20),
        for (final model in models)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _catalogTile(
              icon: model.mode == VehicleMode.moto
                  ? Icons.two_wheeler
                  : Icons.directions_car_outlined,
              title: model.name,
              subtitle: s.t(
                '${model.mode.label} · ${model.trims.length} 个年款/配置',
                '${model.mode.name} · ${model.trims.length} trims',
              ),
              onTap: () => setState(() {
                _model = model;
                _trim = null;
                _step = _CatalogStep.trim;
              }),
            ),
          ),
      ],
    );
  }

  Widget _trimView(S s) {
    return ListView(
      padding: _pagePadding(context),
      children: [
        _progress(s, 2),
        _selectedBrandHeader(s),
        const SizedBox(height: 6),
        Text(
          _model!.name,
          style: const TextStyle(
            fontSize: 25,
            fontWeight: FontWeight.w800,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 18),
        for (final trim in _model!.trims)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _catalogTile(
              icon: Icons.precision_manufacturing_outlined,
              title: '${trim.year} · ${trim.name}',
              subtitle: _trimSummary(trim),
              onTap: () => setState(() {
                _trim = trim;
                _step = _CatalogStep.confirm;
              }),
            ),
          ),
      ],
    );
  }

  String _trimSummary(VehicleTrim trim) {
    return [
      if (trim.displacementCc != null) '${_num(trim.displacementCc!)} cc',
      if (trim.powerKw != null) '${_num(trim.powerKw!)} kW',
      if (trim.torqueNm != null) '${_num(trim.torqueNm!)} N·m',
      if (trim.drivetrain != null) trim.drivetrain!,
      // 未逐项核对来源的参数不当真值展示：宁可明示待核实，也不冒充官方数据。
      if (!trim.dataVerified) '参数待核实',
    ].join(' · ');
  }

  Widget _catalogTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white.withValues(alpha: 0.045),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFFE10600).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: const Color(0xFFFF4D47), size: 21),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: Colors.white38),
            ],
          ),
        ),
      ),
    );
  }

  Widget _confirmView(S s) {
    final brand = _brand!;
    final model = _model!;
    final trim = _trim!;
    final specs = <(String, String)>[
      (s.t('年款', 'Year'), trim.year),
      (s.t('排量', 'Displacement'), _value(trim.displacementCc, 'cc')),
      (s.t('最大功率', 'Power'), _value(trim.powerKw, 'kW')),
      (s.t('最大扭矩', 'Torque'), _value(trim.torqueNm, 'N·m')),
      (s.t('车重', 'Weight'), _value(trim.weightKg, 'kg')),
      (s.t('变速箱', 'Transmission'), trim.gearbox ?? '—'),
      (s.t('驱动形式', 'Drivetrain'), trim.drivetrain ?? '—'),
      (s.t('能源/燃油', 'Energy'), trim.fuelGrade ?? '—'),
      (s.t('油箱容量', 'Fuel tank'), _value(trim.tankCapacityL, 'L')),
      (
        s.t('综合油耗', 'Consumption'),
        _value(trim.consumptionLPer100Km, 'L/100km'),
      ),
    ];
    return ListView(
      padding: _pagePadding(context),
      children: [
        _progress(s, 2),
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                const Color(0xFFE10600).withValues(alpha: 0.24),
                const Color(0xFF171719),
              ],
            ),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VehicleBrandLogo(brand: brand.name, size: 58),
              const SizedBox(height: 16),
              Text(
                '${brand.name} ${model.name}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                '${trim.year} · ${trim.name}',
                style: const TextStyle(color: Colors.white70, fontSize: 14),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (!trim.dataVerified)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.orange.withValues(alpha: 0.40)),
            ),
            child: Text(
              s.t(
                '车系资料待核实：参数未逐项对照来源，不能当官方精确数据使用；可在车库里手动改正。',
                'Model data pending verification: specs are not source-checked; edit them manually in the garage.',
              ),
              style: const TextStyle(color: Colors.orange, fontSize: 11),
            ),
          ),
        if (!trim.dataVerified) const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = (constraints.maxWidth - 10) / 2;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final entry in specs)
                  Container(
                    width: width,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.$1,
                          style: const TextStyle(
                            color: Colors.white38,
                            fontSize: 10,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          entry.$2,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        Text(
          s.t(
            '参数按所选年款配置保存；缺失项显示“—”，不做人工补值。',
            'Specs are saved for the selected year and trim; unavailable fields stay blank.',
          ),
          style: const TextStyle(
            color: Colors.white38,
            fontSize: 11,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => setState(() => _step = _CatalogStep.manual),
            icon: const Icon(Icons.edit_outlined, size: 15),
            label: Text(s.t('手动编辑参数', 'Edit specs manually')),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 52,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFE10600),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            onPressed: _save,
            icon: const Icon(Icons.check),
            label: Text(
              widget.existing == null
                  ? s.t('添加到我的车库', 'Add to my garage')
                  : s.t('保存车辆', 'Save vehicle'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }

  /// 手动编辑：旧档案 / 老年款 / 参考参数都可改，不再被资料库绑死。
  Widget _manualView(S s) {
    final old = widget.existing;
    final trim = _trim;
    final brandName = old?.brand ?? _brand?.name ?? '';
    final modelName = old?.model ?? _model?.name ?? '';
    final year = old?.modelYear ?? trim?.year ?? '';
    _manualMode = old?.mode ?? _model?.mode ?? VehicleMode.car;

    // 控制器只在第一次进入手动页时预填；之后用户改动保留。
    final fields = <(String key, String label, String value, TextInputType)>[
      (
        'name',
        s.t('车辆名称', 'Name'),
        old?.name ?? '$brandName $modelName'.trim(),
        TextInputType.text,
      ),
      ('brand', s.t('品牌', 'Brand'), brandName, TextInputType.text),
      ('model', s.t('车系', 'Model'), modelName, TextInputType.text),
      ('year', s.t('年款', 'Year'), year, TextInputType.text),
      (
        'trim',
        s.t('配置', 'Trim'),
        old?.trimName ?? trim?.name ?? '',
        TextInputType.text,
      ),
      (
        'cc',
        s.t('排量 (cc)', 'Displacement (cc)'),
        old?.displacementCc?.toString() ??
            trim?.displacementCc?.toString() ??
            '',
        TextInputType.number,
      ),
      (
        'kw',
        s.t('最大功率 (kW)', 'Power (kW)'),
        old?.powerKw?.toString() ?? trim?.powerKw?.toString() ?? '',
        TextInputType.number,
      ),
      (
        'nm',
        s.t('最大扭矩 (N·m)', 'Torque (N·m)'),
        old?.torqueNm?.toString() ?? trim?.torqueNm?.toString() ?? '',
        TextInputType.number,
      ),
      (
        'kg',
        s.t('车重 (kg)', 'Weight (kg)'),
        old?.weightKg?.toString() ?? trim?.weightKg?.toString() ?? '',
        TextInputType.number,
      ),
      (
        'gearbox',
        s.t('变速箱', 'Transmission'),
        old?.gearbox ?? trim?.gearbox ?? '',
        TextInputType.text,
      ),
      (
        'drivetrain',
        s.t('驱动形式', 'Drivetrain'),
        old?.drivetrain ?? trim?.drivetrain ?? '',
        TextInputType.text,
      ),
      (
        'fuel',
        s.t('燃油/能源', 'Fuel'),
        old?.fuelGrade ?? trim?.fuelGrade ?? '',
        TextInputType.text,
      ),
      (
        'tank',
        s.t('油箱 (L)', 'Tank (L)'),
        old?.tankCapacityL?.toString() ?? trim?.tankCapacityL?.toString() ?? '',
        TextInputType.number,
      ),
      (
        'consumption',
        s.t('百公里油耗 (L)', 'Consumption (L/100km)'),
        old?.consumptionLPer100Km?.toString() ??
            trim?.consumptionLPer100Km?.toString() ??
            '',
        TextInputType.number,
      ),
    ];
    for (final f in fields) {
      _ctl(f.$1, f.$3); // 触发预填（putIfAbsent 不会覆盖已编辑内容）
    }

    Widget field(String key, String label, TextInputType type) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(
          controller: _manualKeys[key],
          keyboardType: type,
          decoration: InputDecoration(
            labelText: label,
            filled: true,
            fillColor: Colors.white.withValues(alpha: 0.06),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      );
    }

    return ListView(
      padding: _pagePadding(context),
      children: [
        _progress(s, 2),
        Text(
          s.t(
            '资料库没有的年份或参数可直接在这里修改；留空即不填写。',
            'Edit any field directly for years or specs missing from the catalog.',
          ),
          style: const TextStyle(color: Colors.white54, fontSize: 12),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: SegmentedButton<VehicleMode>(
                segments: [
                  ButtonSegment(
                    value: VehicleMode.car,
                    label: Text(s.t('汽车', 'Car')),
                    icon: const Icon(Icons.directions_car, size: 16),
                  ),
                  ButtonSegment(
                    value: VehicleMode.moto,
                    label: Text(s.t('摩托', 'Moto')),
                    icon: const Icon(Icons.two_wheeler, size: 16),
                  ),
                ],
                selected: {_manualMode},
                onSelectionChanged: (v) =>
                    setState(() => _manualMode = v.first),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        for (final f in fields) field(f.$1, f.$2, f.$4),
        const SizedBox(height: 8),
        SizedBox(
          height: 52,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFE10600),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            onPressed: _saveManual,
            icon: const Icon(Icons.check),
            label: Text(
              old == null
                  ? s.t('添加到我的车库', 'Add to my garage')
                  : s.t('保存车辆', 'Save vehicle'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }

  void _saveManual() {
    String str(String key) => _manualKeys[key]?.text.trim() ?? '';
    final old = widget.existing;
    Navigator.pop(
      context,
      VehicleProfile(
        id: old?.id ?? widget.newId,
        name: str('name').isEmpty ? '我的车辆' : str('name'),
        mode: _manualMode,
        brand: str('brand').isEmpty ? null : str('brand'),
        model: str('model').isEmpty ? null : str('model'),
        trimName: str('trim').isEmpty ? '自定义参数' : str('trim'),
        // 手动改过参数后不再绑定资料库配置，下次编辑直接进本页。
        catalogTrimId: null,
        modelYear: str('year').isEmpty ? null : str('year'),
        displacementCc: parseVehicleNumber(str('cc')),
        powerKw: parseVehicleNumber(str('kw')),
        torqueNm: parseVehicleNumber(str('nm')),
        weightKg: parseVehicleNumber(str('kg')),
        gearbox: str('gearbox').isEmpty ? null : str('gearbox'),
        drivetrain: str('drivetrain').isEmpty ? null : str('drivetrain'),
        fuelGrade: str('fuel').isEmpty ? null : str('fuel'),
        tankCapacityL: parseVehicleNumber(str('tank')),
        consumptionLPer100Km: parseVehicleNumber(str('consumption')),
      ),
    );
  }

  static String _num(double value) {
    final text = value.toStringAsFixed(2);
    return text.endsWith('.00')
        ? text.substring(0, text.length - 3)
        : text.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }

  static String _value(double? value, String unit) =>
      value == null ? '—' : '${_num(value)} $unit';

  void _save() {
    final brand = _brand!;
    final model = _model!;
    final trim = _trim!;
    Navigator.pop(
      context,
      VehicleProfile(
        id: widget.existing?.id ?? widget.newId,
        name: '${brand.name} ${model.name}',
        mode: model.mode,
        brand: brand.name,
        model: model.name,
        trimName: trim.name,
        catalogTrimId: trim.id,
        modelYear: trim.year,
        displacementCc: trim.displacementCc,
        powerKw: trim.powerKw,
        torqueNm: trim.torqueNm,
        weightKg: trim.weightKg,
        gearbox: trim.gearbox,
        drivetrain: trim.drivetrain,
        fuelGrade: trim.fuelGrade,
        tankCapacityL: trim.tankCapacityL,
        consumptionLPer100Km: trim.consumptionLPer100Km,
      ),
    );
  }
}
