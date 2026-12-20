package main

import "testing"

func TestSixCoreTargetsAndModeBoundary(t *testing.T) {
	data := []byte(`{"main":"2","render":"3","other":"0-1,4-5"}`)
	rule := powersaveRule("powersave:app", "com.example.app", data)
	if rule == nil {
		t.Fatal("missing ordinary-app powersave rule")
	}
	got := targets([]Task{
		{PID: 100, TID: 100, Name: "main"},
		{PID: 100, TID: 101, Name: "RenderThread"},
		{PID: 100, TID: 102, Name: "worker"},
	}, *rule)
	if got[100] != 0x04 || got[101] != 0x08 || got[102] != 0x33 {
		t.Fatal(got)
	}
	for _, mode := range []string{"powersave:game", "balance:app", "balance:game", "performance:app", "performance:game", "fast:app", "fast:game", "pedestal:app", "pedestal:game", "pending", ""} {
		if powersaveRule(mode, "com.example.app", data) != nil {
			t.Fatal(mode)
		}
	}
	for _, data := range [][]byte{nil, []byte(`{`), []byte(`{"main":"8","render":"0-1"}`), []byte(`{"main":"4","render":"-1"}`), []byte(`{"main":"4"}`)} {
		if powersaveRule("powersave:app", "com.example.app", data) != nil {
			t.Fatalf("accepted invalid configuration: %s", data)
		}
	}
}
