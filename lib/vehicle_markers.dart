import 'app_locale.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'models.dart';
import 'perspective_projection.dart';
import 'vehicle_3d_models.dart';

/// 地图车标选择与画笔。
///
/// 汽车与卡丁车使用 vehicle_3d_models.dart 中自建的三维顶点、
/// 面与轮组，经透视投影、逐面深度排序和方向光照后仍由 CustomPainter
/// 绘制；headingDeg 是绕车辆竖轴的航向，pitchDeg 是观察俯仰角。
/// 模型只追求可辨识的车型比例与结构，不使用品牌 Logo，不声称是品牌
/// 授权或精确复刻模型。地图仍沿用 markerFor / markerPainterFor 接口。
/// 摩托与自行车保留原有轻量矢量画笔，品牌名只表示外观风格。

// ------------------------------------------------------------------
// 风格枚举（styleKey 即持久化存的值，改名会断旧存档，勿随意改）
// ------------------------------------------------------------------

/// 汽车车体：轿车 / 跑车 / SUV / 皮卡 / 越野车 / 911 / 488 Pista。
/// 只追加、不改名、不调顺序：旧存档的 'sedan' / 'sport' 不受影响；
/// 新值追加在后。streetCarMarkerStyles 只把 911 / 488 暴露给街道车模，
/// legacyCarMarkerStyles 保留给卡丁车与旧存档。
enum CarMarkerStyle {
  sedan,
  sport,
  suv,
  pickup,
  offroad,
  porsche911,
  ferrari488Pista,
}

/// 街道记录页可选的汽车车模（默认 911）。
const List<CarMarkerStyle> streetCarMarkerStyles = [
  CarMarkerStyle.porsche911,
  CarMarkerStyle.ferrari488Pista,
];

/// 卡丁车沿用的旧汽车风格；不包含 911 / 488，避免改到赛道那套车模。
const List<CarMarkerStyle> legacyCarMarkerStyles = [
  CarMarkerStyle.sedan,
  CarMarkerStyle.sport,
  CarMarkerStyle.suv,
  CarMarkerStyle.pickup,
  CarMarkerStyle.offroad,
];

extension CarMarkerStyleLabel on CarMarkerStyle {
  String get key => name;
  String get label => switch (this) {
    CarMarkerStyle.sedan => '轿车',
    CarMarkerStyle.sport => '跑车',
    CarMarkerStyle.suv => 'SUV',
    CarMarkerStyle.pickup => '皮卡',
    CarMarkerStyle.offroad => '越野车',
    CarMarkerStyle.porsche911 => '911 风格',
    CarMarkerStyle.ferrari488Pista => '488 Pista 风格',
  };

  /// 选择页副文案：一眼区分的造型要点（只描述本页画出的轮廓）。
  String get blurb => switch (this) {
    CarMarkerStyle.sedan => '三厢 · 修长车顶',
    CarMarkerStyle.sport => '低趴 · 尾翼',
    CarMarkerStyle.suv => '高车身 · 方正轮廓 · 行李架',
    CarMarkerStyle.pickup => '驾驶舱 + 开放货斗',
    CarMarkerStyle.offroad => '粗轮胎 · 行李架 · 前杠',
    CarMarkerStyle.porsche911 => '宽后轮拱 · 溜背 · 贯穿尾灯',
    CarMarkerStyle.ferrari488Pista => '中置引擎 · 宽体 · 四圆尾灯',
  };
  static CarMarkerStyle fromKey(String? k) => CarMarkerStyle.values.firstWhere(
    (e) => e.name == k,
    orElse: () => CarMarkerStyle.sedan,
  );

  /// 街道车模专用解析：缺省 / 非法值都回落到 911。
  static CarMarkerStyle fromStreetKey(String? k) =>
      streetCarMarkerStyles.firstWhere(
        (e) => e.name == k,
        orElse: () => CarMarkerStyle.porsche911,
      );
}

/// 摩托风格：名字仅作风格区分，非官方授权模型。
enum MotoMarkerStyle { ducati, yamaha, honda, kawasaki, cfmoto, zmoto }

extension MotoMarkerStyleLabel on MotoMarkerStyle {
  String get key => name;
  String get label => switch (this) {
    MotoMarkerStyle.ducati => '杜卡迪风格',
    MotoMarkerStyle.yamaha => '雅马哈风格',
    MotoMarkerStyle.honda => '本田风格',
    MotoMarkerStyle.kawasaki => '川崎风格',
    MotoMarkerStyle.cfmoto => '春风风格',
    MotoMarkerStyle.zmoto => '张雪机车风格',
  };

  /// 品牌色点缀（自设近似色，仅用于车身一小块点缀色，非官方配色表）。
  Color get accent => switch (this) {
    MotoMarkerStyle.ducati => const Color(0xFFCC0000),
    MotoMarkerStyle.yamaha => const Color(0xFF0033CC),
    MotoMarkerStyle.honda => const Color(0xFFCC0000),
    MotoMarkerStyle.kawasaki => const Color(0xFF00AA44),
    MotoMarkerStyle.cfmoto => const Color(0xFFE86A17),
    MotoMarkerStyle.zmoto => const Color(0xFFC8102E),
  };

  /// 选择页副文案：只描述本页画出的轮廓。
  String get blurb => switch (this) {
    MotoMarkerStyle.ducati => '仿赛 · 宽整流罩',
    MotoMarkerStyle.yamaha => '仿赛 · 均衡车身',
    MotoMarkerStyle.honda => '街车 · 窄车身',
    MotoMarkerStyle.kawasaki => '仿赛 · 尖鼻',
    MotoMarkerStyle.cfmoto => '街车 · 紧凑车体',
    MotoMarkerStyle.zmoto => '仿赛 · 流线车身',
  };
  static MotoMarkerStyle fromKey(String? k) => MotoMarkerStyle.values
      .firstWhere((e) => e.name == k, orElse: () => MotoMarkerStyle.ducati);
}

/// 自行车轮廓：公路 / 山地 / 城市。
enum BikeMarkerStyle { road, mountain, city }

extension BikeMarkerStyleLabel on BikeMarkerStyle {
  String get key => name;
  String get label => switch (this) {
    BikeMarkerStyle.road => '公路',
    BikeMarkerStyle.mountain => '山地',
    BikeMarkerStyle.city => '城市',
  };

  /// 选择页副文案：只描述本页画出的轮廓。
  String get blurb => switch (this) {
    BikeMarkerStyle.road => '弯把 · 细胎',
    BikeMarkerStyle.mountain => '宽胎 · 平把',
    BikeMarkerStyle.city => '上翘把 · 通勤',
  };
  static BikeMarkerStyle fromKey(String? k) => BikeMarkerStyle.values
      .firstWhere((e) => e.name == k, orElse: () => BikeMarkerStyle.road);
}

// ------------------------------------------------------------------
// 选择模型与持久化键（总协调接入 store / AppPrefs 时照此键名写）
// ------------------------------------------------------------------
//
// 建议写进现有 profile.json（与 AppPrefs 同一文件，不另起文件）：
//   'vehicleMarkerCar'   : 'sedan' | 'sport' | 'suv' | 'pickup' |
//                            'offroad'                  （默认 'sedan'）
//   'vehicleMarkerStreetCar' : 'porsche911' | 'ferrari488Pista'
//                                                          （默认 'porsche911'）
//   'vehicleMarkerMoto'  : 'ducati'|'yamaha'|'honda'|'kawasaki'
//                                                          （默认 'ducati'）
//   'vehicleMarkerBike'  : 'road' | 'mountain' | 'city' （默认 'road'）
// 旧存档缺失任一键时按上述默认值回填，不崩溃、不编造已选记录。

/// 三模式各自的车标选择（一次只对当前模式生效，另两模式各自保留）。
/// car 仍供卡丁车与旧存档使用；streetCar 只给街道记录页的汽车。
class VehicleMarkerSelection {
  final CarMarkerStyle car;
  final CarMarkerStyle streetCar;
  final MotoMarkerStyle moto;
  final BikeMarkerStyle bike;

  const VehicleMarkerSelection({
    this.car = CarMarkerStyle.sedan,
    this.streetCar = CarMarkerStyle.porsche911,
    this.moto = MotoMarkerStyle.ducati,
    this.bike = BikeMarkerStyle.road,
  });

  /// 按当前出行模式取 styleKey（给地图层用）。
  String keyFor(TripMode mode) => switch (mode) {
    TripMode.car => streetCar.key,
    TripMode.moto => moto.key,
    TripMode.kart => car.key,
    TripMode.bike => bike.key,
  };

  Map<String, dynamic> toJson() => {
    'vehicleMarkerCar': car.key,
    'vehicleMarkerStreetCar': streetCar.key,
    'vehicleMarkerMoto': moto.key,
    'vehicleMarkerBike': bike.key,
  };

  static VehicleMarkerSelection fromJson(Map<String, dynamic> j) =>
      VehicleMarkerSelection(
        car: CarMarkerStyleLabel.fromKey(j['vehicleMarkerCar'] as String?),
        streetCar: CarMarkerStyleLabel.fromStreetKey(
          j['vehicleMarkerStreetCar'] as String?,
        ),
        moto: MotoMarkerStyleLabel.fromKey(j['vehicleMarkerMoto'] as String?),
        bike: BikeMarkerStyleLabel.fromKey(j['vehicleMarkerBike'] as String?),
      );

  VehicleMarkerSelection copyWith({
    CarMarkerStyle? car,
    CarMarkerStyle? streetCar,
    MotoMarkerStyle? moto,
    BikeMarkerStyle? bike,
  }) => VehicleMarkerSelection(
    car: car ?? this.car,
    streetCar: streetCar ?? this.streetCar,
    moto: moto ?? this.moto,
    bike: bike ?? this.bike,
  );
}

/// 当前模式下可选的风格名（给选择页列表用，不含画笔）。
List<String> markerOptionsFor(TripMode mode) => switch (mode) {
  TripMode.car => streetCarMarkerStyles.map((e) => e.label).toList(),
  TripMode.moto => MotoMarkerStyle.values.map((e) => e.label).toList(),
  TripMode.kart => legacyCarMarkerStyles.map((e) => e.label).toList(),
  TripMode.bike => BikeMarkerStyle.values.map((e) => e.label).toList(),
};

// ------------------------------------------------------------------
// 自绘画笔：全部矢量路径，不用任何图片资源，更不用官方 Logo
// ------------------------------------------------------------------

class VehicleMarkerPainter extends CustomPainter {
  final TripMode mode;
  final String styleKey;

  /// 车体主色；不传时按模式取默认值（汽车深灰 / 摩托黑 / 自行车灰）。
  final Color? bodyColor;

  /// 回放专用车色覆盖：Car 模式下 911 / 488 的车漆是固定配色（见
  /// [_paintCar]），bodyColor 对它们无效。3D 回放需要一个统一醒目的
  /// 「小红车」当前位置图标，故单独给这个入口传色，强制覆盖固定车漆；
  /// 地图车库 / 车标选择页不传，保持 911 黑 / 488 红的实拍语义不变。
  final Color? replayBodyColor;

  /// 朝向（度，0 = 正北朝上）；地图层按 GPS 航向传入，静态预览传 0。
  final double headingDeg;

  /// 俯仰角（度，0 = 俯视，不压扁；默认 0，保持旧外观）。
  /// 街道 3D 视角用 35 / 50 / 65°：角度越大，车体纵向压扁越狠、
  /// 侧壁挤出越厚、地面阴影拉得越长（见 perspectiveMarkerScale
  /// 与 perspectiveExtrudeFactor，与透视投影同一套数）。
  /// 注意：记录页场景级压扁由外层 canvas 做，传给记录页的画笔
  /// 保持 pitchDeg = 0，不要两处叠加；本字段供 markerFor 直画
  /// （如选择页大预览）与将来调用方直传时用。
  final double pitchDeg;

  /// 三维预览的额外缩放倍率；地图车标保持 1。
  final double zoom;

  /// true 时相机放到车尾后上方：能看到车顶、侧面和车尾三个面，
  /// 车头仍朝上，不改变车标朝向语义。
  final bool viewFromRear;

  /// 3/4 侧视的相机偏航角（只影响投影观感，不影响车辆真实朝向）。
  /// 没有偏航时侧面与视线平行，会看不到侧面转折。
  final double viewYawDeg;

  /// 街道记录页用的高对比光照：受光面更亮、背光面更暗，
  /// 小尺寸下也能看出体积转折；其他入口保持默认柔和光照。
  final bool highContrast;

  const VehicleMarkerPainter({
    required this.mode,
    required this.styleKey,
    this.bodyColor,
    this.replayBodyColor,
    this.headingDeg = 0,
    this.pitchDeg = 0,
    this.zoom = 1,
    this.viewFromRear = false,
    this.viewYawDeg = 0,
    this.highContrast = false,
  });

  /// 俯仰强度 0..1.2（0 = 俯视）：挤出与阴影据此加深。
  double get _pitchT => pitchDeg <= 0
      ? 0
      : (clampPitchDeg(pitchDeg) / perspectiveDefaultPitchDeg).clamp(0.0, 1.2);

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2, cy = size.height / 2;
    canvas.save();
    canvas.translate(cx, cy);
    final meshVehicle = mode == TripMode.car || mode == TripMode.kart;
    if (!meshVehicle) {
      canvas.rotate(headingDeg * math.pi / 180);
      if (pitchDeg > 0) {
        final (sx, sy) = perspectiveMarkerScale(pitchDeg);
        canvas.scale(sx, sy);
      }
    }
    canvas.translate(-cx, -cy);
    switch (mode) {
      case TripMode.car:
        _paintCar(canvas, size);
      case TripMode.moto:
        _paintMoto(canvas, size, MotoMarkerStyleLabel.fromKey(styleKey));
      case TripMode.kart:
        _paintCar(canvas, size);
      case TripMode.bike:
        _paintBike(canvas, size, BikeMarkerStyleLabel.fromKey(styleKey));
    }
    canvas.restore();
  }

  /// 双层地面阴影：外层宽淡投影（离地高度感）+ 内层
  /// 紧贴车体的深色接触影（地面贴合感），两者都向右下偏移，
  /// 光源方向一致，车标不飘。俯仰角越大，阴影向右下拖得越长
  /// （按 _pitchT 拉伸偏移与宽度，模拟低角度光照下的拖影）。
  void _shadow(Canvas canvas, Size size, double wFrac, double hFrac) {
    final w = size.width, h = size.height;
    final stretch = 1 + 0.6 * _pitchT;
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(
          w * 0.5 + w * 0.05 * stretch,
          h * 0.5 + h * 0.07 * stretch,
        ),
        width: w * (wFrac + 0.10),
        height: h * (hFrac + 0.04),
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.22),
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(
          w * 0.5 + w * 0.02 * stretch,
          h * 0.5 + h * 0.03 * stretch,
        ),
        width: w * wFrac,
        height: h * hFrac,
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.50),
    );
  }

  void _paintCar(Canvas canvas, Size size) {
    final isKart = mode == TripMode.kart;
    _shadow(canvas, size, isKart ? 0.78 : 0.64, 0.82);
    // 街道记录页传 911 / 488 的 key 时走专用网格；其余 key 仍先归一化，
    // 保持行程详情/车标选择页的既有行为不变。
    final meshKey = switch (styleKey) {
      '911' || 'porsche911' => '911',
      'pista' || 'ferrari488Pista' => 'pista',
      _ => CarMarkerStyleLabel.fromKey(styleKey).key,
    };
    // 911 按实拍图固定为黑色车漆，488 Pista 固定为红色车漆与白色条纹；
    // 两者不再跟随主题色，避免用户换主题后和参考图对不上。
    // 只有 3D 回放这一种入口传 replayBodyColor，强制覆盖成醒目的小红车。
    final base = replayBodyColor ??
        switch (meshKey) {
          '911' => const Color(0xFF262B31),
          'pista' => const Color(0xFFD40808),
          _ => bodyColor ?? const Color(0xFF52636F),
        };
    final mesh = isKart
        ? Vehicle3DMesh.kart(meshKey)
        : Vehicle3DMesh.car(meshKey);
    final faces = projectVehicle3DMesh(
      mesh,
      size,
      yawDeg: headingDeg + viewYawDeg,
      pitchDeg: pitchDeg,
      zoom: zoom,
      viewFromRear: viewFromRear,
    );
    for (final face in faces) {
      final materialColor = switch (face.source.material) {
        Vehicle3DMaterial.body => base,
        Vehicle3DMaterial.glass => switch (meshKey) {
          '911' => const Color(0xFF2A343C),
          'pista' => const Color(0xFF223039),
          _ => const Color(0xFF8EB5C9),
        },
        Vehicle3DMaterial.tyre => const Color(0xFF111419),
        Vehicle3DMaterial.rim => const Color(0xFFD5DCE2),
        Vehicle3DMaterial.headlight => const Color(0xFFFFF1B0),
        Vehicle3DMaterial.tailLight => const Color(0xFFFF3B30),
        Vehicle3DMaterial.metal => const Color(0xFF8E9AA3),
        Vehicle3DMaterial.dark => const Color(0xFF20262C),
        Vehicle3DMaterial.seat => const Color(0xFF181B20),
        Vehicle3DMaterial.stripe => const Color(0xFFF2F2EE),
        Vehicle3DMaterial.plate => const Color(0xFFE7E7DF),
        Vehicle3DMaterial.engineGlass => const Color(0xFF2F3B45),
      };
      final emissive =
          face.source.material == Vehicle3DMaterial.headlight ||
          face.source.material == Vehicle3DMaterial.tailLight;
      final isBody = face.source.material == Vehicle3DMaterial.body;
      Color color;
      if (emissive) {
        color = materialColor;
      } else if (highContrast) {
        // 高对比：顶面亮、侧面暗、车尾最暗，体积一眼可辨。
        final shade = switch (face.source.material) {
          Vehicle3DMaterial.glass => 0.34 + face.illumination * 0.66,
          Vehicle3DMaterial.stripe => 0.58 + face.illumination * 0.42,
          Vehicle3DMaterial.plate => 0.45 + face.illumination * 0.55,
          Vehicle3DMaterial.engineGlass => 0.30 + face.illumination * 0.70,
          _ => 0.12 + 0.88 * math.pow(face.illumination, 2.2),
        };
        // 黑色 911 用“深色环境光→车漆高光”的插值，纯黑相乘会把
        // 分面全部压成一片，看不出车顶/车尾转折。回放覆盖成红车时不能
        // 再用这个近黑底，否则红色被压暗；改走下面的“红车较亮”分支。
        if (isBody && meshKey == '911' && replayBodyColor == null) {
          color = Color.lerp(
            const Color(0xFF05070A),
            materialColor,
            0.30 + 0.70 * math.pow(face.illumination, 1.6),
          )!;
        } else if (isBody &&
            (meshKey == 'pista' || replayBodyColor != null)) {
          // 红色车漆整体更亮，避免后立面被压成暗红。
          color = Color.lerp(
            Colors.black,
            materialColor,
            0.30 + 0.70 * face.illumination,
          )!;
        } else {
          color = Color.lerp(
            Colors.black,
            materialColor,
            shade.clamp(0.0, 1.0),
          )!;
        }
      } else {
        color = Color.lerp(
          Colors.black,
          materialColor,
          0.42 + face.illumination * 0.58,
        )!;
      }
      final path = Path()..moveTo(face.points.first.dx, face.points.first.dy);
      for (final point in face.points.skip(1)) {
        path.lineTo(point.dx, point.dy);
      }
      path.close();
      canvas.drawPath(path, Paint()..color = color);
      // 车身靠连续光照分面，不描黑边，避免预览呈现“线框网格”；
      // 玻璃、轮胎与机械细节保留很淡的轮廓来提高小尺寸辨识度。
      if (size.shortestSide >= 40 &&
          face.source.material != Vehicle3DMaterial.body) {
        canvas.drawPath(
          path,
          Paint()
            ..color = Colors.black.withValues(alpha: 0.16)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.45,
        );
      }
    }
  }

  void _paintMoto(Canvas canvas, Size size, MotoMarkerStyle style) {
    // 真实俯视摩托构造（车头朝上 = 航向前方）：
    // 前轮 → 前叉 → 车把（含后视镜）→ 整流罩 / 油箱 → 座垫 → 后轮，
    // 左右对称、前后沿车体轴线排布，符合从正上方观察的真实结构。
    // 仿赛（ducati/yamaha/kawasaki/zmoto）有尖鼻整流罩，街车
    // （honda/cfmoto）整流罩更窄、车把更高更宽。
    //
    // 对比度：旧版车体默认 #3A424B 与深色预览格 #14161C / 深色底图几乎
    // 同色，图标看不清。现车体一律用高亮银灰渐变 + 白色描边，并用
    // bodyColor（品牌色）提亮后作面板；无论底图深浅都能一眼认出。
    final w = size.width, h = size.height;
    final cx = w * 0.5;
    _shadow(canvas, size, 0.30, 0.92);

    final sporty = switch (style) {
      MotoMarkerStyle.ducati ||
      MotoMarkerStyle.yamaha ||
      MotoMarkerStyle.kawasaki ||
      MotoMarkerStyle.zmoto => true,
      MotoMarkerStyle.honda || MotoMarkerStyle.cfmoto => false,
    };

    // 高亮车体：以品牌色为底色向白色提亮，保证深色背景上可辨。
    final raw = bodyColor ?? style.accent;
    final light = Color.lerp(raw, Colors.white, 0.62)!;
    final mid = Color.lerp(raw, Colors.white, 0.34)!;
    final dark = Color.lerp(raw, const Color(0xFF202830), 0.38)!;
    final body = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [light, mid, dark],
      ).createShader(Rect.fromLTWH(w * 0.32, h * 0.16, w * 0.36, h * 0.62));
    final outline = Paint()
      ..color = Colors.white.withValues(alpha: 0.7)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.0, w * 0.022);
    final tyre = Paint()..color = const Color(0xFF101216);
    final rim = Paint()
      ..color = const Color(0xFFC7D0DA)
      ..strokeCap = StrokeCap.round;
    final fork = Paint()
      ..color = const Color(0xFFB8C2CC)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.max(1.2, w * 0.026);
    final hair = math.max(1.0, w * 0.016);

    // 前后轮：纵向胶囊轮胎 + 亮色轮毂线，前轮在上方。
    final tw = w * (sporty ? 0.135 : 0.12);
    for (final yc in [0.15, 0.85]) {
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(cx, h * yc),
          width: tw,
          height: h * 0.18,
        ),
        const Radius.circular(5),
      );
      canvas.drawRRect(rect, tyre);
      canvas.drawRRect(rect, outline..strokeWidth = hair);
      canvas.drawLine(
        Offset(cx, h * yc - h * 0.055),
        Offset(cx, h * yc + h * 0.055),
        rim..strokeWidth = math.max(1.0, w * 0.02),
      );
    }

    // 前叉：从转向头分两路连到前轮轴（俯视呈 V 形，符合真实结构）。
    canvas.drawLine(Offset(cx - tw * 0.32, h * 0.17), Offset(cx - w * 0.05, h * 0.34), fork);
    canvas.drawLine(Offset(cx + tw * 0.32, h * 0.17), Offset(cx + w * 0.05, h * 0.34), fork);
    // 后摇臂：座垫下方连到后轮轴。
    canvas.drawLine(Offset(cx - w * 0.05, h * 0.62), Offset(cx - tw * 0.30, h * 0.82), fork);
    canvas.drawLine(Offset(cx + w * 0.05, h * 0.62), Offset(cx + tw * 0.30, h * 0.82), fork);

    // 前整流罩 / 车身：仿赛从尖鼻向后展开成宽整流罩；街车窄而圆。
    final frontPath = Path();
    if (sporty) {
      frontPath
        ..moveTo(cx, h * 0.20)
        ..lineTo(cx - w * 0.10, h * 0.36)
        ..lineTo(cx - w * 0.15, h * 0.52)
        ..lineTo(cx + w * 0.15, h * 0.52)
        ..lineTo(cx + w * 0.10, h * 0.36)
        ..close();
    } else {
      frontPath
        ..moveTo(cx - w * 0.08, h * 0.31)
        ..lineTo(cx - w * 0.12, h * 0.50)
        ..lineTo(cx + w * 0.12, h * 0.50)
        ..lineTo(cx + w * 0.08, h * 0.31)
        ..close();
    }
    canvas.drawPath(frontPath, body);
    canvas.drawPath(frontPath, outline);

    // 油箱 + 座垫：中段最宽，向后收窄（真实摩托的俯视轮廓）。
    final tank = RRect.fromRectAndRadius(
      Rect.fromLTWH(cx - w * 0.15, h * 0.42, w * 0.30, h * 0.16),
      const Radius.circular(9),
    );
    canvas.drawRRect(tank, body);
    canvas.drawRRect(tank, outline..strokeWidth = hair);
    final seat = RRect.fromRectAndRadius(
      Rect.fromLTWH(cx - w * 0.065, h * 0.56, w * 0.13, h * 0.14),
      const Radius.circular(7),
    );
    canvas.drawRRect(seat, Paint()..color = const Color(0xFF2A3038));
    canvas.drawRRect(seat, outline..strokeWidth = hair);

    // 车把：前部横杆 + 两端把套 + 一对后视镜（俯视辨认摩托的关键特征）。
    final barY = sporty ? h * 0.33 : h * 0.30;
    final barW = sporty ? w * 0.30 : w * 0.36;
    canvas.drawLine(
      Offset(cx - barW / 2, barY),
      Offset(cx + barW / 2, barY),
      Paint()
        ..color = const Color(0xFF20262C)
        ..strokeWidth = math.max(2.0, w * 0.028)
        ..strokeCap = StrokeCap.round,
    );
    for (final s in [-1.0, 1.0]) {
      canvas.drawLine(
        Offset(cx + s * barW * 0.46, barY),
        Offset(cx + s * barW * 0.60, barY - h * 0.045),
        fork..strokeWidth = hair,
      );
      canvas.drawCircle(
        Offset(cx + s * barW * 0.60, barY - h * 0.045),
        math.max(1.4, w * 0.03),
        body,
      );
    }

    // 大灯：车头一点暖白高光。
    canvas.drawCircle(
      Offset(cx, h * (sporty ? 0.22 : 0.29)),
      math.max(1.2, w * 0.026),
      Paint()..color = const Color(0xFFF2F6C8),
    );

    // 品牌色条：座垫前端一小块竖条（36px 下 y≈21–22 可辨），不画 Logo。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(cx - w * 0.045, h * 0.575, w * 0.09, h * 0.045),
        const Radius.circular(3),
      ),
      Paint()..color = style.accent,
    );
    // 尾灯：车尾一点红。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(cx - w * 0.025, h * 0.70, w * 0.05, h * 0.02),
        const Radius.circular(2),
      ),
      Paint()..color = const Color(0xFFE53935),
    );
  }

  void _paintBike(Canvas canvas, Size size, BikeMarkerStyle style) {
    final w = size.width, h = size.height;
    final cx = w * 0.5;
    final thick = style == BikeMarkerStyle.mountain;
    _shadow(canvas, size, 0.30, 0.92);
    final hair = math.max(1.0, w * 0.018);
    final tyre = Paint()
      ..color = const Color(0xFF111111)
      ..style = PaintingStyle.stroke
      ..strokeWidth = thick ? math.max(3, w * 0.07) : math.max(2, w * 0.04);
    // 俯视两轮：前后纵向轮圈（前轮在上），山地胎更粗；
    // 轮内加辐条（竖 / 横 / 双斜四线）+ 轴心点。
    for (final y in [0.16, 0.84]) {
      final rect = Rect.fromCenter(
        center: Offset(cx, h * y),
        width: w * 0.16,
        height: h * 0.22,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(6)),
        tyre,
      );
      final spoke = Paint()
        ..color = Colors.black.withValues(alpha: 0.55)
        ..strokeWidth = hair;
      final cc = rect.center;
      canvas.drawLine(
        Offset(cc.dx, rect.top + 2),
        Offset(cc.dx, rect.bottom - 2),
        spoke,
      );
      canvas.drawLine(
        Offset(rect.left + 2, cc.dy),
        Offset(rect.right - 2, cc.dy),
        spoke,
      );
      canvas.drawLine(
        Offset(cc.dx - w * 0.045, cc.dy - h * 0.07),
        Offset(cc.dx + w * 0.045, cc.dy + h * 0.07),
        spoke,
      );
      canvas.drawLine(
        Offset(cc.dx + w * 0.045, cc.dy - h * 0.07),
        Offset(cc.dx - w * 0.045, cc.dy + h * 0.07),
        spoke,
      );
      canvas.drawCircle(
        cc,
        math.max(1.5, w * 0.025),
        Paint()..color = Colors.black,
      );
    }
    // 俯视车架三角：管壁粗细区分——下管最粗、上管 / 立管居中、
    // 前叉次之、后叉最细；先画一遍下移暗色（厚度），再画本体。
    final frameColor = bodyColor ?? const Color(0xFF78909C);
    final head = Offset(cx, h * 0.28);
    final bb = Offset(cx, h * 0.52);
    final seatTop = Offset(cx, h * 0.64);
    final frontAxle = Offset(cx, h * 0.16);
    final rearAxle = Offset(cx, h * 0.84);
    final tubes = <(Offset, Offset, double)>[
      (head, bb, w * 0.06), // 下管
      (head, seatTop, w * 0.05), // 上管
      (bb, seatTop, w * 0.05), // 立管
      (head, frontAxle, w * 0.045), // 前叉
      (seatTop, rearAxle, w * 0.03), // 后上叉
      (bb, rearAxle, w * 0.03), // 后下叉
    ];
    Paint tubePaint(Color c, double sw) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(2, sw)
      ..strokeCap = StrokeCap.round;
    for (final (a, b, sw) in tubes) {
      canvas.drawLine(
        a + const Offset(1.5, 2),
        b + const Offset(1.5, 2),
        tubePaint(Colors.black.withValues(alpha: 0.35), sw),
      );
    }
    for (final (a, b, sw) in tubes) {
      canvas.drawLine(a, b, tubePaint(frameColor, sw));
    }
    // 牙盘：中轴处小圆盘 + 轴心点。
    canvas.drawCircle(
      bb,
      math.max(2.5, w * 0.05),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.20)
        ..style = PaintingStyle.stroke
        ..strokeWidth = hair,
    );
    canvas.drawCircle(
      bb,
      math.max(1.2, w * 0.015),
      Paint()..color = Colors.black,
    );
    // 车把在前轮后方横置：公路为弯把（两端小折线）、
    // 山地为宽平把、城市为上翘宽把（两端向后弯折）。
    final barY = h * 0.28;
    final halfBar =
        w *
        (style == BikeMarkerStyle.mountain
            ? 0.26
            : style == BikeMarkerStyle.city
            ? 0.22
            : 0.20);
    final barPaint = tubePaint(frameColor, w * 0.045);
    canvas.drawLine(
      Offset(cx - halfBar, barY),
      Offset(cx + halfBar, barY),
      barPaint,
    );
    if (style == BikeMarkerStyle.road) {
      canvas.drawLine(
        Offset(cx - halfBar, barY),
        Offset(cx - halfBar, barY + h * 0.05),
        barPaint,
      );
      canvas.drawLine(
        Offset(cx + halfBar, barY),
        Offset(cx + halfBar, barY + h * 0.05),
        barPaint,
      );
    } else if (style == BikeMarkerStyle.city) {
      canvas.drawLine(
        Offset(cx - halfBar, barY),
        Offset(cx - halfBar - w * 0.03, barY + h * 0.045),
        barPaint,
      );
      canvas.drawLine(
        Offset(cx + halfBar, barY),
        Offset(cx + halfBar + w * 0.03, barY + h * 0.045),
        barPaint,
      );
    }
    // 座垫：后宽前窄（圆角块）+ 鼻尖向前伸一小段。
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(cx, h * 0.655),
          width: w * 0.14,
          height: h * 0.045,
        ),
        const Radius.circular(2),
      ),
      Paint()..color = Colors.black,
    );
    canvas.drawLine(
      Offset(cx, h * 0.635),
      Offset(cx, h * 0.615),
      Paint()
        ..color = Colors.black
        ..strokeWidth = math.max(2, w * 0.03)
        ..strokeCap = StrokeCap.round,
    );
    // 高光：下管旁一条细亮带。
    canvas.drawLine(
      Offset(cx + w * 0.035, h * 0.32),
      Offset(cx + w * 0.035, h * 0.50),
      Paint()
        ..color = Colors.white.withValues(alpha: 0.25)
        ..strokeWidth = math.max(1, w * 0.02),
    );
  }

  @override
  bool shouldRepaint(covariant VehicleMarkerPainter old) =>
      old.mode != mode ||
      old.styleKey != styleKey ||
      old.bodyColor != bodyColor ||
      old.replayBodyColor != replayBodyColor ||
      old.headingDeg != headingDeg ||
      old.pitchDeg != pitchDeg ||
      old.zoom != zoom ||
      old.viewFromRear != viewFromRear ||
      old.viewYawDeg != viewYawDeg ||
      old.highContrast != highContrast;
}

/// 3D 回放当前位置用的「小红车」车色（F1 红，深色卫星底上也醒目）。
const Color kReplayVehicleRed = Color(0xFFE10600);

/// 3D 回放当前位置的统一小红车画笔。
///
/// 复用地图车标的三维模型与高对比光照，但强制把车漆覆盖成 [kReplayVehicleRed]
/// （[replayBodyColor]），避免默认 911 在回放里显示成小黑车。
/// [headingDeg] 语义与地图一致：0 = 车头朝上，屏幕坐标系下按 GPS 航向传入。
VehicleMarkerPainter replayVehicleMarkerPainter({
  required TripMode mode,
  required String styleKey,
  double headingDeg = 0,
  double pitchDeg = 0,
  double zoom = 1,
  bool viewFromRear = false,
  double viewYawDeg = 0,
}) =>
    VehicleMarkerPainter(
      mode: mode,
      styleKey: styleKey,
      bodyColor: kReplayVehicleRed,
      replayBodyColor: kReplayVehicleRed,
      headingDeg: headingDeg,
      pitchDeg: pitchDeg,
      zoom: zoom,
      viewFromRear: viewFromRear,
      viewYawDeg: viewYawDeg,
      highContrast: true,
    );

/// 按模式与选择返回车标 Widget（地图层直接用这个，不用自己拼画笔）。
///
/// [selection] 为当前三模式选择；[mode] 决定取哪一档；
/// [headingDeg] 为 GPS 航向（度），地图跟随朝向时传入；
/// [pitchDeg] 为俯仰角（度，0 = 俯视；街道 3D 视角传 35 / 50 / 65，
/// 车标按透视压扁 + 侧壁加厚；记录页场景级已压扁时传 0，勿叠加）；
/// [size] 默认 40，地图标注建议 36–48。
Widget markerFor(
  VehicleMarkerSelection selection,
  TripMode mode, {
  double headingDeg = 0,
  double pitchDeg = 0,
  double size = 40,
  Color? bodyColor,
}) {
  return SizedBox(
    width: size,
    height: size,
    child: CustomPaint(
      painter: VehicleMarkerPainter(
        mode: mode,
        styleKey: selection.keyFor(mode),
        headingDeg: headingDeg,
        pitchDeg: pitchDeg,
        bodyColor: bodyColor,
      ),
    ),
  );
}

/// 按模式与选择返回画笔（调用方已有 CustomPaint / 地图自定义层时用）。
CustomPainter markerPainterFor(
  VehicleMarkerSelection selection,
  TripMode mode, {
  double headingDeg = 0,
  double pitchDeg = 0,
  Color? bodyColor,
}) => VehicleMarkerPainter(
  mode: mode,
  styleKey: selection.keyFor(mode),
  headingDeg: headingDeg,
  pitchDeg: pitchDeg,
  bodyColor: bodyColor,
);

// ------------------------------------------------------------------
// 共用浅底预览格
// ------------------------------------------------------------------

/// 车标预览格：64×64 深色圆角格 + 居中 56px 车标。
///
/// 主题设置分区（VehicleMarkerSettingsSection）与选择子页
/// （VehicleMarkerPickerPage）共用此组件，两处预览尺寸、底色、
/// 选中描边完全一致。下一版·第 3 条：浅底改深色 HUD 底
/// （#14161C），与全局黑色科幻风格统一；深色车体靠玻璃反光、
/// 前后灯与轮毂高光辨认，选中时描边 + 强调色辉光。
class VehicleMarkerPreviewTile extends StatelessWidget {
  final VehicleMarkerSelection selection;
  final TripMode mode;
  final bool selected;
  final Color accentColor;

  const VehicleMarkerPreviewTile({
    super.key,
    required this.selection,
    required this.mode,
    this.selected = false,
    this.accentColor = const Color(0xFFE10600),
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 64,
      height: 64,
      decoration: BoxDecoration(
        color: const Color(0xFF14161C),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected ? accentColor : Colors.white12,
          width: selected ? 2 : 1,
        ),
        boxShadow: selected
            ? [
                BoxShadow(
                  color: accentColor.withValues(alpha: 0.35),
                  blurRadius: 10,
                  spreadRadius: 0,
                ),
              ]
            : null,
      ),
      alignment: Alignment.center,
      child: markerFor(selection, mode, size: 56),
    );
  }
}

// ------------------------------------------------------------------
// 车标选择子页
// ------------------------------------------------------------------

/// 车标选择子页 Widget（可直接推路由）。
///
/// [initial] 为已存选择；[onChanged] 在每次点选时回调，由总协调
/// 持久化（键见文件头）并重建地图层；本页内部也立即 setState，
/// 所以点选后预览马上变化，不依赖总协调先回写。
/// 摩托页顶部固定有“品牌名仅作风格区分，非官方授权模型”声明。
class VehicleMarkerPickerPage extends StatefulWidget {
  final VehicleMarkerSelection initial;
  final ValueChanged<VehicleMarkerSelection>? onChanged;
  final Color accentColor;

  const VehicleMarkerPickerPage({
    super.key,
    this.initial = const VehicleMarkerSelection(),
    this.onChanged,
    this.accentColor = const Color(0xFFE10600),
  });

  @override
  State<VehicleMarkerPickerPage> createState() =>
      _VehicleMarkerPickerPageState();
}

class _VehicleMarkerPickerPageState extends State<VehicleMarkerPickerPage> {
  late VehicleMarkerSelection _sel = widget.initial;
  TripMode _tab = TripMode.car;

  /// 该行自己的预览用选择（每行画自己风格，不是都画已选风格）。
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

  /// 当前选项卡下各行的副文案（只描述画出的轮廓）。
  String _blurbFor(String key) => switch (_tab) {
    TripMode.car => CarMarkerStyleLabel.fromKey(key).blurb,
    TripMode.moto => MotoMarkerStyleLabel.fromKey(key).blurb,
    TripMode.kart => CarMarkerStyleLabel.fromKey(key).blurb,
    TripMode.bike => BikeMarkerStyleLabel.fromKey(key).blurb,
  };

  @override
  Widget build(BuildContext context) {
    final options = switch (_tab) {
      TripMode.car =>
        streetCarMarkerStyles
            .map((e) => (key: e.key, label: e.label, sel: _sel.streetCar.key))
            .toList(),
      TripMode.moto =>
        MotoMarkerStyle.values
            .map((e) => (key: e.key, label: e.label, sel: _sel.moto.key))
            .toList(),
      TripMode.kart =>
        legacyCarMarkerStyles
            .map((e) => (key: e.key, label: e.label, sel: _sel.car.key))
            .toList(),
      TripMode.bike =>
        BikeMarkerStyle.values
            .map((e) => (key: e.key, label: e.label, sel: _sel.bike.key))
            .toList(),
    };
    final (currentLabel, currentKey) = switch (_tab) {
      TripMode.car => (_sel.streetCar.label, _sel.streetCar.key),
      TripMode.moto => (_sel.moto.label, _sel.moto.key),
      TripMode.kart => (_sel.car.label, _sel.car.key),
      TripMode.bike => (_sel.bike.label, _sel.bike.key),
    };
    return Scaffold(
      backgroundColor: const Color(0xFF000000),
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        title: Text(S.of(context).t('地图车标', 'Map markers')),
        foregroundColor: Colors.white,
      ),
      body: Column(
        children: [
          Padding(
            padding: withAppBarTopInset(
              context,
              const EdgeInsets.fromLTRB(16, 12, 16, 4),
            ),
            child: SegmentedButton<TripMode>(
              style: SegmentedButton.styleFrom(
                backgroundColor: const Color(0xFF121212),
                foregroundColor: Colors.white70,
                selectedBackgroundColor: widget.accentColor,
                selectedForegroundColor: Colors.white,
                side: const BorderSide(color: Colors.white12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              segments: [
                ButtonSegment(value: TripMode.car, label: Text(S.of(context).t('汽车', 'Car'))),
                ButtonSegment(value: TripMode.moto, label: Text(S.of(context).t('摩托', 'Moto'))),
                ButtonSegment(value: TripMode.kart, label: Text(S.of(context).t('卡丁车', 'Kart'))),
              ],
              selected: {_tab},
              onSelectionChanged: (v) => setState(() => _tab = v.first),
            ),
          ),
          // 当前选择大预览：96px 倾斜预览（pitchDeg 45°，即街道
          // 3D 视角的压扁 + 挤出效果），右侧为当前风格名与要点。
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF0D1017),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white12),
              ),
              child: Row(
                children: [
                  Container(
                    width: 104,
                    height: 104,
                    decoration: BoxDecoration(
                      color: const Color(0xFF14161C),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white12),
                    ),
                    alignment: Alignment.center,
                    child: markerFor(_sel, _tab, pitchDeg: 45, size: 96),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('当前选择',
                          style: TextStyle(color: Colors.white54, fontSize: 11),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          currentLabel,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _blurbFor(currentKey),
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text('倾斜预览 · 街道 3D 视角效果',
                          style: TextStyle(
                            color: widget.accentColor,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_tab == TripMode.moto)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white12),
                ),
                child: Text('品牌名仅作风格区分；车标为自绘轮廓，不使用官方 Logo。',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ),
            ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                for (final o in options)
                  Card(
                    color: o.sel == o.key
                        ? const Color(0xFF1B1E26)
                        : const Color(0xFF121212),
                    elevation: 0,
                    margin: const EdgeInsets.only(bottom: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: o.sel == o.key
                            ? widget.accentColor
                            : Colors.white12,
                        width: o.sel == o.key ? 1.5 : 1,
                      ),
                    ),
                    child: ListTile(
                      minLeadingWidth: 64,
                      horizontalTitleGap: 12,
                      leading: VehicleMarkerPreviewTile(
                        selection: _selectionForRow(o.key),
                        mode: _tab,
                        selected: o.sel == o.key,
                        accentColor: widget.accentColor,
                      ),
                      title: Text(
                        o.label,
                        style: const TextStyle(color: Colors.white),
                      ),
                      subtitle: Text(
                        _blurbFor(o.key),
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                      trailing: o.sel == o.key
                          ? Icon(Icons.check, color: widget.accentColor)
                          : null,
                      onTap: () => _pick(_tab, o.key),
                    ),
                  ),
                const SizedBox(height: 8),
                Text('选择只存本机，不上传。',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------- 总协调接线（不执行，仅供参考） ----------
// 1) AppPrefs.load/save 增加 vehicleMarkerCar / vehicleMarkerMoto /
//    vehicleMarkerBike 三个键（见 VehicleMarkerSelection.toJson/fromJson）。
// 2) 设置页“地图”或“外观”区加入口：推 VehicleMarkerPickerPage(
//      initial: 当前选择, onChanged: (s) { 存档; 地图层重建; })。
// 3) 地图层（refined_map.dart）绘制当前位置标时改用 markerFor(选择, 模式,
//    headingDeg: 航向)，不要再画固定圆点；静态预览 headingDeg 传 0。
