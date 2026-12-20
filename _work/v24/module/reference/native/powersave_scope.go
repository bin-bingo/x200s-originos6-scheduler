package main

import "strings"

func powersaveCriticalThread(t Task) bool {
	return t.PID == t.TID || strings.Contains(t.Name, "RenderThread")
}

func powersaveScopedTarget(t Task, desired, allowed uint64) (uint64, bool) {
	if powersaveCriticalThread(t) {
		return desired, desired != 0
	}
	// An ordinary worker must remain inside its existing group. An empty
	// intersection leaves its original affinity and group untouched.
	target := desired & allowed
	return target, target != 0
}
