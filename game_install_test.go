package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writeFile(t *testing.T, path string, payload []byte) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, payload, 0o700); err != nil {
		t.Fatal(err)
	}
}

func setupGameFixture(t *testing.T) (gameExe, runtimeDir string) {
	t.Helper()
	root := t.TempDir()
	gameDir := filepath.Join(root, "game")
	gameExe = filepath.Join(gameDir, "AzurPromilia.exe")
	writeFile(t, gameExe, []byte("MZ"))
	runtimeDir = filepath.Join(root, "runtime")
	writeFile(t, filepath.Join(runtimeDir, gameHostName), []byte("MZ host"))
	writeFile(t, filepath.Join(runtimeDir, gameProxyName), []byte("proxy payload"))
	return gameExe, runtimeDir
}

func TestInstallGameSideWritesProxyAndINI(t *testing.T) {
	gameExe, runtimeDir := setupGameFixture(t)
	result, err := installGameSide(gameExe, runtimeDir, "")
	if err != nil {
		t.Fatal(err)
	}
	if !result.OK || result.INI == "" {
		t.Fatalf("install result = %+v", result)
	}
	raw, err := os.ReadFile(filepath.Join(filepath.Dir(gameExe), gameBootstrap))
	if err != nil {
		t.Fatal(err)
	}
	text := decodeUTF16LE(raw)
	if !strings.Contains(text, "Library="+filepath.Join(runtimeDir, gameHostName)) {
		t.Fatalf("ini library missing:\n%s", text)
	}
	if !strings.Contains(text, "Game="+gameExe) {
		t.Fatalf("ini game missing:\n%s", text)
	}
	proxy, err := os.ReadFile(filepath.Join(filepath.Dir(gameExe), gameProxyName))
	if err != nil || string(proxy) != "proxy payload" {
		t.Fatalf("proxy not installed: %q err=%v", proxy, err)
	}

	// 重复安装不应产生多余备份，也不应报错。
	if _, err := installGameSide(gameExe, runtimeDir, ""); err != nil {
		t.Fatalf("second install: %v", err)
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(gameExe), gameProxyName+gameBackupSuffix)); err == nil {
		t.Fatal("idempotent install created a backup of its own proxy")
	}
}

func TestInstallGameSideBacksUpForeignFiles(t *testing.T) {
	gameExe, runtimeDir := setupGameFixture(t)
	gameDir := filepath.Dir(gameExe)
	writeFile(t, filepath.Join(gameDir, gameProxyName), []byte("other loader proxy"))
	writeFile(t, filepath.Join(gameDir, gameBootstrap), encodeUTF16LE("[Loader]\r\nLibrary=C:\\other\\host.dll\r\n"))

	result, err := installGameSide(gameExe, runtimeDir, "")
	if err != nil {
		t.Fatal(err)
	}
	if result.Replaced == "" {
		t.Fatal("expected a note about the replaced proxy")
	}
	backup, err := os.ReadFile(filepath.Join(gameDir, gameProxyName+gameBackupSuffix))
	if err != nil || string(backup) != "other loader proxy" {
		t.Fatalf("foreign proxy not backed up: %q err=%v", backup, err)
	}

	if _, err := removeGameSide(gameExe, runtimeDir); err != nil {
		t.Fatal(err)
	}
	if got, err := os.ReadFile(filepath.Join(gameDir, gameProxyName)); err != nil || string(got) != "other loader proxy" {
		t.Fatalf("proxy not restored: %q err=%v", got, err)
	}
	ini, err := os.ReadFile(filepath.Join(gameDir, gameBootstrap))
	if err != nil || !strings.Contains(decodeUTF16LE(ini), `C:\other\host.dll`) {
		t.Fatalf("ini not restored: %q err=%v", ini, err)
	}
}

func TestRemoveGameSideLeavesForeignINI(t *testing.T) {
	gameExe, runtimeDir := setupGameFixture(t)
	gameDir := filepath.Dir(gameExe)
	foreign := encodeUTF16LE("[Loader]\r\nLibrary=C:\\other\\host.dll\r\n")
	writeFile(t, filepath.Join(gameDir, gameBootstrap), foreign)

	if _, err := installGameSide(gameExe, runtimeDir, ""); err != nil {
		t.Fatal(err)
	}
	// 模拟别的加载器在我们之后重写了 ini：移除时不能删掉它。
	writeFile(t, filepath.Join(gameDir, gameBootstrap), foreign)
	if _, err := removeGameSide(gameExe, runtimeDir); err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(filepath.Join(gameDir, gameBootstrap))
	if err != nil || string(got) != string(foreign) {
		t.Fatalf("foreign ini was removed: %q err=%v", got, err)
	}
	// 代理可能正被对方复用，也不能被删。
	if proxy, err := os.ReadFile(filepath.Join(gameDir, gameProxyName)); err != nil || string(proxy) != "proxy payload" {
		t.Fatalf("proxy removed while foreign ini is active: %q err=%v", proxy, err)
	}
}

func TestInstallGameSideRejectsMissingInputs(t *testing.T) {
	if _, err := installGameSide(filepath.Join(t.TempDir(), "nope.exe"), t.TempDir(), ""); err == nil {
		t.Fatal("expected error for missing game executable")
	}
	gameExe, _ := setupGameFixture(t)
	if _, err := installGameSide(gameExe, t.TempDir(), ""); err == nil {
		t.Fatal("expected error for missing runtime host")
	}
}

func TestInstallAndRemoveGameSideJPUsesXInput13(t *testing.T) {
	_, runtimeDir := setupGameFixture(t)
	gameDir := t.TempDir()
	gameExe := filepath.Join(gameDir, gameExecutableJP)
	writeFile(t, gameExe, []byte("jp exe"))

	res, err := installGameSide(gameExe, runtimeDir, "")
	if err != nil {
		t.Fatal(err)
	}
	if filepath.Base(res.Proxy) != gameProxyJPName {
		t.Fatalf("expected %s, got %s", gameProxyJPName, res.Proxy)
	}
	if _, err := os.Stat(filepath.Join(gameDir, gameProxyJPName)); err != nil {
		t.Fatalf("missing %s: %v", gameProxyJPName, err)
	}
	if _, err := os.Stat(filepath.Join(gameDir, gameProxyName)); err == nil {
		t.Fatalf("unexpected %s in JP game dir", gameProxyName)
	}
	if _, err := removeGameSide(gameExe, runtimeDir); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(gameDir, gameProxyJPName)); err == nil {
		t.Fatalf("%s should be removed", gameProxyJPName)
	}
}
