#!/bin/bash
# 安装/升级微信单窗口远程共享服务端（普通用户运行，无需 root，除非系统级安装 Xpra）
# 用法：bash server/install.sh [--html]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/config/env.sh"
CFG="$CFG_DIR"
WWW="$WWW_DIR"
FIRST_ADDR="${BIND_WSS%% *}"
FIRST_HOST="${FIRST_ADDR%:*}"
[ -z "$FIRST_HOST" ] && FIRST_HOST="127.0.0.1"

echo "==> 1/6 检查依赖"
for c in python3 openssl xdotool xwininfo import xprop patch; do
  command -v "$c" >/dev/null || echo "  [警告] 缺少 $c（部分守护功能可能不可用）"
done
if [ ! -x "${XPRA_BIN:-$HOME/.local/bin/xpra}" ]; then
  echo "  未找到 ${XPRA_BIN:-$HOME/.local/bin/xpra}。"
  echo "  本项目依赖 Xpra 5.0.9（Python 3.8）+ xpra-html5 5.0.9，请先安装，例如："
  echo "    python3.8 -m venv /opt/python38 && /opt/python38/bin/pip install 'xpra==5.0.9'"
  echo "    # 再把 xpra-html5-5.0.9 的 html5 客户端文件放到 $WWW"
  echo "  详见 README.md「依赖安装」。"
  exit 1
fi
[ -x /usr/bin/wechat ] || echo "  [警告] 未找到 /usr/bin/wechat，请调整 .env 中的 WECHAT_BIN"

echo "==> 2/6 准备私有配置（$CFG，不入库）"
mkdir -p "$CFG" "$WWW/download"
if [ ! -f "$CFG/password" ]; then
  printf '%s' "$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9!@#%^&*')" > "$CFG/password"
  chmod 600 "$CFG/password"
  echo "  已生成随机访问密码：$CFG/password"
fi
if [ ! -f "$CFG/selkies.crt" ] || [ ! -f "$CFG/selkies.key" ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$CFG/selkies.key" -out "$CFG/selkies.crt" -subj "/CN=wechat-remote" 2>/dev/null
  chmod 600 "$CFG/selkies.key"
  echo "  已生成自签证书"
fi
# 由仓库根 .env 生成守护进程专用的自包含配置（绝对路径，与 checkout 位置解耦）
DAEMON="$HOME/.config/wechat-remote"
mkdir -p "$DAEMON"
WECHAT_FILES_DIR="${WECHAT_FILES_DIR:-}"
if [ -z "$WECHAT_FILES_DIR" ] && [ -d "/media/wangke/OFFICE/Chat/xwechat_files" ]; then
  WECHAT_FILES_DIR="/media/wangke/OFFICE/Chat/xwechat_files"
elif [ -z "$WECHAT_FILES_DIR" ]; then
  WECHAT_FILES_DIR="$HOME/Documents/xwechat_files"
fi
cat > "$DAEMON/wechat-remote.env" <<EOF
# 由 $WR_ENV_FILE 自动生成；修改请改仓库根 .env 后重跑 install.sh
CFG_DIR="$CFG"
WWW_DIR="$WWW"
PASSWORD_FILE="$CFG/password"
CERT="$CFG/selkies.crt"
KEY="$CFG/selkies.key"
BIND_WSS="$BIND_WSS"
PORT="$PORT"
XPRA_BIN="${XPRA_BIN:-$HOME/.local/bin/xpra}"
XPRA_PYTHON="${XPRA_PYTHON:-/opt/python38/bin}"
DISPLAY_NUM="${DISPLAY_NUM:-:101}"
WECHAT_BIN="${WECHAT_BIN:-/usr/bin/wechat}"
WINDOW_NAME="${WINDOW_NAME:-^微信$}"
WINDOW_X="${WINDOW_X:-532}"
WINDOW_Y="${WINDOW_Y:-153}"
UPLOAD_DIR="$UPLOAD_DIR"
UPLOAD_SENT_DIR="$UPLOAD_SENT_DIR"
UPLOAD_KEEP="$UPLOAD_KEEP"
UPLOAD_POLL_MS="$UPLOAD_POLL_MS"
WECHAT_COORD_MODE="${WECHAT_COORD_MODE:-relative}"
WECHAT_INPUT_X="${WECHAT_INPUT_X:-0.646}"
WECHAT_INPUT_Y="${WECHAT_INPUT_Y:-0.874}"
WECHAT_FILE_BTN_X="${WECHAT_FILE_BTN_X:-0.493}"
WECHAT_FILE_BTN_Y="${WECHAT_FILE_BTN_Y:-0.961}"
WECHAT_SEND_BTN_X="${WECHAT_SEND_BTN_X:-0.945}"
WECHAT_SEND_BTN_Y="${WECHAT_SEND_BTN_Y:-0.961}"
WECHAT_FILE_TRANSFER_X="${WECHAT_FILE_TRANSFER_X:-}"
WECHAT_FILE_TRANSFER_Y="${WECHAT_FILE_TRANSFER_Y:-}"
WECHAT_FILES_DIR="${WECHAT_FILES_DIR:-}"
EOF
chmod 600 "$DAEMON/wechat-remote.env"
echo "  已从 $WR_ENV_FILE 同步守护配置：$DAEMON/wechat-remote.env"

echo "==> 3/6 安装守护脚本与 systemd 用户服务"
install -m 755 "$ROOT/server/wechat-xpra.sh" "$DAEMON/wechat-xpra.sh"
install -m 755 "$ROOT/server/wechat-xpra-child.sh" "$DAEMON/wechat-xpra-child.sh"
install -m 755 "$ROOT/server/wechat-upload-bridge.py" "$DAEMON/wechat-upload-bridge.py"
install -d "$DAEMON/assets"
install -m 644 "$ROOT/server/assets/folder-icon.png" "$DAEMON/assets/folder-icon.png"
install -m 755 "$ROOT/server/wechat-file-forward.py" "$DAEMON/wechat-file-forward.py"
mkdir -p "$HOME/.config/systemd/user"
cp "$ROOT/config/wechat-remote.service.example" "$HOME/.config/systemd/user/wechat-remote.service"
sed "s|%h|$HOME|g" "$ROOT/config/wechat-remote-upload.service.example" \
    > "$HOME/.config/systemd/user/wechat-remote-upload.service"
sed "s|%h|$HOME|g" "$ROOT/config/wechat-remote-file-forward.service.example" \
    > "$HOME/.config/systemd/user/wechat-remote-file-forward.service"
systemctl --user daemon-reload
# 默认不加入开机自启、不自动启动；需要时设 ENABLE_AUTOSTART=1 重跑本脚本
if [ "${ENABLE_AUTOSTART:-0}" = "1" ]; then
  systemctl --user enable --now wechat-remote.service
  systemctl --user enable --now wechat-remote-upload.service
  systemctl --user enable --now wechat-remote-file-forward.service
fi

echo "==> 4/6 给 Xpra 与 HTML5 客户端打补丁（幂等）"
XPRA_PY="$("${XPRA_PYTHON:-/opt/python38/bin}/python3.8" -c 'import xpra.net.http.http_handler as m; print(m.__file__)' 2>/dev/null || true)"
if [ -n "$XPRA_PY" ] && grep -q 'Content-Disposition' "$XPRA_PY"; then
  echo "  http_handler.py 已打补丁（外壳下载）"
else
  f="$XPRA_PY"
  if [ -z "$f" ] || [ ! -f "$f" ]; then
    # 兜底：扫描可能的 site-packages 目录
    for site in $(python3 -c 'import site; print(" ".join(site.getsitepackages()))' 2>/dev/null) \
                /opt/python38/lib/python3.8/site-packages; do
      if [ -f "$site/xpra/net/http/http_handler.py" ]; then
        f="$site/xpra/net/http/http_handler.py"
        break
      fi
    done
  fi
  if [ -n "${f:-}" ] && [ -f "$f" ]; then
    if grep -q 'Content-Disposition' "$f"; then
      echo "  http_handler.py 已打补丁（$f）"
    elif patch --dry-run -p1 "$f" < "$ROOT/server/patches/http_handler.py.patch" >/dev/null 2>&1; then
      patch -p1 "$f" < "$ROOT/server/patches/http_handler.py.patch" && echo "  已补丁 $f"
    fi
  else
    echo "  [警告] 未找到 Xpra 的 http_handler.py"
  fi
fi
if [ -f "$WWW/js/Window.js" ]; then
  if grep -q '_wechat_center' "$WWW/js/Window.js"; then
    echo "  Window.js 已打补丁"
  elif patch --dry-run -p1 "$WWW/js/Window.js" < "$ROOT/server/patches/Window.js.patch" >/dev/null 2>&1; then
    patch -p1 "$WWW/js/Window.js" < "$ROOT/server/patches/Window.js.patch" && echo "  已补丁 Window.js"
  else
    echo "  [警告] Window.js 版本与补丁不匹配，请手工对照 server/patches/Window.js.patch"
  fi
fi
if [ -f "$WWW/js/Client.js" ]; then
  if grep -q 'shell_disabled_key' "$WWW/js/Client.js"; then
    echo "  Client.js 已打补丁（键盘捕获 + 快捷键仲裁）"
  elif patch --dry-run -p1 "$WWW/js/Client.js" < "$ROOT/server/patches/Client.js.patch" >/dev/null 2>&1; then
    patch -p1 "$WWW/js/Client.js" < "$ROOT/server/patches/Client.js.patch" && echo "  已补丁 Client.js（键盘捕获 + 快捷键仲裁）"
  else
    echo "  [警告] Client.js 版本与补丁不匹配，请手工对照 server/patches/Client.js.patch"
  fi
  # 本地输入法（IME）补丁：独立脚本，在 Client.js 之后加载，避免与上游客户端补丁冲突
  install -m 644 "$ROOT/server/patches/ime-client.js" "$WWW/js/ime-client.js"
  python3 - "$WWW" <<'PY'
import pathlib, sys
www = pathlib.Path(sys.argv[1])
tag = '<script type="text/javascript" src="js/ime-client.js"></script>'
for name in ('index.html', 'connect.html'):
    p = www / name
    if not p.exists():
        continue
    s = p.read_text()
    if tag in s:
        continue
    anchor = '<script type="text/javascript" src="js/Client.js"></script>'
    if anchor in s:
        p.write_text(s.replace(anchor, anchor + '\n    ' + tag, 1))
        print('  已注入本地输入法补丁：', p)
PY
  find "$WWW" -type f \( -name '*.gz' -o -name '*.br' \) -delete
fi
# 清理旧版收件箱按钮与损坏的嵌套 HTML 注释
python3 - "$ROOT" "$WWW" "$DAEMON" <<'PY'
import pathlib, sys
www = pathlib.Path(sys.argv[2])
import re
for name in ('connect.html', 'index.html', 'wechat-files.html'):
    p = www/name
    if not p.exists():
        continue
    s = orig = p.read_text()
    # 修复旧注入把新注释插进 <!-- ... --> 中间导致的坏注释
    s = re.sub(r'<!-- 微信远程共享：发本机文件/图片按钮（install\.sh --html 注入.*?</body> 前） -->',
               '<!-- 微信远程共享：发本机文件/图片按钮（install.sh --html 注入 </body> 前） -->',
               s, flags=re.S)
    # 移除所有旧收件箱按钮块
    s = re.sub(r'<div id="wechat-inbox-btn".*?</script>\s*', '', s, flags=re.S)
    if s != orig:
        p.write_text(s)
        print('  已清理旧收件箱按钮：', p)
PY

echo "==> 5/6 安装客户端下载区（如需自定义页面）"
# 同步最新构建的外壳到 Xpra 下载目录，保证登录页链接拿到的就是 private/dist 里的版本
for f in WeChatRemote-win-x64.exe WeChatRemote-win-arm64.exe \
         wechat-remote_1.0.3_amd64.deb wechat-remote_1.0.3_arm64.deb \
         WeChatRemote-android13.apk; do
  if [ -f "$ROOT/private/dist/$f" ]; then
    cmp -s "$ROOT/private/dist/$f" "$WWW/download/$f" || {
      install -m 644 "$ROOT/private/dist/$f" "$WWW/download/$f"
      echo "  已同步外壳：$f"
    }
  fi
done
if [ "${1:-}" = "--html" ] || [ "${INJECT_HTML:-0}" = "1" ]; then
  python3 - "$ROOT" "$WWW" <<'PY'
import pathlib, sys
root, www = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
shells = (root/'server/html/shell-download.fragment.html').read_text()
upload = (root/'server/html/upload-button.fragment.html').read_text()
for name in ('connect.html', 'index.html'):
    p = www/name
    if not p.exists():
        continue
    s = p.read_text()
    add = ''
    if 'wechatremote://open' not in s:
        add += shells
    if 'wechat-local-upload-btn' not in s:
        add += upload
    if add and '<!-- 微信远程共享：发本机文件/图片按钮（install.sh --html 注入 </body> 前） -->' not in s:
        add = '<!-- 微信远程共享：发本机文件/图片按钮（install.sh --html 注入 </body> 前） -->\n' + add
    if add and '</body>' in s:
        p.write_text(s.replace('</body>', add + '\n</body>'))
        print('  已注入', p)
PY
fi
# 登录页/连接页的下载链接统一为根路径 + 不带 download 属性：
# 相对路径 + <a download> 在部分浏览器（自签证书下）会报「请检查互联网连接状况」；
# 服务端已下发 Content-Disposition: attachment，直接导航即可正常下载。
python3 - "$WWW" <<'PY'
import pathlib, re, sys
www = pathlib.Path(sys.argv[1])
for name in ('connect.html', 'index.html'):
    p = www/name
    if not p.exists():
        continue
    s = orig = p.read_text()
    s = re.sub(r'(href=")download/([^"]+)"\s+download>', r'\1/download/\2">', s)
    s = s.replace('href="download/', 'href="/download/')
    s = s.replace("copyLink('download/", "copyLink('/download/")
    if s != orig:
        p.write_text(s)
        print('  已规范化下载链接：', p)
PY

echo "==> 6/6 服务状态"
if [ "${ENABLE_AUTOSTART:-0}" = "1" ]; then
  systemctl --user restart wechat-remote.service
  sleep 2
  systemctl --user --no-pager status wechat-remote.service | head -12 || true
else
  echo "  默认不自启、不启动；手动启动：systemctl --user start wechat-remote.service wechat-remote-upload.service wechat-remote-file-forward.service"
fi
PASS="$(cat "$CFG/password")"
echo ""
echo "完成！浏览器打开：https://$FIRST_HOST:$PORT/?password=$PASS"
echo "（密码在 $CFG/password，客户端外壳可到 /download/ 下载或自行构建）"
