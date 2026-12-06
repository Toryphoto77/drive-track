#!/bin/bash
# 驰迹 DriveTrack 正式包构建（通用包 / universal）。
# 一个 APK 同时包含 armeabi-v7a / arm64-v8a / x86_64 三套 native 库，
# 用户不用分辨手机架构，下载安装同一个文件即可。
# 签名材料只放在本机，运行时通过环境变量传给构建进程，构建结束即清除；
# 不写进 gradle，也不进仓库。
set -e
# 路径可用环境变量覆盖（装在别处时不必改脚本）。
export JAVA_HOME=${DRIVETRACK_JAVA_HOME:-$HOME/sdk/jdk17}
FLUTTER_HOME=${DRIVETRACK_FLUTTER_HOME:-$HOME/sdk/flutter}
export ANDROID_HOME=${DRIVETRACK_ANDROID_HOME:-$HOME/sdk/android-sdk}
export ANDROID_SDK_ROOT=$ANDROID_HOME
export PATH=$FLUTTER_HOME/bin:$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH
export JAVA_OPTS="-Djava.net.preferIPv4Stack=true"
export GRADLE_OPTS="$JAVA_OPTS"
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
# release 引擎与 debug 不同：通用包要三套引擎齐全，缺失即停。
for eng in android-arm-release android-arm64-release android-x64-release; do
  if [ ! -f "$FLUTTER_HOME/bin/cache/artifacts/engine/$eng/flutter.jar" ]; then
    echo "缺 Flutter release 引擎：$eng/flutter.jar"; exit 1
  fi
done
KEYSTORE=${DRIVETRACK_KEYSTORE:-$HOME/.local/share/drive-track/secrets/drive-track-release.keystore}
PW_FILE=${DRIVETRACK_KEYSTORE_PASSWORD_FILE:-$HOME/.local/share/drive-track/secrets/drive-track-release.password}
if [ ! -f "$KEYSTORE" ]; then echo "缺正式密钥库：$KEYSTORE"; exit 1; fi
if [ ! -f "$PW_FILE" ]; then echo "缺密钥库密码文件：$PW_FILE"; exit 1; fi
export DRIVETRACK_KEYSTORE="$KEYSTORE"
export DRIVETRACK_STORE_PASSWORD="$(cat "$PW_FILE")"
export DRIVETRACK_KEY_PASSWORD="$(cat "$PW_FILE")"
cleanup() {
  unset DRIVETRACK_STORE_PASSWORD DRIVETRACK_KEY_PASSWORD
  rm -f "$GUH/init.d/offline.gradle"
}
(cd android && ./gradlew --stop >/dev/null 2>&1) || true
GUH=$HOME/.gradle
if [ "$OFFLINE_BUILD" = 1 ]; then
  mkdir -p "$GUH/init.d"
  printf 'gradle.startParameter.offline = true\n' > "$GUH/init.d/offline.gradle"
fi
trap cleanup EXIT
# 版本号从 pubspec.yaml 读（兼容 -test 后缀，取 + 前的部分；CODE 取 + 后数字）。
VERSION="$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\)+.*/\1/p' pubspec.yaml)"
CODE="$(sed -n 's/^version:[[:space:]]*[^+[:space:]]*+\([0-9][0-9]*\).*/\1/p' pubspec.yaml)"
if [ -z "$VERSION" ] || [ -z "$CODE" ]; then echo "读不到 pubspec.yaml 的 version/versionCode"; exit 1; fi
# 流水线门禁：版本一致性 + analyze + test（DRIVETRACK_SKIP_GATE=1 可跳过）。
bash tools/sync_version.sh
bash tools/release_gate.sh
# 可选：高德底图 Key，从本机文件读取后以 --dart-define 注入；无文件则不传。
AMAP_DEFINE=()
if [ -f $HOME/.local/share/drive-track/secrets/.amap-key ]; then
  AMAP_DEFINE=(--dart-define="AMAP_KEY=$(cat $HOME/.local/share/drive-track/secrets/.amap-key)")
fi
# 可选：高德 Web 端 JS API Key + 安全密钥（附近的赛道深色 WebView 地图）。
AMAPJS_DEFINE=()
if [ -f $HOME/.local/share/drive-track/secrets/.amap-js-key ]; then
  AMAPJS_DEFINE+=(--dart-define="AMAP_JS_KEY=$(cat $HOME/.local/share/drive-track/secrets/.amap-js-key)")
fi
if [ -f $HOME/.local/share/drive-track/secrets/.amap-js-security ]; then
  AMAPJS_DEFINE+=(--dart-define="AMAP_JS_SECURITY_CODE=$(cat $HOME/.local/share/drive-track/secrets/.amap-js-security)")
fi
# 可选：云端环境标识。
CLOUDBASE_DEFINE=()
if [ -f $HOME/.local/share/drive-track/secrets/.cloudbase-env ]; then
  CLOUDBASE_DEFINE=(--dart-define="CLOUDBASE_ENV_ID=$(cat $HOME/.local/share/drive-track/secrets/.cloudbase-env)")
fi
# 关键：不传 --split-per-abi，显式指定三平台，一次编译三套 native 库进同一个 APK。
flutter build apk --release --target-platform android-arm,android-arm64,android-x64 \
  -Pforce-version-code-ignoring-abi=true --no-android-gradle-daemon \
  --dart-define=APP_VERSION="$VERSION" --dart-define=APP_VERSION_CODE="$CODE" \
  "${AMAP_DEFINE[@]}" "${AMAPJS_DEFINE[@]}" "${CLOUDBASE_DEFINE[@]}"
cp build/app/outputs/flutter-apk/app-release.apk "./DriveTrack-v${VERSION}-release-universal.apk"
ls -la "./DriveTrack-v${VERSION}-release-universal.apk"
echo BUILD_DONE
