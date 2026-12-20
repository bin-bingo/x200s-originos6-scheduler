package main

import "testing"

func TestPowersaveOptIn(t *testing.T) {
	b := []byte(`{"main":"4","render":"0-1,4","other":""}`)
	if powersaveRule("powersave:app", "com.coolapk.market", b) == nil {
		t.Fatal("visible app")
	}
	for _, m := range []string{"balance:app", "performance:app", "fast:app", "powersave:game", ""} {
		if powersaveRule(m, "com.coolapk.market", b) != nil {
			t.Fatal(m)
		}
	}
	for _, p := range []string{"com.omarea.vtools", "com.bbk.launcher2", "com.android.systemui"} {
		if powersaveRule("powersave:app", p, b) != nil {
			t.Fatal(p)
		}
	}
	if powersaveRule("powersave:app", "x", nil) != nil {
		t.Fatal("missing config must preserve old off behavior")
	}
	r := powersaveRule("powersave:app", "com.example.other", b)
	if r == nil {
		t.Fatal("must be generic")
	}
	out := targets([]Task{{PID: 10, TID: 10}, {PID: 10, TID: 11, Name: "RenderThread"}, {PID: 10, TID: 12, Name: "worker"}}, *r)
	if out[10] != 16 || out[11] != 19 {
		t.Fatal(out)
	}
	if _, ok := out[12]; ok {
		t.Fatal("worker must stay untouched")
	}
}

func TestPowersaveLeavesAppBackgroundProcesses(t *testing.T) {
	if !foregroundProcessMatch("com.example.app", "com.example.app", true) {
		t.Fatal("main")
	}
	if foregroundProcessMatch("com.example.app:push", "com.example.app", true) {
		t.Fatal("background subprocess")
	}
	if !foregroundProcessMatch("com.example.app:push", "com.example.app", false) {
		t.Fatal("other modes must preserve original matching")
	}
	if foregroundProcessMatch("com.other.app", "com.example.app", true) {
		t.Fatal("other app")
	}
}
