#!/bin/bash
# 构建 Windows (x64/arm64) 与 Linux (amd64/arm64) 桌面外壳 + deb 包
# 依赖：Go 1.21+（Go 1.23.6 已验证）、dpkg-deb（打 deb 时）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$(cd "$(dirname "$0")" && pwd)"
. "$ROOT/config/env.sh"
OUT="${OUT:-$OUT_DIR}"
GO="${GO:-${GO_BIN:-}}"
[ -x "$GO" ] || GO="$(command -v go || true)"
[ -x "$GO" ] || { echo "未找到 go，请安装 Go 1.21+ 或在 .env 中设置 GO_BIN"; exit 1; }

PASS="$(cat "${PASSWORD_FILE:-$CFG_DIR/password}" 2>/dev/null || true)"
[ -z "$PASS" ] && { echo "请先配置密码文件 ${PASSWORD_FILE:-$CFG_DIR/password}"; exit 1; }
ENC="$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$PASS")"
BIND_WSS="${BIND_WSS:-127.0.0.1:10000}"
PRIV_HOST="${PRIV_HOST:-${BIND_WSS%% *}}"
LAN_HOST="${LAN_HOST:-${BIND_WSS##* }}"
PRIV_URL="${WECHAT_REMOTE_URL:-https://$PRIV_HOST/?password=$ENC}"
LAN_URL="${WECHAT_REMOTE_LAN_URL:-https://$LAN_HOST/?password=$ENC}"
VERSION="${VERSION:-1.0.3}"
LDFLAGS="-s -w -X main.privURL=$PRIV_URL -X main.lanURL=$LAN_URL"

mkdir -p "$OUT"
cd "$SRC"
[ -f go.mod ] || printf 'module wechatremote\n\ngo 1.21\n' > go.mod

build_one() {
  local goos="$1" goarch="$2" out="$3"
  echo "==> $out ($goos/$goarch)"
  CGO_ENABLED=0 GOOS="$goos" GOARCH="$goarch" "$GO" build \
    -trimpath -ldflags "$LDFLAGS" -o "$out" .
}

build_one windows amd64 "$OUT/WeChatRemote-win-x64.exe"
build_one windows arm64 "$OUT/WeChatRemote-win-arm64.exe"
build_one linux amd64 "$OUT/WeChatRemote-linux-amd64"
build_one linux arm64 "$OUT/WeChatRemote-linux-arm64"

make_deb() {
  local arch="$1" bin="$2" deb="$3"
  local d="$OUT/.deb-$arch"
  rm -rf "$d"; mkdir -p "$d/DEBIAN" "$d/usr/share/applications" "$d/usr/bin" "$d/usr/share/icons/hicolor/256x256/apps"
  cat > "$d/DEBIAN/control" <<EOF
Package: wechat-remote
Version: $VERSION
Architecture: $arch
Maintainer: local <local@local>
Section: utils
Priority: optional
Description: WeChat remote single-window launcher
 Launch the WeChat remote HTML5 desktop as a standalone native window.
EOF
  install -m 755 "$bin" "$d/usr/bin/wechat-remote"
  if command -v convert >/dev/null 2>&1; then
    convert wechat.ico -resize 256x256 "$d/usr/share/icons/hicolor/256x256/apps/wechat-remote.png"
  else
    cp wechat.ico "$d/usr/share/icons/hicolor/256x256/apps/wechat-remote.png" 2>/dev/null || true
  fi
  cat > "$d/usr/share/applications/wechat-remote.desktop" <<'EOF'
[Desktop Entry]
Name=微信远程共享
Exec=wechat-remote %u
Icon=wechat-remote
Type=Application
Categories=Network;
MimeType=x-scheme-handler/wechatremote;
EOF
  dpkg-deb --build "$d" "$deb" >/dev/null
  rm -rf "$d"
  echo "==> $deb"
}
command -v dpkg-deb >/dev/null && {
  make_deb amd64 "$OUT/WeChatRemote-linux-amd64" "$OUT/wechat-remote_${VERSION}_amd64.deb"
  make_deb arm64 "$OUT/WeChatRemote-linux-arm64" "$OUT/wechat-remote_${VERSION}_arm64.deb"
}
echo "产物目录：$OUT"
