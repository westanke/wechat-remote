# 微信远程共享（wechat-remote）

**在本机登录微信，让其他电脑 / 平板 / 手机只看到并操作微信这一个窗口。**

微信 Linux 版原生登录后，不把整个桌面、也不把微信窗口塞进 VNC 的共享会话里，而是：
用 **Xpra 5.0.9** 在独立 X11 显示（`:101`）只运行 `/usr/bin/wechat` 一个窗口，通过 **WSS + HTML5 浏览器客户端**对外提供单窗口远程桌面；再用轻量 **原生外壳**（Windows / Linux / Android）把网页包成独立应用窗口，配合 `wechatremote://` 协议一键拉起。

- 本机微信登录一次即可长期保持在线，其他设备打开链接即用，无需重复扫码。
- 远程端只看到微信窗口，看不到宿主桌面、文件和其他程序。
- 外壳为原生独立窗口：独立任务栏图标、无浏览器地址栏/工具栏、中文标题「微信」、自动居中贴边、支持最小化后自动唤醒。
- 全部密码 / 证书 / 内网地址 / 签名密钥放在 `private/`（**已被 .gitignore 排除，不入库**），仓库里只有可复用的源码与模板。

---

## 开源仓库

| 平台 | 地址 |
|---|---|
| GitHub | <https://github.com/westanke/wechat-remote> |
| Gitee（镜像，国内访问更快） | <https://gitee.com/westanke/wechat-remote> |

```bash
git clone https://gitee.com/westanke/wechat-remote.git
# 或
git clone https://github.com/westanke/wechat-remote.git
```

> **本仓库只发布源码，不发布预编译外壳二进制**：外壳在构建时会把「你自己的服务器地址 + 密码」注入二进制（`-ldflags -X main.privURL=...`），预编译包会连同地址和密码一起流出去。使用者请按下面「客户端使用 → 方式 B」自行构建一次，或直接用「方式 A：浏览器」零安装访问。

---

## 目录结构

```
wechat-remote/
├── README.md                          # 本文档
├── .gitignore                         # 排除 private/ 及所有涉密/编译产物
├── .env.example                       # 统一配置演示（服务端 + 桌面壳 + Android 壳共用一份）
├── config/
│   ├── env.sh                         # 统一配置加载器
│   ├── wechat-remote.service.example  # systemd 用户服务模板
│   └── wechat-remote-upload.service.example # 上传桥 systemd 服务模板
│   └── wechat-remote-file-forward.service.example # 微信文件自动推送服务模板
├── server/
│   ├── install.sh                     # 安装/升级服务端（幂等）
│   ├── wechat-xpra.sh                 # 核心守护：启动 Xpra + 微信窗口保活/唤醒/重绘修复
│   ├── wechat-upload-bridge.py        # 本机文件/图片上传桥（模板匹配 + 相对坐标）
│   ├── assets/folder-icon.png         # 微信工具栏文件夹图标模板
│   ├── wechat-file-forward.py         # 微信收到的文件经 Xpra 原生 file-transfer 推到本机
│   ├── patches/
│   │   ├── http_handler.py.patch      # Xpra /download/ 强制 attachment，避免浏览器直接打开 exe/deb
│   │   └── Window.js.patch            # HTML5 窗口居中、隐藏内层标题栏、弹窗偏移、中文标题
│   └── html/
│       ├── shell-download.fragment.html # 下载外壳 / 一键拉起区块
│       └── upload-button.fragment.html  # 「发本机文件/图片」悬浮按钮
├── scripts/
│   ├── generate-cert.sh               # 生成自签 TLS 证书
│   ├── wechat-url                     # 打印带密码的访问地址
│   ├── wechat-passwd                  # 换密码并重启服务
│   └── wechat-open /                  # 本机独立窗口打开
├── shells/
│   ├── desktop/                       # Go 源码（含 Windows 桌面快捷方式）+ 构建脚本 + 图标
│   └── android/                       # Android 13 WebView 壳源码（无 Gradle）+ 构建脚本
└── private/                           # 【不入库】密码、证书、.env、keystore、构建产物
```

---

## 工作原理

```
┌──────────────────────── 本机（Linux / UOS） ────────────────────────┐
│  /usr/bin/wechat（原生 Linux 微信，已扫码登录）                       │
│       │  唯一窗口，跑在 Xpra 的 :101 虚拟显示里                       │
│       ▼                                                            │
│  Xpra 5.0.9 (Python 3.8)  ──WSS + 自签 TLS + 密码──▶  HTML5 客户端   │
│       ▲                                                            │
│  wechat-xpra.sh 守护：窗口消失→重新映射 corral；                      │
│  最小化/黑屏→1px 尺寸变化强制重绘；登录弹窗→自动点「进入微信」          │
└────────────────────────────────────────────────────────────────────┘
                       ▲ HTTPS/WSS（仅内网或 Tailscale）
                       │
  其他电脑/平板/手机：浏览器直接打开，或安装原生外壳 App 打开独立窗口
```

为什么不用 `x11vnc -id <wid>`：X11 的 `_NET_WM_STATE_HIDDEN` 由窗口管理器维护，Xpra 的 `Xpra-CorralWindow` 会在最小化时 unmap 整个父窗口，导致 `x11vnc -id` 拿到黑屏/0×0。Xpra 原生 HTML5 客户端直接跟随 corral 的 map/unmap，配合守护脚本重绘，稳定得多。

---

## 依赖准备

| 组件 | 说明 |
|---|---|
| Linux 微信 | `/usr/bin/wechat`（官方 Linux 4.x 版，先在本机扫码登录一次） |
| Python 3.8 | Xpra 5.0.9 需要；不要动系统 Python，推荐独立安装到 `/opt/python38` |
| Xpra 5.0.9 | 服务端，含 Python 3.8 依赖（见项目 `setup.py`）；HTML5 客户端另需 `xpra-html5-5.0.9` |
| 系统工具 | `xdotool`、`xwininfo`、`xprop`、`imagemagick`（`import`）、`python3-pil`、`openssl`、`patch` |
| systemd --user | 开机自启与守护 |
| 外壳构建（可选） | Go 1.21+（已验证 1.23.6）；Android 壳需 Android SDK 33 + build-tools 33.0.3 + JDK 17 |

示例（Debian / UOS x86_64，Python 3.8 独立安装）：

```bash
# 1. Python 3.8（如系统已自带 3.8 可跳过）
sudo apt install -y build-essential libssl-dev zlib1g-dev libffi-dev \
  libglib2.0-dev libgtk-3-dev libx264-dev libvpx-dev libwebp-dev \
  libavcodec-dev libavformat-dev libavutil-dev libswscale-dev liblz4-dev \
  libbrotli-dev xdotool x11-utils imagemagick python3-pil openssl patch

# 2. Xpra 5.0.9（Python 3.8 环境）
python3.8 -m venv /opt/python38
/opt/python38/bin/pip install -U pip setuptools wheel
/opt/python38/bin/pip install 'xpra==5.0.9' websocket-client
# 生成可执行启动器 ~/.local/bin/xpra（shebang 指向 /opt/python38/bin/python3.8）
# 3. 下载 xpra-html5-5.0.9 客户端文件，放到 ~/.local/share/xpra-www/
```

> Xpra 与 HTML5 客户端的具体安装随发行版差异较大；若系统 Python 已是 3.8，可直接 `pip3 install --user xpra==5.0.9`。只要保证 `XPRA_BIN` 指向的启动器能运行 `xpra start/info` 即可。

---

## 服务端安装

```bash
git clone https://gitee.com/westanke/wechat-remote.git && cd wechat-remote

# 指定要监听的地址（空格分隔，建议只填内网 IP 或 Tailscale IP，勿绑 0.0.0.0）
cp .env.example .env             # 统一配置：服务端、桌面壳、Android 壳都读这一份
# 编辑 .env，至少把 BIND_WSS 改为本机实际的内网/Tailscale IP
bash server/install.sh          # 生成密码/自签证书/守护配置、打补丁（默认不启用自启、不启动服务）
bash scripts/wechat-url         # 打印可直接发给其他设备的登录链接
```

`install.sh` 会做：
1. 在 `~/.config/wechat-remote/` 生成随机密码、自签证书、`.env` 配置（权限 600）；
2. 安装 `wechat-xpra.sh` 与三个 systemd 用户服务单元（**默认不 enable、不启动**；需要自启时设 `ENABLE_AUTOSTART=1` 重跑）；
3. 给 Xpra 的 `http_handler.py`（下载附件响应头）、HTML5 `Window.js`（居中/隐藏内层标题栏/中文标题）与 `Client.js`（开启键盘捕获、快捷键仲裁）打幂等补丁；
4. 加 `--html` 参数可顺便把「下载外壳 / 一键拉起」区块注入 Xpra 的 `index.html` / `connect.html`。
5. 打印访问地址与手动启动命令。

常用运维：

```bash
bash scripts/wechat-url                 # 查看地址（含密码）
bash scripts/wechat-passwd              # 随机换密码，旧链接立即失效
bash scripts/wechat-passwd 'MyNewPass'  # 指定新密码
# 手动启动 / 停止（默认不随机启动）
systemctl --user start wechat-remote.service wechat-remote-upload.service wechat-remote-file-forward.service
systemctl --user stop wechat-remote.service wechat-remote-upload.service wechat-remote-file-forward.service
systemctl --user status wechat-remote   # 查看服务状态
journalctl --user -u wechat-remote -f   # 跟踪日志
```

所有配置集中在仓库根目录 `.env`（演示见 `.env.example`，含注释与四段分区：公共路径与凭据 / 服务端 / 客户端外壳构建 / 本机独立窗口）。`install.sh` 会把 `.env` 同步成守护进程专用的 `~/.config/wechat-remote/wechat-remote.env`（绝对路径，与仓库位置解耦）；改完 `.env` 重跑 `install.sh` 即可生效。关键项：

| 变量 | 含义 |
|---|---|
| `BIND_WSS` | WSS 监听地址:端口，空格分隔多个网卡 |
| `XPRA_BIN` / `XPRA_PYTHON` | Xpra 启动器与 Python 3.8 目录 |
| `DISPLAY_NUM` | 虚拟显示号，默认 `:101` |
| `WECHAT_BIN` / `WINDOW_NAME` | 微信路径与窗口标题正则 |
| `PASSWORD_FILE` / `CERT` / `KEY` | 密码文件与自签证书路径 |
| `WINDOW_X` / `WINDOW_Y` | 微信主窗口在 Xpra 桌面中的初始坐标 |

---

## 客户端使用

### 方式 A：浏览器（零安装）
其他电脑 / 平板打开 `wechat-url` 打印的 `https://<主机>:<端口>/?password=<密码>`；
自签证书首次需点「高级 → 继续信任」。建议用 Edge/Chrome 的「安装为应用/PWA」获得无地址栏窗口。

### 方式 B：原生外壳（推荐）
外壳本质是用系统 Edge/Chrome `--app=`（或 Android WebView）全屏加载上面那个 URL，因此：
- 独立任务栏图标，无地址栏、无浏览器工具栏；
- 内嵌 `wechatremote://` 自定义协议处理，网页点「一键拉起独立微信窗口」即打开独立窗口；
- Windows 外壳首次运行会把自身复制到 `%LOCALAPPDATA%\WeChatRemote\WeChatRemote.exe`、释放图标并在桌面创建「微信远程共享」快捷方式，同时写入 `HKCU\Software\Classes\wechatremote`；Linux 外壳写 `~/.local/share/applications/wechat-remote.desktop`；
- URL 与密码由构建脚本从私有 `.env` 注入二进制，**源码里不含任何密码或 IP**。

构建：

```bash
# 桌面四平台（Win x64/arm64、Linux amd64/arm64 + deb；输出到 private/dist/）
bash shells/desktop/build.sh

# Android 13 平板 APK（输出到 private/dist/WeChatRemote-android13.apk）
bash shells/android/build.sh
```

外壳构建直接读取仓库根目录 `.env` 里的 `PASSWORD_FILE`、`BIND_WSS`、`WECHAT_REMOTE_URL`、`VERSION`、`OUT_DIR`、`GO_BIN`、`ANDROID_HOME`、`ANDROID_KEYSTORE` 等；也可设 `WECHAT_REMOTE_ENV` 指向另一份配置，或临时用 `WECHAT_REMOTE_URL` / `WECHAT_REMOTE_LAN_URL` 覆盖地址。
Android 壳仅对配置中的两个主机放行自签证书（`onReceivedSslError`），并注册 `wechatremote://`；按返回键是 `moveTaskToBack(true)`，保持 WSS 不断线。

把 `private/dist/` 里的产物拷到 `~/.local/share/xpra-www/download/`，即可从登录页直接下载。

---

## 发本机图片 / 文件（方案 B+C）

远端通过微信聊天窗口发图/发文件时，默认弹的是**服务端**的文件选择框。开启上传桥后，可以做到「点远端按钮 → 选**本机**图片或文件 → 直接发到微信」，服务端只做中转，不新开端口、不新开证书、不碰微信网络流量：

1. 远端网页/壳里点右下角「📎 发本机文件/图片」按钮（或直接把本机文件拖入远程窗口、在页面 `Ctrl+V` 粘贴本机截图），文件经 Xpra 现有 WSS 加密+密码通道上传到服务端 `UPLOAD_DIR`（默认 `~/Downloads`）。
2. `wechat-upload-bridge.py` 轮询该目录，等文件写完（有启动水位线，不会把历史文件误发）：
   - 统一走微信「发送文件」对话框：用 `Ctrl+L` 输入目录再输入文件名选中 → 点「发送」。图片会被微信自动识别为图片消息，其他文件为文件卡片；**不依赖 X11 剪贴板图片粘贴**，既兼容更多微信版本，也减少触发微信安全风控。
3. 发送成功后删除 `UPLOAD_DIR` 里的临时文件；`UPLOAD_KEEP=1` 时归档到 `UPLOAD_SENT_DIR`。

上传桥由 `install.sh` 作为独立 systemd 用户服务 `wechat-remote-upload.service` 安装（默认不自启，随 `wechat-remote.service` 手动启动，或设 `ENABLE_AUTOSTART=1` 启用自启）。`.env` 中相关配置：

| 变量 | 含义 |
|---|---|
| `UPLOAD_DIR` | Xpra 上传落点，默认 `~/Downloads` |
| `UPLOAD_SENT_DIR` / `UPLOAD_KEEP` | 归档目录 / 是否保留已发文件（默认 0=删除） |
| `UPLOAD_POLL_MS` | 轮询间隔毫秒，默认 500 |
| `WECHAT_COORD_MODE` | `relative`（默认，按窗口宽高比例）或 `absolute`（按像素） |
| `WECHAT_INPUT_X/Y` | 微信输入框点击坐标（默认相对窗口宽高比例） |
| `WECHAT_FILE_BTN_X/Y` | 微信工具栏「文件夹」按钮坐标 |
| `WECHAT_SEND_BTN_X/Y` | 微信「发送」按钮坐标 |

> **前提**：先在远程微信窗口里打开目标聊天（如「文件传输助手」），再点「📎 发本机文件/图片」；上传桥只发往当前打开的聊天，不会替你切换会话（避免会话列表实时变动导致误发到群）。`WECHAT_FILE_TRANSFER_X/Y` 是可选的高级项，默认留空。
>
> **自适应定位**：桥先用 `server/assets/folder-icon.png` 在微信窗口底部工具栏做模板匹配精确定位「文件夹」按钮（容忍窗口尺寸与工具栏图标数量变化），匹配不到时回退到相对比例坐标；发送按钮与输入框按窗口宽高比例换算，`xwininfo` 取窗口绝对位置，窗口移动也不影响。若微信主题/版本变化导致图标样式改变，可替换 `server/assets/folder-icon.png`，或设 `WECHAT_COORD_MODE=absolute` 用像素坐标并重启服务。Android 13 壳已实现 `onShowFileChooser`，可直接在平板上选相册/文件。
>
> **Deepin/UOS 文件对话框**：Xpra 启动微信时通过 `server/wechat-xpra-child.sh` 给微信独立 `dbus-run-session`，使 `dde-file-dialog` 弹在 Xpra 显示内、不干扰宿主桌面，上传桥才能稳定自动选文件。
>
> **微信锁屏保护**：微信 Linux 可能定时自动锁定（「Linux 微信已被锁定」）。上传桥会检测锁屏遮罩并暂停发送（日志提示「请在手机微信解锁后再继续」），文件留在 `~/Downloads` 不丢失；手机解锁后自动恢复处理。
>
> **安全提示**：短时间高频自动点击/粘贴可能触发微信「Linux 微信已被锁定」风控，按提示在手机微信上点「解锁」即可恢复；建议把 `UPLOAD_POLL_MS` 保持默认 500ms 以上，不要并发批量刷消息。

## 把微信收到的文件保存到当前主机（原生 file-transfer）

不需要自建静态下载目录、软链或收件箱页面。Xpra 协议自带双向文件传输（`file-send` / `file-request`，64KB 分块 + sha256 校验），HTML5 客户端 `Client.js` 的 `save_file()` 会把收到的文件按**原中文文件名**直接保存到当前浏览器的下载目录。

`server/wechat-file-forward.py` 由 `install.sh` 安装为独立 systemd 用户服务 `wechat-remote-file-forward.service`：

- 监听 `WECHAT_FILES_DIR`（自动探测 `/media/wangke/OFFICE/Chat/xwechat_files`，否则 `~/Documents/xwechat_files`）下的 `*/msg/file/` 与 `*/msg/video/`；
- 首次启动只登记已有文件为基线（不灌历史），此后新收到的文件写完 2 秒后调用 `xpra control :101 send-file <绝对路径>` 推送；
- 客户端尚未连接时留在待发队列，连上后自动补发；超过 200MB 的文件跳过；
- 文件全程走加密 WSS 通道，不新增端口、不暴露静态目录，客户端浏览器按原文件名保存。

手动补发历史文件：`~/.config/wechat-remote/wechat-file-forward.py --send-all`；推送单个文件：`--send <路径>`。

## 补丁说明

- `server/patches/http_handler.py.patch`：Xpra 默认的 `/download/` 有时返回内联类型，浏览器会直接打开 exe/deb；补丁强制 `Content-type: application/octet-stream` + `Content-Disposition: attachment; filename="..."`。
- `server/patches/Window.js.patch`：
  - 主窗口在浏览器视口内自动居中，弹窗（`override_redirect`）跟随同一偏移量；
  - 隐藏 HTML5 客户端内层标题栏（`topoffset = 0`），只保留微信自带标题栏；
  - 页面标题固定「微信」。
- `server/patches/Client.js.patch`：Xpra 5.0.9 的 HTML5 客户端默认 `capture_keyboard = false`（键盘完全不转发），补丁开启键盘捕获并加入快捷键仲裁（详见下节）。
- `server/patches/ime-client.js`：本地输入法（IME）支持脚本，包装 `XpraClient.prototype.do_init_keyboard`，独立加载、不改上游源码（详见下节）。

打补丁用 `patch -p1 <file>`；若 Xpra / HTML5 客户端版本不同导致 hunk 不匹配，按补丁内容手工合并即可。

---

## 快捷键策略（微信自带快捷键：能用就透传，用不了就禁用）

Xpra 5.0.9 上游 HTML5 客户端把 `capture_keyboard` 写死为 `false`，键盘事件不会发给远端微信。本项目通过 `Client.js.patch` 打开键盘捕获，并在**页面捕获阶段**对浏览器/系统保留组合做仲裁，保证「能用的透传，用不了的干脆禁用」：

- **透传给远端微信**（微信自带快捷键均可正常生效）：`Enter`、`Esc`、`Tab`、`Backspace`、方向键、`Ctrl+A/C/Z/Y/X/C/V/F/S`、`Alt+A`（截图）等普通组合与全部文字输入。
- **禁用（吞掉 keydown/keyup，既不触发本地浏览器行为，也不发送半截按键给微信）**：
  - `Win`/`Cmd`（meta）单键与组合、`Ctrl+Alt+*`；
  - `Ctrl+W/N/T/Q/R/P/S/U/J/L/O/0/-/=/+/[/]`、`Ctrl+Shift+I/J/C/B/N/T/P/S/M/Delete`；
  - `F5`、`F11`、`F12`、`Alt+←/→/Tab/F4`。
- **Android 平板壳**：`MainActivity.dispatchKeyEvent()` 在原生层用同一张禁用表拦截硬件键盘组合，其余交给 WebView 转发；桌面 `--app=` 壳由页面补丁统一处理。
- **剪贴板例外**：`Ctrl+C/X/V`、`Shift+Insert` 仍允许浏览器默认行为，以维持本机↔远端剪贴板同步。
- 若浏览器进程级保留键（如 Chrome 的 `Ctrl+W` 关闭 `--app=` 窗口）在个别版本上仍被系统抢走，属浏览器自身行为，页面无法覆盖；此时改用 Android 壳或普通浏览器标签页即可。

---

## 本地输入法（中文 / 日文 / 韩文等 IME）

Xpra 5.0.9 的 HTML5 客户端只把 `keydown`/`keyup` 转成 `key-action` 包发给服务端，不处理 `composition` 事件，直接按本地输入法打字时 `keyCode=229` 会被丢弃，中文无法进入远端微信。

`server/patches/ime-client.js` 由 `install.sh` 自动装到 `$WWW/js/ime-client.js` 并在 `js/Client.js` 之后引入：

- 页面内放一个透明 `textarea` 常驻承接本地 IME（Windows 微软拼音/搜狗、UOS fcitx、Android Gboard/搜狗均可）；
- 该 `textarea` 对浏览器可见（文字/背景/光标透明而非 `opacity:0`，避免部分 WebView 不激活 IME），并用 `focusin/blur` 守护焦点，点击微信画布后仍保持输入焦点；
- 英文、回车、删除、方向键及快捷键照常转发给 Xpra；组合中的按键只交给本地输入法组字，不发给远端；
- 组合结束得到中文后，经 Xpra 已有的加密 WSS 剪贴板通道（`clipboard-token`）推送到服务端 `:101` 的 `CLIPBOARD`，再模拟 `Ctrl+V` 让微信粘贴；不新增端口、不改动 Xpra 源码；
- 桌面壳与 Android 壳加载的都是同一套服务端页面，因此**无需重新构建客户端外壳**，重跑 `bash server/install.sh --html` 并在客户端强制刷新（Ctrl+F5）即可生效。

---

## 安全须知

1. **自签证书 + URL 带密码** 只适合可信内网或 Tailscale/ZeroTier 组网；**不要绑定 `0.0.0.0` 或直接公网暴露**，建议配合防火墙只放行可信来源。
2. 密码写在 URL 里会进入浏览器历史/服务日志，请定期用 `scripts/wechat-passwd` 更换，换完旧链接立即失效。
3. 所有涉密文件（`private/`、`.env`、`password`、`*.crt`/`*.key`、`*.jks`）已在 `.gitignore` 中排除；提交前可用 `git grep -n 'password='` 复核无真实凭据入库。
4. 微信窗口在远端可完整聊天、收发文件，等同于本机微信操作权，请按需分发链接。

---

## 常见问题

- **换电脑后看不到聊天记录 / 提示重新登录**：微信自身登录态失效，在远端窗口扫码重新登录一次即可；守护脚本会自动点「进入微信」。
- **最小化后恢复是白屏/黑屏**：`wechat-xpra.sh` 每 2 秒检测亮度，异常时用 1px 尺寸变化强制微信自绘窗口重绘并重新 map `Xpra-CorralWindow`。
- **弹出聊天窗口跑到屏幕外**：`Window.js.patch` 对 `override_redirect` 弹窗加与主窗口相同的偏移，且 `wechat-xpra.sh` 在窗口不可见时重新映射并摆放。
- **下载外壳被浏览器直接打开而不是保存**：应用 `http_handler.py.patch` 并重启 Xpra 服务。
- **Android 提示证书不受信任**：外壳仅放行配置中的主机；若修改了监听地址，需重新运行 `shells/android/build.sh`。
