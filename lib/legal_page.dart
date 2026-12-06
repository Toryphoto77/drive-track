import 'package:flutter/material.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';
import 'glass_button.dart';

/// 用户协议与隐私政策正文页。
///
/// 注册 / 登录页的协议文字可点进本页；内容按本 App 的实际功能撰写：
/// 定位记录、传感器 G 值、蓝牙外设、可选视频、云端同步与分享、
/// 高德/谷歌地图等第三方服务。
enum LegalDoc { terms, privacy }

/// 用户协议（中文）。
const List<(String, List<String>)> _termsZh = [
  (
    '一、服务内容',
    [
      '驰迹 DriveTrack 提供行程轨迹记录、速度与加速度（G 值）显示、圈速与分段计时、油耗估算、车辆档案、视频导入与回放、云端备份与分享等功能。',
      '部分功能依赖手机定位、传感器、蓝牙外设、相机与网络；设备不支持或权限被拒绝时，对应功能不可用，其余功能不受影响。',
    ],
  ),
  (
    '二、账号',
    ['账号使用手机号或邮箱验证码登录，仅用于云同步、数据恢复与分享。', '不登录也可以使用本机记录功能；登录后产生的云端数据与账号绑定。'],
  ),
  (
    '三、用户内容',
    [
      '行程、轨迹、视频、车辆档案等内容归你所有。',
      '分享前请自行确认内容不含住址、车牌、人脸等隐私信息；App 的“截掉首尾”等选项只是辅助，不保证完全脱敏。',
    ],
  ),
  (
    '四、使用规范',
    [
      '请遵守道路交通安全法律法规，行车中不操作手机，手机须固定在支架上。',
      '不得在公开道路上追逐竞速、超速或进行危险驾驶；赛道模式仅限正规封闭场地使用。',
      '不得利用本 App 从事违法违规活动，不得干扰、破解或反向工程本 App 的安全机制。',
    ],
  ),
  (
    '五、数据与费用',
    [
      '本机记录功能免费；云同步、地图与分享等在线功能依赖网络与第三方服务，可能产生流量费用。',
    ],
  ),
  (
    '六、免责',
    [
      '轨迹、速度、G 值、圈速、油耗、评分等数据均来自手机定位与传感器，存在误差，仅供参考，不构成驾驶建议，也不得作为专业计时或安全判断依据。',
      '因驾驶行为、设备故障、信号丢失或数据误差产生的后果，由使用者自行承担。',
    ],
  ),
  (
    '七、变更与终止',
    ['协议或功能更新时会在应用内提示；继续使用即视为接受更新后的内容。', '你可以随时在“设置 → 账号管理”退出登录，或删除本机行程与车辆数据。'],
  ),
  ('八、联系我们', ['对本协议或账号数据有疑问，可通过“设置 → 账号管理”内的入口反馈，我们会在合理期限内处理。']),
];

/// 用户协议（英文摘要）。
const List<(String, List<String>)> _termsEn = [
  (
    '1. Services',
    [
      'DriveTrack records trips, shows speed and G-force, times laps and sectors, estimates fuel use, manages a garage, imports and replays video, syncs and shares via cloud.',
      'Some features need location, sensors, a Bluetooth device, the camera or network access. If unavailable, only those features are affected.',
    ],
  ),
  (
    '2. Account',
    [
      'Sign-in uses a phone or email code and is only needed for cloud sync, restore and sharing. Local recording works without an account.',
    ],
  ),
  (
    '3. Your content',
    [
      'Trips, tracks, videos and vehicle profiles belong to you. Check for personal information before sharing; trim options are aids, not a guarantee.',
    ],
  ),
  (
    '4. Fair use',
    [
      'Obey traffic laws, keep the phone mounted and do not operate it while driving. No street racing, speeding or dangerous driving. Track mode is for closed circuits only.',
    ],
  ),
  (
    '5. Data and costs',
    [
      'Local recording is free. Cloud sync, maps and sharing depend on network and third-party services and may incur data charges.',
    ],
  ),
  (
    '6. Disclaimer',
    [
      'All measurements come from phone sensors and may contain errors. They are for reference only and are not driving advice or professional timing. You are responsible for your driving.',
    ],
  ),
  (
    '7. Changes and termination',
    [
      'Updates are announced in the app; continued use means acceptance. You may sign out or delete local data in Settings → Account at any time.',
    ],
  ),
  (
    '8. Contact',
    [
      'For questions about these terms or your data, use the entry under Settings → Account.',
    ],
  ),
];

/// 隐私政策（中文）。
const List<(String, List<String>)> _privacyZh = [
  (
    '一、我们收集什么',
    [
      '定位：在前台记录行程时采集，用于轨迹、速度、圈速与地图显示。',
      '传感器：读取加速度与陀螺仪数据，用于 G 值、加减速与倾斜显示。',
      '蓝牙：用于连接GPS模块、OBD 与运动相机，读取设备名称与连接状态。',
      '相机与麦克风：仅在你开启“视频录制”或导入视频时使用。',
      '账号信息：仅在登录云同步时收集手机号或邮箱，用于身份验证与数据归属。',
    ],
  ),
  (
    '二、数据存在哪里',
    [
      '默认只保存在本机应用私有目录，不上传。',
      '开启云同步后，行程摘要、轨迹与相关统计会上传到 CloudBase（中国境内）并与你的账号绑定。',
    ],
  ),
  (
    '三、权限与拒绝后果',
    [
      '拒绝定位：无法记录行程与圈速。',
      '拒绝蓝牙：无法使用GPS模块、OBD 与相机。',
      '拒绝相机/麦克风：不录制视频，其余功能正常。',
      '拒绝通知：不影响记录，仅收不到提醒。',
    ],
  ),
  (
    '四、第三方服务',
    [
      '高德 / 谷歌地图：用于地图瓦片与逆地理编码，请求会携带当前坐标。',
      '我们不向第三方出售你的数据。',
    ],
  ),
  ('五、保存与删除', ['本机行程、视频与车辆档案可在应用内删除。', '云端数据可在“设置 → 账号管理”退出登录后申请删除；删除后不可恢复。']),
  ('六、未成年人', ['未成年人应在监护人同意与陪同下使用本 App，不得在道路上进行危险驾驶。']),
  (
    '七、安全',
    ['云端传输使用 HTTPS；本机数据存放在应用私有目录，其他应用无法直接读取。', '请妥善保管账号验证码，不要向他人透露。'],
  ),
  ('八、联系我们', ['如需查询、更正或删除个人数据，可通过“设置 → 账号管理”内的入口联系我们。']),
];

/// 隐私政策（英文摘要）。
const List<(String, List<String>)> _privacyEn = [
  (
    '1. What we collect',
    [
      'Location while recording a trip; motion sensors for G-force; Bluetooth device name and connection state; camera and microphone only when you record or import video; phone or email only when you sign in for cloud sync.',
    ],
  ),
  (
    '2. Where data is stored',
    [
      'By default everything stays in the app private folder on this device. With cloud sync enabled, trip summaries and tracks are stored in CloudBase (China) and linked to your account.',
    ],
  ),
  (
    '3. Permissions',
    [
      'Denying location disables trip recording. Denying Bluetooth disables external GPS, OBD and cameras. Denying camera/microphone only disables video. Denying notifications only hides reminders.',
    ],
  ),
  (
    '4. Third parties',
    [
      'AMap / Google Maps provide map tiles and reverse geocoding and receive your coordinates. We do not sell your data.',
    ],
  ),
  (
    '5. Retention and deletion',
    [
      'You can delete local trips, videos and vehicles in the app. Cloud data can be deleted after signing out under Settings → Account.',
    ],
  ),
  (
    '6. Minors',
    [
      'Minors should use the app with guardian consent and must not drive dangerously on public roads.',
    ],
  ),
  (
    '7. Security',
    [
      'Cloud traffic uses HTTPS. Local data sits in the app private folder. Keep your sign-in codes private.',
    ],
  ),
  (
    '8. Contact',
    [
      'To access, correct or delete personal data, use the entry under Settings → Account.',
    ],
  ),
];

class LegalPage extends StatelessWidget {
  final LegalDoc initial;

  const LegalPage({super.key, this.initial = LegalDoc.terms});

  @override
  Widget build(BuildContext context) {
    final zh = LocaleScope.of(context).lang == AppLang.zh;
    final terms = zh ? _termsZh : _termsEn;
    final privacy = zh ? _privacyZh : _privacyEn;
    final s = S.of(context);
    return DefaultTabController(
      length: 2,
      initialIndex: initial == LegalDoc.terms ? 0 : 1,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: DtAppBar(
          leading: GlassButton.back(onPressed: () => Navigator.pop(context)),
          title: Text(s.t('用户协议与隐私政策', 'Terms & Privacy')),
          bottom: TabBar(
            tabs: [
              Tab(text: s.t('用户协议', 'Terms')),
              Tab(text: s.t('隐私政策', 'Privacy')),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _LegalDocList(
              intro: zh ? '欢迎使用驰迹 DriveTrack。使用本 App 即表示你已阅读并同意以下条款。' : 'Welcome to DriveTrack. By using the app you agree to the terms below.',
              sections: terms,
            ),
            _LegalDocList(
              intro: zh ? '本政策说明本 App 收集哪些数据、存在哪里、与谁共享，以及你如何删除。' : 'This policy explains what the app collects, where it is stored, who it is shared with, and how to delete it.',
              sections: privacy,
            ),
          ],
        ),
      ),
    );
  }
}

class _LegalDocList extends StatelessWidget {
  final String intro;
  final List<(String, List<String>)> sections;

  const _LegalDocList({required this.intro, required this.sections});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: withAppBarTopInset(
        context,
        const EdgeInsets.fromLTRB(20, 56, 20, 40),
      ),
      children: [
        Text(
          intro,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 13,
            height: 1.6,
          ),
        ),
        const SizedBox(height: 18),
        for (final section in sections) ...[
          Text(
            section.$1,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 6),
          for (final p in section.$2)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                p,
                style: const TextStyle(
                  fontSize: 13.5,
                  height: 1.65,
                  color: Colors.white70,
                ),
              ),
            ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }
}
