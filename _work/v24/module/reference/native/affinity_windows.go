package main

import "fmt"

func affinityGet(tid int) (uint64, error) {
	return 0, fmt.Errorf("device affinity unavailable on Windows")
}
func affinitySet(tid int, mask uint64) error {
	return fmt.Errorf("device affinity unavailable on Windows")
}
