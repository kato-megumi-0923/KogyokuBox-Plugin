package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

func TestServe(t *testing.T) {
	snapshot := json.RawMessage(`{"total_pets":0,"pets":[]}`)
	cases := []struct {
		name      string
		request   string
		collect   bool
		sourceErr error
		wantError string
	}{
		{"read once", `{"protocol_version":1,"command":"read_pets"}`, true, nil, ""},
		{"collector unavailable", `{"protocol_version":1,"command":"read_pets"}`, true, errors.New("未连接"), "未连接"},
		{"wrong protocol", `{"protocol_version":2,"command":"read_pets"}`, false, nil, "插件协议版本不兼容"},
		{"unknown command", `{"protocol_version":1,"command":"stop"}`, false, nil, "不支持该插件命令"},
		{"invalid JSON", "{", false, nil, "请求格式无效"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var out bytes.Buffer
			calls := 0
			if err := serve(strings.NewReader(tc.request+"\n"), &out, func() (json.RawMessage, json.RawMessage, error) {
				calls++
				return snapshot, nil, tc.sourceErr
			}); err != nil {
				t.Fatal(err)
			}
			var got response
			if err := json.Unmarshal(out.Bytes(), &got); err != nil {
				t.Fatal(err)
			}
			if calls > 1 || (calls == 1) != tc.collect || got.ProtocolVersion != protocolVersion || got.Error != tc.wantError {
				t.Fatalf("calls = %d, response = %s", calls, out.Bytes())
			}
			if tc.wantError == "" && !bytes.Equal(got.PetsExport, snapshot) {
				t.Fatalf("snapshot = %s", got.PetsExport)
			}
		})
	}
}
