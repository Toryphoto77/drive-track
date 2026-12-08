#!/usr/bin/env python3
"""把公开仓库里的赛道资源打包成 APP 内置的加密种子包。

威胁模型：只防"拆 APK 直接拿到明文 JSON"，不防动态内存抓取。密钥必然随
客户端分发，所以这是抬高门槛，不是密码学意义上的绝对保护。真正要保护的是
更新通道（HTTPS）与仓库写入权限。

输入：data/tracks-manifest.json + data/packages/*.json
输出：assets/tracks/tracks_bundle.dat

格式：
  magic(8) "DTTRKENC" + plaintext_len(u32 LE) + fnv1a32(u32 LE) + xor payload
payload = plaintext XOR key[i % key.len] XOR ((i * 31) & 0xFF)
Dart 侧必须使用完全相同的 KEY / 算法，见 lib/track_library.dart。

每次赛道资源更新后必须重跑：
  python tools/build_tracks_bundle.py
然后随 APP 代码变更发版（资源公开更新仍走 manifest/CDN，不受此脚本影响）。
"""
from __future__ import annotations

import json
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "data" / "tracks-manifest.json"
OUT = ROOT / "assets" / "tracks" / "tracks_bundle.dat"
MAGIC = b"DTTRKENC"
KEY = b"DriveTrack-TrackVault-V1-2026"


def fnv1a32(data: bytes) -> int:
    h = 0x811C9DC5
    for b in data:
        h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF
    return h


def main() -> int:
    if not MANIFEST.exists():
        print(f"missing {MANIFEST}", file=sys.stderr)
        return 1
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    packages = []
    missing = []
    for entry in manifest.get("packages", []):
        pid = entry.get("id")
        if not pid:
            continue
        path = ROOT / "data" / "packages" / f"{pid}.json"
        if not path.exists():
            missing.append(pid)
            continue
        pkg = json.loads(path.read_text(encoding="utf-8"))
        packages.append({"id": pid, "json": pkg})

    doc = {
        "dataVersion": manifest.get("dataVersion", ""),
        "updatedAt": manifest.get("updatedAt", ""),
        "packages": packages,
    }
    plaintext = json.dumps(
        doc, ensure_ascii=False, separators=(",", ":")
    ).encode("utf-8")
    payload = bytes(
        b ^ KEY[i % len(KEY)] ^ ((i * 31) & 0xFF)
        for i, b in enumerate(plaintext)
    )
    blob = (
        MAGIC
        + struct.pack("<II", len(plaintext), fnv1a32(plaintext))
        + payload
    )
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(blob)
    print(
        f"[tracks_bundle] {OUT.relative_to(ROOT)} "
        f"dataVersion={doc['dataVersion']} packages={len(packages)} "
        f"bytes={len(blob)} missing={len(missing)}"
    )
    if missing:
        print("missing packages: " + ", ".join(missing[:10]), file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
