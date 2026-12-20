package main

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestRestoreAffinityBeforeCpuset(t *testing.T) {
	e, m := fixture(t)
	procTask(t, e, 100, 101, 10, 11)
	m[101] = 0x80
	os.WriteFile(filepath.Join(e.Proc, "100/task/101/cpuset"), []byte("/top-app"), 0600)
	e.S.Records[101] = Record{100, 10, 11, 0xff, 0x80}
	e.S.Groups[101] = "/background"
	moved := false
	e.MoveGroup = func(tid int, group string) error {
		if m[tid] != 0xff {
			return fmt.Errorf("CPU7 mask prevents background attach")
		}
		if group != "/background" {
			return fmt.Errorf("wrong destination")
		}
		moved = true
		return nil
	}
	if err := e.restoreRecord(101, e.S.Records[101]); err != nil {
		t.Fatal(err)
	}
	if !moved || len(e.S.Groups) != 0 || len(e.S.Records) != 0 {
		t.Fatal(e.S)
	}
}
func TestFailedGroupRestoreKeepsUndo(t *testing.T) {
	e, m := fixture(t)
	procTask(t, e, 100, 101, 10, 11)
	m[101] = 0x80
	os.WriteFile(filepath.Join(e.Proc, "100/task/101/cpuset"), []byte("/top-app"), 0600)
	e.S.Records[101] = Record{100, 10, 11, 0xff, 0x80}
	e.S.Groups[101] = "/background"
	e.MoveGroup = func(int, string) error { return fmt.Errorf("temporary rejection") }
	if e.restoreRecord(101, e.S.Records[101]) == nil || len(e.S.Groups) != 1 || len(e.S.Records) != 1 {
		t.Fatal(e.S)
	}
	e.MoveGroup = func(int, string) error { return nil }
	if err := e.restoreRecord(101, e.S.Records[101]); err != nil {
		t.Fatal(err)
	}
	if len(e.S.Groups) != 0 || len(e.S.Records) != 0 {
		t.Fatal(e.S)
	}
}

func TestOrphanGroupUndoIsDiscarded(t *testing.T) {
	e, _ := fixture(t)
	p := filepath.Join(e.Proc, "sys/kernel/random/boot_id")
	os.MkdirAll(filepath.Dir(p), 0700)
	os.WriteFile(p, []byte("boot"), 0600)
	e.S.Groups[101] = "/background"
	if err := e.save("off"); err != nil {
		t.Fatal(err)
	}
	if err := e.load(); err != nil {
		t.Fatal(err)
	}
	if len(e.S.Groups) != 0 {
		t.Fatal("undo without process identity retained")
	}
}
