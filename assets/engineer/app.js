/* ============================================================
   DriveTrack · Engineer Telemetry Console
   纯原生 JS，无第三方依赖；数据来自手机端 /ws（JSON 行）。
   设计目标：F1 遥测台式的实时读数 + 可展开全量数据 + 圈速 A/B 对比 +
   趋势/折线/赛道图/G-G 图 + CSV 导出。
   ============================================================ */
'use strict';
(function () {
  // ---------- 基础工具 ----------
  const $ = (s) => document.querySelector(s);
  const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
  const num = (v) => (v === null || v === undefined || Number.isNaN(+v)) ? null : +v;
  const FONT = '"Bahnschrift SemiCondensed","Bahnschrift","DIN Alternate","Segoe UI",sans-serif';
  const MONO = '"JetBrains Mono","Cascadia Mono","SF Mono",Consolas,monospace';
  const C = {
    red: '#e10600', red2: '#ff3b30', cyan: '#25d7e6', purple: '#b558ff',
    green: '#2ee66b', yellow: '#ffd166', orange: '#ff7a1a', blue: '#4c8dff',
    txt: '#e9eef3', muted: '#7c8895', dim: '#4b5661', line: '#1e252c', panel: '#0d1013'
  };

  function fmtLap(ms) {
    if (ms === null || !isFinite(ms) || ms < 0) return '--:--.---';
    const m = Math.floor(ms / 60000);
    const s = Math.floor((ms % 60000) / 1000);
    const x = Math.floor(ms % 1000);
    return m + ':' + String(s).padStart(2, '0') + '.' + String(x).padStart(3, '0');
  }
  function fmtDelta(ms) {
    if (ms === null || !isFinite(ms)) return '--';
    const a = Math.abs(ms);
    let body;
    if (a < 60000) body = (a / 1000).toFixed(3);
    else body = Math.floor(a / 60000) + ':' + ((a % 60000) / 1000).toFixed(3).padStart(6, '0');
    return (ms < 0 ? '−' : '+') + body;
  }
  function fmtSec(ms) {
    if (ms === null || !isFinite(ms)) return '--.---';
    return (ms / 1000).toFixed(3);
  }
  function fmtClock(ms) {
    if (ms === null || !isFinite(ms) || ms < 0) return '00:00';
    const t = Math.floor(ms / 1000);
    const h = Math.floor(t / 3600), m = Math.floor((t % 3600) / 60), s = t % 60;
    return h > 0
      ? h + ':' + String(m).padStart(2, '0') + ':' + String(s).padStart(2, '0')
      : String(m).padStart(2, '0') + ':' + String(s).padStart(2, '0');
  }
  function fmt1(v, d = 1) {
    return (v === null || !isFinite(v)) ? '--' : (+v).toFixed(d);
  }
  function setText(id, v) {
    const e = document.getElementById(id);
    if (e && e.textContent !== v) e.textContent = v;
  }
  function haversine(lat1, lon1, lat2, lon2) {
    const R = 6371000, p = Math.PI / 180;
    const dLat = (lat2 - lat1) * p, dLon = (lon2 - lon1) * p;
    const a = Math.sin(dLat / 2) ** 2 + Math.cos(lat1 * p) * Math.cos(lat2 * p) * Math.sin(dLon / 2) ** 2;
    return 2 * R * Math.asin(Math.min(1, Math.sqrt(a)));
  }

  // ---------- 全局状态 ----------
  const ST = {
    conn: false, frozen: false, frozenAt: 0,
    hello: null, sessionStart: 0, track: '未命名赛道',
    rec: {
      lat: 0, lon: 0, alt: 0, spd: 0, brg: 0, hAcc: null, vAcc: null, sAcc: null,
      sats: null, pdop: null, vdop: null, snr: null, fixQ: null, press: null,
      cad: null, hr: null, pw: null, pwEst: false, dist: 0, el: 0,
      lap: 0, lapMs: null, delta: null, best: null, nextM: null,
      rec: '', paused: false, pit: false
    },
    imu: { ax: 0, ay: 0, az: 0, gx: 0, gy: 0, gz: 0, rv: null, press: null, pitch: 0, roll: 0, lean: 0 },
    obd: { v: null, rpm: null, thr: null, cool: null },
    state: {},
    live: [],                 // 25Hz 统一帧 {t,spd,lg,tg,vg,lean,alt,rpm,thr,cool}
    laps: [],                 // 完成圈（升序）
    lapSeen: new Map(),       // lap -> samples[]
    lapStats: new Map(),      // lap -> {max,sum,n,dist}
    curLap: 0, curLapDist: 0,
    lastFix: null,            // {lap, wall, lat, lon, d}
    path: [],                 // 全 session 轨迹 {lat,lon,spd}
    sf: null,                 // 起终点 {lat,lon,brg}
    gg: [],                   // 最近 G 点 {tg,lg,spd}
    sectors: [],              // 当前圈已完成分段 [{i,ms,bestMs,delta}]
    secLiveEl: null, secLiveIndex: 0,
    events: [],
    gpsHz: 0, fixN: 0, fixT: 0, imuN: 0, imuT: 0, imuHzAct: 0,
    hover: null,
    selA: 'cur', selB: 'best',
    channels: new Set(['spd', 'lg']),
    windowMs: 60000, xMode: 'time',
    frozenRenderAt: 0
  };

  // ---------- 通道定义 ----------
  const CHANNELS = [
    { k: 'spd', name: '车速', unit: 'km/h', color: C.red, get: (r) => r.spd * 3.6 },
    { k: 'lg', name: '纵向G', unit: 'g', color: C.cyan, get: (r) => r.lg },
    { k: 'tg', name: '横向G', unit: 'g', color: C.purple, get: (r) => r.tg },
    { k: 'vg', name: '垂直G', unit: 'g', color: '#5b6b7a', get: (r) => r.vg },
    { k: 'lean', name: '倾角', unit: '°', color: C.yellow, get: (r) => r.lean },
    { k: 'alt', name: '海拔', unit: 'm', color: C.green, get: (r) => r.alt },
    { k: 'rpm', name: '转速', unit: 'rpm', color: C.orange, slow: true, get: () => ST.obd.rpm },
    { k: 'thr', name: '油门', unit: '%', color: '#00e0b8', slow: true, get: () => ST.obd.thr },
    { k: 'cool', name: '水温', unit: '°C', color: '#ff4d6d', slow: true, get: () => ST.obd.cool }
  ];
  const CH_BY_KEY = Object.fromEntries(CHANNELS.map((c) => [c.k, c]));

  // ---------- 画布工具 ----------
  function prep(canvas) {
    const dpr = window.devicePixelRatio || 1;
    const w = Math.max(60, canvas.clientWidth || 300);
    const h = Math.max(40, canvas.clientHeight || 160);
    if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(h * dpr)) {
      canvas.width = Math.round(w * dpr);
      canvas.height = Math.round(h * dpr);
    }
    const ctx = canvas.getContext('2d');
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);
    return { ctx, w, h };
  }
  function label(ctx, str, x, y, o = {}) {
    ctx.save();
    ctx.font = (o.weight || 400) + ' ' + (o.size || 10) + 'px ' + (o.mono ? MONO : FONT);
    ctx.fillStyle = o.color || C.muted;
    ctx.textAlign = o.align || 'left';
    ctx.textBaseline = o.baseline || 'middle';
    ctx.fillText(str, x, y);
    ctx.restore();
  }
  function hline(ctx, x1, x2, y, color, dash) {
    ctx.save();
    ctx.strokeStyle = color; ctx.lineWidth = 1;
    if (dash) ctx.setLineDash(dash);
    ctx.beginPath(); ctx.moveTo(x1, y); ctx.lineTo(x2, y); ctx.stroke();
    ctx.restore();
  }
  function roundRect(ctx, x, y, w, h, r) {
    const rr = Math.min(r, w / 2, h / 2);
    ctx.beginPath();
    ctx.moveTo(x + rr, y);
    ctx.arcTo(x + w, y, x + w, y + h, rr);
    ctx.arcTo(x + w, y + h, x, y + h, rr);
    ctx.arcTo(x, y + h, x, y, rr);
    ctx.arcTo(x, y, x + w, y, rr);
    ctx.closePath();
  }

  // ---------- 连接 ----------
  // 鉴权：页面壳与 /app.js、/style.css 是公开的，但 /、/ws、/health 都要配对码。
  // 配对码由 App「数据端口」给出，链接形如 http://手机IP:8765/?k=ABCD-EFGH-JKLM；
  // 这里从 URL 读出后，WS 握手与健康检查都带上它。
  const KEY = (function () {
    const q = new URLSearchParams(location.search);
    const raw = q.get('k') || q.get('key') || q.get('code') || q.get('token') || '';
    return raw.toUpperCase().replace(/[^A-Z0-9]/g, '');
  })();
  const KEY_QS = KEY ? ('?k=' + encodeURIComponent(KEY)) : '';
  const WS_URL = (location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/ws' + KEY_QS;
  const MASKED_KEY = KEY ? (KEY.slice(0, 4) + '-••••-••••') : '缺失';
  let ws = null;
  let reconnectTimer = 0;
  let authDenied = false;   // 配对码被拒后停止自动重连，避免把本机 IP 刷进限流

  function showAuth(title, msg) {
    const bar = $('#authBar');
    if (bar) bar.hidden = false;
    setText('authTitle', title);
    setText('authMsg', msg);
    setText('connTxt', '未授权');
    const d = $('#connDot'); if (d) d.className = 'dot bad';
    addEvent('sector', title + '：' + msg);
  }
  function clearAuth() {
    const bar = $('#authBar');
    if (bar) bar.hidden = true;
    authDenied = false;
  }

  function connect() {
    if (!KEY) {
      authDenied = true;
      showAuth('缺少配对码', '请用手机端「数据端口」里的完整链接打开本页（链接末尾带 ?k=…），不要手工去掉参数。');
      return;
    }
    // 先探一次 /health：WebSocket 握手失败只能拿到 1006，分不清是
    // 配对码错误、被限流还是服务已停，探一下就能给出准确提示。
    fetch('/health' + KEY_QS, { cache: 'no-store' })
      .then((r) => {
        if (r.ok) { clearAuth(); openSocket(); return; }
        if (r.status === 429) {
          showAuth('配对码尝试过多', '本机 IP 已被临时锁定 30 秒，请稍后再试。');
          clearTimeout(reconnectTimer);
          reconnectTimer = setTimeout(connect, 30000);
          return;
        }
        authDenied = true;
        showAuth('配对码无效或已过期',
          '配对码每次录制都会重新生成，录制结束后旧链接立即失效；请回到手机端「数据端口」重新打开。');
      })
      .catch(() => scheduleReconnect());
  }

  function openSocket() {
    try { ws = new WebSocket(WS_URL); } catch (e) { scheduleReconnect(); return; }
    ws.onopen = () => {
      ST.conn = true;
      setText('connTxt', 'LIVE');
      const d = $('#connDot'); if (d) d.className = 'dot ok';
      clearAuth();
      addEvent('session', '工程师端已连接');
    };
    ws.onclose = () => {
      ST.conn = false;
      setText('connTxt', '已断开');
      const d = $('#connDot'); if (d) d.className = 'dot bad';
      if (!authDenied) {
        addEvent('sector', '连接断开，正在重连…');
        scheduleReconnect();
      }
    };
    ws.onerror = () => { try { ws.close(); } catch (e) { } };
    ws.onmessage = (ev) => {
      let f;
      try { f = JSON.parse(ev.data); } catch (e) { return; }
      if (f && typeof f === 'object') onFrame(f);
    };
  }
  function scheduleReconnect() {
    clearTimeout(reconnectTimer);
    reconnectTimer = setTimeout(connect, 1500);
  }
  function send(obj) {
    if (ws && ws.readyState === WebSocket.OPEN) {
      try { ws.send(JSON.stringify(obj)); } catch (e) { }
    }
  }

  // ---------- 帧处理 ----------
  function onFrame(f) {
    switch (f.type) {
      case 'hello': onHello(f); break;
      case 'gps': onGps(f); break;
      case 'imu': onImu(f); break;
      case 'lap': onLap(f); break;
      case 'laps': onLapHistory(f); break;
      case 'sector': onSector(f); break;
      case 'state': onState(f); break;
      case 'session': onSession(f); break;
      case 'ack':
        if (f.cmd === 'imu') addEvent('session', 'IMU 采样已切到 ' + f.hz + ' Hz');
        break;
      default: break;
    }
  }

  function onHello(f) {
    ST.hello = f;
    if (f.v && f.v < 2) addEvent('sector', '服务端协议 v' + f.v + '（期望 v2），部分通道可能缺失');
    if (f.track) { ST.track = f.track; setText('trackName', f.track); }
    if (ST.sessionStart && f.startMs && Math.abs(f.startMs - ST.sessionStart) > 3000) resetSession();
    if (f.startMs) ST.sessionStart = f.startMs;
    if (f.imuHz) { const s = $('#imuRate'); if (s) s.value = String(clamp(f.imuHz, 50, 200)); }
  }

  function resetSession() {
    ST.live = [];
    ST.laps = [];
    ST.lapSeen.clear();
    ST.lapStats.clear();
    ST.curLap = 0; ST.curLapDist = 0;
    ST.lastFix = null;
    ST.path = [];
    ST.sf = null;
    ST.gg = [];
    ST.sectors = [];
    ST.secLiveEl = null;
    ST.sectorCount = 0;
    ST.events = [];
    ST.selA = 'cur'; ST.selB = 'best';
    ST.fixN = 0; ST.fixT = 0; ST.gpsHz = 0;
    ST.sessionStart = Date.now();
    renderLapTable();
    renderSectorStrip();
    renderEvents();
    populateSelects();
    addEvent('session', '新录制会话开始');
  }

  function onGps(f) {
    const wall = num(f.wall) || Date.now();
    const lap = clamp((f.lap | 0), 0, 9999);
    const spd = num(f.spd) ?? 0;

    if (lap !== ST.curLap) {
      if (lap > 0 && !ST.sf && f.lat && f.lon) {
        ST.sf = { lat: f.lat, lon: f.lon, brg: num(f.brg) ?? 0 };
      }
      ST.curLap = lap;
      ST.sectors = [];
      ST.sectorCount = 0;
      ST.secLiveEl = null;
      addEvent('session', lap > 0 ? ('进入第 ' + lap + ' 圈') : '发车圈（未过起终点）');
    }

    // 本圈里程：相邻点累加，异常跳变（>60m）丢弃，避免精度抖动把里程拉长。
    let d = 0;
    const lf = ST.lastFix;
    if (lf && lf.lap === lap && wall >= lf.wall && (wall - lf.wall) < 3000) {
      const step = haversine(lf.lat, lf.lon, num(f.lat) ?? 0, num(f.lon) ?? 0);
      d = lf.d + clamp(step, 0, 60);
    } else {
      const buf = ST.lapSeen.get(lap);
      d = (buf && buf.length) ? buf[buf.length - 1].d : 0;
    }
    ST.curLapDist = d;
    ST.lastFix = { lap, wall, lat: num(f.lat) ?? 0, lon: num(f.lon) ?? 0, d };

    const sample = {
      d, t: num(f.t) ?? wall, wall,
      lat: num(f.lat) ?? 0, lon: num(f.lon) ?? 0,
      spd, brg: num(f.brg) ?? 0, alt: num(f.alt) ?? 0,
      lg: num(f.lg) ?? 0, tg: num(f.tg) ?? 0, vg: num(f.vg) ?? 0,
      lean: num(f.lean) ?? 0, pitch: num(f.pitch) ?? 0,
      hAcc: num(f.hAcc), vAcc: num(f.vAcc), sats: num(f.sats),
      secEl: num(f.secEl)
    };
    let buf = ST.lapSeen.get(lap);
    if (!buf) { buf = []; ST.lapSeen.set(lap, buf); }
    buf.push(sample);
    if (buf.length > 40000) buf.splice(0, buf.length - 40000);

    let st = ST.lapStats.get(lap);
    if (!st) { st = { max: 0, sum: 0, n: 0 }; ST.lapStats.set(lap, st); }
    st.max = Math.max(st.max, spd); st.sum += spd; st.n++;

    ST.path.push({ lat: sample.lat, lon: sample.lon, spd });
    if (ST.path.length > 60000) ST.path.splice(0, ST.path.length - 60000);
    ST.gg.push({ tg: sample.tg, lg: sample.lg, spd });
    if (ST.gg.length > 400) ST.gg.shift();

    ST.live.push({
      t: wall, spd, lg: sample.lg, tg: sample.tg, vg: sample.vg,
      lean: sample.lean, alt: sample.alt,
      rpm: ST.obd.rpm, thr: ST.obd.thr, cool: ST.obd.cool
    });
    while (ST.live.length && wall - ST.live[0].t > 300000) ST.live.shift();

    // 实时字段
    const r = ST.rec;
    r.lat = sample.lat; r.lon = sample.lon; r.alt = sample.alt;
    r.spd = spd; r.brg = sample.brg;
    r.hAcc = sample.hAcc; r.vAcc = sample.vAcc; r.sAcc = num(f.sAcc);
    r.sats = sample.sats; r.pdop = num(f.pdop); r.vdop = num(f.vdop);
    r.snr = num(f.snr); r.fixQ = num(f.fixQ); r.press = num(f.press);
    r.cad = num(f.cad); r.hr = num(f.hr); r.pw = num(f.pw); r.pwEst = !!f.pwEst;
    r.dist = num(f.dist) ?? r.dist;
    r.el = num(f.el) ?? r.el;
    r.lap = lap;
    r.lapMs = num(f.lapMs); r.delta = num(f.delta); r.best = num(f.best);
    r.pit = !!f.pit; r.paused = (f.rec === 'paused');
    r.rec = f.rec || r.rec;
    r.lean = sample.lean; r.pitch = sample.pitch;
    if (sample.secEl !== null) { ST.secLiveEl = sample.secEl; }

    // GPS 实际采样率
    ST.fixN++;
    if (!ST.fixT) ST.fixT = wall;
    if (wall - ST.fixT >= 1000) {
      ST.gpsHz = Math.round(ST.fixN * 1000 / Math.max(1, wall - ST.fixT));
      ST.fixN = 0; ST.fixT = wall;
    }
  }

  function onImu(f) {
    const t = num(f.t) || Date.now();
    ST.imu.ax = num(f.ax) ?? 0;
    ST.imu.ay = num(f.ay) ?? 0;
    ST.imu.az = num(f.az) ?? 0;
    ST.imu.gx = num(f.gx) ?? 0;
    ST.imu.gy = num(f.gy) ?? 0;
    ST.imu.gz = num(f.gz) ?? 0;
    ST.imu.rv = Array.isArray(f.rv) ? f.rv : null;
    ST.imu.press = num(f.press);
    ST.imu.pitch = num(f.pitch) ?? ST.imu.pitch;
    ST.imu.roll = num(f.roll) ?? ST.imu.roll;
    ST.imu.lean = num(f.lean) ?? ST.imu.lean;
    if (f.lg !== undefined) ST.rec.lg = num(f.lg) ?? ST.rec.lg;
    if (f.tg !== undefined) ST.rec.tg = num(f.tg) ?? ST.rec.tg;
    ST.imuN++;
    if (!ST.imuT) ST.imuT = t;
    if (t - ST.imuT >= 1000) {
      ST.imuHzAct = Math.round(ST.imuN * 1000 / Math.max(1, t - ST.imuT));
      ST.imuN = 0; ST.imuT = t;
    }
  }

  function onLap(f) {
    const n = f.n | 0;
    if (n <= 0) return;
    const prevBest = bestLap();
    const counted = (f.counted !== undefined) ? !!f.counted : !(f.dwell || f.kind === 'inLap' || f.kind === 'outLap');
    const lap = {
      n, ms: num(f.ms) ?? 0, s: num(f.s) ?? 0, e: num(f.e) ?? 0,
      sec: Array.isArray(f.sec) ? f.sec.map((v) => num(v) ?? 0) : [],
      dwell: !!f.dwell, kind: f.kind || '', paused: num(f.paused) ?? 0,
      counted,
      delta: (prevBest && counted) ? (num(f.ms) ?? 0) - prevBest.ms : null
    };
    const i = ST.laps.findIndex((x) => x.n === n);
    const eventDelta = lap.delta;
    if (i >= 0) ST.laps[i] = lap; else ST.laps.push(lap);
    ST.laps.sort((a, b) => a.n - b.n);
    recomputeDeltas();
    const nb = bestLap();
    if (ST.laps.some((x) => x.n === n && x.counted && nb && nb.n === n)) {
      addEvent('lapbest', 'LAP ' + n + ' · ' + fmtLap(lap.ms) + ' · 全场最快');
    } else {
      addEvent('lap', 'LAP ' + n + ' · ' + fmtLap(lap.ms) +
        (eventDelta !== null ? ' · ' + fmtDelta(eventDelta) : '') +
        (lap.dwell ? ' · 不计圈' : (lap.kind === 'inLap' ? ' · 进站圈' : (lap.kind === 'outLap' ? ' · 出站圈' : ''))));
    }
    if (!ST.lapSeen.has(n)) ST.lapSeen.set(n, []);
    if (ST.selB === 'best') ST.selB = 'best';
    populateSelects();
    renderLapTable();
    renderTrend();
    renderCompare();
  }

  function onLapHistory(f) {
    const arr = Array.isArray(f.laps) ? f.laps : [];
    let added = 0;
    for (const raw of arr) {
      const n = raw.n | 0;
      if (n <= 0) continue;
      if (ST.laps.some((l) => l.n === n)) continue;
      ST.laps.push({
        n,
        ms: num(raw.ms) ?? 0,
        s: num(raw.s) ?? 0,
        e: num(raw.e) ?? 0,
        sec: Array.isArray(raw.sec) ? raw.sec.map((v) => num(v) ?? 0) : [],
        dwell: !!raw.dwell,
        kind: raw.kind || '',
        paused: num(raw.paused) ?? 0,
        counted: raw.counted !== undefined
          ? !!raw.counted
          : !(raw.dwell || raw.kind === 'inLap' || raw.kind === 'outLap'),
        delta: null
      });
      added++;
    }
    if (!added) return;
    ST.laps.sort((a, b) => a.n - b.n);
    recomputeDeltas();
    addEvent('session', '已加载 ' + added + ' 圈历史圈速（无逐点轨迹）');
    populateSelects();
    renderLapTable();
    renderTrend();
    renderCompare();
  }

  /// 统一口径：每圈 delta 都相对“本节最终最快圈”（最快圈自己为 0）。
  function recomputeDeltas() {
    const b = bestLap();
    for (const l of ST.laps) {
      l.delta = (l.counted && b) ? l.ms - b.ms : null;
    }
  }

  function onSector(f) {
    // 旧服务端不带 lap 字段；带了就只认当前圈，避免重连/回放时串圈。
    if (f.lap !== undefined && (f.lap | 0) !== ST.curLap) return;
    const i = f.i | 0;
    const ms = num(f.ms);
    const bestMs = num(f.bestMs);
    const delta = num(f.delta);
    ST.sectors[i] = { i, ms, bestMs, delta };
    ST.secLiveEl = null;
    if (ms !== null) {
      addEvent('sector', 'S' + (i + 1) + ' · ' + fmtSec(ms) + (delta !== null ? ' · ' + fmtDelta(delta) : ''));
    }
    renderSectorStrip();
  }

  function onState(f) {
    ST.state = f;
    const r = ST.rec;
    if (num(f.el) !== null) r.el = num(f.el);
    if (num(f.lapMs) !== null) r.lapMs = num(f.lapMs);
    if (f.delta !== undefined) r.delta = num(f.delta);
    if (f.best !== undefined) r.best = num(f.best);
    if (f.nextM !== undefined) r.nextM = num(f.nextM);
    if (f.dist !== undefined) r.dist = num(f.dist);
    if (f.paused !== undefined) r.paused = !!f.paused;
    if (f.pit !== undefined) r.pit = !!f.pit;
    if (f.rec) r.rec = f.rec;
    if (num(f.secEl) !== null) ST.secLiveEl = num(f.secEl);
    if (num(f.lat) !== null) r.lat = num(f.lat);
    if (num(f.lon) !== null) r.lon = num(f.lon);
    if (num(f.hAcc) !== null) r.hAcc = num(f.hAcc);
    if (num(f.vAcc) !== null) r.vAcc = num(f.vAcc);
    if (num(f.sats) !== null) r.sats = num(f.sats);
    if (num(f.press) !== null) r.press = num(f.press);

    // 分段条：以 state 的完整分段做兜底（例如中途连上工程师端）。
    const stateLap = f.lap === undefined ? null : (f.lap | 0);
    if (Array.isArray(f.sectors) && (stateLap === null || stateLap === ST.curLap)) {
      const deltas = Array.isArray(f.secDeltas) ? f.secDeltas : [];
      for (let i = 0; i < f.sectors.length; i++) {
        const cur = ST.sectors[i];
        if (!cur || cur.ms === null) {
          ST.sectors[i] = { i, ms: num(f.sectors[i]), bestMs: cur ? cur.bestMs : null, delta: num(deltas[i]) };
        }
      }
      ST.sectorCount = f.sectors.length;
    }
    if (f.obd && typeof f.obd === 'object') {
      ST.obd.v = num(f.obd.v);
      ST.obd.rpm = num(f.obd.rpm);
      ST.obd.thr = num(f.obd.thr);
      ST.obd.cool = num(f.obd.cool);
    }
    if (num(f.pred) !== null) r.pred = num(f.pred);
    if (num(f.pausedMs) !== null) r.pausedMs = num(f.pausedMs);
    if (num(f.pitMs) !== null) r.pitMs = num(f.pitMs);
    if (f.stability && isFinite(f.stability.stdDev)) ST.stability = f.stability;

    setText('sessionClock', fmtClock(r.el));
    setText('recState', recLabel(r.rec, r.paused));
    renderSectorStrip();
    if (!ST.frozen) updateTiles();
    updateTimingDom();
  }

  function onSession(f) {
    const ev = f.ev || '';
    const map = {
      start: '录制开始', pause: '暂停', resume: '恢复', stop: '录制结束',
      timing_started: '开始计时（已过起终点）'
    };
    addEvent('session', map[ev] || ev);
    if (ev === 'start') {
      const startMs = num(f.startMs) || 0;
      if (startMs && ST.sessionStart && Math.abs(startMs - ST.sessionStart) > 3000) resetSession();
      ST.sessionStart = startMs || Date.now();
    }
  }

  function bestLap() {
    let b = null;
    for (const l of ST.laps) if (l.counted && (!b || l.ms < b.ms)) b = l;
    return b;
  }
  function recLabel(rec, paused) {
    if (paused || rec === 'paused') return 'PAUSED';
    if (rec === 'recording') return 'RECORDING';
    if (rec === 'calibrating') return 'CALIBRATING';
    return rec ? rec.toUpperCase() : '--';
  }

  // ---------- 事件流 ----------
  function addEvent(cls, text) {
    const el = ST.state.el || ST.rec.el || 0;
    ST.events.push({ cls, text, time: el });
    if (ST.events.length > 90) ST.events.shift();
    renderEvents();
  }
  function renderEvents() {
    const box = $('#events');
    if (!box) return;
    if (!ST.events.length) { box.innerHTML = '<li class="empty">暂无事件</li>'; setText('evtCount', '0'); return; }
    setText('evtCount', String(ST.events.length));
    let html = '';
    for (let i = ST.events.length - 1; i >= 0; i--) {
      const e = ST.events[i];
      html += '<li class="' + e.cls + '"><span class="et">' + fmtClock(e.time) + '</span><span>' + esc(e.text) + '</span></li>';
    }
    box.innerHTML = html;
  }
  function esc(s) {
    return String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
  }

  // ---------- 实时磁贴 ----------
  function updateTiles() {
    const r = ST.rec;
    const kmh = r.spd * 3.6;
    setText('tSpeed', String(Math.round(kmh)));
    const st = ST.lapStats.get(ST.curLap);
    setText('tSpeedMax', st && st.n ? String(Math.round(st.max * 3.6)) : '--');
    setText('tSpeedAvg', st && st.n ? String(Math.round((st.sum / st.n) * 3.6)) : '--');
    setText('tRpm', ST.obd.rpm === null ? '--' : String(Math.round(ST.obd.rpm)));
    setText('tObdSpd', ST.obd.v === null ? '--' : String(Math.round(ST.obd.v)));
    setText('tThr', ST.obd.thr === null ? '--' : String(Math.round(ST.obd.thr)));
    setText('tCool', ST.obd.cool === null ? '--' : String(Math.round(ST.obd.cool)) + '°C');
    const gm = Math.hypot(r.lg, r.tg);
    setText('tG', fmt1(gm, 2));
    setText('tLg', (r.lg >= 0 ? '+' : '') + fmt1(r.lg, 2));
    setText('tTg', (r.tg >= 0 ? '+' : '') + fmt1(r.tg, 2));
    setText('tLean', fmt1(r.lean, 0));
    setText('tPitch', fmt1(r.pitch, 1) + '°');
    setText('tSats', r.sats === null ? '--' : String(Math.round(r.sats)));
    setText('tHacc', r.hAcc === null ? '--' : fmt1(r.hAcc, 1) + 'm');
    setText('tVacc', r.vAcc === null ? '--' : fmt1(r.vAcc, 1) + 'm');

    const rb = document.getElementById('rpmBar');
    if (rb) rb.style.width = clamp(((ST.obd.rpm || 0) / 8000) * 100, 0, 100) + '%';
    const tb = document.getElementById('thrBar');
    if (tb) tb.style.width = clamp(ST.obd.thr || 0, 0, 100) + '%';
    const lb = document.getElementById('leanBar');
    if (lb) lb.style.width = clamp(Math.abs(r.lean) / 60 * 50, 0, 50) + '%';
    setText('gpsHz', ST.gpsHz ? String(ST.gpsHz) : '--');
  }

  // ---------- 计时塔 ----------
  function updateTimingDom() {
    const r = ST.rec;
    setText('lapNo', r.lap > 0 ? ('LAP ' + r.lap) : 'OUT LAP');
    setText('lapTime', fmtLap(r.lapMs));
    const dEl = $('#deltaMain');
    if (dEl) {
      const d = (r.delta !== null) ? r.delta : null;
      setText('deltaMain', fmtDelta(d));
      dEl.className = 'delta big ' + (d === null ? 'neutral' : (d <= 0 ? 'pos' : 'neg'));
    }
    const last = ST.laps.length ? ST.laps[ST.laps.length - 1] : null;
    setText('lastLap', last ? fmtLap(last.ms) : '--');
    const b = bestLap();
    setText('bestLap', b ? fmtLap(b.ms) : '--');
    setText('predLap', r.pred ? fmtLap(r.pred) : '--');
    setText('nextLine', r.nextM === null || r.nextM === undefined ? '--' : Math.round(r.nextM) + ' m');
    setText('distLive', (r.dist / 1000).toFixed(2));
    setText('pausedMs', fmtSec(r.pausedMs || 0));
    setText('pitMs', fmtSec(r.pitMs || 0));
    // 圈速榜“当前圈”行需要跟着计时器实时走，不能只在过线时重建。
    const ct = document.getElementById('curLapTime');
    if (ct) ct.textContent = fmtLap(r.lapMs);
    const cd = document.getElementById('curLapDelta');
    if (cd) {
      cd.textContent = fmtDelta(r.delta);
      cd.className = 'l-delta ' + (r.delta === null ? '' : (r.delta <= 0 ? 'pos' : 'neg'));
    }
  }

  function renderSectorStrip() {
    const box = $('#sectorStrip');
    if (!box) return;
    const best = bestLap();
    const bestSec = best ? best.sec : [];
    let count = Math.max(
      bestSec.length || 0,
      ST.sectorCount || 0,
      ST.sectors.length || 0,
      ST.secLiveEl !== null ? (ST.sectors.length + 1) : 0,
      2
    );
    count = clamp(count, 2, 6);
    let html = '';
    for (let i = 0; i < count; i++) {
      const s = ST.sectors[i];
      let cls = 'sector', val = '--.---', dl = '';
      if (s && s.ms !== null && s.ms !== undefined) {
        val = fmtSec(s.ms);
        if (s.delta !== null && s.delta !== undefined) {
          dl = fmtDelta(s.delta);
          cls += s.delta < -20 ? ' best' : (s.delta < 0 ? ' faster' : ' slower');
        }
      } else if (i === ST.sectors.length && ST.secLiveEl !== null) {
        val = fmtSec(ST.secLiveEl);
        dl = '分段中';
        cls += ' live';
      }
      html += '<div class="' + cls + '"><span class="s-k">S' + (i + 1) + '</span><span class="s-v">' + val + '</span><span class="s-d">' + dl + '</span></div>';
    }
    box.innerHTML = html;
  }

  // ---------- 圈速榜 ----------
  function lapSamples(n) {
    return ST.lapSeen.get(n) || [];
  }
  function lapDistance(n) {
    const a = lapSamples(n);
    return a.length ? a[a.length - 1].d : 0;
  }
  function renderLapTable() {
    const box = $('#lapTable');
    if (!box) return;
    const tabs = ST.laps.slice().sort((a, b) => b.n - a.n);
    const b = bestLap();
    let html = '';
    // 当前圈（运行中）行
    if (ST.rec.lap > 0) {
      html += '<div class="lap-row cur' + (ST.selA === 'cur' ? ' pick-a' : '') + '" data-lap="cur">' +
        '<div class="lap-main"><span class="l-no">L' + ST.rec.lap + '</span>' +
        '<span class="l-time" id="curLapTime">' + fmtLap(ST.rec.lapMs) + '</span>' +
        '<span class="l-delta ' + (ST.rec.delta !== null && ST.rec.delta <= 0 ? 'pos' : 'neg') + '" id="curLapDelta">' + fmtDelta(ST.rec.delta) + '</span>' +
        '<span class="chev">›</span></div>' +
        '<div class="lap-detail"><div class="d-grid">' +
        '<div>里程<b>' + Math.round(ST.curLapDist) + ' m</b></div>' +
        '<div>本圈最高<b>' + Math.round((ST.lapStats.get(ST.curLap) || { max: 0 }).max * 3.6) + ' km/h</b></div>' +
        '<div>状态<b>' + recLabel(ST.rec.rec, ST.rec.paused) + '</b></div>' +
        '</div></div></div>';
    }
    if (!tabs.length) {
      if (!ST.rec.lap) html = '<div class="empty">等待完成圈…</div>';
      box.innerHTML = html;
      bindLapRows();
      return;
    }
    for (const l of tabs) {
      const isBest = b && b.n === l.n;
      const cls = ['lap-row'];
      if (isBest) cls.push('best');
      if (ST.selA === String(l.n)) cls.push('pick-a');
      if (ST.selB === String(l.n)) cls.push('pick-b');
      const stats = ST.lapStats.get(l.n);
      const hasSamples = lapSamples(l.n).length >= 2;
      const secChips = (l.sec || []).map((ms, i) => {
        const bs = b && b.sec && b.sec[i] ? b.sec[i] : null;
        const diff = bs !== null ? ms - bs : null;
        const c = diff === null ? '' : (diff < 0 ? 'gain' : (diff === 0 ? 'pb' : 'loss'));
        return '<span class="' + c + '">S' + (i + 1) + ' ' + fmtSec(ms) + (diff !== null ? ' ' + fmtDelta(diff) : '') + '</span>';
      }).join('');
      html += '<div class="' + cls.join(' ') + '" data-lap="' + l.n + '">' +
        '<div class="lap-main"><span class="l-no">L' + l.n + '</span>' +
        '<span class="l-time">' + fmtLap(l.ms) + '</span>' +
        '<span class="l-delta ' + (l.delta !== null && l.delta <= 0 ? 'pos' : 'neg') + '">' +
        (l.delta === null ? '' : fmtDelta(l.delta)) + '</span>' +
        '<span class="chev">›</span></div>' +
        '<div class="lap-detail"><div class="d-grid">' +
        '<div>里程<b>' + (hasSamples ? Math.round(lapDistance(l.n)) + ' m' : '--') + '</b></div>' +
        '<div>最高速<b>' + (hasSamples ? Math.round((stats ? stats.max : 0) * 3.6) + ' km/h' : '--') + '</b></div>' +
        '<div>平均速<b>' + (hasSamples && stats && stats.n ? Math.round((stats.sum / stats.n) * 3.6) + ' km/h' : '--') + '</b></div>' +
        '<div>暂停<b>' + fmtSec(l.paused) + '</b></div>' +
        '<div>类型<b>' + (l.kind === 'inLap' ? '进站' : (l.kind === 'outLap' ? '出站' : '计时')) + '</b></div>' +
        '<div>计入<b>' + (l.counted ? '是' : '否') + '</b></div>' +
        '</div><div class="d-sec">' + (secChips || '<span>无分段数据</span>') + '</div></div></div>';
    }
    box.innerHTML = html;
    bindLapRows();
  }
  function bindLapRows() {
    const box = $('#lapTable');
    if (!box) return;
    box.querySelectorAll('.lap-row').forEach((row) => {
      row.addEventListener('click', (e) => {
        const lap = row.getAttribute('data-lap');
        const detail = row.querySelector('.lap-detail');
        if (e.target.classList.contains('chev')) {
          row.classList.toggle('open');
          return;
        }
        if (e.shiftKey) ST.selB = lap; else ST.selA = lap;
        if (detail) row.classList.add('open');
        syncSelects();
        renderLapTable();
        renderCompare();
      });
    });
  }

  // ---------- 选择框 ----------
  function populateSelects() {
    const a = $('#lapA'), b = $('#lapB');
    if (!a || !b) return;
    const opts = ['<option value="cur">当前圈</option>', '<option value="best">最快圈</option>']
      .concat(ST.laps.slice().reverse().map((l) => '<option value="' + l.n + '">LAP ' + l.n + ' · ' + fmtLap(l.ms) + '</option>'));
    a.innerHTML = opts.join('');
    b.innerHTML = opts.join('');
    syncSelects();
  }
  function syncSelects() {
    const a = $('#lapA'), b = $('#lapB');
    if (a) a.value = ST.selA;
    if (b) b.value = ST.selB;
  }

  // ---------- 实时通道曲线 ----------
  const CH_DOM = {};
  function buildChips() {
    const box = $('#chToggles');
    if (!box) return;
    box.innerHTML = '';
    CHANNELS.forEach((c) => {
      const el = document.createElement('div');
      el.className = 'ch-chip' + (ST.channels.has(c.k) ? ' on' : '');
      el.innerHTML = '<i style="background:' + c.color + '"></i>' + c.name;
      el.addEventListener('click', () => {
        if (ST.channels.has(c.k)) ST.channels.delete(c.k); else ST.channels.add(c.k);
        el.classList.toggle('on');
        renderLive();
      });
      box.appendChild(el);
      CH_DOM[c.k] = el;
    });
  }

  function currentChannelValue(c) {
    if (c.k === 'rpm') return ST.obd.rpm;
    if (c.k === 'thr') return ST.obd.thr;
    if (c.k === 'cool') return ST.obd.cool;
    return c.get(ST.rec);
  }

  function renderLive() {
    const canvas = document.getElementById('liveChart');
    if (!canvas) return;
    const { ctx, w, h } = prep(canvas);
    const enabled = CHANNELS.filter((c) => ST.channels.has(c.k));
    if (!enabled.length) {
      label(ctx, '未选择通道 — 点上方的通道按钮开始绘制', w / 2, h / 2, { color: C.dim, align: 'center', size: 12 });
      return;
    }

    let x0, x1, accessor, domainLabel = '';
    const freezeT = ST.frozen ? ST.frozenAt : Date.now();
    if (ST.xMode === 'time') {
      x1 = freezeT; x0 = x1 - ST.windowMs;
      accessor = () => ST.live;
      domainLabel = '时间';
    } else {
      const buf = lapSamples(ST.curLap);
      x0 = 0; x1 = Math.max(10, lapDistance(ST.curLap));
      accessor = () => buf;
      domainLabel = '本圈距离';
    }
    const rows = accessor();
    const inDomain = rows.filter((r) => {
      const x = ST.xMode === 'time' ? r.t : r.d;
      return x >= x0 && x <= x1;
    });

    const padL = 44, padR = 12, padT = 6, padB = 20;
    const chartW = w - padL - padR;
    const chartH = h - padT - padB;
    const laneH = chartH / enabled.length;
    const x2px = (x) => padL + ((x - x0) / Math.max(1e-9, (x1 - x0))) * chartW;

    // x 网格 + 刻度
    ctx.save();
    ctx.strokeStyle = '#1a2026';
    for (let i = 0; i <= 4; i++) {
      const x = padL + (chartW * i) / 4;
      ctx.beginPath(); ctx.moveTo(x, padT); ctx.lineTo(x, h - padB); ctx.stroke();
    }
    ctx.restore();
    for (let i = 0; i <= 4; i++) {
      const xv = x0 + ((x1 - x0) * i) / 4;
      const txt = ST.xMode === 'time'
        ? (i === 4 ? '现在' : '-' + Math.round((x1 - xv) / 1000) + 's')
        : Math.round(xv) + 'm';
      label(ctx, txt, padL + (chartW * i) / 4, h - padB + 10,
        { size: 9, color: C.dim, mono: true, align: i === 0 ? 'left' : (i === 4 ? 'right' : 'center') });
    }

    enabled.forEach((c, idx) => {
      const top = padT + laneH * idx;
      const bottom = top + laneH;
      const mid = top + laneH / 2;

      // 取值
      const vals = [];
      for (const r of inDomain) {
        let v;
        if (ST.xMode === 'time') v = c.slow ? r[c.k] : c.get(r);
        else v = c.get({ spd: r.spd, lg: r.lg, tg: r.tg, vg: r.vg, lean: r.lean, alt: r.alt });
        if (v === null || v === undefined || !isFinite(v)) continue;
        vals.push({ x: ST.xMode === 'time' ? r.t : r.d, v });
      }
      let min = Infinity, max = -Infinity;
      for (const p of vals) { if (p.v < min) min = p.v; if (p.v > max) max = p.v; }
      if (!vals.length) { min = 0; max = 1; }
      if (max - min < 1e-6) { max += 1; min -= 1; }
      const padV = (max - min) * 0.12;
      min -= padV; max += padV;
      const y2px = (v) => bottom - ((v - min) / (max - min)) * laneH;

      // 车道分隔与基线（0 不在量程内时不画，避免串到相邻车道）
      hline(ctx, padL, w - padR, bottom, '#161c22');
      const zeroY = y2px(0);
      if (zeroY >= top && zeroY <= bottom) {
        hline(ctx, padL, w - padR, zeroY, 'rgba(255,255,255,.06)', [3, 4]);
      }

      // 曲线
      if (vals.length > 1) {
        ctx.save();
        ctx.beginPath();
        vals.forEach((p, i) => {
          const x = x2px(p.x), y = y2px(p.v);
          if (i === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
        });
        ctx.strokeStyle = c.color;
        ctx.lineWidth = 1.6;
        ctx.lineJoin = 'round';
        ctx.stroke();
        const lastP = vals[vals.length - 1];
        ctx.beginPath();
        ctx.arc(x2px(lastP.x), y2px(lastP.v), 2.4, 0, Math.PI * 2);
        ctx.fillStyle = c.color;
        ctx.fill();
        ctx.restore();
      }

      // 标签：名称 / 当前值 / 量程
      const curV = vals.length ? vals[vals.length - 1].v : null;
      label(ctx, c.name, padL + 2, top + 11, { size: 10.5, color: c.color, weight: 700 });
      label(ctx, (curV === null ? '--' : (Math.abs(curV) >= 100 ? curV.toFixed(0) : curV.toFixed(2))) + ' ' + c.unit,
        padL + 2, top + 23, { size: 9.5, color: C.muted, mono: true });
      label(ctx, max.toFixed(Math.abs(max) >= 100 ? 0 : 2), w - padR, top + 10, { size: 8.5, color: C.dim, align: 'right', mono: true });
      label(ctx, min.toFixed(Math.abs(min) >= 100 ? 0 : 2), w - padR, bottom - 10, { size: 8.5, color: C.dim, align: 'right', mono: true });
      label(ctx, c.unit, padL - 6, mid, { size: 8.5, color: C.dim, align: 'right' });
    });

    // 悬停十字线读数
    if (ST.hover && ST.hover.canvas === canvas) {
      const hx = clamp(ST.hover.x, padL, w - padR);
      ctx.save();
      ctx.strokeStyle = 'rgba(255,255,255,.35)';
      ctx.setLineDash([3, 3]);
      ctx.beginPath(); ctx.moveTo(hx, padT); ctx.lineTo(hx, h - padB); ctx.stroke();
      ctx.restore();
      const xv = x0 + ((hx - padL) / chartW) * (x1 - x0);
      // 找最近样本
      let near = null, bestDx = Infinity;
      for (const r of rows) {
        const x = ST.xMode === 'time' ? r.t : r.d;
        const dx = Math.abs(x - xv);
        if (dx < bestDx) { bestDx = dx; near = r; }
      }
      if (near) {
        const parts = enabled.map((c) => {
          let v;
          if (ST.xMode === 'time') v = c.slow ? near[c.k] : c.get(near);
          else v = c.get({ spd: near.spd, lg: near.lg, tg: near.tg, vg: near.vg, lean: near.lean, alt: near.alt });
          return c.name + ' ' + (v === null || v === undefined || !isFinite(v) ? '--' : (Math.abs(v) >= 100 ? v.toFixed(0) : v.toFixed(2))) + c.unit;
        });
        const when = ST.xMode === 'time'
          ? (x1 - near.t > 0 ? '-' + ((x1 - near.t) / 1000).toFixed(1) + 's' : '现在')
          : Math.round(near.d) + 'm';
        setText('liveHint', when + ' · ' + parts.join(' · '));
      }
    } else {
      setText('liveHint', '勾选通道查看曲线，鼠标移到图上可读数值 · ' + domainLabel + '轴');
    }
  }

  // ---------- 圈速 A/B 对比 ----------
  function seriesFor(sel) {
    if (sel === 'cur') return { buf: lapSamples(ST.curLap), name: '当前圈 L' + (ST.rec.lap || '-'), color: C.red };
    if (sel === 'best') {
      const b = bestLap();
      if (!b) return { buf: [], name: '无最快圈', color: C.cyan };
      return { buf: lapSamples(b.n), name: '最快 L' + b.n + ' · ' + fmtLap(b.ms), color: C.cyan };
    }
    const n = parseInt(sel, 10);
    const lap = ST.laps.find((l) => l.n === n);
    return { buf: lapSamples(n), name: 'L' + n + (lap ? ' · ' + fmtLap(lap.ms) : ''), color: C.blue };
  }
  function timeAtDistance(buf, d) {
    if (!buf.length) return null;
    if (d <= buf[0].d) return buf[0].t;
    for (let i = 1; i < buf.length; i++) {
      if (buf[i].d >= d) {
        const a = buf[i - 1], b = buf[i];
        const span = b.d - a.d;
        const r = span > 1e-6 ? (d - a.d) / span : 0;
        return a.t + (b.t - a.t) * r;
      }
    }
    return buf[buf.length - 1].t;
  }

  function renderCompare() {
    const canvas = document.getElementById('cmpChart');
    if (!canvas) return;
    const { ctx, w, h } = prep(canvas);
    const A = seriesFor(ST.selA);
    const B = seriesFor(ST.selB);
    const mode = ($('#cmpMode') || {}).value || 'spd';
    const maxD = Math.max(A.buf.length ? A.buf[A.buf.length - 1].d : 0, B.buf.length ? B.buf[B.buf.length - 1].d : 0);

    if (A.buf.length < 2 || B.buf.length < 2 || maxD < 5) {
      const missing = [];
      if (A.buf.length < 2 && /^\d+$/.test(ST.selA)) missing.push('A（L' + ST.selA + '）');
      if (B.buf.length < 2 && /^\d+$/.test(ST.selB)) missing.push('B（L' + ST.selB + '）');
      label(ctx,
        missing.length
          ? '所选圈是接入工程师端之前记录的，只有圈速没有逐点轨迹'
          : '等待两圈有效数据（至少各 2 个定位点）…',
        w / 2, h / 2, { color: C.dim, align: 'center', size: 11.5 });
      setText('cmpHint', 'A：' + A.name + '　B：' + B.name);
      return;
    }

    const padL = 50, padR = 14, padT = 18, padB = 22;
    const cw = w - padL - padR, ch = h - padT - padB;
    const x2 = (d) => padL + (d / maxD) * cw;

    ctx.save();
    ctx.strokeStyle = '#1a2026';
    for (let i = 0; i <= 4; i++) {
      const x = padL + (cw * i) / 4;
      ctx.beginPath(); ctx.moveTo(x, padT); ctx.lineTo(x, h - padB); ctx.stroke();
    }
    ctx.restore();
    for (let i = 0; i <= 4; i++) {
      label(ctx, Math.round((maxD * i) / 4) + 'm', padL + (cw * i) / 4, h - padB + 10,
        { size: 9, color: C.dim, mono: true, align: i === 0 ? 'left' : (i === 4 ? 'right' : 'center') });
    }

    if (mode === 'delta') {
      // 按 5m 采样时间差
      const step = Math.max(2, maxD / 400);
      const pts = [];
      let maxAbs = 1;
      for (let d = 0; d <= maxD; d += step) {
        const ta = timeAtDistance(A.buf, d), tb = timeAtDistance(B.buf, d);
        if (ta === null || tb === null) continue;
        const dv = ta - tb;
        maxAbs = Math.max(maxAbs, Math.abs(dv));
        pts.push({ d, v: dv });
      }
      const lim = Math.ceil(maxAbs / 500) * 500 || 500;
      const y0 = padT + ch / 2;
      const y2 = (v) => y0 - (v / lim) * (ch / 2);
      hline(ctx, padL, w - padR, y0, 'rgba(255,255,255,.22)');
      label(ctx, '+' + (lim / 1000).toFixed(1) + 's', padL - 6, padT + 8, { size: 9, color: C.dim, align: 'right', mono: true });
      label(ctx, '0', padL - 6, y0, { size: 9, color: C.muted, align: 'right', mono: true });
      label(ctx, '−' + (lim / 1000).toFixed(1) + 's', padL - 6, h - padB - 8, { size: 9, color: C.dim, align: 'right', mono: true });
      if (pts.length > 1) {
        ctx.save();
        ctx.beginPath();
        pts.forEach((p, i) => { const x = x2(p.d), y = y2(p.v); i ? ctx.lineTo(x, y) : ctx.moveTo(x, y); });
        ctx.strokeStyle = C.yellow; ctx.lineWidth = 1.8; ctx.stroke();
        // 填充零线上下
        ctx.lineTo(x2(pts[pts.length - 1].d), y0);
        ctx.lineTo(x2(pts[0].d), y0);
        ctx.closePath();
        ctx.fillStyle = 'rgba(255,209,102,.10)';
        ctx.fill();
        ctx.restore();
        const lastV = pts[pts.length - 1].v;
        label(ctx, 'A−B ' + fmtDelta(lastV), w - padR, padT + 6,
          { size: 11, color: lastV <= 0 ? C.green : C.red2, mono: true, align: 'right', weight: 700 });
      }
    } else {
      const key = mode === 'lg' ? 'lg' : (mode === 'lean' ? 'lean' : 'spd');
      const unit = key === 'spd' ? 'km/h' : (key === 'lean' ? '°' : 'g');
      const scale = key === 'spd' ? 3.6 : 1;
      let min = Infinity, max = -Infinity;
      const collect = (buf) => {
        for (const p of buf) {
          const v = p[key] * scale;
          if (v < min) min = v; if (v > max) max = v;
        }
      };
      collect(A.buf); collect(B.buf);
      if (!isFinite(min)) { min = 0; max = 1; }
      if (max - min < 1e-6) { max += 1; min -= 1; }
      const padV = (max - min) * 0.1; min -= padV; max += padV;
      const y2 = (v) => padT + ch - ((v - min) / (max - min)) * ch;
      const zeroY = y2(0);
      if (zeroY >= padT && zeroY <= padT + ch) {
        hline(ctx, padL, w - padR, zeroY, 'rgba(255,255,255,.10)', [3, 4]);
      }
      label(ctx, max.toFixed(0), padL - 6, padT + 8, { size: 9, color: C.dim, align: 'right', mono: true });
      label(ctx, min.toFixed(0), padL - 6, h - padB - 8, { size: 9, color: C.dim, align: 'right', mono: true });

      const draw = (buf, color, width, dash) => {
        if (buf.length < 2) return;
        ctx.save();
        if (dash) ctx.setLineDash(dash);
        ctx.beginPath();
        let started = false;
        for (const p of buf) {
          const v = p[key] * scale;
          if (!isFinite(v)) continue;
          const x = x2(p.d), y = y2(v);
          if (!started) { ctx.moveTo(x, y); started = true; } else ctx.lineTo(x, y);
        }
        ctx.strokeStyle = color; ctx.lineWidth = width; ctx.lineJoin = 'round'; ctx.stroke();
        ctx.restore();
      };
      draw(B.buf, B.color, 1.4, [5, 4]);
      draw(A.buf, A.color, 1.9);

      label(ctx, 'A ' + A.name, padL + 2, padT - 8, { size: 10, color: A.color, mono: true });
      label(ctx, 'B ' + B.name, padL + 150, padT - 8, { size: 10, color: B.color, mono: true });
      label(ctx, unit, w - padR, padT + 8, { size: 9, color: C.dim, align: 'right' });
    }
    setText('cmpHint', 'A：' + A.name + '　B：' + B.name + '　（Shift+点圈速行可设 B）');
  }

  // ---------- 圈速趋势 ----------
  function renderTrend() {
    const canvas = document.getElementById('trend');
    if (!canvas) return;
    const { ctx, w, h } = prep(canvas);
    const counted = ST.laps.filter((l) => l.counted).slice(-15);
    const b = bestLap();

    // 一致性：完成圈标准差
    let sigmaTxt = '--';
    if (counted.length >= 2) {
      const mean = counted.reduce((s, l) => s + l.ms, 0) / counted.length;
      const sd = Math.sqrt(counted.reduce((s, l) => s + (l.ms - mean) ** 2, 0) / counted.length);
      sigmaTxt = 'σ ' + (sd / 1000).toFixed(3) + 's';
    } else if (ST.stability && isFinite(ST.stability.stdDev)) {
      sigmaTxt = 'σ ' + (ST.stability.stdDev / 1000).toFixed(3) + 's';
    }
    setText('consistency', sigmaTxt);

    if (!counted.length) {
      label(ctx, '完成一圈后显示圈速趋势', w / 2, h / 2, { color: C.dim, align: 'center', size: 11 });
      return;
    }
    const padL = 42, padR = 10, padT = 14, padB = 18;
    const cw = w - padL - padR, ch = h - padT - padB;
    const times = counted.map((l) => l.ms);
    let min = Math.min(...times), max = Math.max(...times);
    if (max - min < 400) { max = min + 400; }
    min -= 200; max += 200;
    const y2 = (ms) => padT + ((ms - min) / (max - min)) * ch;
    const bw = cw / counted.length;

    ctx.save();
    ctx.strokeStyle = '#1a2026';
    for (let i = 0; i <= 3; i++) {
      const y = padT + (ch * i) / 3;
      ctx.beginPath(); ctx.moveTo(padL, y); ctx.lineTo(w - padR, y); ctx.stroke();
    }
    ctx.restore();
    // 上方 = 更快（时间更短），和 F1 圈速图一致
    label(ctx, fmtLap(min), padL - 5, padT + 6, { size: 8.5, color: C.dim, align: 'right', mono: true });
    label(ctx, fmtLap(max), padL - 5, h - padB - 4, { size: 8.5, color: C.dim, align: 'right', mono: true });

    counted.forEach((l, i) => {
      const x = padL + bw * i + bw * 0.18;
      const bw2 = bw * 0.64;
      const y = y2(l.ms);
      const isBest = b && b.n === l.n;
      ctx.save();
      const g = ctx.createLinearGradient(0, y, 0, padT + ch);
      if (isBest) { g.addColorStop(0, 'rgba(181,88,255,.95)'); g.addColorStop(1, 'rgba(181,88,255,.18)'); }
      else { g.addColorStop(0, 'rgba(37,215,230,.85)'); g.addColorStop(1, 'rgba(37,215,230,.12)'); }
      ctx.fillStyle = g;
      roundRect(ctx, x, y, bw2, padT + ch - y, 1.5);
      ctx.fill();
      ctx.restore();
      label(ctx, 'L' + l.n, x + bw2 / 2, h - padB + 8, { size: 8.5, color: isBest ? C.purple : C.dim, align: 'center', mono: true });
      if (isBest) label(ctx, fmtSec(l.ms), x + bw2 / 2, y - 7, { size: 8.5, color: C.purple, align: 'center', mono: true });
    });

    if (b) {
      const y = y2(b.ms);
      ctx.save();
      ctx.strokeStyle = 'rgba(181,88,255,.65)';
      ctx.setLineDash([4, 4]);
      ctx.beginPath(); ctx.moveTo(padL, y); ctx.lineTo(w - padR, y); ctx.stroke();
      ctx.restore();
    }
  }

  // ---------- G-G 图 ----------
  function renderGG() {
    const canvas = document.getElementById('gg');
    if (!canvas) return;
    const { ctx, w, h } = prep(canvas);
    const cx = w / 2, cy = h / 2;
    const radius = Math.min(w, h) / 2 - 18;
    let peak = 0;
    for (const p of ST.gg) peak = Math.max(peak, Math.hypot(p.tg, p.lg));
    const scaleG = Math.max(1.5, Math.ceil(peak * 2) / 2);
    setText('gPeak', peak ? 'PEAK ' + peak.toFixed(2) + 'g' : '--');

    ctx.save();
    ctx.strokeStyle = 'rgba(255,255,255,.07)';
    ctx.lineWidth = 1;
    for (let i = 1; i <= 3; i++) {
      ctx.beginPath();
      ctx.arc(cx, cy, (radius * i) / 3, 0, Math.PI * 2);
      ctx.stroke();
    }
    ctx.beginPath();
    ctx.moveTo(cx - radius, cy); ctx.lineTo(cx + radius, cy);
    ctx.moveTo(cx, cy - radius); ctx.lineTo(cx, cy + radius);
    ctx.stroke();
    ctx.restore();
    label(ctx, '+LAT', cx + radius - 4, cy - 8, { size: 8, color: C.dim, align: 'right' });
    label(ctx, 'LONG', cx + 6, cy - radius + 6, { size: 8, color: C.dim });
    label(ctx, scaleG.toFixed(1) + 'g', cx, cy - radius + 6, { size: 8, color: C.dim, align: 'center', mono: true });

    const px = (gx) => cx + (gx / scaleG) * radius;
    const py = (gy) => cy - (gy / scaleG) * radius;
    // 尾迹
    for (let i = 0; i < ST.gg.length; i++) {
      const p = ST.gg[i];
      const a = 0.06 + 0.5 * (i / Math.max(1, ST.gg.length));
      const v = p.spd * 3.6;
      ctx.beginPath();
      ctx.arc(px(p.tg), py(p.lg), 1.6, 0, Math.PI * 2);
      ctx.fillStyle = 'rgba(37,215,230,' + a.toFixed(3) + ')';
      ctx.fill();
      if (i === ST.gg.length - 1) {
        ctx.beginPath();
        ctx.arc(px(p.tg), py(p.lg), 4.5, 0, Math.PI * 2);
        ctx.fillStyle = v > 120 ? C.red : C.yellow;
        ctx.fill();
        ctx.strokeStyle = '#fff'; ctx.lineWidth = 1.2; ctx.stroke();
      }
    }
    if (!ST.gg.length) label(ctx, '等待 IMU / GPS', cx, cy, { size: 10, color: C.dim, align: 'center' });
  }

  // ---------- 赛道图 ----------
  function renderMap() {
    const canvas = document.getElementById('map');
    if (!canvas) return;
    const { ctx, w, h } = prep(canvas);
    const path = ST.path;
    if (path.length < 2) {
      label(ctx, '等待 GPS 轨迹…', w / 2, h / 2, { size: 11, color: C.dim, align: 'center' });
      setText('mapHint', '等待定位…');
      return;
    }
    let minLat = 90, maxLat = -90, minLon = 180, maxLon = -180;
    for (const p of path) {
      if (p.lat === 0 && p.lon === 0) continue;
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lon < minLon) minLon = p.lon;
      if (p.lon > maxLon) maxLon = p.lon;
    }
    if (maxLat < minLat) { label(ctx, '等待有效坐标…', w / 2, h / 2, { size: 11, color: C.dim, align: 'center' }); return; }
    const midLat = (minLat + maxLat) / 2;
    const kx = Math.cos(midLat * Math.PI / 180);
    const spanX = Math.max(1e-9, (maxLon - minLon) * kx);
    const spanY = Math.max(1e-9, maxLat - minLat);
    const pad = 22;
    const scale = Math.min((w - pad * 2) / spanX, (h - pad * 2) / spanY);
    const offX = (w - spanX * scale) / 2;
    const offY = (h - spanY * scale) / 2;
    const X = (lon) => offX + (lon - minLon) * kx * scale;
    const Y = (lat) => h - offY - (lat - minLat) * scale;

    // 背景网格
    ctx.save();
    ctx.strokeStyle = 'rgba(255,255,255,.035)';
    for (let x = 0; x < w; x += 32) { ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, h); ctx.stroke(); }
    for (let y = 0; y < h; y += 32) { ctx.beginPath(); ctx.moveTo(0, y); ctx.lineTo(w, y); ctx.stroke(); }
    ctx.restore();

    // 全 session 轨迹（暗色底）
    ctx.save();
    ctx.beginPath();
    let started = false;
    for (const p of path) {
      if (p.lat === 0 && p.lon === 0) continue;
      const x = X(p.lon), y = Y(p.lat);
      if (!started) { ctx.moveTo(x, y); started = true; } else ctx.lineTo(x, y);
    }
    ctx.strokeStyle = 'rgba(120,140,155,.28)';
    ctx.lineWidth = 1.6;
    ctx.lineJoin = 'round';
    ctx.stroke();
    ctx.restore();

    // 当前圈按速度着色（分桶减少绘图调用）
    const buf = lapSamples(ST.curLap);
    if (buf.length > 2) {
      let maxSpd = 1;
      for (const p of buf) maxSpd = Math.max(maxSpd, p.spd);
      const buckets = 5;
      let runColor = -1;
      let run = [];
      const flush = () => {
        if (run.length < 2) { run = []; return; }
        ctx.beginPath();
        ctx.moveTo(X(run[0].lon), Y(run[0].lat));
        for (let i = 1; i < run.length; i++) ctx.lineTo(X(run[i].lon), Y(run[i].lat));
        ctx.strokeStyle = speedColor((runColor + 0.5) / buckets);
        ctx.lineWidth = 3;
        ctx.lineJoin = 'round';
        ctx.lineCap = 'round';
        ctx.stroke();
        // 下一段从当前点接续，避免断线
        run = [run[run.length - 1]];
      };
      for (const p of buf) {
        const b = Math.min(buckets - 1, Math.floor((p.spd / maxSpd) * buckets));
        if (b !== runColor) {
          if (runColor >= 0) flush();
          runColor = b;
        }
        run.push(p);
      }
      flush();
    }

    // 起终点线
    if (ST.sf) {
      const x = X(ST.sf.lon), y = Y(ST.sf.lat);
      const brg = (ST.sf.brg * Math.PI) / 180;
      const nx = Math.sin(brg), ny = -Math.cos(brg);
      ctx.save();
      ctx.strokeStyle = '#fff';
      ctx.lineWidth = 3;
      ctx.beginPath();
      ctx.moveTo(x - nx * 9, y - ny * 9);
      ctx.lineTo(x + nx * 9, y + ny * 9);
      ctx.stroke();
      ctx.strokeStyle = C.red;
      ctx.lineWidth = 1;
      ctx.beginPath();
      ctx.arc(x, y, 4, 0, Math.PI * 2);
      ctx.stroke();
      ctx.restore();
      label(ctx, 'S/F', x + 8, y - 8, { size: 8.5, color: C.muted, mono: true });
    }

    // 当前位置
    const cur = ST.rec;
    if (cur.lat && cur.lon) {
      const x = X(cur.lon), y = Y(cur.lat);
      const brg = (cur.brg * Math.PI) / 180;
      ctx.save();
      ctx.beginPath();
      ctx.arc(x, y, 10, 0, Math.PI * 2);
      ctx.strokeStyle = 'rgba(225,6,0,.55)';
      ctx.lineWidth = 2;
      ctx.stroke();
      ctx.beginPath();
      ctx.arc(x, y, 4, 0, Math.PI * 2);
      ctx.fillStyle = '#fff';
      ctx.fill();
      ctx.beginPath();
      ctx.moveTo(x, y);
      ctx.lineTo(x + Math.sin(brg) * 13, y - Math.cos(brg) * 13);
      ctx.strokeStyle = C.red;
      ctx.lineWidth = 2;
      ctx.stroke();
      ctx.restore();
    }

    setText('mapHint', (ST.curLap > 0 ? 'LAP ' + ST.curLap : 'OUT LAP') + ' · ' + Math.round(ST.curLapDist) + 'm · ' + Math.round((ST.rec.spd || 0) * 3.6) + 'km/h');
  }
  function speedColor(t) {
    // 慢=青蓝，快=红（t 0..1）
    const c1 = [37, 140, 255], c2 = [37, 215, 230], c3 = [255, 209, 102], c4 = [225, 6, 0];
    let a, b, k;
    if (t < 0.33) { a = c1; b = c2; k = t / 0.33; }
    else if (t < 0.66) { a = c2; b = c3; k = (t - 0.33) / 0.33; }
    else { a = c3; b = c4; k = (t - 0.66) / 0.34; }
    const r = Math.round(a[0] + (b[0] - a[0]) * k);
    const g = Math.round(a[1] + (b[1] - a[1]) * k);
    const bb = Math.round(a[2] + (b[2] - a[2]) * k);
    return 'rgb(' + r + ',' + g + ',' + bb + ')';
  }

  // ---------- 全量数据 ----------
  const KV_ROWS = [
    ['GPS', [
      ['纬度', () => ST.rec.lat ? ST.rec.lat.toFixed(6) : '--'],
      ['经度', () => ST.rec.lon ? ST.rec.lon.toFixed(6) : '--'],
      ['海拔', () => fmt1(ST.rec.alt, 1) + ' m'],
      ['水平精度', () => fmt1(ST.rec.hAcc, 2) + ' m'],
      ['垂直精度', () => fmt1(ST.rec.vAcc, 2) + ' m'],
      ['速度精度', () => fmt1(ST.rec.sAcc, 2) + ' m/s'],
      ['卫星数', () => ST.rec.sats === null ? '--' : Math.round(ST.rec.sats)],
      ['PDOP / VDOP', () => fmt1(ST.rec.pdop, 1) + ' / ' + fmt1(ST.rec.vdop, 1)],
      ['SNR 平均', () => fmt1(ST.rec.snr, 1) + ' dB'],
      ['定位质量', () => ST.rec.fixQ === null ? '--' : String(ST.rec.fixQ)],
      ['气压高度', () => ST.rec.press ? fmt1(ST.rec.press, 1) + ' hPa' : '--'],
      ['航向', () => fmt1(ST.rec.brg, 1) + '°'],
      ['里程', () => fmt1(ST.rec.dist, 1) + ' m'],
      ['采样率', () => (ST.gpsHz || '--') + ' Hz']
    ]],
    ['IMU', [
      ['加速度 X/Y/Z', () => fmt1(ST.imu.ax, 2) + ' / ' + fmt1(ST.imu.ay, 2) + ' / ' + fmt1(ST.imu.az, 2) + ' m/s²'],
      ['陀螺 X/Y/Z', () => fmt1(ST.imu.gx, 3) + ' / ' + fmt1(ST.imu.gy, 3) + ' / ' + fmt1(ST.imu.gz, 3) + ' rad/s'],
      ['四元数', () => ST.imu.rv ? ST.imu.rv.map((v) => fmt1(v, 2)).join(' / ') : '--'],
      ['俯仰 / 横滚', () => fmt1(ST.imu.pitch, 1) + '° / ' + fmt1(ST.imu.roll, 1) + '°'],
      ['压弯倾角', () => fmt1(ST.rec.lean, 1) + '°'],
      ['IMU 实际频率', () => (ST.imuHzAct || '--') + ' Hz']
    ]],
    ['动力学', [
      ['纵向 G（原始）', () => fmt1(ST.rec.lg, 3)],
      ['横向 G（原始）', () => fmt1(ST.rec.tg, 3)],
      ['垂直 G（原始）', () => fmt1(ST.rec.vg, 3)],
      ['综合 G', () => fmt1(Math.hypot(ST.rec.lg || 0, ST.rec.tg || 0), 3)],
      ['峰值纵向 / 横向', () => fmt1(ST.state.peakLg, 2) + ' / ' + fmt1(ST.state.peakTg, 2)],
      ['标定状态', () => ST.state.cal === undefined ? '--' : (ST.state.cal ? '已标定' : '未标定')]
    ]],
    ['计时', [
      ['当前圈', () => (ST.rec.lap || 0) > 0 ? 'LAP ' + ST.rec.lap : 'OUT LAP'],
      ['当前圈用时', () => fmtLap(ST.rec.lapMs)],
      ['Delta vs 最快', () => fmtDelta(ST.rec.delta)],
      ['本节最快', () => fmtLap(ST.rec.best)],
      ['预测圈', () => ST.rec.pred ? fmtLap(ST.rec.pred) : '--'],
      ['下一计时线', () => ST.rec.nextM === null || ST.rec.nextM === undefined ? '--' : Math.round(ST.rec.nextM) + ' m'],
      ['暂停累计', () => fmtSec(ST.rec.pausedMs || 0)],
      ['进站累计', () => fmtSec(ST.rec.pitMs || 0)],
      ['圈速标准差', () => ST.stability && isFinite(ST.stability.stdDev) ? (ST.stability.stdDev / 1000).toFixed(3) + ' s' : '--'],
      ['本圈里程', () => Math.round(ST.curLapDist) + ' m']
    ]],
    ['OBD / 其它', [
      ['转速', () => ST.obd.rpm === null ? '--' : Math.round(ST.obd.rpm) + ' rpm'],
      ['油门', () => ST.obd.thr === null ? '--' : fmt1(ST.obd.thr, 1) + ' %'],
      ['水温', () => ST.obd.cool === null ? '--' : fmt1(ST.obd.cool, 0) + ' °C'],
      ['OBD 车速', () => ST.obd.v === null ? '--' : fmt1(ST.obd.v, 0) + ' km/h'],
      ['踏频', () => ST.rec.cad === null ? '--' : fmt1(ST.rec.cad, 0) + ' rpm'],
      ['心率', () => ST.rec.hr === null ? '--' : ST.rec.hr + ' bpm'],
      ['功率', () => ST.rec.pw === null ? '--' : fmt1(ST.rec.pw, 0) + ' W' + (ST.rec.pwEst ? '（估算）' : '')],
      ['录制状态', () => recLabel(ST.rec.rec, ST.rec.paused)]
    ]]
  ];
  function renderAllData() {
    const box = $('#allData');
    if (!box) return;
    let html = '';
    for (const [group, rows] of KV_ROWS) {
      html += '<div class="kv-group">' + group + '</div>';
      for (const [k, fn] of rows) {
        let v = '--';
        try { v = fn(); } catch (e) { v = '--'; }
        html += '<div class="kv"><span>' + k + '</span><b>' + esc(v) + '</b></div>';
      }
    }
    box.innerHTML = html;
  }

  // ---------- CSV 导出 ----------
  function download(name, text) {
    const blob = new Blob(['\ufeff' + text], { type: 'text/csv;charset=utf-8' });
    const a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = name;
    document.body.appendChild(a);
    a.click();
    setTimeout(() => { URL.revokeObjectURL(a.href); a.remove(); }, 1000);
  }
  function stamp() {
    const d = new Date();
    const p = (n) => String(n).padStart(2, '0');
    return d.getFullYear() + p(d.getMonth() + 1) + p(d.getDate()) + '-' + p(d.getHours()) + p(d.getMinutes()) + p(d.getSeconds());
  }
  function exportTelemetry() {
    const head = 'lap,kind,counted,sample,time_ms,distance_m,lat,lon,speed_kmh,long_g,lat_g,vert_g,lean_deg,pitch_deg,alt_m,bearing_deg,h_acc_m,v_acc_m,sats,sector_elapsed_ms\n';
    let out = head;
    for (const l of ST.laps) {
      const buf = lapSamples(l.n);
      for (let i = 0; i < buf.length; i++) {
        const p = buf[i];
        out += [l.n, l.kind || 'lap', l.counted ? 1 : 0, i, Math.round(p.t), p.d.toFixed(2),
          p.lat.toFixed(7), p.lon.toFixed(7), (p.spd * 3.6).toFixed(2),
          p.lg.toFixed(3), p.tg.toFixed(3), p.vg.toFixed(3), p.lean.toFixed(2), p.pitch.toFixed(2),
          p.alt.toFixed(2), p.brg.toFixed(2),
          p.hAcc === null ? '' : p.hAcc.toFixed(2), p.vAcc === null ? '' : p.vAcc.toFixed(2),
          p.sats === null ? '' : Math.round(p.sats),
          p.secEl === null ? '' : Math.round(p.secEl)].join(',') + '\n';
      }
    }
    const name = 'drivetrack_telemetry_' + stamp() + '.csv';
    download(name, out);
    addEvent('session', '已导出遥测 CSV（' + ST.laps.length + ' 圈）');
  }
  function exportLaps() {
    const maxSec = ST.laps.reduce((m, l) => Math.max(m, (l.sec || []).length), 0);
    let head = 'lap,time_ms,time,delta_prev_best_ms,delta_prev_best,paused_ms,kind,counted';
    for (let i = 0; i < maxSec; i++) head += ',sector' + (i + 1) + '_ms';
    head += '\n';
    let out = head;
    for (const l of ST.laps) {
      const row = [l.n, Math.round(l.ms), fmtLap(l.ms),
        l.delta === null ? '' : Math.round(l.delta), l.delta === null ? '' : fmtDelta(l.delta),
        Math.round(l.paused || 0), l.kind || 'lap', l.counted ? 1 : 0];
      for (let i = 0; i < maxSec; i++) row.push(l.sec && l.sec[i] !== undefined ? Math.round(l.sec[i]) : '');
      out += row.join(',') + '\n';
    }
    download('drivetrack_laps_' + stamp() + '.csv', out);
    addEvent('session', '已导出圈速 CSV');
  }

  // ---------- 交互 ----------
  function bindUi() {
    const pause = $('#btnPause');
    if (pause) pause.addEventListener('click', () => {
      ST.frozen = !ST.frozen;
      document.body.classList.toggle('frozen', ST.frozen);
      pause.classList.toggle('on', ST.frozen);
      pause.textContent = ST.frozen ? '继续视图' : '冻结视图';
      if (ST.frozen) ST.frozenAt = Date.now();
      addEvent('session', ST.frozen ? '视图已冻结（数据仍在接收）' : '视图已恢复实时');
    });
    const exp = $('#btnExport');
    if (exp) exp.addEventListener('click', exportTelemetry);
    const expL = $('#btnExportLaps');
    if (expL) expL.addEventListener('click', exportLaps);
    const imu = $('#imuRate');
    if (imu) imu.addEventListener('change', () => {
      const hz = parseInt(imu.value, 10) || 50;
      send({ cmd: 'imu', hz });
    });
    const xm = $('#xMode');
    if (xm) xm.addEventListener('change', () => { ST.xMode = xm.value; renderLive(); });
    const win = $('#winSel');
    if (win) win.addEventListener('change', () => { ST.windowMs = parseInt(win.value, 10) || 60000; renderLive(); });
    const la = $('#lapA');
    if (la) la.addEventListener('change', () => { ST.selA = la.value; renderLapTable(); renderCompare(); });
    const lb = $('#lapB');
    if (lb) lb.addEventListener('change', () => { ST.selB = lb.value; renderLapTable(); renderCompare(); });
    const cm = $('#cmpMode');
    if (cm) cm.addEventListener('change', renderCompare);

    const liveCanvas = document.getElementById('liveChart');
    if (liveCanvas) {
      liveCanvas.addEventListener('mousemove', (e) => {
        const r = liveCanvas.getBoundingClientRect();
        ST.hover = { canvas: liveCanvas, x: e.clientX - r.left, y: e.clientY - r.top };
        renderLive();
      });
      liveCanvas.addEventListener('mouseleave', () => {
        ST.hover = null;
        setText('liveHint', '勾选通道查看曲线，鼠标移到图上可读数值');
        renderLive();
      });
    }
    window.addEventListener('resize', () => { renderAll(); });
  }

  // ---------- 渲染循环 ----------
  function renderAll() {
    renderLive();
    renderCompare();
    renderTrend();
    renderGG();
    renderMap();
  }
  function ready() {
    buildChips();
    bindUi();
    populateSelects();
    renderSectorStrip();
    renderEvents();
    renderAllData();
    renderAll();
    setInterval(() => {
      if (ST.frozen) return;
      updateTiles();
      updateTimingDom();
    }, 100);
    setInterval(() => {
      if (ST.frozen) return;
      renderAll();
    }, 160);
    setInterval(() => {
      if (ST.frozen) return;
      renderAllData();
    }, 400);
    // 页脚只显示脱敏后的地址：截图 / 录屏时不会把配对码带出去。
    setText('wsUrl', 'ws://' + location.host + '/ws?k=' + MASKED_KEY);
    connect();
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', ready);
  } else {
    ready();
  }
})();
