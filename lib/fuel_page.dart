/// 油耗费用（追加项 4，仅汽车 / 摩托，骑行不做）。
///
/// 口径（写死在这里，各处复用同一套，不各自另算）：
/// - 行程油耗量（L）= 里程（km）× 百公里油耗（L/100km）/ 100；
/// - 油钱（元）= 油耗量（L）× 油价（元/L）。
/// - 里程一律复用 Trip.distanceM / TripMeta.distanceM（轨迹点逐段
///   haversine 累加），本文件不另算一套里程、不读轨迹点。
/// - 百公里油耗与油价默认都是空（null），不编默认值、不预设 8L
///   之类；两者任一为空或 <= 0 时不计算，所有油耗位置显示
///   “未填写油耗/油价”，绝不显示 0 或估算数。
/// - 仅汽车 / 摩托计入油耗；骑行不耗油，不显示油耗模块，
///   也不计入油耗 / 花费汇总。
/// - 当月汇总：按行程开始时间（本地年月）过滤当月；演示行程
///   不计入；总里程含全部模式（汽车 / 摩托 / 骑行），油耗与
///   花费仅汽车 / 摩托。汇总用的是当前填写的全局值回算历史
///   行程，不是逐次加油实测——各处都要标“按填写油耗估算”。
/// - 单组全局值：多辆车 / 换车场景暂不支持，换车需手动改设置，
///   改后历史行程的估算值会随新值重算。

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'app_notice.dart';
import 'fuel_price.dart';

import 'models.dart';

/// 单次行程的油耗估算结果。null = 未填写（不计算）。
class FuelEstimate {
  final double liters;
  final double cost;
  const FuelEstimate({required this.liters, required this.cost});
}

/// 行程油耗量 = 里程 × 百公里油耗 / 100；油钱 = 油耗量 × 油价。
/// [consumptionLPer100Km] 或 [fuelPricePerLiter] 任一为空或 <= 0
/// 时返回 null（调用方显示“未填写油耗/油价”，不显示 0）。
FuelEstimate? estimateFuel({
  required double distanceKm,
  double? consumptionLPer100Km,
  double? fuelPricePerLiter,
}) {
  final c = consumptionLPer100Km;
  final p = fuelPricePerLiter;
  if (c == null || p == null || c <= 0 || p <= 0) return null;
  final liters = distanceKm * c / 100;
  return FuelEstimate(liters: liters, cost: liters * p);
}

/// 当月汇总的输入：一律用 TripMeta 的现成字段映射进来，
/// 不在这里读 store、不读轨迹文件。
/// 新增 [vehicleId]（null = 未绑定车辆，回退全局值）。
class FuelTripInput {
  final TripMode mode;
  final double distanceM;
  final int startMs;
  final bool demo;
  final String? vehicleId;
  const FuelTripInput({
    required this.mode,
    required this.distanceM,
    required this.startMs,
    this.demo = false,
    this.vehicleId,
  });
}

/// 当月汇总结果。fuel/cost 为 null = 未填写油耗/油价（不是 0）。
class MonthlyFuelSummary {
  final int year;
  final int month;
  final int tripCount; // 当月真实行程数（全部模式，演示除外）
  final double totalDistanceKm; // 含全部模式
  final double fuelDistanceKm; // 仅汽车 / 摩托的里程
  final double? totalLiters; // 仅汽车 / 摩托，未填写时为 null
  final double? totalCost; // 仅汽车 / 摩托，未填写时为 null
  const MonthlyFuelSummary({
    required this.year,
    required this.month,
    required this.tripCount,
    required this.totalDistanceKm,
    required this.fuelDistanceKm,
    required this.totalLiters,
    required this.totalCost,
  });

  bool get hasFuelSettings => totalLiters != null;
}

/// 按 [now] 的本地年月过滤 [trips]，演示行程除外。
MonthlyFuelSummary summarizeMonthlyFuel({
  required List<FuelTripInput> trips,
  required DateTime now,
  double? consumptionLPer100Km,
  double? fuelPricePerLiter,
}) {
  var count = 0;
  var totalKm = 0.0;
  var fuelKm = 0.0;
  for (final t in trips) {
    if (t.demo) continue;
    final d = DateTime.fromMillisecondsSinceEpoch(t.startMs);
    if (d.year != now.year || d.month != now.month) continue;
    count++;
    final km = t.distanceM / 1000;
    totalKm += km;
    if (t.mode == TripMode.car || t.mode == TripMode.moto) fuelKm += km;
  }
  final est = estimateFuel(
    distanceKm: fuelKm,
    consumptionLPer100Km: consumptionLPer100Km,
    fuelPricePerLiter: fuelPricePerLiter,
  );
  return MonthlyFuelSummary(
    year: now.year,
    month: now.month,
    tripCount: count,
    totalDistanceKm: totalKm,
    fuelDistanceKm: fuelKm,
    totalLiters: est?.liters,
    totalCost: est?.cost,
  );
}

/// 按车辆分组的区间汇总结果。只含汽车 / 摩托行程
/// （骑行不耗油，不进组）；演示行程不计入。
/// - [estimatedLiters]/[estimatedCost]：按每车油耗（有则用，无则
///   回退全局值）× 全局油价估算；任一缺失时为 null（不是 0）。
/// - [measuredLiters]：按该车实测油耗（满油区间加权，见
///   vehicle_profile.dart 的 measuredFor）× 本组里程；无实测区间
///   时为 null，无实测行不显示；[measuredCost] 为实测油量 × 全局
///   油价折算（全局油价未填时为 null），界面须注明是按全局油价折算。
/// - 未绑定车辆的行程统一进 label 为“未指定车辆（全局值）”的组，
///   该组无实测（加油记录只属于某车）。
class FuelGroupSummary {
  final String? vehicleId;
  final String label;
  final int tripCount;
  final double fuelDistanceKm;
  final double? estimatedLiters;
  final double? estimatedCost;
  final double? measuredLiters;
  final double? measuredCost;
  const FuelGroupSummary({
    required this.vehicleId,
    required this.label,
    required this.tripCount,
    required this.fuelDistanceKm,
    required this.estimatedLiters,
    required this.estimatedCost,
    required this.measuredLiters,
    required this.measuredCost,
  });
  bool get hasMeasured => measuredLiters != null;
}

/// 任意区间 + 按车辆分组汇总（单月汇总的推广版，
/// summarizeMonthlyFuel 保持原样不动作兼容）。
/// 区间为左闭右开：startMs <= 行程开始 < endMs；全部区间调用方
/// 传 startMs=0、endMs 为很大的未来值。排量 / 车重不参与计算。
List<FuelGroupSummary> summarizeFuelByVehicle({
  required List<FuelTripInput> trips,
  required int startMs,
  required int endMs,
  double? globalConsumptionLPer100Km,
  double? globalPricePerLiter,
  Map<String, double?> perVehicleConsumption = const {},
  Map<String, double?> measuredConsumptionByVehicle = const {},
  Map<String, String> vehicleNames = const {},
}) {
  final groups = <String?, List<FuelTripInput>>{};
  for (final t in trips) {
    if (t.demo) continue;
    if (t.mode != TripMode.car && t.mode != TripMode.moto) continue;
    if (t.startMs < startMs || t.startMs >= endMs) continue;
    final key = (t.vehicleId == null || t.vehicleId!.isEmpty)
        ? null
        : t.vehicleId;
    (groups[key] ??= []).add(t);
  }
  final out = <FuelGroupSummary>[];
  for (final entry in groups.entries) {
    final id = entry.key;
    final km = entry.value.fold(0.0, (a, t) => a + t.distanceM / 1000);
    double? perVehicle;
    if (id != null) {
      final c = perVehicleConsumption[id];
      if (c != null && c > 0) perVehicle = c;
    }
    final est = estimateFuel(
      distanceKm: km,
      consumptionLPer100Km: perVehicle ?? globalConsumptionLPer100Km,
      fuelPricePerLiter: globalPricePerLiter,
    );
    double? measuredLiters;
    double? measuredCost;
    if (id != null) {
      final mc = measuredConsumptionByVehicle[id];
      if (mc != null && mc > 0) {
        measuredLiters = km * mc / 100;
        if (globalPricePerLiter != null && globalPricePerLiter > 0) {
          measuredCost = measuredLiters * globalPricePerLiter;
        }
      }
    }
    out.add(
      FuelGroupSummary(
        vehicleId: id,
        label: id == null ? '未指定车辆（全局值）' : (vehicleNames[id] ?? '车辆 $id'),
        tripCount: entry.value.length,
        fuelDistanceKm: km,
        estimatedLiters: est?.liters,
        estimatedCost: est?.cost,
        measuredLiters: measuredLiters,
        measuredCost: measuredCost,
      ),
    );
  }
  out.sort((a, b) => b.fuelDistanceKm.compareTo(a.fuelDistanceKm));
  return out;
}

/// 解析设置页输入：空串 = 未填写（null）；非空必须是 > 0 的数字，
/// 否则返回 null 并由调用方报“格式不对”，不保存非法值、不崩溃。
double? parseFuelInput(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final v = double.tryParse(s);
  if (v == null || v <= 0) return null;
  return v;
}

/// 输入串是否合法：空（= 未填写）或 > 0 数字才合法。
bool isFuelInputValid(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return true;
  final v = double.tryParse(s);
  return v != null && v > 0;
}

/// 油耗设置页（不依赖 AppPrefs，避免与 main.dart 循环引用）。
///
/// [initialConsumption] / [initialPrice] 由调用方从 profile.json
/// 读出后传入（默认都为空）；点“保存”调 [onSaved] 由调用方
/// 持久化；点“清空”把两项都存回空。页内不写文件。
class FuelSettingsPage extends StatefulWidget {
  final double? initialConsumption;
  final double? initialPrice;
  final void Function(double? consumption, double? price)? onSaved;

  /// 今日油价板块的数据源（运营方发布 + 本机手动录入）。均默认空，
  /// 未接线时板块显示“暂无油价数据”，绝不编造价格。
  final FuelPriceService? fuelPriceService;
  final List<ManualFuelPrice> manualPrices;
  final String? initialProvince;
  final Future<void> Function(List<ManualFuelPrice> prices)? onManualPricesChanged;
  final Future<void> Function(String province)? onProvinceChanged;

  /// 自动定位所在省份：由调用方用当前坐标做逆地理编码后返回省份名。
  /// 未注入或失败时保留 initialProvince / 空，绝不编造。
  /// 定位只用来选省份，油价仍来自 sheet / 本机录入。
  final Future<String?> Function()? resolveProvince;

  const FuelSettingsPage({
    super.key,
    this.initialConsumption,
    this.initialPrice,
    this.onSaved,
    this.fuelPriceService,
    this.manualPrices = const [],
    this.initialProvince,
    this.onManualPricesChanged,
    this.onProvinceChanged,
    this.resolveProvince,
  });

  @override
  State<FuelSettingsPage> createState() => _FuelSettingsPageState();
}

class _FuelSettingsPageState extends State<FuelSettingsPage> {
  late final TextEditingController _consumptionCtrl = TextEditingController(
    text: widget.initialConsumption == null
        ? ''
        : widget.initialConsumption.toString(),
  );
  late final TextEditingController _priceCtrl = TextEditingController(
    text: widget.initialPrice == null ? '' : widget.initialPrice.toString(),
  );
  String? _error;

  // ---- 今日油价板块状态 ----
  FuelPriceSheet? _sheet;
  bool _sheetLoading = false;
  late List<ManualFuelPrice> _manual;
  String? _province;
  bool _locating = false;
  late final TextEditingController _provinceCtrl;

  @override
  void initState() {
    super.initState();
    _manual = List.of(widget.manualPrices);
    _province = widget.initialProvince;
    _provinceCtrl = TextEditingController(text: widget.initialProvince ?? '');
    if (widget.fuelPriceService != null) _loadSheet();
    if (widget.resolveProvince != null) _resolveProvince();
  }

  /// 进入页面自动定位：拿到省份后直接选中并回填，失败则保留原值，
  /// 用户仍可在下方手动点省份 chip 修正。定位不改变油价来源口径。
  Future<void> _resolveProvince() async {
    setState(() => _locating = true);
    String? name;
    try {
      name = await widget.resolveProvince!();
    } catch (_) {
      name = null;
    }
    if (!mounted) return;
    setState(() => _locating = false);
    final trimmed = name?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    _provinceCtrl.text = trimmed;
    setState(() => _province = trimmed);
    widget.onProvinceChanged?.call(trimmed);
  }

  @override
  void dispose() {
    _consumptionCtrl.dispose();
    _priceCtrl.dispose();
    _provinceCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSheet() async {
    setState(() => _sheetLoading = true);
    final sheet = await widget.fuelPriceService!.fetchSheet();
    if (!mounted) return;
    setState(() {
      _sheet = sheet;
      _sheetLoading = false;
    });
  }

  /// 当前省的展示油价：优先本机手动录入（用户更信自己录的当地价），
  /// 否则取运营方 sheet。两者都无则 null（界面显示“暂无”）。
  ProvinceFuelPrice? _currentPrices() {
    final province = _province?.trim();
    if (province == null || province.isEmpty) return null;
    for (final m in _manual) {
      if (m.province == province) {
        return ProvinceFuelPrice(province: m.province, prices: m.prices);
      }
    }
    return _sheet?.forProvince(province);
  }

  void _save({bool clear = false}) {
    final s = S.of(context);
    final cText = clear ? '' : _consumptionCtrl.text;
    final pText = clear ? '' : _priceCtrl.text;
    if (!isFuelInputValid(cText) || !isFuelInputValid(pText)) {
      setState(
        () => _error = s.t(
          '格式不对：只填大于 0 的数字，留空表示未填写。',
          'Invalid format: enter numbers greater than 0, or leave empty.',
        ),
      );
      return;
    }
    final c = parseFuelInput(cText);
    final p = parseFuelInput(pText);
    widget.onSaved?.call(c, p);
    if (mounted) {
      showAppNotice(
        context,
        clear
            ? s.t('已清空油耗设置', 'Fuel settings cleared')
            : s.t('油耗设置已保存', 'Fuel settings saved'),
        AppNoticeKind.success,
      );
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    // 只填一项时仍可保存，但行程与汇总仍显示“未填写油耗/油价”，
    // 因为计算要求两项齐全——这条在页内写明，不静默按一项算。
    final bothFilled =
        _consumptionCtrl.text.trim().isNotEmpty &&
        _priceCtrl.text.trim().isNotEmpty;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(s.t('油耗费用', 'Fuel & cost'))),
      body: ListView(
        padding: withAppBarTopInset(
          context,
          const EdgeInsets.fromLTRB(16, 16, 16, 24),
        ),
        children: [
          _buildTodayPriceBoard(s),
          const SizedBox(height: 20),
          TextField(
            controller: _consumptionCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: s.t('百公里油耗（L/100km）', 'Fuel use (L/100km)'),
              hintText: s.t('未填写', 'Not set'),
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() => _error = null),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _priceCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: s.t('油价（元/L）', 'Fuel price (CNY/L)'),
              hintText: s.t('未填写', 'Not set'),
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() => _error = null),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: const TextStyle(color: Colors.redAccent, fontSize: 13),
            ),
          ],
          const SizedBox(height: 8),
          if (!bothFilled)
            Text(
              s.t(
                '缺一项时不计算，不按 0 或估算数显示。',
                'Not calculated unless both are filled; never shows 0 or an estimate.',
              ),
              style: const TextStyle(color: Colors.orange, fontSize: 12),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => _save(),
            child: Text(s.t('保存', 'Save')),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () => _save(clear: true),
            child: Text(s.t('清空（恢复未填写）', 'Clear (reset to empty)')),
          ),
          const SizedBox(height: 16),
          Text(
            s.t(
              '计算公式：行程油耗量 = 里程 × 百公里油耗 / 100；油钱 = 油耗量 × 油价。',
              'Formula: fuel used = distance × L/100km / 100; cost = fuel used × price.',
            ),
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 4),
          Text(
            s.t(
              '按填写油耗估算，不是加油实测。单组全局设置，换车请手动改这里，改后历史估算值会随新值重算。',
              'Estimated from the values you enter, not measured at the pump. One global setting applies to all vehicles; change it here when you switch cars, and past estimates recalculate.',
            ),
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ],
      ),
    );
  }

  /// 今日油价板块：数据源来自运营方 JSON 或本机录入，均非编造。
  /// 支持选地区 → 看各标号 → 点“用这个价”把价格填入上方油价输入框。
  Widget _buildTodayPriceBoard(S s) {
    final current = _currentPrices();
    final allNames = <String>{
      ...?_sheet?.provinceNames,
      ..._manual.map((m) => m.province),
    }.toList()..sort();

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      decoration: BoxDecoration(
        color: const Color(0xFF1C1F26),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 标题行：图标 + 标题 + 刷新，刷新单独成按钮不与文字粘连。
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: Colors.white10,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Icon(Icons.local_gas_station,
                    size: 18, color: Colors.white70),
              ),
              const SizedBox(width: 10),
              Text(s.t('今日油价', "Today's fuel prices"),
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600)),
              const Spacer(),
              if (widget.fuelPriceService != null)
                SizedBox(
                  width: 32,
                  height: 32,
                  child: OutlinedButton(
                    onPressed: _sheetLoading ? null : _loadSheet,
                    style: OutlinedButton.styleFrom(
                      padding: EdgeInsets.zero,
                      side: const BorderSide(color: Colors.white24),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(9)),
                    ),
                    child: _sheetLoading
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh,
                            size: 17, color: Colors.white70),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          // 说明：单独一行浅色小字，与数据区拉开层次。
          Text(
            s.t(
              '价格为运营方发布或本机录入，仅供参考，以加油站实际挂牌价为准。',
              'Prices are published by the operator or entered locally, for reference only; the station price prevails.',
            ),
            style: const TextStyle(color: Colors.white38, fontSize: 11, height: 1.4),
          ),
          const SizedBox(height: 12),
          // 地区：进入页面自动定位匹配；整块带描边可点，点一下手动改。
          InkWell(
            onTap: allNames.isEmpty ? null : () => _showProvincePicker(s, allNames),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.location_on_outlined,
                      size: 16, color: Colors.white70),
                  const SizedBox(width: 8),
                  Text(
                    s.t('当前地区', 'Region'),
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    (_province == null || _province!.isEmpty)
                        ? s.t('未定位', 'Not located')
                        : _province!,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600),
                  ),
                  const Spacer(),
                  if (_locating)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else if (widget.resolveProvince != null)
                    SizedBox(
                      width: 30,
                      height: 30,
                      child: IconButton(
                        icon: const Icon(Icons.my_location, size: 16),
                        tooltip: s.t('重新定位', 'Relocate'),
                        padding: EdgeInsets.zero,
                        onPressed: _resolveProvince,
                      ),
                    ),
                  if (allNames.isNotEmpty)
                    const Icon(Icons.arrow_forward_ios,
                        size: 12, color: Colors.white38),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (current == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                s.t(
                  '暂无该地区油价数据：可点刷新拉取最新发布，或在下方手动录入。',
                  'No price data for this region: refresh to fetch the latest release, or enter it manually below.',
                ),
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            )
          else ...[
            // 油价行：标号（左） / 价格（定宽右对齐） / 使用（定宽按钮），
            // 三段留白固定，价格与按钮之间不再粘连；行间加浅分隔线。
            for (final g in kFuelGrades) ...[
              _buildPriceRow(s, g.label, current.priceOf(g.key)),
              if (g != kFuelGrades.last)
                const Divider(height: 1, color: Colors.white10),
            ],
            const SizedBox(height: 10),
            Text(
              _manual.any((m) => m.province == _province)
                  ? s.t('当前显示：本机录入价', 'Showing: locally entered price')
                  : s.t('当前显示：${_sheet?.publishDate ?? ''} 发布价',
                      'Showing: released ${_sheet?.publishDate ?? ''}'),
              style: const TextStyle(color: Colors.white38, fontSize: 11),
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _showManualEntry(),
              icon: const Icon(Icons.edit_outlined, size: 16, color: Colors.white),
              label: Text(s.t('手动录入 / 修改当地油价', 'Enter / edit local prices')),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Colors.white70),
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 单行油价：标号（左）/ 价格（定宽右对齐）/ 使用（定宽按钮）。
  /// 价格与按钮各自占固定宽度并留间距，避免文字和按钮挨在一起。
  Widget _buildPriceRow(S s, String label, double? price) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 13)),
          const Spacer(),
          SizedBox(
            width: 92,
            child: Text(
              price != null ? '¥ ${price.toStringAsFixed(2)} /L' : '—',
              textAlign: TextAlign.right,
              style: TextStyle(
                color: price != null ? Colors.white : Colors.white38,
                fontSize: 13,
                fontWeight: price != null ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 54,
            height: 30,
            child: price == null
                ? const SizedBox.shrink()
                : OutlinedButton(
                    onPressed: () {
                      _priceCtrl.text = price.toStringAsFixed(2);
                      setState(() => _error = null);
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white70),
                      padding: EdgeInsets.zero,
                      textStyle: const TextStyle(fontSize: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                    ),
                    child: Text(s.t('使用', 'Use')),
                  ),
          ),
        ],
      ),
    );
  }

  /// 点地区行弹出省份选择；定位失败或想看外省价时可手动改。
  Future<void> _showProvincePicker(S s, List<String> names) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(s.t('选择地区', 'Select region')),
        children: [
          for (final name in names)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, name),
              child: Row(
                children: [
                  if (name == _province)
                    const Icon(Icons.check, size: 18, color: Colors.green),
                  if (name != _province) const SizedBox(width: 18),
                  const SizedBox(width: 8),
                  Text(name),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    _provinceCtrl.text = picked;
    setState(() => _province = picked);
    widget.onProvinceChanged?.call(picked);
  }

  Future<void> _showManualEntry() async {
    final s = S.of(context);
    final province = _provinceCtrl.text.trim();
    if (province.isEmpty) {
      setState(() => _error = s.t('请先填写地区（省份）', 'Enter the region first'));
      return;
    }
    final existing = _manual.firstWhere(
      (m) => m.province == province,
      orElse: () => ManualFuelPrice(
          province: province, prices: const {}, updatedDate: ''),
    );
    final controllers = <String, TextEditingController>{
      for (final g in kFuelGrades)
        g.key: TextEditingController(
          text: existing.priceOf(g.key)?.toString() ?? '',
        ),
    };
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('录入 $province 油价', 'Enter $province prices')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final g in kFuelGrades)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: TextField(
                    controller: controllers[g.key],
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: '${g.label}（元/L）',
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.t('保存', 'Save')),
          ),
        ],
      ),
    );
    if (saved != true || !mounted) return;
    final prices = <String, double>{};
    var invalid = false;
    for (final g in kFuelGrades) {
      final raw = controllers[g.key]!.text.trim();
      if (raw.isEmpty) continue;
      final v = double.tryParse(raw);
      if (v == null || v <= 0) {
        invalid = true;
        break;
      }
      prices[g.key] = v;
    }
    for (final c in controllers.values) {
      c.dispose();
    }
    if (invalid) {
      setState(() => _error = s.t('油价只填大于 0 的数字，留空表示无数据',
          'Enter numbers greater than 0, leave blank for no data'));
      return;
    }
    final today = DateTime.now().toString().substring(0, 10);
    final updated = ManualFuelPrice(
      province: province,
      prices: Map.unmodifiable(prices),
      updatedDate: today,
    );
    setState(() {
      _manual = [
        ..._manual.where((m) => m.province != province),
        updated,
      ];
    });
    await widget.onManualPricesChanged?.call(_manual);
  }
}
