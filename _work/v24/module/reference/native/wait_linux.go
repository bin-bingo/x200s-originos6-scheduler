package main

import (
	"encoding/binary"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

func waitForMode(e *Engine) error {
	timeout := 2 * time.Second
	if e.S.Bridge || e.S.RawMode == "pending" || e.S.RawMode == "" {
		timeout = 500 * time.Millisecond
	}
	// Retry a brief transition race promptly, then back off permanent errors.
	if e.S.Failures > 0 && e.S.Failures <= 5 {
		timeout = 500 * time.Millisecond
	}
	path := filepath.Join(e.StateDir, "thread-mode")
	fd, err := syscall.InotifyInit1(syscall.IN_CLOEXEC | syscall.IN_NONBLOCK)
	if err != nil {
		time.Sleep(timeout)
		return nil
	}
	defer syscall.Close(fd)
	modeWatch, err := syscall.InotifyAddWatch(fd, path, syscall.IN_MODIFY|syscall.IN_CLOSE_WRITE|syscall.IN_MOVE_SELF|syscall.IN_DELETE_SELF)
	if err != nil {
		time.Sleep(timeout)
		return nil
	}
	freqWatch, _ := syscall.InotifyAddWatch(fd, filepath.Join(e.StateDir, "frequency-state"), syscall.IN_MODIFY|syscall.IN_CLOSE_WRITE|syscall.IN_MOVE_SELF|syscall.IN_DELETE_SELF)
	prefWatch, _ := syscall.InotifyAddWatch(fd, filepath.Dir(e.preferencesPath()), syscall.IN_CLOSE_WRITE|syscall.IN_MOVED_TO|syscall.IN_CREATE|syscall.IN_DELETE_SELF|syscall.IN_MOVE_SELF)
	// Install the watch before comparing the processed mode: no lost update
	// between completing a tick and beginning the blocking wait.
	if read(filepath.Join(e.StateDir, "frequency-state")) != e.S.FrequencyState || read(path) != e.S.RawMode || fileStamp(path) != e.S.RawStamp || fileStamp(e.preferencesPath()) != e.S.PrefStamp {
		return nil
	}
	var set syscall.FdSet
	if fd >= len(set.Bits)*64 {
		time.Sleep(timeout)
		return nil
	}
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		duration := time.Until(deadline)
		bootstrap := e.S.Bridge || e.S.RawMode == "pending" || e.S.RawMode == ""
		if bootstrap && duration > 50*time.Millisecond {
			duration = 50 * time.Millisecond
		}
		set = syscall.FdSet{}
		set.Bits[fd/64] |= 1 << uint(fd%64)
		tv := syscall.NsecToTimeval(duration.Nanoseconds())
		n, err := syscall.Select(fd+1, &set, nil, nil, &tv)
		if err == syscall.EINTR {
			return nil
		}
		if err != nil {
			time.Sleep(duration)
			return nil
		}
		if n > 0 {
			var buffer [4096]byte
			count, readErr := syscall.Read(fd, buffer[:])
			if readErr != nil && readErr != syscall.EAGAIN {
				return nil
			}
			for offset := 0; offset+16 <= count; {
				wd := int(int32(binary.NativeEndian.Uint32(buffer[offset : offset+4])))
				length := int(binary.NativeEndian.Uint32(buffer[offset+12 : offset+16]))
				end := offset + 16 + length
				if end > count {
					return nil
				}
				name := strings.TrimRight(string(buffer[offset+16:end]), "\x00")
				if wd == freqWatch || wd == modeWatch || wd == prefWatch && (name == "powercfg.xml" || name == "") {
					time.Sleep(10 * time.Millisecond)
					return nil
				}
				offset = end
			}
		}
		if bootstrap && topSignature(e.Proc) != e.S.FocusSignature {
			return nil
		}
	}
	return nil
}
