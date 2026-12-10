import 'app_locale.dart';
import 'package:flutter/material.dart';

import 'gps_source.dart';

/// 卡丁车准备页。
///
/// 卡丁车固定走赛道模式且必须先连硬件（门槛在入口处已校验，这里只做
/// 上车前的最后一次确认）。页面不提供开录，只负责：确认硬件、说明手机
/// 放置、选赛道；开录仍回记录页完成，避免出现第二套录制流程。
class KartPrepPage extends StatelessWidget {
  /// 选赛道：由记录页拉起赛道选择弹层（复用现有赛道包选择逻辑）。
  final VoidCallback onPickTrack;

  /// 去连接设备：跳设备中心。
  final VoidCallback onConnectDevice;

  final String selectedTrackName;
  final VoidCallback onCreateMeasuredTrack;
  final VoidCallback onCreateSatelliteTrack;

  /// 自动采集建赛：穿戴装备前布防一次，上车后全程免操作。
  final VoidCallback? onCreateAutoTrack;

  const KartPrepPage({
    super.key,
    required this.onPickTrack,
    required this.onConnectDevice,
    required this.selectedTrackName,
    required this.onCreateMeasuredTrack,
    required this.onCreateSatelliteTrack,
    this.onCreateAutoTrack,
  });

  static const _bg = Color(0xFF121212);
  static const _card = Color(0xFF1A1A1A);
  static const _border = Color(0xFF2A2A2A);
  static const _red = Color(0xFFE10600);

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        top: false,
        child: ListView(
          padding: EdgeInsets.fromLTRB(16, top + 8, 16, 24),
          children: [
            Row(
              children: [
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(
                    Icons.arrow_back_ios_new,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
                Text('卡丁车准备',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _hardwareCard(context),
            const SizedBox(height: 12),
            _trackCard(context),
            const SizedBox(height: 12),
            _placementCard(),
          ],
        ),
      ),
    );
  }

  Widget _hardwareCard(BuildContext context) {
    return ValueListenableBuilder<ExternalGpsStatus>(
      valueListenable: externalGpsStatus,
      builder: (context, st, _) {
        final ready = st.hardwareReady;
        final fixText = !st.connected
            ? '未连接'
            : st.binaryOnly
            ? '二进制协议，暂不能用于计时'
            : st.lastFixAtMs <= 0
            ? '已连接，等待定位'
            : st.fixMode == 3
            ? '3D 定位正常'
            : st.fixMode == 2
            ? '2D 定位正常'
            : '定位正常';
        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: ready ? _red : _border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    ready ? Icons.check_circle : Icons.error_outline,
                    color: ready ? const Color(0xFF22C55E) : _red,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Text('定位硬件',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    ready ? '已就绪' : '未就绪',
                    style: TextStyle(
                      color: ready ? const Color(0xFF22C55E) : _red,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _kv('设备', st.deviceName.isEmpty ? '—' : st.deviceName),
              _kv('状态', fixText),
              _kv(
                '采样率',
                st.sampleRateHz <= 0
                    ? '—'
                    : '${st.sampleRateHz.toStringAsFixed(0)} Hz',
              ),
              if (!ready) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                    onPressed: onConnectDevice,
                    child: Text(S.current.t('去连接设备', 'Connect device')),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _placementCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('手机放哪',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          _bullet('手机只做显示与记录，可以放在身上或场边，不必固定在车上。'),
          _bullet('与硬件保持在 10 米以内，避免金属和人体大面积遮挡。'),
          _bullet('不要夹在方向盘或车架附近，震动会损伤接口且遮挡视线。'),
          const SizedBox(height: 6),
          Text('计时和圈速均来自外接硬件定位，手机是否随身不影响精度。',
            style: TextStyle(color: Colors.white54, fontSize: 12, height: 1.5),
          ),
        ],
      ),
    );
  }

  Widget _trackCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('赛道',
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            selectedTrackName.isEmpty ? '尚未选择赛道' : '当前：$selectedTrackName',
            style: const TextStyle(color: Colors.white, fontSize: 14),
          ),
          const SizedBox(height: 6),
          Text('卡丁车必须关联赛道中心线和起终点；没有合适赛道时可现场实测或卫星图绘制。',
            style: TextStyle(color: Colors.white54, fontSize: 12, height: 1.5),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.primary,
              ),
              onPressed: onPickTrack,
              icon: const Icon(Icons.flag, size: 18),
              label: Text(S.current.t('选择赛道', 'Choose track')),
            ),
          ),
          if (onCreateAutoTrack != null) ...[
            const SizedBox(height: 10),
            // 自动采集：穿戴装备前布防一次，上车后全程无需碰手机。
            SizedBox(
              width: double.infinity,
              height: 46,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF22C55E),
                  side: const BorderSide(color: Color(0xFF22C55E)),
                ),
                onPressed: onCreateAutoTrack,
                icon: const Icon(Icons.auto_mode, size: 18),
                label: Text(S.current.t('自动采集建赛（免操作）', 'Auto capture (hands-free)')),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '布防一次即可离开手机：起步自动采集，停车自动存草稿。',
              style: TextStyle(color: Colors.white38, fontSize: 11),
              textAlign: TextAlign.center,
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: _border),
                    minimumSize: const Size(0, 44),
                  ),
                  onPressed: onCreateMeasuredTrack,
                  child: Text('3D 定位实测建赛',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: _border),
                    minimumSize: const Size(0, 44),
                  ),
                  onPressed: onCreateSatelliteTrack,
                  child: Text('卫星图手动建赛',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text('短赛道分段不足时，Delta 会显示 --，以圈速为准。',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 64,
            child: Text(
              k,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(
              v,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bullet(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 6, right: 8),
            child: SizedBox(
              width: 4,
              height: 4,
              child: DecoratedBox(
                decoration: BoxDecoration(color: _red, shape: BoxShape.circle),
              ),
            ),
          ),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
