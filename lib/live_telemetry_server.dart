/// 赛道录制实时数据端口（工程师联调 / 自用调试）。
///
/// 目标：赛道模式录制时，把手机上的实时数据（GPS、IMU、圈速、OBD 等）
/// 通过局域网推给工程师的电脑，供实时分析。工程师不改 App、不装插件，
/// 浏览器打开 `http://手机IP:端口/` 就是一整套遥测台（assets/engineer），
/// 也可以直接连 WebSocket 自己接数据。
///
/// 为什么用 dart:io 的 HttpServer + WebSocket，而不是引第三方库：
/// 项目 pubspec 目前零第三方依赖，局域网调试端口不应该为了它引入需要
/// 联网拉取的包；`HttpServer` + `WebSocketTransformer.upgrade` 是 SDK
/// 自带能力，Android / iOS 都能用，代码量也最小。
///
/// 工程师端页面放在 `assets/engineer/`（index.html / style.css / app.js），
/// 由本服务从 asset bundle 读出后按路径提供，页面本身不联网、无 CDN 依赖。
/// 如果 asset 缺失（例如没重新构建安装包），回落到内置精简页，
/// 数据流 /ws 仍然可用。
///
/// 数据推入口（由 main.dart 在数据入口处调用，不经过 UI 的 100ms 节流）：
/// - [pushFix]：每个定位点（手机 GPS 或外接 GPS，全速，最高 25Hz）；
/// - [pushImu]：每个传感器事件（默认降采样到 50Hz，客户端可用
///   `{"cmd":"imu","hz":100}` 提频，上限 200Hz）；
/// - [pushLap]：每完成一圈（含停留不计圈、进站 / 出站圈）；
/// - [pushSector]：每完成一个分段（含本段用时 / 最佳段用时 / delta）；
/// - [pushSession]：录制开始 / 暂停 / 恢复 / 结束 / 开始计时；
/// - 连接时补发 `laps` 帧：已完成的圈速摘要（含分段），工程师中途
///   接入也能立刻看到圈速榜与趋势（这些圈没有逐点轨迹，无法叠加曲线）；
/// - 1Hz `state` 帧：录制状态、当前圈、最佳圈、分段、预测圈、稳定性、
///   OBD（转速 / 油门 / 水温）、下一计时线距离心跳。
///
/// 协议版本 v2：在 v1 基础上只做字段增补（GPS 精度 / 气压 / 分段 /
/// OBD / 稳定性），旧客户端忽略新字段即可。
///
/// 访问鉴权（默认开启，且随每次录制轮换）：
/// - 每次 `start()` 生成一个 12 位配对码（去掉 0/O/1/I 等易混字符），
///   录制结束即清空；旧链接在新一轮录制里立即失效。
/// - `/`、`/ws`、`/health` 必须携带配对码：URL 参数 `?k=XXXX-XXXX-XXXX`
///   （浏览器官网链接用这个），或请求头 `X-Telemetry-Key` /
///   `Authorization: Bearer ...`（脚本用）。
/// - `/app.js`、`/style.css`、`/favicon.ico` 只是前端静态资源、不含任何
///   车辆数据，保持公开，这样页面才能在未授权时正常加载并提示。
/// - 同一 IP 60 秒内连续 8 次错误直接锁 30 秒（429），避免局域网内
///   暴力猜码；成功鉴权即清除计数。
/// - 不再返回 `Access-Control-Allow-Origin: *`：查看页与数据同源，
///   跨站页面拿不到数据；同时页面加 `Referrer-Policy: no-referrer`，
///   避免 URL 里的配对码通过 Referer 泄漏。
///
/// 配对码通过 [pairingCode] / [viewerUrl] / [wsUrl] 暴露给 App UI；
/// 注意：main.dart 里的「数据端口」弹窗目前仍拼接裸 URL，需要改成
/// 使用这三个 getter（本次只允许改本文件与 assets/engineer）。
///
/// 性能与安全边界（用户明确要求不许接入后全局卡顿）：
/// - 没有任何客户端时，所有 push 方法第一行就 return，不做 JSON 编码、
///   不分配 Map，对录制链路零开销；
/// - 所有网络写入都在 try/catch 里，异常只记到 [lastError]，绝不向上抛、
///   绝不影响定位 / 计时 / 存储；
/// - 只监听 IPv4 任意地址，但所有读数据的路径都要配对码；无鉴权的
///   只是页面壳本身，属于自用调试工具。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'models.dart';
import 'recorder.dart';
import 'track_timing.dart';

/// 单个来源 IP 的鉴权失败计数（防暴力猜码）。
class _AuthThrottle {
  int fails = 0;
  int windowStartMs = 0;
  int blockedUntilMs = 0;
}

class LiveTelemetryServer extends ChangeNotifier {
  /// 协议版本：帧结构有破坏性改动时 +1，工程师端按此判断。
  /// v2：增补 GPS 精度 / 气压 / 分段实时数据 / OBD / 圈速稳定性。
  static const int protocolVersion = 2;

  /// 默认端口：8765（避开常见 8080 / 8000）。
  static const int defaultPort = 8765;

  /// IMU 默认输出上限：50Hz。GPS 全速透传（外接硬件最高 25Hz）。
  static const int defaultImuHz = 50;

  HttpServer? _server;
  final Set<WebSocket> _clients = {};
  Timer? _stateTimer;
  Recorder? _rec;
  /// 录制计时器（`LapTimer` 是首个定位点到达后才异步建成的，由 main 在
  /// `_drainLapTimer` 建成 / 重置时同步过来）。
  LapTimer? timer;

  bool _running = false;
  bool _disposed = false;
  int _port = defaultPort;
  String _trackName = '';
  String? _lastError;
  List<String> _addresses = const [];

  /// 工程师端页面资源（首次启动端口时从 asset bundle 读入，之后常驻）。
  /// 读取失败不回落到旧内联页以外的地方：`_fallbackHtml` 保底可看。
  String? _viewerHtml;
  String? _viewerCss;
  String? _viewerJs;
  bool _assetsTried = false;

  static const String _assetHtml = 'assets/engineer/index.html';
  static const String _assetCss = 'assets/engineer/style.css';
  static const String _assetJs = 'assets/engineer/app.js';

  /// 本次录制的访问密钥（12 位，去掉 0/O/1/I 等易混字符）。
  /// 每次 [start] 重新生成，[stop] 清空，旧链接立即失效。
  String _token = '';

  /// 每 IP 鉴权失败计数（防局域网暴力猜码）。
  final Map<String, _AuthThrottle> _authThrottle = {};

  static const String _tokenAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  static final Random _secureRandom = Random.secure();

  int _sessionStartMs = 0;

  /// 已发过的定位点：同一轨迹点被手机定位回调与外接回调重复触发时不重发。
  TrackPoint? _lastSentPoint;
  int _lastImuMs = 0;
  int _imuMinIntervalMs = 1000 ~/ defaultImuHz;

  bool get isRunning => _running;

  /// 实际监听端口（未启动时为上次设置值）。
  int get port => _port;

  /// 已连接的工程师客户端数量。
  int get clientCount => _clients.length;

  /// 最近一次启动 / 运行错误（原生文字，未包装成“请重试”这类空话）。
  String? get lastError => _lastError;

  /// 手机当前的局域网 IPv4 地址（首选 192.168 / 10 / 172 私有网段）。
  List<String> get addresses => List.unmodifiable(_addresses);

  /// 本次录制的配对码，格式 `XXXX-XXXX-XXXX`；端口未启动时为空串。
  /// App UI 应展示它（或直接展示 [viewerUrl]），工程师输入 / 打开后
  /// 才能访问 `/`、`/ws`、`/health`。
  String get pairingCode {
    if (_token.isEmpty) return '';
    return '${_token.substring(0, 4)}-${_token.substring(4, 8)}-${_token.substring(8)}';
  }

  /// 浏览器查看页地址（已带配对码；拿不到地址时给占位，不编造 IP）。
  String get viewerUrl {
    final host = _addresses.isEmpty ? '<手机IP>' : _addresses.first;
    final key = _token.isEmpty ? '' : '?k=$_token';
    return 'http://$host:$_port/$key';
  }

  /// WebSocket 地址（已带配对码，工程师自行接数据时用）。
  String get wsUrl {
    final host = _addresses.isEmpty ? '<手机IP>' : _addresses.first;
    final key = _token.isEmpty ? '' : '?k=$_token';
    return 'ws://$host:$_port/ws$key';
  }

  /// 启动端口。成功返回 true；端口被占用等失败返回 false，原因见
  /// [lastError]。重复调用会先停掉旧服务（换端口 / 重启用）。
  Future<bool> start({
    required Recorder rec,
    required int port,
    String trackName = '',
  }) async {
    await stop();
    _rec = rec;
    _trackName = trackName;
    _port = port;
    // 每轮录制一个新的配对码；旧链接 / 旧脚本的 key 立即作废。
    _token = _newToken();
    _authThrottle.clear();
    _lastSentPoint = null;
    _lastImuMs = 0;
    if (!_assetsTried) {
      _assetsTried = true;
      await _ensureViewerAssets();
    }
    try {
      final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
      _server = server;
      // 请求处理全部 fire-and-forget：单个慢客户端不会阻塞接收循环。
      server.listen(
        (req) => unawaited(_handleRequest(req)),
        onError: (Object e) {
          _lastError = '$e';
          _notify();
        },
        cancelOnError: false,
      );
      _addresses = await _localIpv4();
      // 会话起点用录制起点（工程师按录制时间轴对齐）；未开录时取当前。
      _sessionStartMs = rec.startMs > 0
          ? rec.startMs
          : DateTime.now().millisecondsSinceEpoch;
      _running = true;
      _lastError = null;
      _stateTimer?.cancel();
      _stateTimer = Timer.periodic(const Duration(seconds: 1), (_) => _emitState());
      _notify();
      return true;
    } catch (e) {
      // 端口占用 / 无网络权限等：只返回失败，不影响录制继续。
      _lastError = e is SocketException ? (e.osError?.message ?? e.message) : '$e';
      _server = null;
      _running = false;
      _notify();
      return false;
    }
  }

  /// 停止端口并断开所有客户端。录制结束必须调用，不留后台监听。
  /// 客户端关闭不逐个 await：慢客户端不能拖住行程保存；
  /// HTTP 服务端本身用 force 关，最多等 800ms。
  Future<void> stop() async {
    _stateTimer?.cancel();
    _stateTimer = null;
    for (final ws in List<WebSocket>.from(_clients)) {
      try {
        unawaited(ws.close(WebSocketStatus.normalClosure, 'server stopped'));
      } catch (_) {}
    }
    _clients.clear();
    final server = _server;
    _server = null;
    if (server != null) {
      try {
        await server.close(force: true).timeout(const Duration(milliseconds: 800));
      } catch (_) {}
    }
    _running = false;
    _rec = null;
    timer = null;
    _token = '';
    _authThrottle.clear();
    _lastSentPoint = null;
    _lastImuMs = 0;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _stateTimer?.cancel();
    _stateTimer = null;
    for (final ws in _clients) {
      try {
        ws.close(WebSocketStatus.goingAway, 'app closed');
      } catch (_) {}
    }
    _clients.clear();
    try {
      _server?.close(force: true);
    } catch (_) {}
    _server = null;
    _running = false;
    super.dispose();
  }

  /// 推送一个定位点。同一 `TrackPoint` 只发一次（手机与外接回调
  /// 可能同时到达）；暂停时没有新点，靠 1Hz `state` 帧维持连接。
  void pushFix(Recorder rec, {LapTimer? timer, int? wallMs}) {
    if (!_running || _clients.isEmpty) return;
    final now = wallMs ?? DateTime.now().millisecondsSinceEpoch;
    TrackPoint? pt;
    if (rec.points.isNotEmpty) {
      final last = rec.points.last;
      if ((now - last.timeMs).abs() <= 3000) pt = last;
    }
    if (pt != null && identical(pt, _lastSentPoint)) return;
    _lastSentPoint = pt;
    final fixMs = pt?.timeMs ?? now;
    final lap = timer ?? this.timer;
    _broadcast({
      'type': 'gps',
      't': fixMs,
      'wall': now,
      'lat': rec.curLat,
      'lon': rec.curLon,
      'alt': pt?.alt ?? 0,
      'altOK': pt?.altValid ?? false,
      'spd': rec.curSpeed,
      'brg': rec.curHeading,
      'hAcc': rec.curHAcc,
      'sats': pt?.satCount,
      'src': pt?.provider ?? '',
      'lg': rec.curLongG,
      'tg': rec.curLatG,
      'vg': rec.curVertG,
      'pitch': rec.pitchDeg,
      'roll': rec.rollDeg,
      'lean': rec.leanDeg,
      'gx': rec.curGyroX,
      'gy': rec.curGyroY,
      'gz': rec.curGyroZ,
      'el': rec.elapsedMs,
      'rec': rec.state.name,
      'cal': rec.calibrated,
      'lap': lap?.currentLapNumber ?? 0,
      'lapMs': lap?.currentLapMs,
      'delta': lap?.currentDeltaMs,
      'best': lap?.bestLap?.durationMs,
      'pit': lap?.inPit ?? false,
      'est': pt?.estimated ?? false,
      // ---- v2 增补：精度 / 气压 / 功率等 ----
      'dist': rec.distanceM,
      'vAcc': pt?.vAcc,
      'sAcc': pt?.speedAcc,
      'pdop': pt?.pdop,
      'vdop': pt?.vdop,
      'snr': pt?.snrAvg,
      'fixQ': pt?.fixQuality,
      'press': (pt != null && pt.pressureHpa > 0) ? pt.pressureHpa : null,
      'cad': rec.cadenceRpm,
      'hr': rec.heartRate,
      'pw': rec.powerW,
      'pwEst': rec.powerEstimated,
      'secEl': lap?.currentSectorElapsedMs,
    });
  }

  /// 推送一帧原始 IMU（按 [defaultImuHz] 降采样；客户端可提频）。
  /// 原始字段来自 [Recorder.onSensor] 收到的事件，G 值取 Recorder 的
  /// 实时 / 平滑结果，不在这里另算一套。
  void pushImu(Recorder rec, Map<String, dynamic> e) {
    if (!_running || _clients.isEmpty) return;
    final t = (e['timeMs'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch;
    if (_lastImuMs != 0 && t - _lastImuMs < _imuMinIntervalMs) return;
    _lastImuMs = t;
    final rv = e['rv'];
    _broadcast({
      'type': 'imu',
      't': t,
      'ax': e['ax'],
      'ay': e['ay'],
      'az': e['az'],
      'rax': e['rax'],
      'ray': e['ray'],
      'raz': e['raz'],
      'gx': e['gx'],
      'gy': e['gy'],
      'gz': e['gz'],
      'rv': rv is List ? rv.toList(growable: false) : null,
      'press': e['pressure'],
      'lg': rec.curLongG,
      'tg': rec.curLatG,
      'vg': rec.curVertG,
      'sLg': rec.smoothLong,
      'sTg': rec.smoothLat,
      'pitch': rec.pitchDeg,
      'roll': rec.rollDeg,
      'lean': rec.leanDeg,
      'cal': rec.calibrated,
    });
  }

  /// 推送一圈结果。[isBest] 为“是否本节新的最快圈”（调用方按
  /// `bestLap` 比较后传入，本类不自己判定）。
  void pushLap(Lap lap, {required bool isBest, int? bestMs}) {
    if (!_running || _clients.isEmpty) return;
    _broadcast({
      'type': 'lap',
      'n': lap.number,
      's': lap.startMs,
      'e': lap.endMs,
      'ms': lap.durationMs,
      'paused': lap.pausedMs,
      'dwell': lap.dwellNotCounted,
      'kind': lap.kind.name,
      'sec': lap.sectorsMs,
      'counted': lap.counted,
      'best': isBest,
      'bestMs': bestMs,
    });
  }

  /// 推送一个分段完成：第 [index] 段（0 起，对应 S1）相对本节最佳圈
  /// 同段的 delta（ms，负 = 更快；null = 无可比参照圈，不编数）。
  /// 同时带上本段用时与最佳圈同段用时，工程师端不需要自己再推算。
  void pushSector({required int index, required int? deltaMs, int? bestMs}) {
    if (!_running || _clients.isEmpty) return;
    final done = timer?.currentCompletedSectorsMs ?? const <int>[];
    final bestSec = timer?.bestLap?.sectorsMs ?? const <int>[];
    _broadcast({
      'type': 'sector',
      'i': index,
      'lap': timer?.currentLapNumber ?? 0,
      'ms': index < done.length ? done[index] : null,
      'bestMs': index < bestSec.length ? bestSec[index] : null,
      'delta': deltaMs,
      'best': bestMs,
      't': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// 推送录制会话事件：`start` / `pause` / `resume` / `stop` /
  /// `timing_started`（第一次过起终点线，开始计第 1 圈）。
  void pushSession(String ev) {
    if (!_running || _clients.isEmpty) return;
    _broadcast({
      'type': 'session',
      'ev': ev,
      't': DateTime.now().millisecondsSinceEpoch,
      'startMs': _sessionStartMs,
      'track': _trackName,
      'port': _port,
    });
  }

  // ---------- 内部 ----------

  void _emitState() {
    if (!_running || _clients.isEmpty) return;
    final rec = _rec;
    if (rec == null) return;
    final lap = timer;
    final pt = rec.points.isNotEmpty ? rec.points.last : null;
    final stab = lap?.stability;
    final obd = _latestObd(rec);
    _broadcast({
      'type': 'state',
      't': DateTime.now().millisecondsSinceEpoch,
      'rec': rec.state.name,
      'el': rec.elapsedMs,
      'dist': rec.distanceM,
      'lat': rec.curLat,
      'lon': rec.curLon,
      'hAcc': rec.curHAcc,
      'vAcc': pt?.vAcc,
      'sAcc': pt?.speedAcc,
      'sats': pt?.satCount,
      'pdop': pt?.pdop,
      'vdop': pt?.vdop,
      'snr': pt?.snrAvg,
      'fixQ': pt?.fixQuality,
      'press': (pt != null && pt.pressureHpa > 0) ? pt.pressureHpa : null,
      'lap': lap?.currentLapNumber ?? 0,
      'lapMs': lap?.currentLapMs,
      'secEl': lap?.currentSectorElapsedMs,
      'sectors': lap?.currentCompletedSectorsMs,
      'secDeltas': lap?.currentSectorDeltasVsBest,
      'pred': lap?.predictedLapMsVsBest,
      'delta': lap?.currentDeltaMs,
      'best': lap?.bestLap?.durationMs,
      'nextM': lap?.nextLineDistanceM,
      'paused': (lap?.isPaused ?? false) || rec.state == RecState.paused,
      'pausedMs': rec.pausedTotalMs,
      'pit': lap?.inPit ?? false,
      'pitMs': lap?.pitStopMs,
      'stability': stab == null
          ? null
          : {
              'n': stab.count,
              'meanMs': stab.meanMs,
              'stdDev': stab.stdDevMs,
              'rangeMs': stab.rangeMs,
            },
      'obd': obd,
      'clients': _clients.length,
      'cal': rec.calibrated,
      'peakLg': rec.tripPeakLong,
      'peakTg': rec.tripPeakLat,
    });
  }

  /// 最近一条 OBD 采样（录制中 Recorder 每秒存一条）；超过 5 秒视为
  /// 已掉线，返回 null，不在工程师端显示过期数据。
  Map<String, dynamic>? _latestObd(Recorder rec) {
    if (rec.obdSamples.isEmpty) return null;
    final s = rec.obdSamples.last;
    final t = (s['t'] as num?)?.toInt() ?? 0;
    if (DateTime.now().millisecondsSinceEpoch - t > 5000) return null;
    return {
      'v': s['vKmh'],
      'rpm': s['rpm'],
      'thr': s['thr'],
      'cool': s['cool'],
    };
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      final path = req.uri.path;

      // 静态资源不含任何车辆数据，保持公开：页面壳自身要能加载。
      if (path == '/app.js' || path == '/style.css' || path == '/favicon.ico') {
        if (path == '/favicon.ico') {
          req.response.statusCode = HttpStatus.noContent;
          await req.response.close();
        } else if (path == '/app.js') {
          await _sendText(
              req.response, _viewerJs, 'application/javascript', '');
        } else {
          await _sendText(req.response, _viewerCss, 'text/css', '');
        }
        return;
      }

      // 除静态资源外，/、/ws、/health 与未知路径全部要求配对码。
      final ip = req.connectionInfo?.remoteAddress.address ?? 'unknown';
      if (_isAuthBlocked(ip)) {
        await _deny(req.response, HttpStatus.tooManyRequests,
            '配对码错误次数过多，请 30 秒后再试', retryAfterSec: 30);
        return;
      }
      if (!_isAuthorized(req)) {
        _noteAuthFailure(ip);
        await _deny(
            req.response,
            HttpStatus.unauthorized,
            '需要配对码：请使用手机端「数据端口」里的完整访问链接（?k=...），'
            '或在请求头带 X-Telemetry-Key。');
        return;
      }
      _authThrottle.remove(ip);

      if (path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        _clients.add(ws);
        _sendTo(ws, {
          'type': 'hello',
          'v': protocolVersion,
          'app': 'drive_track',
          'track': _trackName,
          'port': _port,
          'imuHz': (1000 / _imuMinIntervalMs).round(),
          'imuMaxHz': 200,
          'clients': _clients.length,
          't': DateTime.now().millisecondsSinceEpoch,
          'startMs': _sessionStartMs,
        });
        ws.listen(
          (msg) => _onClientMessage(ws, msg),
          onDone: () {
            _clients.remove(ws);
            _notify();
          },
          onError: (_) {
            _clients.remove(ws);
            _notify();
          },
          cancelOnError: true,
        );
        _sendLapHistory(ws);
        _notify();
        return;
      }
      if (path == '/health') {
        _json(req.response, {
          'ok': true,
          'app': 'drive_track',
          'v': protocolVersion,
          'port': _port,
          'clients': _clients.length,
          'track': _trackName,
          'addresses': _addresses,
          'imuHz': (1000 / _imuMinIntervalMs).round(),
        });
        return;
      }
      if (path == '/' || path == '/index.html') {
        await _sendText(req.response, _viewerHtml, 'text/html', _fallbackHtml);
        return;
      }
      req.response.statusCode = HttpStatus.notFound;
      req.response.headers.contentType =
          ContentType('text', 'plain', charset: 'utf-8');
      req.response.headers.set('X-Content-Type-Options', 'nosniff');
      req.response.write('404：可用路径 /、/ws、/health（均需配对码）');
      await req.response.close();
    } catch (_) {
      // 客户端提前断开等：不向上抛、不影响录制。
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  /// 生成 12 位配对码（每次 [start] 新生成，[stop] 清空）。
  static String _newToken() {
    final sb = StringBuffer();
    for (var i = 0; i < 12; i++) {
      sb.write(_tokenAlphabet[_secureRandom.nextInt(_tokenAlphabet.length)]);
    }
    return sb.toString();
  }

  /// 归一化用户输入的 key：去掉分隔符 / 大小写差异，只留 A-Z0-9。
  static String _normalizeKey(String raw) =>
      raw.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '');

  /// 常量时间比较，避免按字符提前返回泄漏前缀信息。
  static bool _sameKey(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// 取出请求携带的 key：优先 URL 参数（浏览器链接），其次请求头（脚本）。
  String _presentedKey(HttpRequest req) {
    for (final name in const ['k', 'key', 'code', 'token']) {
      final v = req.uri.queryParameters[name];
      if (v != null && v.trim().isNotEmpty) return _normalizeKey(v);
    }
    final h = req.headers.value('x-telemetry-key');
    if (h != null && h.trim().isNotEmpty) return _normalizeKey(h);
    final auth = req.headers.value(HttpHeaders.authorizationHeader);
    if (auth != null && auth.toLowerCase().startsWith('bearer ')) {
      return _normalizeKey(auth.substring(7));
    }
    return '';
  }

  bool _isAuthorized(HttpRequest req) {
    if (_token.isEmpty) return false;
    final presented = _presentedKey(req);
    return presented.isNotEmpty && _sameKey(presented, _token);
  }

  /// 该 IP 是否因连续猜码被临时锁住（60 秒窗口 8 次失败 → 锁 30 秒）。
  bool _isAuthBlocked(String ip) {
    final b = _authThrottle[ip];
    if (b == null) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (b.blockedUntilMs > now) return true;
    if (b.windowStartMs > 0 && now - b.windowStartMs > 60000) {
      _authThrottle.remove(ip);
    }
    return false;
  }

  void _noteAuthFailure(String ip) {
    final now = DateTime.now().millisecondsSinceEpoch;
    var b = _authThrottle[ip];
    if (b == null || now - b.windowStartMs > 60000) {
      b = _AuthThrottle()..windowStartMs = now;
      _authThrottle[ip] = b;
    }
    b.fails++;
    if (b.fails >= 8) {
      b.blockedUntilMs = now + 30000;
      b.fails = 0;
      b.windowStartMs = now;
    }
    // 极端情况下（大量伪造来源）避免 Map 无限增长。
    if (_authThrottle.length > 64) {
      _authThrottle.removeWhere(
          (_, v) => v.blockedUntilMs <= now && now - v.windowStartMs > 60000);
    }
  }

  /// 统一的拒绝响应：纯文本、不缓存，可选 Retry-After。
  Future<void> _deny(HttpResponse res, int status, String message,
      {int? retryAfterSec}) async {
    res.statusCode = status;
    res.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
    res.headers.set('Cache-Control', 'no-store');
    res.headers.set('X-Content-Type-Options', 'nosniff');
    if (retryAfterSec != null) {
      res.headers.set('Retry-After', '$retryAfterSec');
    }
    res.write(message);
    await res.close();
  }

  void _onClientMessage(WebSocket ws, dynamic msg) {
    if (msg is! String) return;
    try {
      final j = jsonDecode(msg);
      if (j is! Map) return;
      switch (j['cmd']) {
        case 'imu': {
          // 提频 / 降频：hz 取 1~200，换算成最小间隔。
          final hz = (j['hz'] as num?)?.toDouble();
          if (hz != null && hz > 0) {
            final clamped = hz.clamp(1, 200).toDouble();
            _imuMinIntervalMs =
                ((1000 / clamped).round()).clamp(5, 1000).toInt();
            _sendTo(ws, {
              'type': 'ack',
              'cmd': 'imu',
              'hz': (1000 / _imuMinIntervalMs).round(),
            });
          }
          break;
        }
        case 'ping':
          _sendTo(ws,
              {'type': 'pong', 't': DateTime.now().millisecondsSinceEpoch});
          break;
      }
    } catch (_) {
      // 非法 JSON 直接忽略，不断开、不报错。
    }
  }

  void _json(HttpResponse res, Map<String, dynamic> body) {
    res.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
    res.headers.set('Cache-Control', 'no-store');
    // 不返回 Access-Control-Allow-Origin：查看页同源，跨站页面拿不到数据。
    res.headers.set('X-Content-Type-Options', 'nosniff');
    res.write(jsonEncode(body));
    unawaited(res.close());
  }

  void _broadcast(Map<String, dynamic> frame) {
    if (_clients.isEmpty) return;
    String text;
    try {
      text = jsonEncode(frame);
    } catch (_) {
      return; // 极端情况下有不可序列化字段：丢这一帧，不断流。
    }
    for (final ws in List<WebSocket>.from(_clients)) {
      if (ws.readyState != WebSocket.open) {
        _clients.remove(ws);
        continue;
      }
      try {
        ws.add(text);
      } catch (_) {
        _clients.remove(ws);
      }
    }
  }

  void _sendTo(WebSocket ws, Map<String, dynamic> frame) {
    if (ws.readyState != WebSocket.open) return;
    try {
      ws.add(jsonEncode(frame));
    } catch (_) {}
  }

  /// 新客户端接入时补发已完成圈速摘要，避免“中途连上看不到前几圈”。
  void _sendLapHistory(WebSocket ws) {
    final laps = timer?.laps;
    if (laps == null || laps.isEmpty) return;
    _sendTo(ws, {
      'type': 'laps',
      'bestMs': timer?.bestLap?.durationMs,
      'laps': [
        for (final l in laps)
          {
            'n': l.number,
            's': l.startMs,
            'e': l.endMs,
            'ms': l.durationMs,
            'paused': l.pausedMs,
            'dwell': l.dwellNotCounted,
            'kind': l.kind.name,
            'counted': l.counted,
            'sec': l.sectorsMs,
          }
      ],
    });
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 读工程师端页面资源。asset 缺失时只记录错误，端口仍可用
  /// （首页回落到内置精简页，/ws 数据流不受影响）。
  Future<void> _ensureViewerAssets() async {
    try {
      final html = await rootBundle.loadString(_assetHtml);
      final css = await rootBundle.loadString(_assetCss);
      final js = await rootBundle.loadString(_assetJs);
      _viewerHtml = html;
      _viewerCss = css;
      _viewerJs = js;
    } catch (e) {
      _lastError = '工程师面板资源加载失败：$e';
    }
  }

  /// 输出文本资源。body 为 null 时用 fallback 兜底，避免白屏。
  Future<void> _sendText(
      HttpResponse res, String? body, String mime, String fallback) async {
    res.headers.contentType = ContentType.parse('$mime; charset=utf-8');
    res.headers.set('Cache-Control', 'no-store');
    res.headers.set('X-Content-Type-Options', 'nosniff');
    // 页面 URL 里带配对码，禁止通过 Referer 外泄。
    res.headers.set('Referrer-Policy', 'no-referrer');
    res.write(body ?? fallback);
    await res.close();
  }

  /// 本机 IPv4 地址，私有网段优先（VPN / 虚拟机地址排在后面）。
  static Future<List<String>> _localIpv4() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final out = <String>[];
      for (final i in ifaces) {
        for (final a in i.addresses) {
          if (!a.isLoopback) out.add(a.address);
        }
      }
      out.sort((a, b) => _rank(a).compareTo(_rank(b)));
      return out;
    } catch (_) {
      return const [];
    }
  }

  static int _rank(String ip) {
    if (ip.startsWith('192.168.')) return 0;
    if (ip.startsWith('10.')) return 1;
    if (ip.startsWith('172.')) return 2;
    return 3;
  }

  /// 内置兜底页：仅在 assets/engineer 未打进安装包时出现。
  /// 保留最小可用信息，真正的工程师遥测台在 assets/engineer/。
  static const String _fallbackHtml = r'''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>驰迹 · 实时数据</title>
<style>
:root{color-scheme:dark}
*{box-sizing:border-box}
body{margin:0;background:#0b0b0b;color:#fff;font-family:-apple-system,"Segoe UI","Microsoft YaHei",sans-serif}
header{display:flex;align-items:center;justify-content:space-between;padding:14px 18px;border-bottom:1px solid #222}
.brand{font-weight:800;font-size:16px;letter-spacing:.5px}
.brand span{color:#8a8a8a;font-weight:400;font-size:12px;margin-left:8px}
.conn{font-size:12px;padding:4px 10px;border-radius:999px;border:1px solid #333;color:#bbb}
.conn.ok{color:#22c55e;border-color:rgba(34,197,94,.5)}
.conn.bad{color:#e10600;border-color:rgba(225,6,0,.5)}
main{max-width:1080px;margin:0 auto;padding:18px}
.grid{display:grid;grid-template-columns:repeat(4,1fr);gap:10px}
.card{background:#141414;border:1px solid #242424;border-radius:12px;padding:12px 14px;min-height:78px;display:flex;flex-direction:column;justify-content:space-between}
.card label{font-size:11px;color:#8a8a8a;letter-spacing:.4px}
.card b{font-size:24px;font-weight:700;font-variant-numeric:tabular-nums}
.card b i{font-size:11px;color:#8a8a8a;font-style:normal;margin-left:4px}
.card.wide{grid-column:span 2}
.card.big b{font-size:40px}
.sec{margin-top:14px;background:#141414;border:1px solid #242424;border-radius:12px;padding:12px 14px}
.sec label{font-size:11px;color:#8a8a8a}
canvas{width:100%;height:150px;display:block}
ol{margin:8px 0 0;padding:0;list-style:none;display:flex;flex-direction:column;gap:6px}
li{display:flex;justify-content:space-between;font-size:13px;font-variant-numeric:tabular-nums;padding:6px 10px;border-radius:8px;background:#1a1a1a}
li.best{color:#22c55e}
li .k{color:#8a8a8a}
.hint{color:#6f6f6f;font-size:12px;line-height:1.7;margin-top:14px}
code{color:#ccc;background:#1a1a1a;padding:1px 6px;border-radius:5px}
@media(max-width:720px){.grid{grid-template-columns:repeat(2,1fr)}.card.wide{grid-column:span 2}}
</style>
</head>
<body>
<header>
  <div class="brand">驰迹 DriveTrack<span>实时数据端口</span></div>
  <div class="conn" id="conn">连接中…</div>
</header>
<main>
  <div class="grid">
    <div class="card wide big"><label>车速</label><div><b id="spd">--</b><i>km/h</i></div></div>
    <div class="card wide big"><label>当前圈</label><div><b id="lapMs">--:--.---</b></div></div>
    <div class="card"><label>圈号</label><b id="lap">--</b></div>
    <div class="card"><label>本节最佳</label><b id="best" style="font-size:18px">--</b></div>
    <div class="card"><label>Delta</label><b id="delta" style="font-size:18px">--</b></div>
    <div class="card"><label>纵向 / 横向 G</label><b id="g" style="font-size:18px">--</b></div>
    <div class="card"><label>压弯倾角</label><b id="lean" style="font-size:18px">--</b></div>
    <div class="card"><label>GPS 采样</label><b id="rate" style="font-size:18px">--</b></div>
    <div class="card"><label>卫星 / 精度</label><b id="sat" style="font-size:18px">--</b></div>
    <div class="card"><label>录制状态</label><b id="rec" style="font-size:18px">--</b></div>
    <div class="card"><label>赛道</label><b id="track" style="font-size:18px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">--</b></div>
  </div>
  <div class="sec"><label>车速 km/h · 最近 60 秒</label><canvas id="cv"></canvas></div>
  <div class="sec"><label>圈速</label><ol id="laps"><li><span class="k">等待过线…</span></li></ol></div>
  <p class="hint">WebSocket：<code id="wsurl">/ws</code>（JSON 行，帧类型 hello / gps / imu / lap / sector / session / state）。
  可用 <code>{"cmd":"imu","hz":100}</code> 提高 IMU 频率。手机与电脑需在同一 Wi-Fi。</p>
</main>
<script>
const $=id=>document.getElementById(id);
// 配对码由 App 生成的查看链接带在 ?k= 上；WS 握手同样要带它。
const key=(new URLSearchParams(location.search).get('k')||'').toUpperCase().replace(/[^A-Z0-9]/g,'');
const wsurl=(location.protocol==='https:'?'wss://':'ws://')+location.host+'/ws'+(key?'?k='+key:'');
$('wsurl').textContent=wsurl.replace(/k=[A-Z0-9]+/,'k=••••-••••');
const FIX_BUF=[]; const WINDOW=60000;
let rateN=0, rateT=0, rateVal=0;
function fmt(ms){if(ms==null||ms<0)return'--:--.---';const m=Math.floor(ms/60000),s=Math.floor(ms%60000/1000),x=Math.round(ms%1000);return m+':'+String(s).padStart(2,'0')+'.'+String(x).padStart(3,'0');}
function fmtD(ms){if(ms==null)return'--';return (ms<0?'-':'+')+fmt(Math.abs(ms));}
function setTxt(id,v){const e=$(id); if(e&&e.textContent!==v) e.textContent=v;}
function handle(f){
  if(f.type==='hello'){ setTxt('track', f.track||'--'); }
  else if(f.type==='gps'){
    setTxt('spd', (f.spd*3.6).toFixed(0));
    setTxt('lapMs', fmt(f.lapMs));
    setTxt('lap', f.lap>0?('第 '+f.lap+' 圈'):'发车圈');
    setTxt('best', fmt(f.best));
    setTxt('delta', fmtD(f.delta));
    setTxt('g', (f.lg>=0?'+':'')+f.lg.toFixed(2)+' / '+(f.tg>=0?'+':'')+f.tg.toFixed(2));
    setTxt('lean', f.lean.toFixed(0)+'°');
    setTxt('sat', (f.sats==null?'--':f.sats)+' / '+(f.hAcc>=999?'--':f.hAcc.toFixed(1)+'m'));
    setTxt('rec', f.rec==='recording'?'记录中':(f.rec==='paused'?'暂停':f.rec));
    const now=Date.now();
    FIX_BUF.push({t:now,v:f.spd*3.6});
    while(FIX_BUF.length&&now-FIX_BUF[0].t>WINDOW)FIX_BUF.shift();
    rateN++; if(now-rateT>=1000){rateVal=Math.round(rateN*1000/(now-rateT));rateN=0;rateT=now;setTxt('rate',rateVal+' Hz');}
  }
  else if(f.type==='state'){
    if(f.lapMs!=null)setTxt('lapMs',fmt(f.lapMs));
    setTxt('best',fmt(f.best)); setTxt('delta',fmtD(f.delta));
    if(f.rec==='paused'||f.paused)setTxt('rec','暂停');
  }
  else if(f.type==='lap'){
    const ol=$('laps');
    if(ol.firstElementChild&&ol.firstElementChild.querySelector('.k'))ol.innerHTML='';
    const li=document.createElement('li');
    li.className=f.best?'best':'';
    li.innerHTML='<span>第 '+f.n+' 圈'+(f.kind==='inLap'?' · 进站':(f.kind==='outLap'?' · 出站':''))+((f.dwell)?' · 不计':(f.best?' · 最快':''))+'</span><span>'+fmt(f.ms)+'</span>';
    ol.prepend(li);
    while(ol.children.length>12)ol.lastElementChild.remove();
  }
}
const cv=$('cv'), ctx=cv.getContext('2d');
function resize(){const r=cv.getBoundingClientRect(); cv.width=r.width*devicePixelRatio; cv.height=r.height*devicePixelRatio; ctx.setTransform(devicePixelRatio,0,0,devicePixelRatio,0,0);}
new ResizeObserver(resize).observe(cv); resize();
function draw(){
  const w=cv.clientWidth,h=cv.clientHeight;
  ctx.clearRect(0,0,w,h);
  ctx.strokeStyle='#242424';ctx.lineWidth=1;
  for(let i=1;i<4;i++){const y=h*i/4;ctx.beginPath();ctx.moveTo(0,y);ctx.lineTo(w,y);ctx.stroke();}
  if(FIX_BUF.length>1){
    const now=Date.now(); const maxV=Math.max(30,...FIX_BUF.map(p=>p.v));
    ctx.beginPath();
    FIX_BUF.forEach((p,i)=>{
      const x=w-(now-p.t)/WINDOW*w;
      const y=h-(p.v/Math.ceil(maxV/20)*20)*h;
      i?ctx.lineTo(x,y):ctx.moveTo(x,y);
    });
    ctx.strokeStyle='#e10600';ctx.lineWidth=2;ctx.stroke();
    ctx.lineTo(w,h);ctx.lineTo(0,h);ctx.closePath();
    ctx.fillStyle='rgba(225,6,0,.10)';ctx.fill();
  }
  requestAnimationFrame(draw);
}
requestAnimationFrame(draw);
function connect(){
  const ws=new WebSocket(wsurl);
  ws.onopen=()=>{ $('conn').textContent='已连接'; $('conn').className='conn ok'; };
  ws.onclose=()=>{ $('conn').textContent=key?'已断开，重连中…':'缺少配对码或已失效'; $('conn').className='conn bad'; if(key)setTimeout(connect,1500); };
  ws.onerror=()=>{ try{ws.close();}catch(e){} };
  ws.onmessage=ev=>{ let f; try{f=JSON.parse(ev.data);}catch(e){return;} handle(f); };
}
connect();
</script>
</body>
</html>
''';
}
