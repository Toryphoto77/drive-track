/// 维护与能耗闭环（纯逻辑）。
///
/// 维护：按累计里程 / 日期判断保养、轮胎、年检是否临近或到期。
/// 能耗：优先 OBD 实测（燃油率），其次车辆档案实测油耗，最后用户设定；
/// 电耗同理。所有结果都带“依据”标签，绝不给未测到的数据编一个数字。
library;

import 'dart:math' as math;

enum MaintenanceItem { service, tires, brakes, inspection }

extension MaintenanceItemLabel on MaintenanceItem {
  String get label => switch (this) {
    MaintenanceItem.service => '保养',
    MaintenanceItem.tires => '轮胎',
    MaintenanceItem.brakes => '刹车片',
    MaintenanceItem.inspection => '年检',
  };

  String get unit => switch (this) {
    MaintenanceItem.service ||
    MaintenanceItem.tires ||
    MaintenanceItem.brakes => 'km',
    MaintenanceItem.inspection => '天',
  };
}

class MaintenanceRules {
  /// 保养间隔（km）。
  final double serviceIntervalKm;

  /// 轮胎更换间隔（km）。
  final double tireIntervalKm;

  /// 刹车片更换间隔（km）。赛道驾驶磨损更快，默认比轮胎保守。
  final double brakeIntervalKm;

  /// 年检间隔（天）。
  final int inspectionIntervalDays;

  /// 提前提醒比例（0–1），0.9 表示剩余 10% 时进入提醒。
  final double warnRatio;

  const MaintenanceRules({
    this.serviceIntervalKm = 10000,
    this.tireIntervalKm = 40000,
    this.brakeIntervalKm = 30000,
    this.inspectionIntervalDays = 365,
    this.warnRatio = 0.9,
  });
}

class MaintenanceStatus {
  final MaintenanceItem item;

  /// 剩余里程（km）或剩余天数；未知为 null。
  final double? remaining;

  /// 是否已到期。
  final bool due;

  /// 是否临近（达到 warnRatio）。
  final bool warn;

  /// 当前进度 0–1（1 = 到期）。
  final double progress;

  const MaintenanceStatus({
    required this.item,
    required this.remaining,
    required this.due,
    required this.warn,
    required this.progress,
  });

  String get summary {
    final r = remaining;
    if (due) return '${item.label}已到期';
    if (r == null) return '${item.label}：未设置基准';
    if (item == MaintenanceItem.inspection) {
      return warn ? '${item.label}还有 ${r.round()} 天' : '${item.label}：${r.round()} 天后';
    }
    return warn
        ? '${item.label}还有 ${r.round()} km'
        : '${item.label}：剩余 ${r.round()} km';
  }
}

class MaintenanceReport {
  final List<MaintenanceStatus> statuses;

  const MaintenanceReport(this.statuses);

  List<MaintenanceStatus> get due =>
      statuses.where((s) => s.due).toList(growable: false);

  List<MaintenanceStatus> get warnings =>
      statuses.where((s) => s.warn && !s.due).toList(growable: false);

  /// 最紧急的一条（到期优先，其次剩余最少）。
  MaintenanceStatus? get mostUrgent {
    if (statuses.isEmpty) return null;
    final sorted = [...statuses]
      ..sort((a, b) {
        if (a.due != b.due) return a.due ? -1 : 1;
        final ar = a.remaining ?? double.infinity;
        final br = b.remaining ?? double.infinity;
        return ar.compareTo(br);
      });
    return sorted.first;
  }

  bool get hasAttention => due.isNotEmpty || warnings.isNotEmpty;
}

/// 评估四项维护。里程类传“自上次更换以来”的里程；年检传上次日期。
MaintenanceReport evaluateMaintenance({
  required double kmSinceService,
  required double kmSinceTires,
  double kmSinceBrakes = 0,
  required DateTime? lastInspection,
  required DateTime now,
  MaintenanceRules rules = const MaintenanceRules(),
}) {
  MaintenanceStatus mileage(
    MaintenanceItem item,
    double usedKm,
    double intervalKm,
  ) {
    final remain = intervalKm - usedKm;
    final progress = intervalKm <= 0 ? 1.0 : (usedKm / intervalKm).clamp(0.0, 1.0);
    return MaintenanceStatus(
      item: item,
      remaining: remain,
      due: remain <= 0,
      warn: remain > 0 && progress >= rules.warnRatio,
      progress: progress,
    );
  }

  final inspection = () {
    if (lastInspection == null) {
      return const MaintenanceStatus(
        item: MaintenanceItem.inspection,
        remaining: null,
        due: false,
        warn: false,
        progress: 0,
      );
    }
    final dueDate = lastInspection.add(
      Duration(days: rules.inspectionIntervalDays),
    );
    final remainDays = dueDate.difference(now).inHours / 24.0;
    final used = rules.inspectionIntervalDays - remainDays;
    final progress = rules.inspectionIntervalDays <= 0
        ? 1.0
        : (used / rules.inspectionIntervalDays).clamp(0.0, 1.0);
    return MaintenanceStatus(
      item: MaintenanceItem.inspection,
      remaining: remainDays,
      due: remainDays <= 0,
      warn: remainDays > 0 && progress >= rules.warnRatio,
      progress: progress,
    );
  }();

  return MaintenanceReport([
    mileage(MaintenanceItem.service, kmSinceService, rules.serviceIntervalKm),
    mileage(MaintenanceItem.tires, kmSinceTires, rules.tireIntervalKm),
    mileage(MaintenanceItem.brakes, kmSinceBrakes, rules.brakeIntervalKm),
    inspection,
  ]);
}

/// 能耗依据。
enum EnergyBasis { obdMeasured, vehicleMeasured, userSetting, none }

extension EnergyBasisLabel on EnergyBasis {
  String get label => switch (this) {
    EnergyBasis.obdMeasured => 'OBD 实测',
    EnergyBasis.vehicleMeasured => '车辆实测',
    EnergyBasis.userSetting => '用户设定',
    EnergyBasis.none => '未设置',
  };
}

class EnergySummary {
  final double? lPer100Km;
  final double? kwhPer100Km;
  final EnergyBasis fuelBasis;
  final EnergyBasis electricBasis;

  /// 本次行程能耗费用（元），无油价时为 null。
  final double? fuelCost;
  final double? electricityCost;

  const EnergySummary({
    this.lPer100Km,
    this.kwhPer100Km,
    this.fuelBasis = EnergyBasis.none,
    this.electricBasis = EnergyBasis.none,
    this.fuelCost,
    this.electricityCost,
  });
}

/// OBD 燃油率积分。OBD 采样需带 `fuelLh`（L/h）；没有该字段时
/// 返回 null，不拿转速/油门猜油耗。
double? obdFuelConsumptionLPer100Km(
  List<Map<String, dynamic>> samples,
  double distanceKm,
) {
  if (samples.length < 2 || distanceKm <= 0.01) return null;
  var liters = 0.0;
  var used = 0;
  for (var i = 1; i < samples.length; i++) {
    final a = samples[i - 1];
    final b = samples[i];
    final t0 = (a['t'] as num?)?.toInt();
    final t1 = (b['t'] as num?)?.toInt();
    final rate = (b['fuelLh'] as num?)?.toDouble();
    if (t0 == null || t1 == null || rate == null) continue;
    final dtHours = (t1 - t0) / 3600000.0;
    if (dtHours <= 0 || dtHours > 0.01) continue;
    liters += rate * dtHours;
    used++;
  }
  if (used < 5 || liters <= 0) return null;
  return liters / distanceKm * 100;
}

/// 汇总本次行程能耗。
EnergySummary computeEnergySummary({
  required double distanceKm,
  double? userLPer100Km,
  double? vehicleLPer100Km,
  double? measuredLPer100Km,
  double? kwhPer100Km,
  double? fuelPricePerLiter,
  double? electricityPricePerKwh,
  List<Map<String, dynamic>> obdSamples = const [],
}) {
  double? fuel;
  var basis = EnergyBasis.none;
  final obd = obdFuelConsumptionLPer100Km(obdSamples, distanceKm);
  if (obd != null) {
    fuel = obd;
    basis = EnergyBasis.obdMeasured;
  } else if (measuredLPer100Km != null && measuredLPer100Km > 0) {
    fuel = measuredLPer100Km;
    basis = EnergyBasis.vehicleMeasured;
  } else if (vehicleLPer100Km != null && vehicleLPer100Km > 0) {
    fuel = vehicleLPer100Km;
    basis = EnergyBasis.vehicleMeasured;
  } else if (userLPer100Km != null && userLPer100Km > 0) {
    fuel = userLPer100Km;
    basis = EnergyBasis.userSetting;
  }
  double? electric;
  var eBasis = EnergyBasis.none;
  if (kwhPer100Km != null && kwhPer100Km > 0) {
    electric = kwhPer100Km;
    eBasis = EnergyBasis.userSetting;
  }
  final fuelCost =
      fuel != null && fuelPricePerLiter != null && fuelPricePerLiter > 0
      ? fuel / 100 * distanceKm * fuelPricePerLiter
      : null;
  final electricityCost =
      electric != null && electricityPricePerKwh != null
      ? electric / 100 * distanceKm * electricityPricePerKwh
      : null;
  return EnergySummary(
    lPer100Km: fuel,
    kwhPer100Km: electric,
    fuelBasis: basis,
    electricBasis: eBasis,
    fuelCost: fuelCost,
    electricityCost: electricityCost,
  );
}

/// 距上次保养的里程：总里程减去基准里程（基准缺失按 0，即全部计入）。
double kmSince(double odometerKm, double? baselineKm) =>
    math.max(0, odometerKm - (baselineKm ?? 0));
