/// 第二阶段：Android 原生 GPU 真 3D 回放的 Dart 通道。
///
/// 只把已经算好的显示样本（本地米坐标 / 海拔 / 速度）和相机参数传给
/// 原生 GLES2 渲染器；原生侧不读文件、不联网、不改数据。
/// 非 Android 平台不会被创建，分析页/公开页的 widget 测试保持可跑。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'replay_camera.dart';
import 'replay_geometry.dart';
import 'replay_scene.dart';

/// 原生平台是否支持真 3D 回放（只限 Android，且与 UI 测试环境无关）。
bool get nativeReplay3dAvailable => Platform.isAndroid;

class NativeReplay3dView extends StatefulWidget {
  final List<ReplaySample> samples;
  final ReplayScene scene;
  final double samplePos;
  final ReplayCameraFrame camera;

  const NativeReplay3dView({
    super.key,
    required this.samples,
    required this.scene,
    required this.samplePos,
    required this.camera,
  });

  @override
  State<NativeReplay3dView> createState() => _NativeReplay3dViewState();
}

class _NativeReplay3dViewState extends State<NativeReplay3dView> {
  MethodChannel? _channel;
  List<ReplaySample>? _pushedSamples;
  ReplayScene? _pushedScene;

  @override
  void initState() {
    super.initState();
    _pushTrackIfNeeded();
  }

  @override
  void didUpdateWidget(covariant NativeReplay3dView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _pushTrackIfNeeded();
    _pushFrame();
  }

  void _pushTrackIfNeeded() {
    if (identical(_pushedSamples, widget.samples) &&
        identical(_pushedScene, widget.scene)) {
      return;
    }
    final scene = widget.scene;
    final samples = widget.samples;
    final n = scene.length < samples.length ? scene.length : samples.length;
    final points = <double>[];
    for (var i = 0; i < n; i++) {
      points.add(scene.x[i]);
      points.add(scene.y[i]);
      points.add(scene.elevationM[i]);
      points.add(samples[i].speedKmh.isFinite ? samples[i].speedKmh : 0);
    }
    final channel = _channel;
    if (channel == null) return; // 等 onPlatformViewCreated 再推，避免标记已推却没推。
    channel.invokeMethod<void>('setTrack', <String, Object>{'points': points});
    _pushedSamples = widget.samples;
    _pushedScene = widget.scene;
  }

  void _pushFrame() {
    final channel = _channel;
    if (channel == null) return;
    final c = widget.camera;
    channel.invokeMethod<void>('setProgress', <String, Object>{
      'pos': widget.samplePos,
    });
    channel.invokeMethod<void>('setCamera', <String, Object>{
      'mode': c.mode.name,
      'yaw': c.yawRad,
      'pitch': c.pitchDeg,
      'zoom': c.zoom,
    });
  }

  void _onCreated(int id) {
    _channel = MethodChannel('drivetrack/replay3d_view/$id');
    _pushTrackIfNeeded();
    _pushFrame();
  }

  @override
  Widget build(BuildContext context) {
    return AndroidView(
      key: const ValueKey('replay-3d-native'),
      viewType: 'drivetrack/replay3d_view',
      creationParams: const <String, Object>{},
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onCreated,
    );
  }
}
