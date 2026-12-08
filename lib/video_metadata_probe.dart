/// 视频容器元数据轨探测（纯 MP4 解析，不依赖 ffmpeg）。
///
/// 用途：
/// - 识别 GoPro GPMD / DJI djmd 遥测轨是否存在，供上层决定是否尝试解析；
/// - 识别微信转发转码件（Lavf + wxMeta），这类文件已被重新编码，
///   相机原始遥测轨必然丢失，需要明确告知用户用 SD 卡原片。
///
/// 设计原则：只读 moov 原子树，跳过 mdat 数据，不把整个视频读进内存。
/// 解析失败一律返回空结果，不影响已有的画面互相关对齐路径。
library;

import 'dart:io';
import 'dart:typed_data';

class VideoTrackInfo {
  final int index;
  final String handlerType;
  final String handlerName;
  final String format;
  final int sampleCount;
  final int timescale;
  final int durationMs;

  const VideoTrackInfo({
    required this.index,
    required this.handlerType,
    required this.handlerName,
    required this.format,
    required this.sampleCount,
    required this.timescale,
    required this.durationMs,
  });

  bool get isVideo => handlerType == 'vide';
  bool get isAudio => handlerType == 'soun';
  bool get isGpmd =>
      format.toLowerCase() == 'gpmd' ||
      handlerName.toLowerCase().contains('gopro met');
  bool get isDjmd =>
      format.toLowerCase() == 'djmd' ||
      handlerName.toLowerCase().contains('djmd') ||
      handlerName.toLowerCase().contains('dji');
  bool get isMetadataTrack => !isVideo && !isAudio && handlerType.isNotEmpty;

  @override
  String toString() =>
      '#$index handler=$handlerType name="$handlerName" format=$format '
      'samples=$sampleCount duration=${durationMs}ms';
}

class VideoProbeResult {
  final List<VideoTrackInfo> tracks;
  final bool wechatTranscoded;
  final String? encoder;

  const VideoProbeResult({
    this.tracks = const [],
    this.wechatTranscoded = false,
    this.encoder,
  });

  bool get hasGpmd => tracks.any((t) => t.isGpmd);
  bool get hasDjmd => tracks.any((t) => t.isDjmd);
  bool get hasMetadataTrack => tracks.any((t) => t.isMetadataTrack);

  /// 上层提示文案：返回 null 表示无需打扰用户。
  String? get diagnosisHint {
    if (wechatTranscoded && !hasGpmd && !hasDjmd) {
      return '这是微信压缩过的视频，相机 GPS/IMU 元数据已被剥离；'
          '自动对齐只能用画面互相关，请用 SD 卡原片获得更准结果';
    }
    if (hasDjmd) {
      return '检测到 DJI djmd 相机 IMU 轨，自动对齐优先使用相机加速度互相关';
    }
    return null;
  }
}

class _Cursor {
  final Uint8List bytes;
  int pos;
  final int end;
  _Cursor(this.bytes, this.pos, this.end);
}

class _Atom {
  final String type;
  final int start;
  final int body;
  final int end;
  _Atom(this.type, this.start, this.body, this.end);
}

_Atom? _nextAtom(_Cursor c) {
  if (c.pos + 8 > c.end) return null;
  final bd = ByteData.sublistView(c.bytes);
  var size = bd.getUint32(c.pos);
  final type = String.fromCharCodes(c.bytes, c.pos + 4, c.pos + 8);
  var hdr = 8;
  if (size == 1) {
    if (c.pos + 16 > c.end) return null;
    size = bd.getUint32(c.pos + 8) * 0x100000000 + bd.getUint32(c.pos + 12);
    hdr = 16;
  } else if (size == 0) {
    size = c.end - c.pos;
  }
  if (size < hdr || c.pos + size > c.end) return null;
  final atom = _Atom(type, c.pos, c.pos + hdr, c.pos + size);
  c.pos += size;
  return atom;
}

String _ascii(Uint8List b, int start, int end) {
  if (start >= end || start < 0 || end > b.length) return '';
  return String.fromCharCodes(
    b.sublist(start, end).where((x) => x >= 32 && x < 127),
  );
}

String _utf8ish(Uint8List b, int start, int end) {
  if (start >= end || start < 0 || end > b.length) return '';
  try {
    return String.fromCharCodes(
      b.sublist(start, end).where((x) => x >= 32 && x < 127),
    );
  } catch (_) {
    return '';
  }
}

/// 解析 moov 原子树。公开以便用最小样本做单测。
VideoProbeResult parseMoovAtoms(Uint8List moov) {
  final tracks = <VideoTrackInfo>[];
  String? encoder;
  var wxMeta = false;
  final root = _Cursor(moov, 0, moov.length);
  while (true) {
    final atom = _nextAtom(root);
    if (atom == null) break;
    if (atom.type != 'trak') continue;
    var handlerType = '';
    var handlerName = '';
    var format = '';
    var sampleCount = 0;
    var timescale = 0;
    var durationMs = 0;
    final c = _Cursor(moov, atom.body, atom.end);
    while (true) {
      final child = _nextAtom(c);
      if (child == null) break;
      if (child.type == 'mdia') {
        final mc = _Cursor(moov, child.body, child.end);
        while (true) {
          final m = _nextAtom(mc);
          if (m == null) break;
          if (m.type == 'mdhd' && m.body + 20 <= m.end) {
            final bd = ByteData.sublistView(moov);
            final ver = moov[m.body];
            timescale = ver == 0
                ? bd.getUint32(m.body + 12)
                : bd.getUint32(m.body + 20);
            final rawDur = ver == 0
                ? bd.getUint32(m.body + 16)
                : bd.getUint32(m.body + 28) * 0x100000000 +
                    bd.getUint32(m.body + 32);
            if (timescale > 0) durationMs = (rawDur * 1000 / timescale).round();
          } else if (m.type == 'hdlr' && m.body + 12 <= m.end) {
            handlerType = _ascii(moov, m.body + 8, m.body + 12);
            if (m.body + 24 < m.end) {
              handlerName = _utf8ish(moov, m.body + 24, m.end);
            }
          } else if (m.type == 'minf') {
            final ic = _Cursor(moov, m.body, m.end);
            while (true) {
              final i = _nextAtom(ic);
              if (i == null) break;
              if (i.type != 'stbl') continue;
              final sc = _Cursor(moov, i.body, i.end);
              while (true) {
                final s = _nextAtom(sc);
                if (s == null) break;
                if (s.type == 'stsd' && s.body + 8 <= s.end) {
                  final cnt = ByteData.sublistView(moov).getUint32(s.body + 4);
                  if (cnt > 0 && s.body + 12 <= s.end) {
                    format = _ascii(moov, s.body + 12, s.body + 16);
                  }
                } else if (s.type == 'stsz' && s.body + 12 <= s.end) {
                  sampleCount = ByteData.sublistView(moov).getUint32(s.body + 8);
                }
              }
            }
          }
        }
      }
    }
    tracks.add(VideoTrackInfo(
      index: tracks.length,
      handlerType: handlerType,
      handlerName: handlerName,
      format: format,
      sampleCount: sampleCount,
      timescale: timescale,
      durationMs: durationMs,
    ));
  }

  // udta/meta：Apple 风格 keys + ilst，微信转码会写 wxMeta/Lavf。
  final c2 = _Cursor(moov, 0, moov.length);
  while (true) {
    final a = _nextAtom(c2);
    if (a == null) break;
    if (a.type != 'udta') continue;
    final uc = _Cursor(moov, a.body, a.end);
    while (true) {
      final meta = _nextAtom(uc);
      if (meta == null) break;
      if (meta.type != 'meta') continue;
      final bodyStart = meta.body + (meta.end - meta.body > 4 ? 4 : 0);
      final mc = _Cursor(moov, bodyStart, meta.end);
      final keys = <String>[];
      final values = <String>[];
      while (true) {
        final m = _nextAtom(mc);
        if (m == null) break;
        if (m.type == 'keys' && m.body + 8 <= m.end) {
          final cnt = ByteData.sublistView(moov).getUint32(m.body + 4);
          final kc = _Cursor(moov, m.body + 8, m.end);
          for (var i = 0; i < cnt && i < 40; i++) {
            final k = _nextAtom(kc);
            if (k == null) break;
            keys.add(_utf8ish(moov, k.body, k.end));
          }
        } else if (m.type == 'ilst') {
          final ic = _Cursor(moov, m.body, m.end);
          while (true) {
            final item = _nextAtom(ic);
            if (item == null) break;
            final dc = _Cursor(moov, item.body, item.end);
            final d = _nextAtom(dc);
            if (d != null && d.type == 'data' && d.body + 8 <= d.end) {
              values.add(_utf8ish(moov, d.body + 8, d.end));
            } else {
              values.add('');
            }
          }
        }
      }
      for (var i = 0; i < keys.length && i < values.length; i++) {
        if (keys[i] == 'wxMeta') wxMeta = true;
        if (keys[i] == 'encoder' && values[i].isNotEmpty) encoder = values[i];
      }
    }
  }

  return VideoProbeResult(
    tracks: tracks,
    wechatTranscoded: wxMeta || (encoder ?? '').toLowerCase().startsWith('lavf'),
    encoder: encoder,
  );
}

/// 只读取文件的 moov 原子体（电视/相机常放在 mdat 之后，故扫描顶层）。
Future<Uint8List?> _readMoovBytes(String path) async {
  try {
    final f = File(path);
    if (!await f.exists()) return null;
    final raf = await f.open();
    try {
      final length = await raf.length();
      if (length < 16) return null;
      const maxMoov = 64 * 1024 * 1024;
      int? moovStart;
      int moovLen = 0;
      var pos = 0;
      while (pos + 8 <= length) {
        await raf.setPosition(pos);
        final head = await raf.read(16);
        if (head.length < 8) break;
        final bd = ByteData.sublistView(head);
        var size = bd.getUint32(0);
        var hdr = 8;
        if (size == 1) {
          if (head.length < 16) break;
          size = bd.getUint32(8) * 0x100000000 + bd.getUint32(12);
          hdr = 16;
        } else if (size == 0) {
          size = length - pos;
        }
        final type = String.fromCharCodes(head.sublist(4, 8));
        if (type == 'moov') {
          moovStart = pos + hdr;
          moovLen = size - hdr;
          break;
        }
        if (size < hdr) break;
        pos += size;
      }
      if (moovStart == null || moovLen <= 0 || moovLen > maxMoov) return null;
      await raf.setPosition(moovStart);
      final moov = await raf.read(moovLen);
      return moov.length == moovLen ? moov : null;
    } finally {
      await raf.close();
    }
  } catch (_) {
    return null;
  }
}

/// 从视频文件读取 moov 子树并探测。文件不存在/损坏时返回空结果。
Future<VideoProbeResult> probeVideoFile(String path) async {
  final moov = await _readMoovBytes(path);
  if (moov == null) return const VideoProbeResult();
  return parseMoovAtoms(moov);
}

/// 按 sample 表提取指定格式的元数据轨字节（djmd / gpmd）。
///
/// 每个 chunk 对应一个 sample：从 stco/co64 取文件偏移，从 stsz 取长度，
/// 顺序拼接。只读 moov 与该轨数据，不解码音视频，不改动原文件。
Future<Uint8List?> extractTrackBytes(String path, {required String format}) async {
  final moov = await _readMoovBytes(path);
  if (moov == null) return null;
  final root = _Cursor(moov, 0, moov.length);
  while (true) {
    final atom = _nextAtom(root);
    if (atom == null) break;
    if (atom.type != 'trak') continue;
    var fmt = '';
    Uint8List? stcoBytes;
    Uint8List? co64Bytes;
    Uint8List? stszBytes;
    final c = _Cursor(moov, atom.body, atom.end);
    while (true) {
      final child = _nextAtom(c);
      if (child == null) break;
      if (child.type != 'mdia') continue;
      final mc = _Cursor(moov, child.body, child.end);
      while (true) {
        final m = _nextAtom(mc);
        if (m == null) break;
        if (m.type != 'minf') continue;
        final ic = _Cursor(moov, m.body, m.end);
        while (true) {
          final i = _nextAtom(ic);
          if (i == null) break;
          if (i.type != 'stbl') continue;
          final sc = _Cursor(moov, i.body, i.end);
          while (true) {
            final s = _nextAtom(sc);
            if (s == null) break;
            if (s.type == 'stsd' && s.body + 16 <= s.end) {
              fmt = _ascii(moov, s.body + 12, s.body + 16);
            } else if (s.type == 'stco' || s.type == 'co64' || s.type == 'stsz') {
              final bytes = Uint8List.view(
                moov.buffer,
                moov.offsetInBytes + s.body,
                s.end - s.body,
              );
              if (s.type == 'stco') stcoBytes = bytes;
              if (s.type == 'co64') co64Bytes = bytes;
              if (s.type == 'stsz') stszBytes = bytes;
            }
          }
        }
      }
    }
    if (fmt.toLowerCase() != format.toLowerCase() ||
        stszBytes == null ||
        (stcoBytes == null && co64Bytes == null)) {
      continue;
    }

    final sz = ByteData.sublistView(stszBytes);
    if (sz.lengthInBytes < 12) return null;
    final uniform = sz.getUint32(4);
    final count = sz.getUint32(8);
    final sizes = <int>[];
    if (uniform > 0) {
      for (var i = 0; i < count; i++) {
        sizes.add(uniform);
      }
    } else {
      if (sz.lengthInBytes < 12 + count * 4) return null;
      for (var i = 0; i < count; i++) {
        sizes.add(sz.getUint32(12 + i * 4));
      }
    }

    final offsets = <int>[];
    if (stcoBytes != null) {
      final cb = ByteData.sublistView(stcoBytes);
      if (cb.lengthInBytes < 8) return null;
      final n = cb.getUint32(4);
      if (cb.lengthInBytes < 8 + n * 4) return null;
      for (var i = 0; i < n; i++) {
        offsets.add(cb.getUint32(8 + i * 4));
      }
    } else {
      final cb = ByteData.sublistView(co64Bytes!);
      if (cb.lengthInBytes < 8) return null;
      final n = cb.getUint32(4);
      if (cb.lengthInBytes < 8 + n * 8) return null;
      for (var i = 0; i < n; i++) {
        offsets.add(
          cb.getUint32(8 + i * 8) * 0x100000000 + cb.getUint32(12 + i * 8),
        );
      }
    }

    final raf = await File(path).open();
    try {
      final out = BytesBuilder(copy: false);
      final n = offsets.length < sizes.length ? offsets.length : sizes.length;
      for (var i = 0; i < n; i++) {
        await raf.setPosition(offsets[i]);
        final b = await raf.read(sizes[i]);
        if (b.length != sizes[i]) break;
        out.add(b);
      }
      return out.takeBytes();
    } finally {
      await raf.close();
    }
  }
  return null;
}
