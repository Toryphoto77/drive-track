#!/usr/bin/env python3
"""用 PinIt Cam 开放电路数据(ODbL)补录赛道包起终点线。

数据源：https://pinit.cam/data/pinit-circuits.zip （ODbL 1.0，© OpenStreetMap contributors）
下载后解压到 .workbuddy/tmp/pinit/ 再运行本脚本。

匹配判据（必须同时满足，避免误配）：
  1. 名称匹配：包 id/nameEn 归一化后与 PinIt id/name/searchAliases 有交集或子串关系；
  2. 几何验证：PinIt startFinish 点到本包 centerline 的最近距离 < 200m
     （起终点线应落在赛道线上；0-15m 为最佳）。

不覆盖已有外部实测校正（startNote 含 track-atlas/校正/新增 等），那些精度更高。
--apply 才写盘；默认 dry-run 只打印。
写盘时：更新 start/finish/startNote，包 version+1，manifest 对应 version 同步，
dataVersion 递增小版本。分段(sectorPoints/sectorNote)一律不动。
"""

import glob
import json
import math
import re
import sys
from pathlib import Path


def detect_indent(path):
    """探测文件实际缩进宽度（仓库里 1 空格 / 2 空格两种都有），避免 json.dump 全文件重排。"""
    with open(path, encoding="utf-8") as f:
        lines = f.read().split("\n")
    for line in lines[1:]:
        if line.strip():
            n = len(line) - len(line.lstrip(" "))
            return n if n > 0 else 1
    return 1

ROOT = Path(__file__).resolve().parent.parent
PKG_DIR = ROOT / "data" / "packages"
MANIFEST = ROOT / "data" / "tracks-manifest.json"
PINIT_DIR = ROOT / ".workbuddy" / "tmp" / "pinit"
APPLY = "--apply" in sys.argv

# 已有更高精度来源的 note 标记，不覆盖
KEEP_MARKERS = ("track-atlas", "校正", "新增", "实测", "已校正")


def hav(a, b, c, d):
    R = 6371000.0
    p1, p2 = math.radians(a), math.radians(c)
    dp, dl = math.radians(c - a), math.radians(d - b)
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(math.sqrt(h))


def pt(x):
    if isinstance(x, dict):
        return x.get("lat"), x.get("lon", x.get("lng"))
    if isinstance(x, (list, tuple)) and len(x) >= 2:
        return x[0], x[1]
    return None, None


def norm(s):
    s = str(s).lower()
    s = re.sub(r"[^a-z0-9\u4e00-\u9fff]+", " ", s)
    return " ".join(s.split())


def load_pinit():
    out = []
    for f in glob.glob(str(PINIT_DIR / "*.json")):
        if f.endswith("tracks_index.json"):
            continue
        d = json.load(open(f, encoding="utf-8"))
        if not isinstance(d, dict) or not d.get("startFinish"):
            continue
        la, lo = pt(d["startFinish"])
        if la is None:
            continue
        names = set(
            [norm(d.get("id", "")), norm(d.get("name", ""))]
            + [norm(a) for a in d.get("searchAliases", [])]
        )
        out.append(
            {
                "id": d["id"],
                "lat": la,
                "lon": lo,
                "heading": d["startFinish"].get("headingDeg"),
                "names": names,
            }
        )
    return out


def name_score(pkg, p):
    key, en = norm(pkg["id"]), norm(pkg.get("nameEn", ""))
    best = 0
    for n in p["names"]:
        if not n:
            continue
        if n == key or n == en:
            best = max(best, 2)
        elif len(n) >= 5 and (n in en or n in key):
            best = max(best, 1)
        elif len(en) >= 5 and en in n:
            best = max(best, 1)
    return best


def line_dist(cl, la, lo):
    pts = [pt(x) for x in cl]
    pts = [(a, b) for a, b in pts if a is not None]
    if not pts:
        return 1e9
    return min(hav(la, lo, a, b) for a, b in pts)


def bump_data_version(v):
    m = re.match(r"^V(\d+)\.(\d+)\.(\d+)$", v)
    if m:
        return f"V{m.group(1)}.{m.group(2)}.{int(m.group(3)) + 1}"
    m = re.match(r"^V(\d+)\.(\d+)$", v)
    if m:
        return f"V{m.group(1)}.{int(m.group(2)) + 1}"
    return v


def main():
    pinit = load_pinit()
    print(f"PinIt 有起终点数据: {len(pinit)}")
    manifest = json.load(open(MANIFEST, encoding="utf-8"))
    mf_by_id = {p["id"]: p for p in manifest["packages"]}

    changed = []
    skipped = []
    for f in sorted(glob.glob(str(PKG_DIR / "*.json"))):
        d = json.load(open(f, encoding="utf-8"))
        note = d.get("startNote", "") or ""
        # 已有外部实测校正的，保留
        if any(k in note for k in KEEP_MARKERS):
            continue
        cl = d.get("centerline") or []
        best = None
        for p in pinit:
            ns = name_score(d, p)
            if ns == 0:
                continue
            dd = line_dist(cl, p["lat"], p["lon"])
            if dd >= 200:
                continue
            score = (ns, -dd)
            if best is None or score > best[0]:
                best = (score, p, dd)
        if best is None:
            continue
        _, p, dd = best
        old = d.get("start")
        # 已有官方 role=start 的，精度已够，不覆盖
        if old and "role=start" in note:
            continue
        changed.append(
            {
                "file": f,
                "id": d["id"],
                "name": d["nameCn"],
                "pinit_id": p["id"],
                "dist": dd,
                "lat": p["lat"],
                "lon": p["lon"],
                "heading": p["heading"],
                "old": old,
                "note": note,
                "pkg": d,
            }
        )

    print(f"\n可补录: {len(changed)}  (其中缺口 {sum(1 for c in changed if not c['old'])}, "
          f"纠正占位 {sum(1 for c in changed if c['old'])})")
    for c in sorted(changed, key=lambda x: x["dist"]):
        tag = "缺口" if not c["old"] else "纠正"
        print(f"  {tag} {c['dist']:6.1f}m {c['id']:26} {c['name']:18} <- {c['pinit_id']}")

    if not APPLY:
        print("\n[DRY-RUN] 未写盘。加 --apply 生效。")
        return

    for c in changed:
        d = c["pkg"]
        sf_note = (
            f"起终点线取自 PinIt Cam 开放电路数据（{c['pinit_id']}，"
            f"ODbL 1.0 © OpenStreetMap contributors），与本包 OSM 中心线几何核对"
            f"偏差 {c['dist']:.1f}m；起终点线为志愿者绘制，非测绘级，待现场核对。"
        )
        d["start"] = {"lat": c["lat"], "lon": c["lon"]}
        d["finish"] = {"lat": c["lat"], "lon": c["lon"]}
        d["startNote"] = sf_note
        d["version"] = int(d.get("version", 1)) + 1
        indent = detect_indent(c["file"])
        json.dump(d, open(c["file"], "w", encoding="utf-8"), ensure_ascii=False, indent=indent)
        mf = mf_by_id.get(c["id"])
        if mf:
            mf["version"] = d["version"]
        print(f"WROTE {c['id']} v{d['version']}")

    manifest["dataVersion"] = bump_data_version(manifest["dataVersion"])
    manifest["updatedAt"] = "2026-12-09"
    json.dump(manifest, open(MANIFEST, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(f"\nAPPLIED. dataVersion -> {manifest['dataVersion']}, updatedAt -> 2026-12-09")


if __name__ == "__main__":
    main()
