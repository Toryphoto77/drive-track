#!/usr/bin/env python3
"""给仍无几何的中汽摩联认证卡丁车场名录壳包补充公开文字参数。

只补文字，不编造经纬度：centerline 仍为空、lengthM 仍为 0、
source=pending、verification=pending；官方长度仍放 publishedLengthM。
公开资料（新闻 / 百科 / 赛事报道）与中汽摩联名单分别标注，
未经实地核实的一律写「待核」。

用法：python3 tools/enrich_camf_shell_details.py
"""
from __future__ import annotations

import datetime
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PKG_DIR = ROOT / "data" / "packages"
MANIFEST = ROOT / "data" / "tracks-manifest.json"

DETAILS = {
    "camf_beijing_wenyuhe": (
        "公开资料补充：全长 1166 m、18 个弯道（7 左 11 右）；2025 年 FIA 规则改革后亚洲首个 "
        "FIA Karting 1A 级认证卡丁车场；公众地址北京市朝阳区孙河乡来广营北路 9 号院。"
        "2026-12 卫星影像显示新场地已建成，尚未实地采集坐标，本包不填起终点。"
    ),
    "camf_tianjin_jisuxingcheng": (
        "公开资料补充（CKC 中国卡丁车锦标赛报道）：全长约 1101–1102 m、18 个弯道、顺时针，"
        "最大高差约 1.1 m；RaceChrono 赛道库另有「天津极速星辰」条目（2026-11 实测 GPS），"
        "名称与本名单「极速星城」用字不同，且无公开几何导出，待核。"
    ),
    "camf_guangzhou_conghua": (
        "公开资料补充（百度百科词条 64242042）：全长 1156.041 m、15 个弯道（10 右 5 左）、"
        "路面宽 8–10.85 m、最大直道约 150–170 m；RaceChrono 赛道库有「广州从化国际赛车场」条目"
        "（2026-11 实测 GPS），无公开几何导出。"
    ),
    "camf_taicang_jisuxingchen": (
        "公开资料补充：除中汽摩联名单 1200 m 外，未查到弯数 / 方向 / 宽度的权威文字记录；"
        "RaceChrono 有「太仓极速星辰」条目（2026-11 实测 GPS），AiM 官方库与 iRapPro 均无该场地，"
        "且无公开几何导出。"
    ),
    "camf_shijiazhuang": (
        "公开资料补充：全长 1439 m、16 个弯道（9 右 7 左）、顺时针；"
        "AiM 官方库 / iRapPro / RaceChrono 均未查到该场地轨迹，弯数与方向待现场核对。"
    ),
    "camf_hubei_jingzhou": (
        "公开资料补充：全长 966 m；RaceChrono 赛道库有「荆州国际赛车场」条目（2026-11 实测 GPS），"
        "无公开几何导出；弯数 / 方向待现场核对。"
    ),
    "camf_hubei_xiaogan": (
        "公开资料补充：全长 1224 m、17 个弯道；该场使用 MYLAPS X2 计时系统，但其赛道文件不公开；"
        "AiM / iRapPro / RaceChrono 均无该场地轨迹，弯数 / 方向待现场核对。"
    ),
    "camf_chongqing_changjia": (
        "公开资料补充：全长 1118 m；AiM 官方库 / iRapPro / RaceChrono 均未查到该场地轨迹，"
        "弯数 / 方向 / 详细地址待现场核对。"
    ),
}


def main() -> int:
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    by_id = {p["id"]: p for p in manifest["packages"]}
    changed = 0
    for pid, detail in DETAILS.items():
        path = PKG_DIR / f"{pid}.json"
        if not path.exists():
            print(f"missing {pid}, skip")
            continue
        pkg = json.loads(path.read_text(encoding="utf-8"))
        if "公开资料补充" in (pkg.get("verificationNote") or ""):
            continue
        # 只补文字，几何 / 长度 / 来源标志一律不动
        assert not pkg.get("centerline"), f"{pid} has centerline, refuse to touch"
        assert int(pkg.get("lengthM") or 0) == 0, f"{pid} has lengthM, refuse to touch"
        pkg["version"] = int(pkg.get("version") or 1) + 1
        pkg["sourceDetail"] = (
            (pkg.get("sourceDetail") or "")
            + "；补充参数来自公开资料（新闻 / 百科 / 赛事报道），非官方测绘文件，待核"
        )
        pkg["verificationNote"] = (
            (pkg.get("verificationNote") or "").rstrip("。")
            + "。"
            + detail
            + "以上文字参数未实地复核；轮廓待实车录制，起终点 / 弯角 / 分段 / 龙门架待核。"
        )
        path.write_text(json.dumps(pkg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        entry = by_id.get(pid)
        if entry is not None:
            entry["version"] = pkg["version"]
        changed += 1
        print(f"enriched {pid} -> {pkg['nameCn']} (v{pkg['version']})")

    if changed:
        ver = manifest.get("dataVersion", "V1.5.12")
        try:
            major, minor, patch = ver.lstrip("V").split(".")
            manifest["dataVersion"] = f"V{major}.{minor}.{int(patch) + 1}"
        except Exception:
            manifest["dataVersion"] = "V1.5.13"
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
