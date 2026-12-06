import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'cellular_net.dart';

/// 瓦片加载失败后的蜂窝网络兜底。
///
/// 手机连设备热点时默认网络没有外网，[Image.network] 会失败；此组件
/// 用 [CellularNet] 走手机流量重拉同一张图。蜂窝也不可用时显示底色，
/// 与原失败占位一致，不引入新的报错界面。
class CellularImageFallback extends StatefulWidget {
  const CellularImageFallback({
    super.key,
    required this.url,
    this.headers = const {},
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.background = const Color(0xFF0A0F1E),
    this.onLoaded,
    this.onFailed,
  });

  final String url;
  final Map<String, String> headers;
  final BoxFit fit;
  final Alignment alignment;
  final Color background;
  final VoidCallback? onLoaded;
  final VoidCallback? onFailed;

  @override
  State<CellularImageFallback> createState() => _CellularImageFallbackState();
}

class _CellularImageFallbackState extends State<CellularImageFallback> {
  late Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _future = CellularNet.fetchBytes(
      widget.url,
      headers: widget.headers,
      timeoutMs: 10000,
    );
    _future.then((bytes) {
      if (!mounted) return;
      if (bytes == null) {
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
          return ColoredBox(color: widget.background);
        }
        return Image.memory(
          bytes,
          fit: widget.fit,
          alignment: widget.alignment,
          gaplessPlayback: true,
        );
      },
    );
  }
}
