#!/usr/bin/env python3
"""国内汽车赛道库更新脚本（只收 OSM 真实几何，排除卡丁车）。

红线：
- 几何只来自 OSM（ODbL，© OpenStreetMap contributors）；不编坐标。
- 只收闭合（首尾<40m）、点数≥10、长度 800–16000m 的 motor/auto
  raceway way；卡丁车（sport=karting）不在这里收。
- 与现有全部包按「中心线中心点 <600m 且长度差 <12%」去重，避免
  重复收录上海 / 宁波 / 鄂尔多斯等已在库的赛道。
- 名称取 OSM 的 name / name:en；无名的保留「汽车赛道（OSM id）」，
  不猜场馆名。核对状态一律 pending。
- manifest：新增包进列表，dataVersion V1.4.0 → V1.4.1，updatedAt 当天。

用法：python3 tools/fetch_motor_tracks.py
"""
import datetime
import glob
import json
import math
import os
import re

PROJECT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA_DIR = os.path.join(PROJECT, 'data')
PKG_DIR = os.path.join(DATA_DIR, 'packages')
MANIFEST = os.path.join(DATA_DIR, 'tracks-manifest.json')
CACHE = os.path.join(PROJECT, '.workbuddy', 'tmp', 'osm_cn_motor_geom.json')
RAW_BASE = 'https://raw.githubusercontent.com/Toryphoto77/drive-track/main/data/packages'


def hav_ll(a, b):
    r = 6371000.0
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    dp = math.radians(b[0] - a[0])
    dl = math.radians(b[1] - a[1])
    x = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(x))


def hav_d(a, b):
    return hav_ll((a['lat'], a['lon']), (b['lat'], b['lon']))


def center_ll(pts):
    n = len(pts)
    return (sum(p['lat'] for p in pts) / n, sum(p['lon'] for p in pts) / n)


def in_china(c):
    """保守判定中心点是否在中国境内，排除 bbox 分片抓到的邻国赛道。
    中国本土约 lat 18-53.5 / lon 73-135；再排除几个明确的境外角落。"""
    lat, lon = c
    if not (18 <= lat <= 53.5 and 73 <= lon <= 135):
        return False
    # 俄罗斯滨海边疆区（符拉迪沃斯托克一带）：lat>42 且 lon>130
    if lat > 42 and lon > 130:
        return False
    # 朝鲜半岛：lon>124 且 lat<43（辽东半岛东端除外，用 124.5 收紧）
    if lat < 43 and lon > 124.5:
        return False
    # 越南/东南亚：lat<22 且 lon<108（广西/云南南缘除外）
    if lat < 22 and lon < 108:
        return False
    return True


# OSM 里常见的泛化描述名，不是真正的场馆名，不用作展示名
GENERIC_NAMES = {
    'test track', 'test', 'testing', 's', 't3', 't9', 't13',
    '赛车场', '赛道', '试车场', '试车跑道', '测试车道', '测试赛道',
    '越野场地', '越野车赛道', '赛车道', '卡丁车', '试车线',
}


def osm_name(tags):
    for k in ('name', 'name:zh', 'name:zh-CN', 'name:en'):
        v = (tags.get(k) or '').strip()
        # 过滤泛化占位名与单字母 / 纯 T+数字编号
        if not v or len(v) < 3 or v.lower() in GENERIC_NAMES:
            continue
        if re.fullmatch(r'[tT]\d+', v):
            continue
        return v
    return ''


def make_package(wid, name, tags, geom, length):
    pts = [{'lat': round(p['lat'], 6), 'lon': round(p['lon'], 6)} for p in geom]
    if pts[0] != pts[-1]:
        pts.append(dict(pts[0]))
    sport = tags.get('sport') or 'motor'
    detail = (f'OSM way {wid}（highway=raceway，sport={sport}）'
              '（© OpenStreetMap contributors，ODbL）')
    note = (
        f'闭合中心线；计算长度 {round(length)} m；'
        '起终点取中心线首点作为临时计时线，位置待现场核对；'
        '弯角 / 分段 / 龙门架待核；OSM 未标注官方长度'
    )
    return {
        'id': f'motor_osm_{wid}',
        'nameCn': name or f'汽车赛道（OSM {wid}）',
        'nameEn': (tags.get('name:en') or '').strip(),
        'region': '中国',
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


def main():
    with open(CACHE, encoding='utf-8') as f:
        data = json.load(f)
    elements = data['elements']

    # 现有全部包指纹
    existing = []
    for path in glob.glob(os.path.join(PKG_DIR, '*.json')):
        with open(path, encoding='utf-8') as f:
            d = json.load(f)
        cl = d.get('centerline') or []
        if len(cl) >= 5:
            existing.append((d['id'], center_ll(cl), d.get('lengthM') or 0))

    with open(MANIFEST, encoding='utf-8') as f:
        manifest = json.load(f)
    mp = {p['id']: p for p in manifest['packages']}

    added, dup = [], []
    seen = set()
    for e in elements:
        if e.get('type') != 'way':
            continue
        g = e.get('geometry') or []
        if len(g) < 10:
            continue
        length = sum(hav_d(g[i], g[i + 1]) for i in range(len(g) - 1))
        if not (800 <= length <= 16000):
            continue
        if hav_d(g[0], g[-1]) >= 40:
            continue
        tags = e.get('tags') or {}
        c = center_ll(g)
        if not in_china(c):
            continue
        hit = None
        for iid, ic, ilen in existing:
            if hav_ll(c, ic) < 600 and abs(length - ilen) / max(ilen, 1) < 0.12:
                hit = iid
                break
        if hit or e['id'] in seen:
            dup.append((e['id'], tags.get('name', ''), hit))
            continue
        seen.add(e['id'])
        name = osm_name(tags)
        pkg = make_package(e['id'], name, tags, g, length)
        path = os.path.join(PKG_DIR, f"{pkg['id']}.json")
        with open(path, 'w', encoding='utf-8') as f:
            json.dump(pkg, f, ensure_ascii=False, indent=1)
        mp[pkg['id']] = {
            'id': pkg['id'],
            'nameCn': pkg['nameCn'],
            'version': pkg['version'],
            'url': f"{RAW_BASE}/{pkg['id']}.json",
            'source': 'osm',
            'verification': 'pending',
        }
        added.append((pkg['id'], pkg['nameCn'], round(length), bool(name)))

    manifest['packages'] = sorted(mp.values(), key=lambda p: p['id'])
    dv = manifest.get('dataVersion') or 'V1.0.0'
    mm = re.match(r'^(V?\d+)\.(\d+)\.(\d+)$', dv)
    manifest['dataVersion'] = (
        f'{mm.group(1)}.{mm.group(2)}.{int(mm.group(3)) + 1}' if mm else dv + '.1'
    )
    manifest['updatedAt'] = datetime.date.today().isoformat()
    with open(MANIFEST, 'w', encoding='utf-8') as f:
        json.dump(manifest, f, ensure_ascii=False, indent=1)

    named = [a for a in added if a[3]]
    print(f'OSM 要素 {len(elements)}；去重跳过 {len(dup)}；新增 {len(added)}（带真名 {len(named)}）')
    print(f'dataVersion -> {manifest["dataVersion"]}，条目 {len(manifest["packages"])}')
    for pid, name, ln, hn in sorted(named, key=lambda x: -x[2]):
        print(f'  + {name} | {ln}m | {pid}')


if __name__ == '__main__':
    main()
