// 微信远程共享轻量启动器：独立任务栏图标 + 系统 Edge/Chrome --app 独立窗口 + wechatremote:// 协议拉起
package main

import (
	_ "embed"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

//go:embed wechat.ico
var iconData []byte

// 构建时通过 -ldflags "-X main.privURL=... -X main.lanURL=..." 注入；
// 也可在运行时用 WECHAT_REMOTE_URL / WECHAT_REMOTE_LAN_URL 覆盖。
var (
	privURL string
	lanURL  string
)

func reachable(addr string) bool {
	c, err := net.DialTimeout("tcp", addr, 300*time.Millisecond)
	if err != nil {
		return false
	}
	c.Close()
	return true
}

func pickURL() string {
	priv := os.Getenv("WECHAT_REMOTE_URL")
	if priv == "" {
		priv = privURL
	}
	lan := os.Getenv("WECHAT_REMOTE_LAN_URL")
	if lan == "" {
		lan = lanURL
	}
	if lan == "" {
		return priv
	}
	addr := strings.TrimPrefix(priv, "https://")
	addr = strings.TrimPrefix(addr, "http://")
	if i := strings.Index(addr, "/"); i >= 0 {
		addr = addr[:i]
	}
	if reachable(addr) {
		return priv
	}
	return lan
}

func firstExisting(paths ...string) string {
	for _, p := range paths {
		if p == "" {
			continue
		}
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			return p
		}
	}
	return ""
}

func findBrowserWindows() string {
	pf86 := os.Getenv("ProgramFiles(x86)")
	pf := os.Getenv("ProgramFiles")
	local := os.Getenv("LOCALAPPDATA")
	return firstExisting(
		filepath.Join(pf86, `Microsoft\Edge\Application\msedge.exe`),
		filepath.Join(pf, `Microsoft\Edge\Application\msedge.exe`),
		filepath.Join(local, `Microsoft\Edge\Application\msedge.exe`),
		filepath.Join(pf, `Google\Chrome\Application\chrome.exe`),
		filepath.Join(pf86, `Google\Chrome\Application\chrome.exe`),
		filepath.Join(local, `Google\Chrome\Application\chrome.exe`),
	)
}

func findBrowserLinux() string {
	if p, err := exec.LookPath("microsoft-edge-stable"); err == nil {
		return p
	}
	if p, err := exec.LookPath("microsoft-edge"); err == nil {
		return p
	}
	for _, name := range []string{"google-chrome-stable", "google-chrome", "chromium", "chromium-browser", "browser"} {
		if p, err := exec.LookPath(name); err == nil {
			return p
		}
	}
	return ""
}

// 注册 wechatremote:// 协议，使浏览器点击「一键拉起」即可启动本外壳
func registerProtocolWindows(exe string) {
	if exe == "" {
		return
	}
	base := `HKCU\Software\Classes\wechatremote`
	cmd := fmt.Sprintf(`"%s" "%%1"`, exe)
	_ = exec.Command("reg", "add", base, "/ve", "/d", "URL:WeChatRemote", "/f").Run()
	_ = exec.Command("reg", "add", base, "/v", "URL Protocol", "/d", "", "/f").Run()
	_ = exec.Command("reg", "add", base+`\DefaultIcon`, "/ve", "/d", exe+",0", "/f").Run()
	_ = exec.Command("reg", "add", base+`\shell\open\command`, "/ve", "/d", cmd, "/f").Run()
}

func registerProtocolLinux() {
	home, err := os.UserHomeDir()
	if err != nil {
		return
	}
	dir := filepath.Join(home, ".local", "share", "applications")
	_ = os.MkdirAll(dir, 0755)
	desk := filepath.Join(dir, "wechat-remote.desktop")
	content := `[Desktop Entry]
Type=Application
Name=微信远程共享
Comment=一键打开本机微信远程共享（独立窗口，免密）
Exec=wechat-remote
Icon=wechat-remote
Terminal=false
MimeType=x-scheme-handler/wechatremote;
Categories=Network;
`
	if _, err := os.Stat(desk); os.IsNotExist(err) {
		_ = os.WriteFile(desk, []byte(content), 0644)
	}
	_ = exec.Command("update-desktop-database", dir).Run()
	_ = exec.Command("xdg-mime", "default", "wechat-remote.desktop", "x-scheme-handler/wechatremote").Run()
}

func main() {
	if runtime.GOOS == "windows" {
		exe := installWindowsShortcut()
		if exe == "" {
			exe, _ = os.Executable()
		}
		registerProtocolWindows(exe)
	} else {
		registerProtocolLinux()
	}

	url := pickURL()
	var browser, profile string
	args := []string{
		"--app=" + url,
		"--window-size=860,810",
		"--window-position=center",
		"--profile-directory=WeChatRemote",
		"--ignore-certificate-errors",
		"--no-first-run",
		"--disable-features=Translate",
	}
	if runtime.GOOS == "windows" {
		browser = findBrowserWindows()
		profile = filepath.Join(os.Getenv("LOCALAPPDATA"), "WeChatRemoteShell")
	} else {
		browser = findBrowserLinux()
		home, _ := os.UserHomeDir()
		profile = filepath.Join(home, ".config", "WeChatRemoteShell")
	}
	os.MkdirAll(profile, 0755)
	iconPath := filepath.Join(profile, "wechat.ico")
	if err := os.WriteFile(iconPath, iconData, 0644); err == nil {
		args = append(args, "--app-icon="+iconPath)
	}
	if runtime.GOOS == "windows" {
		// 独立 AppUserModelID，任务栏不与 Edge/Chrome 合并
		args = append(args, "--app-user-model-id=WeChatRemote.Shell")
	} else {
		// 独立 WM_CLASS，任务栏不与系统浏览器合并
		args = append(args, "--class=wechat-remote")
	}
	args = append(args, "--user-data-dir="+profile)
	if browser != "" {
		cmd := exec.Command(browser, args...)
		if err := cmd.Start(); err == nil {
			return
		}
	}
	if runtime.GOOS == "windows" {
		exec.Command("rundll32", "url.dll,FileProtocolHandler", url).Start()
	} else {
		exec.Command("xdg-open", url).Start()
	}
	fmt.Println("已启动微信远程共享：" + url)
}
