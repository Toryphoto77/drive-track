#!/usr/bin/env bash
# DriveTrack 发版门禁：版本一致性 + flutter analyze + flutter test。
# 用法（工程根目录或任意目录）：bash tools/release_gate.sh
# 跳过：DRIVETRACK_SKIP_GATE=1（build-apk*.sh 调用时同样生效）。
set -euo pipefail

# 路径按脚本自身位置推导，不写死盘符，兼容 Git Bash / WSL / Linux。
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

if [ "${DRIVETRACK_SKIP_GATE:-0}" = "1" ]; then
  echo "[release_gate] DRIVETRACK_SKIP_GATE=1，跳过门禁"
  exit 0
fi

# ---- 1/3 版本一致性 ----
echo "[release_gate] 1/3 版本一致性检查"
VERSION="$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\)+.*/\1/p' pubspec.yaml)"
CODE="$(sed -n 's/^version:[[:space:]]*[^+[:space:]]*+\([0-9][0-9]*\).*/\1/p' pubspec.yaml)"
if [ -z "$VERSION" ] || [ -z "$CODE" ]; then
  echo "[release_gate] FAIL: 读不到 pubspec.yaml 的 version/versionCode" >&2
  exit 1
fi
echo "[release_gate] pubspec versionName=$VERSION versionCode=$CODE"

SCRIPTS=()
for f in build-apk*.sh; do
  [ -e "$f" ] || continue
  SCRIPTS+=("$f")
done
# 至少要有原来的 6 个构建脚本；新增通用包脚本（build-apk-universal-release.sh）
# 属于合法扩展，不再把数量写死为 6，否则每加一个构建入口都会误拦发版。
if [ "${#SCRIPTS[@]}" -lt 6 ]; then
  echo "[release_gate] FAIL: 至少需要 6 个 build-apk*.sh，实际 ${#SCRIPTS[@]}" >&2
  exit 1
fi
for f in "${SCRIPTS[@]}"; do
  if ! grep -Fq -- '--dart-define=APP_VERSION=' "$f"; then
    echo "[release_gate] FAIL: $f 未注入 APP_VERSION" >&2
    exit 1
  fi
  if ! grep -Fq -- '--dart-define=APP_VERSION_CODE=' "$f"; then
    echo "[release_gate] FAIL: $f 未注入 APP_VERSION_CODE" >&2
    exit 1
  fi
  if grep -Fq '\([0-9][0-9.]*\)' "$f"; then
    echo "[release_gate] FAIL: $f 仍含旧的只认数字版本的正则" >&2
    exit 1
  fi
done
echo "[release_gate] 6 个构建脚本版本注入检查通过"

# 生成文件必须与 pubspec 单一来源一致（防手改 / 忘记 sync）。
if [ ! -f lib/app_version.g.dart ]; then
  echo "[release_gate] FAIL: 缺少 lib/app_version.g.dart，请先运行 tools/sync_version.sh" >&2
  exit 1
fi
GEN_NAME="$(sed -n "s/^const String kPubspecVersionName = '\(.*\)';/\1/p" lib/app_version.g.dart)"
GEN_CODE="$(sed -n 's/^const int kPubspecVersionCode = \([0-9][0-9]*\);/\1/p' lib/app_version.g.dart)"
if [ "$GEN_NAME" != "$VERSION" ] || [ "$GEN_CODE" != "$CODE" ]; then
  echo "[release_gate] FAIL: app_version.g.dart($GEN_NAME+$GEN_CODE) 与 pubspec($VERSION+$CODE) 不一致，请运行 tools/sync_version.sh" >&2
  exit 1
fi
echo "[release_gate] app_version.g.dart 与 pubspec 一致"

# ---- 2/3 静态分析 ----
echo "[release_gate] 2/3 flutter analyze"
flutter analyze --no-fatal-infos --no-fatal-warnings

# ---- 3/3 单元测试 ----
echo "[release_gate] 3/3 flutter test"
flutter test

echo "[release_gate] OK"
