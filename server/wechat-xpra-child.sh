#!/bin/bash
# 在 Xpra 显示中给微信一个独立 D-Bus 会话，
# 使文件选择框（dde-file-dialog / xdg-desktop-portal）也落在 Xpra 显示内，
# 且不影响宿主桌面的文件对话框；也是上传桥可靠工作的前提。
export DISPLAY="${XPRA_DISPLAY:-:101}"
export XAUTHORITY="${XAUTHORITY:-$HOME/.Xauthority}"
exec dbus-run-session -- "${WECHAT_BIN:-/usr/bin/wechat}" "$@"
