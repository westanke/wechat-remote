#!/usr/bin/env python3
"""本地文件/图片上传桥：把 Xpra 上传来的本机文件直接送进微信聊天窗口。

原理：
  - 远端通过 Xpra HTML5 客户端（「服务→上传文件」、拖放、Ctrl+V 或壳里的「发本机文件」按钮）
    把本机文件经现有 WSS 加密+密码通道传到服务端的 UPLOAD_DIR（默认 ~/Downloads）。
  - 本桥轮询该目录，等文件写完按类型处理：
      * 图片：写入 X11 剪贴板 image/png → 聚焦微信输入框 Ctrl+V → 点发送（方案 C）
      * 其他文件：自动打开微信「发送文件」对话框（DDE/GTK），Ctrl+L 输入目录与文件名
        → 选中文件 → 点发送（方案 B）
  - 不新开端口、不新开证书、不接触微信网络流量，完全复用现有 Xpra 通道。
"""
import argparse
import io
import logging
import os
import shutil
import subprocess
import sys
import time

SKIP_EXTS = {'.part', '.tmp', '.crdownload', '.idsig'}

log = logging.getLogger('wechat-upload-bridge')


def env(name, default=''):
    return os.environ.get(name, default)


def xdo(*args, display=None):
    e = os.environ.copy()
    if display:
        e['DISPLAY'] = display
    return subprocess.run(['xdotool', *[str(a) for a in args]],
                          env=e, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)


def sh(cmd, display=None):
    e = os.environ.copy()
    if display:
        e['DISPLAY'] = display
    return subprocess.run(cmd, shell=True, env=e,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True).stdout


def pump_gtk(ms=120):
    """在指定毫秒内持续处理 GLib 事件，确保剪贴板 owner 响应其他进程的 image/png 请求。"""
    g = _gtk()
    if not g:
        return
    ctx = g['GLib'].MainContext.default()
    end = time.time() + ms / 1000.0
    while time.time() < end:
        if ctx.pending():
            ctx.iteration(False)
        else:
            time.sleep(0.01)


_GTK = None


def _gtk():
    global _GTK
    if _GTK is None:
        try:
            import gi
            gi.require_version('Gtk', '3.0')
            gi.require_version('Gdk', '3.0')
            from gi.repository import Gtk, Gdk, GLib
            _GTK = {'Gtk': Gtk, 'Gdk': Gdk, 'GLib': GLib}
        except Exception as e:
            log.warning('GTK3 不可用（图片剪贴板功能受限）：%s', e)
            _GTK = False
    return _GTK or None


def set_clipboard_text(text):
    g = _gtk()
    if not g:
        return False
    cb = g['Gtk'].Clipboard.get(g['Gdk'].SELECTION_CLIPBOARD)
    cb.set_text(text, -1)
    cb.store()
    pump_gtk()
    return True


def find_wechat(display):
    """找到可见的微信主窗口（排除小弹窗/隐藏窗口）。"""
    out = xdo('search', '--onlyvisible', '--name', '^微信$', display=display).stdout.strip()
    for wid in reversed(out.splitlines()):
        wid = wid.strip()
        if not wid.isdigit():
            continue
        g = xdo('getwindowgeometry', '--shell', wid, display=display).stdout
        def num(key):
            for line in g.splitlines():
                if line.startswith(key + '='):
                    try:
                        return int(line.split('=', 1)[1])
                    except ValueError:
                        return 0
            return 0
        if num('WIDTH') >= 400 and num('HEIGHT') >= 400:
            return wid
    return None


def wechat_is_locked(display, wx):
    """检测微信 Linux 的「已被锁定」遮罩页（避免锁屏时误点坐标、误报已发送）。

    锁屏页特征：大面积浅灰底 (230,230,232) + 中央绿色「解锁以继续使用」按钮。
    通过 ImageMagick 直接把窗口截图输出到内存，不落盘，不依赖额外 Python 包。
    """
    try:
        e = os.environ.copy()
        e['DISPLAY'] = display
        r = subprocess.run(['import', '-window', str(wx), 'png:-'], env=e,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
        if r.returncode != 0 or not r.stdout:
            return False
        from PIL import Image
        im = Image.open(io.BytesIO(r.stdout)).convert('RGB')
        w, h = im.size
        if w < 600 or h < 600:
            return False
        pts = [(int(w * 0.5), int(h * 0.36)), (int(w * 0.5), int(h * 0.50)),
               (int(w * 0.76), int(h * 0.36))]
        bg_ok = sum(all(abs(c - t) <= 4 for c, t in zip(im.getpixel(p), (230, 230, 232)))
                    for p in pts) >= 2
        if not bg_ok:
            return False
        green = 0
        for y in range(int(h * 0.59), int(h * 0.66), 3):
            for x in range(int(w * 0.39), int(w * 0.61), 3):
                rr, gg, bb = im.getpixel((x, y))
                if rr < 60 and gg > 150 and bb < 160:
                    green += 1
        return green >= 20
    except Exception as exc:
        log.debug('锁屏检测跳过：%s', exc)
        return False


def wechat_origin(wx, display):
    """取微信窗口在根窗口中的绝对坐标（兼容 Xpra CorralWindow 偏移）。"""
    info = sh('xwininfo -id ' + str(wx), display)
    x = y = 0
    for line in info.splitlines():
        line = line.strip()
        if line.startswith('Absolute upper-left X:'):
            try:
                x = int(line.split(':', 1)[1].strip())
            except ValueError:
                pass
        elif line.startswith('Absolute upper-left Y:'):
            try:
                y = int(line.split(':', 1)[1].strip())
            except ValueError:
                pass
    return x, y


def wechat_size(wx, display):
    """取微信窗口当前宽高，按相对比例换算工具栏坐标，兼容窗口尺寸变化。"""
    out = xdo('getwindowgeometry', '--shell', wx, display=display).stdout
    w = h = 0
    for line in out.splitlines():
        if line.startswith('WIDTH='):
            w = int(line.split('=', 1)[1])
        elif line.startswith('HEIGHT='):
            h = int(line.split('=', 1)[1])
    return (w, h) if w >= 100 and h >= 100 else (844, 726)


def resolve_coords(cfg, w, h):
    """默认按窗口宽高比例定位；WECHAT_COORD_MODE=absolute 时按像素原值使用。"""
    if cfg['coord_mode'] == 'absolute':
        return {k: cfg[k] for k in ('input_x', 'input_y', 'file_btn_x', 'file_btn_y',
                                    'send_x', 'send_y', 'ft_x', 'ft_y')}
    def px(v, base):
        return None if v is None else int(round(v * base))
    return {
        'input_x': px(cfg['input_x'], w),
        'input_y': px(cfg['input_y'], h),
        'file_btn_x': px(cfg['file_btn_x'], w),
        'file_btn_y': px(cfg['file_btn_y'], h),
        'send_x': px(cfg['send_x'], w),
        'send_y': px(cfg['send_y'], h),
        'ft_x': px(cfg['ft_x'], w),
        'ft_y': px(cfg['ft_y'], h),
    }


def locate_folder_btn(wx, display, fallback_x, fallback_y):
    """在微信底部工具栏用文件夹图标模板匹配精确定位，兼容窗口尺寸/工具栏图标变化。"""
    tpl_path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            'assets', 'folder-icon.png')
    if not os.path.isfile(tpl_path):
        return fallback_x, fallback_y, False
    try:
        e = os.environ.copy()
        e['DISPLAY'] = display
        r = subprocess.run(['import', '-window', str(wx), 'png:-'], env=e,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=6)
        if r.returncode != 0 or not r.stdout:
            return fallback_x, fallback_y, False
        from PIL import Image, ImageChops, ImageStat
        im = Image.open(io.BytesIO(r.stdout)).convert('L')
        tpl = Image.open(tpl_path).convert('L')
        tw, th = tpl.size
        w, h = im.size
        best = None
        for y in range(max(0, h - 70), max(1, h - th - 4)):
            for x in range(int(w * 0.32), max(int(w * 0.32) + 1, int(w * 0.62) - tw)):
                patch = im.crop((x, y, x + tw, y + th))
                score = sum(ImageStat.Stat(ImageChops.difference(patch, tpl)).mean) / 3
                if best is None or score < best[0]:
                    best = (score, x + tw // 2, y + th // 2)
        if best and best[0] <= 3.0:
            return best[1], best[2], True
    except Exception as exc:
        log.debug('文件夹图标模板匹配跳过：%s', exc)
    return fallback_x, fallback_y, False


def find_file_dialog(display):
    """返回 (dialog_id, corral_id)，兼容 Xpra 的 Xpra-CorralWindow 包装。"""
    tree = sh('xwininfo -root -tree', display)
    lines = tree.splitlines()
    for i, line in enumerate(lines):
        if 'dde-file-dialog' in line or 'file-dialog' in line.lower() or '"打开"' in line or '"选择文件"' in line:
            did = line.strip().split()[0]
            corral = ''
            for prev in reversed(lines[max(0, i - 4):i]):
                if 'Xpra-CorralWindow' in prev:
                    corral = prev.strip().split()[0]
                    break
            return did, corral
    return None, None


def ensure_file_dialog(display, wx, origin, btn_x, btn_y, timeout=6):
    did, corral = find_file_dialog(display)
    if did:
        if corral:
            xdo('windowmap', corral, display=display)
        return did
    x, y = origin
    xdo('windowfocus', wx, display=display)
    xdo('mousemove', x + btn_x, y + btn_y, 'click', '1', display=display)
    end = time.time() + timeout
    while time.time() < end:
        time.sleep(0.25)
        did, corral = find_file_dialog(display)
        if did:
            if corral:
                xdo('windowmap', corral, display=display)
            pump_gtk()
            return did
    return None


def paste_into_path_bar(did, text, display):
    xdo('windowfocus', did, display=display)
    pump_gtk()
    xdo('key', '--clearmodifiers', 'ctrl+l', display=display)
    time.sleep(0.15)
    xdo('key', '--clearmodifiers', 'ctrl+a', display=display)
    set_clipboard_text(text)
    xdo('key', '--clearmodifiers', 'ctrl+v', display=display)
    pump_gtk(300)
    xdo('key', 'Return', display=display)


def send_click(wx, origin, btn_x, btn_y, display):
    x, y = origin
    xdo('windowfocus', wx, display=display)
    xdo('mousemove', x + btn_x, y + btn_y, 'click', '1', display=display)


def send_file(path, wx, origin, coords, display):
    # 可选：先点开「文件传输助手」会话，避免未打开聊天时工具栏按钮不存在
    if coords.get('ft_x') is not None and coords.get('ft_y') is not None:
        send_click(wx, origin, coords['ft_x'], coords['ft_y'], display)
        time.sleep(0.4)
    btn_x, btn_y, found = locate_folder_btn(wx, display,
                                            coords['file_btn_x'], coords['file_btn_y'])
    if not found:
        log.warning('未定位到微信工具栏文件夹图标（可能未打开聊天窗口），按默认比例尝试')
    did = ensure_file_dialog(display, wx, origin, btn_x, btn_y)
    if not did:
        log.warning('未能打开微信文件选择对话框')
        return False
    # DDE 文件对话框路径栏规则：先输入目录回车跳转，再输入纯文件名回车选中
    paste_into_path_bar(did, os.path.dirname(path), display)
    time.sleep(0.45)
    did2, corral2 = find_file_dialog(display)
    if did2:
        if corral2:
            xdo('windowmap', corral2, display=display)
        paste_into_path_bar(did2, os.path.basename(path), display)
    else:
        paste_into_path_bar(did, os.path.basename(path), display)
    time.sleep(0.6)
    send_click(wx, origin, coords['send_x'], coords['send_y'], display)
    return True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--env', default=os.path.expanduser('~/.config/wechat-remote/wechat-remote.env'))
    ap.add_argument('--once', action='store_true', help='只处理当前已有文件后退出（调试用）')
    ap.add_argument('--file', default='', help='直接发送指定文件（调试用，需在 UPLOAD_DIR 内）')
    args = ap.parse_args()

    logging.basicConfig(level=logging.INFO,
                        format='%(asctime)s [upload-bridge] %(levelname)s %(message)s')
    if os.path.isfile(args.env):
        for line in open(args.env, encoding='utf-8'):
            line = line.strip()
            if line and not line.startswith('#') and '=' in line:
                k, v = line.split('=', 1)
                os.environ.setdefault(k, v.strip().strip('"').strip("'"))

    cfg_dir = env('CFG_DIR', os.path.expanduser('~/.config/wechat-remote'))
    display = env('DISPLAY_NUM', ':101')
    upload_dir = os.path.expanduser(env('UPLOAD_DIR', os.path.expanduser('~/Downloads')))
    sent_dir = os.path.expanduser(env('UPLOAD_SENT_DIR', os.path.join(cfg_dir, 'uploads', 'sent')))
    state_file = os.path.join(cfg_dir, 'upload-bridge.state')
    poll_ms = int(env('UPLOAD_POLL_MS', '500'))
    keep = env('UPLOAD_KEEP', '0') == '1'
    cfg = {
        # 相对窗口宽高的比例（按 844x726 微信 Linux 窗口实测：文件夹 380,695 / 发送 795,695 / 输入框 500,635）
        'coord_mode': (env('WECHAT_COORD_MODE', 'relative') or 'relative').lower(),
        'input_x': float(env('WECHAT_INPUT_X', '0.646') or '0.646'),
        'input_y': float(env('WECHAT_INPUT_Y', '0.874') or '0.874'),
        'file_btn_x': float(env('WECHAT_FILE_BTN_X', '0.493') or '0.493'),
        'file_btn_y': float(env('WECHAT_FILE_BTN_Y', '0.961') or '0.961'),
        'send_x': float(env('WECHAT_SEND_BTN_X', '0.945') or '0.945'),
        'send_y': float(env('WECHAT_SEND_BTN_Y', '0.961') or '0.961'),
        'ft_x': float(env('WECHAT_FILE_TRANSFER_X', '')) if env('WECHAT_FILE_TRANSFER_X', '').strip() else None,
        'ft_y': float(env('WECHAT_FILE_TRANSFER_Y', '')) if env('WECHAT_FILE_TRANSFER_Y', '').strip() else None,
    }
    os.makedirs(upload_dir, exist_ok=True)
    os.makedirs(sent_dir, exist_ok=True)

    seen = {}
    if os.path.isfile(state_file):
        try:
            seen = eval(open(state_file, encoding='utf-8').read(), {'__builtins__': {}})
        except Exception:
            seen = {}
    failures = {}

    def save_state():
        tmp = state_file + '.tmp'
        with open(tmp, 'w', encoding='utf-8') as f:
            f.write(repr(seen))
        os.replace(tmp, state_file)

    start_ts = time.time() - 1.0
    log.info('启动：DISPLAY=%s UPLOAD_DIR=%s 坐标=%s', display, upload_dir, cfg)
    lock_state = {'last_log': 0.0}

    def poll():
        wx = find_wechat(display)
        if not wx:
            return True
        if wechat_is_locked(display, wx):
            now = time.time()
            if now - lock_state['last_log'] > 60:
                log.warning('微信处于「已被锁定」状态，暂停自动发送；请在手机微信解锁后再继续')
                lock_state['last_log'] = now
            return True
        origin = wechat_origin(wx, display)
        coords = resolve_coords(cfg, *wechat_size(wx, display))
        for name in sorted(os.listdir(upload_dir)):
            if name.startswith('.'):
                continue
            ext = os.path.splitext(name)[1].lower()
            if ext in SKIP_EXTS:
                continue
            path = os.path.join(upload_dir, name)
            if not os.path.isfile(path):
                continue
            st = os.stat(path)
            sig = (st.st_size, int(st.st_mtime))
            if st.st_size == 0:
                continue
            if st.st_mtime < start_ts:
                continue
            # 首次见到先记下签名，等下一轮确认文件已写完、大小稳定再发送
            prev = seen.get(name)
            if prev is None:
                seen[name] = sig
                save_state()
                log.info('等待文件写完：%s (%d B)', name, st.st_size)
                continue
            if prev[0] != st.st_size or time.time() - st.st_mtime < 0.4:
                seen[name] = sig
                save_state()
                continue
            log.info('处理上传：%s (%d B)', name, st.st_size)
            try:
                ok = send_file(path, wx, origin, coords, display)
            except Exception as e:
                log.exception('处理 %s 异常', name)
                ok = False
            if ok:
                seen.pop(name, None)
                failures.pop(name, None)
                if keep:
                    shutil.move(path, os.path.join(sent_dir, name))
                else:
                    os.remove(path)
                log.info('已发送：%s', name)
            else:
                n = failures.get(name, 0) + 1
                failures[name] = n
                seen.pop(name, None)
                if n >= 3:
                    log.error('连续失败 3 次，保留 %s 待人工处理', path)
                    failures.pop(name, None)
            save_state()
        if args.once:
            Gtk.main_quit()
        return True

    if args.file:
        target = os.path.abspath(args.file)
        if not os.path.isfile(target):
            log.error('文件不存在：%s', target)
            return
        wx = find_wechat(display)
        if not wx:
            log.error('未找到微信窗口')
            return
        if wechat_is_locked(display, wx):
            log.error('微信已被锁定，请先在手机微信解锁')
            return
        origin = wechat_origin(wx, display)
        coords = resolve_coords(cfg, *wechat_size(wx, display))
        ok = send_file(target, wx, origin, coords, display)
        log.info('--file %s：%s', target, '成功' if ok else '失败')
        return
    pump_gtk()
    GLib.timeout_add(poll_ms, poll)
    if args.once:
        poll()
    else:
        Gtk.main()


if __name__ == '__main__':
    try:
        import gi
        gi.require_version('Gtk', '3.0')
        gi.require_version('Gdk', '3.0')
        from gi.repository import Gtk, GLib
        globals()['Gtk'] = Gtk
        globals()['GLib'] = GLib
    except Exception as e:
        print('需要 python3-gi / GTK3：', e, file=sys.stderr)
        sys.exit(2)
    main()
