package main

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestMasks(t *testing.T) {
	for s, w := range map[string]uint64{"0-2,4": 0x17, "4-6": 0x70, "7": 0x80, "0-7": 0xff} {
		m, e := parseMask(s)
		if e != nil || m != w {
			t.Fatal(s, m, e)
		}
	}
	if _, e := parseMask("0-8"); e == nil {
		t.Fatal("invalid mask accepted")
	}
}
func TestCoolapk(t *testing.T) {
	r := Rule{App: &AppRules{"4-6", "7", "0-6"}}
	ts := []Task{{PID: 100, TID: 100, Name: "main"}, {PID: 100, TID: 101, Name: "RenderThread"}, {PID: 100, TID: 102, Name: "Binder:100_1"}}
	w := targets(ts, r)
	if w[100] != 0x70 || w[101] != 0x80 || w[102] != 0x7f {
		t.Fatal(w)
	}
}
func TestPackagePrecedenceAndChild(t *testing.T) {
	rules := []Rule{{Packages: []string{"com.test"}, App: &AppRules{Main: "4-6"}}, {Packages: []string{"com.test"}, App: &AppRules{Main: "7"}}}
	r := matchRule("com.test:child", rules)
	if r == nil || r.App.Main != "4-6" {
		t.Fatal(r)
	}
	if matchRule("com.other", rules) != nil {
		t.Fatal("unexpected match")
	}
}
func TestGameHeaviestAndPatterns(t *testing.T) {
	r := Rule{Game: &GameRules{Heaviest: "UnityMain", HeaviestCores: "7", Heavy: "UnityGfx;Thread-", HeavyCores: "6", Other: "0-5", Comm: map[string][]string{"4-5": {"Worker"}}}}
	ts := []Task{{PID: 100, TID: 100, Name: "main"}, {PID: 100, TID: 101, Name: "UnityMain", Delta: 5}, {PID: 100, TID: 102, Name: "Thread-1", Delta: 10}, {PID: 100, TID: 103, Name: "Thread-2", Delta: 20}, {PID: 100, TID: 104, Name: "Worker"}}
	w := targets(ts, r)
	if w[101] != 0x80 || w[103] != 0x40 || w[102] != 0x3f || w[104] != 0x30 {
		t.Fatal(w)
	}
}
func fixture(t *testing.T) (*Engine, map[int]uint64) {
	t.Helper()
	d := t.TempDir()
	p := filepath.Join(d, "proc")
	s := filepath.Join(d, "state")
	os.MkdirAll(s, 0700)
	e := &Engine{Proc: p, StateDir: s, S: newState("boot")}
	m := map[int]uint64{}
	e.Get = func(i int) (uint64, error) {
		v, ok := m[i]
		if !ok {
			return 0, fmt.Errorf("no thread")
		}
		return v, nil
	}
	e.Set = func(i int, v uint64) error { m[i] = v; return nil }
	return e, m
}
func fakeStat(t *testing.T, path string, start int) {
	t.Helper()
	os.MkdirAll(filepath.Dir(path), 0700)
	s := "100 (space and (nested) comm) S"
	for i := 1; i < 20; i++ {
		if i == 19 {
			s += fmt.Sprintf(" %d", start)
		} else {
			s += " 0"
		}
	}
	os.WriteFile(path, []byte(s+"\n"), 0600)
}
func procTask(t *testing.T, e *Engine, pid, tid, pstart, tstart int) {
	t.Helper()
	fakeStat(t, filepath.Join(e.Proc, fmt.Sprint(pid), "stat"), pstart)
	fakeStat(t, filepath.Join(e.Proc, fmt.Sprint(pid), "task", fmt.Sprint(tid), "stat"), tstart)
}
func TestRestoreOriginal(t *testing.T) {
	e, m := fixture(t)
	procTask(t, e, 100, 101, 10, 11)
	m[101] = 0x80
	e.S.Records[101] = Record{100, 10, 11, 0xff, 0x80}
	if err := e.release(); err != nil {
		t.Fatal(err)
	}
	if m[101] != 0xff || len(e.S.Records) != 0 {
		t.Fatal(m, e.S)
	}
}
func TestRecycledThreadUntouched(t *testing.T) {
	e, m := fixture(t)
	procTask(t, e, 100, 101, 10, 12)
	m[101] = 0x80
	e.S.Records[101] = Record{100, 10, 11, 0xff, 0x80}
	if err := e.release(); err != nil {
		t.Fatal(err)
	}
	if m[101] != 0x80 || len(e.S.Records) != 0 {
		t.Fatal(m)
	}
}
func TestRecycledProcessUntouched(t *testing.T) {
	e, m := fixture(t)
	procTask(t, e, 100, 101, 12, 11)
	m[101] = 0x80
	e.S.Records[101] = Record{100, 10, 11, 0xff, 0x80}
	if err := e.release(); err != nil {
		t.Fatal(err)
	}
	if m[101] != 0x80 {
		t.Fatal(m)
	}
}
func TestFailedRestoreRetries(t *testing.T) {
	e, m := fixture(t)
	procTask(t, e, 100, 101, 10, 11)
	m[101] = 0x80
	e.S.Records[101] = Record{100, 10, 11, 0xff, 0x80}
	e.Set = func(int, uint64) error { return fmt.Errorf("rejected") }
	if e.release() == nil || len(e.S.Records) != 1 {
		t.Fatal(e.S)
	}
}
func TestInheritedChildRestored(t *testing.T) {
	e, m := fixture(t)
	procTask(t, e, 100, 101, 10, 11)
	m[101] = 0x80
	e.S.Processes[100] = Process{10, 0xff, map[uint64]bool{0x80: true}}
	if err := e.release(); err != nil {
		t.Fatal(err)
	}
	if m[101] != 0xff {
		t.Fatal(m)
	}
}
func TestUnrelatedPinPreserved(t *testing.T) {
	e, m := fixture(t)
	procTask(t, e, 100, 101, 10, 11)
	m[101] = 1
	e.S.Processes[100] = Process{10, 0xff, map[uint64]bool{0x80: true}}
	if err := e.release(); err != nil {
		t.Fatal(err)
	}
	if m[101] != 1 {
		t.Fatal(m)
	}
}
func TestNativeModeWithoutNewline(t *testing.T) {
	e, _ := fixture(t)
	os.WriteFile(filepath.Join(e.StateDir, "thread-mode"), []byte("balance:app"), 0600)
	if !activeMode(read(filepath.Join(e.StateDir, "thread-mode"))) {
		t.Fatal("mode lost")
	}
}
func TestNewBootDropsOldState(t *testing.T) {
	e, _ := fixture(t)
	p := filepath.Join(e.Proc, "sys/kernel/random/boot_id")
	os.MkdirAll(filepath.Dir(p), 0700)
	os.WriteFile(p, []byte("newboot"), 0600)
	e.S.Records[101] = Record{100, 10, 11, 0xff, 0x80}
	if err := e.save("off"); err != nil {
		t.Fatal(err)
	}
	if err := e.load(); err != nil {
		t.Fatal(err)
	}
	if e.S.Boot != "newboot" || len(e.S.Records) != 0 {
		t.Fatal(e.S)
	}
}
