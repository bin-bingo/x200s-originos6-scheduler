package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

type AppRules struct {
	Main   string `json:"main"`
	Render string `json:"render"`
	Other  string `json:"other"`
}
type GameRules struct {
	Main          string              `json:"main_thread"`
	Heaviest      string              `json:"heaviest_thread"`
	HeaviestCores string              `json:"heaviest_cores"`
	Heavy         string              `json:"heavy_thread"`
	HeavyCores    string              `json:"heavy_cores"`
	Comm          map[string][]string `json:"comm"`
	Other         string              `json:"other"`
}
type Rule struct {
	Packages []string   `json:"packages"`
	App      *AppRules  `json:"app_cpuset"`
	Game     *GameRules `json:"cpuset"`
}
type Record struct {
	PID      int
	PStart   uint64
	TStart   uint64
	Original uint64
	Applied  uint64
}
type Process struct {
	Start    uint64
	Baseline uint64
	Used     map[uint64]bool
}
type Sample struct {
	Start uint64
	Ticks uint64
}
type State struct {
	Groups                                                 map[int]string
	Boot                                                   string
	Records                                                map[int]Record
	Processes                                              map[int]Process
	Samples                                                map[int]Sample
	FrequencyState                                         string
	Mode, RawMode                                          string
	Failures                                               int
	FocusSignature, FocusPackage, FocusActivity, PrimeMode string
	PrefHash                                               string
	PrefStamp, RawStamp                                    int64
	Bridge                                                 bool
}
type Task struct {
	PID, TID                          int
	PStart, Start, Ticks, Delta, Mask uint64
	Name                              string
}
type Engine struct {
	Proc, StateDir, Live string
	PrefsPath            string
	Get                  func(int) (uint64, error)
	Set                  func(int, uint64) error
	MoveGroup            func(int, string) error
	S                    State
}

func read(path string) string { b, _ := os.ReadFile(path); return strings.TrimSpace(string(b)) }
func newState(boot string) State {
	return State{Boot: boot, Records: map[int]Record{}, Processes: map[int]Process{}, Samples: map[int]Sample{}, Groups: map[int]string{}}
}
func stat(path string) (start, ticks uint64, err error) {
	b, e := os.ReadFile(path)
	if e != nil {
		return 0, 0, e
	}
	s := string(b)
	i := strings.LastIndex(s, ") ")
	if i < 0 {
		return 0, 0, errors.New("bad stat")
	}
	a := strings.Fields(s[i+2:])
	if len(a) < 20 {
		return 0, 0, errors.New("short stat")
	}
	start, e = strconv.ParseUint(a[19], 10, 64)
	if e != nil {
		return 0, 0, e
	}
	u, e := strconv.ParseUint(a[11], 10, 64)
	if e != nil {
		return 0, 0, e
	}
	v, e := strconv.ParseUint(a[12], 10, 64)
	return start, u + v, e
}
func parseMask(s string) (uint64, error) {
	var mask uint64
	for _, part := range strings.Split(s, ",") {
		a := strings.Split(part, "-")
		if len(a) > 2 {
			return 0, errors.New("bad mask")
		}
		lo, e := strconv.Atoi(a[0])
		if e != nil {
			return 0, e
		}
		hi := lo
		if len(a) == 2 {
			hi, e = strconv.Atoi(a[1])
			if e != nil {
				return 0, e
			}
		}
		if lo < 0 || hi > 7 || lo > hi {
			return 0, errors.New("mask outside device")
		}
		for i := lo; i <= hi; i++ {
			mask |= 1 << i
		}
	}
	return mask, nil
}
func matches(name, pattern string) bool {
	for _, p := range strings.Split(pattern, ";") {
		if p != "" && strings.Contains(name, p) {
			return true
		}
	}
	return false
}
func matchRule(pkg string, rules []Rule) *Rule {
	pkg = strings.SplitN(pkg, ":", 2)[0]
	for i := range rules {
		for _, p := range rules[i].Packages {
			if pkg == p {
				return &rules[i]
			}
		}
	}
	return nil
}
func targets(tasks []Task, rule Rule) map[int]uint64 {
	out := map[int]uint64{}
	big, heavy := -1, -1
	if rule.Game != nil {
		g := rule.Game
		for i, t := range tasks {
			if matches(t.Name, g.Heaviest) && (big < 0 || t.Delta > tasks[big].Delta) {
				big = i
			}
			if matches(t.Name, g.Heavy) && (heavy < 0 || t.Delta > tasks[heavy].Delta) {
				heavy = i
			}
		}
	}
	for i, t := range tasks {
		s := ""
		if rule.App != nil {
			a := rule.App
			if t.TID == t.PID {
				s = a.Main
			} else if strings.Contains(t.Name, "RenderThread") {
				s = a.Render
			} else {
				s = a.Other
			}
		}
		if rule.Game != nil {
			g := rule.Game
			if i == big {
				s = g.HeaviestCores
			} else if i == heavy {
				s = g.HeavyCores
			} else if t.TID == t.PID && g.Main != "" {
				s = g.Main
			} else {
				// Numeric ordering keeps precedence deterministic when patterns overlap.
				keys := make([]string, 0, len(g.Comm))
				for k := range g.Comm {
					keys = append(keys, k)
				}
				sort.Strings(keys)
				for _, mask := range keys {
					for _, p := range g.Comm[mask] {
						if matches(t.Name, p) {
							s = mask
							break
						}
					}
					if s != "" {
						break
					}
				}
			}
			if s == "" {
				s = g.Other
			}
		}
		if s != "" {
			if m, e := parseMask(s); e == nil && m != 0 {
				out[t.TID] = m
			}
		}
	}
	return out
}
func (e *Engine) valid(tid int, r Record) bool {
	p, _, err := stat(filepath.Join(e.Proc, strconv.Itoa(r.PID), "stat"))
	if err != nil || p != r.PStart {
		return false
	}
	t, _, err := stat(filepath.Join(e.Proc, strconv.Itoa(r.PID), "task", strconv.Itoa(tid), "stat"))
	return err == nil && t == r.TStart
}
func (e *Engine) restoreRecord(tid int, r Record) error {
	if !e.valid(tid, r) {
		delete(e.S.Groups, tid)
		delete(e.S.Records, tid)
		return nil
	}
	current, err := e.Get(tid)
	if err != nil {
		if !e.valid(tid, r) {
			delete(e.S.Records, tid)
			delete(e.S.Groups, tid)
			return nil
		}
		return err
	}
	if current != r.Original {
		if err = e.Set(tid, r.Original); err != nil {
			return err
		}
	}
	// A thread pinned to CPU7 cannot attach to background (CPU0-3).
	// Restore its requested mask before moving it back to the old cpuset.
	if group, ok := e.S.Groups[tid]; ok {
		current := read(filepath.Join(e.Proc, strconv.Itoa(r.PID), "task", strconv.Itoa(tid), "cpuset"))
		if current == "/top-app" {
			if err := e.moveGroup(tid, group); err != nil {
				return err
			}
		}
		delete(e.S.Groups, tid)
	}
	delete(e.S.Records, tid)
	return nil
}
func (e *Engine) releaseProcess(pid int) error {
	var result error
	p, ok := e.S.Processes[pid]
	if ok {
		movedGroups := false
		for tid := range e.S.Groups {
			if r, exists := e.S.Records[tid]; exists && r.PID == pid {
				movedGroups = true
				break
			}
		}
		start, _, err := stat(filepath.Join(e.Proc, strconv.Itoa(pid), "stat"))
		if err == nil && start == p.Start {
			entries, _ := os.ReadDir(filepath.Join(e.Proc, strconv.Itoa(pid), "task"))
			for _, ent := range entries {
				tid, _ := strconv.Atoi(ent.Name())
				if _, exists := e.S.Records[tid]; exists {
					continue
				}
				m, err := e.Get(tid)
				if err == nil && m != p.Baseline && p.Used[m] {
					if err = e.Set(tid, p.Baseline); err != nil {
						result = errors.Join(result, err)
					} else if movedGroups && e.Proc == "/proc" {
						group := read(filepath.Join(e.Proc, strconv.Itoa(pid), "task", strconv.Itoa(tid), "cpuset"))
						parentGroup := read(filepath.Join(e.Proc, strconv.Itoa(pid), "cpuset"))
						if group == "/top-app" && parentGroup != "" && parentGroup != "/top-app" {
							if err = e.moveGroup(tid, parentGroup); err != nil {
								result = errors.Join(result, err)
							}
						}
					}
				}
			}
		}
	}
	for tid, r := range e.S.Records {
		if r.PID == pid {
			if err := e.restoreRecord(tid, r); err != nil {
				result = errors.Join(result, err)
			}
		}
	}
	if result == nil {
		delete(e.S.Processes, pid)
	}
	return result
}
func (e *Engine) release() error {
	var result error
	pids := map[int]bool{}
	for pid := range e.S.Processes {
		pids[pid] = true
	}
	for _, r := range e.S.Records {
		pids[r.PID] = true
	}
	for pid := range pids {
		if err := e.releaseProcess(pid); err != nil {
			result = errors.Join(result, err)
		}
	}
	return result
}
func (e *Engine) load() error {
	boot := read(filepath.Join(e.Proc, "sys/kernel/random/boot_id"))
	if boot == "" {
		return errors.New("missing boot identity")
	}
	e.S = newState(boot)
	b, err := os.ReadFile(filepath.Join(e.StateDir, "affinity-state.json"))
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	var s State
	if err = json.Unmarshal(b, &s); err != nil {
		return err
	}
	if s.Boot == boot {
		e.S = s
	}
	if e.S.Groups == nil {
		e.S.Groups = map[int]string{}
	}
	for tid := range e.S.Groups {
		if _, exists := e.S.Records[tid]; !exists {
			delete(e.S.Groups, tid)
		}
	}
	if e.S.Records == nil || e.S.Processes == nil || e.S.Samples == nil {
		return errors.New("invalid state")
	}
	return nil
}
func (e *Engine) save(status string) error {
	b, err := json.Marshal(e.S)
	if err != nil {
		return err
	}
	p := filepath.Join(e.StateDir, "affinity-state.json")
	current, _ := os.ReadFile(p)
	if !bytes.Equal(current, b) {
		if err = os.WriteFile(p+".next", b, 0600); err != nil {
			return err
		}
		if err = os.Rename(p+".next", p); err != nil {
			return err
		}
	}
	statusPath := filepath.Join(e.StateDir, "thread-status")
	wanted := []byte(status + "\n")
	current, _ = os.ReadFile(statusPath)
	if bytes.Equal(current, wanted) {
		return nil
	}
	return os.WriteFile(statusPath, wanted, 0600)
}
func activeMode(mode string) bool {
	for _, m := range []string{"balance", "performance", "fast", "pedestal"} {
		if mode == m+":app" || mode == m+":game" {
			return true
		}
	}
	return false
}
func (e *Engine) tick() error {
	raw := read(filepath.Join(e.StateDir, "thread-mode"))
	e.S.RawMode = raw
	e.S.RawStamp = fileStamp(filepath.Join(e.StateDir, "thread-mode"))
	mode := raw
	if e.S.Bridge || raw == "pending" || raw == "" {
		mode = read(filepath.Join(e.StateDir, "bootstrap-mode"))
	}
	e.S.Mode = mode
	e.S.FrequencyState = read(filepath.Join(e.StateDir, "frequency-state"))
	if mode == "powersave:app" {
		err := e.release()
		return errors.Join(err, e.save("powersave:app scheduler-managed; affinity restore pending="+strconv.FormatBool(err != nil)))
	}
	psData, psErr := os.ReadFile(filepath.Join(e.Live, "bin/powersave-affinity.json"))
	psRule := powersaveRule(mode, "", psData)
	psActive := psErr == nil && psRule != nil
	if !activeMode(mode) && !psActive {
		err := e.release()
		status := "off"
		if err != nil {
			status = "restore-pending"
		}
		return errors.Join(err, e.save(status))
	}
	b, err := os.ReadFile(filepath.Join(e.Live, "bin/thread-rules.json"))
	if err != nil {
		return err
	}
	var rules []Rule
	if err = json.Unmarshal(b, &rules); err != nil {
		return err
	}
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
	selected := map[int]Rule{}
	for pid := range pids {
		b, _ := os.ReadFile(filepath.Join(e.Proc, strconv.Itoa(pid), "cmdline"))
		pkg := strings.SplitN(string(b), "\x00", 2)[0]
		if r := matchRule(pkg, rules); r != nil {
			selected[pid] = *r
		}
	}
	// Vivo can leave the resumed app in foreground and its renderer in
	// background. Resolve the visible package rather than assuming top-app.
	if e.Proc == "/proc" {
		output, err := boundedActivityDump()
		if err != nil {
			return err
		}
		foreground, _ := resumedComponent(string(output))
		if psActive {
			rules = nil
			if rule := powersaveRule(mode, foreground, psData); rule != nil && foreground != "" {
				rules = []Rule{*rule}
			}
		}
		selected = map[int]Rule{}
		if rule := matchRule(foreground, rules); rule != nil {
			entries, _ := os.ReadDir(e.Proc)
			for _, entry := range entries {
				pid, _ := strconv.Atoi(entry.Name())
				if pid < 1 {
					continue
				}
				b, _ := os.ReadFile(filepath.Join(e.Proc, entry.Name(), "cmdline"))
				pkg := strings.TrimSpace(strings.SplitN(string(b), "\x00", 2)[0])
				if foregroundProcessMatch(pkg, foreground, psActive) {
					selected[pid] = *rule
				}
			}
		}
	}
	var restoreErr error
	for pid := range e.S.Processes {
		if _, ok := selected[pid]; !ok {
			restoreErr = errors.Join(restoreErr, e.releaseProcess(pid))
		}
	}
	count := 0
	nextSamples := map[int]Sample{}
	for pid, r := range selected {
		proc := filepath.Join(e.Proc, strconv.Itoa(pid))
		ps, _, err := stat(filepath.Join(proc, "stat"))
		if err != nil {
			continue
		}
		p, known := e.S.Processes[pid]
		if known && p.Start != ps {
			if err = e.releaseProcess(pid); err != nil {
				return err
			}
			known = false
		}
		if !known {
			baseline, err := e.Get(pid)
			if err != nil {
				continue
			}
			p = Process{ps, baseline, map[uint64]bool{}}
			e.S.Processes[pid] = p
		}
		entries, _ := os.ReadDir(filepath.Join(proc, "task"))
		var tasks []Task
		for _, ent := range entries {
			tid, _ := strconv.Atoi(ent.Name())
			if tid < 1 {
				continue
			}
			dir := filepath.Join(proc, "task", ent.Name())
			ts, ticks, err := stat(filepath.Join(dir, "stat"))
			if err != nil {
				continue
			}
			m, err := e.Get(tid)
			if err != nil {
				continue
			}
			delta := ticks
			if old, ok := e.S.Samples[tid]; ok && old.Start == ts && ticks >= old.Ticks {
				delta = ticks - old.Ticks
			}
			tasks = append(tasks, Task{pid, tid, ps, ts, ticks, delta, m, read(filepath.Join(dir, "comm"))})
			nextSamples[tid] = Sample{ts, ticks}
		}
		wants := targets(tasks, r)
		for _, t := range tasks {
			want, ok := wants[t.TID]
			if !ok {
				continue
			}
			if read(filepath.Join(e.StateDir, "thread-mode")) != raw || fileStamp(e.preferencesPath()) != e.S.PrefStamp {
				err = e.release()
				return errors.Join(err, e.save("transition"))
			}
			if psActive && e.Proc == "/proc" {
				group := read(filepath.Join(proc, "task", strconv.Itoa(t.TID), "cpuset"))
				if group == "" && !powersaveCriticalThread(t) {
					continue
				}
				allowed, _ := parseMask(read("/dev/cpuset" + group + "/cpus"))
				var keep bool
				want, keep = powersaveScopedTarget(t, want, allowed)
				if !keep {
					continue
				}
			}
			if e.Proc == "/proc" {
				group := read(filepath.Join(proc, "task", strconv.Itoa(t.TID), "cpuset"))
				allowed, aerr := parseMask(read("/dev/cpuset" + group + "/cpus"))
				online, oerr := parseMask(read("/sys/devices/system/cpu/online"))
				if aerr != nil || oerr != nil {
					continue
				}
				want = onlineThreadTarget(want, allowed&online)
				if want == 0 {
					continue
				}
			}
			old, exists := e.S.Records[t.TID]
			if exists && (old.PID != pid || old.PStart != ps || old.TStart != t.Start) {
				delete(e.S.Records, t.TID)
				delete(e.S.Groups, t.TID)
				exists = false
			}
			if !exists {
				original := t.Mask
				if p.Used[original] {
					original = p.Baseline
				}
				old = Record{pid, ps, t.Start, original, want}
				e.S.Records[t.TID] = old
				// Commit undo data before mutating a live thread, including sudden process exit.
				if err = e.save("applying " + mode); err != nil {
					return err
				}
			}
			if !e.valid(t.TID, old) {
				delete(e.S.Records, t.TID)
				delete(e.S.Groups, t.TID)
				continue
			}
			if e.Proc == "/proc" {
				group := read(filepath.Join(proc, "task", strconv.Itoa(t.TID), "cpuset"))
				allowed, parseErr := parseMask(read("/dev/cpuset" + group + "/cpus"))
				if group != "" && parseErr == nil && allowed&want != want {
					// The cpuset can change after selection. Workers must
					// never be promoted just to satisfy a stale mask.
					if psActive && !powersaveCriticalThread(t) {
						continue
					}
					if _, exists := e.S.Groups[t.TID]; !exists {
						e.S.Groups[t.TID] = group
					}
					if err = e.save("moving " + mode); err != nil {
						return err
					}
					if err = e.moveGroup(t.TID, "/top-app"); err != nil {
						return err
					}
					// Reading after widening preserves the task's original requested
					// mask, rather than the old background cpuset intersection.
					if expanded, getErr := e.Get(t.TID); getErr == nil && !exists {
						if p.Used[expanded] {
							expanded = p.Baseline
						}
						old.Original = expanded
						e.S.Records[t.TID] = old
						if err = e.save("applying " + mode); err != nil {
							return err
						}
					}
				}
			}
			if t.Mask != want {
				if err = e.Set(t.TID, want); err != nil {
					if !e.valid(t.TID, old) {
						delete(e.S.Records, t.TID)
						delete(e.S.Groups, t.TID)
						continue
					}
					return errors.Join(err, e.save("apply-rejected"))
				}
			}
			actual, err := e.Get(t.TID)
			if err != nil {
				continue
			}
			if actual != want {
				return errors.Join(errors.New("effective mask mismatch"), e.save("effective-mask-mismatch"))
			}
			old.Applied = want
			e.S.Records[t.TID] = old
			p.Used[want] = true
			e.S.Processes[pid] = p
			count++
		}
	}
	// Delete vanished threads; their numeric IDs may be reused later.
	for tid, r := range e.S.Records {
		if !e.valid(tid, r) {
			delete(e.S.Records, tid)
			delete(e.S.Groups, tid)
		}
	}
	e.S.Samples = nextSamples
	return errors.Join(restoreErr, e.save(fmt.Sprintf("active %s threads=%d restore_pending=%t", mode, count, restoreErr != nil)))
}
func main() {
	if len(os.Args) != 4 {
		fmt.Fprintln(os.Stderr, "usage: hp-affinity tick|release|wait|prime STATE LIVE")
		os.Exit(2)
	}
	e := Engine{Proc: "/proc", StateDir: os.Args[2], Live: os.Args[3], Get: affinityGet, Set: affinitySet}
	if err := e.load(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	var err error
	if os.Args[1] == "release" {
		err = e.release()
		status := "off"
		if err != nil {
			status = "restore-pending"
		}
		err = errors.Join(err, e.save(status))
	} else if os.Args[1] == "tick" {
		err = e.tick()
		if err != nil {
			e.S.Failures++
		} else {
			e.S.Failures = 0
		}
		status := read(filepath.Join(e.StateDir, "thread-status"))
		err = errors.Join(err, e.save(status))
	} else if os.Args[1] == "wait" {
		err = waitForMode(&e)
	} else if os.Args[1] == "prime" {
		err = e.prime()
	} else {
		err = errors.New("invalid action")
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

// Optional powersave-only front-app rule; all existing mode rules are unchanged.
func powersaveRule(mode, pkg string, data []byte) *Rule {
	if mode != "powersave:app" {
		return nil
	}
	switch pkg {
	case "com.omarea.vtools", "com.bbk.launcher2", "com.android.launcher", "com.android.launcher3", "com.android.systemui", "android":
		return nil
	}
	var a AppRules
	if json.Unmarshal(data, &a) != nil || a.Main == "" || a.Render == "" {
		return nil
	}
	if _, e := parseMask(a.Main); e != nil {
		return nil
	}
	if _, e := parseMask(a.Render); e != nil {
		return nil
	}
	return &Rule{Packages: []string{pkg}, App: &a}
}

func foregroundProcessMatch(pkg, foreground string, powersave bool) bool {
	return strings.SplitN(pkg, ":", 2)[0] == foreground && (!powersave || pkg == foreground)
}
