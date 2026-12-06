import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'map_tile_cache.dart';

/// 地图瓦片（磁盘缓存优先）。
///
/// 行程详情页原先用 [Image.network]，断网 / 弱网时整块地图空白。这里统一
/// 走 [MapTileCache.fetch]：先读本机文件，未命中再走普通 HTTP，最后回落
/// 蜂窝通道；拿到的字节同时写盘，下次打开同一行程无需网络。
class CachedMapTile extends StatefulWidget {
  const CachedMapTile({
    super.key,
    required this.url,
    this.headers = const {'User-Agent': 'DriveTrack/1.8.5'},
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.background = const Color(0xFF0A0F1E),
    this.onLoaded,
    this.onFailed,
    this.failedBuilder,
  });

  final String url;
  final Map<String, String> headers;
  final BoxFit fit;
  final Alignment alignment;
  final Color background;
  final VoidCallback? onLoaded;
  final VoidCallback? onFailed;

  /// 取图失败时的自定义占位（记录页要用蜂窝通道兜底重试，不能只画底色）。
  /// 不传时画 [background] 纯色。
  final Widget Function()? failedBuilder;

  @override
  State<CachedMapTile> createState() => _CachedMapTileState();
}

class _CachedMapTileState extends State<CachedMapTile> {
  late Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(covariant CachedMapTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _start();
  }

  void _start() {
    _future = MapTileCache.instance.fetch(
      widget.url,
      headers: widget.headers,
      timeoutMs: 10000,
    );
    _future.then((bytes) {
      if (!mounted) return;
      if (bytes == null || bytes.isEmpty) {
        widget.onFailed?.call();
      } else {
        widget.onLoaded?.call();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snap) {
        final bytes = snap.data;
        if (bytes == null || bytes.isEmpty) {
          return widget.failedBuilder?.call() ??
              ColoredBox(color: widget.background);
        }
        return Image.memory(
          bytes,
          fit: widget.fit,
          alignment: widget.alignment,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
        );
      },
    );
  }
}
