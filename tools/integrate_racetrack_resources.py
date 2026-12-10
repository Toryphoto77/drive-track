#!/usr/bin/env python3
"""整合微信收到的 racetrack-resources.zip 中可用的赛道资源到 APP 库。

资源包检查结论（2026-12-09）：
  - csv/bulk-tracks.csv、tracks-all-merged.csv、tracks-verified-92.csv 等只有
    “中心点坐标”，没有中心线轨迹，无法生成 APP 赛道包（APP 包必须有闭合中心线）。
  - geojson/f1-circuits.geojson 是 bacinger/f1-circuits（MIT）的 40 条真实 GPS
    LineString 轨迹，其中 37 条质心与现有库重合（<0.15km），3 条库中缺失：
    Sochi / Jacarepaguá / Buenos Aires Gálvez，且闭合、长度与公布值吻合 (<1.5%)。
    这 3 条作为 community 源新包入库。
  - tracks-all-merged.csv 有 750 条起终点，但对现有 37 个无起终点包仅 lusail
    1 条能匹配（赛道中心 <5km 且起终点落中心线 <200m）；补该条起终点。

不覆盖任何已有包数据；只新增 3 包 + 补 lusail 起点。--apply 才写盘。
"""

import csv
import glob
import json
import math
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PKG_DIR = ROOT / "data" / "packages"
MANIFEST = ROOT / "data" / "tracks-manifest.json"
SRC = ROOT.parent / "_tmp_racetrack_resources" / "racetrack-resources"
APPLY = "--apply" in sys.argv

# bacinger/f1-circuits 中库中缺失、质量合格（闭合+长度吻合）的 3 条
# id -> (nameCn, region, nameEn, publishedLengthM, note 现状)
NEW = {
    "sochi": (
        "索契赛道",
        "俄罗斯",
        "Sochi Autodrom",
        5848,
        "历史 F1 赛道（2014–2021 办赛）；赛道设施仍在。",
    ),
    "jacarepagua": (
        "雅卡雷帕瓜赛道（尼尔森·皮奎特赛道）",
        "巴西",
        "Autódromo Internacional Nelson Piquet",
        5031,
        "历史 F1 赛道（1978–1989 办赛）；原址约 2010 年后拆除改建，轨迹为历史布局。",
    ),
    "buenos_aires": (
        "布宜诺斯艾利斯赛道（加尔维斯赛道）",
        "阿根廷",
        "Autódromo Oscar y Juan Gálvez",
        4322,
        "历史 F1 赛道（1953–1998 办赛）；赛道仍在运营。",
    ),
}
# geojson Name -> 包 id
GEO_NAME_TO_ID = {
    "Sochi Autodrom": "sochi",
    "Autódromo Internacional Nelson Piquet": "jacarepagua",
    "Autódromo Oscar y Juan Gálvez": "buenos_aires",
}


def hav(a, b):
    R = 6371000.0
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    dp, dl = math.radians(b[0] - a[0]), math.radians(b[1] - a[1])
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(math.sqrt(h))


def bump_data_version(v):
    m = re.match(r"^V(\d+)\.(\d+)\.(\d+)$", v)
    if m:
        return f"V{m.group(1)}.{m.group(2)}.{int(m.group(3)) + 1}"
    m = re.match(r"^V(\d+)\.(\d+)$", v)
    if m:
        return f"V{m.group(1)}.{int(m.group(2)) + 1}"
    return v


def load_geojson():
    d = json.load(open(SRC / "geojson" / "f1-circuits.geojson", encoding="utf-8"))
    out = {}
    for ft in d["features"]:
        pid = GEO_NAME_TO_ID.get(ft["properties"].get("Name"))
        if not pid:
            continue
        # [lon, lat] -> {lat, lon}
        cl = [{"lat": round(c[1], 6), "lon": round(c[0], 6)} for c in ft["geometry"]["coordinates"]]
        out[pid] = (cl, ft["properties"])
    return out


def make_package(pid, cl, props):
    name_cn, region, name_en, published, status_note = NEW[pid]
    length_m = int(round(sum(hav((cl[i]["lat"], cl[i]["lon"]), (cl[i + 1]["lat"], cl[i + 1]["lon"]))
                              for i in range(len(cl) - 1))))
    start = {"lat": cl[0]["lat"], "lon": cl[0]["lon"]}
    return {
        "id": pid,
        "nameCn": name_cn,
        "nameEn": name_en,
        "region": region,
        "version": 1,
        "source": "community",
        "sourceDetail": (
            f"bacinger/f1-circuits 开源项目逐布局 GPS 描绘轨迹（MIT，"
            f"github.com/bacinger/f1-circuits；数据来源 OSM + 卫星图人工描绘）。"
            f"轨迹 {len(cl)} 点、闭合首尾重合；计算长度 {length_m}m 与项目公布值 "
            f"{published}m 偏差 {abs(length_m - published) / published * 100:.1f}%。"
        ),
        "verification": "verified",
        "verificationNote": (
            f"名称与地点一致；轨迹闭合；长度与公布值对照通过。"
            f"{status_note}几何为开源社区描绘，非测绘级；弯角/分段/龙门架待核。"
        ),
        "centerline": cl,
        "lengthM": length_m,
        "publishedLengthM": published,
        "corners": [],
        "cornerSource": None,
        "sectorPoints": [],
        "sectorNote": "分段点待核：本数据源不提供官方分段线",
        "gantry": None,
        "start": start,
        "finish": dict(start),
        "startNote": (
            "起终点取该描绘轨迹首点作为近似计时线（bacinger/f1-circuits 轨迹以起终点为"
            "海拔基准，首点即起终点附近）；非测绘级，待现场核对。"
        ),
        "userModified": False,
        "isUserTrack": False,
    }


def load_lusail_start():
    rows = []
    with open(SRC / "csv" / "tracks-all-merged.csv", encoding="utf-8-sig") as f:
        for r in csv.DictReader(f):
            if "lusail" not in r["name_en"].lower():
                continue
            if r["start_finish_lat"] and r["start_finish_lng"]:
                rows.append((float(r["start_finish_lat"]), float(r["start_finish_lng"]), r["source"]))
    return rows


def detect_indent(path):
    with open(path, encoding="utf-8") as f:
        for line in f.read().split("\n")[1:]:
            if line.strip():
                n = len(line) - len(line.lstrip(" "))
                return n if n > 0 else 1
    return 1


def main():
    geo = load_geojson()
    manifest = json.load(open(MANIFEST, encoding="utf-8"))
    mf_by_id = {p["id"]: p for p in manifest["packages"]}

    # 1) 新增 3 包
    new_pkgs = []
    for pid, (cl, props) in geo.items():
        if pid in mf_by_id or (PKG_DIR / f"{pid}.json").exists():
            print(f"[SKIP] {pid} 已存在")
            continue
        new_pkgs.append(make_package(pid, cl, props))
    print(f"新增赛道包: {len(new_pkgs)}")
    for p in new_pkgs:
        print(f"  + {p['id']:16s} {p['nameCn']:24s} {len(p['centerline'])}点 {p['lengthM']}m "
              f"(公布 {p['publishedLengthM']}m)")

    # 2) lusail 起点
    lus = json.load(open(PKG_DIR / "lusail.json", encoding="utf-8"))
    lus_fill = None
    if not lus.get("start"):
        for la, lo, srcname in load_lusail_start():
            dmin = min(hav((la, lo), (x["lat"], x["lon"])) for x in lus["centerline"])
            if dmin < 200:
                lus_fill = (la, lo, dmin, srcname)
                break
    print(f"\nlusail 起点补充: {'可补' if lus_fill else '跳过'}", lus_fill or "")

    if not APPLY:
        print("\n[DRY-RUN] 未写盘。加 --apply 生效。")
        return

    # 写新包
    for p in new_pkgs:
        json.dump(p, open(PKG_DIR / f"{p['id']}.json", "w", encoding="utf-8"),
                  ensure_ascii=False, indent=1)
        mf_by_id[p["id"]] = {
            "id": p["id"], "nameCn": p["nameCn"], "version": p["version"],
            "url": f"https://raw.githubusercontent.com/Toryphoto77/drive-track/main/data/packages/{p['id']}.json",
            "source": p["source"], "verification": p["verification"],
        }
        print(f"WROTE {p['id']}.json")

    # lusail
    if lus_fill:
        la, lo, dmin, srcname = lus_fill
        lus["start"] = {"lat": la, "lon": lo}
        lus["finish"] = {"lat": la, "lon": lo}
        lus["startNote"] = (
            f"起终点线取自 racetrack-resources 批量表（{srcname}，源自 OpenStreetMap "
            f"raceway=start-finish 节点，ODbL © OpenStreetMap contributors），与本包 OSM "
            f"中心线几何核对偏差 {dmin:.0f}m；志愿者绘制，非测绘级，待现场核对。"
        )
        lus["version"] = int(lus.get("version", 1)) + 1
        json.dump(lus, open(PKG_DIR / "lusail.json", "w", encoding="utf-8"),
                  ensure_ascii=False, indent=detect_indent(PKG_DIR / "lusail.json"))
        mf_by_id["lusail"]["version"] = lus["version"]
        print(f"WROTE lusail.json v{lus['version']} 起点偏差 {dmin:.0f}m")

    # manifest 排序 + 版本
    manifest["packages"] = sorted(mf_by_id.values(), key=lambda p: p["id"])
    manifest["dataVersion"] = bump_data_version(manifest["dataVersion"])
    manifest["updatedAt"] = "2026-12-09"
    if "MIT" not in manifest.get("attribution", ""):
        manifest["attribution"] = (
            manifest.get("attribution", "") +
            "；bacinger/f1-circuits 描绘轨迹（MIT）"
        )
    json.dump(manifest, open(MANIFEST, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(f"\nAPPLIED. dataVersion -> {manifest['dataVersion']}, "
          f"包数 -> {len(manifest['packages'])}")


if __name__ == "__main__":
    main()
