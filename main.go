package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
)

const protocolVersion = 1

type request struct {
	ProtocolVersion int    `json:"protocol_version"`
	Command         string `json:"command"`
	Scope           string `json:"scope,omitempty"`
}

type response struct {
	ProtocolVersion int             `json:"protocol_version"`
	PetsExport      json.RawMessage `json:"pets_export,omitempty"`
	Inventory       json.RawMessage `json:"inventory,omitempty"`
	GachaExport     json.RawMessage `json:"gacha_export,omitempty"`
	Unchanged       bool            `json:"unchanged,omitempty"`
	Error           string          `json:"error,omitempty"`
	State           string          `json:"state,omitempty"`
}

var errRuntimeNotReady = errors.New("等待游戏同步组件连接")

func main() {
	if len(os.Args) > 1 {
		if code, handled := runMode(os.Args[1], os.Args[2:]); handled {
			os.Exit(code)
		}
	}
	if err := serveWithScope(os.Stdin, os.Stdout, collectPetsWithScope); err != nil {
		os.Exit(1)
	}
}

// runMode 处理工具类命令行模式；返回 handled=false 时按单次采集协议走 stdin。
func runMode(command string, args []string) (int, bool) {
	switch command {
	case "--runtime-bridge":
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
		defer stop()
		if err := runRuntimeBridge(ctx); err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 1, true
		}
		return 0, true
	case "--install-game":
		return exitCode(runGameMode(args, true)), true
	case "--remove-game":
		return exitCode(runGameMode(args, false)), true
	case "--find-game":
		return exitCode(runFindGame()), true
	}
	return 0, false
}

func exitCode(err error) int {
	if err != nil {
		return 1
	}
	return 0
}

func runFindGame() error {
	exe, err := findGameExecutable()
	if err != nil {
		_ = writeJSON(os.Stdout, map[string]any{"game": ""})
		return err
	}
	return writeJSON(os.Stdout, map[string]any{"game": exe})
}

func serve(in io.Reader, out io.Writer, collect func() (json.RawMessage, json.RawMessage, error)) error {
	return serveWithScope(in, out, func(_ string) (json.RawMessage, json.RawMessage, bool, error) {
		pets, inv, err := collect()
		return pets, inv, false, err
	})
}

// The host starts a fresh process for each refresh. Only the response goes to stdout.
func serveWithScope(in io.Reader, out io.Writer, collect func(scope string) (json.RawMessage, json.RawMessage, bool, error)) error {
	reply := response{ProtocolVersion: protocolVersion}
	line := bufio.NewScanner(in)
	line.Buffer(make([]byte, 1024), 16<<10)
	var req request
	switch {
	case !line.Scan() || json.Unmarshal(line.Bytes(), &req) != nil:
		reply.Error = "请求格式无效"
	case req.ProtocolVersion != protocolVersion:
		reply.Error = "插件协议版本不兼容"
	case req.Command != "read_pets":
		reply.Error = "不支持该插件命令"
	default:
		pets, inventory, unchanged, err := collect(req.Scope)
		if err != nil {
			reply.Error = err.Error()
			if errors.Is(err, errRuntimeNotReady) {
				reply.State = "waiting_runtime"
			}
		} else if unchanged {
			reply.Unchanged = true
		} else {
			reply.PetsExport = pets
			reply.Inventory = inventory
		}
	}
	return json.NewEncoder(out).Encode(reply)
}

func collectPets() (json.RawMessage, json.RawMessage, error) {
	pets, inv, _, err := collectPetsWithScope("")
	return pets, inv, err
}

func collectPetsWithScope(scope string) (json.RawMessage, json.RawMessage, bool, error) {
	running, err := gameRunning()
	if err != nil {
		return nil, nil, false, err
	}
	if !running {
		return nil, nil, false, fmt.Errorf("%w：未检测到运行中的《蓝色星原：旅谣》", errRuntimeNotReady)
	}
	return readRuntimePetsWithScope(scope)
}
