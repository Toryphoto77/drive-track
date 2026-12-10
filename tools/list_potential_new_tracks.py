#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""导出新版赛道资源包中「潜在新增」赛道清单。

口径与评估结论一致：
  1. 有英文名 name_en；
  2. name_kind 不是 proximity-*（靠邻近 Wikidata/OSM 猜名字）；
  3. 轨迹质心与现有库任一条 centerline 质心距离 >= 3km（未收录）。

输出：
  output/potential_new_tracks.csv  —— Excel 可直接打开
  output/potential_new_tracks.html —— 可搜索/筛选/排序/分页的查看页
"""
import json
import glob
import math
import os
import html

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = r'F:/DriveTrack-src/_tmp_racetrack_resources_v2/racetrack-resources/geojson/centerlines.geojson'
PKG_DIR = os.path.join(ROOT, 'data', 'packages')
OUT_DIR = os.path.join(ROOT, 'output')


def hav(a, b):
    R = 6371.0
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    dp, dl = math.radians(b[0] - a[0]), math.radians(b[1] - a[1])
    x = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(math.sqrt(x))


def centroid(coords):
    return (sum(c[1] for c in coords) / len(coords),
            sum(c[0] for c in coords) / len(coords))


def s(v):
    return '' if v is None else str(v).strip()


def main():
    geo = json.load(open(SRC, encoding='utf-8'))
    pkgs = [json.load(open(f, encoding='utf-8')) for f in glob.glob(os.path.join(PKG_DIR, '*.json'))]
    lib = []
    for p in pkgs:
        cl = p.get('centerline') or []
        if cl:
            lib.append((centroid_cl := centroid([(x['lon'], x['lat']) for x in cl]),
                        p.get('nameEn') or p.get('nameCn') or p['id']))

    rows = []
    for ft in geo['features']:
        pr = ft['properties']
        if not s(pr.get('name_en')):
            continue
        if pr.get('name_kind') in ('proximity-wikidata', 'proximity-osm', 'nearby'):
            continue
        coords = ft['geometry']['coordinates']
        ctr = centroid(coords)
        best = None
        for lc, nm in lib:
            d = hav(ctr, lc)
            if best is None or d < best[0]:
                best = (d, nm)
        if best and best[0] < 3:
            continue
        length = pr.get('length_m')
        try:
            length_km = round(float(length) / 1000, 2) if length else ''
        except (TypeError, ValueError):
            length_km = ''
        sf = (pr.get('start_finish_lat'), pr.get('start_finish_lng'))
        rows.append({
            'en': s(pr.get('name_en')),
            'zh': s(pr.get('name_zh')),
            'country': s(pr.get('country')),
            'type': s(pr.get('type')),
            'name_kind': s(pr.get('name_kind')),
            'status': s(pr.get('active_status')),
            'calendar': s(pr.get('calendar_2026')),
            'layout': s(pr.get('layout_note')),
            'length_km': length_km,
            'points': s(pr.get('point_count')) or len(coords),
            'sf_source': s(pr.get('start_finish_source')),
            'has_sf': '是' if (sf[0] is not None and sf[1] is not None) else '否',
            'closed_forced': '是' if pr.get('closed_forced') else '否',
            'gap_m': s(pr.get('gap_m')),
            'lat': round(ctr[0], 5),
            'lon': round(ctr[1], 5),
            'nearest_km': round(best[0], 2) if best else '',
            'nearest_name': best[1] if best else '',
            'source': s(pr.get('source')),
        })

    rows.sort(key=lambda r: (r['country'], r['en']))
    os.makedirs(OUT_DIR, exist_ok=True)

    # CSV
    csv_path = os.path.join(OUT_DIR, 'potential_new_tracks.csv')
    cols = [
        ('序号', 'idx'), ('英文名', 'en'), ('中文名', 'zh'), ('国家', 'country'),
        ('类型', 'type'), ('名称来源', 'name_kind'), ('核对状态', 'status'),
        ('2026赛历', 'calendar'), ('布局说明', 'layout'), ('长度km', 'length_km'),
        ('轨迹点数', 'points'), ('有起终点', 'has_sf'), ('起终点来源', 'sf_source'),
        ('强制闭合', 'closed_forced'), ('闭合缺口m', 'gap_m'),
        ('质心纬度', 'lat'), ('质心经度', 'lon'),
        ('最近现有赛道km', 'nearest_km'), ('最近现有赛道', 'nearest_name'),
        ('数据来源', 'source'),
    ]
    with open(csv_path, 'w', encoding='utf-8-sig', newline='') as f:
        import csv
        w = csv.writer(f)
        w.writerow([c[0] for c in cols])
        for i, r in enumerate(rows, 1):
            r['idx'] = i
            w.writerow([r[k] for _, k in cols])

    # HTML
    data = json.dumps(rows, ensure_ascii=False, separators=(',', ':'))
    countries = sorted({r['country'] for r in rows if r['country']})
    types = sorted({r['type'] for r in rows if r['type']})
    kinds = sorted({r['name_kind'] for r in rows if r['name_kind']})
    statuses = sorted({r['status'] for r in rows if r['status']})
    zh_count = sum(1 for r in rows if r['zh'])
    cal_count = sum(1 for r in rows if r['calendar'] and r['calendar'].lower() not in ('false', '0', 'no'))
    sf_count = sum(1 for r in rows if r['has_sf'] == '是')

    def opts(items):
        return ''.join(f'<option value="{html.escape(x)}">{html.escape(x)}</option>' for x in items)

    page = f'''<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>潜在新增赛道清单 · {len(rows)} 条</title>
<style>
:root{{--bg:#1a1e24;--panel:#242a32;--panel2:#2b323c;--line:#3a4450;--fg:#e6ebf2;--dim:#9aa6b5;--accent:#22c55e}}
*{{box-sizing:border-box}}
body{{margin:0;background:var(--bg);color:var(--fg);font:14px/1.5 -apple-system,"Segoe UI","Microsoft YaHei",sans-serif}}
header{{padding:24px 28px 18px;border-bottom:1px solid var(--line);background:linear-gradient(180deg,#242a32,#1a1e24)}}
h1{{margin:0 0 6px;font-size:22px;font-weight:700}}
.sub{{color:var(--dim);font-size:12px}}
.stats{{display:flex;gap:12px;flex-wrap:wrap;margin-top:16px}}
.stat{{background:var(--panel);border:1px solid var(--line);border-radius:8px;padding:10px 16px;min-width:110px}}
.stat b{{display:block;font-size:20px;color:var(--accent)}}
.stat span{{font-size:11px;color:var(--dim)}}
.bar{{display:flex;gap:10px;flex-wrap:wrap;padding:16px 28px;border-bottom:1px solid var(--line)}}
input,select{{background:var(--panel2);border:1px solid var(--line);color:var(--fg);border-radius:6px;padding:8px 10px;font-size:13px;outline:none}}
input:focus,select:focus{{border-color:var(--accent)}}
input{{min-width:240px}}
button{{background:var(--panel2);border:1px solid var(--line);color:var(--fg);border-radius:6px;padding:8px 14px;cursor:pointer;font-size:13px}}
button:hover{{border-color:var(--accent)}}
.wrap{{padding:0 28px 40px}}
table{{width:100%;border-collapse:collapse;margin-top:14px;font-size:12.5px}}
th{{position:sticky;top:0;background:var(--panel);color:var(--dim);text-align:left;padding:10px 8px;border-bottom:1px solid var(--line);cursor:pointer;white-space:nowrap;z-index:2}}
th:hover{{color:var(--accent)}}
td{{padding:8px;border-bottom:1px solid #2f3742;vertical-align:top}}
tr:hover td{{background:#222831}}
.en{{font-weight:600;max-width:230px}}
.zh{{color:var(--dim);max-width:140px}}
.tag{{display:inline-block;padding:1px 7px;border-radius:10px;font-size:10px;border:1px solid var(--line);color:var(--dim);white-space:nowrap}}
.tag.ok{{color:#7ee2a8;border-color:#2f6b47}}
.tag.warn{{color:#e5c07b;border-color:#6b5a2f}}
.muted{{color:#66707d;font-size:11px}}
.foot{{display:flex;justify-content:space-between;align-items:center;margin-top:16px;color:var(--dim);font-size:12px}}
.empty{{padding:40px;text-align:center;color:var(--dim)}}
</style></head><body>
<header>
<h1>潜在新增赛道清单 <span class="muted">({len(rows)} 条)</span></h1>
<div class="sub">筛选口径：有英文名 + 名称非邻近猜测 + 与现有赛道库质心距离 ≥ 3km。数据源：racetrack-resources (1).zip / centerlines.geojson</div>
<div class="stats">
<div class="stat"><b>{len(rows)}</b><span>潜在新增</span></div>
<div class="stat"><b>{zh_count}</b><span>已有中文名</span></div>
<div class="stat"><b>{sf_count}</b><span>带起终点</span></div>
<div class="stat"><b>{cal_count}</b><span>2026 赛历</span></div>
</div>
</header>
<div class="bar">
<input id="q" placeholder="搜索英文名 / 中文名 / 国家 / 布局说明…">
<select id="country"><option value="">全部国家</option>{opts(countries)}</select>
<select id="type"><option value="">全部类型</option>{opts(types)}</select>
<select id="kind"><option value="">全部名称来源</option>{opts(kinds)}</select>
<select id="status"><option value="">全部核对状态</option>{opts(statuses)}</select>
<button id="reset">重置</button>
</div>
<div class="wrap">
<table><thead><tr>
<th data-k="idx">#</th><th data-k="en">英文名</th><th data-k="zh">中文名</th><th data-k="country">国家</th>
<th data-k="type">类型</th><th data-k="status">状态</th><th data-k="calendar">26赛历</th>
<th data-k="length_km">长度km</th><th data-k="points">点数</th><th data-k="has_sf">起终点</th>
<th data-k="sf_source">起终点来源</th><th data-k="source">数据来源</th><th data-k="nearest_km">最近现库km</th>
</tr></thead><tbody id="body"></tbody></table>
<div class="foot"><span id="info"></span><span><button id="prev">上一页</button> <button id="next">下一页</button></span></div>
</div>
<script>
const DATA = {data};
let view = DATA.slice(), page = 0, sortKey = 'idx', asc = true;
const PAGE = 50;
const $ = id => document.getElementById(id);
const esc = v => String(v ?? '').replace(/[&<>"]/g, c => ({{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}})[c]);
function apply(){{
  const q = $('q').value.trim().toLowerCase();
  const c = $('country').value, t = $('type').value, k = $('kind').value, st = $('status').value;
  view = DATA.filter(r =>
    (!q || [r.en,r.zh,r.country,r.layout,r.nearest_name].join(' ').toLowerCase().includes(q)) &&
    (!c || r.country===c) && (!t || r.type===t) && (!k || r.name_kind===k) && (!st || r.status===st)
  );
  view.sort((a,b) => {{
    let x=a[sortKey], y=b[sortKey];
    if (typeof x==='number' && typeof y==='number') return asc ? x-y : y-x;
    x=String(x??''); y=String(y??'');
    return asc ? x.localeCompare(y) : y.localeCompare(x);
  }});
  page = 0; render();
}}
function render(){{
  const max = Math.max(1, Math.ceil(view.length/PAGE));
  if (page>=max) page=max-1;
  const slice = view.slice(page*PAGE,(page+1)*PAGE);
  $('body').innerHTML = slice.length ? slice.map(r => `<tr>
<td class="muted">${{r.idx}}</td>
<td class="en" title="${{esc(r.layout)}}">${{esc(r.en)}}</td>
<td class="zh">${{esc(r.zh) || '<span class="muted">—</span>'}}</td>
<td>${{esc(r.country)}}</td><td>${{esc(r.type)}}</td>
<td><span class="tag ${{r.status==='on-2026-calendar'?'ok':(r.status==='unverified'?'warn':'')}}">${{esc(r.status)}}</span></td>
<td>${{r.calendar && !['false','0','no'].includes(String(r.calendar).toLowerCase()) ? '<span class="tag ok">是</span>' : ''}}</td>
<td>${{esc(r.length_km)}}</td><td>${{esc(r.points)}}</td>
<td>${{r.has_sf==='是' ? '<span class="tag ok">有</span>' : '<span class="muted">—</span>'}}</td>
<td class="muted">${{esc(r.sf_source)}}</td><td class="muted">${{esc(r.source)}}</td>
<td>${{esc(r.nearest_km)}}</td></tr>`).join('') : '<tr><td colspan="13" class="empty">没有匹配的赛道</td></tr>';
  $('info').textContent = `第 ${{view.length ? page*PAGE+1 : 0}}–${{Math.min((page+1)*PAGE,view.length)}} 条 / 共 ${{view.length}} 条（第 ${{page+1}}/${{max}} 页）`;
}}
['q','country','type','kind','status'].forEach(id => $(id).addEventListener('input', apply));
$('reset').onclick = () => {{ ['q','country','type','kind','status'].forEach(id => $(id).value=''); apply(); }};
document.querySelectorAll('th').forEach(th => th.onclick = () => {{
  const k = th.dataset.k;
  if (sortKey===k) asc=!asc; else {{ sortKey=k; asc=true; }}
  apply();
}});
$('prev').onclick = () => {{ if(page>0){{page--;render();}} }};
$('next').onclick = () => {{ if((page+1)*PAGE<view.length){{page++;render();}} }};
apply();
</script></body></html>'''
    html_path = os.path.join(OUT_DIR, 'potential_new_tracks.html')
    with open(html_path, 'w', encoding='utf-8') as f:
        f.write(page)

    print('潜在新增', len(rows), '条')
    print('CSV :', csv_path)
    print('HTML:', html_path)
    print('有中文名', zh_count, '带起终点', sf_count, '2026赛历', cal_count)
    from collections import Counter
    print('国家TOP10:', Counter(r['country'] for r in rows).most_common(10))
    print('类型:', Counter(r['type'] for r in rows).most_common(10))
    print('状态:', Counter(r['status'] for r in rows).most_common())


if __name__ == '__main__':
    main()
