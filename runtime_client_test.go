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
