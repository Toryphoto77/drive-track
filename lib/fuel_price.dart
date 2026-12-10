/// 今日油价板块（油价费用页内）。
///
/// 设计红线：本模块绝不内置、编造任何“今日”价格数字。价格只能来自两类
/// 真实来源——一是运营方维护并发布的油价 JSON（随赛道资源同样的 CDN
/// 更新路径，随时可发布最新价），二是用户在本机手动录入的当地价格。
/// 拿不到数据时显示“暂无油价数据”，绝不显示 0 或编一个数。
///
/// 数据口径：一份 [FuelPriceSheet] 表示某一天发布的全国分省油价；每省
/// [ProvinceFuelPrice] 给出各标号（0#柴油 / 92 / 95 / 98 / 101 等）的
/// 元/升价格，缺失的标号保持 null，界面显示“—”而不是补数。
/// [publishDate] 为发布日（yyyy-MM-dd），界面据此标“数据日期”，不谎称
/// 实时价；价格是否最新由运营方更新 sheet 保证。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 一个油品标号。key 即 JSON 里的键，label 为显示名；顺序即展示顺序。
class FuelGrade {
  final String key;
  final String label;
  const FuelGrade(this.key, this.label);
}

const List<FuelGrade> kFuelGrades = [
  FuelGrade('diesel0', '0# 柴油'),
  FuelGrade('gas92', '92# 汽油'),
  FuelGrade('gas95', '95# 汽油'),
  FuelGrade('gas98', '98# 汽油'),
  FuelGrade('gas101', '101# 汽油'),
];

/// 单省油价。prices 的键取自 [kFuelGrades].key，缺失标号即无数据。
class ProvinceFuelPrice {
  final String province;
  final Map<String, double> prices;

  const ProvinceFuelPrice({
    required this.province,
    required this.prices,
  });

  double? priceOf(String gradeKey) => prices[gradeKey];

  Map<String, dynamic> toJson() => {
    'province': province,
    'prices': prices,
  };

  static ProvinceFuelPrice? fromJson(dynamic v) {
    if (v is! Map<String, dynamic>) return null;
    final province = v['province'] as String?;
    if (province == null || province.trim().isEmpty) return null;
    final raw = v['prices'];
    if (raw is! Map) return null;
    final prices = <String, double>{};
    for (final g in kFuelGrades) {
      final n = raw[g.key];
      if (n is num && n > 0) prices[g.key] = n.toDouble();
    }
    if (prices.isEmpty) return null;
    return ProvinceFuelPrice(province: province, prices: Map.unmodifiable(prices));
  }
}

/// 一份分省油价表（某发布日）。
class FuelPriceSheet {
  final String publishDate;
  final String source;
  final List<ProvinceFuelPrice> provinces;

  const FuelPriceSheet({
    required this.publishDate,
    required this.source,
    required this.provinces,
  });

  bool get isEmpty => provinces.isEmpty;

  ProvinceFuelPrice? forProvince(String province) {
    for (final p in provinces) {
      if (p.province == province) return p;
    }
    return null;
  }

  List<String> get provinceNames =>
      provinces.map((p) => p.province).toList()..sort();

  Map<String, dynamic> toJson() => {
    'publishDate': publishDate,
    'source': source,
    'dataVersion': dataVersion,
    'provinces': provinces.map((p) => p.toJson()).toList(),
  };

  /// 仅用于调试/本地导出，勿在界面当真实版本展示。
  static const dataVersion = '1';

  static FuelPriceSheet? parse(String text) {
    final dynamic j;
    try {
      j = jsonDecode(text);
    } catch (_) {
      return null;
    }
    if (j is! Map<String, dynamic>) return null;
    final date = j['publishDate'] as String?;
    if (date == null || date.trim().isEmpty) return null;
    final rawProvinces = j['provinces'];
    if (rawProvinces is! List) return null;
    final provinces = <ProvinceFuelPrice>[];
    for (final item in rawProvinces) {
      final p = ProvinceFuelPrice.fromJson(item);
      if (p != null) provinces.add(p);
    }
    if (provinces.isEmpty) return null;
    return FuelPriceSheet(
      publishDate: date,
      source: (j['source'] as String?) ?? '运营方发布',
      provinces: List.unmodifiable(provinces),
    );
  }
}

/// 运营方油价发布地址（与赛道资源同一 GitHub 仓库的 CDN 路径）。
/// 发布时只需在仓库放 data/fuel-prices.json；文件不存在时 fetchSheet
/// 优雅返回 null，界面显示“暂无油价数据”，不编造价格。
const kFuelPriceSources = <String>[
  'https://cdn.jsdmirror.com/gh/Toryphoto77/drive-track@main/data/fuel-prices.json',
  'https://cdn.jsdelivr.net/gh/Toryphoto77/drive-track@main/data/fuel-prices.json',
  'https://raw.githubusercontent.com/Toryphoto77/drive-track/main/data/fuel-prices.json',
];

/// 依次尝试各数据源，取第一个解析成功的表；全失败返回 null。
///
/// 每次请求附加 `t=<毫秒时间戳>` 绕过 CDN 缓存：运营方每天发布新 JSON，
/// 若 URL 完全不变，jsDelivr / jsdmirror 可能仍返回旧文件，导致“自动更新”
/// 失效。测试注入的 fetcher 仍收到带完整 host 的 Uri，不影响断言。
Future<FuelPriceSheet?> fetchFuelPriceSheet({
  FuelPriceFetcher? fetcher,
  String? sheetUrl,
}) async {
  final f = fetcher ?? _defaultFetcher;
  final urls = (sheetUrl != null && sheetUrl.trim().isNotEmpty)
      ? <String>[sheetUrl]
      : kFuelPriceSources;
  final bust = DateTime.now().millisecondsSinceEpoch.toString();
  for (final url in urls) {
    final base = Uri.tryParse(url);
    if (base == null) continue;
    final uri = base.replace(
      queryParameters: <String, String>{...base.queryParameters, 't': bust},
    );
    final text = await f(uri);
    if (text == null || text.isEmpty) continue;
    final sheet = FuelPriceSheet.parse(text);
    if (sheet != null) return sheet;
  }
  return null;
}

/// 油价 JSON 拉取函数签名：给定 URL 返回原始文本，失败返回 null。
/// 默认实现走 HttpClient；测试可注入 fake，不发真实请求。
typedef FuelPriceFetcher = Future<String?> Function(Uri url);

Future<String?> _defaultFetcher(Uri url) async {
  HttpClient? client;
  try {
    client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    final req = await client.getUrl(url);
    final resp = await req.close();
    if (resp.statusCode != 200) return null;
    final body = await utf8.decoder.bind(resp).join();
    return body;
  } catch (_) {
    return null;
  } finally {
    client?.close();
  }
}

/// 油价服务：负责取数 + 解析，不做持久化（持久化由调用方注入回调）。
class FuelPriceService {
  /// 运营方油价 JSON 的地址。发布新价只需更新该 JSON，APP 不需要发版。
  /// 由调用方按实际 CDN 地址配置；为空则只用本地录入数据。
  final String sheetUrl;
  final FuelPriceFetcher fetcher;

  /// 是否启用运营方数据源；false 时只用本机录入，不发起任何网络请求。
  final bool enabled;

  FuelPriceService({
    this.sheetUrl = '',
    FuelPriceFetcher? fetcher,
    this.enabled = true,
  }) : fetcher = fetcher ?? _defaultFetcher;

  /// 拉取运营方油价表；未启用 / 拉失败 / 解析失败均返回 null，绝不编数。
  /// 依次尝试多个 CDN 源，取第一个成功的表。
  Future<FuelPriceSheet?> fetchSheet() async {
    if (!enabled) return null;
    return fetchFuelPriceSheet(fetcher: fetcher, sheetUrl: sheetUrl);
  }
}

/// 用户本机手动录入的一条油价（覆盖运营方数据）。
/// 存 JSON 数组，键同 [ProvinceFuelPrice]，另带 publishDate/source。
class ManualFuelPrice {
  final String province;
  final Map<String, double> prices;
  final String updatedDate;

  const ManualFuelPrice({
    required this.province,
    required this.prices,
    required this.updatedDate,
  });

  double? priceOf(String gradeKey) => prices[gradeKey];

  Map<String, dynamic> toJson() => {
    'province': province,
    'prices': prices,
    'updatedDate': updatedDate,
  };

  static ManualFuelPrice? fromJson(dynamic v) {
    if (v is! Map<String, dynamic>) return null;
    final province = v['province'] as String?;
    if (province == null || province.isEmpty) return null;
    final raw = v['prices'];
    if (raw is! Map) return null;
    final prices = <String, double>{};
    for (final g in kFuelGrades) {
      final n = raw[g.key];
      if (n is num && n > 0) prices[g.key] = n.toDouble();
    }
    if (prices.isEmpty) return null;
    return ManualFuelPrice(
      province: province,
      prices: Map.unmodifiable(prices),
      updatedDate: (v['updatedDate'] as String?) ?? '',
    );
  }
}

/// 解析本机手动录入油价 JSON（坏数据整条丢弃，不抛错）。
List<ManualFuelPrice> parseManualPrices(String text) {
  final dynamic j;
  try {
    j = jsonDecode(text);
  } catch (_) {
    return const [];
  }
  if (j is! List) return const [];
  return j
      .map(ManualFuelPrice.fromJson)
      .whereType<ManualFuelPrice>()
      .toList(growable: false);
}

String encodeManualPrices(List<ManualFuelPrice> list) =>
    jsonEncode(list.map((p) => p.toJson()).toList());

/// 全国省级行政区简称（用于逆地理编码地址 → 油价表省份名的兜底匹配）。
/// 与 data/fuel-prices.json 的省份口径一致；仅作地址文本匹配，不编造价格。
const List<String> kChinaProvinceNames = <String>[
  '北京', '天津', '上海', '重庆', '河北', '山西', '辽宁', '吉林', '黑龙江',
  '江苏', '浙江', '安徽', '福建', '江西', '山东', '河南', '湖北', '湖南', '广东',
  '广西', '海南', '四川', '贵州', '云南', '西藏', '陕西', '甘肃', '青海', '宁夏',
  '新疆', '内蒙古',
];

/// 从逆地理编码返回的地址文本里匹配已知省份名，返回匹配到的省份；
/// 匹配不到（地址为空、无已知省份、都不命中）返回 null。
///
/// - [knownProvinces] 优先传油价表的 [FuelPriceSheet.provinceNames]，
///   这样只会匹配到真正有油价的省份，不会把城市名/自治区全称误当省。
/// - 按名字长度降序匹配：先试“内蒙古”再试短名，避免长名被短名截断。
String? matchProvinceFromAddress(
  String? address,
  Iterable<String> knownProvinces,
) {
  if (address == null || address.trim().isEmpty) return null;
  final names = knownProvinces
      .where((p) => p.trim().isNotEmpty)
      .toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  for (final name in names) {
    if (address.contains(name)) return name;
  }
  return null;
}
