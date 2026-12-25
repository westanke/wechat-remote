#!/bin/bash
# 统一配置加载器：所有脚本共用仓库根目录 .env（服务端 / 桌面壳 / Android 壳）
# 查找顺序：WECHAT_REMOTE_ENV > 仓库根 .env > private/.env > 旧位置 ~/.config/wechat-remote/wechat-remote.env > .env.example
WR_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export WR_ROOT
if [ -n "${WECHAT_REMOTE_ENV:-}" ]; then
  WR_ENV_FILE="$WECHAT_REMOTE_ENV"
elif [ -f "$WR_ROOT/.env" ]; then
  WR_ENV_FILE="$WR_ROOT/.env"
elif [ -f "$WR_ROOT/private/.env" ]; then
  WR_ENV_FILE="$WR_ROOT/private/.env"
elif [ -f "$HOME/.config/wechat-remote/wechat-remote.env" ]; then
  WR_ENV_FILE="$HOME/.config/wechat-remote/wechat-remote.env"
else
  WR_ENV_FILE="$WR_ROOT/.env.example"
fi
export WR_ENV_FILE
[ -f "$WR_ENV_FILE" ] && . "$WR_ENV_FILE"

# 公共默认值（.env 未配置时兜底）
CFG_DIR="${CFG_DIR:-$HOME/.config/wechat-remote}"
WWW_DIR="${WWW_DIR:-$HOME/.local/share/xpra-www}"
PASSWORD_FILE="${PASSWORD_FILE:-$CFG_DIR/password}"
CERT="${CERT:-$CFG_DIR/selkies.crt}"
KEY="${KEY:-$CFG_DIR/selkies.key}"
OUT_DIR="${OUT_DIR:-$WR_ROOT/private/dist}"
BIND_WSS="${BIND_WSS:-127.0.0.1:10000}"
PORT="${PORT:-10000}"
VERSION="${VERSION:-1.0.3}"
UPLOAD_DIR="${UPLOAD_DIR:-$HOME/Downloads}"
UPLOAD_SENT_DIR="${UPLOAD_SENT_DIR:-$CFG_DIR/uploads/sent}"
UPLOAD_POLL_MS="${UPLOAD_POLL_MS:-500}"
UPLOAD_KEEP="${UPLOAD_KEEP:-0}"
WECHAT_COORD_MODE="${WECHAT_COORD_MODE:-relative}"
# 相对微信窗口宽高的比例（按 844x726 实测）；设 WECHAT_COORD_MODE=absolute 可改回像素
WECHAT_INPUT_X="${WECHAT_INPUT_X:-0.646}"
WECHAT_INPUT_Y="${WECHAT_INPUT_Y:-0.874}"
WECHAT_FILE_BTN_X="${WECHAT_FILE_BTN_X:-0.493}"
WECHAT_FILE_BTN_Y="${WECHAT_FILE_BTN_Y:-0.961}"
WECHAT_SEND_BTN_X="${WECHAT_SEND_BTN_X:-0.945}"
WECHAT_SEND_BTN_Y="${WECHAT_SEND_BTN_Y:-0.961}"
WECHAT_FILE_TRANSFER_X="${WECHAT_FILE_TRANSFER_X:-}"
WECHAT_FILE_TRANSFER_Y="${WECHAT_FILE_TRANSFER_Y:-}"
export CFG_DIR WWW_DIR PASSWORD_FILE CERT KEY OUT_DIR BIND_WSS PORT VERSION
export UPLOAD_DIR UPLOAD_SENT_DIR UPLOAD_POLL_MS UPLOAD_KEEP WECHAT_COORD_MODE
export WECHAT_INPUT_X WECHAT_INPUT_Y WECHAT_FILE_BTN_X WECHAT_FILE_BTN_Y WECHAT_SEND_BTN_X WECHAT_SEND_BTN_Y WECHAT_FILE_TRANSFER_X WECHAT_FILE_TRANSFER_Y
