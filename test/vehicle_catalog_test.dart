import 'dart:io';

import 'package:drive_track/vehicle_catalog.dart';
import 'package:drive_track/vehicle_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const expectedBrands = <String>{
    '大众',
    '丰田',
    '本田',
    '日产',
    '马自达',
    '斯巴鲁',
    '宝马',
    '奔驰',
    '奥迪',
    '保时捷',
    '法拉利',
    '兰博基尼',
    '迈凯伦',
    '沃尔沃',
    '凯迪拉克',
    '雷克萨斯',
    '福特',
    '现代',
    '起亚',
    '比亚迪',
    '特斯拉',
    '蔚来',
    '理想',
    '小鹏',
    '小米',
    '吉利',
    '长安',
    '长城',
    '奇瑞',
    '雅马哈',
    '川崎',
    '杜卡迪',
    'KTM',
    '春风',
  };

  test('保留全部 34 个旧品牌，每个品牌至少两个车系', () {
    final allBrandNames = vehicleCatalogBrands.map((brand) => brand.name).toSet();
    // expectedBrands 必须是总品牌集合的子集（旧 34 个全部保留）
    expect(expectedBrands.every((name) => allBrandNames.contains(name)), isTrue);
    // 总品牌数 ≥ 80
    expect(vehicleCatalogBrands.length, greaterThanOrEqualTo(80));
    for (final brand in vehicleCatalogBrands) {
      expect(brand.id, isNotEmpty, reason: brand.name);
      expect(brand.nameEn, isNotEmpty, reason: brand.name);
      expect(
        vehicleModelsForBrand(brand.id).length,
        greaterThanOrEqualTo(2),
        reason: brand.name,
      );
    }
  });

  test('品牌、车系和配置 ID 全局唯一，引用关系完整', () {
    final brandIds = vehicleCatalogBrands.map((brand) => brand.id).toList();
    expect(brandIds.toSet(), hasLength(brandIds.length));

    final motoBrandIds = <String>{
      'yamaha',
      'kawasaki',
      'ducati',
      'ktm',
      'cfmoto',
      'honda-motorrad',
      'suzuki',
      'honda-racing',
      'motoguzzi',
      'bmw-motorrad',
      'harley-davidson',
      'triumph',
      'aprilia',
      'royal-enfield',
      'vespa',
      'peugeot-scooter',
      'kymco',
      'sym',
    };

    final modelIds = <String>[];
    final trimIds = <String>[];
    for (final brand in vehicleCatalogBrands) {
      final models = vehicleModelsForBrand(brand.id);
      expect(
        models.map((model) => model.id).toSet().length,
        models.length,
        reason: '${brand.name} 车系 ID 重复',
      );
      for (final model in models) {
        modelIds.add(model.id);
        expect(model.brandId, brand.id, reason: model.id);
        expect(model.name, isNotEmpty, reason: model.id);
        expect(model.trims, isNotEmpty, reason: model.id);
        expect(
          model.mode,
          motoBrandIds.contains(brand.id) ? VehicleMode.moto : VehicleMode.car,
          reason: model.id,
        );
        for (final trim in model.trims) {
          trimIds.add(trim.id);
          expect(trim.name.trim(), isNotEmpty, reason: trim.id);
          expect(
            trim.year,
            matches(RegExp(r'^(18|19|20|21)\d{2}$')),
            reason: trim.id,
          );
          expect(trim.sourceUrl, startsWith('https://'), reason: trim.id);
          final numericValues = <num?>[
            trim.displacementCc,
            trim.powerKw,
            trim.torqueNm,
            trim.weightKg,
            trim.tankCapacityL,
            trim.consumptionLPer100Km,
          ];
          // 新增车系只先落名录，参数待逐条核对；未核实配置项允许全空，
          // 但标记为已核实的配置必须至少有一项真实参数。
          if (trim.dataVerified) {
            expect(
              numericValues.any((value) => value != null),
              isTrue,
              reason: '${trim.id} 已核实配置至少应有一项真实参数',
            );
          }
          for (final value in numericValues) {
            expect(value == null || value > 0, isTrue, reason: trim.id);
          }
        }
      }
    }
    expect(modelIds.toSet(), hasLength(modelIds.length));
    expect(trimIds.toSet(), hasLength(trimIds.length));
  });

  test('所有车标均为存在的本地真实 SVG，而非网页或首字替代', () {
    for (final brand in vehicleCatalogBrands) {
      expect(brand.logoAsset, 'assets/vehicle_logos/${brand.id}.svg');
      final file = File(brand.logoAsset);
      expect(file.existsSync(), isTrue, reason: brand.logoAsset);
      final svg = file.readAsStringSync();
      expect(svg, contains('<svg'), reason: brand.logoAsset);
      expect(
        svg.toLowerCase(),
        isNot(contains('<html')),
        reason: brand.logoAsset,
      );
      expect(svg.length, greaterThan(100), reason: brand.logoAsset);
    }
  });

  test('品牌和配置查询支持大小写、空白及未知输入', () {
    expect(vehicleBrandById('bmw')?.name, '宝马');
    expect(vehicleBrandById('missing'), isNull);
    expect(vehicleBrandByName(' Mercedes-Benz ')?.id, 'mercedes-benz');
    expect(vehicleBrandByName('雅马哈')?.id, 'yamaha');
    expect(vehicleBrandByName(' BMW ')?.id, 'bmw');
    expect(vehicleBrandByName(''), isNull);
    expect(canonicalVehicleBrand(' bmw '), '宝马');
    expect(canonicalVehicleBrand('奔驰'), '奔驰');
    expect(canonicalVehicleBrand('未知品牌'), isNull);
    expect(vehicleModelsForBrand('missing'), isEmpty);
    expect(vehicleTrimById('missing'), isNull);
    expect(vehicleTrimById('porsche-911-992-gt3-2022')?.name, contains('GT3'));
  });

  test('核心汽车配置保留真实参数类型与电动车字段约束', () {
    final gt3 = vehicleTrimById('porsche-911-992-gt3-2022')!;
    expect(gt3.year, '2022');
    expect(gt3.displacementCc, 3996.0);
    expect(gt3.powerKw, 375.0);
    expect(gt3.torqueNm, 470.0);
    expect(gt3.gearbox, isNotEmpty);

    final m3 = vehicleTrimById('bmw-m3-g80-2021')!;
    expect(m3.year, '2021');
    expect(m3.displacementCc, 2993.0);
    expect(m3.powerKw, 353.0);
    expect(m3.torqueNm, 550.0);

    final model3 = vehicleTrimById('tesla-model-3-rwd-2023')!;
    expect(model3.name, contains('Model 3'));
    expect(model3.displacementCc, isNull);
    expect(model3.powerKw, isA<double>());
    expect(model3.powerKw, greaterThan(0));
    for (final model in vehicleModelsForBrand('tesla')) {
      for (final trim in model.trims) {
        // 新增车系参数待核实；已核实的纯电配置才要求功率到位。
        if (!trim.dataVerified) continue;
        expect(trim.displacementCc, isNull, reason: trim.id);
        expect(trim.powerKw, isNotNull, reason: trim.id);
      }
    }
  });

  test('纯电品牌已核实配置保留功率且排量留空', () {
    for (final brandId in ['byd', 'tesla', 'nio', 'xpeng', 'xiaomi']) {
      for (final model in vehicleModelsForBrand(brandId)) {
        for (final trim in model.trims) {
          if (!trim.dataVerified) continue;
          expect(trim.displacementCc, isNull, reason: trim.id);
          expect(trim.powerKw, isA<double>(), reason: trim.id);
          expect(trim.powerKw, greaterThan(0), reason: trim.id);
        }
      }
    }
  });

  test('雅马哈 R3 使用摩托车参数且字段完整可查', () {
    final r3 = vehicleTrimById('yamaha-yzf-r3-2023')!;
    expect(r3.year, '2023');
    expect(r3.displacementCc, 321.0);
    expect(r3.powerKw, 30.9);
    expect(r3.torqueNm, 29.5);
    expect(r3.weightKg, 169.0);
    expect(r3.tankCapacityL, 14.0);
    expect(r3.gearbox, isNotEmpty);
    expect(r3.drivetrain, isNotEmpty);
  });

  // ====== 新增断言 ======

  test('扩充后品牌总数 ≥ 80，摩托品牌 ≥ 15', () {
    expect(vehicleCatalogBrands.length, greaterThanOrEqualTo(80));
    final motoBrandIds = <String>{
      'yamaha',
      'kawasaki',
      'ducati',
      'ktm',
      'cfmoto',
      'honda-motorrad',
      'suzuki',
      'honda-racing',
      'motoguzzi',
      'bmw-motorrad',
      'harley-davidson',
      'triumph',
      'aprilia',
      'royal-enfield',
      'vespa',
      'peugeot-scooter',
      'kymco',
      'sym',
    };
    final actualMotoBrandCount = vehicleCatalogBrands
        .where((b) => motoBrandIds.contains(b.id))
        .length;
    expect(actualMotoBrandCount, greaterThanOrEqualTo(15));
  });

  test('摩托品牌扩充后每个至少两个车系', () {
    const motoBrandIds = [
      'honda-motorrad',
      'suzuki',
      'honda-racing',
      'motoguzzi',
      'bmw-motorrad',
      'harley-davidson',
      'triumph',
      'aprilia',
      'royal-enfield',
      'vespa',
      'peugeot-scooter',
      'kymco',
      'sym',
    ];
    for (final brandId in motoBrandIds) {
      final models = vehicleModelsForBrand(brandId);
      expect(models.length, greaterThanOrEqualTo(2), reason: brandId);
      for (final model in models) {
        expect(model.mode, VehicleMode.moto, reason: model.id);
      }
    }
  });

  test('新增高性能核心车型可查', () {
    // Porsche 911 全系列
    expect(
      vehicleTrimById('porsche-911-992-turbo-s-2021')?.powerKw,
      greaterThan(400),
    );
    expect(
      vehicleTrimById('porsche-911-992-gt3-rs-2023')?.powerKw,
      greaterThan(500),
    );
    // BMW M Power
    expect(vehicleTrimById('bmw-m4-g82-competition-2021'), isNotNull);
    expect(vehicleTrimById('bmw-m5-f90-competition-2021'), isNotNull);
    // Audi RS
    expect(vehicleTrimById('audi-rs4-avant-b9-2020'), isNotNull);
    expect(vehicleTrimById('audi-rs5-sportback-f5-2020'), isNotNull);
    // VW Golf R/GTI
    expect(vehicleTrimById('volkswagen-golf-r-mk8-2021'), isNotNull);
    expect(vehicleTrimById('volkswagen-golf-gti-mk8-2021'), isNotNull);
    // 日系性能车
    expect(vehicleTrimById('honda-civic-type-r-fl5-2023'), isNotNull);
    expect(vehicleTrimById('subaru-wrx-sti-vab-2020'), isNotNull);
    expect(vehicleTrimById('mazda-rx-8-spirit-r-2012'), isNotNull);
    expect(vehicleTrimById('nissan-skyline-gt-r-r34-v-spec-2001'), isNotNull);
    // 美系肌肉车
    expect(vehicleTrimById('chevrolet-camaro-ss-2021'), isNotNull);
    expect(vehicleTrimById('dodge-challenger-hellcat-2021'), isNotNull);
  });

  test('中国新势力品牌车系可查', () {
    const newPowerBrands = [
      'zeekr',
      'aito',
      'im',
      'neta',
      'leapmotor',
      'voyah',
      'hiphi',
      'polestar',
    ];
    for (final brandId in newPowerBrands) {
      final models = vehicleModelsForBrand(brandId);
      expect(models.length, greaterThanOrEqualTo(2), reason: brandId);
    }
    // 极氪 001 参数检查
    final z001 = vehicleTrimById('zeekr-001-we-2023')!;
    expect(z001.powerKw, greaterThan(0));
    // Polestar 2 纯电检查
    final ps2 = vehicleTrimById('polestar-2-bst-edition-2023')!;
    expect(ps2.displacementCc, isNull);
    expect(ps2.powerKw, greaterThan(0));
  });

  test('法系品牌车系可查', () {
    const frenchBrands = ['peugeot', 'citroen', 'ds', 'renault', 'alpine', 'bugatti'];
    for (final brandId in frenchBrands) {
      final models = vehicleModelsForBrand(brandId);
      expect(models.length, greaterThanOrEqualTo(2), reason: brandId);
    }
    // Alpine A110 检查
    final a110 = vehicleTrimById('alpine-a110-s-2022')!;
    expect(a110.powerKw, greaterThan(200));
    // Bugatti Chiron 检查
    final chiron = vehicleTrimById('bugatti-chiron-super-sport-2022')!;
    expect(chiron.powerKw, greaterThan(1000));
  });

  test('英系/意系/韩系品牌车系可查', () {
    const ukBrands = ['lotus', 'aston-martin', 'bentley', 'rolls-royce', 'jaguar-land-rover'];
    const itBrands = ['maserati', 'alpha-romeo', 'fiat'];
    const krBrands = ['genesis'];
    for (final brandId in [...ukBrands, ...itBrands, ...krBrands]) {
      final models = vehicleModelsForBrand(brandId);
      expect(models.length, greaterThanOrEqualTo(2), reason: brandId);
    }
    // Maserati Levante 检查
    expect(vehicleTrimById('maserati-levante-trofeo-2022'), isNotNull);
    // Lotus Emira 检查
    expect(vehicleTrimById('lotus-emira-v6-2022'), isNotNull);
  });

  test('玩车人群常见车型补全且参数可核对', () {
    // 这些老牌性能车此前缺失；补全项只填公开整车级参数，来源链接
    // 全程保留并标记 dataVerified=false，界面显示“参数待核实”。
    const added = <String>{
      'toyota-gr86-24-2022',
      'subaru-brz-zd8-24-2022',
      'toyota-supra-a90-30-2020',
      'mazda-rx7-fd-13b-1995',
      'nissan-silvia-s15-specr-2000',
      'ford-focus-rs-mk3-23-2016',
      'porsche-panamera-30-2017',
      'porsche-cayenne-30-2018',
      'porsche-macan-20-2019',
      'honda-civic-type-r-fk8-20-2017',
      'mercedes-benz-s500-w222-2018',
    };
    final seen = <String>{};
    for (final brand in vehicleCatalogBrands) {
      for (final model in vehicleModelsForBrand(brand.id)) {
        for (final trim in model.trims) {
          if (!added.contains(trim.id)) continue;
          seen.add(trim.id);
          expect(trim.sourceUrl, isNotEmpty, reason: trim.id);
          expect(trim.sourceUrl, startsWith('https://'), reason: trim.id);
          expect(trim.dataVerified, isFalse, reason: trim.id);
          expect(trim.displacementCc, greaterThan(0), reason: trim.id);
          expect(trim.powerKw, greaterThan(0), reason: trim.id);
          expect(trim.torqueNm, greaterThan(0), reason: trim.id);
        }
      }
    }
    expect(seen, added, reason: '全部补全车型应可在品牌库中查到');
  });

  test('配置总数 ≥ 300', () {
    var totalTrims = 0;
    var totalModels = 0;
    for (final brand in vehicleCatalogBrands) {
      final models = vehicleModelsForBrand(brand.id);
      totalModels += models.length;
      for (final model in models) {
        totalTrims += model.trims.length;
      }
    }
    expect(totalModels, greaterThanOrEqualTo(150));
    expect(totalTrims, greaterThanOrEqualTo(300));
  });
}
