#!/bin/bash
# 生成自签 TLS 证书（仅用于可信内网 / Tailscale，勿直接暴露公网）
set -e
OUT="${1:-$HOME/.config/wechat-remote}"
mkdir -p "$OUT"
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$OUT/selkies.key" -out "$OUT/selkies.crt" -subj "/CN=wechat-remote" 2>/dev/null
chmod 600 "$OUT/selkies.key"
echo "证书：$OUT/selkies.crt"
echo "私钥：$OUT/selkies.key"
echo "客户端首次访问需信任此证书（直接点高级→继续，或导入系统信任）；Android 壳仅对配置中的两个主机放行。"
