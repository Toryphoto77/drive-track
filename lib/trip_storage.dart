import 'crash_log.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show compute;

import 'atomic_file.dart';
import 'models.dart';

/// 行程点超过此数量时，轨迹点改存 NDJSON 侧车，主 JSON 只留摘要。
/// 旧版 trip_*.json（points 内联）仍可直接 load，无需迁移。
const int kTripPointsSidecarThreshold = 2000;

/// 点数达到该阈值时，主 JSON / NDJSON 的编解码搬到后台 isolate。
/// 与侧车阈值同口径：达到侧车门槛的行程必定走 compute。
const int kTripComputePointThreshold = kTripPointsSidecarThreshold;

/// 旧版内联大行程无法从主 JSON 快速得知点数，用文件大小兜底：
/// 超过 256 KiB（约 1300 个点）也视为大行程，走 compute。
const int kTripComputeInlineBytesThreshold = 256 * 1024;

/// 行程文件的可扩展存储：
/// - 小行程：`trip_{id}.json` 内联 points（与历史格式完全一致）
/// - 大行程：主 JSON 的 `points` 为空列表，另写 `trip_{id}.points.ndjson`，
///   主 JSON 带 `"pointsFile": "trip_{id}.points.ndjson"` 与 `"pointCount"`。
///
/// 迁移路径（未自动跑全量迁移，避免一次改写用户全部数据）：
/// 1. 新保存的大行程自动走侧车；
/// 2. 旧大行程仍以内联形式可读；
/// 3. 用户下次编辑/重新保存该行程时会按阈值改写为侧车。
String tripJsonPath(String dir, String id) => '$dir/trip_$id.json';
String tripPointsPath(String dir, String id) => '$dir/trip_$id.points.ndjson';

/// 是否应把轨迹点拆到侧车。
bool shouldUsePointsSidecar(int pointCount) =>
    pointCount >= kTripPointsSidecarThreshold;

Future<void> writeTripPointsNdjson(String path, List<TrackPoint> points) async {
  final tmp = '$path.tmp';
  final sink = File(tmp).openWrite();
  try {
    for (final p in points) {
      sink.writeln(jsonEncode(p.toJson()));
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
  await File(tmp).rename(path);
}

Future<List<TrackPoint>> readTripPointsNdjson(String path) async {
  final f = File(path);
  if (!await f.exists()) return [];
  final out = <TrackPoint>[];
  await for (final line
      in f.openRead().transform(utf8.decoder).transform(const LineSplitter())) {
    final s = line.trim();
    if (s.isEmpty) continue;
    try {
      out.add(TrackPoint.fromJson(jsonDecode(s) as Map<String, dynamic>));
    } catch (e, st) { CrashLog.ignore(e, st); }
  }
  return out;
}

/// 只改写主 JSON 的元数据键（点赞 / 公开 / 纠偏结果 / 视频路径等）。
///
/// - 只读、只原子改写 `trip_{id}.json`，绝不打开或重写轨迹 sidecar；
/// - 未出现在 [patch] 里的键（含 `pointsFile`、`pointCount`、未知键）
///   原样保留，因此不会丢字段，也不会因重建 Trip 而把点写回主 JSON；
/// - 行程不存在或主 JSON 损坏时返回 false，不抛错。
Future<bool> patchTripJson(
  String dir,
  String id,
  Map<String, Object?> patch,
) async {
  if (patch.isEmpty) return true;
  final path = tripJsonPath(dir, id);
  final f = File(path);
  if (!await f.exists()) return false;
  try {
    final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    for (final e in patch.entries) {
      j[e.key] = e.value;
    }
    await writeStringAtomic(path, jsonEncode(j));
    return true;
  } catch (_) {
    return false;
  }
}

/// compute 任务（顶层函数）：大行程写盘。侧车逐行 NDJSON，主 JSON
/// 原子覆盖；返回主 JSON 文本便于测试。
Future<Map<String, Object?>> _writeLargeTripTask(
  Map<String, Object?> args,
) async {
  final pointsPath = args['pointsPath'] as String;
  final points = args['points'] as List;
  final tmp = '$pointsPath.tmp';
  final sink = File(tmp).openWrite();
  try {
    for (final p in points) {
      sink.writeln(jsonEncode(p));
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
  await File(tmp).rename(pointsPath);
  final body = jsonEncode(args['main'] as Map<String, dynamic>);
  await writeStringAtomic(args['mainPath'] as String, body);
  return <String, Object?>{'body': body};
}

/// compute 任务（顶层函数）：大行程读取。返回已合并 sidecar 点（仍是
/// JSON Map，不构造 TrackPoint）的主 JSON，真正耗 CPU 的 jsonDecode
/// 留在后台 isolate。
/// 在后台 isolate 内完成「读盘 + JSON 解析 + Trip 对象构造」。
///
/// 旧实现只把 jsonDecode 放进 isolate，回传 Map 后仍在主 isolate
/// 执行 Trip.fromJson（几万个 TrackPoint 逐个构造）。冷启动时
/// _refreshTrackBestLaps 会连续加载多条赛道行程，主 isolate 被反复
/// 占住十几秒，表现为「进页面后滚动卡住、等一会儿才正常」。
/// 这里把对象构造一并搬走，主 isolate 只接收最终 Trip。
Future<Trip?> _loadLargeTripTask(
  Map<String, Object?> args,
) async {
  final dir = args['dir'] as String;
  final id = args['id'] as String;
  final f = File(tripJsonPath(dir, id));
  if (!await f.exists()) return null;
  try {
    final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    final sideName = j['pointsFile'] as String?;
    if (sideName != null && sideName.isNotEmpty) {
      j['points'] = await _readTripPointsMaps('$dir/$sideName');
    }
    return Trip.fromJson(j);
  } catch (_) {
    return null;
  }
}

/// 侧车点按行解析为 JSON Map（isolate 内使用，不构造对象）。
Future<List<Map<String, dynamic>>> _readTripPointsMaps(String path) async {
  final f = File(path);
  if (!await f.exists()) return [];
  final out = <Map<String, dynamic>>[];
  await for (final line
      in f.openRead().transform(utf8.decoder).transform(const LineSplitter())) {
    final s = line.trim();
    if (s.isEmpty) continue;
    try {
      out.add(jsonDecode(s) as Map<String, dynamic>);
    } catch (e, st) { CrashLog.ignore(e, st); }
  }
  return out;
}

/// 把 Trip 写成磁盘格式（可能拆侧车），返回写入的主 JSON 字符串（便于测试）。
///
/// 大行程（点数达到 [kTripComputePointThreshold]）的 NDJSON 逐行编码与
/// 主 JSON 编码全部在后台 isolate 完成；小行程保持同步，避免 isolate 开销。
Future<String> encodeTripForDisk(String dir, Trip trip) async {
  final count = trip.points.length;
  final j = trip.toJson();
  if (shouldUsePointsSidecar(count)) {
    final ptsName = 'trip_${trip.id}.points.ndjson';
    // 侧车门槛（2000）即 compute 门槛，这里的大型分支必定走后台 isolate。
    final useCompute = count >= kTripComputePointThreshold;
    final pointsJson = j['points'] as List;
    j['points'] = <Map<String, dynamic>>[];
    j['pointsFile'] = ptsName;
    j['pointCount'] = count;
    if (useCompute) {
      final out = await compute(_writeLargeTripTask, <String, Object?>{
        'mainPath': tripJsonPath(dir, trip.id),
        'pointsPath': '$dir/$ptsName',
        'points': pointsJson,
        'main': j,
      });
      return out['body'] as String;
    }
    // 阈值调低后的小侧车：仍按原同步实现写，行为不变。
    await writeTripPointsNdjson('$dir/$ptsName', trip.points);
    final body = jsonEncode(j);
    await writeStringAtomic(tripJsonPath(dir, trip.id), body);
    return body;
  }
  j.remove('pointsFile');
  j.remove('pointCount');
  // 小行程若曾有侧车，清掉以免 load 时误合并旧点。
  try {
    final side = File(tripPointsPath(dir, trip.id));
    if (await side.exists()) await side.delete();
  } catch (e, st) { CrashLog.ignore(e, st); }
  final body = jsonEncode(j);
  await writeStringAtomic(tripJsonPath(dir, trip.id), body);
  return body;
}

/// 从磁盘读 Trip：主 JSON + 可选侧车。纯内联旧文件原样工作。
///
/// 有侧车（大行程）或主 JSON 超过 [kTripComputeInlineBytesThreshold]
/// 时，文件读取与 JSON 解析在后台 isolate 完成；小行程保持同步。
Future<Trip?> decodeTripFromDisk(String dir, String id) async {
  final f = File(tripJsonPath(dir, id));
  if (!await f.exists()) return null;
  try {
    final large =
        await File(tripPointsPath(dir, id)).exists() ||
        await f.length() > kTripComputeInlineBytesThreshold;
    if (large) {
      // 读盘 / JSON / 对象构造全在 isolate，主 isolate 不再被大行程阻塞。
      return await compute(_loadLargeTripTask, <String, Object?>{
        'dir': dir,
        'id': id,
      });
    }
    final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    return Trip.fromJson(j);
  } catch (_) {
    return null;
  }
}

/// 删除行程时一并删侧车。
Future<void> deleteTripFiles(String dir, String id) async {
  for (final p in [tripJsonPath(dir, id), tripPointsPath(dir, id)]) {
    try {
      final f = File(p);
      if (await f.exists()) await f.delete();
    } catch (e, st) { CrashLog.ignore(e, st); }
  }
}
