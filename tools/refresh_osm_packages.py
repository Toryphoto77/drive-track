#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
refresh_osm_packages.py — 用新鲜 OSM 数据迭代现有 OSM 包的版本信息。

场景：用户导出的 Overpass 数据里，有一部分赛道库里已有（按 osm id 精确匹配）。
对这些包，若 OSM 侧在 RECENT_SINCE 之后有修改（近期活跃），则：
  - version += 1（App 逐包按 version 比对，才会显示"可更新"）
  - 写入 osmTimestamp（OSM 最后修改时间，作为可核实的信息增量）
  - 若几何有实质变化（点位偏差 > GEO_DEV_M），替换 centerline/start/finish/lengthM
  - 更新 verificationNote 注明最近核实时间

安全红线：
  - 只处理 source=='osm' 且 id 严格形如 *_osm_<数字> 的包
  - 跳过 userModified / isUserTrack
  - 绝不按几何模糊匹配覆盖官方/社区实测包（如珠海、上海、浙江国际赛车场）
  - 名字只在高质量真名时补（当前保守：不补，避免 s/T9/赛车道 降级）

纯函数可离线测试；dry-run 不写文件。

用法：
  python3 tools/refresh_osm_packages.py --dry-run
  python3 tools/refresh_osm_packages.py
"""
import os
import sys
import json
import re
import argparse
from collections import Counter

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fetch_cn_incremental as F

PROJECT = os.path.dirname(HERE)
DATA_DIR = os.path.join(PROJECT, 'data')
PKG_DIR = os.path.join(DATA_DIR, 'packages')
MANIFEST = os.path.join(DATA_DIR, 'tracks-manifest.json')
DEFAULT_EXPORT = os.path.join(PROJECT, '.workbuddy', 'tmp', 'export.json')

RECENT_SINCE = '2025-01-01'
GEO_DEV_M = 15.0       # 点位平均偏差超过此值视为几何实质变化
ID_RE = re.compile(r'^(motor|kart)_osm_(\d+)$')


def is_recent(ts):
    return bool(ts) and ts[:10] >= RECENT_SINCE


def avg_deviation(osm_g, pkg_cl):
    """两个点列的双向采样点平均最近距离（米）。"""
    a = osm_g[::max(1, len(osm_g)//30)]
    b = pkg_cl[::max(1, len(pkg_cl)//30)]
    def near(pt, pts):
        return min(F.hav_ll((pt['lat'], pt['lon']),
                            (q['lat'], q['lon'])) for q in pts)
    return max(sum(near(x, b) for x in a)/len(a),
               sum(near(x, a) for x in b)/len(b))


def should_refresh(pkg, ts):
    """是否值得刷新：非用户改动 + OSM来源 + id规范 + 近期修改。"""
    if pkg.get('userModified') or pkg.get('isUserTrack'):
        return False, '用户包'
    if pkg.get('source') != 'osm':
        return False, '非OSM来源'
    if not ID_RE.match(pkg.get('id', '')):
        return False, 'id不规范'
    if not is_recent(ts):
        return False, '非近期'
    return True, ''


def refresh_package(pkg, geom, ts):
    """在副本上执行刷新；几何有实质变化则替换中心线。返回 (新包, 几何是否变化)。"""
    import copy
    out = copy.deepcopy(pkg)
    old_cl = pkg.get('centerline') or []
    dev = avg_deviation(geom, old_cl) if old_cl else 0.0
    geo_changed = dev > GEO_DEV_M
    if geo_changed:
        pts = [{'lat': round(p['lat'], 6), 'lon': round(p['lon'], 6)} for p in geom]
        if pts[0] != pts[-1]:
            pts.append(dict(pts[0]))
        out['centerline'] = pts
        out['lengthM'] = round(F.polyline_len(pts))
        out['start'] = pts[0]
        out['finish'] = pts[0]
    out['version'] = int(pkg.get('version', 1)) + 1
    out['osmTimestamp'] = ts[:10]
    note = (pkg.get('verificationNote') or '')
    tag = f'；OSM 最近修改 {ts[:10]}'
    if tag not in note:
        note += tag
    if geo_changed:
        note += f'；中心线按 OSM 更新（点位偏差约 {round(dev)}m）'
    out['verificationNote'] = note
    return out, geo_changed


def load_osm_geometry(export_path):
    """返回 id(int) -> (geometry, timestamp)，只取 way。"""
    with open(export_path, encoding='utf-8') as f:
        d = json.load(f)
    out = {}
    for e in d.get('elements', []):
        if e.get('type') != 'way':
            continue
        g = e.get('geometry') or []
        if len(g) < 8:
            continue
        out[e['id']] = (g, e.get('timestamp') or '')
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--export', default=DEFAULT_EXPORT)
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--show', type=int, default=20)
    args = ap.parse_args()

    osm = load_osm_geometry(args.export)
    print(f'OSM way 几何: {len(osm)} 条')

    # 载入所有候选包（id 严格匹配）
    targets = []
    for f in sorted(os.listdir(PKG_DIR)):
        if not f.endswith('.json'):
            continue
        m = ID_RE.match(f[:-5])
        if not m:
            continue
        wid = int(m.group(2))
        if wid not in osm:
            continue
        with open(os.path.join(PKG_DIR, f), encoding='utf-8') as fh:
            pkg = json.load(fh)
        geom, ts = osm[wid]
        ok, reason = should_refresh(pkg, ts)
        if ok:
            targets.append((pkg, geom, ts))
    print(f'符合刷新条件的包: {len(targets)} 条')

    changed = []
    geo_n = 0
    for pkg, geom, ts in targets:
        new, geo_changed = refresh_package(pkg, geom, ts)
        if geo_changed:
            geo_n += 1
        changed.append((new, ts, geo_changed))

    print(f'将刷新版本: {len(changed)} 条（其中几何实质变化 {geo_n} 条）')
    dist = Counter(ts[:7] for _, ts, _ in changed)
    print('按修改月份:', dict(sorted(dist.items())))
    for new, ts, gc in changed[:args.show]:
        flag = '几何更新' if gc else '时间戳'
        print(f'  ~ {new["id"]} v{new.get("version",1)-1}->v{new["version"]} '
              f'| {new["nameCn"][:20]} | {flag} | ts={ts[:10]}')

    if args.dry_run:
        print('\n[dry-run] 未写入任何文件')
        return 0

    # 写回包
    for new, ts, gc in changed:
        path = os.path.join(PKG_DIR, new['id'] + '.json')
        with open(path, 'w', encoding='utf-8') as f:
            json.dump(new, f, ensure_ascii=False, indent=2)

    # 同步 manifest version
    with open(MANIFEST, encoding='utf-8') as f:
        manifest = json.load(f)
    ver_by_id = {n['id']: n['version'] for n, _, _ in changed}
    synced = 0
    for p in manifest['packages']:
        if p['id'] in ver_by_id:
            p['version'] = ver_by_id[p['id']]
            synced += 1
    with open(MANIFEST, 'w', encoding='utf-8') as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
    print(f'\n已刷新 {len(changed)} 个包，manifest 同步 {synced} 条')
    return 0


if __name__ == '__main__':
    sys.exit(main())
