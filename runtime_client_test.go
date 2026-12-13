package main

import (
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
)

func TestRuntimeSnapshot(t *testing.T) {
	token := strings.Repeat("ab", 32)
	snapshot := json.RawMessage(`{"total_pets":1,"pets":[{"guid":"sample","pet_id":1}]}`)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var command request
		if r.Method != http.MethodPost || r.URL.Path != "/v1/pets" ||
			r.Header.Get("Authorization") != "Bearer "+token ||
			json.NewDecoder(r.Body).Decode(&command) != nil ||
			command.ProtocolVersion != protocolVersion || command.Command != "read_pets" {
			http.Error(w, "invalid request", http.StatusBadRequest)
			return
		}
		json.NewEncoder(w).Encode(response{ProtocolVersion: protocolVersion, PetsExport: snapshot})
	}))
	defer server.Close()
	_, portText, err := net.SplitHostPort(server.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	port, err := strconv.Atoi(portText)
	if err != nil {
		t.Fatal(err)
	}
	got, _, err := requestRuntimePets(runtimeEndpoint{Port: port, Token: token})
	if err != nil || string(got) != string(snapshot) {
		t.Fatalf("snapshot = %s, err = %v", got, err)
	}
	if _, _, err := requestRuntimePets(runtimeEndpoint{Port: port, Token: "invalid"}); err == nil {
		t.Fatal("accepted invalid local session token")
	}
}

func TestRuntimeSnapshotUnchanged(t *testing.T) {
	token := strings.Repeat("ef", 32)
	var gotScope string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var command request
		if json.NewDecoder(r.Body).Decode(&command) != nil {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		gotScope = command.Scope
		json.NewEncoder(w).Encode(response{
			ProtocolVersion: protocolVersion,
			PetsExport:      json.RawMessage(`{"protocol_version":1,"unchanged":true}`),
		})
	}))
	defer server.Close()
	_, portText, err := net.SplitHostPort(server.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	port, err := strconv.Atoi(portText)
	if err != nil {
		t.Fatal(err)
	}
	pets, inv, unchanged, err := requestRuntimePetsWithScope(runtimeEndpoint{Port: port, Token: token}, "pets")
	if err != nil || !unchanged || pets != nil || inv != nil {
		t.Fatalf("got pets=%s inv=%s unchanged=%v err=%v", pets, inv, unchanged, err)
	}
	if gotScope != "pets" {
		t.Fatalf("scope = %q, want pets", gotScope)
	}
}

func TestRuntimeSnapshotStatusOnly(t *testing.T) {
	token := strings.Repeat("12", 32)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(response{
			ProtocolVersion: protocolVersion,
			PetsExport:      json.RawMessage(`{"protocol_version":1,"inventory":{"partial_status":true,"weekly":{"home_sell_income":10000000}}}`),
		})
	}))
	defer server.Close()
	_, portText, err := net.SplitHostPort(server.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	port, err := strconv.Atoi(portText)
	if err != nil {
		t.Fatal(err)
	}
	pets, inv, unchanged, err := requestRuntimePetsWithScope(runtimeEndpoint{Port: port, Token: token}, "pets")
	if err != nil || unchanged || pets != nil || !strings.Contains(string(inv), `"home_sell_income":10000000`) {
		t.Fatalf("got pets=%s inv=%s unchanged=%v err=%v", pets, inv, unchanged, err)
	}
}
