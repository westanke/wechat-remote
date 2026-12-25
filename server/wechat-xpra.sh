#!/bin/bash
# 微信单窗口远程共享守护进程（Xpra 5.0.9 / Python 3.8 + HTML5 客户端）
# 统一读仓库根 .env；作为已安装守护运行时读 $CFG_DIR/wechat-remote.env。
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ -f "$ROOT/config/env.sh" ]; then
  . "$ROOT/config/env.sh"
else
  ENV_FILE="${WECHAT_REMOTE_ENV:-$HOME/.config/wechat-remote/wechat-remote.env}"
  [ -f "$ENV_FILE" ] && . "$ENV_FILE"
fi

export PATH="${XPRA_PYTHON:-/opt/python38/bin}:$PATH"
CFG_DIR="${CFG_DIR:-$HOME/.config/wechat-remote}"
WWW_DIR="${WWW_DIR:-$HOME/.local/share/xpra-www}"
DISP="${DISPLAY_NUM:-:101}"
XPRA="${XPRA_BIN:-$HOME/.local/bin/xpra}"
WECHAT="${WECHAT_BIN:-/usr/bin/wechat}"
WINDOW_NAME="${WINDOW_NAME:-^微信$}"
WINDOW_X="${WINDOW_X:-532}"
WINDOW_Y="${WINDOW_Y:-153}"
PASSWORD_FILE="${PASSWORD_FILE:-$CFG_DIR/password}"
CERT="${CERT:-$CFG_DIR/selkies.crt}"
KEY="${KEY:-$CFG_DIR/selkies.key}"
BIND_WSS="${BIND_WSS:-127.0.0.1:10000}"

mkdir -p "$CFG_DIR"

xpra_running() {
  "$XPRA" info "$DISP" >/dev/null 2>&1
}

start_server() {
  local args=()
  local b
  for b in $BIND_WSS; do
    args+=(--bind-wss="$b")
  done
  local child="${WECHAT_XPRA_CHILD:-$ROOT/server/wechat-xpra-child.sh}"
  [ -f "$child" ] || child="$(cd "$(dirname "$0")" && pwd)/wechat-xpra-child.sh"
  export XPRA_DISPLAY="$DISP" WECHAT_BIN="$WECHAT"
  "$XPRA" start "$DISP" \
    --start-child="$child" \
    "${args[@]}" \
    --wss-auth="file:filename=$PASSWORD_FILE" \
    --ssl-cert="$CERT" \
    --ssl-key="$KEY" \
    --html="$WWW_DIR" \
    --daemon=yes
}

# 保证微信窗口可见：自动点「进入微信」、还原被隐藏的 corral、修复空白重绘
ensure_wechat() {
  export DISPLAY="$DISP"
  local wid geom w h cid corral
  wid=$(xdotool search --onlyvisible --name "$WINDOW_NAME" 2>/dev/null | tail -1)
  if [ -n "$wid" ]; then
    geom=$(xdotool getwindowgeometry --shell "$wid" 2>/dev/null)
    w=$(echo "$geom" | sed -n 's/^WIDTH=//p')
    h=$(echo "$geom" | sed -n 's/^HEIGHT=//p')
    # 内容空白/黑屏时，用 1px 尺寸变化强制微信自绘窗口重绘
    local shot="$CFG_DIR/.xpra-check.png"
    import -window "$wid" "$shot" >/dev/null 2>&1
    local lum
    lum=$(python3 - "$shot" <<'PYCHK'
import sys
try:
    from PIL import Image, ImageStat
    im = Image.open(sys.argv[1]).convert('L')
    im.thumbnail((160, 160))
    print('%.1f' % ImageStat.Stat(im).mean[0])
except Exception:
    print('128')
PYCHK
)
    if python3 -c "import sys; sys.exit(0 if float(sys.argv[1]) < 12 or float(sys.argv[1]) > 252 else 1)" "$lum"; then
      cid=$(xwininfo -root -tree 2>/dev/null | grep '"微信"' | head -1 | awk '{print $1}')
      corral=$(xwininfo -root -tree 2>/dev/null | grep -B2 "0x$(printf '%x' "$cid")" | grep 'Xpra-CorralWindow' | head -1 | awk '{print $1}')
      [ -n "$corral" ] && xdotool windowmap "$corral" 2>/dev/null
      xdotool windowsize "$cid" $((w-1)) "$h" 2>/dev/null
      sleep 0.3
      xdotool windowsize "$cid" "$w" "$h" 2>/dev/null
      xdotool windowmap "$corral" 2>/dev/null
      xdotool windowmap "$cid" 2>/dev/null
      return 0
    fi
    # 登录入口弹窗（280x380）：识别绿色「进入微信」按钮并点击
    if [ "$w" = "280" ] && [ "$h" = "380" ]; then
      local shot="$CFG_DIR/.xpra-entry.png"
      import -window "$wid" "$shot" >/dev/null 2>&1
      local pt
      pt=$(python3 - "$shot" <<'PY'
import sys
try:
    from PIL import Image
    im = Image.open(sys.argv[1]).convert('RGB')
    xs, ys = [], []
    for y in range(int(im.height*0.65), int(im.height*0.85)):
        for x in range(int(im.width*0.2), int(im.width*0.8)):
            r,g,b = im.getpixel((x,y))
            if g > 150 and g > r+60 and g > b+60:
                xs.append(x); ys.append(y)
    if len(xs) > 200:
        print('%d,%d' % (sum(xs)//len(xs), sum(ys)//len(ys)))
except Exception:
    pass
PY
)
      if [ -n "$pt" ]; then
        local ax ay
        ax=$(xdotool getwindowgeometry --shell "$wid" | sed -n 's/^X=//p')
        ay=$(xdotool getwindowgeometry --shell "$wid" | sed -n 's/^Y=//p')
        xdotool mousemove $((ax + ${pt%,*})) $((ay + ${pt#*,})) click 1
      fi
    fi
    return 0
  fi
  # 窗口不可见：找到微信窗口及其 Xpra corral 父窗口并映射
  cid=$(xwininfo -root -tree 2>/dev/null | grep '"微信"' | head -1 | awk '{print $1}')
  if [ -z "$cid" ]; then
    if ! pgrep -f "^$(basename "$WECHAT")$" >/dev/null; then
      DISPLAY="$DISP" "$WECHAT" >/dev/null 2>&1 &
    fi
    return 1
  fi
  corral=$(xwininfo -root -tree 2>/dev/null | grep -B2 "0x$(printf '%x' "$cid")" | grep 'Xpra-CorralWindow' | head -1 | awk '{print $1}')
  [ -n "$corral" ] && xdotool windowmap "$corral" 2>/dev/null
  xdotool windowmap "$cid" 2>/dev/null
  local mw mh
  mw=$(xdotool getwindowgeometry --shell "$cid" | sed -n 's/^WIDTH=//p')
  mh=$(xdotool getwindowgeometry --shell "$cid" | sed -n 's/^HEIGHT=//p')
  if [ "$mw" = "280" ] && [ "$mh" = "380" ]; then
    xdotool windowmove "$cid" 818 272 2>/dev/null
  else
    xdotool windowmove "$cid" "$WINDOW_X" "$WINDOW_Y" 2>/dev/null
  fi
  sleep 0.4
  if ! xdotool search --onlyvisible --name "$WINDOW_NAME" >/dev/null 2>&1; then
    local w0 h0
    w0=$(xdotool getwindowgeometry --shell "$cid" | sed -n 's/^WIDTH=//p')
    h0=$(xdotool getwindowgeometry --shell "$cid" | sed -n 's/^HEIGHT=//p')
    xdotool windowsize "$cid" $((w0-1)) "$h0" 2>/dev/null
    sleep 0.3
    xdotool windowsize "$cid" "$w0" "$h0" 2>/dev/null
    xdotool windowmap "$corral" 2>/dev/null
    xdotool windowmap "$cid" 2>/dev/null
  fi
}

xpra_running || start_server
while true; do
  xpra_running || { start_server; sleep 3; }
  ensure_wechat
  sleep 2
done
