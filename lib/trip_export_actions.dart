/// 行程导出（VBO / GPX / CSV）统一入口。
///
/// 数据导出页、行程详情页、赛道分析页共用同一条管线，避免三处各写
/// 一份格式/命名/隐私口径：
/// - VBO：Racelogic VBOX 文本，Circuit Tools / RaceChrono / dragy 原生
///   支持，**完整数据**（不截首尾）；
/// - GPX 1.1：默认按行程隐私开关 [Trip.trimPrivacy] 截掉首尾（与详情页
///   历史一致），赛道包有起终点/分段点时写分段航点；
/// - CSV：逐点单一列结构，完整数据；赛道圈速另存 `*_laps.csv`，
///   不把第二段拼进主表（Excel / pandas / 车机软件会把第二段当脏数据）。
///
/// 文件名与内容口径不变，只把「从哪点触发」解耦出来。
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show compute;

import 'models.dart';
import 'native.dart';
import 'store.dart';
import 'track_library.dart';
import 'track_timing.dart';
import 'track_sector_evidence.dart';
import 'trip_export_tasks.dart';

/// 导出一次行程并经系统分享面板发出。
///
/// [kind]：'vbo' / 'gpx' / 'csv'（其他值按 csv 处理，与旧实现一致）。
/// 失败时不吞异常：调用方负责提示（导出页显示回执，分析页弹 SnackBar）。
Future<void> shareTripExport({
  required Trip trip,
  required Store store,
  required String kind,
}) async {
  // VBO 生成是同步接口，先把本机已采纳的分段证据预热进缓存。
  await SectorEvidenceService.instance.loadAll();
  final dir = await store.cacheDir();

  // 赛道包只查一次，GPX 航点与 CSV 分段门控共用。
  // 注：TrackPackage 无 startFinish 字段，起终线取 pkg.start
  //（与计时接线 _buildLapTimer 同口径），缺失时回落 pkg.finish。
  GeoPoint? startFinish;
  var sectorPoints = const <GeoPoint>[];
  bool? hasSectorPoints;
  final trackId = trip.trackId;
  if (trip.isTrackMode && trackId != null && trackId.isNotEmpty) {
    final pkg = (await TrackLibraryService.instance.loadAll()).packageById(
      trackId,
    );
    if (pkg != null) {
      hasSectorPoints = pkg.hasSectors;
      if (pkg.hasSectors || pkg.start != null || pkg.finish != null) {
        startFinish = pkg.start ?? pkg.finish;
        sectorPoints = pkg.sectorPoints;
      }
    }
  }

  if (kind == 'gpx') {
    final path = '$dir/trip_${trip.id}.gpx';
    final trimmed = trip.trimPrivacy;
    // 大文本拼装走后台 isolate，参数只用 Map / List / 基本类型。
    final text = await compute(exportGpxTask, <String, Object?>{
      'trip': trip.toJson(),
      'trimmed': trimmed,
      'startFinish': startFinish == null
          ? null
          : [startFinish.lat, startFinish.lon],
      'sectorPoints': sectorPoints.map((p) => [p.lat, p.lon]).toList(),
    });
    await File(path).writeAsString(text);
    await Native.shareFiles(
      [path],
      'application/gpx+xml',
      '驰迹 GPX（${trimmed ? '已截掉首尾' : '完整轨迹'}）',
    );
    return;
  }

  if (kind == 'vbo') {
    final path = '$dir/trip_${trip.id}.vbo';
    final text = await compute(exportVboTask, <String, Object?>{
      'trip': trip.toJson(),
      'trimmed': false,
    });
    await File(path).writeAsString(text);
    await Native.shareFiles(
      [path],
      'application/octet-stream',
      '驰迹 VBO（完整数据，可导入 Circuit Tools / RaceChrono / dragy）',
    );
    return;
  }

  final path = '$dir/trip_${trip.id}.csv';
  final text = await compute(exportCsvTask, <String, Object?>{
    'trip': trip.toJson(),
    'trimmed': false,
    'hasSectorPoints': hasSectorPoints,
  });
  await File(path).writeAsString(text);
  final files = <String>[path];
  final laps = await compute(exportLapsCsvTask, <String, Object?>{
    'trip': trip.toJson(),
    'hasSectorPoints': hasSectorPoints,
  });
  if (laps.isNotEmpty) {
    final lapsPath = '$dir/trip_${trip.id}_laps.csv';
    await File(lapsPath).writeAsString(laps);
    files.add(lapsPath);
  }
  await Native.shareFiles(
    files,
    'text/csv',
    '驰迹 CSV（完整数据${files.length > 1 ? ' + 圈速表' : ''}）',
  );
}
