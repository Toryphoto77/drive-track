/// 刹车片寿命追踪测试。
/// - 四项维护（保养/轮胎/刹车片/年检）都产出状态；
/// - 刹车片按里程临近/到期判定，与轮胎间隔独立；
/// - 自定义间隔生效；未设基准（0 已用）显示未到期。
import 'package:drive_track/maintenance.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 11);

  test('四项维护齐全，刹车片标签正确', () {
    final report = evaluateMaintenance(
      kmSinceService: 1000,
      kmSinceTires: 1000,
      kmSinceBrakes: 1000,
      lastInspection: now,
      now: now,
    );
    expect(report.statuses.length, 4);
    expect(
      report.statuses.map((s) => s.item).toList(),
      [
        MaintenanceItem.service,
        MaintenanceItem.tires,
        MaintenanceItem.brakes,
        MaintenanceItem.inspection,
      ],
    );
    final brakes = report.statuses.firstWhere(
      (s) => s.item == MaintenanceItem.brakes,
    );
    expect(brakes.item.label, '刹车片');
    expect(brakes.item.unit, 'km');
  });

  test('刹车片临近与到期判定独立', () {
    final warn = evaluateMaintenance(
      kmSinceService: 0,
      kmSinceTires: 0,
      kmSinceBrakes: 28500, // 默认 30000 间隔，95% → 临近
      lastInspection: now,
      now: now,
    );
    final b = warn.statuses.firstWhere((s) => s.item == MaintenanceItem.brakes);
    expect(b.warn, isTrue);
    expect(b.due, isFalse);
    expect(b.remaining, 1500);

    final due = evaluateMaintenance(
      kmSinceService: 0,
      kmSinceTires: 0,
      kmSinceBrakes: 31000,
      lastInspection: now,
      now: now,
    );
    final d = due.statuses.firstWhere((s) => s.item == MaintenanceItem.brakes);
    expect(d.due, isTrue);
    expect(d.remaining, lessThan(0));
  });

  test('自定义刹车片间隔生效', () {
    final report = evaluateMaintenance(
      kmSinceService: 0,
      kmSinceTires: 0,
      kmSinceBrakes: 18000,
      lastInspection: now,
      now: now,
      rules: const MaintenanceRules(brakeIntervalKm: 20000),
    );
    final b = report.statuses.firstWhere((s) => s.item == MaintenanceItem.brakes);
    expect(b.remaining, 2000);
    expect(b.due, isFalse);
  });

  test('未设刹车片基准（已用 0）不误判到期', () {
    final report = evaluateMaintenance(
      kmSinceService: 0,
      kmSinceTires: 0,
      kmSinceBrakes: 0,
      lastInspection: now,
      now: now,
    );
    final b = report.statuses.firstWhere((s) => s.item == MaintenanceItem.brakes);
    expect(b.due, isFalse);
    expect(b.remaining, 30000);
  });
}
