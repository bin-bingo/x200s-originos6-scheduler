package main

import (
	"crypto/sha256"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

type BootPolicy struct {
	Min      []string
	Max      []string
	GPU, DDR string
	Groups   []string
}
type BootConfig struct {
	Modes map[string]BootPolicy
	Games []string
}
type Preference struct {
	Name  string `xml:"name,attr"`
	Value string `xml:",chardata"`
}
type Preferences struct {
	Strings []Preference `xml:"string"`
}

func fileStamp(path string) int64 {
	info, err := os.Stat(path)
	if err != nil {
		return 0
	}
	return info.ModTime().UnixNano()
}
func (e *Engine) preferencesPath() string {
	if e.PrefsPath != "" {
		return e.PrefsPath
	}
	return "/data/user/0/com.omarea.vtools/shared_prefs/powercfg.xml"
}
func preferenceHash(p Preferences) string {
	values := map[string]string{}
	for _, v := range p.Strings {
		values[v.Name] = strings.TrimSpace(v.Value)
	}
	b, _ := json.Marshal(values)
	return fmt.Sprintf("%x", sha256.Sum256(b))
}
func nativeAcknowledged(raw string, nativeStamp, prefStamp int64, mode string, sceneUI bool) bool {
	a := strings.Split(raw, ":")
	return len(a) == 2 && a[0] == mode && (a[1] == "app" || a[1] == "game" && !sceneUI) && nativeStamp >= prefStamp
}
func (e *Engine) finishBridge() error {
	e.S.Bridge = false
	for _, name := range []string{"bridge-active", "bootstrap-mode"} {
		if err := os.Remove(filepath.Join(e.StateDir, name)); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	return e.save(read(filepath.Join(e.StateDir, "thread-status")))
}

func topSignature(proc string) string {
	pids := map[int]bool{}
	filepath.WalkDir("/dev/cpuset/top-app", func(path string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() && d.Name() == "cgroup.procs" {
			for _, s := range strings.Fields(read(path)) {
				p, _ := strconv.Atoi(s)
				if p > 1 {
					pids[p] = true
				}
			}
		}
		return nil
	})
	var ids []string
	for pid := range pids {
		dir := filepath.Join(proc, strconv.Itoa(pid))
		status := read(filepath.Join(dir, "status"))
		uid := 0
		for _, line := range strings.Split(status, "\n") {
			if strings.HasPrefix(line, "Uid:") {
				a := strings.Fields(line)
				if len(a) > 1 {
					uid, _ = strconv.Atoi(a[1])
				}
				break
			}
		}
		if uid < 10000 {
			continue
		}
		start, _, err := stat(filepath.Join(dir, "stat"))
		if err == nil {
			ids = append(ids, fmt.Sprintf("%d:%d", pid, start))
		}
	}
	sort.Strings(ids)
	return strings.Join(ids, ",")
}
func resumedComponent(dump string) (pkg, activity string) {
	for _, line := range strings.Split(dump, "\n") {
		if !strings.Contains(line, "ResumedActivity:") && !strings.Contains(line, "topResumedActivity=") {
			continue
		}
		for _, f := range strings.Fields(line) {
			if !strings.Contains(f, "/") {
				continue
			}
			a := strings.SplitN(strings.Trim(f, "{}"), "/", 2)
			if len(a) == 2 && strings.Contains(a[0], ".") {
				pkg = a[0]
				activity = a[1]
				if strings.HasPrefix(activity, ".") {
					activity = pkg + activity
				}
				return
			}
		}
	}
	return
}
func resolveMode(p Preferences, pkg, activity string) string {
	values := map[string]string{}
	for _, v := range p.Strings {
		values[v.Name] = strings.TrimSpace(v.Value)
	}
	for _, key := range []string{activity, pkg, "*"} {
		if mode := values[key]; mode != "" {
			return mode
		}
	}
	return ""
}
func writeNode(path, value string) error {
	if value == "" {
		return nil
	}
	b, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	fields := strings.Fields(string(b))
	if len(fields) > 0 && fields[0] == value {
		return nil
	}
	info, err := os.Stat(path)
	if err != nil {
		return err
	}
	if err = os.Chmod(path, info.Mode().Perm()|0200); err != nil {
		return err
	}
	return os.WriteFile(path, []byte(value), info.Mode().Perm()|0200)
}

// A lower ceiling may be below the previous floor. Lower that floor first;
// raising a ceiling must happen before raising the requested minimum.
func applyCPU(dir, minimum, maximum string, write func(string, string) error) error {
	current, _ := strconv.Atoi(read(filepath.Join(dir, "scaling_min_freq")))
	ceiling, _ := strconv.Atoi(maximum)
	if ceiling > 0 && current > ceiling {
		if err := write(filepath.Join(dir, "scaling_min_freq"), read(filepath.Join(dir, "cpuinfo_min_freq"))); err != nil {
			return err
		}
	}
	if err := write(filepath.Join(dir, "scaling_max_freq"), maximum); err != nil {
		return err
	}
	return write(filepath.Join(dir, "scaling_min_freq"), minimum)
}
func (e *Engine) prime() error {
	raw := read(filepath.Join(e.StateDir, "thread-mode"))
	nativeStamp := fileStamp(filepath.Join(e.StateDir, "thread-mode"))
	prefsPath := e.preferencesPath()
	if !e.S.Bridge && raw != "" && raw != "pending" && fileStamp(prefsPath) == e.S.PrefStamp && e.S.PrefHash != "" {
		return nil
	}
	b, err := os.ReadFile(prefsPath)
	if err != nil {
		if raw != "" && raw != "pending" && !e.S.Bridge {
			return e.finishBridge()
		}
		return err
	}
	var prefs Preferences
	if err = xml.Unmarshal(b, &prefs); err != nil {
		return err
	}
	hash := preferenceHash(prefs)
	if e.S.PrefHash != "" && hash != e.S.PrefHash {
		e.S.Bridge = true
	}
	e.S.PrefHash = hash
	e.S.PrefStamp = fileStamp(prefsPath)
	if raw == "" || raw == "pending" {
		e.S.Bridge = true
	}
	if !e.S.Bridge {
		return e.finishBridge()
	}
	sig := topSignature(e.Proc)
	// Activity overrides can change without a process or cgroup change. During
	// this short startup interval always resolve the current resumed activity.
	output, err := boundedActivityDump()
	if err != nil {
		return err
	}
	e.S.FocusPackage, e.S.FocusActivity = resumedComponent(string(output))
	e.S.FocusSignature = sig
	pkg := e.S.FocusPackage
	if pkg == "" || pkg == "com.android.systemui" || pkg == "android" {
		return e.finishBridge()
	}
	mode := resolveMode(prefs, pkg, e.S.FocusActivity)
	if pkg == "com.omarea.vtools" {
		mode = resolveMode(prefs, "", "")
	}
	if mode == "igoned" || mode == "auto" || mode == "" {
		return e.finishBridge()
	}
	// Only an acknowledgement newer than the saved preference can end the
	// bridge. An old marker with the same text is not a completed switch.
	if nativeAcknowledged(raw, nativeStamp, e.S.PrefStamp, mode, pkg == "com.omarea.vtools") {
		return e.finishBridge()
	}
	b, err = os.ReadFile(filepath.Join(e.Live, "bin/boot-policies.json"))
	if err != nil {
		return err
	}
	var cfg BootConfig
	if err = json.Unmarshal(b, &cfg); err != nil {
		return err
	}
	context := "app"
	for _, p := range cfg.Games {
		if p == pkg {
			context = "game"
			break
		}
	}
	key := mode + ":" + context
	policy, ok := bootPolicyForState(cfg, key, read(filepath.Join(e.StateDir, "frequency-state")))
	if !ok {
		return errors.New("unrecognized bootstrap mode")
	}
	if read(filepath.Join(e.StateDir, "thread-mode")) != raw {
		return nil
	}
	handoff := errors.New("native handoff")
	write := func(path, value string) error {
		if read(filepath.Join(e.StateDir, "thread-mode")) != raw {
			return handoff
		}
		return writeNode(path, value)
	}
	// CPU online state is never changed by bootstrap or mode transitions.
	for i, n := range []int{0, 4, 7} {
		if n == 7 && read("/sys/devices/system/cpu/cpu7/online") == "0" {
			continue
		}
		dir := fmt.Sprintf("/sys/devices/system/cpu/cpufreq/policy%d/", n)
		if i >= len(policy.Min) || i >= len(policy.Max) {
			return errors.New("incomplete CPU policy")
		}
		if err = applyCPU(dir, policy.Min[i], policy.Max[i], write); err != nil {
			return err
		}
	}
	if err = write("/sys/kernel/ged/hal/custom_upbound_gpu_freq", policy.GPU); err != nil {
		return err
	}
	if err = write("/sys/class/devfreq/mtk-dvfsrc-devfreq/min_freq", policy.DDR); err != nil {
		return err
	}
	// Powersave group/offline rules remain owned by the existing mirror. Other
	// modes need their current common-app/group masks before assigning threads.
	if key != "powersave:app" {
		for i, g := range []string{"background", "system-background", "foreground", "top-app"} {
			if i < len(policy.Groups) {
				if err = write("/dev/cpuset/"+g+"/cpus", policy.Groups[i]); err != nil {
					return err
				}
			}
		}
	}
	e.S.PrimeMode = key
	if err = os.WriteFile(filepath.Join(e.StateDir, "bootstrap-mode"), []byte(key+"\n"), 0600); err != nil {
		return err
	}
	if err = os.WriteFile(filepath.Join(e.StateDir, "bridge-active"), []byte("1\n"), 0600); err != nil {
		return err
	}
	return e.save("bootstrap " + key)
}

// Keep bootstrap frequency writes aligned with the native input state.
func bootPolicyForState(cfg BootConfig, key, frequencyState string) (BootPolicy, bool) {
	if key == "powersave:app" && frequencyState == "powersave:inactive" {
		if policy, ok := cfg.Modes["powersave:inactive"]; ok {
			return policy, true
		}
	}
	policy, ok := cfg.Modes[key]
	return policy, ok
}
