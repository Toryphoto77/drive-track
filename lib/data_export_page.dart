import 'app_locale.dart';
import 'crash_log.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'glass_button.dart';
import 'import_style.dart';
import 'models.dart';
import 'native.dart';
import 'store.dart';
import 'track_library.dart';
import 'track_sector_evidence.dart';
import 'track_timing.dart';
import 'trip_export_tasks.dart';

/// 数据导出 / 备份页（侧拉菜单“数据导出/备份”的落点）。
///
/// 不是重复页：此前导出只在单个行程详情页里（分享 GPX/CSV），
/// 没有一个集中导出入口。本页只复用 Store 已有的 toGpx/toCsv
/// 与 Native.shareFiles（系统分享），不另写导出格式：
/// - GPX 默认按隐私开关截掉首尾（与详情页一致）；
/// - CSV 为完整数据（与详情页一致，页内有提示）。
/// “备份”即把文件经系统分享发出去保存，本机不设云备份，
/// 不宣称有云端备份。
///
/// 新增“设置备份”区（顶部，行程为空时也显示）：
/// - 导出：把 filesDir 下已存在的设置文件读出，打包成一个 JSON
///   （{"format":"drivetrack-settings-backup-v1","files":{文件名: 内容字符串}}），
///   写到 cacheDir 后经 Native.shareFiles 分享出去，用户自行存到
///   微信 / 网盘 / 文件里；不上传任何服务器。
/// - 恢复：用 Native.pickFile('file') 让用户选之前导出的备份 JSON，
///   解析后把其中每个文件写回 filesDir，只写白名单里的 5 个文件名，
///   拒绝其他文件名、拒绝非 JSON 备份、拒绝内容不是合法 JSON 的条目。
///   成功后提示已恢复几个文件并提示“重启 App 后生效”（AppPrefs 只在
///   启动时加载一次）。
/// - 已知缺口（页面文案与回执均如实写明，不宣称备份包含全部状态）：
///   传感器校准的零偏是运行时内存值、未持久化，备份里没有它，
///   重装后需重新校零。
/// - pickFile 通道说明：原生侧对非图片 kind 会把所选文件先拷贝到
///   filesDir/custom_font.ttf 再返回该路径（见 MainActivity），恢复时
///   Dart 侧读完该临时拷贝后即删掉它，不留一个 JSON 内容顶着 .ttf
///   名的文件；但若用户此前确有一个自定义字体文件正在该路径，原生
///   拷贝一步本身就会先覆盖它——这是复用现有通道的已知代价，恢复
///   前请确认没有正在用的自定义字体文件在该路径。
class DataExportPage extends StatefulWidget {
  final Store store;

  const DataExportPage({super.key, required this.store});

  @override
  State<DataExportPage> createState() => _DataExportPageState();
}

/// 设置备份格式标识；恢复时必须精确匹配，否则拒绝。
const _settingsBackupFormat = 'drivetrack-settings-backup-v1';

/// 设置备份白名单：只导出、只写回这 5 个文件。id.json 若不存在则跳过。
const _settingsBackupFiles = [
  'profile.json',
  'track_settings.json',
  'voice_settings.json',
  'favorites.json',
  'id.json',
];

/// 行程模式筛选：全部 / 赛道 / 街道。
enum _ExportFilter { all, track, street }

class _DataExportPageState extends State<DataExportPage> {
  List<TripMeta> _metas = [];
  bool _loading = true;
  String? _busyId;
  bool _settingsBusy = false;
  String? _settingsMsg;
  _ExportFilter _filter = _ExportFilter.all;

  /// 按赛道 / 街道筛选后的行程列表。
  List<TripMeta> get _visibleMetas => switch (_filter) {
    _ExportFilter.all => _metas,
    _ExportFilter.track =>
      _metas.where((m) => m.isTrackMode).toList(growable: false),
    _ExportFilter.street =>
      _metas.where((m) => !m.isTrackMode).toList(growable: false),
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await widget.store.init();
    // VBO 导出是同步接口，先把本机已采纳分段证据预热进缓存。
    await SectorEvidenceService.instance.loadAll();
    final metas = await widget.store.loadIndex();
    if (mounted) {
      setState(() {
        _metas = metas;
        _loading = false;
      });
    }
  }

  Future<void> _export(TripMeta meta, String kind) async {
    setState(() => _busyId = '${meta.id}:$kind');
    try {
      final trip = await widget.store.loadTrip(meta.id);
      if (trip == null) return;
      final dir = await widget.store.cacheDir();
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
        // 赛道行程且赛道包有起终点/分段点时，GPX 加分段航点（写在
        // <trk> 之前）；查不到包或包无分段点时不传参数（老行为不变）。
        // 大文本拼装走后台 isolate，参数只用 Map / List / 基本类型。
        final text = await compute(exportGpxTask, <String, Object?>{
          'trip': trip.toJson(),
          'trimmed': trip.trimPrivacy,
          'startFinish': startFinish == null
              ? null
              : [startFinish.lat, startFinish.lon],
          'sectorPoints': sectorPoints.map((p) => [p.lat, p.lon]).toList(),
        });
        await File(path).writeAsString(text);
        await Native.shareFiles(
          [path],
          'application/gpx+xml',
          '驰迹 GPX（${trip.trimPrivacy ? '已截掉首尾' : '完整轨迹'}）',
        );
      } else if (kind == 'vbo') {
        // VBO（Racelogic VBOX 文本）：RaceChrono / dragy 均原生支持，
        // 与 CSV 一样为完整数据（不截首尾）。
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
      } else {
        // 逐点 CSV 只保留一种列结构；赛道圈速放独立文件，
        // 否则 Excel / pandas / 车机软件会把第二段当脏数据。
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
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _exportSettingsBackup() async {
    setState(() {
      _settingsBusy = true;
      _settingsMsg = null;
    });
    try {
      final dir = await Native.getFilesDir();
      final files = <String, String>{};
      for (final name in _settingsBackupFiles) {
        final f = File('$dir/$name');
        if (await f.exists()) {
          files[name] = await f.readAsString();
        }
      }
      if (files.isEmpty) {
        setState(() => _settingsMsg = '本机暂无可备份的设置文件。');
        return;
      }
      final cache = await widget.store.cacheDir();
      final path = '$cache/drivetrack-settings-backup.json';
      await File(path).writeAsString(
        jsonEncode({'format': _settingsBackupFormat, 'files': files}),
      );
      await Native.shareFiles([path], 'application/json', '驰迹设置备份');
      setState(
        () => _settingsMsg = '已导出 ${files.length} 个设置文件，请存到微信 / 网盘 / 文件里。',
      );
    } catch (_) {
      setState(() => _settingsMsg = '导出失败，请重试。');
    } finally {
      if (mounted) setState(() => _settingsBusy = false);
    }
  }

  Future<void> _restoreSettingsBackup() async {
    setState(() {
      _settingsBusy = true;
      _settingsMsg = null;
    });
    try {
      final picked = await Native.pickFile('file');
      if (picked == null) {
        setState(() => _settingsMsg = '已取消选择。');
        return;
      }
      final raw = await File(picked).readAsString();
      // 读完即删临时拷贝：原生侧把所选文件拷到了 filesDir/custom_font.ttf，
      // 不删会留一个 JSON 内容顶着 .ttf 名的文件；见文件头通道说明。
      if (picked.split('/').last == 'custom_font.ttf') {
        try {
          await File(picked).delete();
        } catch (e, st) {
          CrashLog.ignore(e, st);
        }
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['format'] != _settingsBackupFormat ||
          decoded['files'] is! Map) {
        setState(() => _settingsMsg = '不是有效的驰迹设置备份文件，未恢复任何设置。');
        return;
      }
      final dir = await Native.getFilesDir();
      var restored = 0;
      for (final entry in (decoded['files'] as Map).entries) {
        final name = entry.key.toString();
        // 白名单外文件名一律拒绝，不写回。
        if (!_settingsBackupFiles.contains(name)) continue;
        final content = entry.value;
        if (content is! String) continue;
        // 内容必须是合法 JSON，否则跳过该条，不写坏文件。
        try {
          jsonDecode(content);
        } catch (_) {
          continue;
        }
        await File('$dir/$name').writeAsString(content);
        restored++;
      }
      setState(
        () => _settingsMsg = restored > 0
            ? '已恢复 $restored 个设置文件，重启 App 后生效。传感器校准零偏不在备份里，重装后需重新校零。'
            : '备份里没有可恢复的设置文件，未恢复任何设置。',
      );
    } catch (_) {
      setState(() => _settingsMsg = '恢复失败：文件无法读取或不是有效的备份 JSON，未恢复任何设置。');
    } finally {
      if (mounted) setState(() => _settingsBusy = false);
    }
  }

  // 只换 UI 为统一导入画风（ImportCard / 蓝色主按钮 /
  // ImportNotice）；导出、恢复、白名单、备份格式一律未动。
  Widget _settingsBackupSection() {
    return ImportCard(
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('设置备份',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text('备份本机设置文件，经系统分享存到微信 / 网盘 / 文件里，不上传服务器。'
            '恢复后需重启 App 才生效。传感器校准零偏不在备份里，重装后需重新校零。',
            style: TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 12),
          ImportFileRow(
            fileName: null,
            placeholder: '未选择备份文件',
            pickLabel: _settingsBusy ? '处理中…' : '恢复设置备份',
            onPick: _settingsBusy ? null : _restoreSettingsBackup,
          ),
          const SizedBox(height: 8),
          ImportPrimaryButton(
            label: _settingsBusy ? '导出中…' : '导出设置备份',
            icon: Icons.ios_share,
            onPressed: _settingsBusy ? null : _exportSettingsBackup,
          ),
          if (_settingsMsg != null) ...[
            const SizedBox(height: 8),
            ImportNotice(
              message: _settingsMsg!,
              kind: ImportNotice.kindFromMessage(_settingsMsg!),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        leading: GlassButton.back(onPressed: () => Navigator.pop(context)),
        title: Text(S.of(context).t('数据导出 / 备份', 'Export / backup')),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: withAppBarTopInset(
                context,
                const EdgeInsets.only(bottom: 24),
              ),
              children: [
                _settingsBackupSection(),
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('导出走系统分享，数据仅存本机。VBO 为首选格式（Racelogic 标准，Circuit Tools / RaceChrono / dragy 通用，完整数据）；GPX 1.1 默认截掉首尾；CSV 为单一轨迹表（赛道圈速另存 *_laps.csv）。VBO / CSV 为完整数据，请注意隐私。',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: SegmentedButton<_ExportFilter>(
                    segments: const [
                      ButtonSegment(
                        value: _ExportFilter.all,
                        label: Text('全部'),
                      ),
                      ButtonSegment(
                        value: _ExportFilter.track,
                        label: Text('赛道'),
                        icon: Icon(Icons.flag),
                      ),
                      ButtonSegment(
                        value: _ExportFilter.street,
                        label: Text('街道'),
                        icon: Icon(Icons.straighten),
                      ),
                    ],
                    selected: {_filter},
                    onSelectionChanged: (set) {
                      if (set.isEmpty) return;
                      setState(() => _filter = set.first);
                    },
                  ),
                ),
                if (_visibleMetas.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(_metas.isEmpty
                        ? '暂无行程可导出\n先去首页开始一次记录'
                        : '该筛选下暂无行程',
                    ),
                  )
                else
                  for (final m in _visibleMetas)
                    ImportCard(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: ListTile(
                        title: Text(
                          '${m.isTrackMode ? '赛道' : '街道'} · ${m.mode.label} · ${(m.distanceM / 1000).toStringAsFixed(2)} km',
                        ),
                        subtitle: Text(
                          DateTime.fromMillisecondsSinceEpoch(m.startMs)
                              .toString()
                              .substring(0, 16),
                        ),
                        // VBO 为第一导出格式（泛用最广：Circuit Tools /
                        // RaceChrono / dragy 均原生支持）。
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              onPressed: _busyId == '${m.id}:vbo'
                                  ? null
                                  : () => _export(m, 'vbo'),
                              child: const Text('VBO 推荐'),
                            ),
                            TextButton(
                              onPressed: _busyId == '${m.id}:gpx'
                                  ? null
                                  : () => _export(m, 'gpx'),
                              child: const Text('GPX'),
                            ),
                            TextButton(
                              onPressed: _busyId == '${m.id}:csv'
                                  ? null
                                  : () => _export(m, 'csv'),
                              child: const Text('CSV'),
                            ),
                          ],
                        ),
                      ),
                    ),
                const SizedBox(height: 24),
              ],
            ),
    );
  }
}
