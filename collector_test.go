package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// luaBinary 返回可用的 Lua 解释器。仓库不附带解释器，缺少时跳过这些用例，
// 本机或 CI 上设置 LUA_BIN 即可启用。
func luaBinary(t *testing.T) string {
	t.Helper()
	if path := os.Getenv("LUA_BIN"); path != "" {
		return path
	}
	if path, err := exec.LookPath("lua"); err == nil {
		return path
	}
	t.Skip("未找到 lua 解释器，跳过采集器契约测试（设置 LUA_BIN 后启用）")
	return ""
}

func runLuaIn(t *testing.T, mod, script string) []byte {
	t.Helper()
	cmd := exec.Command(luaBinary(t), script)
	cmd.Dir = filepath.Join("mods", mod)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("lua %s/%s 失败: %v\n%s", mod, script, err, out)
	}
	return out
}

func runLua(t *testing.T, script string) []byte {
	return runLuaIn(t, "kogyoku.petbridge", script)
}

func TestCollectorLuaSuite(t *testing.T) {
	runLua(t, "test.lua")
}

// TestHudRangeLuaSuite 用假 ctx 跑雷达状态机：进图自动扫、V 脉冲、F9 常驻、停止还原。
func TestHudRangeLuaSuite(t *testing.T) {
	runLuaIn(t, "kibo.hudrange", "test.lua")
}

// TestCollectorSnapshotContract 校验 Lua 采集器的输出能直接喂给小玉的
// nativePetExport：集合字段必须是数组，空集合写 {} 会让 json.Unmarshal 失败。
func TestCollectorSnapshotContract(t *testing.T) {
	raw := runLua(t, "contract.lua")
	var doc struct {
		Ranchs     []json.RawMessage            `json:"ranchs"`
		PetCatalog []json.RawMessage            `json:"pet_catalog"`
		Pets       []map[string]json.RawMessage `json:"pets"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil {
		t.Fatalf("快照不是合法 JSON: %v\n%s", err, raw)
	}
	if doc.Ranchs == nil || doc.PetCatalog == nil {
		t.Fatal("空牧场 / 空图鉴必须输出 []，不能是 null 或 {}")
	}
	if len(doc.Pets) != 1 {
		t.Fatalf("样例应包含 1 只奇波，实际 %d", len(doc.Pets))
	}
	pet := doc.Pets[0]
	for _, field := range []string{"comprehension", "labor_info", "talent_ids", "skills", "genes"} {
		body, ok := pet[field]
		if !ok {
			t.Fatalf("缺少字段 %s", field)
		}
		var items []json.RawMessage
		if err := json.Unmarshal(body, &items); err != nil {
			t.Fatalf("字段 %s 不是数组: %v (%s)", field, err, body)
		}
		if items == nil {
			t.Fatalf("字段 %s 必须是 []，不能是 null", field)
		}
	}
}

// TestCollectorScriptsCompile 在缺少解释器时也能保证脚本语法正确。
func TestCollectorScriptsCompile(t *testing.T) {
	entries, err := filepath.Glob(filepath.Join("mods", "kogyoku.petbridge", "*.lua"))
	if err != nil || len(entries) == 0 {
		t.Fatalf("没有找到采集器脚本: %v", err)
	}
	lua := luaBinary(t)
	for _, entry := range entries {
		path := strings.ReplaceAll(filepath.ToSlash(entry), "'", "\\'")
		cmd := exec.Command(lua, "-e", "local f,e=loadfile('"+path+"'); assert(f,e)")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("%s 语法错误: %v\n%s", entry, err, out)
		}
	}
}
