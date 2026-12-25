#!/usr/bin/env python3
"""把 :101 上微信收到的文件，经 Xpra 原生 file-transfer 通道推到当前客户端主机。

原理：Xpra 协议自带双向文件传输（file-request / file-send，分块 64KB + sha256 校验），
HTML5 客户端 Client.js 的 save_file() 收到后按原文件名直接保存到浏览器下载目录。
服务端只需调用 `xpra control :101 send-file <绝对路径>`，无需自建静态目录、
软链、sidecar 或 HTTP 补丁，文件全程走已加密的 WSS 通道。

用法：
  wechat-file-forward.py --env ~/.config/wechat-remote/wechat-remote.env
  wechat-file-forward.py --once        # 扫一轮退出
  wechat-file-forward.py --send-all    # 连历史文件一起补发
  wechat-file-forward.py --send <path> # 主动推送指定文件
"""
import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

POLL_SECONDS = 3
MAX_FILE_SIZE = 200 * 1024 * 1024  # 200MB，避免浏览器一次性缓存过大
SETTLE_SECONDS = 2.0               # 文件写完 2 秒后再推，避免半截文件
SKIP_SUFFIXES = (".tmp", ".part", ".crdownload", ".db", ".db-shm", ".db-wal", ".dat")


def load_env(path):
    env = {}
    if path and os.path.isfile(path):
        for line in Path(path).read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            if len(v) >= 2 and v[0] == v[-1] and v[0] in ("'", '"'):
                v = v[1:-1]
            env[k] = v
    return env


def default_files_dir():
    candidates = [
        Path.home() / "Documents" / "xwechat_files",
        Path("/media/wangke/OFFICE/Chat/xwechat_files"),
    ]
    for c in candidates:
        if c.is_dir():
            return str(c)
    return str(candidates[0])


def iter_wechat_files(root):
    """只扫微信的文件/视频消息目录，避开 sqlite、头像、配置等缓存。"""
    root = Path(root)
    if not root.is_dir():
        return
    for sub in ("msg/file", "msg/video"):
        for base in root.glob("*/" + sub):
            if not base.is_dir():
                continue
            for path in base.rglob("*"):
                if not path.is_file() or path.name.startswith("."):
                    continue
                if path.suffix.lower() in SKIP_SUFFIXES:
                    continue
                try:
                    yield path
                except OSError:
                    pass


def xpra_send(display, xpra_bin, filename):
    cmd = [xpra_bin, "control", display, "send-file", str(filename)]
    try:
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           text=True, timeout=40)
    except Exception as e:
        return False, "调用 xpra 失败: %s" % e
    out = (p.stdout or "").strip()
    if p.returncode == 0:
        return True, out
    if "no clients found" in out.lower():
        return False, "waiting-for-client"
    return False, out or ("exit %s" % p.returncode)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--env", default=os.path.expanduser("~/.config/wechat-remote/wechat-remote.env"))
    ap.add_argument("--once", action="store_true")
    ap.add_argument("--send-all", action="store_true", help="连历史文件一并推送")
    ap.add_argument("--send", help="立即推送指定文件")
    args = ap.parse_args()

    env = load_env(args.env)
    display = env.get("DISPLAY_NUM", ":101")
    xpra_bin = env.get("XPRA_BIN", os.path.expanduser("~/.local/bin/xpra"))
    files_dir = env.get("WECHAT_FILES_DIR") or default_files_dir()
    cfg_dir = env.get("CFG_DIR") or os.path.expanduser("~/.config/wechat-remote")
    state_path = Path(cfg_dir) / "file-forward-state.json"

    def log(msg):
        sys.stdout.write("[file-forward] %s\n" % msg)
        sys.stdout.flush()

    if args.send:
        ok, info = xpra_send(display, xpra_bin, args.send)
        log("send %s -> %s" % (os.path.basename(args.send), info))
        return 0 if ok else 1

    state = {}
    if state_path.is_file():
        try:
            state = json.loads(state_path.read_text(encoding="utf-8"))
        except Exception:
            state = {}
    started = time.time()

    # 首次运行只登记现状，不把历史文件一次性灌给客户端；--send-all 例外
    if not state and not args.send_all:
        for path in iter_wechat_files(files_dir):
            try:
                st = path.stat()
                state[str(path)] = {"mtime": st.st_mtime, "size": st.st_size,
                                    "sent_at": started, "baseline": True}
            except OSError:
                pass
        log("基线登记 %d 个已有文件（目录 %s）；此后新收到的文件会自动推送" % (len(state), files_dir))
        state_path.parent.mkdir(parents=True, exist_ok=True)
        state_path.write_text(json.dumps(state, ensure_ascii=False, indent=1), encoding="utf-8")
        if args.once:
            return 0

    log("开始监听 %s -> xpra control %s send-file" % (files_dir, display))
    while True:
        changed = False
        now = time.time()
        for path in iter_wechat_files(files_dir):
            key = str(path)
            try:
                st = path.stat()
            except OSError:
                continue
            if not args.send_all and key in state:
                if abs(state[key].get("mtime", 0) - st.st_mtime) < 0.01 and state[key].get("size") == st.st_size:
                    continue
            if now - st.st_mtime < SETTLE_SECONDS:
                continue
            if st.st_size <= 0:
                continue
            if st.st_size > MAX_FILE_SIZE:
                log("跳过超大文件 %s (%d bytes)" % (path.name, st.st_size))
                state[key] = {"mtime": st.st_mtime, "size": st.st_size, "sent_at": now, "skipped": "too-large"}
                changed = True
                continue
            ok, info = xpra_send(display, xpra_bin, path)
            if not ok:
                if info != "waiting-for-client":
                    log("推送失败 %s: %s" % (path.name, info))
                continue  # 未成功则不记状态，等客户端连上后自动补发
            state[key] = {"mtime": st.st_mtime, "size": st.st_size, "sent_at": now}
            changed = True
            log("已推送 %s (%d bytes)" % (path.name, st.st_size))
        if changed:
            state_path.parent.mkdir(parents=True, exist_ok=True)
            tmp = state_path.with_suffix(".json.tmp")
            tmp.write_text(json.dumps(state, ensure_ascii=False, indent=1), encoding="utf-8")
            tmp.replace(state_path)
        if args.once:
            return 0
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    sys.exit(main())
