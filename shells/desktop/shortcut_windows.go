//go:build windows

package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

// installWindowsShortcut 把自身复制到固定目录、释放图标，并在桌面创建「微信远程共享」快捷方式。
// 返回实际安装路径（供协议注册使用）；失败时返回空串，不影响主流程启动。
func installWindowsShortcut() string {
	self, err := os.Executable()
	if err != nil || !strings.HasSuffix(strings.ToLower(self), ".exe") {
		return ""
	}
	local := os.Getenv("LOCALAPPDATA")
	if local == "" {
		local = filepath.Join(os.Getenv("USERPROFILE"), "AppData", "Local")
	}
	dir := filepath.Join(local, "WeChatRemote")
	installed := filepath.Join(dir, "WeChatRemote.exe")
	if err := os.MkdirAll(dir, 0755); err != nil {
		return self
	}
	absSelf, _ := filepath.Abs(self)
	absInstalled, _ := filepath.Abs(installed)
	if !strings.EqualFold(absSelf, absInstalled) {
		if data, err := os.ReadFile(absSelf); err == nil {
			_ = os.WriteFile(absInstalled, data, 0755)
		}
	}
	_ = os.WriteFile(filepath.Join(dir, "wechat.ico"), iconData, 0644)

	// 用 Unicode 码点拼出「微信远程共享.lnk」，避免 -Command 传中文时出现编码问题
	q := func(s string) string { return "'" + strings.ReplaceAll(s, "'", "''") + "'" }
	ps := `$d=[Environment]::GetFolderPath('Desktop'); ` +
		`$n=[string]::Join('',@([char]0x5FAE,[char]0x4FE1,[char]0x8FDC,[char]0x7A0B,[char]0x5171,[char]0x4EAB))+'.lnk'; ` +
		`$lnk=Join-Path $d $n; ` +
		`if(-not (Test-Path $lnk)){ ` +
		`$w=New-Object -ComObject WScript.Shell; $s=$w.CreateShortcut($lnk); ` +
		`$s.TargetPath=` + q(absInstalled) + `; ` +
		`$s.IconLocation=` + q(absInstalled+",0") + `; ` +
		`$s.WorkingDirectory=` + q(dir) + `; ` +
		`$s.Save() }`
	cmd := exec.Command("powershell", "-NoProfile", "-NonInteractive", "-Command", ps)
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: 0x08000000} // CREATE_NO_WINDOW
	_ = cmd.Run()
	return absInstalled
}
