import 'dart:math' as math;
import 'dart:ui';

/// 自建的轻量三维车辆网格：x 为车宽、y 为离地高度、z 为车头方向。
/// 不包含品牌标识，也不声称是任何品牌授权或精确复刻模型。
enum Vehicle3DPart { body, cabin, wheel, detail }

enum Vehicle3DMaterial {
  body,
  glass,
  tyre,
  rim,
  headlight,
  tailLight,
  metal,
  dark,
  seat,
  stripe,
  plate,
  engineGlass,
}

class Vehicle3DPoint {
  final double x;
  final double y;
  final double z;

  const Vehicle3DPoint(this.x, this.y, this.z);

  Vehicle3DPoint operator -(Vehicle3DPoint other) =>
      Vehicle3DPoint(x - other.x, y - other.y, z - other.z);

  Vehicle3DPoint cross(Vehicle3DPoint other) => Vehicle3DPoint(
    y * other.z - z * other.y,
    z * other.x - x * other.z,
    x * other.y - y * other.x,
  );

  double dot(Vehicle3DPoint other) => x * other.x + y * other.y + z * other.z;

  Vehicle3DPoint normalized() {
    final length = math.sqrt(x * x + y * y + z * z);
    if (length < 0.000001) return const Vehicle3DPoint(0, 1, 0);
    return Vehicle3DPoint(x / length, y / length, z / length);
  }
}

class Vehicle3DFace {
  final List<int> indices;
  final Vehicle3DPart part;
  final Vehicle3DMaterial material;

  const Vehicle3DFace(
    this.indices, {
    required this.part,
    required this.material,
  });
}

class Vehicle3DMesh {
  final String styleKey;
  final bool isKart;
  final List<Vehicle3DPoint> vertices;
  final List<Vehicle3DFace> faces;
  final int wheelCount;

  const Vehicle3DMesh._({
    required this.styleKey,
    required this.isKart,
    required this.vertices,
    required this.faces,
    required this.wheelCount,
  });

  static final Map<String, Vehicle3DMesh> _cache = {};

  factory Vehicle3DMesh.car(String styleKey) =>
      _cache.putIfAbsent('car:$styleKey', () => _buildCar(styleKey));

  factory Vehicle3DMesh.kart(String styleKey) =>
      _cache.putIfAbsent('kart:$styleKey', () => _buildKart(styleKey));
}

class Vehicle3DProjectedFace {
  final List<Offset> points;
  final double depth;
  final double illumination;
  final Vehicle3DFace source;

  const Vehicle3DProjectedFace({
    required this.points,
    required this.depth,
    required this.illumination,
    required this.source,
  });
}

class _BodySection {
  final double z;
  final double halfWidth;
  final double bottom;
  final double top;

  const _BodySection(this.z, this.halfWidth, this.bottom, this.top);
}

class _MeshBuilder {
  final List<Vehicle3DPoint> vertices = [];
  final List<Vehicle3DFace> faces = [];
  int wheelCount = 0;

  int vertex(double x, double y, double z) {
    vertices.add(Vehicle3DPoint(x, y, z));
    return vertices.length - 1;
  }

  void face(List<int> indices, Vehicle3DPart part, Vehicle3DMaterial material) {
    faces.add(Vehicle3DFace(indices, part: part, material: material));
  }

  void box(
    double cx,
    double cy,
    double cz,
    double width,
    double height,
    double length,
    Vehicle3DMaterial material, {
    Vehicle3DPart part = Vehicle3DPart.detail,
  }) {
    final x0 = cx - width / 2, x1 = cx + width / 2;
    final y0 = cy - height / 2, y1 = cy + height / 2;
    final z0 = cz - length / 2, z1 = cz + length / 2;
    final v = [
      vertex(x0, y0, z0),
      vertex(x1, y0, z0),
      vertex(x1, y1, z0),
      vertex(x0, y1, z0),
      vertex(x0, y0, z1),
      vertex(x1, y0, z1),
      vertex(x1, y1, z1),
      vertex(x0, y1, z1),
    ];
    face([v[0], v[3], v[2], v[1]], part, material);
    face([v[4], v[5], v[6], v[7]], part, material);
    face([v[0], v[4], v[7], v[3]], part, material);
    face([v[1], v[2], v[6], v[5]], part, material);
    face([v[3], v[7], v[6], v[2]], part, material);
    face([v[0], v[1], v[5], v[4]], part, material);
  }

  void loft(List<_BodySection> sections) {
    final rings = <List<int>>[];
    for (final section in sections) {
      final w = section.halfWidth;
      final b = section.bottom;
      final t = section.top;
      final shoulder = b + (t - b) * 0.68;
      rings.add([
        vertex(-w * 0.82, b, section.z),
        vertex(w * 0.82, b, section.z),
        vertex(w, b + (t - b) * 0.20, section.z),
        vertex(w, shoulder, section.z),
        vertex(w * 0.84, t, section.z),
        vertex(-w * 0.84, t, section.z),
        vertex(-w, shoulder, section.z),
        vertex(-w, b + (t - b) * 0.20, section.z),
      ]);
    }
    face(
      rings.first.reversed.toList(),
      Vehicle3DPart.body,
      Vehicle3DMaterial.body,
    );
    face(rings.last, Vehicle3DPart.body, Vehicle3DMaterial.body);
    for (var r = 0; r < rings.length - 1; r++) {
      for (var i = 0; i < 8; i++) {
        final next = (i + 1) % 8;
        face(
          [rings[r][i], rings[r][next], rings[r + 1][next], rings[r + 1][i]],
          Vehicle3DPart.body,
          Vehicle3DMaterial.body,
        );
      }
    }
  }

  void cabin({
    required double halfWidth,
    required double baseY,
    required double topY,
    required double frontZ,
    required double rearZ,
    required double roofFrontZ,
    required double roofRearZ,
    double roofFrontWidthScale = 1.0,
    double roofRearWidthScale = 1.0,
  }) {
    final lowerWidth = halfWidth * 0.91;
    final upperFrontWidth = halfWidth * 0.75 * roofFrontWidthScale;
    final upperRearWidth = halfWidth * 0.75 * roofRearWidthScale;
    final v = [
      vertex(-lowerWidth, baseY, rearZ),
      vertex(lowerWidth, baseY, rearZ),
      vertex(lowerWidth, baseY, frontZ),
      vertex(-lowerWidth, baseY, frontZ),
      vertex(-upperRearWidth, topY, roofRearZ),
      vertex(upperRearWidth, topY, roofRearZ),
      vertex(upperFrontWidth, topY, roofFrontZ),
      vertex(-upperFrontWidth, topY, roofFrontZ),
    ];
    face([v[0], v[1], v[2], v[3]], Vehicle3DPart.cabin, Vehicle3DMaterial.body);
    face([v[4], v[7], v[6], v[5]], Vehicle3DPart.cabin, Vehicle3DMaterial.body);
    face(
      [v[3], v[2], v[6], v[7]],
      Vehicle3DPart.cabin,
      Vehicle3DMaterial.glass,
    );
    face(
      [v[0], v[4], v[5], v[1]],
      Vehicle3DPart.cabin,
      Vehicle3DMaterial.glass,
    );
    face(
      [v[0], v[3], v[7], v[4]],
      Vehicle3DPart.cabin,
      Vehicle3DMaterial.glass,
    );
    face(
      [v[1], v[5], v[6], v[2]],
      Vehicle3DPart.cabin,
      Vehicle3DMaterial.glass,
    );
  }

  void cylinderX({
    required double cx,
    required double cy,
    required double cz,
    required double radius,
    required double width,
    required Vehicle3DMaterial sideMaterial,
    required Vehicle3DMaterial capMaterial,
    required Vehicle3DPart part,
    int segments = 12,
  }) {
    final left = <int>[], right = <int>[];
    for (var i = 0; i < segments; i++) {
      final angle = i * math.pi * 2 / segments;
      final y = cy + radius * math.sin(angle);
      final z = cz + radius * math.cos(angle);
      left.add(vertex(cx - width / 2, y, z));
      right.add(vertex(cx + width / 2, y, z));
    }
    for (var i = 0; i < segments; i++) {
      final next = (i + 1) % segments;
      face([left[i], left[next], right[next], right[i]], part, sideMaterial);
    }
    face(left.reversed.toList(), part, capMaterial);
    face(right, part, capMaterial);
  }

  /// 垂直轴的圆柱（顶面是正圆）：俯视车标的圆形大灯、圆形细节用。
  void cylinderY({
    required double cx,
    required double cy,
    required double cz,
    required double radius,
    required double height,
    required Vehicle3DMaterial sideMaterial,
    required Vehicle3DMaterial capMaterial,
    required Vehicle3DPart part,
    int segments = 12,
  }) {
    final bottom = <int>[], top = <int>[];
    for (var i = 0; i < segments; i++) {
      final angle = i * math.pi * 2 / segments;
      final x = cx + radius * math.cos(angle);
      final z = cz + radius * math.sin(angle);
      bottom.add(vertex(x, cy - height / 2, z));
      top.add(vertex(x, cy + height / 2, z));
    }
    for (var i = 0; i < segments; i++) {
      final next = (i + 1) % segments;
      face([bottom[i], bottom[next], top[next], top[i]], part, sideMaterial);
    }
    face(bottom.reversed.toList(), part, capMaterial);
    face(top, part, capMaterial);
  }

  /// 车头/车尾方向的圆柱（端面朝前后）：尾灯、排气等用。
  /// [yScale] 可把正圆压成椭圆（911 的椭圆排气口）。
  void cylinderZ({
    required double cx,
    required double cy,
    required double cz,
    required double radius,
    required double length,
    required Vehicle3DMaterial sideMaterial,
    required Vehicle3DMaterial capMaterial,
    required Vehicle3DPart part,
    int segments = 14,
    double yScale = 1.0,
  }) {
    final rear = <int>[], front = <int>[];
    for (var i = 0; i < segments; i++) {
      final angle = i * math.pi * 2 / segments;
      final x = cx + radius * math.cos(angle);
      final y = cy + radius * yScale * math.sin(angle);
      rear.add(vertex(x, y, cz - length / 2));
      front.add(vertex(x, y, cz + length / 2));
    }
    for (var i = 0; i < segments; i++) {
      final next = (i + 1) % segments;
      face([rear[i], rear[next], front[next], front[i]], part, sideMaterial);
    }
    face(rear.reversed.toList(), part, capMaterial);
    face(front, part, capMaterial);
  }

  void wheel(
    double x,
    double z,
    double radius,
    double width, {
    double groundClearance = 0.08,
  }) {
    final y = radius + groundClearance;
    cylinderX(
      cx: x,
      cy: y,
      cz: z,
      radius: radius,
      width: width,
      sideMaterial: Vehicle3DMaterial.tyre,
      capMaterial: Vehicle3DMaterial.tyre,
      part: Vehicle3DPart.wheel,
    );
    cylinderX(
      cx: x + (x.isNegative ? -width * 0.46 : width * 0.46),
      cy: y,
      cz: z,
      radius: radius * 0.57,
      width: width * 0.16,
      sideMaterial: Vehicle3DMaterial.metal,
      capMaterial: Vehicle3DMaterial.rim,
      part: Vehicle3DPart.wheel,
      segments: 10,
    );
    wheelCount++;
  }

  Vehicle3DMesh build(String styleKey, bool isKart) => Vehicle3DMesh._(
    styleKey: styleKey,
    isKart: isKart,
    vertices: List.unmodifiable(vertices),
    faces: List.unmodifiable(faces),
    wheelCount: wheelCount,
  );
}

/// 街道记录页专用 911 风格车体（styleKey = '911'）。
///
/// 只做可辨识的 911 比例，不复制品牌 Logo，也不声称官方授权：
/// - 宽后轮拱：后段车身比前翼子板更宽，后轮胎更宽、更靠外；
/// - 后置引擎比例：座舱前移，后风挡从车顶一路溜到发动机盖；
/// - 圆形大灯：顶面两个正圆灯盘（俯视可见）；
/// - 贯穿式尾灯：横贯车尾的红色灯带 + 两端灯块；
/// - 发动机盖散热百叶、侧进气口、后扰流唇。
Vehicle3DMesh _buildCar911(_MeshBuilder b) {
  const length = 4.50;
  const width = 1.92;
  const bodyTop = 0.62;
  const horizon = length / 2;

  // 多截面车身：后轮拱最宽（1.02），腰部收窄（0.90），
  // 前翼子板再外扩（0.94），车头/车尾收口。
  b.loft([
    _BodySection(-horizon, 0.80, 0.28, 0.50),
    _BodySection(-1.95, 0.94, 0.24, 0.58),
    _BodySection(-1.55, 1.02, 0.22, bodyTop),
    _BodySection(-1.05, 0.96, 0.22, bodyTop),
    _BodySection(-0.30, 0.90, 0.22, bodyTop - 0.01),
    _BodySection(0.55, 0.91, 0.22, bodyTop - 0.01),
    _BodySection(1.35, 0.94, 0.22, bodyTop - 0.01),
    _BodySection(1.95, 0.88, 0.25, 0.54),
    _BodySection(horizon, 0.72, 0.28, 0.47),
  ]);

  // 座舱前移 + 长溜背：车顶后沿只轻微收窄，后风挡保持宽大。
  b.cabin(
    halfWidth: 0.88,
    baseY: bodyTop - 0.03,
    topY: 1.02,
    frontZ: 0.90,
    rearZ: -1.10,
    roofFrontZ: 0.38,
    roofRearZ: -0.50,
    roofFrontWidthScale: 0.96,
    roofRearWidthScale: 0.90,
  );
  // 车顶玻璃：做成前宽后窄的梯形，避免整块矩形盖住车顶。
  b.face(
    [
      b.vertex(-0.24, 1.028, -0.46),
      b.vertex(0.24, 1.028, -0.46),
      b.vertex(0.30, 1.028, 0.34),
      b.vertex(-0.30, 1.028, 0.34),
    ],
    Vehicle3DPart.cabin,
    Vehicle3DMaterial.glass,
  );

  // 后轮更宽、更靠外；前轮窄一些。轮胎外沿不超过翼子板。
  for (final side in [-1.0, 1.0]) {
    b.wheel(
      side * width * 0.44,
      1.42,
      0.30,
      0.24,
      groundClearance: 0.02,
    );
    b.wheel(
      side * width * 0.46,
      -1.42,
      0.31,
      0.30,
      groundClearance: 0.02,
    );
  }

  // 前大灯改到车头立面：车尾视角被车身挡住，不会像车顶灯一样冒出来。
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * 0.45,
      0.40,
      horizon + 0.02,
      0.30,
      0.09,
      0.035,
      Vehicle3DMaterial.headlight,
      part: Vehicle3DPart.body,
    );
  }

  // 贯穿式尾灯：后立面深色灯腔 + 细长红色灯带 + 两端竖条收口。
  b.box(
    0,
    0.45,
    -horizon - 0.015,
    width * 0.88,
    0.12,
    0.05,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  b.box(
    0,
    0.45,
    -horizon - 0.045,
    width * 0.84,
    0.052,
    0.02,
    Vehicle3DMaterial.tailLight,
    part: Vehicle3DPart.body,
  );
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * width * 0.42,
      0.45,
      -horizon - 0.052,
      width * 0.045,
      0.085,
      0.025,
      Vehicle3DMaterial.tailLight,
      part: Vehicle3DPart.body,
    );
  }

  // 后置引擎盖：黑色盖板 + 横向散热格栅（参考实拍图的深色百叶）。
  b.box(
    0,
    bodyTop + 0.002,
    -1.56,
    width * 0.56,
    0.012,
    0.80,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  for (var i = 0; i < 7; i++) {
    final z = -1.24 - i * 0.105;
    b.box(
      0,
      bodyTop + 0.012,
      z,
      width * 0.46,
      0.016,
      0.035,
      Vehicle3DMaterial.metal,
      part: Vehicle3DPart.body,
    );
  }

  // 中间竖条第三刹车灯：立在发动机盖靠近尾灯一侧，避免被盖板遮挡。
  b.box(
    0,
    bodyTop + 0.12,
    -1.78,
    0.05,
    0.24,
    0.04,
    Vehicle3DMaterial.tailLight,
    part: Vehicle3DPart.body,
  );

  // 后轮拱侧进气口（俯视落在后翼子板外沿）。
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * width * 0.48,
      0.60,
      -0.60,
      0.16,
      0.06,
      0.34,
      Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
    );
  }

  // 后视镜 + 短支杆。
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * width * 0.52,
      0.72,
      0.82,
      0.20,
      0.09,
      0.20,
      Vehicle3DMaterial.body,
      part: Vehicle3DPart.body,
    );
    b.box(
      side * width * 0.49,
      0.66,
      0.82,
      0.10,
      0.04,
      0.08,
      Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
    );
  }

  // 前唇 / 后扩散器 / 双边椭圆排气 + 白色牌照。
  b.box(
    0,
    0.30,
    horizon + 0.04,
    width * 0.76,
    0.10,
    0.08,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  b.box(
    0,
    0.26,
    -horizon - 0.04,
    width * 0.80,
    0.16,
    0.08,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  b.box(
    0,
    0.345,
    -horizon - 0.085,
    0.46,
    0.105,
    0.02,
    Vehicle3DMaterial.plate,
    part: Vehicle3DPart.body,
  );
  for (final side in [-1.0, 1.0]) {
    b.cylinderZ(
      cx: side * 0.52,
      cy: 0.27,
      cz: -horizon - 0.10,
      radius: 0.095,
      yScale: 0.66,
      length: 0.07,
      sideMaterial: Vehicle3DMaterial.metal,
      capMaterial: Vehicle3DMaterial.metal,
      part: Vehicle3DPart.body,
      segments: 14,
    );
  }

  // 机盖两道折线 + 前盖横缝（贴合前盖顶面）。
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * 0.35,
      0.606,
      1.45,
      0.025,
      0.012,
      0.90,
      Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
    );
  }
  b.box(
    0,
    0.608,
    1.08,
    width * 0.62,
    0.012,
    0.025,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );

  // 后扰流唇（贴合发动机盖尾部，不画 GT 大尾翼）。
  b.box(
    0,
    0.57,
    -2.02,
    width * 0.78,
    0.03,
    0.14,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  return b.build('911', false);
}

/// 法拉利 488 Pista 风格车体（styleKey = 'pista'，仅用比例与结构，
/// 不使用品牌 Logo）。中置引擎比例：低鼻、座舱前移、长后甲板、
/// 宽后轮拱、侧进气口、四点式圆尾灯、扩散器与中置双排气。
Vehicle3DMesh _buildCarPista(_MeshBuilder b) {
  const length = 4.60;
  const width = 1.98;
  const bodyTop = 0.55;
  const cabinTop = 0.96;
  const horizon = length / 2;

  // 低鼻 + 宽后轮拱 + 收腰。
  b.loft([
    _BodySection(-horizon, 0.86, 0.26, 0.48),
    _BodySection(-2.05, 0.98, 0.22, 0.54),
    _BodySection(-1.65, 1.04, 0.20, bodyTop),
    _BodySection(-1.15, 0.98, 0.20, bodyTop),
    _BodySection(-0.35, 0.90, 0.20, bodyTop - 0.01),
    _BodySection(0.55, 0.91, 0.20, 0.51),
    _BodySection(1.35, 0.95, 0.21, 0.47),
    _BodySection(1.95, 0.86, 0.24, 0.41),
    _BodySection(horizon, 0.66, 0.28, 0.33),
  ]);

  // 座舱前移，后甲板留长；车顶后沿收窄，侧窗/后窗更立体。
  b.cabin(
    halfWidth: 0.84,
    baseY: 0.52,
    topY: cabinTop,
    frontZ: 1.00,
    rearZ: -0.95,
    roofFrontZ: 0.34,
    roofRearZ: -0.62,
    roofFrontWidthScale: 0.90,
    roofRearWidthScale: 0.76,
  );
  // 488 的车顶是车身色（实拍图里白条纹直接压在红色车顶上），
  // 不额外加玻璃车顶。

  // 后轮更宽、更靠外；轮胎外沿控制在翼子板内。
  for (final side in [-1.0, 1.0]) {
    b.wheel(
      side * width * 0.42,
      1.45,
      0.32,
      0.26,
      groundClearance: 0.02,
    );
    b.wheel(
      side * width * 0.46,
      -1.50,
      0.34,
      0.32,
      groundClearance: 0.02,
    );
  }

  // 前大灯放在低鼻立面，车尾视角不会冒出车顶。
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * 0.42,
      0.30,
      horizon + 0.02,
      0.30,
      0.08,
      0.04,
      Vehicle3DMaterial.headlight,
      part: Vehicle3DPart.body,
    );
  }
  b.box(
    0,
    0.455,
    1.55,
    0.70,
    0.014,
    0.26,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * 0.43,
      0.455,
      1.55,
      0.18,
      0.014,
      0.30,
      Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
    );
  }
  b.box(
    0,
    0.455,
    1.55,
    0.025,
    0.012,
    0.90,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );

  // 前唇 / 前进气口。
  b.box(
    0,
    0.20,
    horizon + 0.03,
    width * 0.78,
    0.08,
    0.10,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  b.box(
    0,
    0.30,
    horizon - 0.08,
    width * 0.34,
    0.10,
    0.10,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );

  // 后视镜 + 支杆。
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * width * 0.53,
      0.66,
      0.82,
      0.20,
      0.08,
      0.20,
      Vehicle3DMaterial.body,
      part: Vehicle3DPart.body,
    );
    b.box(
      side * width * 0.50,
      0.57,
      0.82,
      0.08,
      0.14,
      0.06,
      Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
    );
  }

  // 侧面大进气口 / 侧裙 / 门缝。
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * width * 0.49,
      0.40,
      -0.55,
      0.16,
      0.14,
      0.60,
      Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
    );
    b.box(
      side * width * 0.47,
      0.22,
      0.10,
      0.06,
      0.08,
      2.30,
      Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
    );
    b.box(
      side * 0.905,
      0.41,
      0.10,
      0.02,
      0.18,
      1.00,
      Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
    );
  }

  // 中央白色双条纹：车顶一段 + 后风挡斜面一段 + 发动机盖一段。
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * 0.085,
      cabinTop + 0.012,
      -0.14,
      0.07,
      0.012,
      0.90,
      Vehicle3DMaterial.stripe,
      part: Vehicle3DPart.cabin,
    );
    // 后风挡斜面：贴着玻璃平面再向车尾偏一点，避免与玻璃重合闪烁。
    final x0 = side * 0.085 - 0.035;
    final x1 = side * 0.085 + 0.035;
    b.face(
      [
        b.vertex(x0, 0.56, -0.965),
        b.vertex(x1, 0.56, -0.965),
        b.vertex(x1, 0.93, -0.635),
        b.vertex(x0, 0.93, -0.635),
      ],
      Vehicle3DPart.cabin,
      Vehicle3DMaterial.stripe,
    );
    b.box(
      side * 0.085,
      bodyTop + 0.02,
      -1.40,
      0.07,
      0.012,
      0.86,
      Vehicle3DMaterial.stripe,
      part: Vehicle3DPart.body,
    );
  }

  // 后甲板：深色框架 + 大面积玻璃引擎盖 + 机舱内格栅 + 两侧红色隆起。
  b.box(
    0,
    bodyTop + 0.002,
    -1.45,
    width * 0.62,
    0.012,
    0.95,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  b.box(
    0,
    bodyTop + 0.010,
    -1.45,
    width * 0.50,
    0.010,
    0.76,
    Vehicle3DMaterial.engineGlass,
    part: Vehicle3DPart.body,
  );
  for (var i = 0; i < 4; i++) {
    final z = -1.64 - i * 0.065;
    b.box(
      0,
      bodyTop + 0.020,
      z,
      width * 0.38,
      0.012,
      0.028,
      Vehicle3DMaterial.metal,
      part: Vehicle3DPart.body,
    );
  }
  for (final side in [-1.0, 1.0]) {
    b.box(
      side * width * 0.30,
      bodyTop + 0.03,
      -1.15,
      0.18,
      0.04,
      0.90,
      Vehicle3DMaterial.body,
      part: Vehicle3DPart.body,
    );
  }

  // 尾部：鸭尾扰流板、深色灯腔、每边两个圆尾灯。
  b.box(
    0,
    0.55,
    -2.05,
    width * 0.86,
    0.04,
    0.26,
    Vehicle3DMaterial.body,
    part: Vehicle3DPart.body,
  );
  b.box(
    0,
    0.40,
    -horizon - 0.02,
    width * 0.94,
    0.18,
    0.05,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  for (final x in [-0.88, -0.66, 0.66, 0.88]) {
    b.cylinderZ(
      cx: x,
      cy: 0.40,
      cz: -horizon - 0.05,
      radius: 0.10,
      length: 0.04,
      sideMaterial: Vehicle3DMaterial.dark,
      capMaterial: Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
      segments: 14,
    );
    b.cylinderZ(
      cx: x,
      cy: 0.40,
      cz: -horizon - 0.078,
      radius: 0.075,
      length: 0.03,
      sideMaterial: Vehicle3DMaterial.dark,
      capMaterial: Vehicle3DMaterial.tailLight,
      part: Vehicle3DPart.body,
      segments: 14,
    );
  }
  // 灯组之间的黑色格栅 + 白色牌照。
  b.box(
    0,
    0.265,
    -horizon - 0.07,
    width * 0.56,
    0.09,
    0.03,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  b.box(
    0,
    0.345,
    -horizon - 0.085,
    0.42,
    0.10,
    0.02,
    Vehicle3DMaterial.plate,
    part: Vehicle3DPart.body,
  );

  // 扩散器 + 垂直鳍片 + 中置双排气。
  b.box(
    0,
    0.18,
    -horizon - 0.04,
    width * 0.82,
    0.24,
    0.10,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  for (final x in [-0.54, -0.36, -0.18, 0.0, 0.18, 0.36, 0.54]) {
    b.box(
      x,
      0.20,
      -horizon - 0.10,
      0.025,
      0.18,
      0.14,
      Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
    );
  }
  for (final side in [-1.0, 1.0]) {
    b.cylinderZ(
      cx: side * 0.14,
      cy: 0.27,
      cz: -horizon - 0.12,
      radius: 0.062,
      length: 0.05,
      sideMaterial: Vehicle3DMaterial.dark,
      capMaterial: Vehicle3DMaterial.metal,
      part: Vehicle3DPart.body,
      segments: 12,
    );
  }
  return b.build('pista', false);
}

Vehicle3DMesh _buildCar(String styleKey) {
  final b = _MeshBuilder();
  if (styleKey == '911' || styleKey == 'porsche911') {
    return _buildCar911(b);
  }
  if (styleKey == 'pista' || styleKey == 'ferrari488Pista') {
    return _buildCarPista(b);
  }
  final sport = styleKey == 'sport';
  final suv = styleKey == 'suv';
  final pickup = styleKey == 'pickup';
  final offroad = styleKey == 'offroad';
  final length = pickup
      ? 4.9
      : suv
      ? 4.55
      : offroad
      ? 4.35
      : sport
      ? 4.25
      : 4.4;
  final width = offroad
      ? 1.98
      : suv || pickup
      ? 1.92
      : sport
      ? 1.90
      : 1.82;
  final bodyTop = suv || pickup
      ? 0.84
      : offroad
      ? 0.90
      : sport
      ? 0.56
      : 0.68;
  final wheelRadius = offroad
      ? 0.40
      : suv || pickup
      ? 0.36
      : sport
      ? 0.30
      : 0.32;
  final cabinTop = suv || offroad
      ? 1.62
      : pickup
      ? 1.50
      : sport
      ? 1.00
      : 1.24;
  final cabinFront = pickup
      ? 1.15
      : suv
      ? 1.10
      : offroad
      ? 0.95
      : sport
      ? 0.40
      : 0.68;
  final cabinRear = pickup
      ? -0.10
      : suv
      ? -1.62
      : offroad
      ? -1.40
      : sport
      ? -0.98
      : -1.15;
  final roofFront = pickup
      ? 0.72
      : suv
      ? 0.68
      : offroad
      ? 0.55
      : sport
      ? -0.05
      : 0.20;
  final roofRear = pickup
      ? -0.42
      : suv
      ? -1.28
      : offroad
      ? -1.08
      : sport
      ? -0.70
      : -0.78;

  // 多截面收腰车身：前后保险杠收窄、轮拱处外扩，避免一块长方体
  // 贯穿全车；各车型仍由车长、车宽、座舱和附加结构区分。
  b.loft([
    _BodySection(-length / 2, width * 0.36, 0.30, bodyTop * 0.72),
    _BodySection(-length * 0.43, width * 0.44, 0.26, bodyTop * 0.88),
    _BodySection(-length * 0.31, width * 0.50, 0.23, bodyTop),
    _BodySection(0, width * 0.47, 0.23, bodyTop * 0.98),
    _BodySection(length * 0.30, width * 0.50, 0.23, bodyTop),
    _BodySection(length * 0.43, width * 0.43, 0.26, bodyTop * 0.88),
    _BodySection(
      length / 2,
      width * (sport ? 0.32 : 0.37),
      0.30,
      bodyTop * (sport ? 0.68 : 0.82),
    ),
  ]);
  b.cabin(
    halfWidth: width * 0.48,
    baseY: bodyTop - 0.03,
    topY: cabinTop,
    frontZ: cabinFront,
    rearZ: cabinRear,
    roofFrontZ: roofFront,
    roofRearZ: roofRear,
  );
  if (!pickup) {
    // 车顶玻璃与细面板分割线让俯视车标也能读出座舱，而非一块平顶。
    b.box(
      0,
      cabinTop + 0.012,
      (roofFront + roofRear) / 2,
      width * (sport ? 0.42 : 0.48),
      0.024,
      (roofFront - roofRear) * (suv || offroad ? 0.46 : 0.58),
      Vehicle3DMaterial.glass,
      part: Vehicle3DPart.cabin,
    );
  }
  for (final z in [-length * 0.39, length * 0.39]) {
    b.box(
      0,
      bodyTop + 0.012,
      z,
      width * 0.62,
      0.022,
      0.025,
      Vehicle3DMaterial.dark,
      part: Vehicle3DPart.body,
    );
  }

  final tyreWidth = offroad
      ? 0.30
      : sport
      ? 0.25
      : 0.22;
  for (final z in [-length * 0.31, length * 0.31]) {
    b.wheel(-width * 0.51, z, wheelRadius, tyreWidth);
    b.wheel(width * 0.51, z, wheelRadius, tyreWidth);
  }

  for (final side in [-1.0, 1.0]) {
    b.box(
      side * width * 0.29,
      bodyTop + 0.015,
      length / 2 - 0.10,
      width * 0.22,
      0.055,
      0.22,
      Vehicle3DMaterial.headlight,
      part: Vehicle3DPart.body,
    );
    b.box(
      side * width * 0.31,
      bodyTop + 0.015,
      -length / 2 + 0.10,
      width * 0.20,
      0.055,
      0.22,
      Vehicle3DMaterial.tailLight,
      part: Vehicle3DPart.body,
    );
    b.box(
      side * width * 0.53,
      bodyTop + 0.17,
      cabinFront - 0.18,
      0.18,
      0.10,
      0.22,
      Vehicle3DMaterial.body,
    );
  }
  b.box(
    0,
    bodyTop * 0.54,
    length / 2 + 0.045,
    width * 0.36,
    0.18,
    0.05,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.body,
  );
  b.box(
    0,
    0.27,
    length / 2 + 0.07,
    width * 0.88,
    0.10,
    0.10,
    Vehicle3DMaterial.metal,
  );
  b.box(
    0,
    0.29,
    -length / 2 - 0.06,
    width * 0.88,
    0.10,
    0.10,
    Vehicle3DMaterial.dark,
  );

  if (sport) {
    b.box(
      0,
      bodyTop + 0.28,
      -length * 0.41,
      width * 0.82,
      0.08,
      0.25,
      Vehicle3DMaterial.dark,
    );
    for (final x in [-0.48, 0.48]) {
      b.box(
        x,
        bodyTop + 0.13,
        -length * 0.41,
        0.07,
        0.28,
        0.08,
        Vehicle3DMaterial.metal,
      );
    }
  }
  if (suv || offroad) {
    for (final x in [-width * 0.29, width * 0.29]) {
      b.box(
        x,
        cabinTop + 0.06,
        (roofFront + roofRear) / 2,
        0.06,
        0.08,
        roofFront - roofRear + 0.18,
        Vehicle3DMaterial.metal,
      );
    }
  }
  if (offroad) {
    for (final z in [
      roofRear + 0.18,
      (roofFront + roofRear) / 2,
      roofFront - 0.18,
    ]) {
      b.box(
        0,
        cabinTop + 0.10,
        z,
        width * 0.66,
        0.055,
        0.07,
        Vehicle3DMaterial.metal,
      );
    }
    b.box(
      0,
      0.38,
      length / 2 + 0.14,
      width * 0.94,
      0.20,
      0.14,
      Vehicle3DMaterial.dark,
    );
  }
  if (pickup) {
    final bedRear = -length / 2 + 0.28;
    final bedFront = cabinRear - 0.16;
    final y = bodyTop + 0.015;
    final v = [
      b.vertex(-width * 0.35, y, bedRear),
      b.vertex(width * 0.35, y, bedRear),
      b.vertex(width * 0.35, y, bedFront),
      b.vertex(-width * 0.35, y, bedFront),
    ];
    b.face(v, Vehicle3DPart.body, Vehicle3DMaterial.dark);
    for (final x in [-width * 0.41, width * 0.41]) {
      b.box(
        x,
        bodyTop + 0.12,
        (bedRear + bedFront) / 2,
        0.10,
        0.26,
        bedFront - bedRear,
        Vehicle3DMaterial.body,
        part: Vehicle3DPart.body,
      );
    }
  }
  return b.build(styleKey, false);
}

Vehicle3DMesh _buildKart(String styleKey) {
  final b = _MeshBuilder();
  final sport = styleKey == 'sport';
  final offroad = styleKey == 'offroad';
  final noseWidth = sport ? 0.28 : 0.36;
  b.loft([
    _BodySection(-1.02, 0.28, 0.18, 0.34),
    _BodySection(-0.72, 0.36, 0.16, 0.40),
    _BodySection(0.28, 0.31, 0.16, 0.40),
    _BodySection(0.92, 0.27, 0.17, sport ? 0.29 : 0.34),
    _BodySection(1.32, noseWidth, 0.18, sport ? 0.25 : 0.30),
  ]);
  for (final x in [-0.48, 0.48]) {
    b.box(
      x,
      0.31,
      -0.10,
      0.34,
      0.28,
      0.95,
      Vehicle3DMaterial.body,
      part: Vehicle3DPart.body,
    );
  }
  b.box(
    0,
    0.39,
    -0.22,
    0.52,
    0.12,
    0.60,
    Vehicle3DMaterial.seat,
    part: Vehicle3DPart.cabin,
  );
  b.box(
    0,
    0.75,
    -0.52,
    0.58,
    0.72,
    0.16,
    Vehicle3DMaterial.seat,
    part: Vehicle3DPart.cabin,
  );
  b.box(
    0,
    0.52,
    0.28,
    0.07,
    0.55,
    0.07,
    Vehicle3DMaterial.metal,
    part: Vehicle3DPart.cabin,
  );
  b.box(
    0,
    0.78,
    0.28,
    0.40,
    0.07,
    0.10,
    Vehicle3DMaterial.dark,
    part: Vehicle3DPart.cabin,
  );
  b.box(
    0,
    0.45,
    -0.91,
    0.58,
    0.45,
    0.48,
    Vehicle3DMaterial.metal,
    part: Vehicle3DPart.body,
  );
  final frontRadius = offroad ? 0.31 : 0.27;
  final rearRadius = offroad ? 0.36 : 0.32;
  for (final z in [0.82, -0.79]) {
    b.box(0, 0.27, z, 1.52, 0.08, 0.09, Vehicle3DMaterial.metal);
  }
  for (final z in [-1.02, -0.91, -0.80]) {
    b.box(0, 0.69, z, 0.46, 0.035, 0.035, Vehicle3DMaterial.dark);
  }
  for (final x in [-0.83, 0.83]) {
    b.wheel(x, 0.82, frontRadius, 0.27);
    b.wheel(x, -0.79, rearRadius, 0.31);
  }
  b.box(
    0,
    0.20,
    1.25,
    sport ? 1.55 : 1.42,
    0.08,
    0.26,
    Vehicle3DMaterial.body,
    part: Vehicle3DPart.body,
  );
  b.box(
    0,
    0.85,
    -1.14,
    styleKey == 'suv' ? 1.25 : 1.08,
    0.09,
    0.24,
    Vehicle3DMaterial.body,
    part: Vehicle3DPart.body,
  );
  for (final x in [-0.32, 0.32]) {
    b.box(x, 0.62, -1.12, 0.06, 0.44, 0.08, Vehicle3DMaterial.metal);
  }
  b.box(
    0,
    0.32,
    1.43,
    0.34,
    0.09,
    0.05,
    Vehicle3DMaterial.headlight,
    part: Vehicle3DPart.body,
  );
  b.box(
    0,
    0.45,
    -1.20,
    0.28,
    0.09,
    0.05,
    Vehicle3DMaterial.tailLight,
    part: Vehicle3DPart.body,
  );
  return b.build(styleKey, true);
}

class _ProjectedVertex {
  final Offset point;
  final double depth;

  const _ProjectedVertex(this.point, this.depth);
}

/// 透视投影、逐面深度排序和方向光计算。返回的面可直接按列表顺序绘制。
List<Vehicle3DProjectedFace> projectVehicle3DMesh(
  Vehicle3DMesh mesh,
  Size size, {
  double yawDeg = 0,
  double pitchDeg = 0,
  double zoom = 1,
  bool viewFromRear = false,
}) {
  if (mesh.vertices.isEmpty ||
      mesh.faces.isEmpty ||
      !size.width.isFinite ||
      !size.height.isFinite ||
      size.width <= 0 ||
      size.height <= 0) {
    return const [];
  }
  final safeYaw = yawDeg.isFinite ? yawDeg : 0.0;
  final safePitch = pitchDeg.isFinite ? pitchDeg.clamp(0.0, 80.0) : 0.0;
  final safeZoom = zoom.isFinite && zoom > 0 ? zoom : 1.0;
  final yaw = safeYaw * math.pi / 180;
  final pitch = safePitch * math.pi / 180;
  final cy = math.cos(yaw), sy = math.sin(yaw);
  final cp = math.cos(pitch), sp = math.sin(pitch);
  const cameraDistance = 10.0;
  final projected = <_ProjectedVertex>[];
  for (final vertex in mesh.vertices) {
    final x = cy * vertex.x + sy * vertex.z;
    final z = -sy * vertex.x + cy * vertex.z;
    final vertical = vertex.y * sp + z * cp;
    // 默认相机在车头前上方（看到车头）；viewFromRear 时把相机放到
    // 车尾后上方——仍保持车头朝上的屏幕方向，但车尾面朝向相机。
    final closeness = vertex.y * cp + (viewFromRear ? -z : z) * sp;
    final depth = math.max(0.35, cameraDistance - closeness);
    projected.add(
      _ProjectedVertex(Offset(x / depth, -vertical / depth), depth),
    );
  }

  var minX = projected.first.point.dx, maxX = minX;
  var minY = projected.first.point.dy, maxY = minY;
  for (final vertex in projected.skip(1)) {
    minX = math.min(minX, vertex.point.dx);
    maxX = math.max(maxX, vertex.point.dx);
    minY = math.min(minY, vertex.point.dy);
    maxY = math.max(maxY, vertex.point.dy);
  }
  final rawWidth = math.max(0.0001, maxX - minX);
  final rawHeight = math.max(0.0001, maxY - minY);
  final fit =
      math.min(size.width * 0.80 / rawWidth, size.height * 0.80 / rawHeight) *
      safeZoom;
  final centerX = (minX + maxX) / 2;
  final centerY = (minY + maxY) / 2;
  Offset screenPoint(_ProjectedVertex vertex) => Offset(
    size.width / 2 + (vertex.point.dx - centerX) * fit,
    size.height / 2 + (vertex.point.dy - centerY) * fit,
  );

  const light = Vehicle3DPoint(-0.42, 0.82, 0.38);
  final normalizedLight = light.normalized();
  final result = <Vehicle3DProjectedFace>[];
  for (final face in mesh.faces) {
    if (face.indices.length < 3) continue;
    final a = mesh.vertices[face.indices[0]];
    final b = mesh.vertices[face.indices[1]];
    final c = mesh.vertices[face.indices[2]];
    final normal = (b - a).cross(c - a).normalized();
    final diffuse = normal.dot(normalizedLight).abs();
    final illumination = (0.36 + diffuse * 0.64).clamp(0.0, 1.0).toDouble();
    final depth =
        face.indices
            .map((index) => projected[index].depth)
            .reduce((sum, value) => sum + value) /
        face.indices.length;
    result.add(
      Vehicle3DProjectedFace(
        points: face.indices
            .map((index) => screenPoint(projected[index]))
            .toList(growable: false),
        depth: depth,
        illumination: illumination,
        source: face,
      ),
    );
  }
  result.sort((a, b) => b.depth.compareTo(a.depth));
  return result;
}
