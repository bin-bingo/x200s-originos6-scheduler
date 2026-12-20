package main

import (
	"encoding/xml"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestResumedComponent(t *testing.T) {
	for _, s := range []string{"mResumedActivity: ActivityRecord{abc u0 com.coolapk.market/.view.main.MainActivity t10}", "topResumedActivity: ActivityRecord{abc u0 com.coolapk.market/com.coolapk.market.view.main.MainActivity t10}", "topResumedActivity=ActivityRecord{abc u0 com.coolapk.market/.view.main.MainActivity t10}"} {
		p, a := resumedComponent(s)
		if p != "com.coolapk.market" || a != "com.coolapk.market.view.main.MainActivity" {
			t.Fatal(p, a)
		}
	}
}
func TestModePreferencePrecedence(t *testing.T) {
	var p Preferences
	if err := xml.Unmarshal([]byte(`<map><string name="*">powersave</string><string name="com.android.camera">performance</string><string name="com.android.camera.Capture">fast</string></map>`), &p); err != nil {
		t.Fatal(err)
	}
	if resolveMode(p, "com.other", "com.other.Main") != "powersave" || resolveMode(p, "com.android.camera", "com.android.camera.Main") != "performance" || resolveMode(p, "com.android.camera", "com.android.camera.Capture") != "fast" {
		t.Fatal(p)
	}
}
func TestCPULimitsOrdering(t *testing.T) {
	for _, tc := range []struct{ floor, max, want string }{{"1200000", "900000", "scaling_min_freq,scaling_max_freq,scaling_min_freq"}, {"400000", "2700000", "scaling_max_freq,scaling_min_freq"}} {
		d := t.TempDir()
		os.WriteFile(filepath.Join(d, "scaling_min_freq"), []byte(tc.floor), 0600)
		os.WriteFile(filepath.Join(d, "cpuinfo_min_freq"), []byte("400000"), 0600)
		var calls []string
		err := applyCPU(d, "500000", tc.max, func(p, v string) error { calls = append(calls, filepath.Base(p)); return nil })
		if err != nil || strings.Join(calls, ",") != tc.want {
			t.Fatal(calls, err)
		}
	}
}
func TestNativeHandoffStopsBootstrap(t *testing.T) {
	e, _ := fixture(t)
	os.WriteFile(filepath.Join(e.StateDir, "thread-mode"), []byte("balance:app"), 0600)
	os.WriteFile(filepath.Join(e.StateDir, "bootstrap-mode"), []byte("powersave:app"), 0600)
	// No live policy files or Android commands exist in this fixture. A native
	// acknowledgement must stop before touching either of them.
	if err := e.prime(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(e.StateDir, "bootstrap-mode")); !os.IsNotExist(err) {
		t.Fatal(err)
	}
}

func TestNativeAcknowledgementMustBeFresh(t *testing.T) {
	for _, tc := range []struct {
		raw      string
		stamp    int64
		ui, want bool
	}{
		{"balance:app", 90, false, false}, {"balance:app", 110, false, true},
		{"powersave:app", 110, false, false}, {"balance:game", 110, false, true},
		{"balance:game", 110, true, false}, {"pending", 110, false, false},
	} {
		if got := nativeAcknowledged(tc.raw, tc.stamp, 100, "balance", tc.ui); got != tc.want {
			t.Fatalf("%+v got %v", tc, got)
		}
	}
}
func TestPreferenceHashIgnoresXMLOrder(t *testing.T) {
	a := Preferences{Strings: []Preference{{"*", "balance"}, {"com.android.camera", "performance"}}}
	b := Preferences{Strings: []Preference{{"com.android.camera", "performance"}, {"*", "balance"}}}
	if preferenceHash(a) != preferenceHash(b) {
		t.Fatal("same settings changed hash")
	}
	b.Strings[1].Value = "powersave"
	if preferenceHash(a) == preferenceHash(b) {
		t.Fatal("new mode not detected")
	}
}
func TestNewUIChoiceOverridesOldNativeMarker(t *testing.T) {
	e, _ := fixture(t)
	e.S.Bridge = true
	os.WriteFile(filepath.Join(e.StateDir, "thread-mode"), []byte("balance:app"), 0600)
	os.WriteFile(filepath.Join(e.StateDir, "bootstrap-mode"), []byte("powersave:app"), 0600)
	if err := e.tick(); err != nil {
		t.Fatal(err)
	}
	if e.S.Mode != "powersave:app" || e.S.RawMode != "balance:app" || read(filepath.Join(e.StateDir, "thread-status")) != "powersave:app scheduler-managed; affinity restore pending=false" {
		t.Fatal(e.S)
	}
}
