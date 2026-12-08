#!/usr/bin/env python3
"""核对本地车型库的结构与"已核实"标记。

这是静态核对器，不联网。它保证：
- 车系 id / 配置 id 不重复；
- 每个车系至少有一个配置；
- 每个配置都有来源链接；
- 带具体数值的配置必须显式 dataVerified: true，否则视为待核实；
- 输出待核实条目清单，供后续逐条从汽车之家/懂车帝/官方页面核对后填入。

用法：python tools/verify_vehicle_catalog.py
"""
from __future__ import annotations

import re
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "lib" / "vehicle_catalog.dart"

MODEL_RE = re.compile(
    r"VehicleModel\(\s*id: '([^']+)',\s*brandId: '([^']+)',\s*name: '([^']+)',\s*mode: VehicleMode\.(\w+),\s*trims: \[(.*?)\n\s*\],",
    re.S,
)
# 非贪婪到 ")\s*," 会截在 sourceUrl 里的括号上；以缩进收尾更稳。
TRIM_RE = re.compile(r"VehicleTrim\((.*?)\n\s*\),", re.S)


def field(block: str, key: str) -> str | None:
    m = re.search(rf"\b{key}:\s*'([^']*)'", block)
    return m.group(1) if m else None


def has_number(block: str, key: str) -> bool:
    return re.search(rf"\b{key}:\s*[0-9]", block) is not None


def main() -> int:
    text = SRC.read_text(encoding="utf-8")
    models = MODEL_RE.findall(text)
    model_ids = [m[0] for m in models]
    trim_ids: list[str] = []
    unverified: list[str] = []
    no_source: list[str] = []
    numeric_unverified: list[str] = []

    for mid, brand, name, mode, trims_block in models:
        trims = TRIM_RE.findall(trims_block)
        if not trims:
            unverified.append(f"{mid} (no trim)")
            continue
        for t in trims:
            tid = field(t, "id") or f"{mid}?"
            trim_ids.append(tid)
            if not field(t, "sourceUrl"):
                no_source.append(tid)
            verified = "dataVerified: true" in t
            numeric = any(
                has_number(t, k)
                for k in (
                    "displacementCc",
                    "powerKw",
                    "torqueNm",
                    "weightKg",
                    "tankCapacityL",
                    "consumptionLPer100Km",
                )
            )
            if not verified:
                unverified.append(f"{tid} ({brand}/{name})")
            if numeric and not verified:
                numeric_unverified.append(tid)

    dup_models = [k for k, v in Counter(model_ids).items() if v > 1]
    dup_trims = [k for k, v in Counter(trim_ids).items() if v > 1]

    print(f"models={len(models)} trims={len(trim_ids)}")
    print(f"duplicate model ids={len(dup_models)} duplicate trim ids={len(dup_trims)}")
    print(f"trims without sourceUrl={len(no_source)}")
    print(f"trims marked verified={len(trim_ids) - len(unverified)}")
    print(f"trims with numeric specs but not verified={len(numeric_unverified)}")
    if dup_models:
        print("DUP MODEL: " + ", ".join(dup_models[:20]))
    if dup_trims:
        print("DUP TRIM: " + ", ".join(dup_trims[:20]))
    if no_source:
        print("NO SOURCE: " + ", ".join(no_source[:20]))
    if numeric_unverified:
        print("NUMERIC UNVERIFIED: " + ", ".join(numeric_unverified[:20]))
    print("PENDING (first 30): " + ", ".join(unverified[:30]))

    # 结构错误才算失败；"待核实"是正常状态，交给后续逐条补全。
    if dup_models or dup_trims or no_source or numeric_unverified:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
