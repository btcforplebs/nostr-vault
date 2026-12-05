package main

import (
	"net"
	"sync"
	"testing"
	"time"
)

// Mac-R2: Accept set mc.timer after time.AfterFunc had already started it,
// so a lifetime timer firing at once read mc.timer (nil, or a write with no
// happens-before edge) in Close. Run with -race; a tiny lifetime makes the
// timer fire while Accept is still assigning it.
func TestMeshConnTimerSetBeforeItCanFire(t *testing.T) {
	savedMax, savedLife := meshMaxConns, meshConnMaxLifetime
	meshMaxConns, meshConnMaxLifetime = 64, time.Nanosecond
	defer func() { meshMaxConns, meshConnMaxLifetime = savedMax, savedLife }()

	raw, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ln := newMeshListener(raw)
	defer ln.Close()

	const n = 50
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		for i := 0; i < n; i++ {
			if _, err := ln.Accept(); err != nil {
				return
			}
			// Left to the lifetime timer: its Close is the one that reads
			// mc.timer, on the timer's goroutine.
		}
	}()
	for i := 0; i < n; i++ {
		c, err := net.Dial("tcp", raw.Addr().String())
		if err != nil {
			t.Fatal(err)
		}
		c.Close()
	}
	wg.Wait()
	deadline := time.Now().Add(5 * time.Second)
	for len(ln.(*meshListener).slots) > 0 && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	// Every slot came back: each connection released exactly once.
	if got := len(ln.(*meshListener).slots); got != 0 {
		t.Fatalf("%d slots still held", got)
	}
}
