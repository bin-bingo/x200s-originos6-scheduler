package main

import (
	"context"
	"os/exec"
	"time"
)

func boundedActivityDump() ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 750*time.Millisecond)
	defer cancel()
	return exec.CommandContext(ctx, "/system/bin/dumpsys", "activity", "activities").Output()
}
