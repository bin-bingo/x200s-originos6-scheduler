package main

import (
	"syscall"
	"unsafe"
)

func affinityGet(tid int) (uint64, error) {
	var mask uint64
	_, _, e := syscall.RawSyscall(syscall.SYS_SCHED_GETAFFINITY, uintptr(tid), 8, uintptr(unsafe.Pointer(&mask)))
	if e != 0 {
		return 0, e
	}
	return mask, nil
}
func affinitySet(tid int, mask uint64) error {
	_, _, e := syscall.RawSyscall(syscall.SYS_SCHED_SETAFFINITY, uintptr(tid), 8, uintptr(unsafe.Pointer(&mask)))
	if e != 0 {
		return e
	}
	return nil
}
