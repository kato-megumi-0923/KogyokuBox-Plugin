package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf16"
)

// 游戏侧独立入口：把 xinput 代理放进游戏目录，并写一份只指向本插件宿主的
// azurlua-bootstrap.ini。宿主按自身所在目录找 mods/ 与 runtime/bootstrap.lua，
// 所以运行时文件全部留在小玉自己的目录里，游戏目录只多两个文件。
const (
	gameProxyName    = "xinput1_4.dll"
	gameProxyJPName  = "xinput1_3.dll"
	gameExecutableJP = "AzurPromiliaJP.exe"
	gameBootstrap    = "azurlua-bootstrap.ini"
	gameBackupSuffix = ".kogyoku-backup"
	gameHostName     = "AzurLuaHost.dll"
)

func gameProxyNameForExe(gameExe string) string {
	if strings.EqualFold(filepath.Base(strings.TrimSpace(gameExe)), gameExecutableJP) {
		return gameProxyJPName
	}
	return gameProxyName
}

func writeJSON(w io.Writer, value any) error {
	return json.NewEncoder(w).Encode(value)
}

type gameInstallResult struct {
	OK       bool   `json:"ok"`
	GameDir  string `json:"game_dir"`
	INI      string `json:"ini"`
	Proxy    string `json:"proxy"`
	Replaced string `json:"replaced,omitempty"`
}

func fileDigest(path string) (string, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, file); err != nil {
		return "", err
	}
	return hex.EncodeToString(hash.Sum(nil)), nil
}

func copyFileAtomic(dest string, payload []byte) error {
	temp, err := os.CreateTemp(filepath.Dir(dest), ".kogyoku-*")
	if err != nil {
		return err
	}
	name := temp.Name()
	if _, err := temp.Write(payload); err != nil {
		temp.Close()
		os.Remove(name)
		return err
	}
	if err := temp.Close(); err != nil {
		os.Remove(name)
		return err
	}
	if err := os.Rename(name, dest); err != nil {
		os.Remove(name)
		return err
	}
	return nil
}

// backupOnce 只保留第一次的原始文件，避免多次安装把原文件覆盖成上一版备份。
func backupOnce(path string) error {
	if _, err := os.Stat(path); err != nil {
		return nil
	}
	target := path + gameBackupSuffix
	if _, err := os.Stat(target); err == nil {
		return nil
	}
	return os.Rename(path, target)
}

func restoreBackup(path string) (bool, error) {
	target := path + gameBackupSuffix
	if _, err := os.Stat(target); err != nil {
		return false, nil
	}
	_ = os.Remove(path)
	return true, os.Rename(target, path)
}

func encodeUTF16LE(text string) []byte {
	units := utf16.Encode([]rune(text))
	out := make([]byte, 0, len(units)*2+2)
	out = append(out, 0xff, 0xfe)
	for _, unit := range units {
		out = append(out, byte(unit), byte(unit>>8))
	}
	return out
}

func bootstrapINI(gameExe, library, logDir string) []byte {
	text := strings.Join([]string{
		"[Loader]",
		"Enabled=1",
		"Game=" + gameExe,
		"Library=" + library,
		"LogDirectory=" + logDir,
		"DelayMs=0",
		"",
	}, "\r\n")
	return encodeUTF16LE(text)
}

func validateGameDir(gameExe string) (string, error) {
	exe, err := filepath.Abs(strings.TrimSpace(gameExe))
	if err != nil {
		return "", err
	}
	info, err := os.Stat(exe)
	if err != nil || !info.Mode().IsRegular() {
		return "", fmt.Errorf("找不到游戏可执行文件：%s", exe)
	}
	return exe, nil
}

func installGameSide(gameExe, runtimeDir, logDir string) (gameInstallResult, error) {
	result := gameInstallResult{}
	exe, err := validateGameDir(gameExe)
	if err != nil {
		return result, err
	}
	runtimeDir, err = filepath.Abs(strings.TrimSpace(runtimeDir))
	if err != nil {
		return result, err
	}
	library := filepath.Join(runtimeDir, gameHostName)
	if info, err := os.Stat(library); err != nil || !info.Mode().IsRegular() {
		return result, fmt.Errorf("运行时缺少 %s", gameHostName)
	}
	proxySource := filepath.Join(runtimeDir, gameProxyName)
	if info, err := os.Stat(proxySource); err != nil || !info.Mode().IsRegular() {
		return result, fmt.Errorf("运行时缺少 %s", gameProxyName)
	}
	if logDir == "" {
		logDir = filepath.Join(runtimeDir, "logs")
	}
	if err := os.MkdirAll(logDir, 0700); err != nil {
		return result, fmt.Errorf("无法创建日志目录：%w", err)
	}

	gameDir := filepath.Dir(exe)
	targetProxyName := gameProxyNameForExe(exe)
	proxyTarget := filepath.Join(gameDir, targetProxyName)
	own, err := fileDigest(proxySource)
	if err != nil {
		return result, err
	}
	if existing, err := fileDigest(proxyTarget); err == nil {
		if existing != own {
			// 已经装了别的加载器的代理时保留原件，移除时能还原。
			if err := backupOnce(proxyTarget); err != nil {
				return result, fmt.Errorf("备份已有代理失败：%w", err)
			}
			result.Replaced = "已备份游戏目录原有的 " + targetProxyName
		}
	}
	if current, err := fileDigest(proxyTarget); err != nil || current != own {
		payload, err := os.ReadFile(proxySource)
		if err != nil {
			return result, err
		}
		if err := copyFileAtomic(proxyTarget, payload); err != nil {
			return result, fmt.Errorf("写入游戏目录代理失败：%w", err)
		}
	}

	iniPath := filepath.Join(gameDir, gameBootstrap)
	if err := backupOnce(iniPath); err != nil {
		return result, fmt.Errorf("备份已有启动配置失败：%w", err)
	}
	if err := copyFileAtomic(iniPath, bootstrapINI(exe, library, logDir)); err != nil {
		return result, fmt.Errorf("写入启动配置失败：%w", err)
	}
	if err := verifyBootstrapINI(iniPath, library); err != nil {
		return result, err
	}

	result.OK = true
	result.GameDir = gameDir
	result.INI = iniPath
	result.Proxy = proxyTarget
	return result, nil
}

// verifyBootstrapINI 读回关键行，确认写入生效而不是被占位文件顶掉。
func verifyBootstrapINI(path, library string) error {
	raw, err := os.ReadFile(path)
	if err != nil {
		return fmt.Errorf("无法读回启动配置：%w", err)
	}
	text := decodeUTF16LE(raw)
	if text == "" || !strings.Contains(text, "Library="+library) || !strings.Contains(text, "Enabled=1") {
		return errors.New("启动配置写入后校验失败")
	}
	return nil
}

func decodeUTF16LE(raw []byte) string {
	if len(raw) < 2 || raw[0] != 0xff || raw[1] != 0xfe {
		return ""
	}
	units := make([]uint16, 0, (len(raw)-2)/2)
	for i := 2; i+1 < len(raw); i += 2 {
		units = append(units, uint16(raw[i])|uint16(raw[i+1])<<8)
	}
	return string(utf16.Decode(units))
}

func removeGameSide(gameExe, runtimeDir string) (gameInstallResult, error) {
	result := gameInstallResult{}
	exe, err := validateGameDir(gameExe)
	if err != nil {
		return result, err
	}
	runtimeDir, err = filepath.Abs(strings.TrimSpace(runtimeDir))
	if err != nil {
		return result, err
	}
	gameDir := filepath.Dir(exe)
	iniPath := filepath.Join(gameDir, gameBootstrap)
	proxyPath := filepath.Join(gameDir, gameProxyNameForExe(exe))

	// 只有确认这份 ini 是我们写的才动，避免误删别的加载器配置。
	// 没有 ini 时视为我们放的代理（安装时总会写 ini），仍按哈希清理。
	iniOurs := true
	if raw, err := os.ReadFile(iniPath); err == nil {
		text := decodeUTF16LE(raw)
		iniOurs = strings.Contains(text, filepath.Join(runtimeDir, gameHostName))
		if iniOurs {
			if restored, err := restoreBackup(iniPath); err != nil {
				return result, err
			} else if !restored {
				_ = os.Remove(iniPath)
			}
		}
	}

	// ini 已被别的加载器接管时不删代理：它可能正被对方复用，删掉会让对方也失效。
	if !iniOurs {
		result.OK = true
		result.GameDir = gameDir
		return result, nil
	}
	own, err := fileDigest(filepath.Join(runtimeDir, gameProxyName))
	if err == nil {
		if current, err := fileDigest(proxyPath); err == nil && current == own {
			if restored, err := restoreBackup(proxyPath); err != nil {
				return result, err
			} else if !restored {
				_ = os.Remove(proxyPath)
			}
		}
	}
	result.OK = true
	result.GameDir = gameDir
	return result, nil
}

func runGameMode(args []string, install bool) error {
	command := "--install-game"
	if !install {
		command = "--remove-game"
	}
	flags := flag.NewFlagSet(command, flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	game := flags.String("game", "", "游戏可执行文件路径")
	runtimeDir := flags.String("runtime", "", "插件运行时目录")
	logDir := flags.String("log", "", "代理日志目录")
	if err := flags.Parse(args); err != nil {
		return err
	}
	if *game == "" {
		return errors.New("缺少 --game 参数")
	}
	var result gameInstallResult
	var err error
	if install {
		result, err = installGameSide(*game, *runtimeDir, *logDir)
	} else {
		result, err = removeGameSide(*game, *runtimeDir)
	}
	if err != nil {
		_ = writeJSON(os.Stdout, map[string]any{"ok": false, "error": err.Error()})
		return err
	}
	return writeJSON(os.Stdout, result)
}
