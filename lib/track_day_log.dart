/// 赛道日节次（session）与 setup 日志。
///
/// 用户口径：一次赛道日通常跑 3~6 节，每节开始前会调胎压 / 加油 /
/// 记录天气。这里只做本机记账，不上传、不推断：
/// - 节次号（sessionNo）在保存赛道行程时按“同一赛道 + 同一自然日”
///   递增写入 Trip / TripMeta（旧行程缺该字段时按 null 处理，不补号）；
/// - 每节的胎压 / 油量 / 天气快照存在本机 track_day_logs.json，
///   哪个字段没填就存 null，界面显示“未填”，不编默认值；
/// - 赛道日汇总页按“赛道 + 日期”聚合：每节圈数 / 有效圈 / 最佳圈 +
///   当节 setup，日期内最佳圈取各节最佳圈最小值。
import 'dart:convert';
import 'dart:io';

import 'native.dart';
import 'store.dart';
import 'track_timing.dart';

/// 一节赛道的 setup 快照（全部可选，未填即 null）。
class SessionSetup {
  const SessionSetup({
    required this.tripId,
    required this.trackId,
    required this.sessionNo,
    required this.startMs,
    this.tireFrontKpa,
    this.tireRearKpa,
    this.fuelPercent,
    this.weather = '',
    this.note = '',
  });

  final String tripId;
  final String trackId;
  final int sessionNo;
  final int startMs;

  /// 冷胎胎压（kPa）；null = 未填。
  final double? tireFrontKpa;
  final double? tireRearKpa;

  /// 出车油量（0~100 %）；null = 未填。
  final double? fuelPercent;

  /// 天气快照（温度 / 天气 / 路面，自由文本）；空 = 未填。
  final String weather;
  final String note;

  bool get hasAnyValue =>
      tireFrontKpa != null ||
      tireRearKpa != null ||
      fuelPercent != null ||
      weather.trim().isNotEmpty ||
      note.trim().isNotEmpty;

  SessionSetup copyWith({
    double? tireFrontKpa,
    double? tireRearKpa,
    double? fuelPercent,
    bool clearTireFront = false,
    bool clearTireRear = false,
    bool clearFuel = false,
    String? weather,
    String? note,
  }) => SessionSetup(
    tripId: tripId,
    trackId: trackId,
    sessionNo: sessionNo,
    startMs: startMs,
    tireFrontKpa: clearTireFront ? null : (tireFrontKpa ?? this.tireFrontKpa),
    tireRearKpa: clearTireRear ? null : (tireRearKpa ?? this.tireRearKpa),
    fuelPercent: clearFuel ? null : (fuelPercent ?? this.fuelPercent),
    weather: weather ?? this.weather,
    note: note ?? this.note,
  );

  Map<String, dynamic> toJson() => {
    'tripId': tripId,
    'trackId': trackId,
    'sessionNo': sessionNo,
    'start': startMs,
    'tireF': tireFrontKpa,
    'tireR': tireRearKpa,
    'fuel': fuelPercent,
    'weather': weather,
    'note': note,
  };

  static SessionSetup? fromJson(Map<String, dynamic> j) {
    final id = j['tripId'] as String?;
    final trackId = j['trackId'] as String?;
    if (id == null || id.isEmpty || trackId == null || trackId.isEmpty) {
      return null;
    }
    return SessionSetup(
      tripId: id,
      trackId: trackId,
      sessionNo: (j['sessionNo'] as num?)?.toInt() ?? 0,
      startMs: (j['start'] as num?)?.toInt() ?? 0,
      tireFrontKpa: (j['tireF'] as num?)?.toDouble(),
      tireRearKpa: (j['tireR'] as num?)?.toDouble(),
      fuelPercent: (j['fuel'] as num?)?.toDouble(),
      weather: (j['weather'] as String?) ?? '',
      note: (j['note'] as String?) ?? '',
    );
  }
}

/// 自然日键（本地时区）。
String trackDayKey(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// 下一节节次号：同一赛道 + 同一自然日的现有最大节次 + 1；没有则 1。
int nextSessionNo(List<TripMeta> metas, String trackId, int startMs) {
  final day = trackDayKey(startMs);
  var max = 0;
  for (final m in metas) {
    if (!m.isTrackMode || m.demo) continue;
    if (m.trackId != trackId) continue;
    if (trackDayKey(m.startMs) != day) continue;
    final n = m.sessionNo ?? 0;
    if (n > max) max = n;
  }
  return max + 1;
}

/// 本机 setup 日志存储。
class TrackDayLogService {
  static final TrackDayLogService instance = TrackDayLogService._();
  TrackDayLogService._();

  static const String _fileName = 'track_day_logs.json';

  Future<File> _file() async {
    final dir = await Native.getFilesDir();
    return File('$dir/$_fileName');
  }

  Future<List<SessionSetup>> loadAll() async {
    try {
      final f = await _file();
      if (!await f.exists()) return const [];
      final j = jsonDecode(await f.readAsString());
      final list = (j is Map<String, dynamic>) ? j['sessions'] : null;
      if (list is! List) return const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(SessionSetup.fromJson)
          .whereType<SessionSetup>()
          .toList();
    } catch (_) {
      // 损坏时回空，不影响赛道分析页。
      return const [];
    }
  }

  Future<SessionSetup?> loadFor(String tripId) async {
    for (final s in await loadAll()) {
      if (s.tripId == tripId) return s;
    }
    return null;
  }

  Future<void> save(SessionSetup setup) async {
    final all = (await loadAll()).where((s) => s.tripId != setup.tripId).toList()
      ..add(setup);
    all.sort((a, b) => a.startMs.compareTo(b.startMs));
    final f = await _file();
    await f.writeAsString(
      jsonEncode({'sessions': all.map((s) => s.toJson()).toList()}),
    );
  }

  Future<void> remove(String tripId) async {
    final all = (await loadAll()).where((s) => s.tripId != tripId).toList();
    final f = await _file();
    await f.writeAsString(
      jsonEncode({'sessions': all.map((s) => s.toJson()).toList()}),
    );
  }
}

/// 赛道日汇总的一节。
class TrackDayEntry {
  const TrackDayEntry({
    required this.meta,
    required this.laps,
    this.setup,
  });

  final TripMeta meta;
  final List<Lap> laps;
  final SessionSetup? setup;

  int get sessionNo => meta.sessionNo ?? 0;

  int get countedLaps => laps.where((l) => l.counted).length;

  /// 本节最佳计入圈（毫秒）；无计入圈为 null。
  int? get bestLapMs {
    final counted = laps.where((l) => l.counted).map((l) => l.durationMs).toList()
      ..sort();
    return counted.isEmpty ? null : counted.first;
  }
}

/// 一天的赛道日汇总。
class TrackDaySummary {
  const TrackDaySummary({
    required this.trackId,
    required this.trackName,
    required this.dayKey,
    required this.entries,
  });

  final String trackId;
  final String trackName;
  final String dayKey;

  /// 按节次（时间）排序。
  final List<TrackDayEntry> entries;

  int get totalLaps => entries.fold(0, (a, e) => a + e.laps.length);
  int get countedLaps => entries.fold(0, (a, e) => a + e.countedLaps);
  int get totalRunMs => entries.fold(
    0,
    (a, e) => a + (e.meta.endMs - e.meta.startMs),
  );

  /// 当日最佳圈（各节最佳圈最小值）；没有就是 null。
  int? get bestLapMs {
    final list = entries.map((e) => e.bestLapMs).whereType<int>().toList()
      ..sort();
    return list.isEmpty ? null : list.first;
  }
}

/// 聚合一天的赛道日汇总（纯函数）：只取同一赛道、同一自然日、非演示行程；
/// 节次号缺失（旧行程）按时间顺序用序号补位，仅用于展示排序，不回写数据。
TrackDaySummary summarizeTrackDay({
  required String trackId,
  required String trackName,
  required int dayMs,
  required List<TrackDayEntry> entries,
}) {
  final day = trackDayKey(dayMs);
  final list = entries
      .where(
        (e) =>
            !e.meta.demo &&
            e.meta.trackId == trackId &&
            trackDayKey(e.meta.startMs) == day,
      )
      .toList()
    ..sort((a, b) => a.meta.startMs.compareTo(b.meta.startMs));
  return TrackDaySummary(
    trackId: trackId,
    trackName: trackName,
    dayKey: day,
    entries: list,
  );
}
