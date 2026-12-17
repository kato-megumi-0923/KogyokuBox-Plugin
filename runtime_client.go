package main

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"time"
)

const maxRuntimeReply = 15 << 20

type runtimeEndpoint struct {
	Port  int    `json:"port"`
	Token string `json:"token"`
}

func readRuntimePets() (json.RawMessage, json.RawMessage, error) {
	pets, inv, _, err := readRuntimePetsWithScope("")
	return pets, inv, err
}

func readRuntimePetsWithScope(scope string) (json.RawMessage, json.RawMessage, bool, error) {
	config, err := runtimeConfigPath()
	if err != nil {
		return nil, nil, false, err
	}
	file, err := os.Open(config)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil, false, errRuntimeNotReady
	}
	if err != nil {
		return nil, nil, false, fmt.Errorf("打开同步组件配置失败：%w", err)
	}
	defer file.Close()
	raw, err := io.ReadAll(io.LimitReader(file, 4097))
	var endpoint runtimeEndpoint
	if err != nil || len(raw) > 4096 || json.Unmarshal(raw, &endpoint) != nil {
		return nil, nil, false, errors.New("同步组件配置无效")
	}
	return requestRuntimePetsWithScope(endpoint, scope)
}

func runtimeConfigPath() (string, error) {
	root := os.Getenv("LOCALAPPDATA")
	if root == "" {
		return "", errors.New("无法定位插件运行时配置")
	}
	return filepath.Join(root, "KogyokuBox", "plugins", "pets", "runtime.json"), nil
}

func requestRuntimePets(endpoint runtimeEndpoint) (json.RawMessage, json.RawMessage, error) {
	pets, inv, _, err := requestRuntimePetsWithScope(endpoint, "")
	return pets, inv, err
}

func requestRuntimePetsWithScope(endpoint runtimeEndpoint, scope string) (json.RawMessage, json.RawMessage, bool, error) {
	token, err := hex.DecodeString(endpoint.Token)
	if endpoint.Port < 1 || endpoint.Port > 65535 || err != nil || len(token) != 32 {
		return nil, nil, false, errors.New("同步组件端口或会话凭据无效")
	}
	body, err := json.Marshal(request{ProtocolVersion: protocolVersion, Command: "read_pets", Scope: scope})
	if err != nil {
		return nil, nil, false, err
	}
	addr := net.JoinHostPort("127.0.0.1", strconv.Itoa(endpoint.Port))
	req, err := http.NewRequest(http.MethodPost, "http://"+addr+"/v1/pets", bytes.NewReader(body))
	if err != nil {
		return nil, nil, false, err
	}
	req.Header.Set("Authorization", "Bearer "+endpoint.Token)
	req.Header.Set("Content-Type", "application/json")
	transport := &http.Transport{DisableKeepAlives: true}
	timeout := 30 * time.Second
	if scope == "gacha" {
		timeout = 65 * time.Second
	}
	client := &http.Client{
		Transport: transport,
		Timeout:   timeout,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	reply, err := client.Do(req)
	if err != nil {
		if errors.Is(err, context.DeadlineExceeded) {
			return nil, nil, false, errors.New("本次同步已超时")
		}
		return nil, nil, false, errRuntimeNotReady
	}
	defer reply.Body.Close()
	if reply.StatusCode != http.StatusOK {
		return nil, nil, false, fmt.Errorf("同步组件返回 HTTP %d", reply.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(reply.Body, maxRuntimeReply+1))
	if err != nil {
		return nil, nil, false, errors.New("读取同步结果失败")
	}
	if len(raw) > maxRuntimeReply {
		return nil, nil, false, errors.New("同步结果超过大小限制")
	}
	var packet response
	if json.Unmarshal(raw, &packet) != nil || packet.ProtocolVersion != protocolVersion {
		return nil, nil, false, errors.New("同步结果格式或协议版本不兼容")
	}
	if packet.State == "waiting_runtime" {
		return nil, nil, false, errRuntimeNotReady
	}
	if packet.Error != "" {
		return nil, nil, false, errors.New(packet.Error)
	}
	if packet.Unchanged {
		return nil, nil, true, nil
	}
	if len(packet.PetsExport) == 0 || packet.PetsExport[0] != '{' {
		return nil, nil, false, errors.New("同步组件未返回奇波快照")
	}
	// 采集器把两段结果包在一个对象里：{"pets_export":{...},"inventory":{...}}
	// 或轻量不变包：{"protocol_version":1,"unchanged":true}
	// 或仅体力/周常状态更新包：{"protocol_version":1,"inventory":{"partial_status":true,...}}
	var combined struct {
		Unchanged bool            `json:"unchanged"`
		Pets      json.RawMessage `json:"pets_export"`
		Inventory json.RawMessage `json:"inventory"`
	}
	if json.Unmarshal(packet.PetsExport, &combined) == nil {
		if combined.Unchanged {
			return nil, nil, true, nil
		}
		if len(combined.Pets) > 0 || len(combined.Inventory) > 0 {
			return combined.Pets, combined.Inventory, false, nil
		}
	}
	return packet.PetsExport, nil, false, nil
}
