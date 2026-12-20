package main

// Keep foreground rules usable with CPU6/7 offline and respect background groups.
func onlineThreadTarget(wanted, available uint64) uint64 {
	if overlap := wanted & available; overlap != 0 {
		return overlap
	}
	if middle := available & 0x70; middle != 0 {
		return middle
	}
	return available
}
