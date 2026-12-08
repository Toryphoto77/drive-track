#!/usr/bin/env python3
"""中国赛道 OSM 分片抓取（解决全国 area 查询超时 502）。

背景：全国 `area[ISO3166-1=CN]` 查询在 overpass-api.de 上超时 502；
实测把中国按 bbox 切成 6 片分别查，每片 60-90s 可成功返回。
其它镜像（kumi / private.coffee）实测返回 HTML 错误页，不可用于真实查询，
故本脚本固定用 overpass-api.de，并做分片 + 重试。

红线（与 fetch_kart_tracks.py / fetch_motor_tracks.py 一致）：
- 几何只来自 OSM（ODbL，© OpenStreetMap contributors），不编坐标。
- karting 与 raceway 分开抓，按各自口径过滤。
- 只输出候选要素到缓存 JSON，不直接写赛道包；由现有 fetch_*_tracks.py
  消费缓存（它们的过滤/去重/命名逻辑已验证，不重复造轮子）。

用法：
  python3 tools/fetch_cn_tracks_bbox.py --kind kart     # 抓卡丁车 → osm_cn_kart_geom.json
  python3 tools/fetch_cn_tracks_bbox.py --kind motor    # 抓汽车赛道 → osm_cn_motor_geom.json
  python3 tools/fetch_cn_tracks_bbox.py --kind both
"""
import argparse
import json
import os
import time
import urllib.parse
import urllib.request

PROJECT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TMP = os.path.join(PROJECT, '.workbuddy', 'tmp')
UA = 'DriveTrack-tracklib/1.0 (OSM research, ODbL)'
ENDPOINT = 'https://overpass-api.de/api/interpreter'
CACHE = {
    'kart': os.path.join(TMP, 'osm_cn_kart_geom.json'),
    'motor': os.path.join(TMP, 'osm_cn_motor_geom.json'),
}
# 中国按 bbox 分片：south/central/north/east/west/northeast，覆盖全域
BBOXES = [
    ('south', 18.0, 104.0, 24.0, 118.0),
    ('central', 24.0, 104.0, 32.0, 118.0),
    ('north', 32.0, 110.0, 42.0, 120.0),
    ('east', 24.0, 118.0, 34.0, 123.0),
    ('west', 27.0, 92.0, 36.0, 106.0),
    ('northeast', 40.0, 118.0, 50.0, 135.0),
]
QUERY = {
    'kart': '[out:json][timeout:120];({parts});out geom tags;',
    'motor': '[out:json][timeout:120];({parts});out geom tags;',
}
FILTER = {
    'kart': 'way({bbox})["sport"="karting"];way({bbox})["highway"="raceway"]["sport"="karting"];',
    'motor': 'way({bbox})["highway"="raceway"];way({bbox})["sport"="motor"];',
}


def fetch(url, tries=3):
    last = None
    for i in range(tries):
        try:
            req = urllib.request.Request(
                url,
                data=('data=' + urllib.parse.quote(QUERY_KIND)).encode(),
                headers={'User-Agent': UA},
            )
            with urllib.request.urlopen(req, timeout=200) as r:
                raw = r.read().decode('utf-8', 'replace')
            d = json.loads(raw)
            return d
        except Exception as e:
            last = e
            print(f'    重试 {i+1}/{tries}: {str(e)[:80]}')
            time.sleep(4)
    raise last


def fetch_kind(kind):
    global QUERY_KIND
    all_elements = {}
    for name, s, w, n, e in BBOXES:
        parts = FILTER[kind].format(bbox=f'{s},{w},{n},{e}')
        QUERY_KIND = QUERY[kind].format(parts=parts)
        print(f'  [{kind}] 分片 {name} bbox={s},{w},{n},{e}')
        try:
            d = fetch(ENDPOINT)
        except Exception as ex:
            print(f'    {name} 失败：{str(ex)[:100]}，跳过该片')
            continue
        els = d.get('elements', [])
        for el in els:
            all_elements[el.get('id')] = el
        print(f'    +{len(els)} 条（累计去重 {len(all_elements)}）')
        time.sleep(2)
    data = {'elements': list(all_elements.values())}
    os.makedirs(TMP, exist_ok=True)
    out = CACHE[kind]
    with open(out, 'w', encoding='utf-8') as f:
        json.dump(data, f, ensure_ascii=False)
    print(f'[{kind}] 缓存写入 {out}，共 {len(all_elements)} 条要素')
    return len(all_elements)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--kind', choices=['kart', 'motor', 'both'], default='both')
    args = ap.parse_args()
    kinds = ['kart', 'motor'] if args.kind == 'both' else [args.kind]
    for k in kinds:
        fetch_kind(k)


if __name__ == '__main__':
    main()
