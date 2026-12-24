package main

import (
	"runtime/debug"

	"golang.org/x/sys/unix"
)

// harden keeps the key out of crash files: no core dump, no reading this
// program's memory from another one of the user's (ptrace, /proc/pid/mem),
// and no stack in a crash message.
func harden() error {
	debug.SetTraceback("none")
	if err := unix.Setrlimit(unix.RLIMIT_CORE, &unix.Rlimit{}); err != nil {
		return err
	}
	return unix.Prctl(unix.PR_SET_DUMPABLE, 0, 0, 0, 0)
}
