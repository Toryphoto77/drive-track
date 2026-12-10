#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把新版赛道资源包的真实中心线批量导入 APP 赛道库（CDN 独立更新，不打 APK）。

口径（与清单 2108 条一致）：
  1. 有英文名 name_en；
  2. name_kind 不是 proximity-*（靠邻近 Wikidata/OSM 猜名字）；
  3. 轨迹质心与现有库任一条 centerline 质心距离 >= 3km（未收录）。

生成规范：
  - source='community', verification='pending'（APP 枚举无 unverified，pending 即未核实）
  - 长度取 geojson length_m（由中心线累加）；publishedLengthM=null（不编官方数）
  - 起终点取 geojson start_finish_lat/lng（多为 polyline 首点推断），startNote 注明待核
  - corners/sectorPoints/gantry 留空并注明待核
  - id = slug(英文名) + 坐标后缀，保证全局唯一，不与现有包冲突
  - 每条包 UTF-8、紧凑 JSON（1 空格缩进，与现库风格一致）
"""
import json
import glob
import math
import os
import re
import sys
import unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = r'F:/DriveTrack-src/_tmp_racetrack_resources_v2/racetrack-resources/geojson/centerlines.geojson'
PKG_DIR = os.path.join(ROOT, 'data', 'packages')
MANIFEST = os.path.join(ROOT, 'data', 'tracks-manifest.json')
RAW_BASE = 'https://raw.githubusercontent.com/Toryphoto77/drive-track/main/data/packages/'
APPLY = '--apply' in sys.argv


def hav(a, b):
    R = 6371.0
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    dp, dl = math.radians(b[0] - a[0]), math.radians(b[1] - a[1])
    x = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(math.sqrt(x))


def centroid(coords):
    return (sum(c[1] for c in coords) / len(coords),
            sum(c[0] for c in coords) / len(coords))


def slugify(name):
    s = unicodedata.normalize('NFKD', name).encode('ascii', 'ignore').decode('ascii').lower()
    s = re.sub(r'[^a-z0-9]+', '_', s).strip('_')
    return s[:40] or 'track'


def main():
    geo = json.load(open(SRC, encoding='utf-8'))
    existing = [json.load(open(f, encoding='utf-8')) for f in glob.glob(os.path.join(PKG_DIR, '*.json'))]
    lib = []
    for p in existing:
        cl = p.get('centerline') or []
        if cl:
            lib.append(centroid([(x['lon'], x['lat']) for x in cl]))
    used_ids = {p['id'] for p in existing}

    selected = []
    for ft in geo['features']:
        pr = ft['properties']
        if not str(pr.get('name_en') or '').strip():
            continue
        if pr.get('name_kind') in ('proximity-wikidata', 'proximity-osm', 'nearby'):
            continue
        c = ft['geometry']['coordinates']
        cc = centroid(c)
        if any(hav(cc, lc) < 3 for lc in lib):
            continue
        selected.append(ft)

    # 生成包，分配唯一 id
    packages = []
    id_counts = {}
    for ft in selected:
        pr = ft['properties']
        c = ft['geometry']['coordinates']
        cc = centroid(c)
        base = slugify(pr['name_en'])
        # 坐标后缀：质心取 4 位，避免同名赛道冲突
        suffix = f"{abs(cc[0]):.3f}_{abs(cc[1]):.3f}".replace('.', '')
        pid = f"{base}_{suffix}"
        n = id_counts.get(pid, 0)
        id_counts[pid] = n + 1
        if n or pid in used_ids:
            pid = f"{pid}_{n}" if n else f"{pid}_x"
        used_ids.add(pid)

        pts = [{'lat': round(p[1], 6), 'lon': round(p[0], 6)} for p in c]
        sf_lat, sf_lon = pr.get('start_finish_lat'), pr.get('start_finish_lng')
        sf_src = pr.get('start_finish_source') or ''
        if sf_lat is not None and sf_lon is not None:
            start = {'lat': round(float(sf_lat), 6), 'lon': round(float(sf_lon), 6)}
            note = ('起终点来自资源包中心线首点推断（polyline-start-derived），'
                    '非现场实测，待现场核对') if 'derived' in sf_src else \
                   f'起终点来自资源包（{sf_src}），待现场核对'
        else:
            start = None
            note = '起终点待核：资源包未提供可靠起终线'
        zh = str(pr.get('name_zh') or '').strip()
        en = str(pr.get('name_en') or '').strip()
        length = int(pr.get('length_m') or 0)
        region = str(pr.get('country') or '').strip()
        typ = str(pr.get('type') or '').strip()
        kind = str(pr.get('name_kind') or '').strip()
        status = str(pr.get('active_status') or '').strip()
        layout = str(pr.get('layout_note') or '').strip()
        detail = (f'racetrack-resources v2 / centerlines.geojson（{pr.get("source") or "OSM"}）；'
                  f'名称来源 {kind}；类型 {typ}')
        vnote = (f'社区中心线数据，未核实是否在用（active_status={status}）；'
                 f'闭合轨迹；计算长度 {length} m；起终点首点推断待现场核对；'
                 f'弯角 / 分段 / 龙门架待核')
        if zh:
            name_cn = zh
        else:
            name_cn = en  # 无中文名时回退英文名，避免空名影响列表

        pkg = {
            'id': pid,
            'nameCn': name_cn,
            'nameEn': en,
            'region': region,
            'version': 1,
            'source': 'community',
            'sourceDetail': detail,
            'verification': 'pending',
            'verificationNote': vnote,
            'centerline': pts,
            'lengthM': length,
            'publishedLengthM': None,
            'corners': [],
            'cornerSource': None,
            'sectorPoints': [],
            'sectorNote': '分段点待核：社区数据未提供官方分段线',
            'gantry': None,
            'start': start,
            'finish': dict(start) if start else None,
            'startNote': note,
            'userModified': False,
            'isUserTrack': False,
        }
        packages.append(pkg)

    print(f'选中 {len(selected)} 条，生成 {len(packages)} 个包')
    print(f'id 唯一: {len({p["id"] for p in packages}) == len(packages)}')
    print(f'无中文名回退英文: {sum(1 for p in packages if p["nameCn"] == p["nameEn"])}')
    print(f'无起终点: {sum(1 for p in packages if p["start"] is None)}')
    total_bytes = sum(len(json.dumps(p, ensure_ascii=False, separators=(',', ':'))) for p in packages)
    print(f'新增包总大小约 {total_bytes/1024/1024:.1f} MB')

    if not APPLY:
        print('\n[DRY RUN] 未写盘。样例包：')
        print(json.dumps(packages[0], ensure_ascii=False, indent=1)[:1200])
        return

    # 写盘
    for p in packages:
        with open(os.path.join(PKG_DIR, p['id'] + '.json'), 'w', encoding='utf-8') as f:
            json.dump(p, f, ensure_ascii=False, indent=1)
            f.write('\n')

    # 更新 manifest
    m = json.load(open(MANIFEST, encoding='utf-8'))
    ver = m['dataVersion']
    mm = re.match(r'^V(\d+)\.(\d+)\.(\d+)$', ver)
    if mm:
        a, b, c = map(int, mm.groups())
        m['dataVersion'] = f'V{a}.{b}.{c+1}'
    else:
        mm = re.match(r'^V(\d+)\.(\d+)$', ver)
        if mm:
            a, b = map(int, mm.groups())
            m['dataVersion'] = f'V{a}.{b+1}.0'
        else:
            raise SystemExit(f'无法解析 dataVersion: {ver}')
    m['updatedAt'] = '2026-12-10'
    existing_manifest = {p['id'] for p in m['packages']}
    for p in packages:
        if p['id'] in existing_manifest:
            continue
        m['packages'].append({
            'id': p['id'],
            'nameCn': p['nameCn'],
            'version': p['version'],
            'url': RAW_BASE + p['id'] + '.json',
            'source': p['source'],
            'verification': p['verification'],
        })
    m['packages'].sort(key=lambda x: x['id'])
    with open(MANIFEST, 'w', encoding='utf-8') as f:
        json.dump(m, f, ensure_ascii=False, indent=2)
        f.write('\n')
    print(f'\n[APPLY] 写入 {len(packages)} 个包，manifest -> {m["dataVersion"]}，包数 {len(m["packages"])}')


if __name__ == '__main__':
    main()
