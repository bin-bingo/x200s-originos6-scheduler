package main

import (
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

func (e *Engine) moveGroup(tid int, group string) error {
	if e.MoveGroup != nil {
		return e.MoveGroup(tid, group)
	}
	return moveThreadGroup(tid, group)
}

func moveThreadGroup(tid int, group string) error {
	if tid < 1 || !strings.HasPrefix(group, "/") || filepath.Clean(group) != group || strings.Contains(group, "..") {
		return errors.New("invalid cpuset group")
	}
	file, err := os.OpenFile("/dev/cpuset"+group+"/tasks", os.O_WRONLY, 0)
	if err != nil {
		return err
	}
	defer file.Close()
	_, err = file.WriteString(strconv.Itoa(tid))
	return err
}
