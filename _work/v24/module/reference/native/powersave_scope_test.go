package main

import "testing"

func TestPowersaveWorkerCpusetBoundary(t *testing.T) {
	worker := Task{PID: 100, TID: 102, Name: "worker"}
	for _, tc := range []struct {
		allowed, want uint64
		keep          bool
	}{
		{0x3f, 0x33, true},  // top-app worker can use PRO0/1 and PRE4/5
		{0x0f, 0x03, true},  // ordinary foreground cannot acquire PRE
		{0x03, 0x03, true},  // background worker remains background
		{0x0c, 0x00, false}, // worker cannot take reserved UI CPUs
		{0x00, 0x00, false}, // unavailable cpuset must not promote worker
	} {
		got, keep := powersaveScopedTarget(worker, 0x33, tc.allowed)
		if got != tc.want || keep != tc.keep {
			t.Fatalf("allowed=%x got=%x keep=%v", tc.allowed, got, keep)
		}
	}
	main := Task{PID: 100, TID: 100, Name: "app"}
	render := Task{PID: 100, TID: 101, Name: "RenderThread"}
	if got, keep := powersaveScopedTarget(main, 0x04, 0x03); got != 0x04 || !keep {
		t.Fatal("main target lost")
	}
	if got, keep := powersaveScopedTarget(render, 0x08, 0x03); got != 0x08 || !keep {
		t.Fatal("render target lost")
	}
	if powersaveCriticalThread(worker) {
		t.Fatal("worker classified as UI-critical")
	}
}
