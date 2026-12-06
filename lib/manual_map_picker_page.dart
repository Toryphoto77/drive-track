import 'crash_log.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'app_bar_style.dart';
import 'app_locale.dart';

/// 全屏手动框选地图：拖动平移、双指缩放、双击放大，右下角按钮确认。
///
/// 与资源页里的嵌入式小地图不同，这里整页只有地图，不存在 ListView 抢
/// 纵向拖动的问题；同时显式把地图手势交给 [EagerGestureRecognizer]，
/// 保证拖动 / 缩放稳定生效。
class ManualMapPickerPage extends StatefulWidget {
  const ManualMapPickerPage({
    super.key,
    required this.styleUrl,
    this.initialTarget = const LatLng(31.2304, 121.4737),
    this.initialZoom = 11,
  });

  final String styleUrl;
  final LatLng initialTarget;
  final double initialZoom;

  @override
  State<ManualMapPickerPage> createState() => _ManualMapPickerPageState();
}

class _ManualMapPickerPageState extends State<ManualMapPickerPage> {
  MapLibreMapController? _controller;
  bool _ready = false;
  bool _reading = false;
  String? _error;

  Future<void> _zoomBy(double delta) async {
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.animateCamera(CameraUpdate.zoomBy(delta));
    } catch (e, st) { CrashLog.ignore(e, st); }
  }

  Future<void> _confirm() async {
    final controller = _controller;
    if (controller == null || _reading) return;
    setState(() {
      _reading = true;
      _error = null;
    });
    try {
      final bounds = await controller.getVisibleRegion();
      if (!mounted) return;
      Navigator.of(context).pop<LatLngBounds>(bounds);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _reading = false;
        _error = '读取范围失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: DtAppBar(title: Text(s.t('手动框选区域', 'Frame an area'))),
      body: Stack(
        children: [
          Positioned.fill(
            child: MapLibreMap(
              styleString: widget.styleUrl,
              initialCameraPosition: CameraPosition(
                target: widget.initialTarget,
                zoom: widget.initialZoom,
              ),
              // 关键：显式让地图赢得手势竞争，拖动 / 双指缩放才会生效。
              gestureRecognizers: {
                Factory<OneSequenceGestureRecognizer>(
                  () => EagerGestureRecognizer(),
                ),
              },
              dragEnabled: true,
              scrollGesturesEnabled: true,
              zoomGesturesEnabled: true,
              doubleClickZoomEnabled: true,
              rotateGesturesEnabled: false,
              tiltGesturesEnabled: false,
              compassEnabled: false,
              logoEnabled: false,
              attributionEnabled: true,
              minMaxZoomPreference: const MinMaxZoomPreference(3, 18),
              onMapCreated: (controller) {
                _controller = controller;
                if (mounted) setState(() => _ready = true);
              },
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 56, 16, 0),
                child: IgnorePointer(
                  child: Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xCC000000),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Text(
                          s.t(
                            '拖动平移，双指或按钮缩放',
                            'Drag to pan, pinch or use the buttons to zoom',
                          ),
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white70,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: 12,
            bottom: 150,
            child: Column(
              children: [
                _zoomButton(Icons.add, () => _zoomBy(1)),
                const SizedBox(height: 8),
                _zoomButton(Icons.remove, () => _zoomBy(-1)),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: Container(
                margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: BoxDecoration(
                  color: const Color(0xF21E1E1E),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.14),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      s.t(
                        '把要缓存的区域放在屏幕中间，越放大下载越精细、瓦片越多。',
                        'Keep the area on screen; higher zoom means finer tiles and more of them.',
                      ),
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Colors.white54,
                        height: 1.4,
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        _error!,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.orangeAccent,
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: _ready && !_reading ? _confirm : null,
                      icon: _reading
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.download_outlined, size: 18),
                      label: Text(s.t('下载此区域', 'Download this area')),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _zoomButton(IconData icon, VoidCallback onTap) {
    return Material(
      color: const Color(0xE61E1E1E),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 42,
          height: 42,
          child: Icon(icon, size: 20, color: Colors.white),
        ),
      ),
    );
  }
}
