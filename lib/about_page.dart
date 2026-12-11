import 'crash_log.dart';
import 'dart:io';

import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'app_notice.dart';

import 'app_icon_choice.dart';
import 'card_style.dart';
import 'disclaimer_page.dart';
import 'dt_page_route.dart';
import 'feedback_page.dart';
import 'glass_button.dart';
import 'native.dart';
import 'update_service.dart';

/// 关于页链接（公开仓库，点按用系统浏览器打开）。
const String kDriveTrackRepoUrl = 'https://github.com/Toryphoto77/drive-track';
const String kDriveTrackAuthorUrl = 'https://github.com/Toryphoto77';
const String kDriveTrackIssuesUrl =
    'https://github.com/Toryphoto77/drive-track/issues';

/// 关于页（顶部信息合并 + 强调色用主题色 + 图标跟随选择）。
///
/// 结构：顶部一张有边框大卡（图标 + App 名 + 正式版胶囊 + 版本 /
/// 包名 / 图标 / 开发者 / 数据存储，分行显示）→ 下面只留必要独立卡
/// （在线更新、免责声明入口），共 3 张卡。
/// - 版本由调用方传入（见 main.dart _showAbout；pubspec 版本号
///   与本页显示保持同步）。
/// - 更新通道如实表述：正式源未配置时写“正式版更新通道待配置”，
///   不伪造“已是最新版”或假下载链接；检查更新逻辑与
///   update_service.dart 一致（已配置时才按检查结果说话）。
/// - 安全 / 免责区已从本页移除，改由独立免责声明页
///   disclaimer_page.dart 承载；侧拉菜单“安全说明”改推该页。
/// - [scrollToSafety] 为旧参数保留（避免旧调用方编译报错），
///   本页已无安全区，该参数现被忽略，不再滚动到任何区域。
class AboutPage extends StatefulWidget {
  final String versionName;
  final int versionCode;
  final String packageName;
  final String channelLabel;
  final String displayFont;
  final UpdateConfig updateConfig;

  /// 当前启动图标选择（'red' 默认，见 AppIconChoice），顶部大卡的
  /// 图标与“图标”行与桌面 alias 同步，不再固定显示旧转速表图。
  final String appIconKey;

  /// 已废弃：关于页已无安全区，传 true 也不再滚动（保留仅为兼容）。
  final bool scrollToSafety;

  /// 数据备份入口回调（调用方推已有数据导出/备份页，
  /// 关于页不另造一套备份逻辑）。
  final VoidCallback? onOpenBackup;

  const AboutPage({
    super.key,
    this.versionName = kAppVersionName,
    this.versionCode = kAppVersionCode,
    this.packageName = UpdateService.packageName,
    this.channelLabel = '正式版',
    this.displayFont = 'Orbitron',
    this.updateConfig = const UpdateConfig.unconfigured(),
    this.appIconKey = AppIconChoice.steering,
    this.scrollToSafety = false,
    this.onOpenBackup,
  });

  /// 主协调接线用路由名（本页需带版本等参数，main.dart 仍用
  /// MaterialPageRoute builder 直推，命名路由仅作标识）。
  static const String routeName = '/about';

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  UpdateCheckResult? _check;
  bool _checking = false;
  bool _downloading = false;
  int _downloadReceived = 0;
  int? _downloadTotal;
  String? _downloadError;
  DownloadSourceKind? _downloadKind;
  double? _downloadBps;
  bool _downloadRestarted = false;
  String? _cacheMsg;

  /// 清除缓存（天气缓存、路网缓存、更新下载包等缓存目录
  /// 下的缓存文件）。只删缓存目录，不删行程数据（filesDir 的
  /// trips 等）与设置（profile.json 在 filesDir，不在缓存目录）。
  Future<void> _clearCache() async {
    var count = 0;
    try {
      final dir = await Native.getCacheDir();
      final d = Directory(dir);
      if (await d.exists()) {
        await for (final e in d.list()) {
          final name = e.path.split('/').last;
          if (name.startsWith('weather_cache') ||
              name.startsWith('road_') ||
              name.startsWith('update-')) {
            try {
              await e.delete(recursive: true);
              count++;
            } catch (e, st) { CrashLog.ignore(e, st); }
          }
        }
      }
    } catch (e, st) { CrashLog.ignore(e, st); }
    if (mounted) {
      final s = S.of(context);
      setState(
        () => _cacheMsg = count > 0
            ? s.t('已清除 $count 个缓存文件。', 'Cleared $count cache files.')
            : s.t('暂无可清除的缓存文件。', 'No cache files to clear.'),
      );
      showAppNotice(context, _cacheMsg!, appNoticeKindFromMessage(_cacheMsg!));
    }
  }

  Future<void> _onCheckUpdate() async {
    setState(() {
      _checking = true;
      _downloadError = null;
    });
    final r = await UpdateService.check(config: widget.updateConfig);
    if (mounted) {
      setState(() {
        _check = r;
        _checking = false;
      });
    }
  }

  Future<void> _onDownloadAndInstall() async {
    final r = _check;
    if (r == null || r.downloadUrl == null || r.remoteVersionCode == null)
      return;
    setState(() {
      _downloading = true;
      _downloadReceived = 0;
      _downloadTotal = null;
      _downloadError = null;
      _downloadKind = null;
      _downloadBps = null;
      _downloadRestarted = false;
    });
    final sources = r.downloadSources.isNotEmpty
        ? r.downloadSources
        : [DownloadSource(r.downloadUrl!, classifyDownloadUrl(r.downloadUrl!))];
    final res = await UpdateService.downloadAndInstallChecked(
      url: r.downloadUrl!,
      sources: sources,
      remoteVersionCode: r.remoteVersionCode!,
      expectedSha256: r.sha256,
      onProgressDetail: (p) {
        if (!mounted) return;
        setState(() {
          _downloadReceived = p.received;
          _downloadTotal = p.total;
          _downloadKind = p.kind;
          _downloadBps = p.bytesPerSecond;
          _downloadRestarted = p.restarted;
        });
      },
    );
    if (mounted) {
      setState(() {
        _downloading = false;
        if (!res.ok) _downloadError = res.message;
      });
      // 成功但无摘要时如实提示“未校验”，不显示成校验通过。
      if (res.ok && !res.verified) {
        showAppNotice(context, res.message, AppNoticeKind.warning);
      }
    }
  }

  String _downloadStatusLine(S s, int? percent) {
    final source = switch (_downloadKind) {
      DownloadSourceKind.cdn => s.t('国内源', 'China mirror'),
      DownloadSourceKind.github => 'GitHub',
      DownloadSourceKind.githubProxy => s.t('备用源', 'Backup mirror'),
      DownloadSourceKind.direct => s.t('下载源', 'Download'),
      null => s.t('下载中', 'Downloading'),
    };
    final speed = _downloadBps == null
        ? ''
        : ' · ${formatDownloadSpeed(_downloadBps!)}';
    final pct = percent == null ? '' : ' · $percent%';
    if (_downloadRestarted && _downloadReceived == 0) {
      return s.t(
        '$source · 上一源失败，重新下载',
        '$source · previous source failed, starting over',
      );
    }
    return '$source$speed$pct';
  }

  /// 有边框信息卡：标题 + 内容（仅在线更新区用，顶部信息
  /// 已合并进一张大卡，不再每项一张卡）。
  Widget _infoCard({required String title, required Widget child}) {
    return DriveTrackCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 13,
              color: Colors.white54,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          child,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final channel = widget.channelLabel == '正式版'
        ? s.t('正式版', 'Release')
        : widget.channelLabel;
    final check = _check;
    final accent = CardStyle.accent(context);
    final knownTotal = _downloadTotal != null && _downloadTotal! > 0;
    final progress = knownTotal
        ? (_downloadReceived / _downloadTotal!).clamp(0.0, 1.0).toDouble()
        : null;
    final percent = knownTotal ? (progress! * 100).round() : null;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(
        leading: GlassButton.back(onPressed: () => Navigator.pop(context)),
        title: Text(s.t('关于', 'About')),
      ),
      body: ListView(
        padding: withAppBarTopInset(
          context,
          const EdgeInsets.fromLTRB(16, 24, 16, 32),
        ),
        children: [
          // ---- 顶部一张有边框大卡：图标 + App 名 + 正式版胶囊 +
          // ---- 版本 / 包名 / 图标 / 开发者 / 数据存储（分行显示） ----
          DriveTrackCard(
            child: Column(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.asset(
                    AppIconChoice.assetFor(widget.appIconKey),
                    width: 72,
                    height: 72,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'DriveTrack',
                  style: TextStyle(
                    fontFamily: widget.displayFont,
                    fontSize: 40,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: accent),
                  ),
                  child: Text(
                    channel,
                    style: TextStyle(
                      color: accent,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                // 顶部大卡只留图标、App 名、正式版胶囊、版本号；
                // 包名、图标说明、开发者、数据存储等分行说明不展示。
                Text(
                  s.t(
                    '版本 ${widget.versionName} $channel',
                    'Version ${widget.versionName} · $channel',
                  ),
                  style: const TextStyle(color: Colors.white70, fontSize: 14),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          // ---- 在线更新区（正式版预留，通道状态如实写） ----
          _infoCard(
            title: s.t('在线更新', 'Update'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.t(
                    '当前版本：${widget.versionName}',
                    'Version ${widget.versionName}',
                  ),
                  style: const TextStyle(fontSize: 14),
                ),
                const SizedBox(height: 4),
                Text(
                  s.t(
                    '更新通道状态：${check?.message ?? (widget.updateConfig.isConfigured ? '已配置正式源，尚未检查' : '正式版更新通道待配置')}',
                    'Channel: ${check?.message ?? (widget.updateConfig.isConfigured ? 'Configured, not checked yet' : 'Release channel not configured')}',
                  ),
                  style: TextStyle(
                    fontSize: 14,
                    color: check?.status == UpdateCheckStatus.error
                        ? Colors.orange
                        : widget.updateConfig.isConfigured
                        ? Colors.white70
                        : Colors.orange,
                  ),
                ),
                if (check?.notes != null && check!.notes!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    s.t('新版说明：${check.notes}', 'Notes: ${check.notes}'),
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                ],
                if (_downloadError != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    _downloadError!,
                    style: const TextStyle(color: Colors.orange, fontSize: 13),
                  ),
                ],
                if (_downloading) ...[
                  const SizedBox(height: 12),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      minHeight: 6,
                      value: progress,
                      backgroundColor: Colors.white12,
                      color: accent,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _downloadStatusLine(s, percent),
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: _checking ? null : _onCheckUpdate,
                        child: Text(
                          _checking
                              ? s.t('检查中…', 'Checking…')
                              : s.t('检查更新', 'Check'),
                        ),
                      ),
                    ),
                    if (check?.status == UpdateCheckStatus.available) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _downloading
                              ? null
                              : _onDownloadAndInstall,
                          child: Text(
                            _downloading
                                ? (percent == null
                                      ? s.t('下载中…', 'Downloading…')
                                      : '$percent%')
                                : s.t('下载并安装', 'Download'),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _linkCard(
            icon: Icons.font_download_outlined,
            title: s.t('字体与开源许可', 'Fonts & open-source licenses'),
            subtitle: s.t(
              'Orbitron · Racing Sans One · FFmpeg (LGPL v3)',
              'Orbitron · Racing Sans One · FFmpeg (LGPL v3)',
            ),
            onTap: () => showLicensePage(
              context: context,
              applicationName: 'DriveTrack',
              applicationVersion: widget.versionName,
            ),
          ),
          const SizedBox(height: 12),
          // 免责声明入口：关于页本身不再放免责正文，只留入口。
          DriveTrackCard(
            onTap: () => Navigator.pushNamed(context, DisclaimerPage.routeName),
            child: Row(
              children: [
                const Icon(Icons.description_outlined, color: Colors.white70),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s.t('免责声明', 'Disclaimer'),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const Icon(Icons.chevron_right, color: Colors.white38),
              ],
            ),
          ),
          const SizedBox(height: 12),
          // 意见反馈：进入独立邮件反馈页，由用户在邮件应用中确认发送。
          _linkCard(
            icon: Icons.feedback_outlined,
            title: s.t('意见反馈', 'Feedback'),
            subtitle: s.t('通过邮件提交建议或问题', 'Send suggestions or issues by email'),
            onTap: () => Navigator.of(context).push(
              DtPageRoute<void>(
                builder: (_) => FeedbackPage(
                  versionName: widget.versionName,
                  packageName: widget.packageName,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          DriveTrackCard(
            onTap: _clearCache,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.cleaning_services_outlined,
                      color: Colors.white70,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        s.t('清除缓存', 'Clear cache'),
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const Icon(Icons.chevron_right, color: Colors.white38),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  s.t(
                    '只清缓存，不删行程和设置。',
                    'Clears cache only. Trips and settings stay.',
                  ),
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                if (_cacheMsg != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    _cacheMsg!,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          // 数据备份（复用已有数据导出/备份页，不另造备份逻辑）。
          _linkCard(
            icon: Icons.backup_outlined,
            title: s.t('数据备份', 'Backup'),
            subtitle: s.t(
              '导出 / 恢复本机行程与设置备份',
              'Export or restore trips and settings',
            ),
            onTap: widget.onOpenBackup,
          ),
        ],
      ),
    );
  }

  /// 关于页链接行卡（库链接 / 源码 / 作者 / 反馈 / 备份共用）。
  Widget _linkCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback? onTap,
  }) {
    return DriveTrackCard(
      onTap: onTap,
      child: Row(
        children: [
          Icon(icon, color: Colors.white70),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, color: Colors.white38),
        ],
      ),
    );
  }
}
