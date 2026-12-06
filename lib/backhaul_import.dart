/// 设备 SD 记录回传导入。
///
/// 背景：固件 dt_session.c 在 SD 卡上按场写 session_%04u.ndjson，
/// 但 App 之前只把文件下载到 filesDir/backhaul/ 就结束，行程库里
/// 看不到任何记录（半成品）。本文件把已回传的文件解析成 Trip 并
/// 写进行程库，形成“记录 → 回传 → 可看/可分析”的闭环。
///
/// 数据口径（不编造）：
/// - 只导 fix>0 的 GPS 行；没有定位的场次跳过，不生成空行程；
/// - 圈速 / 赛道信息在脱机记录里不存在，导入后一律按街道行程、
///   汽车模式入库，不冒充赛道数据；
/// - 绝对时间：优先用固件 sess 行里的 `epoch`（GPS RMC UTC 写入）；
///   旧固件没有该字段时，用文件回传时刻倒推并在
///   结果里标记 estimatedTime，由界面如实提示；
/// - 已导入且文件未变化的场次不重复导入（.imported_sessions.json）。
library;

import 'dart:convert';
import 'dart:io';

import 'atomic_file.dart';
import 'models.dart';
import 'native.dart';
import 'store.dart';

class BackhaulImportSummary {
  /// 成功写入行程库的场次数。
  final int imported;

  /// 已导入过 / 无有效定位而跳过的文件数。
  final int skipped;

  /// 解析或写盘失败的文件数。
  final int failed;

  /// 是否有场次缺少设备绝对时间（按回传时刻倒推的发车时间）。
  final bool timeEstimated;

  /// 回传目录（backhaul）。
  final String directory;

  const BackhaulImportSummary({
    required this.imported,
    required this.skipped,
    required this.failed,
    required this.timeEstimated,
    required this.directory,
  });

  bool get hasWork => imported > 0 || failed > 0;

  static const empty = BackhaulImportSummary(
    imported: 0,
    skipped: 0,
    failed: 0,
    timeEstimated: false,
    directory: '',
  );
}

/// 扫描 filesDir/backhaul/*.ndjson，把未导入的场次写进行程库。
Future<BackhaulImportSummary> importBackhaulSessions(Store store) async {
  final dir = Directory('${await Native.getFilesDir()}/backhaul');
  if (!await dir.exists()) return BackhaulImportSummary.empty;

  final files = <File>[];
  await for (final e in dir.list(followLinks: false)) {
    if (e is File && e.path.toLowerCase().endsWith('.ndjson')) files.add(e);
  }
  if (files.isEmpty) {
    return BackhaulImportSummary(
      imported: 0,
      skipped: 0,
      failed: 0,
      timeEstimated: false,
      directory: dir.path,
    );
  }
  files.sort((a, b) => a.path.compareTo(b.path));

  final markerFile = File('${dir.path}/.imported_sessions.json');
  Map<String, dynamic> marker = {};
  try {
    if (await markerFile.exists()) {
      final raw = jsonDecode(await markerFile.readAsString());
      if (raw is Map) marker = raw.cast<String, dynamic>();
    }
  } catch (_) {
    marker = {};
  }

  var imported = 0;
  var skipped = 0;
  var failed = 0;
  var timeEstimated = false;

  for (final file in files) {
    final name = file.uri.pathSegments.last;
    int size;
    try {
      size = await file.length();
    } catch (_) {
      failed++;
      continue;
    }
    final prev = marker[name];
    if (prev is Map &&
        (prev['size'] as num?)?.toInt() == size &&
        prev['tripId'] != null) {
      skipped++;
      continue;
    }
    try {
      final parsed = await _parseSession(file);
      if (parsed == null) {
        skipped++;
        continue;
      }
      final trip = await store.saveTrip(
        TripMode.car,
        parsed.startMs,
        parsed.endMs,
        parsed.points,
        trim: true,
      );
      marker[name] = {'size': size, 'tripId': trip.id};
      await writeStringAtomic(markerFile.path, jsonEncode(marker));
      imported++;
      if (parsed.estimatedTime) timeEstimated = true;
    } catch (_) {
      failed++;
    }
  }

  return BackhaulImportSummary(
    imported: imported,
    skipped: skipped,
    failed: failed,
    timeEstimated: timeEstimated,
    directory: dir.path,
  );
}

class _ParsedSession {
  final int startMs;
  final int endMs;
  final List<TrackPoint> points;
  final bool estimatedTime;

  const _ParsedSession({
    required this.startMs,
    required this.endMs,
    required this.points,
    required this.estimatedTime,
  });
}

class _GpsRec {
  final int tsUs;
  final double lat, lon, alt, spdKph, cog, hdop, hacc, vacc, sacc;
  final int sats, fixq;
  const _GpsRec({
    required this.tsUs,
    required this.lat,
    required this.lon,
    required this.alt,
    required this.spdKph,
    required this.cog,
    required this.hdop,
    required this.hacc,
    required this.vacc,
    required this.sacc,
    required this.sats,
    required this.fixq,
  });
}

Future<_ParsedSession?> _parseSession(File file) async {
  final gps = <_GpsRec>[];
  int? startRefUs;
  int? epochMs;
  var sawFix = false;

  // 第一遍：GPS 点 + 会话起点 / 绝对时间。
  await for (final line
      in file
          .openRead()
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
    if (line.isEmpty || line.codeUnitAt(0) != 0x7B) continue; // '{'
    Map<String, dynamic> obj;
    try {
      final v = jsonDecode(line);
      if (v is! Map) continue;
      obj = v.cast<String, dynamic>();
    } catch (_) {
      continue;
    }
    switch (obj['t']) {
      case 'sess':
        if (obj['ev'] == 'start') {
          final ts = (obj['ts'] as num?)?.toInt();
          if (ts != null) startRefUs ??= ts * 1000;
          final ep = (obj['epoch'] as num?)?.toInt();
          if (ep != null && ep > 1000000000000) epochMs ??= ep;
        }
        break;
      case 'gps':
        final fix = (obj['fix'] as num?)?.toInt() ?? 0;
        final lat = (obj['lat'] as num?)?.toDouble();
        final lon = (obj['lon'] as num?)?.toDouble();
        final ts = (obj['ts'] as num?)?.toInt();
        if (fix <= 0 || lat == null || lon == null || ts == null) break;
        if (lat == 0 && lon == 0) break;
        sawFix = true;
        gps.add(
          _GpsRec(
            tsUs: ts,
            lat: lat,
            lon: lon,
            alt: (obj['alt'] as num?)?.toDouble() ?? 0,
            spdKph: (obj['spd'] as num?)?.toDouble() ?? 0,
            cog: (obj['cog'] as num?)?.toDouble() ?? 0,
            hdop: (obj['hdop'] as num?)?.toDouble() ?? 0,
            hacc: (obj['hacc'] as num?)?.toDouble() ?? 0,
            vacc: (obj['vacc'] as num?)?.toDouble() ?? 0,
            sacc: (obj['sacc'] as num?)?.toDouble() ?? 0,
            sats: (obj['sats'] as num?)?.toInt() ?? 0,
            fixq: (obj['fixq'] as num?)?.toInt() ?? 0,
          ),
        );
        break;
    }
  }

  if (!sawFix || gps.length < 10) return null;
  gps.sort((a, b) => a.tsUs.compareTo(b.tsUs));
  startRefUs ??= gps.first.tsUs;

  // 第二遍：把 IMU / 气压计按时间就近贴到 GPS 点上（不保留全量采样，
  // 一场 100Hz 的 IMU 全留会占几十 MB 内存）。
  final latG = List<double>.filled(gps.length, 0);
  final roll = List<double>.filled(gps.length, 0);
  final pitch = List<double>.filled(gps.length, 0);
  final pressure = List<double>.filled(gps.length, 0);
  var cursor = 0;

  int nearestIndex(int tsUs) {
    while (cursor + 1 < gps.length && gps[cursor + 1].tsUs <= tsUs) {
      cursor++;
    }
    if (cursor + 1 < gps.length) {
      final a = (gps[cursor].tsUs - tsUs).abs();
      final b = (gps[cursor + 1].tsUs - tsUs).abs();
      return b < a ? cursor + 1 : cursor;
    }
    return cursor;
  }

  await for (final line
      in file
          .openRead()
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
    if (line.isEmpty || line.codeUnitAt(0) != 0x7B) continue;
    Map<String, dynamic> obj;
    try {
      final v = jsonDecode(line);
      if (v is! Map) continue;
      obj = v.cast<String, dynamic>();
    } catch (_) {
      continue;
    }
    final ts = (obj['ts'] as num?)?.toInt();
    if (ts == null) continue;
    final i = nearestIndex(ts);
    switch (obj['t']) {
      case 'imu':
        latG[i] = (obj['latg'] as num?)?.toDouble() ?? 0;
        roll[i] = (obj['roll'] as num?)?.toDouble() ?? 0;
        pitch[i] = (obj['pitch'] as num?)?.toDouble() ?? 0;
        break;
      case 'baro':
        final pa = (obj['pa'] as num?)?.toDouble() ?? 0;
        pressure[i] = pa / 100.0;
        break;
    }
  }

  // 绝对时间：有 epoch 用它；旧固件没有就按回传时刻倒推（标记估算）。
  final spanMs = (gps.last.tsUs - gps.first.tsUs) ~/ 1000;
  int fileMtimeMs;
  try {
    fileMtimeMs = (await file.lastModified()).millisecondsSinceEpoch;
  } catch (_) {
    fileMtimeMs = DateTime.now().millisecondsSinceEpoch;
  }
  final hasEpoch = epochMs != null && epochMs > 1000000000000;
  final startMs = hasEpoch
      ? epochMs + (gps.first.tsUs - startRefUs) ~/ 1000
      : fileMtimeMs - spanMs;

  final points = <TrackPoint>[];
  var filteredSpeed = gps.first.spdKph / 3.6;
  var prevFiltered = filteredSpeed;
  var lastTs = gps.first.tsUs;
  for (var i = 0; i < gps.length; i++) {
    final g = gps[i];
    final speed = g.spdKph / 3.6;
    // 纵向 G 与实时记录同口径：0.3 滤波后差分（见 recorder.dart
    // _updateHardwareLongitudinal）。
    filteredSpeed += 0.3 * (speed - filteredSpeed);
    var longG = 0.0;
    final dtS = (g.tsUs - lastTs) / 1000000.0;
    if (dtS > 0.05 && dtS < 5) {
      final acc = (filteredSpeed - prevFiltered) / dtS / 9.80665;
      if (acc.abs() < 3) longG = acc;
    }
    prevFiltered = filteredSpeed;
    lastTs = g.tsUs;
    final hdopAcc = g.hdop > 0 ? g.hdop * 2.5 : 999.0;
    final hAcc = g.hacc > 0 ? g.hacc : hdopAcc;
    points.add(
      TrackPoint(
        timeMs: startMs + (g.tsUs - gps.first.tsUs) ~/ 1000,
        lat: g.lat,
        lon: g.lon,
        alt: g.alt,
        altValid: true,
        speed: speed,
        bearing: g.cog,
        hAcc: hAcc,
        vAcc: g.vacc > 0 ? g.vacc : hAcc * 1.5,
        speedAcc: g.sacc > 0 ? g.sacc : 999,
        provider: 'external',
        longG: longG,
        latG: latG[i],
        vertG: 0,
        pitch: pitch[i],
        roll: roll[i],
        heading: g.cog,
        pressureHpa: pressure[i],
        calibrated: true,
        sensorStatus: 'ok',
        satCount: g.sats,
        locSource: 'external',
        fixQuality: g.fixq > 0 ? g.fixq : null,
      ),
    );
  }

  return _ParsedSession(
    startMs: points.first.timeMs,
    endMs: points.last.timeMs,
    points: points,
    estimatedTime: !hasEpoch,
  );
}
