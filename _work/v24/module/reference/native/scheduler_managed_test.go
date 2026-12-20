package main

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestPowersaveTickRestoresLegacyPinWithoutRulesOrProcessScan(t *testing.T) {
	e, masks := fixture(t)
	procTask(t, e, 100, 101, 10, 11)
	masks[101] = 1 << 2
	e.S.Records[101] = Record{100, 10, 11, 0xff, 1 << 2}
	os.WriteFile(filepath.Join(e.StateDir, "thread-mode"), []byte("powersave:app"), 0600)
	os.WriteFile(filepath.Join(e.StateDir, "frequency-state"), []byte("powersave:inactive"), 0600)
	if err := e.tick(); err != nil {
		t.Fatal(err)
	}
	if masks[101] != 0xff || len(e.S.Records) != 0 {
		t.Fatal("legacy pin retained", masks, e.S.Records)
	}
	if e.S.FrequencyState != "powersave:inactive" {
		t.Fatal("state transition lost")
	}
}

func TestFailedPowersaveRestorePreservesUndoForRetry(t *testing.T) {
	e, masks := fixture(t)
	procTask(t, e, 100, 101, 10, 11)
	masks[101] = 1 << 2
	e.S.Records[101] = Record{100, 10, 11, 0xff, 1 << 2}
	os.WriteFile(filepath.Join(e.StateDir, "thread-mode"), []byte("powersave:app"), 0600)
	e.Set = func(int, uint64) error { return fmt.Errorf("temporary rejection") }
	if e.tick() == nil || len(e.S.Records) != 1 {
		t.Fatal("failed undo was discarded")
	}
	e.Set = func(tid int, mask uint64) error { masks[tid] = mask; return nil }
	if err := e.tick(); err != nil {
		t.Fatal(err)
	}
	if masks[101] != 0xff || len(e.S.Records) != 0 {
		t.Fatal("retry failed")
	}
}
