#!/usr/bin/env python3
"""用第三方 GPS 实测轨迹补全 / 替换卡丁车赛道中心线。

背景：中汽摩联 2026-12-18 名单中多数卡丁车场官方不公开经纬度中心线，
OSM 也缺；但计时设备厂商与用户社区手里有真实刷圈轨迹。本脚本把已
核对过（叠加卫星影像贴合）的轨迹写进对应赛道包：

- 数据缓存在 tools/kart_gps_traces.json（WGS84，[lat,lon] 序列，已闭合）。
  来源只有两类：
  1) AiM Race Studio 3 官方 GPS 赛道库 export_rs3_tracks.zwd 内的 .kmb；
  2) iRapPro（用户上传的计时设备 .tkk 轨迹）。
  两者都是实车记录的 GPS 行车线，不是官方测绘中心线。
- 口径：
  * source=community（社区，第三方 GPS 轨迹），verification=pending（未实地复核），
    sourceDetail / verificationNote 写明来源文件、URL、点数、计算长度与官方长度偏差；
  * lengthM 取闭合中心线 haversine 计算值，publishedLengthM 保留官方名单长度；
  * 起终点取轨迹首点（计时起点）作临时计时线，startNote 注明待现场核对；
  * 绝不编造坐标，未找到真实轨迹的壳包保持空轮廓。
- 同一场馆已有 OSM 包（轮廓残缺或与实测同址）时，把轨迹并入已有包（保留其 id），
  并移除重复的名录壳包，避免库里同一场地出现多条条目。
- manifest dataVersion 递增，updatedAt 取当前 UTC+8 时间。

用法：python3 tools/ingest_kart_gps_tracks.py
"""
from __future__ import annotations

import datetime
import json
import math
from pathlib import Path

from ingest_camf_kart_tracks import CAMF, CAMF_TITLE, CAMF_URL

ROOT = Path(__file__).resolve().parents[1]
PKG_DIR = ROOT / "data" / "packages"
MANIFEST = ROOT / "data" / "tracks-manifest.json"
TRACES = Path(__file__).resolve().parent / "kart_gps_traces.json"
RAW_BASE = "https://raw.githubusercontent.com/Toryphoto77/drive-track/main/data/packages"

# trace key -> 目标包与口径
TARGETS = {
    "zhuzhou_aim": {
        "package": "camf_hunan_zhuzhou",
        "camfSeq": 7,
        "mode": "fill",
        "extraNote": (
            "官方参数（湖南国际赛车场官网 / 株洲高新发布）：宽 8-11 m，14 个弯道（6 左 8 右），顺时针，"
            "最长直道 182 m；iRapPro 另有同场地上传圈次 zhuzhou-168e0eed（246 点）计算 1005 m，"
            "与本轨迹相差 5 m，可相互印证；"
        ),
    },
    "baoshan_ira": {
        "package": "camf_shanghai_baoshan",
        "camfSeq": 2,
        "mode": "fill",
        "extraNote": (
            "中汽摩联 / FIA 名单为 1005 m；公开报道另有「1264 m、15 弯」说法（可能为多布局组合或旧数据），"
            "以名单 1005 m 为准并待核；轨迹仅一条，无第二来源互证；"
        ),
    },
    "sanshui_aim": {
        "package": "kart_osm_610059705",
        "camfSeq": 14,
        "mode": "merge",
        "remove": ["camf_foshan_sanshui"],
        "nameCn": "三水森林赛车场",
        "nameEn": "Sanshui Forest Karting Circuit",
        "region": "广东佛山",
        "extraNote": (
            "同场地原 OSM 轮廓仅 13 点 / 770 m（明显缺段），已由本轨迹替换；"
            "iRapPro 另有两圈 1027 m / 917 m（不同布局或小圈），待核；"
        ),
    },
    "sz_aim": {
        "package": "kart_osm_756106332",
        "camfSeq": 15,
        "mode": "merge",
        "remove": ["camf_shenzhen_shajing"],
        "region": "广东深圳",
        "extraNote": (
            "官方公开参数为 1200 m、14 弯、最长直道 170 m，实测行车线偏短约 19%，"
            "疑为行车线切弯或布局差异，待核；同场地另一条 OSM 轮廓（kart_osm_452430245，72 点 / 773 m）"
            "疑为短布局，保留备查；iRapPro「XTreme Speedway」与本轨迹同源（同点数、同长度）；"
        ),
    },
}


def haversine(a: tuple[float, float], b: tuple[float, float]) -> float:
    r = 6371008.8
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    dphi = p2 - p1
    dlmb = math.radians(b[1] - a[1])
    h = math.sin(dphi / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dlmb / 2) ** 2
    return 2 * r * math.asin(math.sqrt(h))


def ring_length(pts: list[tuple[float, float]]) -> int:
    return int(round(sum(haversine(a, b) for a, b in zip(pts, pts[1:]))))


def main() -> int:
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    by_id = {p["id"]: p for p in manifest["packages"]}
    traces = {s["key"]: s for s in json.loads(TRACES.read_text(encoding="utf-8"))["sources"]}
    changed = 0

    for key, cfg in TARGETS.items():
        tr = traces.get(key)
        if tr is None:
            print(f"missing trace {key}, skip")
            continue
        path = PKG_DIR / f"{cfg['package']}.json"
        if not path.exists():
            print(f"missing package {cfg['package']}, skip")
            continue
        pts = [(p[0], p[1]) for p in tr["points"]]
        if pts[0] != pts[-1]:
            pts.append(pts[0])
        raw = tr["points"]
        if raw[0] != raw[-1]:
            print(f"trace {key} not closed, skip")
            continue

        calc = ring_length(pts)
        seq = cfg["camfSeq"]
        _, camf_name, city, level, official, _, _ = CAMF[seq - 1]
        pkg = json.loads(path.read_text(encoding="utf-8"))
        old_len = int(pkg.get("lengthM") or 0)
        old_n = len(pkg.get("centerline") or [])
        old_source = pkg.get("source")
        old_detail = pkg.get("sourceDetail") or ""

        centerline = [{"lat": p[0], "lon": p[1]} for p in pts]
        pkg["nameCn"] = cfg.get("nameCn", pkg.get("nameCn") or camf_name)
        pkg["nameEn"] = cfg.get("nameEn", pkg.get("nameEn") or "")
        pkg["region"] = cfg.get("region", pkg.get("region") or city)
        pkg["version"] = int(pkg.get("version") or 1) + 1
        pkg["source"] = "community"
        pkg["verification"] = "pending"
        if cfg["mode"] == "fill":
            pkg["sourceDetail"] = (
                f"GPS 实测中心线：{tr['provider']}「{tr['entry']}」（{tr['datasetUrl']}）；"
                f"官方名称与官方长度来自{CAMF_TITLE} 第 {seq} 项（{level}，{official} m）；{tr['note']}"
            )
        else:
            note_old = f"原 OSM 轮廓（{old_n} 点，计算 {old_len} m）已替换" if old_source == "osm" else ""
            pkg["sourceDetail"] = (
                f"GPS 实测中心线：{tr['provider']}「{tr['entry']}」（{tr['datasetUrl']}）；"
                + (f"{note_old}；" if note_old else "")
                + f"官方名称与官方长度来自{CAMF_TITLE} 第 {seq} 项（{level}，{official} m）；{tr['note']}"
            )
        pct = (calc - official) / official * 100 if official else 0.0
        pkg["verificationNote"] = (
            f"第三方 GPS 轨迹闭合中心线（{tr['provider']}「{tr['entry']}」，{len(pts) - 1} 点），"
            f"计算长度 {calc} m；中汽摩联名单 {official} m（偏差 {calc - official:+d} m，{pct:+.1f}%）；"
            "轨迹为实车行车线，通常略短于按中心线 / 路缘量取的官方长度；"
            + cfg.get("extraNote", "")
            + "起终点取轨迹首点（计时起点）作为临时计时线，待现场核对；弯角 / 分段 / 龙门架待核；"
            "未实地复核，标为社区来源（待核对），不得当作官方测绘数据；"
            f"名单出处：{CAMF_URL}"
        )
        pkg["centerline"] = centerline
        pkg["lengthM"] = calc
        pkg["publishedLengthM"] = official
        pkg["sectorPoints"] = []
        pkg["sectorNote"] = "分段点待核：第三方 GPS 轨迹不含官方分段信息"
        pkg["start"] = dict(centerline[0])
        pkg["finish"] = dict(centerline[0])
        pkg["startNote"] = "起终点取 GPS 轨迹首点（计时起点）作为临时计时线，待现场核对；非官方计时线"

        path.write_text(json.dumps(pkg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

        entry = by_id.get(cfg["package"])
        if entry is None:
            entry = {"id": cfg["package"], "url": f"{RAW_BASE}/{cfg['package']}.json"}
            manifest["packages"].append(entry)
            by_id[cfg["package"]] = entry
        entry["nameCn"] = pkg["nameCn"]
        if pkg.get("nameEn"):
            entry["nameEn"] = pkg["nameEn"]
        entry["region"] = pkg["region"]
        entry["lengthM"] = calc
        entry["source"] = "community"
        entry["verification"] = "pending"
        entry["version"] = pkg["version"]
        entry["publishedLengthM"] = official
        changed += 1
        print(f"filled {cfg['package']} ({pkg['nameCn']}): {len(pts) - 1} pts, {calc} m vs official {official} m")

        # 移除重复壳包
        for rid in cfg.get("remove", []):
            rpath = PKG_DIR / f"{rid}.json"
            if rpath.exists():
                rpath.unlink()
            if rid in by_id:
                manifest["packages"] = [p for p in manifest["packages"] if p["id"] != rid]
                del by_id[rid]
                changed += 1
                print(f"removed duplicate package {rid} (merged into {cfg['package']})")

    if changed:
        ver = manifest.get("dataVersion", "V1.5.11")
        try:
            major, minor, patch = ver.lstrip("V").split(".")
            manifest["dataVersion"] = f"V{major}.{minor}.{int(patch) + 1}"
        except Exception:
            manifest["dataVersion"] = "V1.5.12"
        now = datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=8)))
        manifest["updatedAt"] = now.replace(microsecond=0).isoformat()
        MANIFEST.write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        print(f"manifest -> {manifest['dataVersion']} @ {manifest['updatedAt']} ({len(manifest['packages'])} packages)")
    print(f"done, changed={changed}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
