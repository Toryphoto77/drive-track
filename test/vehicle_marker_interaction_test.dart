import 'package:drive_track/models.dart';
import 'package:drive_track/theme_settings_page.dart';
import 'package:drive_track/vehicle_markers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _accent = Color(0xFF00A19B);

Future<void> _pumpSection(
  WidgetTester tester, {
  ValueChanged<VehicleMarkerSelection>? onChanged,
  double width = 400,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: DriveTrackTheme.dark(_accent),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          body: ListView(
            children: [
              VehicleMarkerSettingsSection(
                accentColor: _accent,
                onChanged: onChanged,
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('主题页地图车标选项', () {
    testWidgets('车型标签使用主题色，选项卡是手势滑动分页而非平铺药丸', (tester) async {
      await _pumpSection(tester);
      // 平铺的 SegmentedButton 已被手势滑动 PageView 取代。
      expect(find.byType(SegmentedButton<TripMode>), findsNothing);
      expect(find.byKey(const ValueKey('vehicle-marker-pager')), findsOneWidget);
      expect(find.byType(PageView), findsOneWidget);

      // 标签行居中且当前选中的“汽车”带主题色。
      final carLabel = find.ancestor(
        of: find.text('汽车'),
        matching: find.byType(GestureDetector),
      );
      expect(carLabel, findsOneWidget);
      final carContainer = tester.widget<Container>(
        find.descendant(of: carLabel, matching: find.byType(Container)),
      );
      final decoration = carContainer.decoration as BoxDecoration;
      expect(decoration.color, _accent.withValues(alpha: 0.18));

      expect(find.text('真车风格 · 三维网格'), findsNothing);
      expect(
        find.byKey(const Key('vehicle-marker-interactive-preview')),
        findsNothing,
      );
      expect(find.byKey(const Key('vehicle-marker-view-angle')), findsNothing);
      expect(find.byKey(const Key('vehicle-marker-view-zoom')), findsNothing);
      expect(find.text('拖动旋转 · 双指缩放 · 双击复位'), findsNothing);
      expect(find.textContaining('三维造型'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(VehicleMarkerSettingsSection),
          matching: find.byType(GridView),
        ),
        findsOneWidget,
      );
    });

    testWidgets('点选卡片立即更新选中态并保留原选择回调', (tester) async {
      VehicleMarkerSelection? selected;
      await _pumpSection(tester, onChanged: (value) => selected = value);
      final pista = find.byKey(
        const Key('vehicle-marker-option-car-ferrari488Pista'),
      );
      await tester.tap(pista);
      await tester.pump();
      expect(selected?.streetCar, CarMarkerStyle.ferrari488Pista);
      expect(selected?.toJson()['vehicleMarkerStreetCar'], 'ferrari488Pista');
      expect(
        find.descendant(of: pista, matching: find.byIcon(Icons.check_circle)),
        findsOneWidget,
      );
    });

    testWidgets('地图车标只保留汽车与摩托，摩托可切换且不显示卡丁车 tab', (tester) async {
      VehicleMarkerSelection? selected;
      await _pumpSection(tester, onChanged: (value) => selected = value);

      // 卡丁车 tab 已按产品要求移除。
      expect(find.text('卡丁车'), findsNothing);

      await tester.tap(find.text('摩托'));
      await tester.pumpAndSettle();
      // 摩托页只保留红（杜卡迪）/ 蓝（雅马哈）两款，其余不再展示。
      expect(
        find.byKey(const Key('vehicle-marker-option-moto-ducati')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('vehicle-marker-option-moto-yamaha')),
        findsOneWidget,
      );
      for (final removed in ['honda', 'kawasaki', 'cfmoto', 'zmoto']) {
        expect(
          find.byKey(Key('vehicle-marker-option-moto-$removed')),
          findsNothing,
          reason: '$removed 不应再出现在摩托选择页',
        );
      }
      await tester.tap(
        find.byKey(const Key('vehicle-marker-option-moto-yamaha')),
      );
      await tester.pump();
      expect(selected?.moto, MotoMarkerStyle.yamaha);
    });

    testWidgets('两页都是固定单行：卡片从顶部整齐排列，不沉底不被裁切', (tester) async {
      await _pumpSection(tester);
      final pager = find.byKey(const ValueKey('vehicle-marker-pager'));
      final pagerRect = tester.getRect(pager);
      // 固定单行 128px：页_viewport 与卡片同高，卡片从顶部铺满。
      expect(pagerRect.height, 128);
      for (final key in ['porsche911', 'ferrari488Pista']) {
        final card = tester.getRect(
          find.byKey(Key('vehicle-marker-option-car-$key')),
        );
        expect(card.top, pagerRect.top, reason: '$key 卡片应贴着分页顶部，不沉底');
        expect(card.bottom, pagerRect.bottom, reason: '$key 卡片不应被裁切');
      }
    });

    testWidgets('车型选项在 320 宽度与 1.3 倍文字下不溢出', (tester) async {
      await _pumpSection(tester, width: 320, textScale: 1.3);
      expect(find.byKey(const ValueKey('vehicle-marker-pager')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('旧持久化 key 不变', () {
      const selection = VehicleMarkerSelection(
        car: CarMarkerStyle.offroad,
        moto: MotoMarkerStyle.honda,
        bike: BikeMarkerStyle.city,
      );
      expect(selection.toJson(), {
        'vehicleMarkerCar': 'offroad',
        'vehicleMarkerStreetCar': 'porsche911',
        'vehicleMarkerMoto': 'honda',
        'vehicleMarkerBike': 'city',
      });
    });
  });
}
