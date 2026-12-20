package main

import "testing"

func TestOfflineThreadTargets(t *testing.T) {
	for _, c := range []struct{ wanted, available, expected uint64 }{
		{0x80, 0x3f, 0x30}, {0x70, 0x3f, 0x30}, {0x7f, 0x3f, 0x3f},
		{0x80, 0x0f, 0x0f}, {0x80, 0xff, 0x80}, {0x40, 0x3f, 0x30}, {0x80, 0, 0},
	} {
		if got := onlineThreadTarget(c.wanted, c.available); got != c.expected {
			t.Fatalf("wanted=%x available=%x got=%x expected=%x", c.wanted, c.available, got, c.expected)
		}
	}
}
