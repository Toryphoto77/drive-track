#!/usr/bin/env python3
"""录入中汽摩联（CAMF）认证卡丁车场名单（2026-12-18 版）。

口径：
- 名称 / 城市 / 认证级别 / 官方赛道长度 一律以中汽摩联官网公告为准：
  《国际汽联卡丁车委员会和中汽摩联认证的国际、国内卡丁车赛车场名单》
  https://www.autosports.org.cn/bulletin/2026/1218/719879.html
- 几何只来自 OSM（ODbL）。已有 OSM 轮廓且长度与名单吻合（误差 <2%）的，
  补真名 + 官方长度（publishedLengthM），几何不动。
- 官方不公开经纬度中心线，OSM 也暂缺的场馆：先建「名录壳包」
  （source=pending，lengthM=0，centerline=[]），只登记官方信息，
  轮廓等实测（App 建赛录制）或卫星影像描摹后再补，绝不编造坐标。
- 核对状态一律 pending；manifest dataVersion 递增，updatedAt 取当天。

用法：python3 tools/ingest_camf_kart_tracks.py
"""
from __future__ import annotations

import datetime
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PKG_DIR = ROOT / "data" / "packages"
MANIFEST = ROOT / "data" / "tracks-manifest.json"
RAW_BASE = "https://raw.githubusercontent.com/Toryphoto77/drive-track/main/data/packages"

CAMF_TITLE = "中汽摩联《国际汽联卡丁车委员会和中汽摩联认证的国际、国内卡丁车赛车场名单》（2026-12-18）"
CAMF_URL = "https://www.autosports.org.cn/bulletin/2026/1218/719879.html"

# 名单 15 家：(序号, 名称, 城市, 级别, 官方长度 m, 壳包 id 或 None, 壳包英文名)
CAMF = [
    (1, "上海卡丁车世界", "上海", "国际（更新中）", 1234, None, "Shanghai Karting World"),
    (2, "上海流光速宝山卡丁车场", "上海", "国际", 1005, "camf_shanghai_baoshan", ""),
    (3, "北京温榆河国际卡丁车场", "北京", "国际", 1166, "camf_beijing_wenyuhe", ""),
    (4, "天津极速星城卡丁车场", "天津", "国际", 1101, "camf_tianjin_jisuxingcheng", ""),
    (5, "广东从化国际赛车场", "广东从化", "国际/国内", 1156, "camf_guangzhou_conghua", ""),
    (6, "太仓极速星辰卡丁车场", "江苏太仓", "国际", 1200, "camf_taicang_jisuxingchen", ""),
    (7, "株洲国际卡丁车赛车场", "湖南株洲", "国内", 1047, "camf_hunan_zhuzhou", ""),
    (8, "石家庄国际卡丁车赛车场", "河北石家庄", "国内", 1439, "camf_shijiazhuang", ""),
    (9, "北京胜道博越卡丁车场", "北京", "国内", 1200, None, ""),
    (10, "湖北荆州国际卡丁车场", "湖北荆州", "国内", 966, "camf_hubei_jingzhou", ""),
    (11, "湖北国际卡丁车赛车场", "湖北孝感", "国内", 1224, "camf_hubei_xiaogan", ""),
    (12, "成都天府国际卡丁车场", "四川成都", "国内", 1067, None, ""),
    (13, "重庆长嘉国际卡丁车场", "重庆", "国内", 1118, "camf_chongqing_changjia", ""),
    # 14/15 已由 GPS 实测轨迹并入已有包（kart_osm_610059705 / kart_osm_756106332），
    # 不再单独建壳包，见 tools/ingest_kart_gps_tracks.py
    (14, "广东三水卡丁车赛车场", "广东三水", "国内", 1108, None, ""),
    (15, "深圳沙井极速卡丁车场", "广东深圳", "国内", 1200, None, ""),
]

# 已有 OSM 轮廓、名字/长度可对上名单的包：id -> 名单序号
OSM_MATCH = {
    "motor_osm_329189199": 1,   # 上海卡丁车世界（OSM 计算 1235 m vs 名单 1234 m）
    "motor_osm_1570741719": 12,  # 成都天府国际卡丁车场（OSM 计算 1053 m vs 名单 1067 m）
}

# 只加备注、不改名的疑似同址包：id -> (序号, 备注)
NOTE_ONLY = {
    "kart_osm_1001776296": (9, "疑似对应名单第 9 项「北京胜道博越卡丁车场」（1200 m）；本包 OSM 计算 1404 m，"
                              "可能为不同年份布局或含维修区通道，名称与长度待现场核对"),
}

# 株洲卡丁车场公开位置（场馆中心，用于名录壳包定位；非中心线）
ZHUZHOU_POI = {"lat": 27.820535, "lon": 113.061943}

HUNAN_NOTE = (
    "官方参数（湖南国际赛车场官网 / 株洲高新发布）：全长 1.048 km，宽 8-11 m，14 个弯道（6 左 8 右），"
    "顺时针，最长直道 182 m，最小中心线半径约 8 m，4 上坡 6 下坡，设计最高时速 118.98 km/h；"
    "中汽摩联 2026-12-18 名单列为国内认证 1047 m。官方未公开经纬度中心线，"
    "本包暂只登记官方信息，轮廓待实车录制或用卫星影像描摹后补充。"
)


def shell_package(seq: int) -> dict:
    _, name, city, level, length, pid, name_en = CAMF[seq - 1]
    is_zz = pid == "camf_hunan_zhuzhou"
    note = (
        f"已录入{CAMF_TITLE}第 {seq} 项：{level}认证，官方赛道长度 {length} m。"
        "官方未公开经纬度中心线；轮廓待实测（App 建赛录制）或卫星影像描摹后补充，"
        "弯角 / 分段 / 龙门架待核。"
    )
    if is_zz:
        note = HUNAN_NOTE
    return {
        "id": pid,
        "nameCn": name,
        "nameEn": name_en,
        "region": city,
        "version": 1,
        "source": "pending",
        "sourceDetail": f"{CAMF_TITLE} 第 {seq} 项（{level}，{length} m）；{CAMF_URL}",
        "verification": "pending",
        "verificationNote": note,
        "centerline": [],
        "lengthM": 0,
        "publishedLengthM": length,
        "corners": [],
        "cornerSource": None,
        "sectorPoints": [],
        "sectorNote": "分段点待核：暂无中心线几何",
        "gantry": None,
        "start": dict(ZHUZHOU_POI) if is_zz else None,
        "finish": dict(ZHUZHOU_POI) if is_zz else None,
        "startNote": "场馆位置（公开资料坐标，非计时线）；起终点线待有轮廓后现场核对" if is_zz else "",
        "userModified": False,
        "isUserTrack": False,
    }


def main() -> int:
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    by_id = {p["id"]: p for p in manifest["packages"]}
    changed = 0

    # 1) 已有 OSM 轮廓：补官方名称与官方长度
    for pid, seq in OSM_MATCH.items():
        path = PKG_DIR / f"{pid}.json"
        if not path.exists():
            print(f"missing package {pid}, skip")
            continue
        _, name, city, level, length, _, name_en = CAMF[seq - 1]
        pkg = json.loads(path.read_text(encoding="utf-8"))
        calc = pkg.get("lengthM") or 0
        pkg["nameCn"] = name
        if name_en:
            pkg["nameEn"] = name_en
        pkg["region"] = city
        pkg["publishedLengthM"] = length
        pkg["version"] = int(pkg.get("version") or 1) + 1
        pkg["source"] = "osm"
        pkg["verification"] = "pending"
        pkg["sourceDetail"] = (
            f"{pkg.get('sourceDetail', '')}；名称与官方长度校正自{CAMF_TITLE}第 {seq} 项"
            f"（{level}认证，{length} m）"
        )
        pkg["verificationNote"] = (
            f"OSM 闭合中心线（ODbL，几何未改动）；计算长度 {calc} m，官方名单 {length} m"
            f"（偏差 {calc - length:+d} m，{level}认证）；起终点取中心线首点作为临时计时线，位置待现场核对；"
            "弯角 / 分段 / 龙门架待核"
        )
        path.write_text(json.dumps(pkg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        entry = by_id.get(pid)
        if entry is not None:
            entry["nameCn"] = name
            entry["version"] = pkg["version"]
            if name_en:
                entry["nameEn"] = name_en
            entry["region"] = city
            entry["lengthM"] = calc
            entry["source"] = "osm"
            entry["verification"] = "pending"
        changed += 1
        print(f"updated {pid} -> {name} (OSM {calc} m / 官方 {length} m)")

    # 2) 疑似同址但只加备注
    for pid, (seq, note) in NOTE_ONLY.items():
        path = PKG_DIR / f"{pid}.json"
        if not path.exists():
            continue
        pkg = json.loads(path.read_text(encoding="utf-8"))
        if "疑似对应名单" in (pkg.get("verificationNote") or ""):
            continue
        pkg["verificationNote"] = f"{pkg.get('verificationNote', '')}；{note}".strip("；")
        pkg["version"] = int(pkg.get("version") or 1) + 1
        path.write_text(json.dumps(pkg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        entry = by_id.get(pid)
        if entry is not None:
            entry["version"] = pkg["version"]
        changed += 1
        print(f"noted {pid} -> CAMF #{seq}")

    # 3) 名录壳包
    for seq, name, city, level, length, pid, _ in CAMF:
        if not pid or (PKG_DIR / f"{pid}.json").exists():
            continue
        pkg = shell_package(seq)
        (PKG_DIR / f"{pid}.json").write_text(
            json.dumps(pkg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        entry = {
            "id": pid,
            "nameCn": name,
            "lengthM": 0,
            "verification": "pending",
            "url": f"{RAW_BASE}/{pid}.json",
            "source": "pending",
            "version": 1,
            "region": city,
            "publishedLengthM": length,
        }
        manifest["packages"].append(entry)
        by_id[pid] = entry
        changed += 1
        print(f"created shell {pid} -> {name} ({level}, {length} m)")

    if changed:
        # dataVersion 递增
        ver = manifest.get("dataVersion", "V1.5.10")
        try:
            major, minor, patch = ver.lstrip("V").split(".")
            manifest["dataVersion"] = f"V{major}.{minor}.{int(patch) + 1}"
        except Exception:
            manifest["dataVersion"] = "V1.5.11"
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
