import 'models.dart';
import 'store.dart';
import 'track_timing.dart';

/// 导出大文本的 isolate 任务（顶层函数，供 compute 调用）。
///
/// 入参只使用可跨 isolate 传递的 Map / List / 基本类型：
/// - 'trip': Trip.toJson() 的 Map；
/// - 'trimmed': bool；
/// - 'startFinish': [lat, lon] 或 null（仅 GPX）；
/// - 'sectorPoints': [[lat, lon], ...]（仅 GPX）；
/// - 'hasSectorPoints': bool?（仅 CSV）。
///
/// 返回值即最终文本，与 [Store.toGpx] / [Store.toCsv] / [Store.toVbo]
/// 的同步结果逐字节一致。

Trip _tripFromArgs(Map<String, Object?> args) =>
    Trip.fromJson(Map<String, dynamic>.from(args['trip'] as Map));

GeoPoint _geoPoint(Object? raw) {
  final pair = raw as List;
  return GeoPoint((pair[0] as num).toDouble(), (pair[1] as num).toDouble());
}

String exportGpxTask(Map<String, Object?> args) {
  final startFinish = args['startFinish'];
  final sectors = (args['sectorPoints'] as List?) ?? const [];
  return Store().toGpx(
    _tripFromArgs(args),
    trimmed: (args['trimmed'] as bool?) ?? true,
    startFinish: startFinish == null ? null : _geoPoint(startFinish),
    sectorPoints: sectors.map(_geoPoint).toList(),
  );
}

String exportCsvTask(Map<String, Object?> args) => Store().toCsv(
  _tripFromArgs(args),
  trimmed: (args['trimmed'] as bool?) ?? false,
  hasSectorPoints: args['hasSectorPoints'] as bool?,
);

/// 圈速单独一张 CSV：保持逐点 CSV 的列结构单一，第三方软件才能直接读。
String exportLapsCsvTask(Map<String, Object?> args) => Store().toLapsCsv(
  _tripFromArgs(args),
  hasSectorPoints: args['hasSectorPoints'] as bool?,
);

String exportVboTask(Map<String, Object?> args) => Store().toVbo(
  _tripFromArgs(args),
  trimmed: (args['trimmed'] as bool?) ?? false,
);
