#!/usr/bin/env python3
"""用 Open Racetrack DB 的 ODbL 计时数据补录赛道包起终点线。

数据源：https://github.com/markthebault/open-racetrack-db （ODbL 1.0，© OpenStreetMap contributors）
依赖：先运行一次下载，把 data/timing.json 与 data/index.json 放到 .workbuddy/tmp/：
  ordb_timing.json / ordb_index.json
（ORDB 坐标为 [lon, lat] 顺序，本脚本统一转成 {lat, lon}。）

匹配判据（必须同时满足，避免误配）：
  1. 场地名称匹配：包 id/nameEn 归一化后与 ORDB venue name/aliases 有交集或子串关系；
  2. 布局语义：同一场地多布局时按 LAYOUT_HINT 指定；无指定时取距离最近者；
  3. 几何验证：计时点到本包 centerline 最近距离 < MAX_DIST_M，默认 100m。

不覆盖已有外部实测校正（startNote 含 track-atlas/校正/实测等），那些精度更高。
只针对两类目标：start 为 null 的缺口；startNote 明确为“中心线首点占位”的临时线。
--apply 才写盘；默认 dry-run 只打印。
写盘：更新 start/finish/startNote（含 ODbL 署名），包 version+1，manifest 版本同步，
dataVersion 小版本递增。分段(sectorPoints/sectorNote)一律不动。
"""

import glob
import json
import math
import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PKG_DIR = ROOT / "data" / "packages"
MANIFEST = ROOT / "data" / "tracks-manifest.json"
TMP = ROOT / ".workbuddy" / "tmp"
APPLY = "--apply" in sys.argv

MAX_DIST_M = 100.0
KEEP_MARKERS = ("track-atlas", "校正", "新增", "实测", "已校正", "PinIt", "OSM role=start")
PLACEHOLDER_MARKERS = ("首点", "临时", "占位")

# 同一场地多布局时的语义指定：包 id -> 首选布局 id（大小写不敏感，命中其一）
# 说明：默认按距离最近选，但这些场地的“最近布局”属于不同布局的起终点，必须按语义纠正。
LAYOUT_HINT = {
    "nurburgring": ["grand-prix", "gp-without-mb-arena", "sprintstrecke"],
    "yas_marina": ["yas-marina-gp", "yas-marina-gp-corkscrew"],
    "indianapolis": ["indianapolis-motor-speedway-indy"],
    "bahrain": ["bahrain-international-circuit-inner"],  # GP 官方点偏离我方中心线198m，inner起点16m且同线
    "lausitzring": ["lausitzring-gp", "lausitzring-2-mile"],
    "dubai_autodrome": ["dubai-autodrome-club-circuit", "dubai-autodrome-hill"],
    "korea": ["korea-international-circuit"],
    "miami": ["miami-gp"],
}


def detect_indent(path):
    with open(path, encoding="utf-8") as f:
        lines = f.read().split("\n")
    for line in lines[1:]:
        if line.strip():
            n = len(line) - len(line.lstrip(" "))
            return n if n > 0 else 1
    return 1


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


def bump_data_version(v):
    m = re.match(r"^V(\d+)\.(\d+)\.(\d+)$", v)
    if m:
        return f"V{m.group(1)}.{m.group(2)}.{int(m.group(3)) + 1}"
    m = re.match(r"^V(\d+)\.(\d+)$", v)
    if m:
        return f"V{m.group(1)}.{int(m.group(2)) + 1}"
    return v


def name_hit(pkg, names):
    key = norm(pkg.get("id", ""))
    en = norm(pkg.get("nameEn", ""))
    for n in names:
        if not n:
            continue
        if n == key or n == en:
            return 2
        if len(n) >= 5 and (n in en or n in key):
            return 1
        if len(en) >= 5 and en in n:
            return 1
    return 0


def main():
    timing = json.load(open(TMP / "ordb_timing.json", encoding="utf-8"))
    index = json.load(open(TMP / "ordb_index.json", encoding="utf-8"))["tracks"]

    venues = defaultdict(list)
    for key, v in timing.items():
        if "/" not in key:
            continue
        vid, layout = key.split("/", 1)
        s = v.get("start")
        if not s:
            continue
        # ORDB: [lon, lat] -> {lat, lon}
        venues[vid].append((layout, {"lat": s[1], "lon": s[0]}))

    venue_names = {
        v["id"]: set([norm(v.get("name", ""))] + [norm(a) for a in v.get("aliases", [])])
        for v in index
    }

    manifest = json.load(open(MANIFEST, encoding="utf-8"))
    mf = {p["id"]: p for p in manifest["packages"]}

    changes = []
    for f in sorted(glob.glob(str(PKG_DIR / "*.json"))):
        d = json.load(open(f, encoding="utf-8"))
        note = d.get("startNote", "")
        gap = not d.get("start")
        placeholder = any(m in note for m in PLACEHOLDER_MARKERS)
        if not gap and not placeholder:
            continue
        if not gap and any(m in note for m in KEEP_MARKERS):
            continue

        cl = [pt(x) for x in (d.get("centerline") or [])]
        cl = [(a, b) for a, b in cl if a is not None]
        if not cl:
            continue

        candidates = []
        for vid, layouts in venues.items():
            ns = name_hit(d, venue_names.get(vid, set()))
            if not ns:
                continue
            for layout, sf in layouts:
                dd = min(hav(sf["lat"], sf["lon"], a, b) for a, b in cl)
                candidates.append({"venue": vid, "layout": layout, "sf": sf, "d": dd, "ns": ns})
        if not candidates:
            continue

        # 语义布局优先：命中 LAYOUT_HINT 的候选优先，否则按距离
        hints = LAYOUT_HINT.get(d["id"], [])
        hinted = [c for c in candidates if any(h.lower() in c["layout"].lower() for h in hints)]
        pool = hinted if hinted else candidates
        pool = sorted(pool, key=lambda c: (c["d"], -c["ns"]))
        best = pool[0]
        if best["d"] >= MAX_DIST_M:
            continue

        changes.append({
            "file": f, "d": d, "best": best, "gap": gap, "hint": bool(hinted),
            "candidates": sorted(candidates, key=lambda c: c["d"])[:3],
        })

    print(f"可补录 {len(changes)} 条（缺口 {sum(1 for c in changes if c['gap'])} / 占位纠正 {sum(1 for c in changes if not c['gap'])}）")
    print("\n=== 明细 ===")
    for c in changes:
        d, b = c["d"], c["best"]
        tag = "缺口" if c["gap"] else "纠正"
        hint = " [语义布局]" if c["hint"] else ""
        alts = " | ".join(f"{x['layout']}:{x['d']:.0f}m" for x in c["candidates"])
        print(f"{tag} {d['id']:26} {d['nameCn']:16} <- {b['venue']}/{b['layout']} {b['d']:.1f}m{hint}  [{alts}]")

    if not APPLY:
        print("\n[dry-run] 加 --apply 才写盘")
        return

    for c in changes:
        d, b = c["d"], c["best"]
        sf = b["sf"]
        d["start"] = {"lat": sf["lat"], "lon": sf["lon"]}
        d["finish"] = {"lat": sf["lat"], "lon": sf["lon"]}
        d["startNote"] = (
            "起终点线来自 Open Racetrack DB（ODbL 1.0，© OpenStreetMap contributors）；"
            f"布局 {b['venue']}/{b['layout']}，距本赛道中心线 {b['d']:.0f}m"
        )
        d["version"] = int(d.get("version", 1)) + 1
        indent = detect_indent(c["file"])
        json.dump(d, open(c["file"], "w", encoding="utf-8"), ensure_ascii=False, indent=indent)

    for c in changes:
        pid = c["d"]["id"]
        if pid in mf:
            mf[pid]["version"] = c["d"]["version"]
    manifest["dataVersion"] = bump_data_version(manifest["dataVersion"])
    manifest["updatedAt"] = "2026-12-09"
    json.dump(manifest, open(MANIFEST, "w", encoding="utf-8"), ensure_ascii=False, indent=1)

    print(f"\n[APPLIED] 写入 {len(changes)} 条，dataVersion -> {manifest['dataVersion']}")


if __name__ == "__main__":
    main()
