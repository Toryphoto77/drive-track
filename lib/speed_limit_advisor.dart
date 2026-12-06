/// 限速感知：优先使用当前路段限速，缺失时回退用户阈值。
///
/// 只负责“当前该用哪个限速值”，不播报。语音层的迟滞（超速后
/// 回落到阈值-5 才复位、持续超速每 60 秒补报一次）保持原样。
library;

/// 路段限速有效时长：超过后视为路段数据过期，回退用户阈值，
/// 避免隧道/地库里沿用上一条高速的 120 继续误报。
const int kSegmentLimitTtlMs = 90000;

/// 解析 OSM `maxspeed` 标签为 km/h。无法解析 / `none` / 空串返回 null。
/// 支持 `50`、`50 km/h`、`50km/h`、`30 mph`、`walk`、分号多值取第一个。
double? parseMaxspeedKmh(String? raw) {
  if (raw == null) return null;
  final first = raw.split(';').first.trim().toLowerCase();
  if (first.isEmpty || first == 'none' || first == 'signals' || first == 'variable') {
    return null;
  }
  if (first == 'walk') return 5;
  final m = RegExp(r'([0-9]+(?:\.[0-9]+)?)\s*(mph|km/h|kmh|kph)?').firstMatch(first);
  if (m == null) return null;
  final value = double.tryParse(m.group(1)!);
  if (value == null || value <= 0) return null;
  final unit = m.group(2);
  if (unit == 'mph') return value * 1.609344;
  return value;
}

/// 路段限速状态。线程/生命周期由调用方管理。
class SpeedLimitAdvisor {
  /// 用户设置的兜底阈值（km/h）。
  double userLimitKmh;

  /// 路段限速有效时长。
  final int segmentTtlMs;

  double? _segmentKmh;
  int _segmentAtMs = 0;
  String _segmentSource = '';

  SpeedLimitAdvisor({this.userLimitKmh = 120, this.segmentTtlMs = kSegmentLimitTtlMs});

  /// 当前生效限速。路段数据新鲜时优先，否则回退用户阈值。
  double effectiveLimitKmh({required int nowMs}) {
    final seg = _segmentKmh;
    if (seg != null && seg > 0 && nowMs - _segmentAtMs <= segmentTtlMs) {
      return seg;
    }
    return userLimitKmh;
  }

  /// 是否正在使用路段限速（UI 可显示“路段 60”）。
  bool segmentActive({required int nowMs}) =>
      _segmentKmh != null &&
      _segmentKmh! > 0 &&
      nowMs - _segmentAtMs <= segmentTtlMs;

  String get segmentSource => _segmentSource;

  /// 用当前位置附近路段更新限速；null = 附近没有可靠限速，清空路段值。
  void updateSegment(double? kmh, {required int nowMs, String source = ''}) {
    if (kmh == null || !kmh.isFinite || kmh <= 0) {
      _segmentKmh = null;
      _segmentAtMs = 0;
      _segmentSource = '';
      return;
    }
    _segmentKmh = kmh;
    _segmentAtMs = nowMs;
    _segmentSource = source;
  }

  void clearSegment() {
    _segmentKmh = null;
    _segmentAtMs = 0;
    _segmentSource = '';
  }
}
