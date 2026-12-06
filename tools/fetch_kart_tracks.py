#!/usr/bin/env python3
"""国内卡丁车赛道库更新脚本（只收 OSM 真实几何）。

红线：
- 几何只来自 OSM（ODbL，署名 © OpenStreetMap contributors）；
  绝不复制第三方专有赛道库、绝不编造坐标。
- 只收「闭合 + 点数足够 + 长度合理」的 way，半吊子几何一律不写。
- 名称取 OSM 的 name / name:zh；OSM 没名字的保留原「某市…（OSM id）」，
  不猜场馆名。核对状态一律 pending（OSM 几何不等于官方核对）。
- 已有包：只在其 OSM 名字从无到有时补名并 version+1，几何不动
  （避免无谓覆盖用户可能已编辑的轮廓）。
- manifest：新增 / 改名包进列表，dataVersion 递增，updatedAt 取当天。

用法：python3 tools/fetch_kart_tracks.py [--fetch]
      默认用 .workbuddy/tmp/osm_cn_kart_geom.json 缓存；--fetch 重新拉。
"""
import argparse
import datetime
import json
import math
import os
import re
import sys
import time
import urllib.parse
import urllib.request

UA = 'DriveTrack-tracklib/1.0 (OSM research, ODbL)'
PROJECT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA_DIR = os.path.join(PROJECT, 'data')
PKG_DIR = os.path.join(DATA_DIR, 'packages')
MANIFEST = os.path.join(DATA_DIR, 'tracks-manifest.json')
CACHE = os.path.join(PROJECT, '.workbuddy', 'tmp', 'osm_cn_kart_geom.json')
RAW_BASE = 'https://raw.githubusercontent.com/Toryphoto77/drive-track/main/data/packages'

QUERY = '''[out:json][timeout:180];
area["ISO3166-1"="CN"][admin_level=2]->.cn;
(
  way(area.cn)["highway"="raceway"]["sport"="karting"];
  way(area.cn)["sport"="karting"];
);
out geom tags;'''


def hav(a, b):
    r = 6371000.0
    p1, p2 = math.radians(a['lat']), math.radians(b['lat'])
    dp = math.radians(b['lat'] - a['lat'])
    dl = math.radians(b['lon'] - a['lon'])
    x = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(x))


def polyline_len(g):
    return sum(hav(g[i], g[i + 1]) for i in range(len(g) - 1))


def fetch_osm():
    req = urllib.request.Request(
        'https://overpass-api.de/api/interpreter',
        data=('data=' + urllib.parse.quote(QUERY)).encode(),
        headers={'User-Agent': UA},
    )
    with urllib.request.urlopen(req, timeout=240) as r:
        data = json.load(r)
    os.makedirs(os.path.dirname(CACHE), exist_ok=True)
    with open(CACHE, 'w', encoding='utf-8') as f:
        json.dump(data, f, ensure_ascii=False)
    return data


def osm_name(tags):
    for k in ('name', 'name:zh', 'name:zh-CN'):
        v = (tags.get(k) or '').strip()
        if v and v not in ('卡丁车', '卡丁車', '卡丁车赛道', ' karting', 'Karting'):
            return v
    return ''


def region_of(tags):
    """从 OSM tags 的 addr 字段取省/市；没有则留空（不猜）。"""
    for key in ('addr:province', 'addr:state', 'province'):
        v = (tags.get(key) or '').strip()
        if v:
            return v
    return ''


def candidate_ways(elements, existing_names):
    """筛出合格闭合赛道。返回 [(way_id, name, region, tags, geom, length)]。"""
    out = []
    seen_ids = set()
    for e in elements:
        if e.get('type') != 'way':
            continue
        wid = e['id']
        geom = e.get('geometry') or []
        if len(geom) < 8:
            continue
        length = polyline_len(geom)
        if not (80 <= length <= 3000):
            continue
        if hav(geom[0], geom[-1]) >= 30:
            continue
        tags = e.get('tags') or {}
        name = osm_name(tags)
        # 已存在的 id 也能进来：用于补名；其余字段在 merge 时不动。
        if wid in seen_ids:
            continue
        seen_ids.add(wid)
        out.append((wid, name, region_of(tags), tags, geom, length))
    return out


def make_package(wid, name, region, tags, geom, length, size_note):
    pts = [{'lat': round(p['lat'], 6), 'lon': round(p['lon'], 6)} for p in geom]
    if pts[0] != pts[-1]:
        pts.append(dict(pts[0]))
    detail = f'OSM way {wid}'
    if tags.get('highway'):
        detail += f"（highway={tags['highway']}"
        if tags.get('sport'):
            detail += f"，sport={tags['sport']}"
        detail += '）'
    elif tags.get('sport'):
        detail += f"（sport={tags['sport']}）"
    detail += '（© OpenStreetMap contributors，ODbL）'
    note = (
        f'{size_note}；闭合中心线；计算长度 {round(length)} m；'
        '起终点取中心线首点作为临时计时线，位置待现场核对；'
        '弯角 / 分段 / 龙门架待核'
    )
    return {
        'id': f'kart_osm_{wid}',
        'nameCn': name or f'卡丁车赛道（OSM {wid}）',
        'nameEn': (tags.get('name:en') or '').strip(),
        'region': region or '中国',
        'version': 1,
        'source': 'osm',
        'sourceDetail': detail,
        'verification': 'pending',
        'verificationNote': note,
        'centerline': pts,
        'lengthM': round(length),
        'publishedLengthM': None,
        'corners': [],
        'cornerSource': None,
        'sectorPoints': [],
        'sectorNote': '分段点待核：OSM 几何无法推导官方分段线',
        'gantry': None,
        'start': pts[0],
        'finish': pts[0],
        'startNote': '起终点取 OSM 闭合中心线首点作为临时计时线，待现场核对',
        'userModified': False,
        'isUserTrack': False,
    }


def size_label(length):
    if length < 300:
        return '小型卡丁车环线'
    if length < 800:
        return '标准卡丁车赛道'
    return '大型卡丁车赛道'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--fetch', action='store_true', help='重新从 Overpass 拉数据')
    args = ap.parse_args()

    if args.fetch or not os.path.exists(CACHE):
        print('拉取 OSM 数据...')
        data = fetch_osm()
    else:
        with open(CACHE, encoding='utf-8') as f:
            data = json.load(f)
    elements = data['elements']
    print(f'OSM 要素 {len(elements)} 条')

    with open(MANIFEST, encoding='utf-8') as f:
        manifest = json.load(f)
    mp = {p['id']: p for p in manifest['packages']}

    added, renamed, skipped = [], [], 0
    for wid, name, region, tags, geom, length in candidate_ways(elements, mp):
        pid = f'kart_osm_{wid}'
        path = os.path.join(PKG_DIR, f'{pid}.json')
        size_note = size_label(length)
        if os.path.exists(path):
            # 已有包：只补真实名称，几何与其余字段一律不动。
            with open(path, encoding='utf-8') as f:
                old = json.load(f)
            old_name = old.get('nameCn') or ''
            if name and (not old_name or '（OSM' in old_name or '(OSM' in old_name):
                old['nameCn'] = name
                old['version'] = (old.get('version') or 1) + 1
                old['verificationNote'] = (
                    (old.get('verificationNote') or '') +
                    '；OSM 场馆名称已补录（几何未改动）'
                )
                with open(path, 'w', encoding='utf-8') as f:
                    json.dump(old, f, ensure_ascii=False, indent=1)
                entry = mp.get(pid)
                if entry:
                    entry['nameCn'] = name
                    entry['version'] = old['version']
                renamed.append((pid, old_name, name))
            else:
                skipped += 1
            continue
        pkg = make_package(wid, name, region, tags, geom, length, size_note)
        with open(path, 'w', encoding='utf-8') as f:
            json.dump(pkg, f, ensure_ascii=False, indent=1)
        mp[pid] = {
            'id': pid,
            'nameCn': pkg['nameCn'],
            'version': pkg['version'],
            'url': f'{RAW_BASE}/{pid}.json',
            'source': 'osm',
            'verification': 'pending',
        }
        added.append((pid, pkg['nameCn'], round(length), bool(name)))

    manifest['packages'] = sorted(mp.values(), key=lambda p: p['id'])
    # dataVersion  vx.y.z -> vx.(y+1).0
    dv = manifest.get('dataVersion') or 'V1.0.0'
    m = re.match(r'^(V?\d+)\.(\d+)\.(\d+)$', dv)
    if m:
        manifest['dataVersion'] = f'{m.group(1)}.{int(m.group(2)) + 1}.0'
    else:
        manifest['dataVersion'] = dv + '.1'
    manifest['updatedAt'] = datetime.date.today().isoformat()
    with open(MANIFEST, 'w', encoding='utf-8') as f:
        json.dump(manifest, f, ensure_ascii=False, indent=1)

    named_new = [a for a in added if a[3]]
    print(f'新增 {len(added)} 条（其中带真实馆名 {len(named_new)}），'
          f'补名 {len(renamed)} 条，未动 {skipped} 条')
    print(f'dataVersion -> {manifest["dataVersion"]}，'
          f'updatedAt -> {manifest["updatedAt"]}，'
          f'manifest 条目 {len(manifest["packages"])}')
    for pid, name, ln, has_name in sorted(named_new, key=lambda x: -x[2])[:40]:
        print(f'  + {name} | {ln}m | {pid}')
    for pid, old, new in renamed[:40]:
        print(f'  ~ {old} -> {new}')


if __name__ == '__main__':
    main()
