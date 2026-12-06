/// 附近的赛道：深色交互底图（高德 JS API）。
///
/// 为什么不沿用高德静态图：`v3/staticmap` 没有任何深色样式参数（只有
/// key/location/zoom/size/scale/markers/labels/paths/traffic），做不出
/// 参考图那种「近黑背景 + 细路网 + 纯黑水面 + 无 POI」的观感。
/// 高德官方的暗色样式 `amap://styles/dark` 只在 JS API / 原生 SDK 里
/// 开放，这里用 WebView 承载 JS API，换取 1:1 的深色矢量底图。
///
/// 配置（构建时 --dart-define 注入，缺省即不可用 → 页面回落旧版静态图）：
/// - AMAP_JS_KEY：高德控制台「Web端(JS API)」类型的 Key，与现有
///   AMAP_KEY（Web 服务）不是同一种，不能混用；
/// - AMAP_JS_SECURITY_CODE：与该 Key 成对的安全密钥（2021-12 之后
///   新建的 JS Key 必须带，否则接口返回 INVALID_USER_SCODE）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'amap_service.dart';
import 'models.dart';

/// 高德「Web端(JS API)」Key。
const String amapJsKey = String.fromEnvironment(
  'AMAP_JS_KEY',
  defaultValue: '',
);

/// 高德 JS API 2.0 安全密钥（与 [amapJsKey] 成对）。
const String amapJsSecurityCode = String.fromEnvironment(
  'AMAP_JS_SECURITY_CODE',
  defaultValue: '',
);

/// 底图是否可用（Key 未注入时整页回落旧版静态图，不展示空 WebView）。
bool get nearbyMapAvailable => amapJsKey.isNotEmpty;

/// 暗色样式名；`amap://styles/dark` 最接近参考图，改这里可换
/// darkblue / grey 等官方样式。
const String kNearbyMapStyle = String.fromEnvironment(
  'AMAP_MAP_STYLE',
  defaultValue: 'amap://styles/dark',
);

/// 3D 俯仰视角下的天空色。高德 2.0 在 `viewMode:'3D'` + `pitch>0` 时
/// 若不设 skyColor，会用默认蓝色渐变填充地平线以上区域，和深色底图割裂。
/// 这里默认压到与 body 背景一致的近黑，从 dart-define 可覆盖以便调色。
const String kNearbyMapSkyColor = String.fromEnvironment(
  'AMAP_MAP_SKY_COLOR',
  defaultValue: '#0B0B0C',
);

/// 地图上的一个赛道标注（坐标为 WGS-84，内部统一转 GCJ-02）。
class NearbyMapMarker {
  const NearbyMapMarker({
    required this.index,
    required this.name,
    required this.lat,
    required this.lon,
    this.selected = false,
  });

  final int index;
  final String name;
  final double lat;
  final double lon;
  final bool selected;
}

class NearbyDarkMap extends StatefulWidget {
  const NearbyDarkMap({
    super.key,
    required this.centerLat,
    required this.centerLon,
    required this.zoom,
    this.markers = const [],
    this.onTapMarker,
    this.recordingTrail = const [],
    this.vehicleLat,
    this.vehicleLon,
    this.vehicleHeadingDeg = 0,
    this.follow = false,
    this.headingUp = false,
    this.onFailed,
    this.is3d = false,
    this.mapStyleOverride,
    this.pitchDeg = 50,
    this.showBuildings,
    this.showLabels = false,
    this.fitTrail = false,
    this.active = true,
  });

  /// 地图中心（WGS-84）。
  final double centerLat;
  final double centerLon;
  final double zoom;
  final List<NearbyMapMarker> markers;

  /// 点地图上的胶囊标注时回调对应序号。
  final ValueChanged<int>? onTapMarker;

  // ---- 记录模式（可选）----
  // 带上这三个参数即进入“记录中”形态：已跑轨迹 + 车标 + 跟随，
  // 底图仍是附近赛道那套深色路网，不再额外维护第二套地图观感。

  /// 已跑轨迹（WGS-84，直接传记录器的点，避免每次重建都整表拷贝）。
  final List<TrackPoint> recordingTrail;

  /// 车辆当前位置（WGS-84）；为空时只按 [centerLat]/[centerLon] 定位。
  final double? vehicleLat;
  final double? vehicleLon;

  /// 车头朝向（度，0 = 正北，顺时针）。只转车标，不依赖底图旋转。
  final double vehicleHeadingDeg;

  /// 是否让车辆保持在地图中心（记录中为 true）。
  final bool follow;

  /// 车头朝上：尝试旋转底图；JS API 在部分版本/模式下不支持旋转，
  /// JS 侧已 try/catch 兜底，失败时退回北朝上，不影响使用。
  final bool headingUp;

  /// v1.8.5 test24：主文档加载失败回调。让外部（main.dart 录制页）
  /// 能感知 WebView 加载高德 JS API 失败，切到 Recording3dMap 伪 3D 兜底，
  /// 不再只显示"地图加载失败"黑底白字。
  final VoidCallback? onFailed;

  /// v1.8.5 test25：是否使用高德 JS API 2.0 的真 3D 视角
  /// （viewMode:'3D' + pitch 50° + 建筑体块）。街道记录页开启，
  /// 附近赛道页保持 2D 以免列表中俯瞰错位。
  final bool is3d;

  /// v1.8.5 test30：3D 页可定制项。
  ///
  /// 记录页第 1 页（横划地图页）要的是「高德 App 现在那套 3D 街景」：
  /// 浅色 normal 样式 + 45° 俯仰 + 建筑体块 + 路名注记，与第 0 页的
  /// 深色 2D 仪表底图并存。test25 把深色样式直接配 50° 俯仰，观感发闷
  /// 才被回退——问题在样式搭配，不在 3D 相机本身。

  /// 底图样式；为空时沿用 [kNearbyMapStyle]（深色）。
  final String? mapStyleOverride;

  /// 3D 俯仰角（0~83）。仅 [is3d] 为真时生效。
  final double pitchDeg;

  /// 是否显示建筑体块；为空时跟随 [is3d]。
  final bool? showBuildings;

  /// 是否显示注记（路名、地名、湖泊水域名等）。打开时 features 才会
  /// 包含 'point'（POI/地名），否则高德只画底图色块不画任何文字标注。
  final bool showLabels;

  /// 自动框住整段轨迹（只读总览页用）。轨迹增长或超时后会重新 fit。
  final bool fitTrail;

  /// 页面是否可见。PageView 不可见页仍会持续 WebGL 渲染，
  /// 这里在不可见时停掉 runJavaScript 下发，省电省流量。
  final bool active;

  @override
  State<NearbyDarkMap> createState() => _NearbyDarkMapState();
}

class _NearbyDarkMapState extends State<NearbyDarkMap> {
  late final WebViewController _controller;
  bool _ready = false;
  bool _failed = false;
  String _lastPayload = '';
  String _lastMarks = '';
  String _lastTrailKey = '';

  /// 记录模式下轨迹点 25 Hz 刷新，WebView 重绘跟不上；统一压到
  /// 500 ms 一次（2 Hz），肉眼仍连续，低端机也不会卡顿。
  static const int _kSyncIntervalMs = 500;

  /// TEST82：车头朝向不能跟轨迹一起被压到 2 Hz，否则转弯时箭头明显滞后。
  /// 角度单独走 10 Hz 通道，只改 CSS transform / 底图旋转，不重设中心。
  static const int _kHeadingIntervalMs = 100;
  int _lastPushMs = 0;
  int _lastHeadingPushMs = 0;
  String _lastHeadingJs = '';
  Timer? _pushTimer;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF0B0B0C))
      ..addJavaScriptChannel(
        'dtMap',
        onMessageReceived: (msg) {
          final n = int.tryParse(msg.message);
          if (n != null) widget.onTapMarker?.call(n);
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageFinished: (_) {
            if (!mounted) return;
            setState(() => _ready = true);
            _lastPayload = '';
            _lastMarks = '';
            _lastTrailKey = '';
            _lastHeadingJs = '';
            _lastHeadingPushMs = 0;
            _sync();
          },
          onWebResourceError: (err) {
            // 只有主文档失败才认为地图挂了；子资源（瓦片/图标）失败
            // 不影响框架渲染，交给高德自己降级。
            if (err.isForMainFrame == false) return;
            if (!mounted) return;
            setState(() => _failed = true);
            // v1.8.5 test24：通知外部（录制页）切到 Recording3dMap 兜底。
            widget.onFailed?.call();
          },
        ),
      )
      ..loadHtmlString(_buildHtml(), baseUrl: 'https://webapi.amap.com');
  }

  @override
  void didUpdateWidget(covariant NearbyDarkMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 从不可见切回可见时清空去重缓存，强制补推一次轨迹与车标，
    // 否则离线期间积压的更新会因为 payload 相同被跳过。
    if (!oldWidget.active && widget.active) {
      _lastPayload = '';
      _lastMarks = '';
      _lastTrailKey = '';
      _lastHeadingJs = '';
      _lastHeadingPushMs = 0;
    }
    _sync();
  }

  @override
  void dispose() {
    _pushTimer?.cancel();
    super.dispose();
  }

  void _sync() {
    if (!_ready || !mounted || !widget.active) return;
    _syncHeading();
    final now = DateTime.now().millisecondsSinceEpoch;
    final wait = _kSyncIntervalMs - (now - _lastPushMs);
    if (wait > 0) {
      _pushTimer ??= Timer(Duration(milliseconds: wait), () {
        _pushTimer = null;
        _push();
      });
      return;
    }
    _push();
  }

  void _push() {
    if (!_ready || !mounted || !widget.active) return;
    _lastPushMs = DateTime.now().millisecondsSinceEpoch;
    final payload = _payload();
    if (payload.isEmpty || payload == _lastPayload) return;
    _lastPayload = payload;
    _controller.runJavaScript(payload);
  }

  /// 车头朝向的高频独立通道：只发角度与底图旋转，不重设中心/轨迹，
  /// 因此可以按 10 Hz 更新而不增加 WebView 重绘负担。
  /// 首次 setVehicle（_payload）负责创建车标，这里在它之前调用是安全的
  /// （JS 侧 carArrow 为 null 时只更新底图旋转）。
  void _syncHeading() {
    if (!_ready || !mounted || !widget.active) return;
    if (widget.vehicleLat == null || widget.vehicleLon == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastHeadingPushMs < _kHeadingIntervalMs) return;
    final js =
        'setVehicleHeading(${widget.vehicleHeadingDeg.toStringAsFixed(1)},'
        '${widget.headingUp});';
    if (js == _lastHeadingJs) return;
    _lastHeadingPushMs = now;
    _lastHeadingJs = js;
    _controller.runJavaScript(js);
  }

  String _payload() {
    final parts = <String>[];
    final marks = _markersJson();
    if (marks != _lastMarks) {
      _lastMarks = marks;
      parts.add('setMarks($marks);');
    }
    final vLat = widget.vehicleLat;
    final vLon = widget.vehicleLon;
    if (vLat != null && vLon != null) {
      final v = wgsToGcjLocal(vLat, vLon);
      parts.add(
        'setVehicle(${v.$1.toStringAsFixed(6)},'
        '${v.$2.toStringAsFixed(6)},'
        '${widget.vehicleHeadingDeg.toStringAsFixed(1)},'
        '${widget.follow},${widget.headingUp},'
        '${widget.zoom.toStringAsFixed(2)});',
      );
    } else {
      final c = wgsToGcjLocal(widget.centerLat, widget.centerLon);
      parts.add(
        'setView(${c.$1.toStringAsFixed(6)},'
        '${c.$2.toStringAsFixed(6)},${widget.zoom.toStringAsFixed(2)});',
      );
    }
    final trail = _trailJson();
    if (trail != null) parts.add('setTrail($trail);');
    return parts.join('');
  }

  /// 轨迹按屏幕精度抽稀到 ≤600 点再下发：25 Hz 原始点整段重发会
  /// 让 WebView 每次同步都解析十几万字符；抽稀后视觉几乎无差别。
  String? _trailJson() {
    final pts = widget.recordingTrail;
    if (pts.isEmpty) {
      if (_lastTrailKey.isEmpty) return null;
      _lastTrailKey = '';
      return '[]';
    }
    final step = (pts.length / 600).ceil();
    final buf = <String>[];
    for (var i = 0; i < pts.length; i += step) {
      final g = wgsToGcjLocal(pts[i].lat, pts[i].lon);
      buf.add('[${g.$2.toStringAsFixed(6)},${g.$1.toStringAsFixed(6)}]');
    }
    if ((pts.length - 1) % step != 0) {
      final g = wgsToGcjLocal(pts.last.lat, pts.last.lon);
      buf.add('[${g.$2.toStringAsFixed(6)},${g.$1.toStringAsFixed(6)}]');
    }
    final key = '${pts.length}:${buf.length}:${buf.last}';
    if (key == _lastTrailKey) return null;
    _lastTrailKey = key;
    return '[${buf.join(',')}]';
  }

  String _markersJson() {
    final list = <Map<String, Object>>[];
    for (final m in widget.markers) {
      final g = wgsToGcjLocal(m.lat, m.lon);
      list.add({
        'n': m.index,
        'name': m.name,
        'lat': g.$1,
        'lon': g.$2,
        'sel': m.selected,
      });
    }
    return jsonEncode(list);
  }

  String _buildHtml() {
    final c = wgsToGcjLocal(widget.centerLat, widget.centerLon);
    // v1.8.5 test25：修复 securityJsCode 双层包裹 bug。
    // 原来 jsonEncode({'securityJsCode': x}) 得到 {"securityJsCode":"..."}，
    // 再套一层 { securityJsCode: $sec } 变成
    // { securityJsCode: {"securityJsCode":"..."} } —— 值是对象不是字符串，
    // 高德 JS 鉴权直接失败，地图白/黑屏加载不出来。这里只取裸字符串值。
    final sec = amapJsSecurityCode.isEmpty
        ? '""'
        : jsonEncode(amapJsSecurityCode);
    final style = jsonEncode(widget.mapStyleOverride ?? kNearbyMapStyle);
    // v1.8.5 test25：街道记录页开启真 3D 视角（俯仰 50°、随车头旋转、
    // 显示建筑体块）。JS API 2.0 的 viewMode:'3D' 才是真 3D 相机，
    // 不是 CustomPainter 伪透视。
    // v1.8.5 test30：俯仰角改为可配（记录页第 1 页用 45°），并支持
    // 注记 / 建筑体块 / 自动框轨迹三个开关。
    final pitchValue = widget.pitchDeg.clamp(0.0, 83.0).toStringAsFixed(1);
    final pitch = widget.is3d ? pitchValue : '0';
    final viewMode = widget.is3d ? "'3D'" : "'2D'";
    final buildings = (widget.showBuildings ?? widget.is3d) ? 'true' : 'false';
    final labels = widget.showLabels ? 'true' : 'false';
    final fitTrail = widget.fitTrail ? 'true' : 'false';
    final skyColor = jsonEncode(kNearbyMapSkyColor);
    // 高德 setFeatures 只认 bg / road / building / point 四类：水域在 'bg'
    // 里画，但水域名、地名、道路名这类文字注记要靠 showLabel + 'point'
    // 才出得来。打开 labels 时把 point 一起加进去，否则深色底图上只有
    // 色块没有名字。
    final features = widget.showLabels
        ? "['bg', 'road', 'building', 'point']"
        : "['bg', 'road', 'building']";
    return '''
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<style>
  html,body{margin:0;padding:0;width:100%;height:100%;background:#0b0b0c;overflow:hidden}
  #map{width:100%;height:100%}
  .pin{display:flex;align-items:center;gap:6px;background:#fff;color:#111;
       border-radius:14px;padding:4px 10px 4px 4px;box-shadow:0 2px 8px rgba(0,0,0,.6);
       font:600 12px/1.15 -apple-system,"PingFang SC","Noto Sans CJK SC",sans-serif;
       white-space:nowrap;max-width:190px;overflow:hidden}
  .pin .nm{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
  .pin .n{flex:0 0 auto;width:17px;height:17px;border-radius:5px;background:#111;color:#fff;
          display:flex;align-items:center;justify-content:center;font-size:10px}
  .pin.sel{background:#111;color:#fff}
  .pin.sel .n{background:#fff;color:#111}
  /* TEST82：蓝色带光晕车标。48×48 容器对应 SVG viewBox 0 0 48 48；
     旋转轴放在光晕中心 (24,26) = 50% 54.17%，箭头绕车身位置转，
     不会像旧红点那样绕几何中心轻微摆动。 */
  .car{width:48px;height:48px;display:flex;align-items:center;
       justify-content:center;overflow:visible;background:none;border:0;box-shadow:none}
  .car .arw{width:48px;height:48px;transform-origin:50% 54.17%;
            transition:transform .08s linear;will-change:transform}
</style>
<script>window._AMapSecurityConfig = { securityJsCode: $sec };</script>
<script src="https://webapi.amap.com/maps?v=2.0&key=$amapJsKey"></script>
</head>
<body>
<div id="map"></div>
<script>
  var map = new AMap.Map('map', {
    zoom: ${widget.zoom.toStringAsFixed(2)},
    center: [${c.$2.toStringAsFixed(6)}, ${c.$1.toStringAsFixed(6)}],
    mapStyle: $style,
    viewMode: $viewMode,
    pitch: $pitch,
    rotation: 0,
    // 3D 俯仰下地平线以上的天空：默认蓝色渐变，压成与页面一致的近黑。
    skyColor: $skyColor,
    // 3D 视角下显示建筑体块，才有立体街景感。
    showBuildingBlock: $buildings,
    // 水域在 'bg' 中绘制；地名 / 路名 / 湖泊名等文字注记按 showLabels
    // 开关，打开时带上 'point'，否则深色底图只有色块没有名字。
    features: $features,
    showLabel: $labels,
    resizeEnable: true,
    zooms: [4, 18]
  });
  var FIT_TRAIL = $fitTrail;
  var marks = [];
  function setMarks(list) {
    if (marks.length) { map.remove(marks); marks = []; }
    list.forEach(function(m) {
      var d = document.createElement('div');
      d.className = 'pin' + (m.sel ? ' sel' : '');
      var n = document.createElement('span');
      n.className = 'n';
      n.textContent = m.n;
      var t = document.createElement('span');
      t.className = 'nm';
      t.textContent = m.name;
      d.appendChild(n);
      d.appendChild(t);
      var mk = new AMap.Marker({
        position: [m.lon, m.lat],
        content: d,
        anchor: 'center',
        zIndex: 100 + m.n
      });
      mk.on('click', function() { dtMap.postMessage(String(m.n)); });
      mk.setMap(map);
      marks.push(mk);
    });
  }
  function setView(lat, lon, z) { map.setZoomAndCenter(z, [lon, lat]); }

  // ---- 记录中：已跑轨迹 ----
  var rideLine = null;
  // v1.8.5 test30：只读总览页自动框住整段轨迹。
  // 3D 俯仰下屏幕上窄下宽，避让区（上,右,下,左）给底部留更多余量；
  // maxZoom 17 防止轨迹很短时怼到最大级别。
  var fitAt = 0, fitLen = 0;
  function fitNow() {
    if (!FIT_TRAIL || !rideLine) { return; }
    try {
      map.setFitView([rideLine], false, [110, 70, 190, 70], 17);
    } catch (e) {}
  }
  function setTrail(list) {
    if (!list || !list.length) {
      if (rideLine) { rideLine.setPath([]); }
      return;
    }
    if (!rideLine) {
      rideLine = new AMap.Polyline({
        path: list,
        strokeColor: '#FF3B30',
        strokeWeight: 5,
        strokeOpacity: 0.95,
        lineJoin: 'round',
        lineCap: 'round',
        showDir: false,
        zIndex: 90
      });
      rideLine.setMap(map);
    } else {
      rideLine.setPath(list);
    }
    // 首次 / 轨迹多出 40 点以上 / 距上次超过 6 秒才重新取景，
    // 避免每 500ms 抢镜头导致画面抖动。
    if (FIT_TRAIL) {
      var now = Date.now();
      if (fitLen === 0 || list.length - fitLen >= 40 || now - fitAt > 6000) {
        fitLen = list.length;
        fitAt = now;
        fitNow();
      }
    }
  }

  // ---- 记录中：车标 + 跟随 + 车头朝上 ----
  var carMarker = null;
  var carArrow = null;
  // TEST82：蓝色带光晕车标（尖角朝上 = 0° 正北，顺时针为正）。
  // 渐变 id 加前缀，避免与页面上其它 SVG 的 halo 冲突。
  var carSvg =
    '<svg width="48" height="48" viewBox="0 0 48 48" xmlns="http://www.w3.org/2000/svg">' +
    '<defs><radialGradient id="dtCarHalo" cx="50%" cy="50%" r="50%">' +
    '<stop offset="0" stop-color="#0a84ff" stop-opacity=".35"/>' +
    '<stop offset="1" stop-color="#0a84ff" stop-opacity="0"/>' +
    '</radialGradient></defs>' +
    '<circle cx="24" cy="26" r="22" fill="url(#dtCarHalo)"/>' +
    '<path d="M24 8 L34 38 L24 32 L14 38 Z" fill="#0a84ff"/>' +
    '</svg>';
  // 只更新朝向：10Hz 高频通道，不碰位置与中心，避免被 500ms 轨迹
  // 推送节流成 2Hz 造成转弯时箭头滞后。非法角度一律归零，不出 NaN。
  function setVehicleHeading(heading, headingUp) {
    heading = isFinite(heading) ? heading % 360 : 0;
    if (heading < 0) heading += 360;
    if (carArrow) carArrow.style.transform = 'rotate(' + heading + 'deg)';
    // 底图旋转在 2D / 部分版本不支持，失败时保持北朝上即可。
    // headingUp 时底图转 -heading、车标转 +heading，抵消后箭头恒定朝屏幕上方。
    try {
      if (map.setRotation) map.setRotation(headingUp ? -heading : 0);
    } catch (e) {}
  }
  function setVehicle(lat, lon, heading, follow, headingUp, z) {
    if (!carMarker) {
      carArrow = document.createElement('div');
      carArrow.className = 'arw';
      carArrow.innerHTML = carSvg;
      var body = document.createElement('div');
      body.className = 'car';
      body.appendChild(carArrow);
      carMarker = new AMap.Marker({
        position: [lon, lat],
        content: body,
        anchor: 'center',
        zIndex: 200
      });
      carMarker.setMap(map);
    }
    carMarker.setPosition([lon, lat]);
    setVehicleHeading(heading, headingUp);
    if (follow) map.setZoomAndCenter(z, [lon, lat]);
  }
  setMarks(${_markersJson()});
</script>
</body>
</html>
''';
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Container(
        color: const Color(0xFF0B0B0C),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Text('地图加载失败：检查网络后重新进入本页',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.white54, fontSize: 12),
        ),
      );
    }
    return WebViewWidget(controller: _controller);
  }
}
