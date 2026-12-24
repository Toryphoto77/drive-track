#!/usr/bin/env python3
"""同步全国分省油价到 data/fuel-prices.json（APP 今日油价板块的数据源）。

设计红线：
1. 只发布从真实公开接口抓到的数据，脚本绝不生成、补数或估算任何价格；
2. 只取同一个生效日的数据，绝不把不同日期的价格混成一张表；
3. 生效日、来源原样写入 JSON，界面显示的是“数据日期”，不谎称实时价；
4. 校验不通过直接非零退出，GitHub Actions 不会提交坏数据。

用法：
    python tools/sync_fuel_prices.py                 # 写入 data/fuel-prices.json
    python tools/sync_fuel_prices.py --dry-run       # 只校验并打印摘要
    python tools/sync_fuel_prices.py --url <其他源>   # 临时换源（需相同字段）
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import sys
import urllib.request
from pathlib import Path

SOURCE_URL = "https://datacenter.cngold.org/city_oil/all_price_by_year/"
# 国内油价以北京时间为准；GitHub runner 默认 UTC，若用 dt.date.today()
# 在 00:00~08:00（北京）会把当天生效的新价误判成「未来日期」而失败。
CHINA_TZ = dt.timezone(dt.timedelta(hours=8))
SOURCE_LABEL = "金投网油价数据中心（各地发改委最高零售限价）"

# 接口字段 -> APP 油价 JSON 的标号 key。101# 汽油该源没有，保持缺失（界面显示“—”）。
GRADE_FIELDS = {
    "diesel0": "n0",
    "gas92": "n92",
    "gas95": "n95",
    "gas98": "n98",
}
REQUIRED_GRADES = ("gas92", "gas95")
MIN_PROVINCES = 25
PRICE_MIN, PRICE_MAX = 3.0, 25.0  # 元/升，超出即视为脏数据
TIMEOUT_SECONDS = 25


def _normalize_province(name: object) -> str | None:
    """把接口地区名归一到 APP 用的短名：上海市 -> 上海、青海省 -> 青海。"""
    if not isinstance(name, str):
        return None
    value = re.sub(r"[省市]$", "", name.strip())
    return value or None


def _fetch(url: str) -> dict:
    request = urllib.request.Request(
        url,
        headers={
            "User-Agent": (
                "Mozilla/5.0 (compatible; DriveTrackFuelSync/1.0; "
                "+https://github.com/Toryphoto77/drive-track)"
            ),
            "Accept": "application/json",
        },
    )
    with urllib.request.urlopen(request, timeout=TIMEOUT_SECONDS) as response:
        charset = response.headers.get_content_charset() or "utf-8"
        return json.loads(response.read().decode(charset))


def build_sheet(payload: dict) -> tuple[dict, str]:
    """从接口原始响应构建 APP 油价表；返回 (sheet, 摘要)。"""
    if not isinstance(payload, dict) or payload.get("returnCode") != 0:
        raise ValueError("接口未返回成功状态")
    rows = payload.get("data")
    if not isinstance(rows, list) or not rows:
        raise ValueError("接口没有数据行")

    # 只取全局最新生效日：不允许把不同调价日的价格拼成一张表。
    dates = [r.get("date") for r in rows if isinstance(r, dict) and r.get("date")]
    if not dates:
        raise ValueError("接口数据缺少生效日")
    publish_date = max(dates)
    try:
        parsed = dt.date.fromisoformat(publish_date)
    except (TypeError, ValueError) as exc:
        raise ValueError(f"生效日格式非法：{publish_date}") from exc
    china_today = dt.datetime.now(CHINA_TZ).date()
    if parsed > china_today:
        raise ValueError(f"生效日在未来：{publish_date}")

    provinces: dict[str, dict[str, float]] = {}
    for row in rows:
        if not isinstance(row, dict) or row.get("date") != publish_date:
            continue
        province = _normalize_province(row.get("regionName"))
        if not province or province in provinces:
            continue
        prices: dict[str, float] = {}
        for grade_key, field in GRADE_FIELDS.items():
            raw = row.get(field)
            if isinstance(raw, bool) or not isinstance(raw, (int, float)):
                continue
            price = float(raw)
            if not (PRICE_MIN <= price <= PRICE_MAX):
                raise ValueError(f"{province} {grade_key} 价格异常：{price}")
            prices[grade_key] = round(price, 2)
        if any(g not in prices for g in REQUIRED_GRADES):
            raise ValueError(f"{province} 缺少必需标号 92#/95#，整表拒绝发布")
        provinces[province] = prices

    if len(provinces) < MIN_PROVINCES:
        raise ValueError(
            f"有效省份仅 {len(provinces)} 个（要求 ≥ {MIN_PROVINCES}），拒绝发布"
        )

    sheet = {
        "publishDate": publish_date,
        "source": SOURCE_LABEL,
        "sourceUrl": SOURCE_URL,
        "generatedAt": dt.datetime.now(CHINA_TZ)
        .replace(microsecond=0)
        .isoformat(),
        "provinces": [
            {"province": name, "prices": provinces[name]}
            for name in sorted(provinces)
        ],
    }
    summary = (
        f"生效日 {publish_date}，{len(provinces)} 个省，"
        f"广东 92#={provinces.get('广东', {}).get('gas92')} 元/升"
    )
    return sheet, summary


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    root = Path(__file__).resolve().parent.parent
    parser.add_argument("--output", type=Path, default=root / "data" / "fuel-prices.json")
    parser.add_argument("--url", default=SOURCE_URL)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    try:
        payload = _fetch(args.url)
        sheet, summary = build_sheet(payload)
    except Exception as exc:  # 校验失败绝不写文件
        print(f"[油价同步] 失败：{exc}", file=sys.stderr)
        return 1

    text = json.dumps(sheet, ensure_ascii=False, indent=2) + "\n"
    print(f"[油价同步] {summary}")
    if args.dry_run:
        print("[油价同步] --dry-run：未写文件")
        return 0

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(text, encoding="utf-8")
    print(f"[油价同步] 已写入 {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
