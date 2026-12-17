package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"
)

type pendingRead struct {
	id      uint64
	claimed bool
	done    bool
	result  chan response
}

type runtimeBridge struct {
	token                string
	mu                   sync.Mutex
	nextID               uint64
	pending              *pendingRead
	lastCollectorContact time.Time
}

type collectorResult struct {
	ID uint64 `json:"id"`
	response
}

func (b *runtimeBridge) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte("Bearer "+b.token)) != 1 {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	switch r.URL.Path {
	case "/v1/pets":
		b.read(w, r)
	case "/v1/collector/next":
		b.claim(w)
	case "/v1/collector/result":
		b.complete(w, r)
	default:
		http.NotFound(w, r)
	}
}

func (b *runtimeBridge) read(w http.ResponseWriter, r *http.Request) {
	var command request
	if !decodeRuntimeRequest(w, r, 16<<10, &command) || command.ProtocolVersion != protocolVersion || command.Command != "read_pets" {
		w.WriteHeader(http.StatusBadRequest)
		return
	}

	b.mu.Lock()
	if b.pending != nil {
		b.mu.Unlock()
		writeRuntimeReply(w, response{ProtocolVersion: protocolVersion, Error: "正在同步奇波数据"})
		return
	}
	if time.Since(b.lastCollectorContact) > 3*time.Second {
		b.mu.Unlock()
		writeRuntimeReply(w, response{
			ProtocolVersion: protocolVersion,
			State:           "waiting_runtime",
			Error:           errRuntimeNotReady.Error(),
		})
		return
	}
	// 用 task ID 的 mod 3 余数编码采集范围，避免改动宿主 C++ DLL：
	// 余 1 = 全量（full），余 2 = 仅奇波增量（pets），余 0 = 抽卡记录（gacha）。
	base := b.nextID * 3
	b.nextID++
	var id uint64
	switch command.Scope {
	case "pets":
		id = base + 2
	case "gacha":
		id = base + 3
	default:
		id = base + 1
	}
	task := &pendingRead{id: id, result: make(chan response, 1)}
	b.pending = task
	b.mu.Unlock()
	defer func() {
		b.mu.Lock()
		b.pending = nil
		b.mu.Unlock()
	}()

	timeout := 25 * time.Second
	if command.Scope == "gacha" {
		timeout = 60 * time.Second
	}
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case result := <-task.result:
		writeRuntimeReply(w, result)
	case <-timer.C:
		writeRuntimeReply(w, response{ProtocolVersion: protocolVersion, Error: "游戏同步组件未在限定时间内返回快照"})
	case <-r.Context().Done():
	}
}

func (b *runtimeBridge) claim(w http.ResponseWriter) {
	b.mu.Lock()
	b.lastCollectorContact = time.Now()
	task := b.pending
	if task == nil || task.claimed {
		b.mu.Unlock()
		w.WriteHeader(http.StatusNoContent)
		return
	}
	task.claimed = true
	b.mu.Unlock()
	writeRuntimeReply(w, struct {
		ID uint64 `json:"id"`
	}{task.id})
}

func (b *runtimeBridge) complete(w http.ResponseWriter, r *http.Request) {
	var result collectorResult
	if !decodeRuntimeRequest(w, r, maxRuntimeReply, &result) || result.ProtocolVersion != protocolVersion ||
		(result.Error == "" && (len(result.PetsExport) == 0 || result.PetsExport[0] != '{')) {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.pending == nil || !b.pending.claimed || b.pending.done || b.pending.id != result.ID {
		w.WriteHeader(http.StatusConflict)
		return
	}
	b.pending.done = true
	b.lastCollectorContact = time.Now()
	b.pending.result <- result.response
	w.WriteHeader(http.StatusNoContent)
}

func decodeRuntimeRequest(w http.ResponseWriter, r *http.Request, limit int64, value any) bool {
	body := http.MaxBytesReader(w, r.Body, limit)
	decoder := json.NewDecoder(body)
	return decoder.Decode(value) == nil && errors.Is(decoder.Decode(new(any)), io.EOF)
}

func writeRuntimeReply(w http.ResponseWriter, value any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(value)
}

func runRuntimeBridge(ctx context.Context) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	// 小玉用管道持有桥的 stdin：它退出、崩溃或被结束时读端收到 EOF，
	// 桥随之收尾，runtime.json 也会被下面的 defer 清掉，不会留下失效端口。
	go func() {
		_, _ = io.Copy(io.Discard, os.Stdin)
		cancel()
	}()
	path, err := runtimeConfigPath()
	if err != nil {
		return err
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer listener.Close()
	var secret [32]byte
	if _, err := rand.Read(secret[:]); err != nil {
		return err
	}
	endpoint := runtimeEndpoint{Port: listener.Addr().(*net.TCPAddr).Port, Token: hex.EncodeToString(secret[:])}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	info, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if errors.Is(err, os.ErrExist) {
		return fmt.Errorf("同步桥接已启动，或上次退出后留下了运行时配置：%s", path)
	}
	if err != nil {
		return err
	}
	defer os.Remove(path)
	if err := json.NewEncoder(info).Encode(endpoint); err != nil {
		info.Close()
		return err
	}
	if err := info.Close(); err != nil {
		return err
	}
	server := &http.Server{
		Handler:           &runtimeBridge{token: endpoint.Token},
		ReadHeaderTimeout: 3 * time.Second,
		ReadTimeout:       5 * time.Second,
		WriteTimeout:      28 * time.Second,
		BaseContext:       func(net.Listener) context.Context { return ctx },
	}
	stop := context.AfterFunc(ctx, func() { _ = server.Close() })
	defer stop()
	if err := server.Serve(listener); !errors.Is(err, http.ErrServerClosed) {
		return fmt.Errorf("同步桥接退出：%w", err)
	}
	return nil
}
