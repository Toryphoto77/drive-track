#!/usr/bin/env python3
"""赛道分享码(DTTRK1)回流审核工具 — 把用户发来的赛道包并入库。

工作流（零后端，用户主动把分享码发给你）：
  用户 APP → 复制分享码 DTTRK1-… → 发给你
  你：
    1) 预览：python3 tools/review_track_sharecode.py preview <码或文件>
    2) 收录：python3 tools/review_track_sharecode.py accept  <码或文件> [新名称]
    3) 推送 data/ 到仓库（不升 APP 版本），APP 内点检查更新即可见

校验规则与 lib/track_library.dart 的 decodeTrackShareCode 完全一致：
  - 前缀 DTTRK1-，最后一个 '-' 之后是 8 位校验和
  - 校验和 = base64url(JSON UTF-8 字节) 的 h=(h*31+b)&0xFFFFFFFF
  - 解码后 id/nameCn 非空，且 centerline 非空或 start 非空

红线：
  - 收录时 verification 强制 pending，isUserTrack=False，写审核备注；
    绝不覆盖已有官方包（id 冲突直接拒绝）。
  - 只改 data/packages/*.json 与 manifest，不碰 APP 代码与版本号。
  - manifest dataVersion 递增 patch 位；不推送，由调用方决定何时推。
"""
import argparse
import base64
import datetime
import json
import os
import re
import sys

PROJECT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA_DIR = os.path.join(PROJECT, 'data')
PKG_DIR = os.path.join(DATA_DIR, 'packages')
MANIFEST = os.path.join(DATA_DIR, 'tracks-manifest.json')
RAW_BASE = 'https://raw.githubusercontent.com/Toryphoto77/drive-track/main/data/packages'
PREFIX = 'DTTRK1-'


def checksum(raw: bytes) -> str:
    h = 0
    for b in raw:
        h = (h * 31 + b) & 0xFFFFFFFF
    return format(h, '08x')


def decode(code: str) -> dict:
    text = code.strip()
    # 允许直接给文件路径：读文件内容（用户可把分享码存成 txt 发来）
    if os.path.isfile(text):
        with open(text, encoding='utf-8') as f:
            text = f.read().strip()
    if not text.startswith(PREFIX):
        raise ValueError('分享码格式错误：必须以 DTTRK1- 开头')
    rest = text[len(PREFIX):]
    sep = rest.rfind('-')
    if sep <= 0 or sep >= len(rest) - 1:
        raise ValueError('分享码格式错误：缺少校验和分隔符')
    body, sum_part = rest[:sep], rest[sep + 1:]
    try:
        pad = (4 - len(body) % 4) % 4
        raw = base64.urlsafe_b64decode(body + '=' * pad)
    except Exception as e:
        raise ValueError(f'base64url 解码失败：{e}')
    if checksum(raw) != sum_part.lower():
        raise ValueError('校验和不符：分享码可能被截断或改动')
    try:
        j = json.loads(raw.decode('utf-8'))
    except Exception as e:
        raise ValueError(f'JSON 解析失败：{e}')
    if not isinstance(j, dict):
        raise ValueError('不是赛道包对象')
    if not j.get('id') or not j.get('nameCn'):
        raise ValueError('缺少 id 或 nameCn')
    if not j.get('centerline') and not j.get('start'):
        raise ValueError('既无 centerline 也无 start，赛道包无效')
    return j


def describe(p: dict) -> str:
    cl = p.get('centerline') or []
    start = p.get('start')
    pts = cl if cl else ([start] if start else [])
    region = ''
    if pts:
        lats = [q['lat'] for q in pts if isinstance(q, dict) and 'lat' in q]
        lons = [q['lon'] for q in pts if isinstance(q, dict) and 'lon' in q]
        if lats and lons:
            region = f'{sum(lats)/len(lats):.4f}, {sum(lons)/len(lons):.4f}'
    return (f"  id       : {p.get('id')}\n"
            f"  名称     : {p.get('nameCn')} / {p.get('nameEn', '')}\n"
            f"  来源     : {p.get('source', '')} · {str(p.get('sourceDetail', ''))[:80]}\n"
            f"  中心线   : {len(cl)} 点 · 长度 {p.get('lengthM')} m\n"
            f"  中心点   : {region}\n"
            f"  弯角     : {len(p.get('corners') or [])} · 分段 {len(p.get('sectorPoints') or [])}\n"
            f"  原核对态 : {p.get('verification', '')} · {str(p.get('verificationNote', ''))[:100]}")


def cmd_preview(args):
    p = decode(args.code)
    print('分享码校验通过，解析结果：')
    print(describe(p))
    print('\n确认无误后用 accept 收录（收录后强制标 pending）。')


def cmd_accept(args):
    p = decode(args.code)
    pid = p['id']
    # id 冲突：官方包绝不覆盖
    conflict = os.path.exists(os.path.join(PKG_DIR, f'{pid}.json'))
    if conflict and not args.replace:
        print(f'拒绝：包 id "{pid}" 已存在，默认不覆盖官方包。', file=sys.stderr)
        print('如确需替换，请加 --replace 并人工确认旧包内容。', file=sys.stderr)
        return 2
    if args.new_name:
        p['nameCn'] = args.new_name
    date = datetime.date.today().isoformat()
    p['verification'] = 'pending'
    p['isUserTrack'] = False
    old_note = str(p.get('verificationNote') or '')
    p['verificationNote'] = (
        (old_note + '；' if old_note else '') +
        f'用户分享码回流收录 {date}，来源与几何待人工核对'
    )
    p['source'] = p.get('source') or 'user'
    p['version'] = int(p.get('version') or 0) + 1

    with open(MANIFEST, encoding='utf-8') as f:
        manifest = json.load(f)
    mp = {e['id']: e for e in manifest['packages']}
    mp[pid] = {
        'id': pid,
        'nameCn': p['nameCn'],
        'version': p['version'],
        'url': f'{RAW_BASE}/{pid}.json',
        'source': p['source'] if isinstance(p['source'], str) else 'user',
        'verification': 'pending',
    }
    with open(os.path.join(PKG_DIR, f'{pid}.json'), 'w', encoding='utf-8') as f:
        json.dump(p, f, ensure_ascii=False, indent=1)
    manifest['packages'] = sorted(mp.values(), key=lambda e: e['id'])
    dv = manifest.get('dataVersion') or 'V1.0.0'
    m = re.match(r'^(V?\d+)\.(\d+)\.(\d+)$', dv)
    manifest['dataVersion'] = (f'{m.group(1)}.{m.group(2)}.{int(m.group(3)) + 1}'
                               if m else dv + '.1')
    manifest['updatedAt'] = date
    with open(MANIFEST, 'w', encoding='utf-8') as f:
        json.dump(manifest, f, ensure_ascii=False, indent=1)
    print(f'已收录：{pid} · {p["nameCn"]}')
    print(f'dataVersion -> {manifest["dataVersion"]}，条目数 {len(manifest["packages"])}')
    print('下一步：核对几何/长度后改 verification=verified，再推送 data/ 到仓库。')
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest='cmd', required=True)
    pv = sub.add_parser('preview', help='只解码预览，不写入')
    pv.add_argument('code', help='分享码文本，或存有分享码的文件路径')
    pv.set_defaults(func=cmd_preview)
    ac = sub.add_parser('accept', help='校验后收录入库')
    ac.add_argument('code', help='分享码文本，或存有分享码的文件路径')
    ac.add_argument('new_name', nargs='?', help='可选：收录时改名')
    ac.add_argument('--replace', action='store_true', help='允许覆盖同 id 已有包')
    ac.set_defaults(func=cmd_accept)
    args = ap.parse_args()
    try:
        return args.func(args) or 0
    except ValueError as e:
        print(f'分享码无效：{e}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
