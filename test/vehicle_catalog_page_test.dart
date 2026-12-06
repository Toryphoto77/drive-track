import 'package:drive_track/vehicle_catalog_page.dart';
import 'package:drive_track/vehicle_brand_logo.dart';
import 'package:drive_track/vehicle_profile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('真实品牌车标使用黑底', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: VehicleBrandLogo(brand: '保时捷')),
      ),
    );
    final container = tester.widget<Container>(
      find
          .descendant(
            of: find.byType(VehicleBrandLogo),
            matching: find.byType(Container),
          )
          .first,
    );
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.color, Colors.black);
  });

  testWidgets('新增车辆只走品牌→车系→配置资料库并保存完整参数', (tester) async {
    VehicleProfile? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () async {
                saved = await Navigator.push<VehicleProfile>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const VehicleCatalogPage(newId: 'new-car'),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('选择品牌'), findsOneWidget);
    // 不再有旧版手工填写车辆名称、排量、车重的表单。
    expect(find.text('名称 *'), findsNothing);
    expect(find.byType(TextField), findsOneWidget); // 仅品牌搜索框。

    // 品牌网格按需构建，通过搜索进入目标品牌，同时覆盖搜索流程。
    await tester.enterText(find.byType(TextField), '保时捷');
    await tester.pumpAndSettle();
    final porsche = find.widgetWithText(InkWell, '保时捷');
    expect(porsche, findsOneWidget);
    await tester.tap(porsche);
    await tester.pumpAndSettle();
    expect(find.text('选择车系'), findsOneWidget);
    await tester.tap(find.text('911'));
    await tester.pumpAndSettle();
    expect(find.text('选择年款与配置'), findsOneWidget);
    await tester.tap(find.textContaining('GT3').first);
    await tester.pumpAndSettle();
    expect(find.text('确认车辆参数'), findsOneWidget);
    expect(find.text('3996 cc'), findsOneWidget);
    expect(find.text('375 kW'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('添加到我的车库'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('添加到我的车库'));
    await tester.pumpAndSettle();
    expect(saved, isNotNull);
    expect(saved!.id, 'new-car');
    expect(saved!.brand, '保时捷');
    expect(saved!.model, '911');
    expect(saved!.trimName, contains('GT3'));
    expect(saved!.displacementCc, 3996);
    expect(saved!.powerKw, 375);
    expect(saved!.catalogTrimId, isNotEmpty);
    expect(VehicleProfile.fromJson(saved!.toJson()).trimName, saved!.trimName);
  });
}
