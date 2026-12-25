#!/bin/bash
# 构建 Android 13 平板 WebView 壳 APK（无需 Gradle：aapt2 + javac + d8 + zipalign + apksigner）
# 依赖：Android SDK platform 33 + build-tools 33.0.3、JDK 17
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$(cd "$(dirname "$0")" && pwd)"
. "$ROOT/config/env.sh"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
BT="${ANDROID_BUILD_TOOLS:-$SDK/build-tools/33.0.3}"
JAR="$SDK/platforms/android-33/android.jar"
[ -f "$JAR" ] || { echo "缺少 $JAR，请先 sdkmanager platforms;android-33 build-tools;33.0.3"; exit 1; }
OUT="${OUT:-$OUT_DIR}"
if [ -n "${JAVA_HOME:-}" ]; then
  JAVA_BIN="$JAVA_HOME/bin"
else
  JAVA_BIN="$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")/bin"
fi
PASS="$(cat "${PASSWORD_FILE:-$CFG_DIR/password}" 2>/dev/null || true)"
[ -z "$PASS" ] && { echo "请先配置密码文件"; exit 1; }
ENC="$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$PASS")"
BIND_WSS="${BIND_WSS:-127.0.0.1:10000}"
PRIV_HOST="${PRIV_HOST:-${BIND_WSS%% *}}"
LAN_HOST="${LAN_HOST:-${BIND_WSS##* }}"
PRIV_URL="${WECHAT_REMOTE_URL:-https://$PRIV_HOST/?password=$ENC}"
LAN_URL="${WECHAT_REMOTE_LAN_URL:-https://$LAN_HOST/?password=$ENC}"
PRIV_H="${PRIV_URL#*://}"; PRIV_H="${PRIV_H%%/*}"; PRIV_H="${PRIV_H%:*}"
LAN_H="${LAN_URL#*://}"; LAN_H="${LAN_H%%/*}"; LAN_H="${LAN_H%:*}"

KS="${ANDROID_KEYSTORE:-$WR_ROOT/private/android-release.jks}"
if [ ! -f "$KS" ]; then
  mkdir -p "$(dirname "$KS")"
  "$JAVA_BIN/keytool" -genkeypair -keystore "$KS" -storepass "${KS_PASS:-changeit}" \
    -keypass "${KS_PASS:-changeit}" -alias wechatremote -keyalg RSA -keysize 2048 \
    -validity 10000 -dname "CN=wechatremote,O=local,C=CN"
fi

mkdir -p "$OUT" "$SRC/build/classes" "$SRC/build/dex" "$SRC/build/gen/src/com/wechatremote/shell"
# 用当前环境的地址/主机替换源码中的占位符（生成到 build/gen，不修改仓库源码）
sed -e "s|__PRIV_URL__|$PRIV_URL|g" -e "s|__LAN_URL__|$LAN_URL|g" \
    -e "s|__PRIV_HOST__|$PRIV_H|g" -e "s|__LAN_HOST__|$LAN_H|g" \
    "$SRC/src/com/wechatremote/shell/MainActivity.java" \
    > "$SRC/build/gen/src/com/wechatremote/shell/MainActivity.java"

cd "$SRC"
"$BT/aapt2" compile --dir res -o build/compiled.flata
VC="$(python3 -c 'import sys; print(int("".join(c for c in sys.argv[1] if c.isdigit()) or "1"))' "$VERSION")"
sed -e "s|android:versionCode=\"[0-9]*\"|android:versionCode=\"$VC\"|" \
    -e "s|android:versionName=\"[^\"]*\"|android:versionName=\"$VERSION\"|" \
    AndroidManifest.xml > build/gen/AndroidManifest.xml
"$BT/aapt2" link -o build/base.apk -I "$JAR" --manifest build/gen/AndroidManifest.xml \
  --min-sdk-version 24 --target-sdk-version 33 --auto-add-overlay build/compiled.flata
"$JAVA_BIN/javac" -source 8 -target 8 -Xlint:-options -cp "$JAR" \
  -d build/classes build/gen/src/com/wechatremote/shell/MainActivity.java
"$BT/d8" --lib "$JAR" --min-api 24 --output build/dex build/classes/com/wechatremote/shell/*.class
(cd build/dex && zip -q ../base.apk classes.dex)
"$BT/zipalign" -p -f 4 build/base.apk build/aligned.apk
"$BT/apksigner" sign --ks "$KS" --ks-pass "pass:${KS_PASS:-changeit}" \
  --key-pass "pass:${KS_PASS:-changeit}" --out "$OUT/WeChatRemote-android13.apk" build/aligned.apk
"$BT/apksigner" verify "$OUT/WeChatRemote-android13.apk"
echo "产物：$OUT/WeChatRemote-android13.apk"
