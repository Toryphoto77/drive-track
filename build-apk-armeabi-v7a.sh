#!/bin/bash
# 驰迹 DriveTrack debug APK 离线构建（armeabi-v7a，32 位）。
# 与 build-apk.sh（debug，arm64）平行：只改 --target-platform 与输出文件名，
# 其余流程（SDK 检查、离线镜像、GRADLE_USER_HOME、offline.gradle、
# CloudBase 环境 ID 注入）一字照搬。现有两个脚本不动。
# 目标机型：32 位 ARM 手机（老机型 / 低端机）；64 位手机优先用 arm64 包。
# 版本号从 pubspec.yaml 读取（避免 build-apk.sh 硬编码 v0.1.10 式漂移），
# 文件名用完整 ABI 名 armeabi-v7a，与 arm64 旧简称区分。
# 注意：本脚本只准备、不构建——跑构建是协调人的事。
set -e
# 路径可用环境变量覆盖（装在别处时不必改脚本）。
export JAVA_HOME=${DRIVETRACK_JAVA_HOME:-$HOME/sdk/jdk17}
FLUTTER_HOME=${DRIVETRACK_FLUTTER_HOME:-$HOME/sdk/flutter}
export ANDROID_HOME=${DRIVETRACK_ANDROID_HOME:-$HOME/sdk/android-sdk}
export ANDROID_SDK_ROOT=$ANDROID_HOME
export PATH=$FLUTTER_HOME/bin:$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH
export JAVA_OPTS="-Djava.net.preferIPv4Stack=true"
export GRADLE_OPTS="$JAVA_OPTS"
# 关键：本机以 root 运行，Java user.home 默认是 /root（VM 替换后会被清空），
# 而完整 Gradle 发行包与缓存实际在 /home/hatch/.gradle；必须显式指定，
# 否则 wrapper 会去 /root 下重下发行包并被沙箱拦截。
export GRADLE_USER_HOME=$HOME/.gradle
cd "$(dirname "$0")"
for d in "$ANDROID_HOME/platforms/android-36" "$ANDROID_HOME/build-tools/36.0.0" "$ANDROID_HOME/ndk/28.2.13676358"; do
  if [ ! -d "$d" ]; then echo "缺 SDK 组件：$d"; exit 1; fi
done
# 离线镜像（仅本机沙箱用）：有镜像走离线构建，无镜像走在线构建（需联网）。
if [ -d "$HOME/gradle-offline-mirror" ]; then
  OFFLINE_BUILD=1
else
  OFFLINE_BUILD=0
  echo "未找到本地离线镜像，走在线构建（需联网下载 Gradle 依赖）"
fi
(cd android && ./gradlew --stop >/dev/null 2>&1) || true
GUH=$HOME/.gradle
if [ "$OFFLINE_BUILD" = 1 ]; then
  mkdir -p "$GUH/init.d"
  printf 'gradle.startParameter.offline = true\n' > "$GUH/init.d/offline.gradle"
fi
trap 'rm -f "$GUH/init.d/offline.gradle"' EXIT
# 版本号从 pubspec.yaml 读（兼容 -test 后缀；CODE 取 + 后的数字）；
# 读不到即停，不编出文件名带空版本号的包。
VERSION="$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\)+.*/\1/p' pubspec.yaml)"
CODE="$(sed -n 's/^version:[[:space:]]*[^+[:space:]]*+\([0-9][0-9]*\).*/\1/p' pubspec.yaml)"
if [ -z "$VERSION" ] || [ -z "$CODE" ]; then echo "读不到 pubspec.yaml 的 version/versionCode"; exit 1; fi
# 流水线门禁：版本一致性 + analyze + test（DRIVETRACK_SKIP_GATE=1 可跳过）。
bash tools/sync_version.sh
bash tools/release_gate.sh
# 可选：云端环境标识，从本机文件读取后以 --dart-define 注入；
# 无文件则不传，代码侧空值即云端未配置；内容不打印。
CLOUDBASE_DEFINE=()
if [ -f $HOME/.local/share/drive-track/secrets/.cloudbase-env ]; then
  CLOUDBASE_DEFINE=(--dart-define="CLOUDBASE_ENV_ID=$(cat $HOME/.local/share/drive-track/secrets/.cloudbase-env)")
fi
flutter build apk --debug --target-platform android-arm --no-android-gradle-daemon \
  --dart-define=APP_VERSION="$VERSION" --dart-define=APP_VERSION_CODE="$CODE" \
  "${CLOUDBASE_DEFINE[@]}"
cp build/app/outputs/flutter-apk/app-debug.apk "./DriveTrack-v${VERSION}-debug-armeabi-v7a.apk"
ls -la "./DriveTrack-v${VERSION}-debug-armeabi-v7a.apk"
echo BUILD_DONE
