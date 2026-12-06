/// 车库补全回归：老年款可选、旧档案可直接手动编辑。
import 'package:drive_track/vehicle_catalog.dart';
import 'package:drive_track/vehicle_catalog_page.dart';
import 'package:drive_track/vehicle_profile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('车型库补齐常见年款，旧年份也能选到', () {
    final porsche911 = vehicleModelsForBrand('porsche')
        .firstWhere((m) => m.name == '911');
    final years = porsche911.trims.map((t) => t.year).toSet();
    for (final year in ['2008', '2010', '2015', '2020', '2025']) {
      expect(years, contains(year), reason: '911 should have $year');
    }
    final legacy = porsche911.trims.firstWhere((t) => t.year == '2010');
    expect(legacy.name, contains('参数参考'));
    expect(vehicleTrimById(legacy.id)?.id, legacy.id);
  });

  testWidgets('旧版自定义档案直接进手动编辑，可改年份并保存', (tester) async {
    VehicleProfile? saved;
    final legacy = VehicleProfile(
      id: 'old-1',
      name: '老车',
      brand: '自填品牌',
      model: '老款',
      mode: VehicleMode.car,
      modelYear: '2003',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () async {
                saved = await Navigator.push<VehicleProfile>(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        VehicleCatalogPage(existing: legacy, newId: 'ignored'),
                  ),
                );
              },
              child: const Text('edit'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();
    // 不再强迫用户从品牌页重新选一遍资料库。
    expect(find.text('编辑车辆参数'), findsOneWidget);
    expect(find.text('2003'), findsOneWidget);

    final yearField = find.widgetWithText(TextField, '年款');
    await tester.enterText(yearField, '2005');
    for (var i = 0; i < 4; i++) {
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -380));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.id, 'old-1');
    expect(saved!.modelYear, '2005');
    expect(saved!.catalogTrimId, isNull);
    expect(saved!.trimName, isNotEmpty);
  });
}
