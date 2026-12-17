#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
ingest_fresh_osm.py — 把用户从 Overpass Turbo 导出的新鲜 OSM 数据入库。

数据源：用户浏览器导出的原始 Overpass JSON（含 timestamp/geometry/tags），
因为沙箱网络无法直连 Overpass API，改由用户在本地浏览器导出后离线处理。

流程：
  1. 读 export.json，筛合格 way（按 fetch_cn_incremental 的长度/闭合/点数规则）
  2. 高德逆地理逐条判定境内（country=='中国'）——境外坐标直接排除，
     逆地理结果同时作为场馆名线索；带缓存，可断点续跑
  3. 与现有库几何去重（中心<600m 且长度差<30%）
  4. 高德 POI 补真名（复用 enrich_track_names.fetch_poi）
  5. 生成包，写入 packages/，同步 tracks-manifest.json（dataVersion 递增）

只更新赛道资源库，不触碰 App 代码。

纯函数可离线测试；联网部分通过 urlopen 注入。

用法：
  python3 tools/ingest_fresh_osm.py --dry-run            # 预览，不写文件
  python3 tools/ingest_fresh_osm.py                       # 实际入库
  python3 tools/ingest_fresh_osm.py --export <path>       # 指定导出文件
"""
import os
import sys
import json
import time
import math
import argparse
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import fetch_cn_incremental as F
import enrich_track_names as E

PROJECT = os.path.dirname(HERE)
DATA_DIR = os.path.join(PROJECT, 'data')
PKG_DIR = os.path.join(DATA_DIR, 'packages')
MANIFEST = os.path.join(DATA_DIR, 'tracks-manifest.json')
DEFAULT_EXPORT = os.path.join(PROJECT, '.workbuddy', 'tmp', 'export.json')
CACHE_PATH = os.path.join(PROJECT, '.workbuddy', 'tmp', 'osm_country_cache.json')
KEY_FILE = E.DEFAULT_KEY_FILE

# 近期变更判定起点（timestamp >= 此值视为"近期更新"）
RECENT_SINCE = '2025-01-01'
# 逆地理/POI 请求限速（秒）
RATE = 0.12


def is_fresh(ts):
    return bool(ts) and ts[:10] >= RECENT_SINCE


def rough_country(lat, lon):
    """境外坐标按经纬度粗判国别（仅用于 region 标注，不影响几何与去重）。
    注：台湾、香港、澳门是中国的一部分，按中国台湾/中国香港/中国澳门标注。"""
    # 中国台湾地区
    if 21.5 < lat < 25.5 and 120 < lon < 122.5:
        return '中国台湾'
    # 中国香港 / 中国澳门
    if 22.1 < lat < 22.6 and 113.8 < lon < 114.5:
        return '中国香港'
    if 30 < lat < 46 and 129 < lon < 146:
        return '日本'
    if 24 < lat <= 30 and 125 < lon < 132:  # 冲绳/奄美等日本南部
        return '日本'
    if 33 < lat < 39 and 124 < lon < 130:
        return '韩国'
    if lat > 48 and lon > 80:
        return '俄罗斯'
    if 18 < lat < 30 and 95 < lon < 110:
        return '东南亚'
    if 20 < lat < 30 and 88 < lon < 93:  # 孟加拉
        return '南亚'
    if 22 < lat < 35 and 68 < lon < 82:  # 印度/巴基斯坦
        return '南亚'
    if 35 < lat < 45 and 65 < lon < 80:
        return '中亚'
    # 逆地理偶发失败但坐标其实在中国境内 —— 粗框内、非上述境外带
    if 18 < lat < 54 and 73 < lon < 135 and not (42 < lat < 50 and 130 < lon < 135):
        return '中国'
    return '境外'


def reverse_geocode(lat, lon, key, urlopen=None):
    """返回 (country, province, formatted_address, poi_hint)。poi_hint 为逆地理里可能的场馆名。"""
    gj_lat, gj_lon = E.wgs_to_gcj(lat, lon)
    params = urllib.parse.urlencode({
        'key': key,
        'location': f'{gj_lon:.6f},{gj_lat:.6f}',
        'extensions': 'base',
    })
    url = 'https://restapi.amap.com/v3/geocode/regeo?' + params
    opener = urlopen or urllib.request.urlopen
    with opener(url, timeout=15) as r:
        d = json.load(r)
    regeo = d.get('regeocode') or {}
    ac = regeo.get('addressComponent') or {}
    country = ac.get('country') or ''
    province = ac.get('province') or ''
    addr = regeo.get('formatted_address') or ''
    # 逆地理 POI 名（高德有时直接给出赛车场名）
    hint = ''
    pois = regeo.get('Poi') or []
    if pois:
        hint = pois[0].get('name', '')
    return country, province, addr, hint


def load_cache():
    if os.path.exists(CACHE_PATH):
        try:
            with open(CACHE_PATH, encoding='utf-8') as f:
                return json.load(f)
        except Exception:
            pass
    return {}


def save_cache(cache):
    os.makedirs(os.path.dirname(CACHE_PATH), exist_ok=True)
    with open(CACHE_PATH, 'w', encoding='utf-8') as f:
        json.dump(cache, f, ensure_ascii=False, indent=2)


def geo_cache_key(lat, lon):
    # 0.0001° 精度足够复用
    return f'{lat:.4f},{lon:.4f}'


def resolve_country(cands, key, cache, urlopen=None, progress=None):
    """为每个候选做逆地理判定，返回 dict[wid] = (country, province, addr, hint)。"""
    result = {}
    for i, (wid, tags, g, L, c) in enumerate(cands):
        ck = geo_cache_key(*c)
        if ck in cache:
            result[wid] = tuple(cache[ck])
            continue
        try:
            info = reverse_geocode(c[0], c[1], key, urlopen=urlopen)
            result[wid] = info
            cache[ck] = list(info)
            time.sleep(RATE)
        except Exception as e:
            result[wid] = ('', '', '', '')
        if progress:
            progress(i + 1, len(cands))
    return result


def pick_name(tags, hint, lat, lon, key, cache):
    """定名优先级：OSM name > 逆地理 POI 名 > 高德 POI 搜索 > 编号名。"""
    osm = F.osm_name(tags)
    if osm:
        return osm, False
    # 逆地理 POI 名可能带修饰，简单过滤
    if hint and E.usable_poi_name(hint) and len(hint) <= 24:
        return hint, True
    ck = 'poi:' + geo_cache_key(lat, lon)
    if ck in cache:
        pname = cache[ck]
    else:
        try:
            pname = E.fetch_poi(lat, lon, key, 500) or ''
            cache[ck] = pname
            time.sleep(RATE)
        except Exception:
            pname = ''
    if pname and E.usable_poi_name(pname):
        return pname, True
    return '', False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--export', default=DEFAULT_EXPORT)
    ap.add_argument('--key-file', default=KEY_FILE)
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--show', type=int, default=30)
    args = ap.parse_args()

    with open(args.export, encoding='utf-8') as f:
        data = json.load(f)
    els = data.get('elements', [])
    tsmap = {e['id']: (e.get('timestamp') or '') for e in els}
    key = E.read_key(args.key_file)
    if not key:
        print('高德 Key 读取失败')
        return 2

    existing = F.load_existing()
    cache = load_cache()

    # 先验境内（逆地理），拿到所有候选
    allc = []
    for kind in ('motor', 'kart'):
        for wid, tags, g, L, c in F.qualified_ways(els, kind, existing):
            allc.append((kind, wid, tags, g, L, c))
    print(f'几何合格且未重复的候选: {len(allc)} 条，开始逆地理判定境内...')

    # 对全部候选做逆地理：境内取省、境外取国家；逆地理 POI 名作为补名线索。
    # 境外坐标高德返回空 country，此时回退到坐标粗判国别用于 region 标注。
    all_with_info = []
    country_res = {}
    for i, (kind, wid, tags, g, L, c) in enumerate(allc):
        ck = geo_cache_key(*c)
        if ck in cache and isinstance(cache[ck], list):
            info = tuple(cache[ck])
        else:
            try:
                info = reverse_geocode(c[0], c[1], key)
                cache[ck] = list(info)
                time.sleep(RATE)
            except Exception:
                info = ('', '', '', '')
            if (i + 1) % 50 == 0 or i + 1 == len(allc):
                print(f'  逆地理 {i+1}/{len(allc)}')
        country_res[wid] = info
        all_with_info.append((kind, wid, tags, g, L, c, info))
    save_cache(cache)
    cn_n = sum(1 for *_, info in all_with_info if info[0] == '中国')
    print(f'其中境内 {cn_n} 条 / 境外 {len(all_with_info)-cn_n} 条')

    # 候选间去重（同一场多条 way / 同赛道不同布局只留一条）：先近期优先、再名字优先排序。
    all_with_info.sort(key=lambda x: (not is_fresh(tsmap.get(x[1], '')),
                                      not bool(F.osm_name(x[2])), x[1]))
    kept = []
    seen_centers = []
    for kind, wid, tags, g, L, c, info in all_with_info:
        if F.is_duplicate(c, L, seen_centers):
            continue
        seen_centers.append((f'cand_{wid}', c, L))
        kept.append((kind, wid, tags, g, L, c, info))
    print(f'候选间去重后: {len(kept)} 条')

    # 定名 + 组装（境内境外都入库）
    added = []
    for kind, wid, tags, g, L, c, info in kept:
        name, from_poi = pick_name(tags, info[3], c[0], c[1], key, cache)
        ts = tsmap.get(wid, '')
        pkg = F.make_package(kind, wid, name, tags, g, L)
        # region：境内用省，境外用国家/坐标粗判
        if info[0] == '中国' and info[1]:
            pkg['region'] = info[1].rstrip('省市自治区特别行政区')
        elif info[0] and info[0] != '中国':
            pkg['region'] = info[0]
        else:
            pkg['region'] = rough_country(c[0], c[1])
        # 补注记
        note = f'；新鲜OSM数据（timestamp {ts[:10]}）'
        if is_fresh(ts):
            note += '；近期更新'
        if info[0] != '中国':
            note += f'；境外赛道（{pkg["region"]}），位置据OSM'
        if from_poi:
            note += '；名称来自高德POI/逆地理'
        pkg['verificationNote'] = (pkg.get('verificationNote') or '') + note
        if from_poi:
            pkg['sourceDetail'] = (pkg.get('sourceDetail') or '') + '；高德POI补名'
        added.append((kind, pkg, ts, c))

    save_cache(cache)
    print(f'\n可入库: {len(added)} 条')
    fresh = sum(1 for k, p, ts, c in added if is_fresh(ts))
    named = sum(1 for k, p, ts, c in added if not E.is_code_name(p['nameCn']))
    print(f'  其中近期更新(2025+): {fresh} 条')
    print(f'  其中有真实名: {named} 条')

    for kind, pkg, ts, c in added[:args.show]:
        print(f'  + [{kind}] {pkg["nameCn"]} | {pkg["lengthM"]}m | {pkg["id"]} '
              f'| ({c[0]:.3f},{c[1]:.3f}) | {pkg["region"]} | ts={ts[:10]}')

    if args.dry_run:
        print('\n[dry-run] 未写入任何文件')
        return 0

    # 写入
    for kind, pkg, ts, c in added:
        path = os.path.join(PKG_DIR, pkg['id'] + '.json')
        with open(path, 'w', encoding='utf-8') as f:
            json.dump(pkg, f, ensure_ascii=False, indent=2)
    # manifest
    with open(MANIFEST, encoding='utf-8') as f:
        m = json.load(f)
    if added:
        from datetime import datetime
        for kind, pkg, ts, c in added:
            m['packages'].append({
                'id': pkg['id'],
                'nameCn': pkg['nameCn'],
                'nameEn': pkg.get('nameEn', ''),
                'url': f'https://raw.githubusercontent.com/Toryphoto77/drive-track/main/data/packages/{pkg["id"]}.json',
                'source': 'osm',
                'version': pkg.get('version', 1),
                'lengthM': pkg['lengthM'],
                'region': pkg.get('region', ''),
                'verification': pkg.get('verification', 'pending'),
            })
        ver = m.get('dataVersion', 'V1.5.8')
        import re
        mm = re.match(r'V(\d+)\.(\d+)\.(\d+)', ver)
        if mm:
            m['dataVersion'] = f'V{mm.group(1)}.{mm.group(2)}.{int(mm.group(3))+1}'
        m['updatedAt'] = datetime.now().strftime('%Y-%m-%dT%H:%M:%S+08:00')
        with open(MANIFEST, 'w', encoding='utf-8') as f:
            json.dump(m, f, ensure_ascii=False, indent=2)
    print(f'\n已写入 {len(added)} 个包；dataVersion -> {m.get("dataVersion")}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
