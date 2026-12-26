//go:build !linux

package main

import (
	"runtime/debug"

	"golang.org/x/sys/unix"
)

// The app this serves is for Linux only. This is for building and testing on
// a Mac.
func harden() error {
	debug.SetTraceback("none")
	return unix.Setrlimit(unix.RLIMIT_CORE, &unix.Rlimit{})
}
