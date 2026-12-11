import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'native.dart';
import 'models.dart';

/// AI 分析配置：OpenAI 兼容接口。
///
/// 安全约定：
/// - API Key 只存本机 filesDir/ai_settings.json，不上传云端、不写日志、
///   不进崩溃日志；
/// - 只有用户在赛道分析页主动点“生成分析”时才发起请求；
/// - 未启用 / 未填全时 [usable] 为 false，调用方直接拒绝，不试连。
class AiSettings {
  const AiSettings({
    this.enabled = false,
    this.baseUrl = defaultBaseUrl,
    this.apiKey = '',
    this.model = defaultModel,
  });

  static const String defaultBaseUrl = 'https://api.openai.com/v1';
  static const String defaultModel = 'gpt-4o-mini';
  static const AiSettings defaults = AiSettings();

  final bool enabled;
  final String baseUrl;
  final String apiKey;
  final String model;

  bool get usable =>
      enabled &&
      baseUrl.trim().isNotEmpty &&
      apiKey.trim().isNotEmpty &&
      model.trim().isNotEmpty;

  AiSettings copyWith({
    bool? enabled,
    String? baseUrl,
    String? apiKey,
    String? model,
  }) => AiSettings(
    enabled: enabled ?? this.enabled,
    baseUrl: baseUrl ?? this.baseUrl,
    apiKey: apiKey ?? this.apiKey,
    model: model ?? this.model,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'baseUrl': baseUrl,
    'apiKey': apiKey,
    'model': model,
  };

  static AiSettings fromJson(Object? value) {
    if (value is! Map) return defaults;
    return AiSettings(
      enabled: value['enabled'] == true,
      baseUrl: (value['baseUrl'] ?? defaultBaseUrl).toString(),
      apiKey: (value['apiKey'] ?? '').toString(),
      model: (value['model'] ?? defaultModel).toString(),
    );
  }
}

/// 本机配置读写；文件不存在或损坏时回默认值（不抛异常）。
class AiSettingsStore {
  static const String fileName = 'ai_settings.json';

  static Future<File> _file() async {
    final dir = await Native.getFilesDir();
    return File('$dir/$fileName');
  }

  static Future<AiSettings> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) return AiSettings.defaults;
      return AiSettings.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      return AiSettings.defaults;
    }
  }

  static Future<bool> save(AiSettings settings) async {
    try {
      final file = await _file();
      await file.writeAsString(jsonEncode(settings.toJson()));
      return true;
    } catch (_) {
      return false;
    }
  }
}

class AiAnalysisException implements Exception {
  AiAnalysisException(this.message);

  final String message;

  @override
  String toString() => message;
}

String _fmtLapMs(int ms) {
  if (ms <= 0) return '—';
  final m = ms ~/ 60000;
  final sec = (ms % 60000) / 1000.0;
  return m > 0
      ? '$m:${sec.toStringAsFixed(3).padLeft(6, '0')}'
      : sec.toStringAsFixed(3);
}

/// 本地分析：没配置 AI 时的兜底，只依据传入的实测事实生成要点，
/// 不联网、不补数，缺失通道一律写“无数据”。返回纯文本，供卡片直接展示。
String localAnalysis(String factsJson, {required bool zh}) {
  Map<String, dynamic> f = const {};
  try {
    final decoded = jsonDecode(factsJson);
    if (decoded is Map) f = decoded.cast<String, dynamic>();
  } catch (_) {
    // 解析失败时按空数据给出提示，不抛异常。
  }
  final session = (f['session'] as Map?)?.cast<String, dynamic>() ?? const {};
  final lap = (f['analyzedLap'] as Map?)?.cast<String, dynamic>();
  final ref = (f['referenceLap'] as Map?)?.cast<String, dynamic>();
  final delta = (f['speedDelta'] as Map?)?.cast<String, dynamic>();
  final corners = (f['corners'] as List?) ?? const [];
  final track = (f['track'] as String?)?.trim() ?? '';
  final mode = (f['mode'] as String?)?.trim() ?? '';
  final lapCount = (session['lapCount'] as num?)?.toInt() ?? 0;
  final bestMs = (session['bestLapMs'] as num?)?.toInt() ?? 0;

  final lines = <String>[];
  if (zh) {
    lines.add('【本地分析】基于本页实测数据生成，未经 AI 服务。');
    final head = <String>[
      if (mode.isNotEmpty) '模式 $mode',
      if (track.isNotEmpty) '赛道 $track',
      '有效圈 $lapCount',
      if (bestMs > 0) '最快圈 ${_fmtLapMs(bestMs)}',
    ];
    lines.add('1) 本次表现：${head.join(' · ')}。');
    if (lap != null) {
      final t = (lap['durationMs'] as num?)?.toInt() ?? 0;
      final maxK = (lap['maxSpeedKmh'] as num?)?.round();
      final avgK = (lap['avgSpeedKmh'] as num?)?.round();
      final latG = (lap['maxLateralG'] as num?);
      final brakeG = (lap['maxBrakeG'] as num?);
      final parts = <String>[
        if (t > 0) '分析圈 ${lap['number'] ?? '—'} 用时 ${_fmtLapMs(t)}',
        if (maxK != null) '最高 $maxK km/h',
        if (avgK != null) '平均 $avgK km/h',
        if (latG != null) '最大侧向 ${latG.toStringAsFixed(2)} G',
        if (brakeG != null) '最大制动 ${brakeG.toStringAsFixed(2)} G',
      ];
      if (parts.isNotEmpty) lines.add('2) 单圈数据：${parts.join(' · ')}。');
    }
    if (delta != null) {
      final avg = (delta['avgDeltaKmh'] as num?)?.toStringAsFixed(1);
      final gain = (delta['maxGainKmh'] as num?)?.round();
      final gainAt = (delta['maxGainAtPercent'] as num?)?.round();
      final loss = (delta['maxLossKmh'] as num?)?.round();
      final lossAt = (delta['maxLossAtPercent'] as num?)?.round();
      final bits = <String>[
        if (avg != null) '平均速度差 $avg km/h',
        if (gain != null) '最大领先 $gain km/h（$gainAt% 处）',
        if (loss != null) '最大落后 $loss km/h（$lossAt% 处）',
      ];
      if (bits.isNotEmpty) lines.add('3) 相对参照圈：${bits.join(' · ')}。');
    } else if (ref != null) {
      final rt = (ref['durationMs'] as num?)?.toInt() ?? 0;
      if (rt > 0) lines.add('3) 参照圈 ${ref['number'] ?? '—'}：${_fmtLapMs(rt)}。');
    }
    if (corners.isNotEmpty) {
      final slow = [...corners]
        ..sort((a, b) {
          final am = ((a as Map)['minKmh'] as num?)?.toDouble() ?? 999;
          final bm = ((b as Map)['minKmh'] as num?)?.toDouble() ?? 999;
          return am.compareTo(bm);
        });
      final worst = slow
          .take(3)
          .map((c) {
            final m = c as Map;
            final idx = m['index'];
            final minK = (m['minKmh'] as num?)?.round();
            final exitK = (m['exitKmh'] as num?)?.round();
            return 'T$idx 最低 $minK km/h / 出弯 $exitK km/h';
          })
          .join('；');
      lines.add('4) 弯角：共 ${corners.length} 个，最慢三处为 $worst。');
      lines.add(
        '5) 改进建议：优先在 T${(slow.first as Map)['index']} 前更晚制动、'
        '出弯更早开油，把最低速提起来；其余弯角按同样顺序检查入弯刹车点。',
      );
    } else {
      lines.add('4) 弯角：本圈未识别到弯角数据。');
    }
    lines.add(
      '6) 数据局限：转向角、油门、刹车踏板、转速、水温、胎温、赛道限界、'
      '其他车手成绩均未接入，以上结论只基于位置与速度/G 数据。',
    );
  } else {
    lines.add(
      '[Local analysis] Generated from measured data on this page, no AI service.',
    );
    final head = <String>[
      if (mode.isNotEmpty) 'mode $mode',
      if (track.isNotEmpty) 'track $track',
      'counted laps $lapCount',
      if (bestMs > 0) 'best ${_fmtLapMs(bestMs)}',
    ];
    lines.add('1) Session: ${head.join(' · ')}.');
    if (lap != null) {
      final t = (lap['durationMs'] as num?)?.toInt() ?? 0;
      final maxK = (lap['maxSpeedKmh'] as num?)?.round();
      final avgK = (lap['avgSpeedKmh'] as num?)?.round();
      final latG = (lap['maxLateralG'] as num?);
      final brakeG = (lap['maxBrakeG'] as num?);
      final parts = <String>[
        if (t > 0) 'lap ${lap['number'] ?? '—'} ${_fmtLapMs(t)}',
        if (maxK != null) 'max $maxK km/h',
        if (avgK != null) 'avg $avgK km/h',
        if (latG != null) 'max lateral ${latG.toStringAsFixed(2)} G',
        if (brakeG != null) 'max brake ${brakeG.toStringAsFixed(2)} G',
      ];
      if (parts.isNotEmpty) lines.add('2) Lap: ${parts.join(' · ')}.');
    }
    if (delta != null) {
      final avg = (delta['avgDeltaKmh'] as num?)?.toStringAsFixed(1);
      final gain = (delta['maxGainKmh'] as num?)?.round();
      final loss = (delta['maxLossKmh'] as num?)?.round();
      final bits = <String>[
        if (avg != null) 'avg delta $avg km/h',
        if (gain != null) 'max gain $gain km/h',
        if (loss != null) 'max loss $loss km/h',
      ];
      if (bits.isNotEmpty) lines.add('3) vs reference: ${bits.join(' · ')}.');
    }
    if (corners.isNotEmpty) {
      lines.add('4) Corners: ${corners.length} detected.');
      lines.add(
        '5) Improvement: brake later and open the throttle earlier at the '
        'slowest corner first; check the rest in the same order.',
      );
    } else {
      lines.add('4) Corners: none detected.');
    }
    lines.add(
      '6) Data limits: steering, throttle, brake pedal, RPM, coolant, tyre '
      'temperature, track limits and other drivers are not connected.',
    );
  }
  return lines.join('\n');
}

/// OpenAI 兼容 chat/completions 调用。只做一次请求，失败给出人话原因。
class AiAnalysisService {
  AiAnalysisService({HttpClient? client}) : _client = client ?? HttpClient() {
    // 连接超时独立于整体超时：DNS / TCP 卡住时能尽快给出人话原因，
    // 不用等满 60 秒。
    _client.connectionTimeout = const Duration(seconds: 20);
  }

  final HttpClient _client;

  /// 把用户填写的 Base URL 归一成 chat/completions 端点：
  /// - 已以 /chat/completions 结尾：原样用；
  /// - 路径为空（如 https://api.deepseek.com）：自动补 /v1 再补路径；
  /// - 其余（已带 /v1 或自定义路径）：只补 /chat/completions。
  /// 之前只补 /chat/completions，用户漏填 /v1 时直接 404，是
  /// “AI 用不了”的常见原因之一。
  static String endpointFor(String baseUrl) {
    var base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return '';
    if (base.endsWith('/chat/completions')) return base;
    final uri = Uri.tryParse(base);
    final path = (uri?.path ?? '').replaceAll(RegExp(r'/+$'), '');
    final hasVersion = RegExp(r'/v\d+($|/)').hasMatch(path);
    if (!hasVersion && path.isEmpty) base = '$base/v1';
    return '$base/chat/completions';
  }

  static String systemPrompt({required bool zh}) {
    if (zh) {
      return '你是 DriveTrack 的赛道数据分析助手。你只能依据用户提供的 JSON 实测数据回答，'
          '不得使用常识补出任何数值。数据里没有的通道（例如转向角、油门、刹车、转速、水温、胎温、'
          '赛道限速、其他车手成绩）必须明确写“未接入/无数据”，绝不能猜测或编造具体数字。'
          '回答用中文，简洁分点：1) 本次表现总结（引用圈速与关键数据）；2) 分析圈相对参照圈的主要得失'
          '（引用速度差与弯角数据）；3) 最多 3 条可执行的改进点；4) 一句数据局限说明。'
          '所有数字必须来自输入 JSON，不得自造。';
    }
    return 'You are DriveTrack race-analysis assistant. Answer ONLY from the provided JSON '
        'telemetry facts and never invent numbers. Channels absent from the data '
        '(steering angle, throttle, brake, RPM, coolant, tyre temperature, track limits, '
        'other drivers) must be explicitly reported as unavailable. Reply in English with '
        'short sections: 1) session summary with quoted numbers; 2) key gains/losses of the '
        'analysed lap vs reference; 3) at most 3 actionable improvements; 4) one line on data '
        'limits. Every number must come from the input JSON.';
  }

  /// 生成分析文本。[factsJson] 调用方保证只含实测事实。
  Future<String> analyze({
    required AiSettings settings,
    required String factsJson,
    required bool zh,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    if (!settings.usable) {
      throw AiAnalysisException(
        'AI 未配置：请先在 设置 → AI 分析 里填写 Base URL、API Key 与模型。',
      );
    }
    final endpoint = endpointFor(settings.baseUrl);
    final uri = Uri.tryParse(endpoint);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw AiAnalysisException('Base URL 不正确，需要 http(s):// 开头的地址。');
    }

    final payload = <String, dynamic>{
      'model': settings.model.trim(),
      'temperature': 0.2,
      'messages': [
        {'role': 'system', 'content': systemPrompt(zh: zh)},
        {
          'role': 'user',
          'content':
              '以下是本次实测数据（JSON）：\n$factsJson\n'
              '请严格基于这些数据做分析。',
        },
      ],
    };

    try {
      final request = await _client.postUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${settings.apiKey.trim()}',
      );
      final body = utf8.encode(jsonEncode(payload));
      request.contentLength = body.length;
      request.add(body);
      final response = await request.close().timeout(timeout);
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw AiAnalysisException(
          _httpErrorText(response.statusCode, text),
        );
      }
      final decoded = jsonDecode(text);
      final content = decoded is Map
          ? (decoded['choices'] is List &&
                    (decoded['choices'] as List).isNotEmpty &&
                    (decoded['choices'] as List).first is Map)
                ? ((decoded['choices'] as List).first as Map)['message']
                : null
          : null;
      final result = content is Map ? _contentText(content['content']) : null;
      if (result == null || result.isEmpty) {
        throw AiAnalysisException('AI 返回内容为空，请检查模型名是否支持 chat/completions。');
      }
      return result;
    } on AiAnalysisException {
      rethrow;
    } on TimeoutException {
      throw AiAnalysisException('AI 请求超时，请检查网络后重试。');
    } on SocketException {
      throw AiAnalysisException('无法连接 AI 服务，请检查 Base URL 与网络。');
    } on HandshakeException {
      throw AiAnalysisException('HTTPS 证书校验失败，请检查 Base URL 的域名与系统时间。');
    } on FormatException {
      throw AiAnalysisException('AI 返回格式无法解析（不是 OpenAI 兼容响应）。');
    } catch (e) {
      // 不把 Key 或请求头带进错误文案。
      throw AiAnalysisException('AI 请求失败：$e');
    }
  }

  /// 连通性自检：用最小请求确认 Base URL / Key / 模型三者可用。
  /// 返回一句话结果说明；失败抛 [AiAnalysisException]（含人话原因）。
  Future<String> testConnection({
    required AiSettings settings,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (!settings.usable) {
      throw AiAnalysisException('AI 未配置：请填写 Base URL、API Key 与模型。');
    }
    final endpoint = endpointFor(settings.baseUrl);
    final uri = Uri.tryParse(endpoint);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw AiAnalysisException('Base URL 不正确，需要 http(s):// 开头的地址。');
    }
    final payload = <String, dynamic>{
      'model': settings.model.trim(),
      'max_tokens': 1,
      'messages': [
        {'role': 'user', 'content': 'ping'},
      ],
    };
    try {
      final request = await _client.postUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${settings.apiKey.trim()}',
      );
      final body = utf8.encode(jsonEncode(payload));
      request.contentLength = body.length;
      request.add(body);
      final response = await request.close().timeout(timeout);
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw AiAnalysisException(_httpErrorText(response.statusCode, text));
      }
      return '连接成功 · ${uri.host}${uri.path} · 模型 ${settings.model.trim()}';
    } on AiAnalysisException {
      rethrow;
    } on TimeoutException {
      throw AiAnalysisException('连接超时：服务无响应，请检查 Base URL 与网络。');
    } on SocketException {
      throw AiAnalysisException('无法连接：域名解析或网络不可达，请检查 Base URL。');
    } on HandshakeException {
      throw AiAnalysisException('HTTPS 证书校验失败，请检查域名与系统时间。');
    } catch (e) {
      throw AiAnalysisException('连接失败：$e');
    }
  }

  /// 把 HTTP 状态码翻译成可操作的原因（不带 Key / 请求头）。
  static String _httpErrorText(int status, String body) {
    final short = _shortBody(body);
    return switch (status) {
      401 => '鉴权失败（HTTP 401）：API Key 无效或已过期。$short',
      403 => '无权限（HTTP 403）：该 Key 不能访问此模型或接口。$short',
      404 => '接口不存在（HTTP 404）：请检查 Base URL 是否需要以 /v1 结尾。$short',
      429 => '请求受限（HTTP 429）：额度不足或频率超限，请稍后重试。$short',
      >= 500 => 'AI 服务暂时不可用（HTTP $status）。$short',
      _ => 'AI 服务返回 HTTP $status：$short',
    };
  }

  /// message.content 兼容两种形态：字符串，或分段数组
  /// （[{type:text,text:...}]，部分兼容服务会这样返回）。
  static String? _contentText(Object? content) {
    if (content is String) {
      final t = content.trim();
      return t.isEmpty ? null : t;
    }
    if (content is List) {
      final buf = StringBuffer();
      for (final part in content) {
        if (part is Map) {
          final t = part['text'];
          if (t is String && t.trim().isNotEmpty) {
            if (buf.isNotEmpty) buf.write('\n');
            buf.write(t.trim());
          }
        } else if (part is String && part.trim().isNotEmpty) {
          if (buf.isNotEmpty) buf.write('\n');
          buf.write(part.trim());
        }
      }
      final out = buf.toString().trim();
      return out.isEmpty ? null : out;
    }
    return null;
  }

  static String _shortBody(String body) {
    final t = body.trim().replaceAll(RegExp(r'\s+'), ' ');
    return t.length > 240 ? '${t.substring(0, 240)}…' : t;
  }

  void close() => _client.close(force: true);
}

/// 从本页实测数据构造 AI facts JSON（纯函数，可单测）。
///
/// 只写入实测事实：会话圈数/最佳圈、分析圈与参照圈的时间和速度极值、
/// 相对速度差、有效弯角（按速度谷值）。缺失通道写 null，绝不编数。
/// 传给 [localAnalysis]（端侧）或 [AiAnalysisService.analyze]（用户主动开启的云端）。
String buildAiFacts({
  required String mode,
  String track = '',
  required int lapCount,
  required int bestLapMs,
  required List<TrackPoint> analyzedPoints,
  int? analyzedLapNumber,
  required int analyzedDurationMs,
  List<TrackPoint>? referencePoints,
  int? referenceLapNumber,
  int? referenceDurationMs,
}) {
  double maxKmhOf(List<TrackPoint> p) {
    var m = 0.0;
    for (final x in p) {
      final v = x.speed * 3.6;
      if (v.isFinite && v > m) m = v;
    }
    return m;
  }

  double avgKmhOf(List<TrackPoint> p) {
    if (p.isEmpty) return 0;
    var sum = 0.0, n = 0;
    for (final x in p) {
      final v = x.speed * 3.6;
      if (v.isFinite && v >= 0) {
        sum += v;
        n++;
      }
    }
    return n > 0 ? sum / n : 0;
  }

  double absMaxG(List<TrackPoint> p, bool lateral) {
    var m = 0.0;
    for (final x in p) {
      if (!x.calibrated) continue;
      final g = lateral ? x.latG.abs() : -x.longG; // 制动 G 取正值
      if (g.isFinite && g > m) m = g;
    }
    return m;
  }

  final analyzed = <String, dynamic>{
    'number': analyzedLapNumber,
    'durationMs': analyzedDurationMs,
    'maxSpeedKmh': maxKmhOf(analyzedPoints),
    'avgSpeedKmh': avgKmhOf(analyzedPoints),
    'maxLateralG': absMaxG(analyzedPoints, true),
    'maxBrakeG': absMaxG(analyzedPoints, false),
  };
  Map<String, dynamic>? ref;
  Map<String, dynamic>? delta;
  if (referencePoints != null && referencePoints.length >= 2) {
    ref = {
      'number': referenceLapNumber,
      'durationMs': referenceDurationMs,
      'maxSpeedKmh': maxKmhOf(referencePoints),
      'avgSpeedKmh': avgKmhOf(referencePoints),
    };
    // 按归一化位置插值比较速度差（同距离口径）。
    var sum = 0.0, n = 0, maxGain = 0.0, maxLoss = 0.0;
    double gainAt = 0, lossAt = 0;
    final refLen = referencePoints.length;
    for (var i = 0; i < analyzedPoints.length; i++) {
      final j = (i / analyzedPoints.length * refLen).floor().clamp(0, refLen - 1);
      final d = analyzedPoints[i].speed * 3.6 - referencePoints[j].speed * 3.6;
      if (!d.isFinite) continue;
      sum += d;
      n++;
      final pct = i / analyzedPoints.length * 100;
      if (d > maxGain) {
        maxGain = d;
        gainAt = pct;
      }
      if (d < maxLoss) {
        maxLoss = d;
        lossAt = pct;
      }
    }
    delta = {
      'avgDeltaKmh': n > 0 ? sum / n : null,
      'maxGainKmh': maxGain,
      'maxGainAtPercent': gainAt,
      'maxLossKmh': maxLoss,
      'maxLossAtPercent': lossAt,
    };
  }

  // 速度谷值近似弯角：低于邻域且速度有效，取最慢的若干处。
  final corners = <Map<String, dynamic>>[];
  const window = 4;
  for (var i = window; i < analyzedPoints.length - window; i++) {
    final v = analyzedPoints[i].speed * 3.6;
    if (!v.isFinite) continue;
    var isMin = true;
    for (var k = i - window; k <= i + window; k++) {
      if (k == i) continue;
      final kv = analyzedPoints[k].speed * 3.6;
      if (kv.isFinite && kv < v) {
        isMin = false;
        break;
      }
    }
    if (!isMin) continue;
    var exitK = v;
    for (var k = i; k < analyzedPoints.length && k < i + window * 3; k++) {
      final kv = analyzedPoints[k].speed * 3.6;
      if (kv.isFinite && kv > exitK) exitK = kv;
    }
    corners.add({
      'index': corners.length + 1,
      'minKmh': v,
      'exitKmh': exitK,
    });
  }
  corners.sort((a, b) => (a['minKmh'] as double).compareTo(b['minKmh'] as double));

  return jsonEncode({
    'track': track,
    'mode': mode,
    'session': {'lapCount': lapCount, 'bestLapMs': bestLapMs},
    'analyzedLap': analyzed,
    if (ref != null) 'referenceLap': ref,
    if (delta != null) 'speedDelta': delta,
    'corners': corners.take(12).toList(),
  });
}
