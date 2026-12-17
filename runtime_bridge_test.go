package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func callBridge(t *testing.T, bridge *runtimeBridge, path, token, body string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(http.MethodPost, path, strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+token)
	reply := httptest.NewRecorder()
	bridge.ServeHTTP(reply, req)
	return reply
}

func TestRuntimeBridgeTransfersOneSnapshot(t *testing.T) {
	token := strings.Repeat("ab", 32)
	bridge := &runtimeBridge{token: token}
	if status := callBridge(t, bridge, "/v1/collector/next", "bad", "").Code; status != http.StatusUnauthorized {
		t.Fatalf("unauthorized request returned %d", status)
	}
	command := `{"protocol_version":1,"command":"read_pets"}`
	waiting := callBridge(t, bridge, "/v1/pets", token, command)
	var waitingReply response
	if waiting.Code != http.StatusOK || json.Unmarshal(waiting.Body.Bytes(), &waitingReply) != nil ||
		waitingReply.State != "waiting_runtime" {
		t.Fatalf("bridge without collector returned %d %s", waiting.Code, waiting.Body)
	}
	if status := callBridge(t, bridge, "/v1/collector/next", token, "").Code; status != http.StatusNoContent {
		t.Fatalf("idle collector returned %d", status)
	}

	processRead := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		processRead <- callBridge(t, bridge, "/v1/pets", token, command)
	}()
	deadline := time.Now().Add(time.Second)
	var claim *httptest.ResponseRecorder
	for time.Now().Before(deadline) {
		claim = callBridge(t, bridge, "/v1/collector/next", token, "")
		if claim.Code == http.StatusOK {
			break
		}
		time.Sleep(time.Millisecond)
	}
	if claim == nil || claim.Code != http.StatusOK || claim.Body.String() != "{\"id\":1}\n" {
		t.Fatal("collector could not claim the pending request")
	}
	if status := callBridge(t, bridge, "/v1/collector/next", token, "").Code; status != http.StatusNoContent {
		t.Fatalf("claimed request showed up twice: %d", status)
	}
	if status := callBridge(t, bridge, "/v1/collector/result", token, `{"id":2,"protocol_version":1,"pets_export":{}}`).Code; status != http.StatusConflict {
		t.Fatalf("unexpected result ID returned %d", status)
	}
	if status := callBridge(t, bridge, "/v1/collector/result", token, `{"id":1,"protocol_version":1,"pets_export":{"total_pets":1}}`).Code; status != http.StatusNoContent {
		t.Fatalf("valid snapshot returned %d", status)
	}
	select {
	case result := <-processRead:
		var packet response
		if result.Code != http.StatusOK || json.Unmarshal(result.Body.Bytes(), &packet) != nil ||
			string(packet.PetsExport) != `{"total_pets":1}` {
			t.Fatalf("client received %d %s", result.Code, result.Body)
		}
	case <-time.After(time.Second):
		t.Fatal("client did not receive the snapshot")
	}
}

func TestRuntimeBridgeEncodesScopeByParity(t *testing.T) {
	token := strings.Repeat("cd", 32)
	bridge := &runtimeBridge{token: token}
	if status := callBridge(t, bridge, "/v1/collector/next", token, "").Code; status != http.StatusNoContent {
		t.Fatalf("idle collector returned %d", status)
	}

	readDone := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		readDone <- callBridge(t, bridge, "/v1/pets", token, `{"protocol_version":1,"command":"read_pets","scope":"pets"}`)
	}()
	deadline := time.Now().Add(time.Second)
	var claim *httptest.ResponseRecorder
	for time.Now().Before(deadline) {
		claim = callBridge(t, bridge, "/v1/collector/next", token, "")
		if claim.Code == http.StatusOK {
			break
		}
		time.Sleep(time.Millisecond)
	}
	if claim == nil || claim.Code != http.StatusOK || claim.Body.String() != "{\"id\":2}\n" {
		t.Fatalf("expected even task id 2 for pets scope, got %v %q", claim.Code, claim.Body.String())
	}
	if status := callBridge(t, bridge, "/v1/collector/result", token, `{"id":2,"protocol_version":1,"pets_export":{"protocol_version":1,"unchanged":true}}`).Code; status != http.StatusNoContent {
		t.Fatalf("unchanged result returned %d", status)
	}
	select {
	case result := <-readDone:
		if result.Code != http.StatusOK || !strings.Contains(result.Body.String(), `"unchanged":true`) {
			t.Fatalf("unexpected reply: %d %s", result.Code, result.Body.String())
		}
	case <-time.After(time.Second):
		t.Fatal("client did not receive unchanged reply")
	}

	// 验证 gacha scope 编码为 3 的倍数（base=3 -> id=6）
	gachaDone := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		gachaDone <- callBridge(t, bridge, "/v1/pets", token, `{"protocol_version":1,"command":"read_pets","scope":"gacha"}`)
	}()
	deadline = time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		claim = callBridge(t, bridge, "/v1/collector/next", token, "")
		if claim.Code == http.StatusOK {
			break
		}
		time.Sleep(time.Millisecond)
	}
	if claim == nil || claim.Code != http.StatusOK || claim.Body.String() != "{\"id\":6}\n" {
		t.Fatalf("expected task id 6 for gacha scope, got %v %q", claim.Code, claim.Body.String())
	}
	if status := callBridge(t, bridge, "/v1/collector/result", token, `{"id":6,"protocol_version":1,"pets_export":{"protocol_version":1,"gacha_export":{"schema":1,"records":[]}}}`).Code; status != http.StatusNoContent {
		t.Fatalf("gacha result returned %d", status)
	}
	select {
	case result := <-gachaDone:
		if result.Code != http.StatusOK || !strings.Contains(result.Body.String(), `"gacha_export"`) {
			t.Fatalf("unexpected gacha reply: %d %s", result.Code, result.Body.String())
		}
	case <-time.After(time.Second):
		t.Fatal("client did not receive gacha reply")
	}
}
